//! The network itself, a ModernBERT, on ggml. It reads a dictation once, all
//! words at the same time, and gives every word its marks.

use std::ffi::{CString, c_int, c_void};
use std::path::Path;
use std::ptr;

use super::file::{ModelFile, Table};
use super::ggml::{self, Allocator, Backend, Buffer, Context, ContextOptions, Tensor};
use crate::{Error, Result};

/// What a word comes with beside its letters, see [`super::sheet`].
pub const WORD_SIGNALS: usize = 4;
pub const OFFER_SIGNALS: usize = 10;

/// More than any dictation window needs; ggml aborts beyond its own limits.
pub const MAX_PIECES: usize = 1024;

/// A dictation as the network reads it: the pieces of its words, then those of
/// every name on offer, at the place of the words the name would replace.
#[derive(Default, PartialEq)]
pub struct Sheet {
    pub pieces: Vec<u32>,
    pub places: Vec<i32>,
    /// 0 for what was said, 1 for a name on screen, 2 for a remembered one.
    pub sources: Vec<u8>,
    /// First and last piece of each word. The end of the text counts as one.
    pub words: Vec<(i32, i32)>,
    /// One for each word that was said.
    pub signals: Vec<[f32; WORD_SIGNALS]>,
    pub offers: Vec<Offer>,
}

#[derive(PartialEq)]
pub struct Offer {
    /// First and last piece of the name.
    pub name: (i32, i32),
    /// First and last word it would replace.
    pub words: (usize, usize),
    pub signals: [f32; OFFER_SIGNALS],
}

/// What the network says, before any of it is turned into a likelihood.
pub struct Scores {
    /// A row of [`MARKS`] for each word.
    pub marks: Vec<f32>,
    /// For each word: how strongly it stays put, then how strongly it belongs
    /// right before each other word.
    pub moves: Vec<f32>,
    pub offers: Vec<f32>,
}

/// Gone, 6 marks after a word, 3 ways to write its first letter, 6 kinds of line.
pub const MARKS: usize = 1 + 6 + 3 + 6;

struct Layer {
    before_attention: Option<*mut Tensor>,
    attention: *mut Tensor,
    attention_out: *mut Tensor,
    before_mix: *mut Tensor,
    mix: *mut Tensor,
    mix_out: *mut Tensor,
}

/// A linear step with an offset.
struct Step {
    weights: *mut Tensor,
    offset: *mut Tensor,
}

struct Weights {
    first_norm: *mut Tensor,
    layers: Vec<Layer>,
    last_norm: *mut Tensor,
    marks: Step,
    from: Step,
    to: Step,
    stay: Step,
    offer: Step,
    offer_out: Step,
}

struct Shape {
    width: usize,
    heads: usize,
    local: i32,
    global_every: usize,
    epsilon: f32,
    global_turn: f32,
    local_turn: f32,
}

pub struct Network {
    file: ModelFile,
    pieces: Table,
    sources: Vec<f32>,
    signals: Vec<f32>,
    shape: Shape,
    weights: Weights,
    // Freed in this order.
    allocator: *mut Allocator,
    buffer: *mut Buffer,
    tables: *mut Context,
    backend: *mut Backend,
}

// SAFETY: ggml keeps no thread-local state for these, and every use of them
// goes through `&mut self`.
unsafe impl Send for Network {}

fn failed(what: &str) -> Error {
    Error::Thinker(format!("the thinker couldn't {what}"))
}

/// Tables that stay in the file, because Rust reads them itself.
fn is_ours(name: &str) -> bool {
    matches!(name, "pieces" | "sources" | "signals") || name.starts_with("vocabulary.") || name == "names"
}

impl Network {
    /// Loads the network onto the GPU, or the processor without one.
    pub fn load(mut file: ModelFile, on_gpu: bool) -> Result<Self> {
        let names: Vec<String> = file.names().into_iter().filter(|name| !is_ours(name)).collect();
        let pieces = file.table("pieces")?;
        let shape = Shape {
            width: pieces.row,
            heads: file.setting("thinker.heads")? as usize,
            local: file.setting("thinker.local")? as i32,
            global_every: file.setting("thinker.global_every")? as usize,
            epsilon: file.setting("thinker.epsilon")?,
            global_turn: file.setting("thinker.global_turn")?,
            local_turn: file.setting("thinker.local_turn")?,
        };
        let (sources, signals) = (file.numbers("sources")?, file.numbers("signals")?);
        if shape.heads == 0
            || shape.global_every == 0
            || sources.len() != 3 * shape.width
            || signals.len() != WORD_SIGNALS * shape.width
        {
            return Err(failed("make sense of its settings"));
        }

        // SAFETY: every pointer is checked before use, and `Unfinished` frees
        // whatever exists already when a later step fails.
        unsafe {
            let mut parts = Unfinished::default();
            let kinds: &[c_int] = if on_gpu {
                &[ggml::DEVICE_GPU, ggml::DEVICE_SHARED_GPU, ggml::DEVICE_CPU]
            } else {
                &[ggml::DEVICE_CPU]
            };
            let device = kinds
                .iter()
                .map(|&kind| ggml::ggml_backend_dev_by_type(kind))
                .find(|device| !device.is_null())
                .ok_or_else(|| failed("find a device to run on"))?;
            parts.backend = ggml::ggml_backend_dev_init(device, ptr::null());
            if parts.backend.is_null() {
                return Err(failed("start its device"));
            }
            parts.tables = ggml::ggml_init(ContextOptions {
                bytes: ggml::ggml_tensor_overhead() * (names.len() + 1),
                memory: ptr::null_mut(),
                describe_only: true,
            });
            if parts.tables.is_null() {
                return Err(failed("get memory"));
            }
            let mut placed = Vec::with_capacity(names.len());
            for name in &names {
                let table = file.table(name)?;
                let tensor = ggml::ggml_dup_tensor(parts.tables, table.tensor);
                let label = CString::new(name.as_str()).expect("table names hold no NUL");
                ggml::ggml_set_name(tensor, label.as_ptr());
                placed.push((table, tensor));
            }
            let memory = ggml::ggml_backend_get_default_buffer_type(parts.backend);
            parts.buffer = ggml::ggml_backend_alloc_ctx_tensors_from_buft(parts.tables, memory);
            if parts.buffer.is_null() {
                return Err(failed("get memory for its weights"));
            }
            for (table, tensor) in placed {
                let bytes = file.read(&table)?;
                if bytes.len() != ggml::ggml_nbytes(tensor) {
                    return Err(failed("read its weights"));
                }
                ggml::ggml_backend_tensor_set(tensor, bytes.as_ptr().cast::<c_void>(), 0, bytes.len());
            }
            parts.allocator = ggml::ggml_gallocr_new(memory);

            let get = |name: &str| {
                let label = CString::new(name).expect("table names hold no NUL");
                let tensor = ggml::ggml_get_tensor(parts.tables, label.as_ptr());
                if tensor.is_null() {
                    Err(failed(&format!("find `{name}` in its file")))
                } else {
                    Ok(tensor)
                }
            };
            let step = |name: &str| -> Result<Step> {
                Ok(Step {
                    weights: get(&format!("{name}.weights"))?,
                    offset: get(&format!("{name}.offset"))?,
                })
            };
            let weights = Weights {
                first_norm: get("first_norm")?,
                layers: (0..file.setting("thinker.layers")? as usize)
                    .map(|at| {
                        let part = |name: &str| get(&format!("layer.{at}.{name}"));
                        Ok(Layer {
                            before_attention: if at == 0 { None } else { Some(part("before_attention")?) },
                            attention: part("attention")?,
                            attention_out: part("attention_out")?,
                            before_mix: part("before_mix")?,
                            mix: part("mix")?,
                            mix_out: part("mix_out")?,
                        })
                    })
                    .collect::<Result<_>>()?,
                last_norm: get("last_norm")?,
                marks: step("marks")?,
                from: step("from")?,
                to: step("to")?,
                stay: step("stay")?,
                offer: step("offer")?,
                offer_out: step("offer_out")?,
            };
            let Unfinished {
                allocator,
                buffer,
                tables,
                backend,
            } = parts;
            std::mem::forget(parts);
            Ok(Self {
                file,
                pieces,
                sources,
                signals,
                shape,
                weights,
                allocator,
                buffer,
                tables,
                backend,
            })
        }
    }

    pub fn open_on(path: &Path, on_gpu: bool) -> Result<Self> {
        Self::load(ModelFile::open(path)?, on_gpu)
    }

    /// Each piece as the network takes it in: what it means, where it came
    /// from, and how the word it starts was spoken.
    fn take_in(&mut self, sheet: &Sheet) -> Result<Vec<f32>> {
        let width = self.shape.width;
        let mut input = vec![0.0; width * sheet.pieces.len()];
        for ((into, &piece), &source) in input.chunks_exact_mut(width).zip(&sheet.pieces).zip(&sheet.sources) {
            self.file.row(&self.pieces, piece as usize, into)?;
            let source = &self.sources[usize::from(source) * width..][..width];
            into.iter_mut().zip(source).for_each(|(number, more)| *number += more);
        }
        for (&(first, _), signals) in sheet.words.iter().zip(&sheet.signals) {
            let into = &mut input[first as usize * width..][..width];
            for (number, weights) in into.iter_mut().zip(self.signals.chunks_exact(WORD_SIGNALS)) {
                *number += weights
                    .iter()
                    .zip(signals)
                    .map(|(weight, signal)| weight * signal)
                    .sum::<f32>();
            }
        }
        Ok(input)
    }

    pub fn read(&mut self, sheet: &Sheet) -> Result<Scores> {
        const NODES: usize = 2048;
        let (length, words, offers) = (sheet.pieces.len(), sheet.words.len(), sheet.offers.len());
        assert!(
            (1..=MAX_PIECES).contains(&length) && words > 0,
            "a window of the right size"
        );
        assert!(sheet.places.len() == length && sheet.sources.len() == length);
        let input = self.take_in(sheet)?;
        let (width, heads) = (self.shape.width as i64, self.shape.heads as i64);
        let head = width / heads;

        // SAFETY: the graph lives in `context`, freed at the end of this
        // function; sizes match because they all come from `sheet` and the file.
        unsafe {
            let context = ggml::ggml_init(ContextOptions {
                bytes: ggml::ggml_tensor_overhead() * NODES + ggml::ggml_graph_overhead_custom(NODES, false),
                memory: ptr::null_mut(),
                describe_only: true,
            });
            if context.is_null() {
                return Err(failed("get memory"));
            }
            let _context = Freed(context);
            let g = Build {
                context,
                epsilon: self.shape.epsilon,
            };

            let taken_in = ggml::ggml_new_tensor_2d(context, ggml::F32, width, length as i64);
            let places = ggml::ggml_new_tensor_1d(context, ggml::I32, length as i64);
            // Layers that only look nearby need no mask while everything is near.
            let reach = sheet.places.iter().max().copied().unwrap_or(0) > self.shape.local;
            let near = reach.then(|| ggml::ggml_new_tensor_2d(context, ggml::F32, length as i64, length as i64));
            let mask = near.map_or(ptr::null_mut(), |near| ggml::ggml_cast(context, near, ggml::F16));

            let mut x = g.norm(taken_in, self.weights.first_norm);
            for (at, layer) in self.weights.layers.iter().enumerate() {
                let global = at % self.shape.global_every == 0;
                let (turn, mask) = if global {
                    (self.shape.global_turn, ptr::null_mut())
                } else {
                    (self.shape.local_turn, mask)
                };
                let normed = layer.before_attention.map_or(x, |norm| g.norm(x, norm));
                let all = ggml::ggml_mul_mat(context, layer.attention, normed);
                let part = |which: usize| {
                    let row = head as usize * 4;
                    let offset = which * width as usize * 4;
                    ggml::ggml_view_3d(context, all, head, heads, length as i64, row, (*all).step[1], offset)
                };
                let turned = |part: *mut Tensor| {
                    let none = ptr::null_mut();
                    let turned = ggml::ggml_rope_ext(
                        context,
                        part,
                        places,
                        none,
                        head as c_int,
                        ggml::ROPE_HALVES,
                        0,
                        turn,
                        1.0,
                        0.0,
                        1.0,
                        0.0,
                        0.0,
                    );
                    ggml::ggml_permute(context, turned, 0, 2, 1, 3)
                };
                let value = ggml::ggml_permute(context, part(2), 0, 2, 1, 3);
                let scale = (head as f32).sqrt().recip();
                let seen =
                    ggml::ggml_flash_attn_ext(context, turned(part(0)), turned(part(1)), value, mask, scale, 0.0, 0.0);
                let seen = ggml::ggml_reshape_2d(context, seen, width, length as i64);
                x = ggml::ggml_add(context, x, ggml::ggml_mul_mat(context, layer.attention_out, seen));

                let both = ggml::ggml_mul_mat(context, layer.mix, g.norm(x, layer.before_mix));
                let (half, step) = ((*both).size[0] / 2, (*both).step[1]);
                let side = |offset: usize| ggml::ggml_view_2d(context, both, half, length as i64, step, offset);
                let gate = side(half as usize * 4);
                let mixed = ggml::ggml_mul(
                    context,
                    ggml::ggml_gelu_erf(context, ggml::ggml_cont(context, side(0))),
                    gate,
                );
                x = ggml::ggml_add(context, x, ggml::ggml_mul_mat(context, layer.mix_out, mixed));
            }
            let x = g.norm(x, self.weights.last_norm);

            // A word is what its first and last pieces became.
            let mut picks: Vec<(*mut Tensor, Vec<i32>)> = Vec::new();
            let mut pick = |rows: Vec<i32>| {
                let which = ggml::ggml_new_tensor_1d(context, ggml::I32, rows.len() as i64);
                picks.push((which, rows));
                ggml::ggml_get_rows(context, x, which)
            };
            let firsts = pick(sheet.words.iter().map(|word| word.0).collect());
            let lasts = pick(sheet.words.iter().map(|word| word.1).collect());
            let word = ggml::ggml_concat(context, firsts, lasts, 0);
            let marks = g.step(word, &self.weights.marks);
            let to = g.step(word, &self.weights.to);
            let moves = ggml::ggml_mul_mat(context, to, g.step(word, &self.weights.from));
            let stay = g.step(word, &self.weights.stay);
            let offer = (offers > 0).then(|| {
                let of = |piece: &dyn Fn(&Offer) -> i32| sheet.offers.iter().map(piece).collect::<Vec<i32>>();
                let signals = ggml::ggml_new_tensor_2d(context, ggml::F32, OFFER_SIGNALS as i64, offers as i64);
                let mut all = pick(of(&|offer| offer.name.0));
                for next in [
                    pick(of(&|offer| offer.name.1)),
                    pick(of(&|offer| sheet.words[offer.words.0].0)),
                    pick(of(&|offer| sheet.words[offer.words.1].1)),
                    signals,
                ] {
                    all = ggml::ggml_concat(context, all, next, 0);
                }
                let hidden = ggml::ggml_gelu_erf(context, g.step(all, &self.weights.offer));
                (signals, g.step(hidden, &self.weights.offer_out))
            });

            let graph = ggml::ggml_new_graph_custom(context, NODES, false);
            let mut outputs = vec![marks, moves, stay];
            outputs.extend(offer.map(|(_, scores)| scores));
            for &output in &outputs {
                ggml::ggml_set_output(output);
                ggml::ggml_build_forward_expand(graph, output);
            }
            for input in [taken_in, places]
                .into_iter()
                .chain(near)
                .chain(picks.iter().map(|(which, _)| *which))
                .chain(offer.map(|(signals, _)| signals))
            {
                ggml::ggml_set_input(input);
            }
            if !ggml::ggml_gallocr_alloc_graph(self.allocator, graph) {
                return Err(failed("get memory to think in"));
            }
            put(taken_in, &input);
            put(places, &sheet.places);
            for (which, rows) in &picks {
                put(*which, rows);
            }
            if let Some(near) = near {
                put(near, &nearby(&sheet.places, self.shape.local));
            }
            if let Some((signals, _)) = offer {
                put(
                    signals,
                    &sheet
                        .offers
                        .iter()
                        .flat_map(|offer| offer.signals)
                        .collect::<Vec<f32>>(),
                );
            }
            if ggml::ggml_backend_graph_compute(self.backend, graph) != 0 {
                return Err(failed("finish a thought"));
            }

            let (to_each, stay) = (get(moves), get(stay));
            let scale = ((*to).size[0] as f32).sqrt().recip();
            let moves = stay
                .iter()
                .zip(to_each.chunks_exact(words))
                .flat_map(|(stay, each)| std::iter::once(*stay).chain(each.iter().map(move |to| to * scale)))
                .collect();
            Ok(Scores {
                marks: get(marks),
                moves,
                offers: offer.map_or_else(Vec::new, |(_, scores)| get(scores)),
            })
        }
    }
}

impl Drop for Network {
    fn drop(&mut self) {
        drop(Unfinished {
            allocator: self.allocator,
            buffer: self.buffer,
            tables: self.tables,
            backend: self.backend,
        });
    }
}

/// What a network owns in ggml. Frees it in the right order.
struct Unfinished {
    allocator: *mut Allocator,
    buffer: *mut Buffer,
    tables: *mut Context,
    backend: *mut Backend,
}

impl Default for Unfinished {
    fn default() -> Self {
        Self {
            allocator: ptr::null_mut(),
            buffer: ptr::null_mut(),
            tables: ptr::null_mut(),
            backend: ptr::null_mut(),
        }
    }
}

impl Drop for Unfinished {
    fn drop(&mut self) {
        // SAFETY: each came from its own ggml constructor and is freed once.
        unsafe {
            if !self.allocator.is_null() {
                ggml::ggml_gallocr_free(self.allocator);
            }
            if !self.buffer.is_null() {
                ggml::ggml_backend_buffer_free(self.buffer);
            }
            if !self.tables.is_null() {
                ggml::ggml_free(self.tables);
            }
            if !self.backend.is_null() {
                ggml::ggml_backend_free(self.backend);
            }
        }
    }
}

struct Freed(*mut Context);

impl Drop for Freed {
    fn drop(&mut self) {
        // SAFETY: made by `ggml_init` and freed once.
        unsafe { ggml::ggml_free(self.0) }
    }
}

struct Build {
    context: *mut Context,
    epsilon: f32,
}

impl Build {
    unsafe fn norm(&self, x: *mut Tensor, weights: *mut Tensor) -> *mut Tensor {
        // SAFETY: the caller passes tensors of this graph.
        unsafe { ggml::ggml_mul(self.context, ggml::ggml_norm(self.context, x, self.epsilon), weights) }
    }

    unsafe fn step(&self, x: *mut Tensor, step: &Step) -> *mut Tensor {
        // SAFETY: the caller passes tensors of this graph.
        unsafe {
            ggml::ggml_add(
                self.context,
                ggml::ggml_mul_mat(self.context, step.weights, x),
                step.offset,
            )
        }
    }
}

/// Copies `numbers` into an input of the graph.
unsafe fn put<T: Copy>(tensor: *mut Tensor, numbers: &[T]) {
    let bytes = std::mem::size_of_val(numbers);
    // SAFETY: the sizes are compared first; the graph has been given memory.
    unsafe {
        assert_eq!(bytes, ggml::ggml_nbytes(tensor));
        ggml::ggml_backend_tensor_set(tensor, numbers.as_ptr().cast::<c_void>(), 0, bytes);
    }
}

/// Reads a result of the graph.
unsafe fn get(tensor: *mut Tensor) -> Vec<f32> {
    // SAFETY: the vector is as large as the tensor, which holds `f32`s.
    unsafe {
        let bytes = ggml::ggml_nbytes(tensor);
        let mut numbers = vec![0.0_f32; bytes / 4];
        ggml::ggml_backend_tensor_get(tensor, numbers.as_mut_ptr().cast::<c_void>(), 0, bytes);
        numbers
    }
}

/// For each piece, 0 for the pieces it may look at and minus infinity for those
/// too far away.
fn nearby(places: &[i32], local: i32) -> Vec<f32> {
    places
        .iter()
        .flat_map(|from| {
            places.iter().map(move |to| {
                if (from - to).abs() <= local {
                    0.0
                } else {
                    f32::NEG_INFINITY
                }
            })
        })
        .collect()
}

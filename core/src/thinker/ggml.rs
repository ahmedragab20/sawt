//! The few calls the thinker makes into ggml, the library under the speech
//! engine. `transcribe-cpp` links it but doesn't export it, so the calls are
//! declared here. Its version is pinned, so they can't change underneath.

use std::ffi::{c_char, c_int, c_void};
use std::marker::PhantomData;

macro_rules! opaque {
    ($($name:ident),*) => {$(
        #[repr(C)]
        pub struct $name {
            _data: [u8; 0],
            _marker: PhantomData<*mut u8>,
        }
    )*};
}
opaque!(Context, Graph, Gguf, Device, Backend, BufferType, Buffer, Allocator);

/// The start of `ggml_tensor`: only the shape is read here.
#[repr(C)]
pub struct Tensor {
    pub kind: c_int,
    buffer: *mut Buffer,
    /// How many numbers a row holds, how many rows, and so on.
    pub size: [i64; 4],
    /// Bytes from one number, row, and so on to the next.
    pub step: [usize; 4],
}

#[repr(C)]
pub struct ContextOptions {
    pub bytes: usize,
    pub memory: *mut c_void,
    /// Describe tensors without giving them memory.
    pub describe_only: bool,
}

#[repr(C)]
pub struct FileOptions {
    pub describe_only: bool,
    pub context: *mut *mut Context,
}

pub const F32: c_int = 0;
pub const F16: c_int = 1;
pub const Q4_0: c_int = 2;
pub const Q8_0: c_int = 8;
pub const I32: c_int = 26;

/// Positions turn the two halves of a vector against each other.
pub const ROPE_HALVES: c_int = 2;

pub const DEVICE_CPU: c_int = 0;
pub const DEVICE_GPU: c_int = 1;
pub const DEVICE_SHARED_GPU: c_int = 2;

unsafe extern "C" {
    pub fn ggml_init(options: ContextOptions) -> *mut Context;
    pub fn ggml_free(context: *mut Context);
    pub fn ggml_tensor_overhead() -> usize;
    pub fn ggml_graph_overhead_custom(nodes: usize, gradients: bool) -> usize;
    pub fn ggml_new_graph_custom(context: *mut Context, nodes: usize, gradients: bool) -> *mut Graph;
    pub fn ggml_build_forward_expand(graph: *mut Graph, tensor: *mut Tensor);
    pub fn ggml_new_tensor_1d(context: *mut Context, kind: c_int, size: i64) -> *mut Tensor;
    pub fn ggml_new_tensor_2d(context: *mut Context, kind: c_int, row: i64, rows: i64) -> *mut Tensor;
    pub fn ggml_dup_tensor(context: *mut Context, tensor: *const Tensor) -> *mut Tensor;
    pub fn ggml_get_tensor(context: *mut Context, name: *const c_char) -> *mut Tensor;
    pub fn ggml_set_name(tensor: *mut Tensor, name: *const c_char) -> *mut Tensor;
    pub fn ggml_set_input(tensor: *mut Tensor);
    pub fn ggml_set_output(tensor: *mut Tensor);
    pub fn ggml_nbytes(tensor: *const Tensor) -> usize;

    pub fn ggml_add(context: *mut Context, a: *mut Tensor, b: *mut Tensor) -> *mut Tensor;
    pub fn ggml_mul(context: *mut Context, a: *mut Tensor, b: *mut Tensor) -> *mut Tensor;
    pub fn ggml_mul_mat(context: *mut Context, weights: *mut Tensor, x: *mut Tensor) -> *mut Tensor;
    pub fn ggml_norm(context: *mut Context, x: *mut Tensor, epsilon: f32) -> *mut Tensor;
    pub fn ggml_gelu_erf(context: *mut Context, x: *mut Tensor) -> *mut Tensor;
    pub fn ggml_cast(context: *mut Context, x: *mut Tensor, kind: c_int) -> *mut Tensor;
    pub fn ggml_cont(context: *mut Context, x: *mut Tensor) -> *mut Tensor;
    pub fn ggml_concat(context: *mut Context, a: *mut Tensor, b: *mut Tensor, dimension: c_int) -> *mut Tensor;
    pub fn ggml_get_rows(context: *mut Context, table: *mut Tensor, rows: *mut Tensor) -> *mut Tensor;
    pub fn ggml_view_2d(
        context: *mut Context,
        x: *mut Tensor,
        row: i64,
        rows: i64,
        step: usize,
        offset: usize,
    ) -> *mut Tensor;
    pub fn ggml_view_3d(
        context: *mut Context,
        x: *mut Tensor,
        row: i64,
        rows: i64,
        layers: i64,
        row_step: usize,
        layer_step: usize,
        offset: usize,
    ) -> *mut Tensor;
    pub fn ggml_reshape_2d(context: *mut Context, x: *mut Tensor, row: i64, rows: i64) -> *mut Tensor;
    pub fn ggml_permute(context: *mut Context, x: *mut Tensor, a: c_int, b: c_int, c: c_int, d: c_int) -> *mut Tensor;
    pub fn ggml_rope_ext(
        context: *mut Context,
        x: *mut Tensor,
        positions: *mut Tensor,
        factors: *mut Tensor,
        dimensions: c_int,
        mode: c_int,
        original_length: c_int,
        base: f32,
        scale: f32,
        extrapolation: f32,
        attention: f32,
        beta_fast: f32,
        beta_slow: f32,
    ) -> *mut Tensor;
    pub fn ggml_flash_attn_ext(
        context: *mut Context,
        query: *mut Tensor,
        key: *mut Tensor,
        value: *mut Tensor,
        mask: *mut Tensor,
        scale: f32,
        max_bias: f32,
        softcap: f32,
    ) -> *mut Tensor;

    pub fn gguf_init_from_file(path: *const c_char, options: FileOptions) -> *mut Gguf;
    pub fn gguf_free(file: *mut Gguf);
    pub fn gguf_find_key(file: *const Gguf, key: *const c_char) -> i64;
    pub fn gguf_get_kv_type(file: *const Gguf, key: i64) -> c_int;
    pub fn gguf_get_val_u32(file: *const Gguf, key: i64) -> u32;
    pub fn gguf_get_val_f32(file: *const Gguf, key: i64) -> f32;
    pub fn gguf_find_tensor(file: *const Gguf, name: *const c_char) -> i64;
    pub fn gguf_get_n_tensors(file: *const Gguf) -> i64;
    pub fn gguf_get_tensor_name(file: *const Gguf, tensor: i64) -> *const c_char;
    pub fn gguf_get_tensor_offset(file: *const Gguf, tensor: i64) -> usize;
    pub fn gguf_get_data_offset(file: *const Gguf) -> usize;

    pub fn ggml_backend_dev_by_type(kind: c_int) -> *mut Device;
    pub fn ggml_backend_dev_init(device: *mut Device, options: *const c_char) -> *mut Backend;
    pub fn ggml_backend_free(backend: *mut Backend);
    pub fn ggml_backend_get_default_buffer_type(backend: *mut Backend) -> *mut BufferType;
    pub fn ggml_backend_alloc_ctx_tensors_from_buft(context: *mut Context, kind: *mut BufferType) -> *mut Buffer;
    pub fn ggml_backend_buffer_free(buffer: *mut Buffer);
    pub fn ggml_backend_tensor_set(tensor: *mut Tensor, data: *const c_void, offset: usize, bytes: usize);
    pub fn ggml_backend_tensor_get(tensor: *const Tensor, data: *mut c_void, offset: usize, bytes: usize);
    pub fn ggml_backend_graph_compute(backend: *mut Backend, graph: *mut Graph) -> c_int;

    pub fn ggml_gallocr_new(kind: *mut BufferType) -> *mut Allocator;
    pub fn ggml_gallocr_free(allocator: *mut Allocator);
    pub fn ggml_gallocr_alloc_graph(allocator: *mut Allocator, graph: *mut Graph) -> bool;
}

//! A model file (GGUF): its settings and the tables in it.

use std::ffi::{CStr, CString, c_int};
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;
use std::ptr;

use super::ggml::{self, Context, FileOptions, Gguf, Tensor};
use crate::{Error, Result};

pub struct ModelFile {
    file: File,
    gguf: *mut Gguf,
    /// Describes every table; holds none of the numbers.
    tables: *mut Context,
}

/// Where a table lies in the file.
#[derive(Clone, Copy)]
pub struct Table {
    pub tensor: *const Tensor,
    start: u64,
    pub kind: c_int,
    pub row: usize,
    pub rows: usize,
    row_bytes: usize,
}

fn broken(reason: impl std::fmt::Display) -> Error {
    Error::Thinker(format!("the thinker's file can't be read: {reason}"))
}

impl ModelFile {
    pub fn open(path: &Path) -> Result<Self> {
        let file = File::open(path)?;
        let name = path.to_str().and_then(|path| CString::new(path).ok());
        let name = name.ok_or_else(|| broken("its path is not valid UTF-8"))?;
        let mut tables: *mut Context = ptr::null_mut();
        // SAFETY: both pointers are valid for the call, which checks the file.
        let gguf = unsafe {
            ggml::gguf_init_from_file(
                name.as_ptr(),
                FileOptions {
                    describe_only: true,
                    context: &raw mut tables,
                },
            )
        };
        if gguf.is_null() || tables.is_null() {
            return Err(broken("it is not a GGUF file"));
        }
        Ok(Self { file, gguf, tables })
    }

    /// A number among the settings.
    pub fn setting(&self, name: &str) -> Result<f32> {
        const U32: c_int = 4;
        const F32: c_int = 6;
        let key = CString::new(name).expect("setting names hold no NUL");
        // SAFETY: the file is open, and each getter runs only on its own type.
        unsafe {
            let at = ggml::gguf_find_key(self.gguf, key.as_ptr());
            if at >= 0 {
                match ggml::gguf_get_kv_type(self.gguf, at) {
                    U32 => return Ok(ggml::gguf_get_val_u32(self.gguf, at) as f32),
                    F32 => return Ok(ggml::gguf_get_val_f32(self.gguf, at)),
                    _ => {}
                }
            }
        }
        Err(broken(format!("`{name}` is missing")))
    }

    pub fn names(&self) -> Vec<String> {
        // SAFETY: the file is open, and the names live as long as it does.
        unsafe {
            (0..ggml::gguf_get_n_tensors(self.gguf))
                .map(|at| CStr::from_ptr(ggml::gguf_get_tensor_name(self.gguf, at)))
                .map(|name| name.to_string_lossy().into_owned())
                .collect()
        }
    }

    pub fn table(&self, name: &str) -> Result<Table> {
        let key = CString::new(name).expect("table names hold no NUL");
        // SAFETY: the file is open; the tensor belongs to `self.tables`.
        unsafe {
            let tensor = ggml::ggml_get_tensor(self.tables, key.as_ptr());
            let at = ggml::gguf_find_tensor(self.gguf, key.as_ptr());
            if tensor.is_null() || at < 0 {
                return Err(broken(format!("`{name}` is missing")));
            }
            let start = ggml::gguf_get_data_offset(self.gguf) + ggml::gguf_get_tensor_offset(self.gguf, at);
            let shape = &*tensor;
            Ok(Table {
                tensor,
                start: start as u64,
                kind: shape.kind,
                row: shape.size[0] as usize,
                rows: shape.size[1..].iter().product::<i64>() as usize,
                row_bytes: shape.step[1],
            })
        }
    }

    /// Every byte of a table.
    pub fn read(&mut self, table: &Table) -> Result<Vec<u8>> {
        let mut bytes = vec![0; table.row_bytes * table.rows];
        self.file.seek(SeekFrom::Start(table.start))?;
        self.file.read_exact(&mut bytes)?;
        Ok(bytes)
    }

    /// A table of plain numbers.
    pub fn numbers(&mut self, name: &str) -> Result<Vec<f32>> {
        let table = self.table(name)?;
        let bytes = self.read(&table)?;
        let mut numbers = vec![0.0; table.row * table.rows];
        for (row, bytes) in numbers
            .chunks_exact_mut(table.row)
            .zip(bytes.chunks_exact(table.row_bytes))
        {
            unpack(table.kind, bytes, row)?;
        }
        Ok(numbers)
    }

    /// A table of whole numbers.
    pub fn whole_numbers(&mut self, name: &str) -> Result<Vec<u32>> {
        let table = self.table(name)?;
        if table.kind != ggml::I32 {
            return Err(broken(format!("`{name}` holds something else")));
        }
        let bytes = self.read(&table)?;
        Ok(bytes
            .chunks_exact(4)
            .map(|four| u32::from_le_bytes([four[0], four[1], four[2], four[3]]))
            .collect())
    }

    /// One row of a table. Only the rows a dictation needs are ever read, so
    /// the largest table of the model costs no memory.
    pub fn row(&mut self, table: &Table, row: usize, into: &mut [f32]) -> Result<()> {
        if row >= table.rows || into.len() != table.row {
            return Err(broken("a word piece is out of range"));
        }
        let mut bytes = vec![0; table.row_bytes];
        self.file
            .seek(SeekFrom::Start(table.start + (row * table.row_bytes) as u64))?;
        self.file.read_exact(&mut bytes)?;
        unpack(table.kind, &bytes, into)
    }
}

impl Drop for ModelFile {
    fn drop(&mut self) {
        // SAFETY: both came from `gguf_init_from_file` and are freed once.
        unsafe {
            ggml::gguf_free(self.gguf);
            ggml::ggml_free(self.tables);
        }
    }
}

/// Numbers a packed block holds.
const BLOCK: usize = 32;

/// Turns a packed row into plain numbers.
fn unpack(kind: c_int, bytes: &[u8], into: &mut [f32]) -> Result<()> {
    match kind {
        ggml::F32 => {
            for (four, number) in bytes.chunks_exact(4).zip(into) {
                *number = f32::from_le_bytes([four[0], four[1], four[2], four[3]]);
            }
        }
        ggml::F16 => {
            for (two, number) in bytes.chunks_exact(2).zip(into) {
                *number = half(two);
            }
        }
        ggml::Q8_0 => {
            for (block, numbers) in bytes.chunks_exact(2 + BLOCK).zip(into.chunks_exact_mut(BLOCK)) {
                let scale = half(block);
                for (byte, number) in block[2..].iter().zip(numbers) {
                    *number = f32::from(byte.cast_signed()) * scale;
                }
            }
        }
        ggml::Q4_0 => {
            for (block, numbers) in bytes.chunks_exact(2 + BLOCK / 2).zip(into.chunks_exact_mut(BLOCK)) {
                let scale = half(block);
                let (low, high) = numbers.split_at_mut(BLOCK / 2);
                for (byte, (low, high)) in block[2..].iter().zip(low.iter_mut().zip(high)) {
                    *low = (f32::from(byte & 15) - 8.0) * scale;
                    *high = (f32::from(byte >> 4) - 8.0) * scale;
                }
            }
        }
        _ => return Err(broken("it is packed in a way this version doesn't know")),
    }
    Ok(())
}

/// The half-precision number in the first two bytes.
fn half(bytes: &[u8]) -> f32 {
    let bits = u32::from(u16::from_le_bytes([bytes[0], bytes[1]]));
    let sign = (bits & 0x8000) << 16;
    let size = bits & 0x7fff;
    if size < 0x0400 {
        // Too small for its own exponent: a multiple of the smallest step.
        return f32::from_bits(sign | (size as f32 * 2f32.powi(-24)).to_bits());
    }
    let exponent = if size >= 0x7c00 { 0x7000_0000 } else { 0x3800_0000 };
    f32::from_bits(sign | ((size << 13) + exponent))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn half_precision_numbers_come_out_whole() {
        for (bits, number) in [
            (0x0000_u16, 0.0),
            (0x3c00, 1.0),
            (0xc000, -2.0),
            (0x3555, 0.333_251_95),
            (0x7bff, 65504.0),
            (0x0001, 5.960_464_5e-8),
            (0x0400, 6.103_515_6e-5),
        ] {
            assert_eq!(half(&bits.to_le_bytes()), number, "{bits:#x}");
        }
    }

    #[test]
    fn packed_rows_open_up() {
        let mut row = [0.0; 32];
        let mut bytes = vec![0x00, 0x3c]; // steps of 1
        bytes.extend((0..16).map(|value: u8| value | ((15 - value) << 4)));
        unpack(ggml::Q4_0, &bytes, &mut row).unwrap();
        assert_eq!((row[0], row[15], row[16], row[31]), (-8.0, 7.0, 7.0, -8.0));

        let mut bytes = vec![0x00, 0x38]; // steps of a half
        bytes.extend((0..32).map(|value: i8| (value - 16).cast_unsigned()));
        unpack(ggml::Q8_0, &bytes, &mut row).unwrap();
        assert_eq!((row[0], row[31]), (-8.0, 7.5));
    }
}

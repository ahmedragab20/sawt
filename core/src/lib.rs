//! The platform-independent half of sawt: model catalog, downloads, speech
//! trimming, transcription, spoken edits, list formatting, fitting text to the
//! screen, learning from corrections, and evaluation. Each
//! desktop shell links this crate; the macOS shell reaches it through the C API
//! in [`ffi`].

pub mod audio;
pub mod catalog;
pub mod chunks;
pub mod context;
pub mod edits;
pub mod engine;
pub mod error;
pub mod eval;
pub mod ffi;
pub mod learn;
pub mod lists;
pub mod speech;
pub mod store;
pub mod wer;

pub use error::{Error, Result};

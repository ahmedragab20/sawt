//! The platform-independent half of sawt: model catalog, downloads, speech
//! trimming, transcription, turning what was heard into what was meant, learning
//! from corrections, and evaluation. Each desktop shell links this crate; the
//! macOS shell reaches it through the C API in [`ffi`].

pub mod audio;
pub mod catalog;
pub mod chunks;
pub mod context;
pub mod editor;
pub mod engine;
pub mod error;
pub mod eval;
pub mod ffi;
pub mod learn;
pub mod speech;
pub mod store;
pub mod thinker;
pub mod wer;

pub use error::{Error, Result};

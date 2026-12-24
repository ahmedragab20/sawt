use std::fmt;

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Debug)]
pub enum Error {
    UnknownModel(String),
    NotInstalled(String),
    UnsupportedLanguage {
        model: String,
        language: String,
    },
    Audio(String),
    Manifest(String),
    Download(String),
    /// Bytes arrived intact but do not match the pinned digest.
    Verification {
        file: String,
        expected: String,
        actual: String,
    },
    /// Another process is already downloading this file.
    Busy(String),
    Cancelled,
    /// The model that tidies a transcript failed; the transcript is still good.
    Thinker(String),
    Io(std::io::Error),
    Engine(transcribe_cpp::Error),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnknownModel(id) => write!(f, "unknown model `{id}`; run `sawt models` to list them"),
            Self::NotInstalled(id) => write!(f, "model `{id}` is not downloaded; run `sawt models pull {id}`"),
            Self::UnsupportedLanguage { model, language } => {
                write!(f, "model `{model}` does not support language `{language}`")
            }
            Self::Audio(message) | Self::Manifest(message) | Self::Download(message) | Self::Thinker(message) => {
                f.write_str(message)
            }
            Self::Verification { file, expected, actual } => {
                write!(
                    f,
                    "{file} failed verification: expected SHA-256 {expected}, got {actual}"
                )
            }
            Self::Busy(file) => write!(f, "{file} is already downloading in another process"),
            Self::Cancelled => f.write_str("cancelled"),
            Self::Io(error) => write!(f, "{error}"),
            Self::Engine(error) => write!(f, "{error}"),
        }
    }
}

impl std::error::Error for Error {}

impl From<std::io::Error> for Error {
    fn from(error: std::io::Error) -> Self {
        Self::Io(error)
    }
}

impl From<transcribe_cpp::Error> for Error {
    fn from(error: transcribe_cpp::Error) -> Self {
        Self::Engine(error)
    }
}

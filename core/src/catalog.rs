//! The pinned model list. `catalog/models.json` is compiled in, so a build can
//! only download revisions and digests that were reviewed.

use serde::{Deserialize, Serialize};

use crate::{Error, Result};

const BUNDLED: &str = include_str!("../../catalog/models.json");
pub const HUGGING_FACE: &str = "https://huggingface.co";

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Catalog {
    pub schema: u32,
    pub updated: String,
    pub default_model: String,
    pub vad_model: String,
    pub models: Vec<ModelEntry>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ModelEntry {
    pub id: String,
    pub name: String,
    pub role: Role,
    pub summary: String,
    /// ISO codes, or `["*"]` for every language the model knows.
    pub languages: Vec<String>,
    pub language_mode: LanguageMode,
    pub streams: bool,
    pub vocabulary: String,
    pub accuracy: Vec<Accuracy>,
    pub artifact: Artifact,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Role {
    Transcribe,
    Vad,
}

/// How a model treats a language hint.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum LanguageMode {
    /// Takes no hint; it works the language out itself.
    None,
    /// Detects the language, and uses a hint when given one.
    Optional,
    /// Needs a hint; no detection.
    Required,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Accuracy {
    pub metric: String,
    pub percent: f64,
    pub language: String,
    pub dataset: Option<String>,
    pub source: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Artifact {
    pub repository: String,
    pub revision: String,
    pub filename: String,
    pub size_bytes: u64,
    pub sha256: String,
    pub license: String,
}

impl Artifact {
    pub fn url(&self, base: &str) -> String {
        format!("{base}/{}/resolve/{}/{}", self.repository, self.revision, self.filename)
    }
}

impl Catalog {
    pub fn bundled() -> Self {
        serde_json::from_str(BUNDLED).expect("catalog/models.json is checked by the test suite")
    }

    pub fn model(&self, id: &str) -> Result<&ModelEntry> {
        self.models
            .iter()
            .find(|model| model.id == id)
            .ok_or_else(|| Error::UnknownModel(id.to_owned()))
    }

    pub fn vad(&self) -> &ModelEntry {
        self.model(&self.vad_model)
            .expect("vad_model is checked by the test suite")
    }
}

impl ModelEntry {
    pub fn supports(&self, language: &str) -> bool {
        self.languages.iter().any(|code| code == "*" || code == language)
    }

    /// The hint to pass the engine for this model, given what was asked for.
    pub fn language_hint(&self, requested: Option<&str>) -> Result<Option<String>> {
        if self.language_mode == LanguageMode::None {
            return Ok(None);
        }
        let language = match (requested, self.language_mode) {
            (Some(language), _) => language,
            (None, LanguageMode::Required) => self.languages[0].as_str(),
            (None, _) => return Ok(None),
        };
        if !self.supports(language) {
            return Err(Error::UnsupportedLanguage {
                model: self.id.clone(),
                language: language.to_owned(),
            });
        }
        Ok(Some(language.to_owned()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn model(id: &str) -> ModelEntry {
        Catalog::bundled().model(id).unwrap().clone()
    }

    #[test]
    fn bundled_catalog_is_complete() {
        let catalog = Catalog::bundled();
        assert_eq!(catalog.model(&catalog.default_model).unwrap().role, Role::Transcribe);
        assert_eq!(catalog.vad().role, Role::Vad);
        for entry in &catalog.models {
            assert!(!entry.languages.is_empty(), "{}", entry.id);
            assert_eq!(entry.artifact.sha256.len(), 64, "{}", entry.id);
            assert_eq!(entry.artifact.revision.len(), 40, "{}", entry.id);
            assert!(entry.artifact.size_bytes > 0, "{}", entry.id);
            let count = catalog.models.iter().filter(|other| other.id == entry.id).count();
            assert_eq!(count, 1, "{}", entry.id);
        }
    }

    #[test]
    fn artifact_url_pins_the_revision() {
        let url = model("parakeet-ultra").artifact.url(HUGGING_FACE);
        assert_eq!(
            url,
            "https://huggingface.co/handy-computer/parakeet-ultra-gguf/resolve/\
             a1539be1b849ea7463b88343e5277b373d0c4ea9/parakeet-ultra-Q8_0.gguf"
        );
    }

    #[test]
    fn hintless_models_ignore_the_requested_language() {
        assert_eq!(model("parakeet-ultra").language_hint(Some("ar")).unwrap(), None);
    }

    #[test]
    fn required_models_fall_back_to_their_first_language() {
        let arabic = model("cohere-transcribe-arabic-07-2026");
        assert_eq!(arabic.language_hint(None).unwrap().as_deref(), Some("ar"));
        assert_eq!(arabic.language_hint(Some("en")).unwrap().as_deref(), Some("en"));
    }

    #[test]
    fn optional_models_detect_unless_told() {
        let whisper = model("whisper-large-v3-turbo");
        assert_eq!(whisper.language_hint(None).unwrap(), None);
        assert_eq!(whisper.language_hint(Some("ar")).unwrap().as_deref(), Some("ar"));
    }

    #[test]
    fn unsupported_languages_are_refused() {
        let error = model("cohere-transcribe-arabic-07-2026").language_hint(Some("fr"));
        assert!(matches!(error, Err(Error::UnsupportedLanguage { .. })));
    }

    #[test]
    fn unknown_models_are_refused() {
        assert!(matches!(Catalog::bundled().model("nope"), Err(Error::UnknownModel(_))));
    }
}

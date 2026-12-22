use std::path::Path;

use hound::{SampleFormat, WavReader};

use crate::{Error, Result};

pub const SAMPLE_RATE: usize = 16_000;

/// Long enough to span a few pitch periods of a voice, short enough to miss none.
const FRAME: usize = SAMPLE_RATE * 30 / 1000;

/// How loud the voice in `pcm` is, in dBFS: the 95th percentile of its short
/// frames, so pauses don't lower it and one click doesn't raise it.
pub fn loudness(pcm: &[f32]) -> f32 {
    let mut frames: Vec<f32> = pcm
        .chunks(FRAME)
        .map(|frame| frame.iter().map(|sample| sample * sample).sum::<f32>() / frame.len() as f32)
        .collect();
    frames.sort_by(f32::total_cmp);
    let power = frames
        .get(frames.len().saturating_sub(1) * 95 / 100)
        .copied()
        .unwrap_or(0.0);
    10.0 * power.max(1e-10).log10()
}

/// Tells one stretch of audio from another (FNV-1a).
pub fn fingerprint(audio: &[f32]) -> u64 {
    audio.iter().fold(0xcbf2_9ce4_8422_2325, |hash, sample| {
        (hash ^ u64::from(sample.to_bits())).wrapping_mul(0x0100_0000_01b3)
    })
}

/// Reads a 16 kHz mono WAV as floats in `[-1, 1]`, the only format models take.
pub fn read_wav(path: &Path) -> Result<Vec<f32>> {
    let failed = |reason: String| Error::Audio(format!("{}: {reason}", path.display()));
    let reader = WavReader::open(path).map_err(|error| failed(error.to_string()))?;
    let spec = reader.spec();
    if spec.sample_rate as usize != SAMPLE_RATE || spec.channels != 1 {
        return Err(failed(format!(
            "need 16 kHz mono, got {} Hz with {} channels; convert with \
             `afconvert -f WAVE -d LEI16@16000 -c 1 in.m4a out.wav`",
            spec.sample_rate, spec.channels
        )));
    }
    let samples: std::result::Result<Vec<f32>, hound::Error> = match (spec.sample_format, spec.bits_per_sample) {
        (SampleFormat::Int, 16) => reader
            .into_samples::<i16>()
            .map(|sample| sample.map(|value| f32::from(value) / 32768.0))
            .collect(),
        (SampleFormat::Float, 32) => reader.into_samples::<f32>().collect(),
        (format, bits) => {
            return Err(failed(format!(
                "need 16-bit integer or 32-bit float, got {bits}-bit {format:?}"
            )));
        }
    };
    samples.map_err(|error| failed(error.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use hound::{WavSpec, WavWriter};

    fn write(path: &Path, sample_rate: u32, channels: u16, samples: &[i16]) {
        let spec = WavSpec {
            channels,
            sample_rate,
            bits_per_sample: 16,
            sample_format: SampleFormat::Int,
        };
        let mut writer = WavWriter::create(path, spec).unwrap();
        for sample in samples {
            writer.write_sample(*sample).unwrap();
        }
        writer.finalize().unwrap();
    }

    #[test]
    fn reads_16_khz_mono_as_floats() {
        let path = std::env::temp_dir().join(format!("sawt-audio-{}.wav", std::process::id()));
        write(&path, 16_000, 1, &[0, 16384, -32768]);
        let samples = read_wav(&path).unwrap();
        std::fs::remove_file(&path).unwrap();
        assert_eq!(samples, vec![0.0, 0.5, -1.0]);
    }

    #[test]
    fn loudness_is_that_of_the_voice_not_of_the_pauses_or_a_click() {
        let mut pcm = vec![0.0; 9 * SAMPLE_RATE];
        pcm.extend((0..SAMPLE_RATE).map(|at| 0.1 * (at as f32 * 0.1).sin()));
        assert!((loudness(&pcm) - -23.0).abs() < 0.5, "{}", loudness(&pcm));
        pcm[100] = 1.0;
        assert!((loudness(&pcm) - -23.0).abs() < 0.5, "{}", loudness(&pcm));
        assert_eq!(loudness(&[0.0; 1000]), -100.0);
        assert_eq!(loudness(&[]), -100.0);
    }

    #[test]
    fn refuses_other_sample_rates_and_says_how_to_convert() {
        let path = std::env::temp_dir().join(format!("sawt-audio-rate-{}.wav", std::process::id()));
        write(&path, 44_100, 1, &[0]);
        let error = read_wav(&path).unwrap_err().to_string();
        std::fs::remove_file(&path).unwrap();
        assert!(error.contains("44100 Hz"), "{error}");
        assert!(error.contains("afconvert"), "{error}");
    }

    #[test]
    fn reports_a_missing_file() {
        assert!(matches!(
            read_wav(Path::new("/nonexistent/clip.wav")),
            Err(Error::Audio(_))
        ));
    }
}

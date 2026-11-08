//! Downloaded models on disk.
//!
//! A download lands in `<name>.part`, survives interruption, and is renamed
//! into place only after its SHA-256 matches the pinned digest, so a model file
//! at its final path is always complete. A file is never rewritten in place,
//! because the engine memory-maps it.

use std::fs::{self, File, OpenOptions, TryLockError};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::PathBuf;
use std::time::Duration;

use sha2::{Digest, Sha256};

use crate::catalog::{Artifact, Catalog, HUGGING_FACE, ModelEntry};
use crate::{Error, Result};

const BUFFER: usize = 1 << 20;

/// How long a download may go silent before it counts as lost. Without a limit,
/// a connection that dies without closing blocks forever, and Cancel with it.
const READ_TIMEOUT: Duration = Duration::from_secs(30);

/// Where sawt keeps its data. `SAWT_HOME` overrides the platform default.
pub fn data_dir() -> Result<PathBuf> {
    if let Some(home) = std::env::var_os("SAWT_HOME") {
        return Ok(PathBuf::from(home));
    }
    platform_data_dir()
        .map(|dir| dir.join("sawt"))
        .ok_or_else(|| Error::Io(io::Error::new(io::ErrorKind::NotFound, "no home directory")))
}

#[cfg(target_os = "macos")]
fn platform_data_dir() -> Option<PathBuf> {
    Some(PathBuf::from(std::env::var_os("HOME")?).join("Library/Application Support"))
}

#[cfg(target_os = "windows")]
fn platform_data_dir() -> Option<PathBuf> {
    std::env::var_os("APPDATA").map(PathBuf::from)
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
fn platform_data_dir() -> Option<PathBuf> {
    std::env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .or_else(|| Some(PathBuf::from(std::env::var_os("HOME")?).join(".local/share")))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Phase {
    Downloading,
    Verifying,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Progress {
    pub phase: Phase,
    pub done: u64,
    pub total: u64,
}

/// Receives progress; returning `false` cancels and keeps the partial file.
pub type OnProgress<'a> = dyn FnMut(Progress) -> bool + 'a;

#[derive(Debug, Clone)]
pub struct Store {
    root: PathBuf,
    base_url: String,
    read_timeout: Duration,
}

impl Store {
    pub fn open_default() -> Result<Self> {
        Ok(Self::at(data_dir()?.join("models")))
    }

    pub fn at(root: PathBuf) -> Self {
        Self {
            root,
            base_url: HUGGING_FACE.to_owned(),
            read_timeout: READ_TIMEOUT,
        }
    }

    /// Serves downloads from `base_url` instead of Hugging Face.
    pub fn with_base_url(mut self, base_url: &str) -> Self {
        self.base_url = base_url.to_owned();
        self
    }

    /// Replaces how long a download may go silent before it counts as lost.
    pub fn with_read_timeout(mut self, read_timeout: Duration) -> Self {
        self.read_timeout = read_timeout;
        self
    }

    pub fn path(&self, artifact: &Artifact) -> PathBuf {
        self.root.join(&artifact.filename)
    }

    fn part_path(&self, artifact: &Artifact) -> PathBuf {
        self.root.join(format!("{}.part", artifact.filename))
    }

    pub fn is_installed(&self, artifact: &Artifact) -> bool {
        fs::metadata(self.path(artifact)).is_ok_and(|meta| meta.len() == artifact.size_bytes)
    }

    /// Bytes of an unfinished download that the next attempt would keep. Zero
    /// once installed, and for a file larger than the model, which `fetch` drops.
    pub fn partial_bytes(&self, artifact: &Artifact) -> u64 {
        if self.is_installed(artifact) {
            return 0;
        }
        match fs::metadata(self.part_path(artifact)) {
            Ok(meta) if meta.len() <= artifact.size_bytes => meta.len(),
            _ => 0,
        }
    }

    /// Removes the model and any partial download of it.
    pub fn remove(&self, artifact: &Artifact) -> Result<()> {
        for path in [self.path(artifact), self.part_path(artifact)] {
            match fs::remove_file(path) {
                Err(error) if error.kind() != io::ErrorKind::NotFound => return Err(error.into()),
                _ => {}
            }
        }
        Ok(())
    }

    /// Installs a model and the silence-trimming model it runs behind. Progress
    /// is about the model asked for, so while the silence model comes first it
    /// reports where that model stands. Cancelling works throughout.
    pub fn install(&self, catalog: &Catalog, entry: &ModelEntry, on_progress: &mut OnProgress<'_>) -> Result<()> {
        let waiting = Progress {
            phase: Phase::Downloading,
            done: self.partial_bytes(&entry.artifact),
            total: entry.artifact.size_bytes,
        };
        match self.pull(&catalog.vad().artifact, &mut |_| on_progress(waiting)) {
            // Another model's install is already fetching it.
            Err(Error::Busy(_)) => {}
            result => {
                result?;
            }
        }
        self.pull(&entry.artifact, on_progress)?;
        Ok(())
    }

    /// Downloads and verifies `artifact`, resuming any partial file.
    pub fn pull(&self, artifact: &Artifact, on_progress: &mut OnProgress<'_>) -> Result<PathBuf> {
        let target = self.path(artifact);
        if self.is_installed(artifact) {
            return Ok(target);
        }
        fs::create_dir_all(&self.root)?;
        let part_path = self.part_path(artifact);
        let mut part = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(&part_path)?;
        match part.try_lock() {
            Ok(()) => {}
            Err(TryLockError::WouldBlock) => return Err(Error::Busy(artifact.filename.clone())),
            Err(TryLockError::Error(error)) => return Err(error.into()),
        }

        self.fetch(artifact, &mut part, on_progress)?;

        let actual = digest(&mut part, artifact.size_bytes, on_progress)?;
        if actual != artifact.sha256 {
            drop(part);
            fs::remove_file(&part_path)?;
            return Err(Error::Verification {
                file: artifact.filename.clone(),
                expected: artifact.sha256.clone(),
                actual,
            });
        }
        part.sync_all()?;
        drop(part);
        fs::rename(&part_path, &target)?;
        Ok(target)
    }

    fn fetch(&self, artifact: &Artifact, part: &mut File, on_progress: &mut OnProgress<'_>) -> Result<()> {
        let total = artifact.size_bytes;
        let mut have = part.metadata()?.len();
        if have > total {
            part.set_len(0)?;
            have = 0;
        }
        if have == total {
            return Ok(());
        }

        let agent: ureq::Agent = ureq::Agent::config_builder()
            .http_status_as_error(false)
            .timeout_connect(Some(Duration::from_secs(30)))
            .timeout_recv_response(Some(Duration::from_secs(30)))
            .timeout_per_read(Some(self.read_timeout))
            .build()
            .into();
        let url = artifact.url(&self.base_url);
        let mut request = agent.get(&url);
        if have > 0 {
            request = request.header("Range", format!("bytes={have}-"));
        }
        let response = request
            .call()
            .map_err(|error| Error::Download(format!("{url}: {error}")))?;
        let status = response.status().as_u16();
        match status {
            206 => {
                part.seek(SeekFrom::End(0))?;
            }
            200 => {
                part.set_len(0)?;
                part.seek(SeekFrom::Start(0))?;
                have = 0;
            }
            416 => {
                part.set_len(0)?;
                return Err(Error::Download(format!(
                    "{url}: the partial file was stale and has been discarded; try again"
                )));
            }
            status => return Err(Error::Download(format!("{url}: server returned HTTP {status}"))),
        }

        let mut body = response.into_body().into_reader();
        let mut buffer = vec![0; BUFFER];
        loop {
            let read = match body.read(&mut buffer) {
                Ok(0) => break,
                Ok(read) => read,
                Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                Err(error) => {
                    return Err(Error::Download(format!(
                        "connection lost, run again to resume: {error}"
                    )));
                }
            };
            have += read as u64;
            if have > total {
                part.set_len(0)?;
                return Err(Error::Download(format!(
                    "{url}: server sent more than the expected {total} bytes"
                )));
            }
            part.write_all(&buffer[..read])?;
            if !on_progress(Progress {
                phase: Phase::Downloading,
                done: have,
                total,
            }) {
                part.flush()?;
                return Err(Error::Cancelled);
            }
        }
        if have != total {
            return Err(Error::Download(format!(
                "connection ended at {have} of {total} bytes, run again to resume"
            )));
        }
        Ok(())
    }
}

fn digest(file: &mut File, total: u64, on_progress: &mut OnProgress<'_>) -> Result<String> {
    file.seek(SeekFrom::Start(0))?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0; BUFFER];
    let mut done = 0;
    loop {
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
        done += read as u64;
        if !on_progress(Progress {
            phase: Phase::Verifying,
            done,
            total,
        }) {
            return Err(Error::Cancelled);
        }
    }
    Ok(hex(&hasher.finalize()))
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::thread;
    use std::time::Instant;

    static NEXT_DIR: AtomicUsize = AtomicUsize::new(0);

    fn temp_dir() -> PathBuf {
        let id = NEXT_DIR.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("sawt-store-{}-{id}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn artifact(body: &[u8]) -> Artifact {
        Artifact {
            repository: "org/repo".to_owned(),
            revision: "rev".to_owned(),
            filename: "model.gguf".to_owned(),
            size_bytes: body.len() as u64,
            sha256: hex(&Sha256::digest(body)),
            license: "MIT".to_owned(),
        }
    }

    /// A one-request HTTP server that follows `Range` when `honor_range` is set.
    /// Sends `limit` bytes, then drops the connection. Returns the base URL.
    fn serve(body: Vec<u8>, limit: Option<usize>, honor_range: bool) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut request = Vec::new();
            let mut byte = [0];
            while !request.ends_with(b"\r\n\r\n") {
                if stream.read(&mut byte).unwrap() == 0 {
                    break;
                }
                request.push(byte[0]);
            }
            let request = String::from_utf8_lossy(&request).to_lowercase();
            let start = request
                .lines()
                .find_map(|line| line.strip_prefix("range: bytes="))
                .and_then(|range| range.trim_end_matches('-').parse::<usize>().ok())
                .filter(|_| honor_range);
            let (status, slice) = match start {
                Some(start) => ("206 Partial Content", &body[start..]),
                None => ("200 OK", &body[..]),
            };
            let head = format!(
                "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                slice.len()
            );
            stream.write_all(head.as_bytes()).unwrap();
            let sent = limit.unwrap_or(slice.len()).min(slice.len());
            let _ = stream.write_all(&slice[..sent]);
        });
        format!("http://{address}")
    }

    #[test]
    fn downloads_verifies_and_installs() {
        let body = vec![7; 300_000];
        let artifact = artifact(&body);
        let store = Store::at(temp_dir()).with_base_url(&serve(body.clone(), None, true));
        let path = store.pull(&artifact, &mut |_| true).unwrap();
        assert_eq!(fs::read(path).unwrap(), body);
        assert!(store.is_installed(&artifact));
        assert!(!store.part_path(&artifact).exists());
    }

    #[test]
    fn an_interrupted_download_keeps_its_bytes_and_resumes() {
        let body: Vec<u8> = (0..300_000u32).map(|value| value as u8).collect();
        let artifact = artifact(&body);
        let root = temp_dir();
        let dropped = Store::at(root.clone()).with_base_url(&serve(body.clone(), Some(100_000), true));
        let error = dropped.pull(&artifact, &mut |_| true).unwrap_err();
        assert!(error.to_string().contains("resume"), "{error}");
        assert!(!dropped.is_installed(&artifact));
        let kept = fs::metadata(dropped.part_path(&artifact)).unwrap().len();
        assert!(kept > 0 && kept < body.len() as u64, "kept {kept}");

        // Sends only what's missing, so starting over can't finish the file.
        let missing = body.len() - kept as usize;
        let resumed = Store::at(root).with_base_url(&serve(body.clone(), Some(missing), true));
        let path = resumed.pull(&artifact, &mut |_| true).unwrap();
        assert_eq!(fs::read(path).unwrap(), body);
    }

    #[test]
    fn a_server_that_ignores_range_restarts_cleanly() {
        let body: Vec<u8> = (0..50_000u32).map(|value| value as u8).collect();
        let artifact = artifact(&body);
        let store = Store::at(temp_dir()).with_base_url(&serve(body.clone(), None, false));
        fs::create_dir_all(&store.root).unwrap();
        fs::write(store.part_path(&artifact), vec![9; 1_000]).unwrap();
        let path = store.pull(&artifact, &mut |_| true).unwrap();
        assert_eq!(fs::read(path).unwrap(), body);
    }

    #[test]
    fn a_tampered_download_never_reaches_the_final_path() {
        let body = vec![1; 10_000];
        let mut artifact = artifact(&body);
        artifact.sha256 = "0".repeat(64);
        let store = Store::at(temp_dir()).with_base_url(&serve(body, None, true));
        let error = store.pull(&artifact, &mut |_| true).unwrap_err();
        assert!(matches!(error, Error::Verification { .. }), "{error}");
        assert!(!store.path(&artifact).exists());
        assert!(!store.part_path(&artifact).exists());
    }

    #[test]
    fn a_stalled_connection_fails_instead_of_hanging() {
        let total = 100_000;
        let body = vec![4; total];
        let artifact = artifact(&body);
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut request = [0; 1024];
            let _ = stream.read(&mut request);
            stream
                .write_all(format!("HTTP/1.1 200 OK\r\nContent-Length: {total}\r\n\r\n").as_bytes())
                .unwrap();
            stream.write_all(&[4; 1_000]).unwrap();
            // Keeps the socket open and silent, like a network that went away.
            // Bounded so that a regression fails the assertion below, not CI.
            thread::sleep(Duration::from_secs(5));
        });
        let store = Store::at(temp_dir())
            .with_base_url(&format!("http://{address}"))
            .with_read_timeout(Duration::from_millis(300));

        let started = Instant::now();
        let error = store.pull(&artifact, &mut |_| true).unwrap_err();

        assert!(
            started.elapsed() < Duration::from_secs(3),
            "took {:?}",
            started.elapsed()
        );
        assert!(error.to_string().contains("resume"), "{error}");
        assert_eq!(fs::metadata(store.part_path(&artifact)).unwrap().len(), 1_000);
    }

    #[test]
    fn another_install_fetching_the_silence_model_does_not_block_this_one() {
        let catalog = Catalog::bundled();
        let entry = catalog.model("parakeet-tdt-ctc-110m").unwrap();
        let store = Store::at(temp_dir());
        File::create(store.path(&entry.artifact))
            .unwrap()
            .set_len(entry.artifact.size_bytes)
            .unwrap();
        let in_progress = File::create(store.part_path(&catalog.vad().artifact)).unwrap();
        in_progress.lock().unwrap();

        store.install(&catalog, entry, &mut |_| true).unwrap();
    }

    #[test]
    fn the_silence_model_does_not_pass_as_progress_on_the_chosen_model() {
        let catalog = Catalog::bundled();
        let entry = catalog.model("parakeet-tdt-ctc-110m").unwrap();
        let silence = vec![0; catalog.vad().artifact.size_bytes as usize];
        let store = Store::at(temp_dir()).with_base_url(&serve(silence, None, true));
        fs::write(store.part_path(&entry.artifact), [0; 1234]).unwrap();

        let mut updates = Vec::new();
        // These bytes aren't the real silence model, so it stops at verifying them.
        let error = store
            .install(&catalog, entry, &mut |update| {
                updates.push(update);
                true
            })
            .unwrap_err();

        assert!(matches!(error, Error::Verification { .. }), "{error}");
        let waiting = Progress {
            phase: Phase::Downloading,
            done: 1234,
            total: entry.artifact.size_bytes,
        };
        assert!(!updates.is_empty(), "no updates, so nothing could cancel");
        assert!(updates.iter().all(|update| *update == waiting), "{updates:?}");
    }

    #[test]
    fn cancelling_during_the_silence_model_stops_the_install() {
        let catalog = Catalog::bundled();
        let entry = catalog.model("parakeet-tdt-ctc-110m").unwrap();
        let silence = vec![0; catalog.vad().artifact.size_bytes as usize];
        let store = Store::at(temp_dir()).with_base_url(&serve(silence, None, true));
        let error = store.install(&catalog, entry, &mut |_| false).unwrap_err();
        assert!(matches!(error, Error::Cancelled), "{error}");
    }

    #[test]
    fn an_http_error_is_reported_with_the_url() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut buffer = [0; 1024];
            let _ = stream.read(&mut buffer);
            let _ = stream.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        });
        let body = vec![1; 10];
        let store = Store::at(temp_dir()).with_base_url(&format!("http://{address}"));
        let error = store.pull(&artifact(&body), &mut |_| true).unwrap_err().to_string();
        assert!(error.contains("404") && error.contains("model.gguf"), "{error}");
    }

    #[test]
    fn remove_deletes_the_model_and_its_partial_file() {
        let body = vec![5; 100];
        let artifact = artifact(&body);
        let store = Store::at(temp_dir());
        fs::write(store.path(&artifact), &body).unwrap();
        fs::write(store.part_path(&artifact), b"x").unwrap();
        store.remove(&artifact).unwrap();
        assert!(!store.path(&artifact).exists());
        assert!(!store.part_path(&artifact).exists());
        store.remove(&artifact).unwrap();
    }

    #[test]
    fn partial_bytes_reports_only_what_the_next_attempt_keeps() {
        let artifact = artifact(&[5; 100]);
        let store = Store::at(temp_dir());
        assert_eq!(store.partial_bytes(&artifact), 0);

        fs::write(store.part_path(&artifact), [0; 40]).unwrap();
        assert_eq!(store.partial_bytes(&artifact), 40);

        fs::write(store.part_path(&artifact), [0; 100]).unwrap();
        assert_eq!(store.partial_bytes(&artifact), 100);

        fs::write(store.part_path(&artifact), [0; 101]).unwrap();
        assert_eq!(store.partial_bytes(&artifact), 0);

        fs::write(store.part_path(&artifact), [0; 40]).unwrap();
        fs::write(store.path(&artifact), [5; 100]).unwrap();
        assert_eq!(store.partial_bytes(&artifact), 0);
    }

    #[test]
    fn a_complete_partial_file_installs_with_no_network() {
        let body = vec![6; 100];
        let artifact = artifact(&body);
        // Nothing listens here, so any request would fail the pull.
        let store = Store::at(temp_dir()).with_base_url("http://127.0.0.1:9");
        fs::write(store.part_path(&artifact), &body).unwrap();
        let path = store.pull(&artifact, &mut |_| true).unwrap();
        assert_eq!(fs::read(path).unwrap(), body);
    }

    #[test]
    fn a_partial_file_larger_than_the_model_is_dropped_and_downloaded_again() {
        let body = vec![8; 100];
        let artifact = artifact(&body);
        let store = Store::at(temp_dir()).with_base_url(&serve(body.clone(), None, true));
        fs::write(store.part_path(&artifact), [0; 101]).unwrap();
        let path = store.pull(&artifact, &mut |_| true).unwrap();
        assert_eq!(fs::read(path).unwrap(), body);
    }

    #[test]
    fn a_cancelled_download_keeps_its_bytes_and_a_later_pull_finishes_it() {
        let body: Vec<u8> = (0..4 * BUFFER as u32).map(|value| value as u8).collect();
        let artifact = artifact(&body);
        let root = temp_dir();
        let store = Store::at(root.clone()).with_base_url(&serve(body.clone(), None, true));
        let mut done = 0;
        let error = store
            .pull(&artifact, &mut |progress| {
                done = progress.done;
                false
            })
            .unwrap_err();
        assert!(matches!(error, Error::Cancelled), "{error}");
        assert!(done > 0 && done < body.len() as u64, "kept {done}");
        assert_eq!(store.partial_bytes(&artifact), done);
        assert!(!store.is_installed(&artifact));

        // Sends only what's missing, so starting over can't finish the file.
        let missing = body.len() - done as usize;
        let resumed = Store::at(root).with_base_url(&serve(body.clone(), Some(missing), true));
        let path = resumed.pull(&artifact, &mut |_| true).unwrap();
        assert_eq!(fs::read(path).unwrap(), body);
        assert_eq!(resumed.partial_bytes(&artifact), 0);
    }

    #[test]
    fn a_file_of_the_wrong_size_is_not_installed() {
        let artifact = artifact(&[5; 100]);
        let store = Store::at(temp_dir());
        fs::write(store.path(&artifact), b"short").unwrap();
        assert!(!store.is_installed(&artifact));
    }
}

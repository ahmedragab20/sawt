//! Runs in its own process because it points `SAWT_HOME` at a temporary folder.

use std::ffi::CStr;
use std::fs;
use std::ptr;

use sawt_core::catalog::Catalog;
use sawt_core::ffi::{sawt_catalog_json, sawt_string_free};

#[test]
fn the_listing_reports_a_partial_download_so_a_shell_can_offer_resume() {
    let home = std::env::temp_dir().join(format!("sawt-catalog-json-{}", std::process::id()));
    let _ = fs::remove_dir_all(&home);
    fs::create_dir_all(home.join("models")).unwrap();
    // SAFETY: this is the only test in this binary, so nothing reads the
    // environment at the same time.
    unsafe { std::env::set_var("SAWT_HOME", &home) };

    let catalog = Catalog::bundled();
    let entry = catalog.model("parakeet-tdt-ctc-110m").unwrap();
    let part = format!("{}.part", entry.artifact.filename);
    fs::write(home.join("models").join(part), vec![0; 1234]).unwrap();

    // SAFETY: a null error slot is allowed.
    let json = unsafe { sawt_catalog_json(ptr::null_mut()) };
    assert!(!json.is_null());
    // SAFETY: returned non-null by this library.
    let text = unsafe { CStr::from_ptr(json) }.to_str().unwrap().to_owned();
    // SAFETY: returned by this library and not yet freed.
    unsafe { sawt_string_free(json) };
    fs::remove_dir_all(&home).unwrap();

    let value: serde_json::Value = serde_json::from_str(&text).unwrap();
    let models = value["models"].as_array().unwrap();
    let listed = models.iter().find(|model| model["id"] == entry.id.as_str()).unwrap();
    assert_eq!(listed["partial_bytes"], 1234);
    assert_eq!(listed["installed"], false);
    let others = models.iter().filter(|model| model["id"] != entry.id.as_str());
    assert!(others.into_iter().all(|model| model["partial_bytes"] == 0));
}

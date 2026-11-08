//! ggml's Metal code checks the OS version at run time, because the app targets
//! macOS 14. That check lives in clang's runtime library, which rustc doesn't
//! link. The app gets it from Swift's linker, so this only affects `sawt` and
//! the tests; a static library has no link step.

use std::process::Command;

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("macos") {
        return;
    }
    let output = Command::new("clang")
        .arg("--print-runtime-dir")
        .output()
        .expect("clang should be installed, since transcribe-cpp builds with it");
    let directory = String::from_utf8(output.stdout).expect("clang printed a path");
    println!("cargo:rustc-link-arg={}/libclang_rt.osx.a", directory.trim());
}

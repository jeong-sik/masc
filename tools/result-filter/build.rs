//! Builds the filter module and compiles it for the target, so the program
//! starts without a compiler. It also collects the license texts of every
//! package in the program, which `--licenses` prints.
use std::{collections::BTreeMap, env, fs, path::Path, path::PathBuf, process::Command};

include!("engine.rs");

/// The name, version, license and license files of each package a manifest
/// locks.
fn licenses(manifest: &str, all: &mut BTreeMap<String, String>) {
    let output = Command::new(env::var("CARGO").unwrap())
        .args(["metadata", "--format-version", "1", "--locked", "--manifest-path", manifest])
        .output()
        .expect("cargo runs");
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    let metadata: serde_json::Value = serde_json::from_slice(&output.stdout).unwrap();
    for package in metadata["packages"].as_array().unwrap() {
        if package["source"].is_null() {
            continue;
        }
        let text = |field: &str| package[field].as_str().unwrap_or("not stated").to_owned();
        let directory = Path::new(package["manifest_path"].as_str().unwrap()).parent().unwrap();
        let mut files: Vec<PathBuf> = fs::read_dir(directory).unwrap().map(|entry| entry.unwrap().path()).collect();
        files.sort();
        let mut notice = format!("==== {} {} ({})\n", text("name"), text("version"), text("license"));
        for file in files {
            let name = file.file_name().unwrap().to_string_lossy().to_uppercase();
            let names_a_license = ["LICENSE", "LICENCE", "COPYING", "NOTICE"].iter().any(|start| name.starts_with(start));
            if names_a_license && file.is_file() {
                notice += &format!("---- {name}\n{}\n", String::from_utf8_lossy(&fs::read(&file).unwrap()));
            }
        }
        all.insert(format!("{} {}", text("name"), text("version")), notice);
    }
}

fn main() {
    for path in ["build.rs", "engine.rs", "module/src", "module/Cargo.toml", "module/Cargo.lock", "Cargo.lock"] {
        println!("cargo:rerun-if-changed={path}");
    }
    let out = PathBuf::from(env::var("OUT_DIR").unwrap());
    let target = env::var("TARGET").unwrap();
    println!("cargo:rustc-env=FILTER_TARGET={target}");
    let built = Command::new(env::var("CARGO").unwrap())
        .args(["build", "--release", "--locked", "--target", "wasm32-unknown-unknown"])
        .args(["--manifest-path", "module/Cargo.toml", "--target-dir"])
        .arg(out.join("module"))
        .env_remove("CARGO_ENCODED_RUSTFLAGS")
        .status()
        .expect("cargo runs");
    assert!(built.success(), "the filter module does not build");
    let wasm = fs::read(out.join("module/wasm32-unknown-unknown/release/result_filter.wasm")).unwrap();
    let native = engine(&target).unwrap().precompile_module(&wasm).unwrap();
    fs::write(out.join("filter.cwasm"), native).unwrap();
    let mut all = BTreeMap::new();
    licenses("Cargo.toml", &mut all);
    licenses("module/Cargo.toml", &mut all);
    fs::write(out.join("licenses.txt"), all.into_values().collect::<Vec<_>>().join("\n")).unwrap();
}

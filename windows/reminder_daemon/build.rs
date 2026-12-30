use std::{env, fs, path::PathBuf};

/// Version comes from XINGJI_VERSION / XINGJI_BUILD (set by tool/build.ps1),
/// falling back to `version: x.y.z+n` in the Flutter pubspec.
fn version() -> (String, String) {
    let from_env = env::var("XINGJI_VERSION").ok().filter(|v| !v.is_empty());
    let build_env = env::var("XINGJI_BUILD").ok().filter(|v| !v.is_empty());
    if let (Some(v), Some(b)) = (&from_env, &build_env) {
        return (v.clone(), b.clone());
    }
    let pubspec = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap()).join("../../pubspec.yaml");
    println!("cargo:rerun-if-changed={}", pubspec.display());
    let mut version = from_env.unwrap_or_else(|| "0.0.0".into());
    let mut build = build_env.unwrap_or_else(|| "0".into());
    if let Ok(text) = fs::read_to_string(&pubspec) {
        if let Some(line) = text.lines().find(|l| l.starts_with("version:")) {
            let value = line["version:".len()..].trim();
            let mut parts = value.splitn(2, '+');
            if let Some(v) = parts.next() {
                version = v.trim().to_string();
            }
            if let Some(b) = parts.next() {
                build = b.trim().to_string();
            }
        }
    }
    (version, build)
}

fn find_rc_exe() -> PathBuf {
    if let Ok(explicit) = env::var("XINGJI_RC").or_else(|_| env::var("RC")) {
        let p = PathBuf::from(explicit);
        if p.is_file() {
            return p;
        }
    }
    let mut sdk_roots = Vec::new();
    if let Ok(sdk) = env::var("WindowsSdkDir") {
        sdk_roots.push(PathBuf::from(sdk).join("bin"));
    }
    for base in [
        r"C:\Program Files (x86)\Windows Kits\10\bin",
        r"C:\Program Files\Windows Kits\10\bin",
        r"D:\Windows Kits\10\bin",
    ] {
        sdk_roots.push(PathBuf::from(base));
    }
    for root in sdk_roots {
        if let Ok(entries) = fs::read_dir(&root) {
            let mut versions: Vec<PathBuf> = entries
                .filter_map(|e| e.ok().map(|e| e.path()))
                .filter(|p| p.is_dir())
                .collect();
            versions.sort();
            for ver in versions.into_iter().rev() {
                let candidate = ver.join("x64/rc.exe");
                if candidate.is_file() {
                    return candidate;
                }
            }
        }
    }
    PathBuf::from("rc.exe")
}

fn main() {
    println!("cargo:rerun-if-env-changed=XINGJI_VERSION");
    println!("cargo:rerun-if-env-changed=XINGJI_BUILD");
    println!("cargo:rerun-if-env-changed=XINGJI_RC");
    println!("cargo:rerun-if-env-changed=RC");
    println!("cargo:rerun-if-changed=reminder.rc");
    println!("cargo:rerun-if-changed=reminder.exe.manifest");
    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    let (version, build) = version();
    let mut numbers: Vec<String> = version
        .split('.')
        .map(|p| p.chars().take_while(|c| c.is_ascii_digit()).collect::<String>())
        .map(|p| if p.is_empty() { "0".into() } else { p })
        .collect();
    numbers.resize(3, "0".into());
    numbers.push(if build.chars().all(|c| c.is_ascii_digit()) && !build.is_empty() {
        build.clone()
    } else {
        "0".into()
    });

    let root = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let escape = |p: PathBuf| p.display().to_string().replace('\\', "/");
    let template = fs::read_to_string(root.join("reminder.rc")).expect("reminder.rc");
    let generated = template
        .replace("@ICON@", &escape(root.join("../runner/resources/app_icon.ico")))
        .replace("@MANIFEST@", &escape(root.join("reminder.exe.manifest")))
        .replace("@VERSION_NUM@", &numbers.join(","))
        .replace("@VERSION_STR@", &format!("{version}.{build}"));
    let out = PathBuf::from(env::var("OUT_DIR").unwrap()).join("reminder_generated.rc");
    fs::write(&out, generated).expect("write generated rc");
    // Compile the resource script with the toolchain's own tool (no extra crates).
    // A missing compiler only drops metadata/icon, so `cargo test` still works;
    // tool/build.ps1 runs inside the VS environment where rc.exe is available.
    let msvc = env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc");
    let release = env::var("PROFILE").as_deref() == Ok("release");
    let object = PathBuf::from(env::var("OUT_DIR").unwrap()).join(if msvc { "reminder.res" } else { "reminder_res.o" });
    let status = if msvc {
        let rc = find_rc_exe();
        std::process::Command::new(&rc).arg("/nologo").arg(format!("/fo{}", object.display())).arg(&out).status()
    } else {
        std::process::Command::new("windres").arg("-i").arg(&out).arg("-o").arg(&object).args(["-O", "coff", "--codepage=65001"]).status()
    };
    match status {
        Ok(s) if s.success() => println!("cargo:rustc-link-arg-bins={}", object.display()),
        other => {
            if release {
                panic!("resource compiler failed for xingji_reminder.exe ({other:?})");
            }
            println!("cargo:warning=resource compiler unavailable; xingji_reminder.exe will have no version info");
        }
    }
}

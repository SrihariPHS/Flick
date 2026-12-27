// Embeds the icon, manifest and version information. Only a Windows host has the resource
// compiler, so a cross-check from another OS skips it, unless FLICK_WINDRES names one that
// stands in for it. Without the manifest the program doesn't start. The resource script is written with
// the version filled in, because rc.exe can't take a quoted string as a define.
fn main() {
    println!("cargo:rerun-if-changed=res");
    let target = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    let host = std::env::var("HOST").unwrap_or_default();
    println!("cargo:rerun-if-env-changed=FLICK_WINDRES");
    let windres = std::env::var("FLICK_WINDRES").ok();
    if target != "windows" || !host.contains("windows") && windres.is_none() {
        return;
    }
    let v = env!("CARGO_PKG_VERSION");
    let mut parts = v.split('.').map(|p| p.parse::<u32>().unwrap_or(0));
    let (a, b, c) = (parts.next().unwrap_or(0), parts.next().unwrap_or(0), parts.next().unwrap_or(0));
    let res = std::path::Path::new(&std::env::var("CARGO_MANIFEST_DIR").unwrap()).join("res");
    let template = std::fs::read_to_string(res.join("flick.rc")).unwrap();
    let path = |name: &str| res.join(name).display().to_string().replace('\\', "\\\\");
    let script = template
        .replace("FLICK_ICON", &format!("\"{}\"", path("flick.ico")))
        .replace("FLICK_MANIFEST", &format!("\"{}\"", path("app.manifest")))
        .replace("FLICK_VS", &format!("\"{v}\""))
        .replace("FLICK_V1", &a.to_string())
        .replace("FLICK_V2", &b.to_string())
        .replace("FLICK_V3", &c.to_string());
    let out = std::path::Path::new(&std::env::var("OUT_DIR").unwrap()).join("flick.rc");
    std::fs::write(&out, script).unwrap();
    if let Some(tool) = windres {
        let object = out.with_extension("o");
        assert!(std::process::Command::new(tool).arg("-c65001").arg(&out).arg("-O").arg("coff").arg("-o").arg(&object).status().unwrap().success());
        println!("cargo:rustc-link-arg-bins={}", object.display());
        return;
    }
    embed_resource::compile(&out, embed_resource::NONE).manifest_required().unwrap();
}

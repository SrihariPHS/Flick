// Embeds the icon, manifest and version information. Only a Windows host has the resource
// compiler, so a cross-check from another OS skips it.
fn main() {
    println!("cargo:rerun-if-changed=res");
    let target = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    let host = std::env::var("HOST").unwrap_or_default();
    if target != "windows" || !host.contains("windows") {
        return;
    }
    let v = env!("CARGO_PKG_VERSION");
    let mut parts = v.split('.').map(|p| p.parse::<u32>().unwrap_or(0));
    let (a, b, c) = (parts.next().unwrap_or(0), parts.next().unwrap_or(0), parts.next().unwrap_or(0));
    embed_resource::compile("res/flick.rc", [format!("FLICK_V1={a}"), format!("FLICK_V2={b}"), format!("FLICK_V3={c}"), format!("FLICK_VS=\\\"{v}\\\"")])
        .manifest_required()
        .unwrap();
}

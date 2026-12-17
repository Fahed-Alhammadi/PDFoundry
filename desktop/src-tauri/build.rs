fn main() {
    // The window may call only these commands (capabilities/default.json grants them).
    tauri_build::try_build(
        tauri_build::Attributes::new().app_manifest(tauri_build::AppManifest::new().commands(&[
            "call",
            "read_bytes",
            "open_document",
            "save_bytes",
            "save_as_bytes",
            "pick",
            "write_recovery_bytes",
            "add_signature_bytes",
            "save_parts_bytes",
            "recover_bytes",
            "signatures_bytes",
        ])),
    )
    .expect("failed to run tauri-build");
}

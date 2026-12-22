// Shared by build.rs and src/main.rs: a precompiled module loads only in an
// engine of the same settings.
fn engine(target: &str) -> wasmtime::Result<wasmtime::Engine> {
    let mut config = wasmtime::Config::new();
    config.consume_fuel(true);
    // Named, so the code is for any machine of the target and not for the
    // processor that built it.
    config.target(target)?;
    wasmtime::Engine::new(&config)
}

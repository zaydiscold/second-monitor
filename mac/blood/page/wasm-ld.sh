#!/bin/sh
# Blood needs wasm-ld. The one inside a Rust toolchain does the job.
for ld in "$HOME"/.rustup/toolchains/*/lib/rustlib/*/bin/rust-lld; do :; done
[ -x "$ld" ] && exec "$ld" -flavor wasm "$@"
exec wasm-ld "$@"

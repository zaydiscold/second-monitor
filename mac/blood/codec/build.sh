#!/bin/sh
# Builds both ends: native/codec.dylib with codec.h, and wasm/codec.wasm for the page.
set -e
cd "$(dirname "$0")"
blood=${BLOOD:-$(command -v blood || echo "$HOME/.blood/bin/blood")}
"$blood" build native --emit cdylib --emit-header native/codec.h -o native/codec.dylib
BLOOD_WASM_LD=${BLOOD_WASM_LD:-$PWD/wasm/wasm-ld.sh} "$blood" build wasm --target wasm32-unknown-unknown --emit cdylib -o wasm/codec.wasm

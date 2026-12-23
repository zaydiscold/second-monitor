#!/bin/sh
# Builds unpack.wasm, the part of the page that is written in Blood.
set -e
cd "$(dirname "$0")"
blood=${BLOOD:-$(command -v blood || echo "$HOME/.blood/bin/blood")}
BLOOD_WASM_LD=${BLOOD_WASM_LD:-$PWD/wasm-ld.sh} "$blood" build . --target wasm32-unknown-unknown --emit cdylib -o unpack.wasm

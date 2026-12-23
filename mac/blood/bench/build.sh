#!/bin/sh
# Builds the judge, the Blood packer and its C twin.
set -e
cd "$(dirname "$0")"
blood=${BLOOD:-$HOME/.blood/bin/blood}
L=$(brew --prefix libdeflate)
clang -O3 -mcpu=apple-m1 -Wall judge.c -o judge -I"$L/include" -L"$L/lib" -ldeflate -lz -lcompression -framework Accelerate
clang -O3 -mcpu=native -Wall -dynamiclib twin.c -o twin.dylib
(cd ../tiles && "$blood" build tiles --emit cdylib --emit-header ../bench/tiles.h -o ../bench/tiles.dylib)
sed 's/^namespace tiles/namespace stdbench/' ../tiles/convert.blood > stdlib/convert.blood
(cd stdlib && "$blood" build . --emit cdylib --emit-header ../stdbench.h -o ../stdbench.dylib)
for level in 1 6; do
    clang -O3 -Wall -dynamiclib adapter.c -DLEVEL=$level stdbench.dylib -Wl,-rpath,@loader_path -o std$level.dylib
done
clang -O3 -Wall -fblocks threads.c tiles.dylib -Wl,-rpath,@loader_path -lz -o threads
clang -O3 -Wall verify.c tiles.dylib -Wl,-rpath,@loader_path -lz -o verify
clang -O2 -w fuzz.c -o fuzz -I"$L/include" -L"$L/lib" -ldeflate -lz -lcompression
clang -O2 -w -fblocks stack.c -o stack -lz

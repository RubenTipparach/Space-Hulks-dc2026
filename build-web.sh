#!/usr/bin/env bash
set -euo pipefail

echo "[BUILD] Drake's Void (WASM)..."

# Check for emcc
if ! command -v emcc &>/dev/null; then
    echo "[!] emcc not found. Please install Emscripten SDK:"
    echo "    https://emscripten.org/docs/getting_started/downloads.html"
    echo "    Then run: emsdk activate latest"
    exit 1
fi

# Download dependencies if missing
if [ ! -d "third_party/sokol" ] || [ ! -d "third_party/stb" ] || [ ! -d "third_party/minimp3" ]; then
    echo "[INFO] Downloading dependencies..."
    mkdir -p third_party/sokol third_party/stb third_party/minimp3
    curl -sL -o third_party/sokol/sokol_app.h  https://raw.githubusercontent.com/floooh/sokol/a37bf6106fc5ca8638b97d66eb59ff7d5ae209a9/sokol_app.h
    curl -sL -o third_party/sokol/sokol_gfx.h  https://raw.githubusercontent.com/floooh/sokol/a37bf6106fc5ca8638b97d66eb59ff7d5ae209a9/sokol_gfx.h
    curl -sL -o third_party/sokol/sokol_glue.h https://raw.githubusercontent.com/floooh/sokol/a37bf6106fc5ca8638b97d66eb59ff7d5ae209a9/sokol_glue.h
    curl -sL -o third_party/sokol/sokol_log.h  https://raw.githubusercontent.com/floooh/sokol/a37bf6106fc5ca8638b97d66eb59ff7d5ae209a9/sokol_log.h
    curl -sL -o third_party/sokol/sokol_audio.h https://raw.githubusercontent.com/floooh/sokol/a37bf6106fc5ca8638b97d66eb59ff7d5ae209a9/sokol_audio.h
    curl -sL -o third_party/stb/stb_image.h    https://raw.githubusercontent.com/nothings/stb/21866938dc8288aec83f31bb02e655a0d3847cd7/stb_image.h
    curl -sL -o third_party/stb/stb_image_write.h https://raw.githubusercontent.com/nothings/stb/21866938dc8288aec83f31bb02e655a0d3847cd7/stb_image_write.h
    curl -sL -o third_party/minimp3/minimp3.h     https://raw.githubusercontent.com/lieff/minimp3/1e6bba12c4e0a9dbe6f6df3f2b63948afd408a13/minimp3.h
    curl -sL -o third_party/minimp3/minimp3_ex.h  https://raw.githubusercontent.com/lieff/minimp3/1e6bba12c4e0a9dbe6f6df3f2b63948afd408a13/minimp3_ex.h
    echo "[OK] Dependencies downloaded."
fi

mkdir -p build/web

emcc -O2 -std=gnu99 \
    -msimd128 \
    -s USE_WEBGL2=1 \
    -s WASM=1 \
    -s ALLOW_MEMORY_GROWTH=1 \
    -s TOTAL_MEMORY=67108864 \
    -s STACK_SIZE=1048576 \
    -I src \
    -I third_party \
    --preload-file assets \
    --preload-file config \
    --preload-file levels \
    src/sr_main.c \
    src/sr_raster.c \
    src/sr_texture.c \
    src/sr_gif.c \
    -o build/web/index.html \
    --shell-file web/shell.html

if [ $? -ne 0 ]; then
    echo "[FAIL] WASM build failed."
    exit 1
fi

echo "[OK] WASM build succeeded."
echo "[INFO] Output in build/web/"
echo "[INFO] Serve locally with: python3 -m http.server 8000 -d build/web"

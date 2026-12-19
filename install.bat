@echo off
setlocal

echo ============================================
echo  StarRaster - Install Dependencies
echo ============================================
echo.

:: Check for gcc
where gcc >nul 2>&1
if %errorlevel% neq 0 (
    echo [!] gcc not found. Please install MinGW-w64 or MSYS2.
    echo     https://www.msys2.org/
    echo     After install: pacman -S mingw-w64-ucrt-x86_64-gcc
    pause
    exit /b 1
)
echo [OK] gcc found

:: Create directories
if not exist "third_party\sokol" mkdir "third_party\sokol"
if not exist "third_party\stb"   mkdir "third_party\stb"
if not exist "build"             mkdir "build"

:: Download sokol headers
echo.
echo Downloading sokol headers...
curl -sL -o "third_party\sokol\sokol_app.h"  "https://raw.githubusercontent.com/floooh/sokol/a37bf6106fc5ca8638b97d66eb59ff7d5ae209a9/sokol_app.h"
curl -sL -o "third_party\sokol\sokol_gfx.h"  "https://raw.githubusercontent.com/floooh/sokol/a37bf6106fc5ca8638b97d66eb59ff7d5ae209a9/sokol_gfx.h"
curl -sL -o "third_party\sokol\sokol_glue.h"  "https://raw.githubusercontent.com/floooh/sokol/a37bf6106fc5ca8638b97d66eb59ff7d5ae209a9/sokol_glue.h"
curl -sL -o "third_party\sokol\sokol_log.h"   "https://raw.githubusercontent.com/floooh/sokol/a37bf6106fc5ca8638b97d66eb59ff7d5ae209a9/sokol_log.h"
curl -sL -o "third_party\sokol\sokol_audio.h" "https://raw.githubusercontent.com/floooh/sokol/a37bf6106fc5ca8638b97d66eb59ff7d5ae209a9/sokol_audio.h"

:: Verify downloads
for %%f in (sokol_app.h sokol_gfx.h sokol_glue.h sokol_log.h sokol_audio.h) do (
    if not exist "third_party\sokol\%%f" (
        echo [FAIL] Failed to download %%f
        exit /b 1
    )
)
echo [OK] sokol headers downloaded

:: Download stb headers
echo.
echo Downloading stb headers...
curl -sL -o "third_party\stb\stb_image.h" "https://raw.githubusercontent.com/nothings/stb/21866938dc8288aec83f31bb02e655a0d3847cd7/stb_image.h"
if not exist "third_party\stb\stb_image.h" (
    echo [FAIL] Failed to download stb_image.h
    exit /b 1
)
curl -sL -o "third_party\stb\stb_image_write.h" "https://raw.githubusercontent.com/nothings/stb/21866938dc8288aec83f31bb02e655a0d3847cd7/stb_image_write.h"
if not exist "third_party\stb\stb_image_write.h" (
    echo [FAIL] Failed to download stb_image_write.h
    exit /b 1
)
echo [OK] stb headers downloaded

:: Download minimp3
echo.
echo Downloading minimp3...
if not exist "third_party\minimp3" mkdir "third_party\minimp3"
curl -sL -o "third_party\minimp3\minimp3.h"    "https://raw.githubusercontent.com/lieff/minimp3/1e6bba12c4e0a9dbe6f6df3f2b63948afd408a13/minimp3.h"
curl -sL -o "third_party\minimp3\minimp3_ex.h" "https://raw.githubusercontent.com/lieff/minimp3/1e6bba12c4e0a9dbe6f6df3f2b63948afd408a13/minimp3_ex.h"
for %%f in (minimp3.h minimp3_ex.h) do (
    if not exist "third_party\minimp3\%%f" (
        echo [FAIL] Failed to download %%f
        exit /b 1
    )
)
echo [OK] minimp3 downloaded

echo.
echo ============================================
echo  All dependencies installed successfully!
echo  Run build-run.bat to build and run.
echo ============================================
pause

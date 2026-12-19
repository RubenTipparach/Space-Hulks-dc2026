//! Drake's Void build, driven by the Zig toolchain.
//!
//!   zig build run                    build and run the native game
//!   zig build test                   C vs Zig rasterizer parity test
//!   zig build web                    WASM build into zig-out/web (needs emcc on PATH)
//!   zig build run -Draster=c         use the original C rasterizer instead of the Zig port
//!
//! The game is being ported from C to Zig one module at a time. C and Zig
//! modules link into the same binary through the C ABI, so the game keeps
//! working at every step. Ported so far: src/sr_raster.c -> src/zig/raster.zig.
//!
//! Third-party C headers (sokol, stb, minimp3) are pinned in build.zig.zon,
//! so no install script is needed.

const std = @import("std");

const RasterImpl = enum { zig, c };

/// Every C translation unit gets these. -ffp-contract=off keeps float math
/// identical to the gcc builds (clang would otherwise fuse a*b+c on CPUs with
/// FMA). UBSan is off because the C code base was never written against it.
const c_flags = [_][]const u8{ "-std=gnu99", "-ffp-contract=off", "-fno-sanitize=undefined" };

/// The C sources that make up the game. sr_raster.c is added separately.
const game_c_sources = [_][]const u8{ "src/sr_main.c", "src/sr_texture.c", "src/sr_gif.c" };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    // Defaults to fast: a software rasterizer in Debug is too slow to play.
    const optimize = b.option(std.builtin.Optimize, "optimize", "Optimization mode (default: fast)") orelse .fast;
    const raster_impl = b.option(RasterImpl, "raster", "Rasterizer implementation (default: zig)") orelse .zig;

    const third_party = thirdPartyIncludeDir(b);

    // ── Native game ──

    const game = b.addExecutable(.{
        .name = "drakesvoid",
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
    });
    const os = target.result.os.tag;
    addGameSources(b, game.root_module, third_party, os);
    switch (raster_impl) {
        .zig => game.root_module.linkLibrary(rasterLibrary(b, target, optimize)),
        .c => game.root_module.addCSourceFile(.{ .file = b.path("src/sr_raster.c"), .flags = &c_flags }),
    }
    linkPlatformLibraries(b, game.root_module, os);
    b.installArtifact(game);

    const run = b.addRunArtifact(game);
    run.setCwd(b.path(".")); // the game loads assets/, config/ and levels/ from the working dir
    run.step.dependOn(b.getInstallStep());
    run.addPassthruArgs();
    b.step("run", "Build and run the game").dependOn(&run.step);

    // ── Rasterizer parity test (C reference vs Zig port) ──

    const parity = b.addExecutable(.{
        .name = "raster-parity",
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
    });
    parity.root_module.addIncludePath(b.path("src"));
    parity.root_module.addCSourceFiles(.{
        .files = &.{ "tests/raster_parity.c", "tests/raster_ref.c" },
        .flags = &c_flags,
    });
    parity.root_module.linkLibrary(rasterLibrary(b, target, optimize));
    parity.root_module.linkSystemLibrary("m", .{});
    const run_parity = b.addRunArtifact(parity);
    run_parity.expectExitCode(0);
    b.step("test", "Check that the Zig rasterizer matches the C one bit for bit").dependOn(&run_parity.step);

    // ── Web (WASM) ──

    const web = b.step("web", "Build the WASM version into zig-out/web (needs emcc on PATH)");
    web.dependOn(webBuild(b, third_party, optimize));
}

/// The Zig rasterizer as a static library exporting the sr_raster.h C API.
fn rasterLibrary(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.Optimize) *std.Build.Step.Compile {
    // The palette LUT is generated data shared with the C code, so translate
    // the header rather than duplicating it. Translated on the host: it is
    // plain data and the result is identical for every target.
    const palette = b.addTranslateC(.{
        .root_source_file = b.path("assets/palette_lut.h"),
        .target = b.graph.host,
        .optimize = .fast,
    });
    const mod = b.createModule(.{
        .root_source_file = b.path("src/zig/raster.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "palette_lut", .module = palette.createModule() }},
    });
    return b.addLibrary(.{ .name = "sr_raster", .root_module = mod });
}

/// Pinned third-party headers laid out as third_party/{sokol,stb,minimp3}/,
/// matching the `#include "sokol/sokol_app.h"` style used by the sources.
fn thirdPartyIncludeDir(b: *std.Build) std.Build.LazyPath {
    const sokol = b.dependency("sokol", .{});
    const stb = b.dependency("stb", .{});
    const minimp3 = b.dependency("minimp3", .{});
    const wf = b.addWriteFiles();
    for ([_][]const u8{ "sokol_app.h", "sokol_gfx.h", "sokol_glue.h", "sokol_log.h", "sokol_audio.h" }) |h| {
        _ = wf.addCopyFile(sokol.path(h), b.fmt("sokol/{s}", .{h}));
    }
    for ([_][]const u8{ "stb_image.h", "stb_image_write.h" }) |h| {
        _ = wf.addCopyFile(stb.path(h), b.fmt("stb/{s}", .{h}));
    }
    for ([_][]const u8{ "minimp3.h", "minimp3_ex.h" }) |h| {
        _ = wf.addCopyFile(minimp3.path(h), b.fmt("minimp3/{s}", .{h}));
    }
    return wf.getDirectory();
}

fn addGameSources(b: *std.Build, mod: *std.Build.Module, third_party: std.Build.LazyPath, os: std.Target.Os.Tag) void {
    mod.addIncludePath(b.path("src"));
    mod.addIncludePath(third_party);
    for (game_c_sources) |src| {
        // On macOS sokol_app needs Objective-C, and sokol is implemented in sr_main.c.
        const objc = os.isDarwin() and std.mem.eql(u8, src, "src/sr_main.c");
        mod.addCSourceFile(.{ .file = b.path(src), .flags = &c_flags, .language = if (objc) .objective_c else null });
    }
    if (os == .windows) mod.addWin32ResourceFile(.{ .file = b.path("resources.rc") });
}

fn linkPlatformLibraries(b: *std.Build, mod: *std.Build.Module, os: std.Target.Os.Tag) void {
    _ = b;
    const libs: []const []const u8 = switch (os) {
        .windows => &.{ "opengl32", "gdi32", "user32", "kernel32", "shell32", "winmm", "ole32" },
        .macos => &.{},
        else => &.{ "GL", "X11", "Xi", "Xcursor", "asound", "dl", "pthread", "m" },
    };
    for (libs) |lib| mod.linkSystemLibrary(lib, .{});
    if (os == .macos) {
        for ([_][]const u8{ "Cocoa", "OpenGL", "QuartzCore", "AudioToolbox" }) |fw| mod.linkFramework(fw, .{});
    }
}

/// WASM build: Zig compiles the ported modules for wasm32-emscripten, then
/// emcc compiles the remaining C and links everything with the same flags as
/// build-web.sh.
fn webBuild(b: *std.Build, third_party: std.Build.LazyPath, optimize: std.builtin.Optimize) *std.Build.Step {
    // Baseline (MVP) wasm CPU: newer LLVM defaults enable features that older
    // emsdk releases (CI pins 3.1.51) cannot optimize.
    const wasm_target = b.resolveTargetQuery(.{
        .cpu_arch = .wasm32,
        .os_tag = .emscripten,
        .cpu_model = .{ .explicit = &std.Target.wasm.cpu.mvp },
    });
    const raster = rasterLibrary(b, wasm_target, optimize);

    const emcc = b.addSystemCommand(&.{"emcc"});
    emcc.setCwd(b.path(".")); // --preload-file paths are relative to the project root
    emcc.addArgs(&.{
        "-O2",              "-std=gnu99",
        "-msimd128",        "-sUSE_WEBGL2=1",
        "-sWASM=1",         "-sALLOW_MEMORY_GROWTH=1",
        "-sTOTAL_MEMORY=67108864", "-sSTACK_SIZE=1048576",
        "--preload-file",   "assets",
        "--preload-file",   "config",
        "--preload-file",   "levels",
    });
    emcc.addPrefixedDirectoryArg("-I", b.path("src"));
    emcc.addPrefixedDirectoryArg("-I", third_party);
    for (game_c_sources) |src| emcc.addFileArg(b.path(src));
    emcc.addArtifactArg(raster);
    emcc.addArg("--shell-file");
    emcc.addFileArg(b.path("web/shell.html"));
    emcc.addArg("-o");
    const html = emcc.addOutputFileArg("index.html");
    // The preloaded asset folders are not tracked as inputs, so always relink.
    emcc.has_side_effects = true;

    const install = b.addInstallDirectory(.{
        .source_dir = html.dirname(),
        .install_dir = .prefix,
        .install_subdir = "web",
    });
    return &install.step;
}

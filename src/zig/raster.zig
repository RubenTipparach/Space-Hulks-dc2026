//! Software rasterizer: Zig port of sr_raster.c.
//!
//! Exports exactly the C ABI declared in sr_raster.h, so the rest of the
//! (still C) game links against this file with no source changes.
//!
//! The arithmetic is kept operation-for-operation identical to the C
//! version (same expression order, no fused multiply-add) so the output is
//! bit-identical. `zig build test` renders the same scenes through both
//! implementations and fails on any pixel or depth difference.
//!
//! The four C rasterizers (RGBA, indexed, indexed pixel-lit, depth-only)
//! were near-copies of each other. Here they are one function specialised
//! at compile time by `Mode`, so the generated code is just as fast but the
//! shared parts (setup, edge functions, fog) are written once.

const std = @import("std");
const pal = @import("palette_lut"); // translated from assets/palette_lut.h at build time

// ── C ABI types (must match sr_math.h / sr_texture.h / sr_palette.h / sr_raster.h) ──

pub const Vec2 = extern struct { x: f32, y: f32 };
pub const Vec3 = extern struct { x: f32, y: f32, z: f32 };
pub const Vec4 = extern struct { x: f32, y: f32, z: f32, w: f32 };

/// Column-major 4x4 matrix (m[col][row]), same as sr_mat4.
pub const Mat4 = extern struct { m: [4][4]f32 };

pub const Texture = extern struct {
    pixels: ?[*]const u32, // RGBA8 packed as 0xAABBGGRR
    width: c_int,
    height: c_int,
};

pub const IndexedTexture = extern struct {
    indices: ?[*]const u8,
    width: c_int,
    height: c_int,
};

pub const Framebuffer = extern struct {
    color: ?[*]u32,
    depth: ?[*]f32,
    width: c_int,
    height: c_int,
};

pub const Vertex = extern struct {
    pos: Vec3,
    uv: Vec2,
    color: u32, // vertex color, multiplied with texture (Gouraud)
    wx: f32, // world position (for pixel lighting)
    wy: f32,
    wz: f32,
    wnx: f32, // world normal (for pixel lighting)
    wny: f32,
    wnz: f32,
};

pub const PixelLightFn = *const fn (px: f32, py: f32, pz: f32, nx: f32, ny: f32, nz: f32) callconv(.c) f32;

comptime {
    // Guard against the C headers drifting away from these definitions.
    std.debug.assert(@sizeOf(Vertex) == 48);
    std.debug.assert(@sizeOf(Mat4) == 64);
}

/// Palette index that marks a transparent texel (PAL_TRANSPARENT in sr_palette.h).
const pal_transparent: u8 = 65;

// ── libc allocation (resolved at link time: native libc or emscripten) ──

extern fn malloc(size: usize) ?*anyopaque;
extern fn free(ptr: ?*anyopaque) void;

// ── Global render state ──

const Fog = struct {
    color: u32 = 0,
    near_dist: f32 = 0,
    far_dist: f32 = 0,
    enabled: bool = false,
};

var fog: Fog = .{};
var tri_count: c_int = 0;
var pixel_light_fn: ?PixelLightFn = null;

/// 4x4 Bayer dither matrix (values 0..15, normalised to 0..1 at use).
const bayer4x4 = [4][4]u8{
    .{ 0, 8, 2, 10 },
    .{ 12, 4, 14, 6 },
    .{ 3, 11, 1, 9 },
    .{ 15, 7, 13, 5 },
};

fn bayerThreshold(px: usize, py: usize) f32 {
    return @as(f32, @floatFromInt(bayer4x4[py & 3][px & 3])) * (1.0 / 16.0);
}

// ── Exported: fog, stats, framebuffer ──

export fn sr_fog_set(color: u32, near_dist: f32, far_dist: f32) void {
    fog = .{ .color = color, .near_dist = near_dist, .far_dist = far_dist, .enabled = true };
}

export fn sr_fog_disable() void {
    fog.enabled = false;
}

export fn sr_stats_reset() void {
    tri_count = 0;
}

export fn sr_stats_tri_count() c_int {
    return tri_count;
}

export fn sr_set_pixel_light_fn(f: ?PixelLightFn) void {
    pixel_light_fn = f;
}

export fn sr_framebuffer_create(w: c_int, h: c_int) Framebuffer {
    const n: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(h));
    return .{
        .color = @ptrCast(@alignCast(malloc(n * @sizeOf(u32)))),
        .depth = @ptrCast(@alignCast(malloc(n * @sizeOf(f32)))),
        .width = w,
        .height = h,
    };
}

export fn sr_framebuffer_destroy(fb: *Framebuffer) void {
    free(fb.color);
    free(fb.depth);
    fb.color = null;
    fb.depth = null;
}

export fn sr_framebuffer_clear(fb: *Framebuffer, color: u32, depth: f32) void {
    const n: usize = @intCast(fb.width * fb.height);
    @memset(fb.color.?[0..n], color);
    @memset(fb.depth.?[0..n], depth);
}

// ── Texture sampling (sr_texture.h / sr_palette.h) ──

/// Map a wrapped coordinate in [0, 1] to a texel index in [0, size).
/// Written with unsigned math so the C `% size` / `+= size` dance is not
/// needed. NaN maps to 0, which is also what the C code produces.
fn texelIndex(t: f32, size: c_int) usize {
    const s: usize = @intCast(size);
    if (std.math.isNan(t)) return 0;
    return @as(usize, @intFromFloat(t * @as(f32, @floatFromInt(size)))) % s;
}

fn sampleTexture(tex: *const Texture, u_in: f32, v_in: f32) u32 {
    const u = u_in - @floor(u_in);
    const v = v_in - @floor(v_in);
    const x = texelIndex(u, tex.width);
    const y = texelIndex(v, tex.height);
    return tex.pixels.?[y * @as(usize, @intCast(tex.width)) + x];
}

/// The C version wraps with `u - (float)(int)u`, i.e. truncation, not floor.
fn wrapTrunc(t: f32) f32 {
    var r = t - @trunc(t);
    if (r < 0) r += 1.0;
    return r;
}

fn sampleIndexed(tex: *const IndexedTexture, u: f32, v: f32) u8 {
    const x = texelIndex(wrapTrunc(u), tex.width);
    const y = texelIndex(wrapTrunc(v), tex.height);
    return tex.indices.?[y * @as(usize, @intCast(tex.width)) + x];
}

// ── Palette shading (sr_palette.h) ──

const pal_shades: usize = pal.PAL_SHADES;
const pal_mid_row: usize = pal.PAL_MID_ROW;
const mid_row_f: f32 = @floatFromInt(pal_mid_row);
const last_row_f: f32 = @floatFromInt(pal_shades - 1);
const bright_rows_f: f32 = @floatFromInt(pal_shades - 1 - pal_mid_row);

/// Bayer-dithered shade row: blends between adjacent palette rows to avoid
/// banding. intensity 0 = darkest, 1 = default, 2 = brightest.
fn shadeRowDithered(intensity: f32, px: usize, py: usize) usize {
    if (std.math.isNan(intensity)) return 0;
    var row_f: f32 = undefined;
    if (intensity <= 1.0) {
        row_f = intensity * mid_row_f;
    } else {
        const bright_t = intensity - 1.0;
        row_f = mid_row_f + bright_t * bright_rows_f;
    }
    if (row_f < 0.0) row_f = 0.0;
    if (row_f > last_row_f) row_f = last_row_f;

    const row_lo: usize = @intFromFloat(row_f);
    const frac = row_f - @as(f32, @floatFromInt(row_lo));
    if (row_lo >= pal_shades - 1) return pal_shades - 1;

    return if (frac > bayerThreshold(px, py)) row_lo + 1 else row_lo;
}

fn paletteLookup(shade_row: usize, pal_idx_in: u8) u32 {
    const pal_idx: usize = if (pal_idx_in >= pal.PAL_COLORS) 0 else pal_idx_in;
    return pal.pal_colors[pal.pal_shift_lut[shade_row][pal_idx]];
}

// ── Clip-space vertex ──

/// Position plus every interpolated attribute. All fields are f32 so that
/// `lerp` can treat them uniformly.
const ClipVertex = struct {
    x: f32,
    y: f32,
    z: f32,
    w: f32,
    u: f32,
    v: f32,
    cr: f32, // vertex color, 0..255
    cg: f32,
    cb: f32,
    wx: f32,
    wy: f32,
    wz: f32,
    wnx: f32,
    wny: f32,
    wnz: f32,

    fn init(sv: *const Vertex, mvp: *const Mat4) ClipVertex {
        const m = &mvp.m;
        const p = sv.pos;
        return .{
            .x = m[0][0] * p.x + m[1][0] * p.y + m[2][0] * p.z + m[3][0] * 1.0,
            .y = m[0][1] * p.x + m[1][1] * p.y + m[2][1] * p.z + m[3][1] * 1.0,
            .z = m[0][2] * p.x + m[1][2] * p.y + m[2][2] * p.z + m[3][2] * 1.0,
            .w = m[0][3] * p.x + m[1][3] * p.y + m[2][3] * p.z + m[3][3] * 1.0,
            .u = sv.uv.x,
            .v = sv.uv.y,
            .cr = @floatFromInt(sv.color & 0xFF),
            .cg = @floatFromInt((sv.color >> 8) & 0xFF),
            .cb = @floatFromInt((sv.color >> 16) & 0xFF),
            .wx = sv.wx,
            .wy = sv.wy,
            .wz = sv.wz,
            .wnx = sv.wnx,
            .wny = sv.wny,
            .wnz = sv.wnz,
        };
    }

    /// Linear interpolation of every field: a + t * (b - a).
    fn lerp(a: ClipVertex, b: ClipVertex, t: f32) ClipVertex {
        var r: ClipVertex = undefined;
        inline for (comptime std.meta.fieldNames(ClipVertex)) |name| {
            @field(r, name) = @field(a, name) + t * (@field(b, name) - @field(a, name));
        }
        return r;
    }
};

// ── Near-plane clipping (Sutherland-Hodgman, w >= near_w) ──

const near_w: f32 = 0.001;

/// Clip a triangle against w >= near_w. Returns 0..4 output vertices.
fn clipNearPlane(in: *const [3]ClipVertex, out: *[4]ClipVertex) usize {
    var n: usize = 0;
    for (in, 0..) |*cur, i| {
        const next = &in[(i + 1) % in.len];
        const cur_inside = cur.w >= near_w;
        const next_inside = next.w >= near_w;
        if (cur_inside) {
            out[n] = cur.*;
            n += 1;
        }
        // Edge crosses the plane: emit the intersection point.
        if (cur_inside != next_inside) {
            const t = (near_w - cur.w) / (next.w - cur.w);
            out[n] = ClipVertex.lerp(cur.*, next.*, t);
            n += 1;
        }
    }
    return n;
}

// ── Rasterization ──

const Mode = enum {
    /// RGBA texture times Gouraud vertex color.
    rgba,
    /// Palette-indexed texture, vertex color R = light intensity (128 = default).
    indexed,
    /// Palette-indexed texture, per-pixel lighting via the light callback.
    pixellit,
    /// Depth only, no backface culling (shadow maps).
    depth_only,
};

fn TexArg(comptime mode: Mode) type {
    return switch (mode) {
        .rgba => ?*const Texture,
        .indexed, .pixellit => ?*const IndexedTexture,
        .depth_only => void,
    };
}

/// Same semantics as the C clampf (NaN passes through unchanged).
fn clampf(v: f32, lo: f32, hi: f32) f32 {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

/// Interpolated color channel (0..255) as an integer weight.
fn colorChannel(v: f32) u32 {
    if (std.math.isNan(v)) return 0;
    return @intFromFloat(clampf(v, 0.0, 255.0));
}

fn edgeFunc(ax: f32, ay: f32, bx: f32, by: f32, px: f32, py: f32) f32 {
    return (bx - ax) * (py - ay) - (by - ay) * (px - ax);
}

/// Inclusive pixel bound from an already floor()ed or ceil()ed coordinate,
/// clamped to [0, max]. Clamping happens in float space so far off-screen
/// vertices cannot overflow the integer conversion.
fn pixelBound(v: f32, max: c_int) usize {
    if (!(v > 0)) return 0; // also catches NaN
    if (v >= @as(f32, @floatFromInt(max))) return @intCast(max);
    return @intFromFloat(v);
}

/// Perspective-correct attribute: precomputed a0/w0, a1/w1, a2/w2.
const PerspAttr = struct {
    a0: f32,
    a1: f32,
    a2: f32,

    fn init(comptime field: []const u8, c0: ClipVertex, c1: ClipVertex, c2: ClipVertex, iw0: f32, iw1: f32, iw2: f32) PerspAttr {
        return .{ .a0 = @field(c0, field) * iw0, .a1 = @field(c1, field) * iw1, .a2 = @field(c2, field) * iw2 };
    }

    fn at(self: PerspAttr, w0: f32, w1: f32, w2: f32, inv_iw: f32) f32 {
        return (self.a0 * w0 + self.a1 * w1 + self.a2 * w2) * inv_iw;
    }
};

fn rasterize(comptime mode: Mode, fb: *Framebuffer, cv0: ClipVertex, cv1: ClipVertex, cv2: ClipVertex, tex: TexArg(mode)) void {
    const W = fb.width;
    const H = fb.height;
    const wf: f32 = @floatFromInt(W);
    const hf: f32 = @floatFromInt(H);
    const color_buf = fb.color.?;
    const depth_buf = fb.depth.?;

    // Perspective divide -> NDC
    const inv_w0 = 1.0 / cv0.w;
    const inv_w1 = 1.0 / cv1.w;
    const inv_w2 = 1.0 / cv2.w;

    const nz0 = cv0.z * inv_w0;
    const nz1 = cv1.z * inv_w1;
    const nz2 = cv2.z * inv_w2;

    // Viewport transform
    const sx0 = (cv0.x * inv_w0 + 1.0) * 0.5 * wf;
    const sy0 = (1.0 - cv0.y * inv_w0) * 0.5 * hf;
    const sx1 = (cv1.x * inv_w1 + 1.0) * 0.5 * wf;
    const sy1 = (1.0 - cv1.y * inv_w1) * 0.5 * hf;
    const sx2 = (cv2.x * inv_w2 + 1.0) * 0.5 * wf;
    const sy2 = (1.0 - cv2.y * inv_w2) * 0.5 * hf;

    const area = edgeFunc(sx0, sy0, sx1, sy1, sx2, sy2);
    var inv_area: f32 = undefined;
    var flipped = false;
    if (mode == .depth_only) {
        // No backface culling for shadow maps: both sides cast shadows.
        if (area == 0.0) return;
        inv_area = 1.0 / @abs(area);
        flipped = area < 0.0;
    } else {
        if (area <= 0.0) return; // backface
        inv_area = 1.0 / area;
    }

    // Bounding box
    const min_x = pixelBound(@floor(@min(@min(sx0, sx1), sx2)), W - 1);
    const max_x = pixelBound(@ceil(@max(@max(sx0, sx1), sx2)), W - 1);
    const min_y = pixelBound(@floor(@min(@min(sy0, sy1), sy2)), H - 1);
    const max_y = pixelBound(@ceil(@max(@max(sy0, sy1), sy2)), H - 1);

    // Perspective-correct attribute setup
    const uv_u = PerspAttr.init("u", cv0, cv1, cv2, inv_w0, inv_w1, inv_w2);
    const uv_v = PerspAttr.init("v", cv0, cv1, cv2, inv_w0, inv_w1, inv_w2);
    const col_r = PerspAttr.init("cr", cv0, cv1, cv2, inv_w0, inv_w1, inv_w2);
    const col_g = PerspAttr.init("cg", cv0, cv1, cv2, inv_w0, inv_w1, inv_w2);
    const col_b = PerspAttr.init("cb", cv0, cv1, cv2, inv_w0, inv_w1, inv_w2);
    const world = [6]PerspAttr{
        PerspAttr.init("wx", cv0, cv1, cv2, inv_w0, inv_w1, inv_w2),
        PerspAttr.init("wy", cv0, cv1, cv2, inv_w0, inv_w1, inv_w2),
        PerspAttr.init("wz", cv0, cv1, cv2, inv_w0, inv_w1, inv_w2),
        PerspAttr.init("wnx", cv0, cv1, cv2, inv_w0, inv_w1, inv_w2),
        PerspAttr.init("wny", cv0, cv1, cv2, inv_w0, inv_w1, inv_w2),
        PerspAttr.init("wnz", cv0, cv1, cv2, inv_w0, inv_w1, inv_w2),
    };

    // All-white vertex colors skip the Gouraud multiply (RGBA mode).
    const all_white = cv0.cr >= 255.0 and cv0.cg >= 255.0 and cv0.cb >= 255.0 and
        cv1.cr >= 255.0 and cv1.cg >= 255.0 and cv1.cb >= 255.0 and
        cv2.cr >= 255.0 and cv2.cg >= 255.0 and cv2.cb >= 255.0;

    const do_fog = mode != .depth_only and fog.enabled;
    const fog_range_inv: f32 = if (do_fog and fog.far_dist > fog.near_dist)
        1.0 / (fog.far_dist - fog.near_dist)
    else
        0.0;

    const stride: usize = @intCast(W);
    for (min_y..max_y + 1) |py| {
        const ppy = @as(f32, @floatFromInt(py)) + 0.5;
        for (min_x..max_x + 1) |px| {
            const ppx = @as(f32, @floatFromInt(px)) + 0.5;

            // Barycentrics via edge functions
            var w0 = edgeFunc(sx1, sy1, sx2, sy2, ppx, ppy);
            var w1 = edgeFunc(sx2, sy2, sx0, sy0, ppx, ppy);
            var w2 = edgeFunc(sx0, sy0, sx1, sy1, ppx, ppy);
            if (flipped) {
                w0 = -w0;
                w1 = -w1;
                w2 = -w2;
            }
            if (w0 < 0.0 or w1 < 0.0 or w2 < 0.0) continue;

            w0 *= inv_area;
            w1 *= inv_area;
            w2 *= inv_area;

            const z = nz0 * w0 + nz1 * w1 + nz2 * w2;
            const idx = py * stride + px;
            if (z >= depth_buf[idx]) continue;

            if (mode == .depth_only) {
                depth_buf[idx] = z;
                continue;
            }

            const iw = inv_w0 * w0 + inv_w1 * w1 + inv_w2 * w2;
            const inv_iw = 1.0 / iw;
            const u = uv_u.at(w0, w1, w2, inv_iw);
            const v = uv_v.at(w0, w1, w2, inv_iw);

            var color: u32 = undefined;
            switch (mode) {
                .rgba => {
                    color = 0xFFFFFFFF;
                    if (tex) |t| if (t.pixels != null) {
                        color = sampleTexture(t, u, v);
                        // Alpha test: depth not written, geometry behind stays visible.
                        if ((color >> 24) < 128) continue;
                    };
                    depth_buf[idx] = z;

                    if (!all_white) {
                        const tr: u32 = colorChannel(col_r.at(w0, w1, w2, inv_iw));
                        const tg: u32 = colorChannel(col_g.at(w0, w1, w2, inv_iw));
                        const tb: u32 = colorChannel(col_b.at(w0, w1, w2, inv_iw));
                        const r = ((color & 0xFF) * tr) >> 8;
                        const g = (((color >> 8) & 0xFF) * tg) >> 8;
                        const b = (((color >> 16) & 0xFF) * tb) >> 8;
                        color = 0xFF000000 | (b << 16) | (g << 8) | r;
                    }
                },
                .indexed, .pixellit => {
                    var pal_idx: u8 = 0;
                    if (tex) |t| if (t.indices != null) {
                        pal_idx = sampleIndexed(t, u, v);
                    };
                    // Alpha test: depth not written, geometry behind stays visible.
                    if (pal_idx == pal_transparent) continue;
                    depth_buf[idx] = z;

                    const intensity = if (mode == .indexed)
                        clampf(col_r.at(w0, w1, w2, inv_iw), 0.0, 255.0) / 128.0
                    else if (pixel_light_fn) |light|
                        light(
                            world[0].at(w0, w1, w2, inv_iw),
                            world[1].at(w0, w1, w2, inv_iw),
                            world[2].at(w0, w1, w2, inv_iw),
                            world[3].at(w0, w1, w2, inv_iw),
                            world[4].at(w0, w1, w2, inv_iw),
                            world[5].at(w0, w1, w2, inv_iw),
                        )
                    else
                        1.0;
                    color = paletteLookup(shadeRowDithered(intensity, px, py), pal_idx);
                },
                .depth_only => unreachable,
            }

            // Bayer-dithered distance fog (1/w approximates view distance)
            if (do_fog) {
                const fog_factor = clampf((inv_iw - fog.near_dist) * fog_range_inv, 0.0, 1.0);
                if (fog_factor > bayerThreshold(px, py)) color = fog.color;
            }

            color_buf[idx] = color;
        }
    }
}

/// Transform, near-clip, and rasterize one triangle.
fn drawTriangle(comptime mode: Mode, fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, tex: TexArg(mode), mvp: *const Mat4) void {
    if (mode != .depth_only) tri_count += 1;

    const tri = [3]ClipVertex{ .init(&v0, mvp), .init(&v1, mvp), .init(&v2, mvp) };

    // Quick reject: all vertices behind the near plane.
    if (tri[0].w < near_w and tri[1].w < near_w and tri[2].w < near_w) return;

    // Fast path: all in front, no clipping needed.
    if (tri[0].w >= near_w and tri[1].w >= near_w and tri[2].w >= near_w) {
        rasterize(mode, fb, tri[0], tri[1], tri[2], tex);
        return;
    }

    // Clipped polygon has 3 or 4 vertices: fan-triangulate it.
    var clipped: [4]ClipVertex = undefined;
    const n = clipNearPlane(&tri, &clipped);
    var i: usize = 1;
    while (i + 1 < n) : (i += 1) {
        rasterize(mode, fb, clipped[0], clipped[i], clipped[i + 1], tex);
    }
}

fn drawQuad(comptime mode: Mode, fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, v3: Vertex, tex: TexArg(mode), mvp: *const Mat4) void {
    drawTriangle(mode, fb, v0, v1, v2, tex, mvp);
    drawTriangle(mode, fb, v0, v2, v3, tex, mvp);
}

fn drawQuadDoubleSided(comptime mode: Mode, fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, v3: Vertex, tex: TexArg(mode), mvp: *const Mat4) void {
    drawQuad(mode, fb, v0, v1, v2, v3, tex, mvp);
    drawQuad(mode, fb, v0, v3, v2, v1, tex, mvp);
}

// ── Exported draw entry points (sr_raster.h) ──

export fn sr_draw_triangle(fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, tex: ?*const Texture, mvp: *const Mat4) void {
    drawTriangle(.rgba, fb, v0, v1, v2, tex, mvp);
}

export fn sr_draw_quad(fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, v3: Vertex, tex: ?*const Texture, mvp: *const Mat4) void {
    drawQuad(.rgba, fb, v0, v1, v2, v3, tex, mvp);
}

export fn sr_draw_triangle_doublesided(fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, tex: ?*const Texture, mvp: *const Mat4) void {
    drawTriangle(.rgba, fb, v0, v1, v2, tex, mvp);
    drawTriangle(.rgba, fb, v0, v2, v1, tex, mvp);
}

export fn sr_draw_quad_doublesided(fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, v3: Vertex, tex: ?*const Texture, mvp: *const Mat4) void {
    drawQuadDoubleSided(.rgba, fb, v0, v1, v2, v3, tex, mvp);
}

export fn sr_draw_triangle_indexed(fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, tex: ?*const IndexedTexture, mvp: *const Mat4) void {
    drawTriangle(.indexed, fb, v0, v1, v2, tex, mvp);
}

export fn sr_draw_quad_indexed(fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, v3: Vertex, tex: ?*const IndexedTexture, mvp: *const Mat4) void {
    drawQuad(.indexed, fb, v0, v1, v2, v3, tex, mvp);
}

export fn sr_draw_quad_indexed_doublesided(fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, v3: Vertex, tex: ?*const IndexedTexture, mvp: *const Mat4) void {
    drawQuadDoubleSided(.indexed, fb, v0, v1, v2, v3, tex, mvp);
}

export fn sr_draw_triangle_indexed_pixellit(fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, tex: ?*const IndexedTexture, mvp: *const Mat4) void {
    drawTriangle(.pixellit, fb, v0, v1, v2, tex, mvp);
}

export fn sr_draw_quad_indexed_pixellit(fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, v3: Vertex, tex: ?*const IndexedTexture, mvp: *const Mat4) void {
    drawQuad(.pixellit, fb, v0, v1, v2, v3, tex, mvp);
}

export fn sr_draw_quad_indexed_doublesided_pixellit(fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, v3: Vertex, tex: ?*const IndexedTexture, mvp: *const Mat4) void {
    drawQuadDoubleSided(.pixellit, fb, v0, v1, v2, v3, tex, mvp);
}

export fn sr_draw_triangle_depth_only(fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, mvp: *const Mat4) void {
    drawTriangle(.depth_only, fb, v0, v1, v2, {}, mvp);
}

export fn sr_draw_quad_depth_only(fb: *Framebuffer, v0: Vertex, v1: Vertex, v2: Vertex, v3: Vertex, mvp: *const Mat4) void {
    drawQuad(.depth_only, fb, v0, v1, v2, v3, {}, mvp);
}

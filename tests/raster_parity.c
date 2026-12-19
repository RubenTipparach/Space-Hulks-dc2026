/* Rasterizer parity test.
 *
 * Renders the same randomized scenes through the original C rasterizer
 * (tests/raster_ref.c) and the Zig port (src/zig/raster.zig) and requires the
 * color and depth buffers to be bit-identical. Covers every draw entry point,
 * near-plane clipping, alpha testing, fog, Gouraud color, palette shading and
 * per-pixel lighting.
 *
 * Run with: zig build test
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

#include "raster_impl.h"

const raster_impl raster_impl_zig = RASTER_IMPL_TABLE("Zig");

/* ── Deterministic RNG (xorshift32) ─────────────────────────────── */

static uint32_t rng_state;
static uint32_t rng_u32(void) {
    uint32_t x = rng_state;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    return rng_state = x;
}
static float rng_f(float lo, float hi) {
    return lo + (hi - lo) * (float)(rng_u32() & 0xFFFFFF) / (float)0x1000000;
}

/* ── Test assets ────────────────────────────────────────────────── */

static uint32_t rgba_pixels[16 * 16];
static uint32_t rgba_wide_pixels[32 * 8];
static uint8_t  idx_pixels[16 * 16];
static uint8_t  idx_odd_pixels[13 * 7];

static sr_texture         tex_rgba      = { rgba_pixels, 16, 16 };
static sr_texture         tex_rgba_wide = { rgba_wide_pixels, 32, 8 };
static sr_indexed_texture tex_idx       = { idx_pixels, 16, 16 };
static sr_indexed_texture tex_idx_odd   = { idx_odd_pixels, 13, 7 };

static void make_assets(void) {
    rng_state = 0xC0FFEEu;
    for (int i = 0; i < 16 * 16; i++) {
        uint32_t c = rng_u32();
        /* ~1 in 6 texels fails the alpha test */
        rgba_pixels[i] = (rng_u32() % 6 == 0) ? (c & 0x00FFFFFF) : (c | 0xFF000000);
    }
    for (int i = 0; i < 32 * 8; i++) rgba_wide_pixels[i] = rng_u32() | 0x80000000;
    /* Indices cover the transparent index (65) and out-of-range values (>= 66) */
    for (int i = 0; i < 16 * 16; i++) idx_pixels[i] = (uint8_t)(rng_u32() % 72);
    for (int i = 0; i < 13 * 7; i++)  idx_odd_pixels[i] = (uint8_t)(rng_u32() % 66);
}

/* Deterministic light callback shared by both implementations */
static float test_light(float px, float py, float pz, float nx, float ny, float nz) {
    float d = px * px + py * py + pz * pz;
    float ndl = fabsf(nx * 0.3f + ny * 0.8f + nz * 0.5f);
    return 0.15f + ndl * 1.6f / (1.0f + d * 0.05f);
}

/* ── Random geometry ────────────────────────────────────────────── */

static sr_vertex rand_vertex(void) {
    sr_vertex v;
    v.pos.x = rng_f(-6.0f, 6.0f);
    v.pos.y = rng_f(-4.0f, 4.0f);
    v.pos.z = rng_f(-12.0f, 2.5f);   /* camera at z=0 looking -z: some behind it */
    v.uv.x  = rng_f(-2.0f, 3.0f);
    v.uv.y  = rng_f(-2.0f, 3.0f);
    switch (rng_u32() % 3) {
    case 0:  v.color = 0xFFFFFFFF; break;   /* all-white fast path */
    case 1:  v.color = 0xFF000000 | (rng_u32() & 0xFFFFFF); break;
    default: { uint32_t g = rng_u32() & 0xFF; v.color = 0xFF000000 | g | (g << 8) | (g << 16); }
    }
    v.wx = rng_f(-5, 5); v.wy = rng_f(-5, 5); v.wz = rng_f(-5, 5);
    v.wnx = rng_f(-1, 1); v.wny = rng_f(-1, 1); v.wnz = rng_f(-1, 1);
    return v;
}

/* Gives the scene coherent geometry too, not only random slivers */
static void force_white_tris(sr_vertex *v, int n) {
    for (int i = 0; i < n; i++) v[i].color = 0xFFFFFFFF;
}

/* ── Scene runner ───────────────────────────────────────────────── */

typedef struct {
    const char *name;
    int w, h;
    int fog;
    int draws;
    uint32_t seed;
} scene;

static void begin_scene(const raster_impl *impl, const scene *sc, sr_framebuffer *fb) {
    impl->stats_reset();
    impl->set_pixel_light_fn(test_light);
    if (sc->fog) impl->fog_set(0xFF201810, 2.0f, 9.0f);
    else         impl->fog_disable();
    impl->framebuffer_clear(fb, 0xFF102030, 1e30f);
}

static void end_scene(const raster_impl *impl) {
    impl->set_pixel_light_fn(NULL);
    impl->fog_disable();
}

static void draw_one(const raster_impl *impl, sr_framebuffer *fb, const sr_mat4 *mvp,
                     const sr_vertex *v, uint32_t pick) {
    const sr_texture *rt = (pick & 0x100) ? &tex_rgba : ((pick & 0x200) ? &tex_rgba_wide : NULL);
    const sr_indexed_texture *it = (pick & 0x100) ? &tex_idx : ((pick & 0x200) ? &tex_idx_odd : NULL);

    switch (pick % 13) {
    case 0:  impl->draw_triangle(fb, v[0], v[1], v[2], rt, mvp); break;
    case 1:  impl->draw_quad(fb, v[0], v[1], v[2], v[3], rt, mvp); break;
    case 2:  impl->draw_triangle_doublesided(fb, v[0], v[1], v[2], rt, mvp); break;
    case 3:  impl->draw_quad_doublesided(fb, v[0], v[1], v[2], v[3], rt, mvp); break;
    case 4:  impl->draw_triangle_indexed(fb, v[0], v[1], v[2], it, mvp); break;
    case 5:  impl->draw_quad_indexed(fb, v[0], v[1], v[2], v[3], it, mvp); break;
    case 6:  impl->draw_quad_indexed_doublesided(fb, v[0], v[1], v[2], v[3], it, mvp); break;
    case 7:  impl->draw_triangle_indexed_pixellit(fb, v[0], v[1], v[2], it, mvp); break;
    case 8:  impl->draw_quad_indexed_pixellit(fb, v[0], v[1], v[2], v[3], it, mvp); break;
    case 9:  impl->draw_quad_indexed_doublesided_pixellit(fb, v[0], v[1], v[2], v[3], it, mvp); break;
    case 10: impl->draw_triangle_depth_only(fb, v[0], v[1], v[2], mvp); break;
    case 11: impl->draw_quad_depth_only(fb, v[0], v[1], v[2], v[3], mvp); break;
    default: impl->draw_triangle_indexed(fb, v[0], v[1], v[2], &tex_idx, mvp); break;
    }
}

/* Number of buffer differences; reports the first one. */
static int diff_buffers(const scene *sc, const sr_framebuffer *a, const sr_framebuffer *b, int draw) {
    int n = sc->w * sc->h, diffs = 0, first = -1;
    for (int i = 0; i < n; i++) {
        if (a->color[i] != b->color[i] || memcmp(&a->depth[i], &b->depth[i], sizeof(float)) != 0) {
            if (first < 0) first = i;
            diffs++;
        }
    }
    if (diffs)
        printf("       after draw %d: %d pixels differ, first at (%d,%d): color C=%08X Zig=%08X depth C=%.9g Zig=%.9g\n",
               draw, diffs, first % sc->w, first / sc->w, a->color[first], b->color[first],
               a->depth[first], b->depth[first]);
    return diffs;
}

/* Draws the scene through both rasterizers in lockstep and compares the
 * buffers every few draws, so overdraw cannot hide an early mismatch. */
static int run_scene(const scene *sc) {
    float aspect = (float)sc->w / (float)sc->h;
    sr_mat4 proj = sr_mat4_perspective(1.1f, aspect, 0.1f, 50.0f);
    sr_mat4 view = sr_mat4_mul(sr_mat4_rotate_x(0.15f), sr_mat4_rotate_y(-0.3f));
    sr_mat4 mvp = sr_mat4_mul(proj, view);

    sr_framebuffer a = raster_impl_c.framebuffer_create(sc->w, sc->h);
    sr_framebuffer b = raster_impl_zig.framebuffer_create(sc->w, sc->h);
    begin_scene(&raster_impl_c, sc, &a);
    begin_scene(&raster_impl_zig, sc, &b);

    rng_state = sc->seed;
    int ok = 1, checks = 0;
    for (int i = 0; i < sc->draws && ok; i++) {
        sr_vertex v[4];
        for (int k = 0; k < 4; k++) v[k] = rand_vertex();
        if (rng_u32() % 4 == 0) force_white_tris(v, 4);
        uint32_t pick = rng_u32();

        draw_one(&raster_impl_c, &a, &mvp, v, pick);
        draw_one(&raster_impl_zig, &b, &mvp, v, pick);

        if (i % 10 == 9 || i == sc->draws - 1) {
            checks++;
            if (diff_buffers(sc, &a, &b, i)) ok = 0;
        }
    }

    int n = sc->w * sc->h, covered = 0, colored = 0;
    for (int i = 0; i < n; i++) {
        if (a.depth[i] < 1e30f) covered++;
        if (a.color[i] != 0xFF102030) colored++;
    }
    int tris_a = raster_impl_c.stats_tri_count();
    int tris_b = raster_impl_zig.stats_tri_count();
    if (tris_a != tris_b) {
        printf("       tri count: C=%d Zig=%d\n", tris_a, tris_b);
        ok = 0;
    }
    /* Sanity check: a scene that draws nothing proves nothing */
    if (colored < n / 10) {
        printf("       scene colored too few pixels to be meaningful\n");
        ok = 0;
    }

    printf("[%s] %-18s %4dx%-4d draws=%-5d tris=%-5d buffer checks=%-4d depth covered=%5.1f%% colored=%5.1f%%\n",
           ok ? " OK " : "FAIL", sc->name, sc->w, sc->h, sc->draws, tris_a, checks,
           100.0 * covered / n, 100.0 * colored / n);

    end_scene(&raster_impl_c);
    end_scene(&raster_impl_zig);
    raster_impl_c.framebuffer_destroy(&a);
    raster_impl_zig.framebuffer_destroy(&b);
    return ok;
}

int main(void) {
    make_assets();

    const scene scenes[] = {
        { "game res, no fog",     480, 270, 0, 4000, 0x1234567u },
        { "game res, fog",        480, 270, 1, 4000, 0x89ABCDEu },
        { "odd size, fog",         97,  61, 1, 1500, 0x0F0F0F0u },
        { "shadow map size",      256, 256, 0, 3000, 0x5EED001u },
        { "tiny",                  17,  11, 1,  800, 0x7777777u },
    };

    int all_ok = 1;
    for (size_t i = 0; i < sizeof(scenes) / sizeof(scenes[0]); i++)
        all_ok &= run_scene(&scenes[i]);

    printf(all_ok ? "Zig rasterizer is bit-identical to C.\n"
                  : "MISMATCH between C and Zig rasterizers.\n");
    return all_ok ? 0 : 1;
}

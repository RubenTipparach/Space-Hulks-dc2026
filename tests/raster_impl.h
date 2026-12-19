/* Function table over the sr_raster.h API, so the parity test can drive the
 * C reference rasterizer and the Zig port side by side in one binary. */
#ifndef RASTER_IMPL_H
#define RASTER_IMPL_H

#include "sr_raster.h"

typedef struct {
    const char *name;
    sr_framebuffer (*framebuffer_create)(int, int);
    void (*framebuffer_destroy)(sr_framebuffer *);
    void (*framebuffer_clear)(sr_framebuffer *, uint32_t, float);
    void (*fog_set)(uint32_t, float, float);
    void (*fog_disable)(void);
    void (*stats_reset)(void);
    int  (*stats_tri_count)(void);
    void (*set_pixel_light_fn)(sr_pixel_light_fn);
    void (*draw_triangle)(sr_framebuffer *, sr_vertex, sr_vertex, sr_vertex, const sr_texture *, const sr_mat4 *);
    void (*draw_quad)(sr_framebuffer *, sr_vertex, sr_vertex, sr_vertex, sr_vertex, const sr_texture *, const sr_mat4 *);
    void (*draw_triangle_doublesided)(sr_framebuffer *, sr_vertex, sr_vertex, sr_vertex, const sr_texture *, const sr_mat4 *);
    void (*draw_quad_doublesided)(sr_framebuffer *, sr_vertex, sr_vertex, sr_vertex, sr_vertex, const sr_texture *, const sr_mat4 *);
    void (*draw_triangle_indexed)(sr_framebuffer *, sr_vertex, sr_vertex, sr_vertex, const sr_indexed_texture *, const sr_mat4 *);
    void (*draw_quad_indexed)(sr_framebuffer *, sr_vertex, sr_vertex, sr_vertex, sr_vertex, const sr_indexed_texture *, const sr_mat4 *);
    void (*draw_quad_indexed_doublesided)(sr_framebuffer *, sr_vertex, sr_vertex, sr_vertex, sr_vertex, const sr_indexed_texture *, const sr_mat4 *);
    void (*draw_triangle_indexed_pixellit)(sr_framebuffer *, sr_vertex, sr_vertex, sr_vertex, const sr_indexed_texture *, const sr_mat4 *);
    void (*draw_quad_indexed_pixellit)(sr_framebuffer *, sr_vertex, sr_vertex, sr_vertex, sr_vertex, const sr_indexed_texture *, const sr_mat4 *);
    void (*draw_quad_indexed_doublesided_pixellit)(sr_framebuffer *, sr_vertex, sr_vertex, sr_vertex, sr_vertex, const sr_indexed_texture *, const sr_mat4 *);
    void (*draw_triangle_depth_only)(sr_framebuffer *, sr_vertex, sr_vertex, sr_vertex, const sr_mat4 *);
    void (*draw_quad_depth_only)(sr_framebuffer *, sr_vertex, sr_vertex, sr_vertex, sr_vertex, const sr_mat4 *);
} raster_impl;

/* Fills a table with whatever the sr_* names resolve to in the including file. */
#define RASTER_IMPL_TABLE(label) {                                           \
    label,                                                                   \
    sr_framebuffer_create, sr_framebuffer_destroy, sr_framebuffer_clear,     \
    sr_fog_set, sr_fog_disable, sr_stats_reset, sr_stats_tri_count,          \
    sr_set_pixel_light_fn,                                                   \
    sr_draw_triangle, sr_draw_quad,                                          \
    sr_draw_triangle_doublesided, sr_draw_quad_doublesided,                  \
    sr_draw_triangle_indexed, sr_draw_quad_indexed,                          \
    sr_draw_quad_indexed_doublesided,                                        \
    sr_draw_triangle_indexed_pixellit, sr_draw_quad_indexed_pixellit,        \
    sr_draw_quad_indexed_doublesided_pixellit,                               \
    sr_draw_triangle_depth_only, sr_draw_quad_depth_only,                    \
}

extern const raster_impl raster_impl_c;   /* tests/raster_ref.c: original sr_raster.c */
extern const raster_impl raster_impl_zig; /* tests/raster_parity.c: src/zig/raster.zig */

#endif

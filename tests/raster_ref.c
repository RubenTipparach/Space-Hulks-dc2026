/* The original C rasterizer, compiled with every exported symbol renamed to
 * ref_* so it can be linked into the same binary as the Zig port. */
#define sr_framebuffer_create                    ref_sr_framebuffer_create
#define sr_framebuffer_destroy                   ref_sr_framebuffer_destroy
#define sr_framebuffer_clear                     ref_sr_framebuffer_clear
#define sr_fog_set                               ref_sr_fog_set
#define sr_fog_disable                           ref_sr_fog_disable
#define sr_stats_reset                           ref_sr_stats_reset
#define sr_stats_tri_count                       ref_sr_stats_tri_count
#define sr_set_pixel_light_fn                    ref_sr_set_pixel_light_fn
#define sr_draw_triangle                         ref_sr_draw_triangle
#define sr_draw_quad                             ref_sr_draw_quad
#define sr_draw_triangle_doublesided             ref_sr_draw_triangle_doublesided
#define sr_draw_quad_doublesided                 ref_sr_draw_quad_doublesided
#define sr_draw_triangle_indexed                 ref_sr_draw_triangle_indexed
#define sr_draw_quad_indexed                     ref_sr_draw_quad_indexed
#define sr_draw_quad_indexed_doublesided         ref_sr_draw_quad_indexed_doublesided
#define sr_draw_triangle_indexed_pixellit        ref_sr_draw_triangle_indexed_pixellit
#define sr_draw_quad_indexed_pixellit            ref_sr_draw_quad_indexed_pixellit
#define sr_draw_quad_indexed_doublesided_pixellit ref_sr_draw_quad_indexed_doublesided_pixellit
#define sr_draw_triangle_depth_only              ref_sr_draw_triangle_depth_only
#define sr_draw_quad_depth_only                  ref_sr_draw_quad_depth_only

#include "../src/sr_raster.c"
#include "raster_impl.h"

const raster_impl raster_impl_c = RASTER_IMPL_TABLE("C");

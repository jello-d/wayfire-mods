// keycap.hpp
//
// The one look for a key atlas shows on screen (the wall's jump keys, the
// ring's hints), built to be found at a glance over any wallpaper or window:
// bold text on a rounded cap of a loud colour, ringed in black so it stays
// distinct on light and dark backgrounds alike. Callers draw it ABOVE their
// dimming wash, so it never fades with an unselected cell. The colours and
// size are atlas options (key_color, key_text_color, key_size).
//
// Rendered at the largest output scale, since the overlay spans every output
// and must stay crisp on the densest one.

#pragma once

#include <algorithm>
#include <cmath>
#include <string>

#include <cairo.h>
#include <pango/pangocairo.h>
#include <wayfire/core.hpp>
#include <wayfire/output.hpp>
#include <wayfire/output-layout.hpp>
#include <wayfire/plugins/common/cairo-util.hpp>

namespace atlas
{
struct keycap_style_t
{
    wf::color_t bg{0.22, 1.0, 0.08, 1.0};   // neon green
    wf::color_t fg{0, 0, 0, 1};
    int size = 22;                          // font px at scale 1
};

struct keycap_t
{
    wf::owned_texture_t tex;
    float scale = 1;
};

inline float max_output_scale()
{
    float sc = 1;
    for (auto *wo : wf::get_core().output_layout->get_outputs())
    {
        sc = std::max(sc, (float)wo->handle->scale);
    }

    return sc;
}

inline void keycap_path(cairo_t *cr, double x, double y, double w, double h,
    double r)
{
    cairo_new_sub_path(cr);
    cairo_arc(cr, x + w - r, y + r, r, -M_PI / 2, 0);
    cairo_arc(cr, x + w - r, y + h - r, r, 0, M_PI / 2);
    cairo_arc(cr, x + r, y + h - r, r, M_PI / 2, M_PI);
    cairo_arc(cr, x + r, y + r, r, M_PI, 3 * M_PI / 2);
    cairo_close_path(cr);
}

inline void render_keycap(keycap_t& cap, const std::string& label,
    const keycap_style_t& st, float scale)
{
    const double fs = std::max(8, st.size) * scale;
    auto *measure_s = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 1, 1);
    auto *measure   = cairo_create(measure_s);
    auto *font = pango_font_description_from_string("sans-serif bold");
    pango_font_description_set_absolute_size(font, fs * PANGO_SCALE);
    auto *layout = pango_cairo_create_layout(measure);
    pango_layout_set_font_description(layout, font);
    pango_layout_set_text(layout, label.c_str(), -1);
    PangoRectangle ink, logical;
    pango_layout_get_pixel_extents(layout, &ink, &logical);

    // A square cap for one character, wider for two; the outline sits
    // inside the surface so nothing is clipped.
    const double line = std::max(2.0, std::round(2.0 * scale));
    const double pad  = std::round(0.35 * fs);
    const double h    = std::ceil(logical.height + 2 * pad * 0.6);
    const double w    = std::max(h, std::ceil(logical.width + 2 * pad));
    const int sw = (int)(w + 2 * line), sh = (int)(h + 2 * line);

    auto *surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, sw, sh);
    auto *cr = cairo_create(surface);
    keycap_path(cr, line, line, w, h, std::min(h / 4, 8.0 * scale));
    cairo_set_source_rgba(cr, st.bg.r, st.bg.g, st.bg.b, st.bg.a);
    cairo_fill_preserve(cr);
    cairo_set_source_rgba(cr, 0, 0, 0, 0.9);
    cairo_set_line_width(cr, line);
    cairo_stroke(cr);

    pango_cairo_update_layout(cr, layout);
    cairo_set_source_rgba(cr, st.fg.r, st.fg.g, st.fg.b, st.fg.a);
    cairo_move_to(cr, line + (w - logical.width) / 2 - logical.x,
        line + (h - logical.height) / 2 - logical.y);
    pango_cairo_show_layout(cr, layout);
    cairo_surface_flush(surface);

    cap.tex   = wf::owned_texture_t{surface};
    cap.scale = scale;

    g_object_unref(layout);
    pango_font_description_free(font);
    cairo_destroy(cr);
    cairo_surface_destroy(surface);
    cairo_destroy(measure);
    cairo_surface_destroy(measure_s);
}

// Where `cap` sits in the top-left corner of `box`, inset by m; an empty
// rect when the box is too small for it (mid-animation).
inline wf::geometry_t keycap_rect(const keycap_t& cap, wf::geometry_t box,
    double m = 10)
{
    auto px = cap.tex.get_size();
    const double w = std::round(px.width / cap.scale);
    const double h = std::round(px.height / cap.scale);
    if ((px.width <= 0) || (w + 2 * m > box.width) ||
        (h + 2 * m > box.height))
    {
        return {0, 0, 0, 0};
    }

    return {std::round(box.x + m), std::round(box.y + m), w, h};
}
}

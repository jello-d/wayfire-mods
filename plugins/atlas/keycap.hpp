// keycap.hpp
//
// The one look for a key atlas shows on screen (the wall's jump keys, the
// ring's hints): the key's text, white, on a rounded dark box. Rendered at
// the largest output scale, since the overlay spans every output and must
// stay crisp on the densest one.

#pragma once

#include <algorithm>
#include <string>

#include <wayfire/core.hpp>
#include <wayfire/output.hpp>
#include <wayfire/output-layout.hpp>
#include <wayfire/plugins/common/cairo-util.hpp>

namespace atlas
{
inline float max_output_scale()
{
    float sc = 1;
    for (auto *wo : wf::get_core().output_layout->get_outputs())
    {
        sc = std::max(sc, (float)wo->handle->scale);
    }

    return sc;
}

inline void render_keycap(wf::cairo_text_t& text, const std::string& label,
    float scale)
{
    wf::cairo_text_t::params par(20, wf::color_t{0, 0, 0, 0.65},
        wf::color_t{1, 1, 1, 1}, scale);
    par.exact_size = true;   // the texture IS the cap, not a 400x100
    text.render_text(" " + label + " ", par);
}

// Where a cap of `text` (rendered at `scale`) sits in the top-left corner of
// `box`, inset by m; nullopt-like empty rect when the box is too small for it.
inline wf::geometry_t keycap_rect(const wf::cairo_text_t& text, float scale,
    wf::geometry_t box, double m = 10)
{
    auto px = text.get_size();
    const double w = std::round(px.width / scale);
    const double h = std::round(px.height / scale);
    if ((px.width <= 0) || (w + 2 * m > box.width) ||
        (h + 2 * m > box.height))
    {
        return {0, 0, 0, 0};
    }

    return {std::round(box.x + m), std::round(box.y + m), w, h};
}
}

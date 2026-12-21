// global-wall.cpp: see global-wall.hpp. Derived from Wayfire's
// plugins/common/workspace-wall.cpp @ 746bc7e (v0.10.1).

#include "global-wall.hpp"
#include "keycap.hpp"
#include "wall-fit.hpp"

#include <algorithm>
#include <cmath>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include <wayfire/core.hpp>
#include <wayfire/output.hpp>
#include <wayfire/output-layout.hpp>
#include <wayfire/geometry.hpp>
#include <wayfire/region.hpp>
#include <wayfire/render.hpp>
#include <wayfire/scene.hpp>
#include <wayfire/scene-render.hpp>
#include <wayfire/scene-operations.hpp>
#include <wayfire/toplevel-view.hpp>
#include <wayfire/workspace-set.hpp>
#include <wayfire/workspace-stream.hpp>
#include <wayfire/plugins/common/util.hpp>
#include <wayfire/plugins/common/cairo-util.hpp>

namespace atlas
{
namespace
{
// Bounding box of every output in layout coordinates: the logical desktop.
wf::geometry_t outputs_union()
{
    bool first = true;
    wf::geometry_t u{0, 0, 0, 0};
    for (auto *wo : wf::get_core().output_layout->get_outputs())
    {
        auto g = wo->get_layout_geometry();
        if (first)
        {
            u = g;
            first = false;
            continue;
        }

        int x1 = std::min(u.x, g.x);
        int y1 = std::min(u.y, g.y);
        int x2 = std::max(u.x + u.width, g.x + g.width);
        int y2 = std::max(u.y + u.height, g.y + g.height);
        u = {x1, y1, x2 - x1, y2 - y1};
    }

    return u;
}

// Interpolate rect a -> b at t in [0, 1] (t already smoothed by the animation).
wf::geometry_t lerp_geometry(wf::geometry_t a, wf::geometry_t b, double t)
{
    return {
        (int)std::lround(a.x + (b.x - a.x) * t),
        (int)std::lround(a.y + (b.y - a.y) * t),
        (int)std::lround(a.width + (b.width - a.width) * t),
        (int)std::lround(a.height + (b.height - a.height) * t)};
}

// One output's contribution to one workspace cell: a stream of that output's
// wset at workspace (i, j), rendered into its own buffer.
struct tile_t
{
    wf::output_t *output;
    std::shared_ptr<wf::workspace_stream_node_t> stream;
    wf::auxilliary_buffer_t buffer;
    wf::regionf_t damage;
};

class wall_node_t : public wf::scene::node_t
{
  public:
    // The gap between cells is gap_px SCREEN pixels once the wall is open;
    // gap_size is the same gap in wall coordinates (a cell is u wide there),
    // derived from the fit.
    double gap_px;
    double gap_size;
    int grid_w = 1;
    int grid_h = 1;
    wf::color_t background;
    wf::color_t cell_color;   // each cell's card, under its tiles
    wf::geometry_t u{0, 0, 0, 0};       // outputs' union, in layout coords
    // Where the open grid sits: the largest grid lying wholly on real outputs
    // (wall-fit.hpp); the rest of every output is letterbox. u when nothing
    // fits.
    wf::geometry_t target{0, 0, 0, 0};
    std::vector<std::vector<std::vector<tile_t>>> tiles;   // [i][j][output]
    // drag-target tile: (output, cell)
    std::optional<wf::point_t> selection;   // keyboard-selected cell

    // Drag preview: the grabbed window, the cell it is currently aimed at, and
    // the rect tween between cells. preview_driver (owned by global_wall_t)
    // supplies the 0..1 progress; from/to are wall-coord rects.
    wayfire_toplevel_view grabbed = nullptr;
    wf::point_t grab_target{0, 0};
    const anim_driver_t *preview_driver = nullptr;
    wf::geometry_t preview_from{0, 0, 0, 0};
    wf::geometry_t preview_to{0, 0, 0, 0};

    // Open/close animation progress, owned by global_wall_t's shared driver: 0
    // = the current workspace fills every output (looks like the live desktop),
    // 1 = the full grid. `cur` is the workspace the zoom pivots on.
    const anim_driver_t *driver = nullptr;
    wf::point_t cur{0, 0};
    double inactive_brightness = 1.0;

    // The single-key jumps' legend: one badge in each keyed cell's top-left
    // corner, rendered at the largest output scale so it is crisp on the
    // densest panel the overlay spans.
    struct badge_t
    {
        wf::point_t cell;
        keycap_t cap;
        double dx = 0;   // right of the cell's earlier caps (key, then TAB)
    };
    std::vector<std::unique_ptr<badge_t>> badges;

    bool dims() const
    {
        return selection && (inactive_brightness < 1.0);
    }

    wall_node_t(int gap, wf::color_t bg, wf::color_t cell) :
        node_t(false), gap_px(std::max(0, gap)), gap_size(gap_px),
        background(bg), cell_color(cell)
    {
        u = outputs_union();
        auto outputs = wf::get_core().output_layout->get_outputs();
        if (!outputs.empty() && outputs.front()->wset())
        {
            auto g = outputs.front()->wset()->get_workspace_grid_size();
            grid_w = g.width;
            grid_h = g.height;
            cur    = outputs.front()->wset()->get_current_workspace();
        }

        fit_target(outputs);

        tiles.resize(grid_w);
        for (int i = 0; i < grid_w; i++)
        {
            tiles[i].resize(grid_h);
            for (int j = 0; j < grid_h; j++)
            {
                for (auto *wo : outputs)
                {
                    tile_t t;
                    t.output = wo;
                    t.stream = std::make_shared<wf::workspace_stream_node_t>(
                        wo, wf::point_t{i, j});
                    auto bbox = t.stream->get_bounding_box();
                    t.buffer.allocate(wf::dimensions(bbox), wo->handle->scale,
                        wf::buffer_allocation_hints_t{.needs_alpha = false});
                    t.damage |= bbox;
                    tiles[i][j].push_back(std::move(t));
                }
            }
        }
    }

    // Fill target and gap_size from the outputs' real rectangles.
    void fit_target(const std::vector<wf::output_t*>& outputs)
    {
        target = u;
        if ((u.width <= 0) || (u.height <= 0))
        {
            return;
        }

        std::vector<fit_rect_t> rects;
        for (auto *wo : outputs)
        {
            auto g = wo->get_layout_geometry();
            rects.push_back({g.x, g.y, g.width, g.height});
        }

        auto f = fit_wall(rects, grid_w, grid_h, u.width / u.height, gap_px);
        if (f.cell_w > 0)
        {
            target   = {f.grid.x, f.grid.y, f.grid.w, f.grid.h};
            gap_size = gap_px * u.width / f.cell_w;
        }
    }

    double t() const
    {
        return driver ? driver->progress() : 1.0;
    }

    // Cell (i, j) rectangle in wall coordinates.
    wf::geometry_t cell_rect(int i, int j) const
    {
        return {i * (u.width + gap_size), j * (u.height + gap_size),
            u.width, u.height};
    }

    // The whole grid rectangle in wall coordinates: what the union shows.
    wf::geometry_t wall_rect() const
    {
        return {0, 0,
            grid_w * u.width + (grid_w - 1) * gap_size,
            grid_h * u.height + (grid_h - 1) * gap_size};
    }

    // Output `o`'s sub-rectangle inside cell (i, j), in wall coordinates: the
    // cell origin plus the output's offset within the union.
    wf::geometry_t tile_rect(int i, int j, wf::output_t *o) const
    {
        auto cell = cell_rect(i, j);
        auto og = o->get_layout_geometry();
        return {cell.x + (og.x - u.x), cell.y + (og.y - u.y),
            og.width, og.height};
    }

    // Where source rect `a` lands inside `b` KEEPING ITS ASPECT: one scale
    // for both axes, centred, the rest of `b` left as letterbox (the
    // background). Scaling the axes apart, as this did, stretched every
    // workspace whenever the grid was not square in cells (3x4 on the laptop
    // squeezed width by a third and height by a quarter); expo letterboxes.
    // At t=0 the source is one cell, which has the union's own aspect, so
    // the open animation still starts from the live desktop exactly.
    static wf::geometry_t fit(wf::geometry_t a, wf::geometry_t b)
    {
        if ((a.width <= 0) || (a.height <= 0))
        {
            return b;
        }

        double s = std::min(b.width / a.width, b.height / a.height);
        double w = a.width * s, h = a.height * s;
        return {b.x + (b.width - w) / 2, b.y + (b.height - h) / 2, w, h};
    }

    // The whole grid's on-screen rect, once the open animation is done.
    wf::geometry_t grid_screen() const
    {
        return fit(wall_rect(), target);
    }

    // Map a wall-coord box to its on-screen (layout-coord) rect: the same
    // wall->screen mapping render() applies, so damage matches what is drawn.
    wf::geometry_t screen_rect(wf::geometry_t b) const
    {
        auto a = wall_rect();
        auto f = grid_screen();
        double s = f.width / a.width;
        double x0 = std::floor(f.x + b.x * s);
        double y0 = std::floor(f.y + b.y * s);
        double x1 = std::ceil(f.x + (b.x + b.width) * s);
        double y1 = std::ceil(f.y + (b.y + b.height) * s);
        return {x0, y0, x1 - x0, y1 - y0};
    }

    // A layout point to wall coordinates: render()'s mapping inverted. A
    // point in the letterbox lands outside the grid.
    wf::pointf_t to_wall(wf::pointf_t p) const
    {
        auto a = wall_rect();
        auto f = grid_screen();
        return {(p.x - f.x) * a.width / f.width,
            (p.y - f.y) * a.height / f.height};
    }

    // The grabbed view's rectangle in wall coordinates for an ARBITRARY cell:
    // that cell's output tile (the view keeps its own output), offset by the
    // view's bounding box (a current-workspace view's box is output-local, the
    // current viewport at the origin, and its position is the same in every
    // workspace). nullopt when nothing is grabbed or the view is gone.
    std::optional<wf::geometry_t> view_rect_in_cell(wf::point_t cell) const
    {
        if (!grabbed || !grabbed->is_mapped() || !grabbed->get_output())
        {
            return {};
        }

        auto bb = grabbed->get_bounding_box();
        auto tr = tile_rect(cell.x, cell.y, grabbed->get_output());
        return wf::geometry_t{tr.x + bb.x, tr.y + bb.y, bb.width, bb.height};
    }

    // The preview rect right now: the from->to tween at the driver's progress.
    std::optional<wf::geometry_t> preview_rect() const
    {
        if (!grabbed)
        {
            return {};
        }

        double t = preview_driver ? preview_driver->progress() : 1.0;
        return lerp_geometry(preview_from, preview_to, t);
    }

    // Aim the preview at a new cell: tween from wherever it is now to that
    // cell's rect. Returns false (no restart needed) if the cell is unchanged.
    bool set_target(wf::point_t cell)
    {
        if (cell == grab_target)
        {
            return false;
        }

        auto to = view_rect_in_cell(cell);
        if (!to)
        {
            return false;
        }

        preview_from = preview_rect().value_or(*to);
        preview_to   = *to;
        grab_target  = cell;
        return true;
    }

    // Inverse of the render mapping: a global/layout point -> wall coords
    // (whole grid scaled to the union), then to the cell containing it. Returns
    // nullopt for the inter-cell gap or outside the grid.
    std::optional<wf::point_t> cell_at(wf::pointf_t p) const
    {
        if ((u.width <= 0) || (u.height <= 0))
        {
            return {};
        }

        auto w = to_wall(p);
        double wx = w.x, wy = w.y;
        double cw = u.width + gap_size;
        double ch = u.height + gap_size;
        int i  = (int)std::floor(wx / cw);
        int j  = (int)std::floor(wy / ch);
        if ((i < 0) || (i >= grid_w) || (j < 0) || (j >= grid_h))
        {
            return {};
        }

        if ((wx - i * cw > u.width) || (wy - j * ch > u.height))
        {
            return {};  // in the gap between cells
        }

        return wf::point_t{i, j};
    }

    // Where a global point lands: the output under it, the cell, and the
    // point's coords local to that output's region of the cell (0..out size).
    struct hit_t
    {
        wf::output_t *output;
        wf::point_t cell;
        wf::pointf_t local;
    };

    std::optional<hit_t> hit(wf::pointf_t p) const
    {
        auto cell = cell_at(p);
        if (!cell)
        {
            return {};
        }

        auto w = to_wall(p);
        double wx = w.x, wy = w.y;
        double ux = u.x + wx - cell->x * (double)(u.width + gap_size);
        double uy = u.y + wy - cell->y * (double)(u.height + gap_size);
        for (auto *o : wf::get_core().output_layout->get_outputs())
        {
            auto og = o->get_layout_geometry();
            if ((ux >= og.x) && (ux < og.x + og.width) &&
                (uy >= og.y) && (uy < og.y + og.height))
            {
                return hit_t{o, *cell, {ux - og.x, uy - og.y}};
            }
        }

        return {};
    }

    // The topmost mapped toplevel under a global point, with its cell. Queries
    // the hit output at workspace-(i,j)-relative coords (find_output_view_at
    // deliberately bypasses the output's current-workspace clip).
    std::optional<std::pair<wayfire_toplevel_view, wf::point_t>>
    view_at(wf::pointf_t p) const
    {
        auto h = hit(p);
        if (!h)
        {
            return {};
        }

        auto cur = h->output->wset() ?
            h->output->wset()->get_current_workspace() : wf::point_t{0, 0};
        auto sz = h->output->get_screen_size();
        wf::pointf_t q = {
            h->local.x + (double)(h->cell.x - cur.x) * sz.width,
            h->local.y + (double)(h->cell.y - cur.y) * sz.height};
        auto v = wf::find_output_view_at(h->output, q);
        if (v && v->is_mapped())
        {
            return std::make_pair(v, h->cell);
        }

        return {};
    }

    std::optional<std::pair<wf::output_t*, wf::point_t>>
    drop_target(wf::pointf_t p) const
    {
        auto h = hit(p);
        return h ? std::make_optional(std::make_pair(h->output, h->cell))
                 : std::nullopt;
    }

    std::string stringify() const override
    {
        return "atlas-global-wall " + stringify_flags();
    }

    // Spans the whole logical desktop.
    wf::geometry_t get_bounding_box() override
    {
        return u;
    }

    void gen_render_instances(
        std::vector<wf::scene::render_instance_uptr>& instances,
        wf::scene::damage_callback push_damage, wf::output_t *shown_on)
        override;
};

class wall_render_instance_t : public wf::scene::render_instance_t
{
    std::shared_ptr<wall_node_t> self;
    wf::scene::damage_callback push_damage;
    // Child render instances, parallel to self->tiles: [i][j][output].
    std::vector<std::vector<std::vector<
        std::vector<wf::scene::render_instance_uptr>>>> child;

  public:
    wall_render_instance_t(std::shared_ptr<wall_node_t> node,
        wf::scene::damage_callback pd) : self(node), push_damage(pd)
    {
        child.resize(self->grid_w);
        for (int i = 0; i < self->grid_w; i++)
        {
            child[i].resize(self->grid_h);
            for (int j = 0; j < self->grid_h; j++)
            {
                child[i][j].resize(self->tiles[i][j].size());
                for (size_t k = 0; k < self->tiles[i][j].size(); k++)
                {
                    auto pdc = [this, i, j, k] (const wf::regionf_t& dmg)
                    {
                        self->tiles[i][j][k].damage |= dmg;
                        // Coarse: any stream change repaints the whole wall.
                        push_damage(self->get_bounding_box());
                    };
                    self->tiles[i][j][k].stream->gen_render_instances(
                        child[i][j][k], pdc, self->tiles[i][j][k].output);
                }
            }
        }
    }

    void schedule_instructions(
        std::vector<wf::scene::render_instruction_t>& instructions,
        const wf::render_target_t& target, wf::regionf_t& damage) override
    {
        // Refresh each tile's buffer from its workspace stream.
        for (int i = 0; i < self->grid_w; i++)
        {
            for (int j = 0; j < self->grid_h; j++)
            {
                for (size_t k = 0; k < self->tiles[i][j].size(); k++)
                {
                    auto& t = self->tiles[i][j][k];
                    if (t.damage.empty())
                    {
                        continue;
                    }

                    wf::render_target_t aux{t.buffer};
                    aux.geometry = t.stream->get_bounding_box();
                    aux.scale    = t.output->handle->scale;

                    wf::render_pass_params_t params;
                    params.instances = &child[i][j][k];
                    params.damage    = t.damage;
                    params.reference_output = t.output;
                    params.target = aux;
                    params.flags  = wf::RPASS_EMIT_SIGNALS;
                    wf::render_pass_t::run(params);

                    t.damage.clear();
                }
            }
        }

        // Translucent overlays must be repainted IN FULL on every frame the
        // wall renders. Partial per-frame damage (a cursor-only frame, say)
        // repaints only a slice of a blended rect, so across the swapchain some
        // buffers hold a complete box and others a stale one: it flickers,
        // worst at the output seams, where the box is one rect split across
        // outputs that paint their slices on independent timing. Opaque tiles
        // are damage-idempotent and need none of this; a blend does. Force each
        // active overlay's whole screen rect into the damage so every rendered
        // buffer gets a complete copy. (Costs nothing when the wall is idle: no
        // frame, no forced damage.)
        // The dim washes cover every cell but the selected one, so with
        // dimming on that is the whole grid.
        if (self->dims())
        {
            damage |= self->get_bounding_box();
        }

        if (auto pr = self->preview_rect())
        {
            damage |= self->screen_rect(*pr);
        }

        instructions.push_back(wf::scene::render_instruction_t{
                .instance = this,
                .target   = target,
                .damage   = damage & self->get_bounding_box(),
            });
        damage ^= self->get_bounding_box();
    }

    void render(const wf::scene::render_instruction_t& data) override
    {
        data.pass->clear(data.damage, self->background);

        // Zoom the source rect from the current workspace's cell (t=0, that
        // one cell fills the union so the wall opens out of the live desktop)
        // to the whole grid (t=1). scale_fbox maps every tile box from A into
        // the union B, so interpolating A alone animates all tiles, selection
        // and highlight washes together.
        // 0.11: geometry_t is float, so the old geometry_to_fbox conversions
        // are gone and scale_fbox became scale_box; add_texture takes a
        // shared_ptr<texture_t> built from the aux buffer via from_aux.
        const double t = self->t();
        auto A = lerp_geometry(
            self->cell_rect(self->cur.x, self->cur.y), self->wall_rect(), t);
        // The box zooms with it: the union at t=0, the fitted target at 1.
        auto B = self->fit(A, lerp_geometry(self->u, self->target, t));

        // Each cell's card first: the gap and letterbox stay background, so
        // a cell reads as one piece even where the desk has no panel.
        const auto& cc = self->cell_color;
        const wf::color_t card{cc.r * cc.a, cc.g * cc.a, cc.b * cc.a, cc.a};
        for (int i = 0; i < self->grid_w; i++)
        {
            for (int j = 0; j < self->grid_h; j++)
            {
                data.pass->add_rect(card, data.target,
                    wf::scale_box(A, B, self->cell_rect(i, j)), data.damage);
            }
        }

        for (int i = 0; i < self->grid_w; i++)
        {
            for (int j = 0; j < self->grid_h; j++)
            {
                for (size_t k = 0; k < self->tiles[i][j].size(); k++)
                {
                    auto& t  = self->tiles[i][j][k];
                    auto box = self->tile_rect(i, j, t.output);
                    auto render_geometry = wf::scale_box(A, B, box);

                    auto tex = wf::texture_t::from_aux(t.buffer);
                    tex->set_filter_mode(WLR_SCALE_FILTER_BILINEAR);
                    data.pass->add_texture(tex, data.target, render_geometry,
                        data.damage);
                }
            }
        }

        // Selection: every OTHER cell takes a black wash down to
        // inactive_brightness, the ring's cue, so the selected workspace
        // reads bold. It fades in with the zoom (t), so the open starts from
        // the plain desktop. add_rect wants premultiplied colour; black at
        // alpha a is (0, 0, 0, a).
        if (self->dims())
        {
            const float a = (float)((1.0 - self->inactive_brightness) * t);
            for (int i = 0; i < self->grid_w; i++)
            {
                for (int j = 0; j < self->grid_h; j++)
                {
                    if ((i == self->selection->x) &&
                        (j == self->selection->y))
                    {
                        continue;
                    }

                    data.pass->add_rect({0, 0, 0, a}, data.target,
                        wf::scale_box(A, B, self->cell_rect(i, j)),
                        data.damage);
                }
            }
        }

        // Key badges, ABOVE the wash so a key reads as loudly on a dimmed
        // cell as on the lit one; faded in with the zoom, and none on a cell
        // too small for it (mid-zoom).
        for (auto& b : self->badges)
        {
            auto tex = b->cap.tex.get_texture();
            auto box = wf::scale_box(A, B,
                self->cell_rect(b->cell.x, b->cell.y));
            box.x     += b->dx;
            box.width -= b->dx;
            auto g = keycap_rect(b->cap, box);
            if (tex && (g.width > 0))
            {
                data.pass->add_texture(tex, data.target, g, data.damage,
                    (float)t);
            }
        }

        // Drag preview: a solid 40% blue over the grabbed window (premultiplied
        // blue (0.2, 0.4, 1.0) at 0.4), at its own position within whichever
        // workspace is the current target, tweened between cells. Drawn last so
        // it reads on top. This is the WHOLE drag cue: the target workspace
        // is not lit; the selection stays where the press left it.
        if (auto pr = self->preview_rect())
        {
            data.pass->add_rect({0.08, 0.16, 0.4, 0.4}, data.target,
                wf::scale_box(A, B, *pr), data.damage);
        }
    }

    void compute_visibility(wf::output_t *output, wf::regionf_t& visible)
        override
    {
        for (int i = 0; i < self->grid_w; i++)
        {
            for (int j = 0; j < self->grid_h; j++)
            {
                for (size_t k = 0; k < self->tiles[i][j].size(); k++)
                {
                    wf::regionf_t r =
                        self->tiles[i][j][k].stream->get_bounding_box();
                    for (auto& ch : child[i][j][k])
                    {
                        ch->compute_visibility(output, r);
                    }
                }
            }
        }
    }
};

void wall_node_t::gen_render_instances(
    std::vector<wf::scene::render_instance_uptr>& instances,
    wf::scene::damage_callback push_damage, wf::output_t *shown_on)
{
    // No shown_on filter: render on every output. The node is a scene-root
    // child, so each output clips the union to its own framebuffer and the grid
    // spans them.
    auto self = std::dynamic_pointer_cast<wall_node_t>(shared_from_this());
    instances.push_back(
        std::make_unique<wall_render_instance_t>(self, push_damage));
}
} // namespace

global_wall_t::global_wall_t(int gap, wf::color_t bg, wf::color_t cell,
    int anim_ms, double ib) :
    gap_size(gap), background(bg), cell_color(cell), anim_ms(anim_ms),
    driver(anim_ms),
    inactive_brightness(std::clamp(ib, 0.0, 1.0))
{}

global_wall_t::~global_wall_t()
{
    stop();
}

void global_wall_t::start()
{
    if (node)
    {
        return;
    }

    auto wn = std::make_shared<wall_node_t>(gap_size, background,
        cell_color);
    wn->driver = &driver;
    wn->inactive_brightness = inactive_brightness;
    node = wn;
    wf::scene::add_front(wf::get_core().scene(), node);
    driver.open();   // t 0 -> 1: current workspace zooms out to the grid
}

void global_wall_t::animate_out(std::function<void()> on_done)
{
    if (!node)
    {
        if (on_done)
        {
            on_done();
        }

        return;
    }

    driver.close(std::move(on_done));   // grid zooms back into the current ws
}

bool global_wall_t::closing() const
{
    return driver.closing();
}

void global_wall_t::stop()
{
    if (!node)
    {
        return;
    }

    preview.reset();   // drop the drag-preview frame pump
    wf::scene::remove_child(node);
    node = nullptr;
}

std::optional<wf::point_t> global_wall_t::cell_at(wf::pointf_t global) const
{
    auto wn = std::dynamic_pointer_cast<wall_node_t>(node);
    return wn ? wn->cell_at(global) : std::nullopt;
}

std::optional<std::pair<wayfire_toplevel_view, wf::point_t>>
global_wall_t::view_at(wf::pointf_t global) const
{
    auto wn = std::dynamic_pointer_cast<wall_node_t>(node);
    return wn ? wn->view_at(global) : std::nullopt;
}

std::optional<std::pair<wf::output_t*, wf::point_t>>
global_wall_t::drop_target(wf::pointf_t global) const
{
    auto wn = std::dynamic_pointer_cast<wall_node_t>(node);
    return wn ? wn->drop_target(global) : std::nullopt;
}

void global_wall_t::set_keys(
    const std::vector<std::pair<wf::point_t, std::string>>& keys,
    const keycap_style_t& style)
{
    auto wn = std::dynamic_pointer_cast<wall_node_t>(node);
    if (!wn)
    {
        return;
    }

    const float sc = max_output_scale();
    wn->badges.clear();
    for (const auto& [cell, label] : keys)
    {
        if ((cell.x < 0) || (cell.x >= wn->grid_w) || (cell.y < 0) ||
            (cell.y >= wn->grid_h))
        {
            continue;
        }

        auto b = std::make_unique<wall_node_t::badge_t>();
        b->cell = cell;
        render_keycap(b->cap, label, style, sc);
        for (const auto& o : wn->badges)
        {
            if (o->cell == cell)
            {
                b->dx += std::round(o->cap.tex.get_size().width / sc) + 6;
            }
        }

        wn->badges.push_back(std::move(b));
    }

    wf::scene::damage_node(node, wn->get_bounding_box());
}

void global_wall_t::set_selection(std::optional<wf::point_t> cell)
{
    auto wn = std::dynamic_pointer_cast<wall_node_t>(node);
    if (!wn || (wn->selection == cell))
    {
        return;
    }

    wf::regionf_t dmg;
    if (wn->selection)
    {
        dmg |= wn->screen_rect(
            wn->cell_rect(wn->selection->x, wn->selection->y));
    }

    if (cell)
    {
        dmg |= wn->screen_rect(wn->cell_rect(cell->x, cell->y));
    }

    wn->selection = cell;
    if (!dmg.empty())
    {
        wf::scene::damage_node(node, dmg);
    }
}

void global_wall_t::set_grabbed(wayfire_toplevel_view view)
{
    auto wn = std::dynamic_pointer_cast<wall_node_t>(node);
    if (!wn || (wn->grabbed == view))
    {
        return;
    }

    wf::regionf_t dmg;
    if (auto r = wn->preview_rect())   // the preview leaving
    {
        dmg |= wn->screen_rect(*r);
    }

    wn->grabbed = view;
    if (view)
    {
        // Preview starts static on the window's own (home) cell.
        wn->grab_target = wn->cur;
        auto home = wn->view_rect_in_cell(wn->cur).value_or(
            wf::geometry_t{0, 0, 0, 0});
        wn->preview_from = home;
        wn->preview_to   = home;
        preview = std::make_unique<anim_driver_t>(anim_ms);
        wn->preview_driver = preview.get();
        preview->arm();   // install the frame pump; no motion yet
    }
    else
    {
        wn->preview_driver = nullptr;
        preview.reset();
    }

    if (auto r = wn->preview_rect())   // the preview arriving
    {
        dmg |= wn->screen_rect(*r);
    }

    if (!dmg.empty())
    {
        wf::scene::damage_node(node, dmg);
    }
}

void global_wall_t::set_grab_target(wf::point_t cell)
{
    auto wn = std::dynamic_pointer_cast<wall_node_t>(node);
    if (!wn || !wn->grabbed)
    {
        return;
    }

    if (wn->set_target(cell) && preview)
    {
        preview->restart();   // tween the blue window to the new cell
    }
}

wf::point_t global_wall_t::grab_target() const
{
    auto wn = std::dynamic_pointer_cast<wall_node_t>(node);
    return wn ? wn->grab_target : wf::point_t{0, 0};
}
} // namespace atlas

#pragma once

// wall-fit.hpp: where atlas's wall grid goes on a desk whose outputs do not
// make a rectangle. The wall shows every workspace as a cell, each cell a
// copy of the whole desk (so of the outputs' union's aspect), with a gap in
// SCREEN pixels between cells. Fitting the grid to the union's bounding box
// put cells where no panel is: on a jagged desk most of a cell could be
// invisible. fit_wall() finds the largest grid that lies wholly on real
// outputs; everything else on every panel is letterbox. The ring scores the
// same candidates by its thumbnails' area (best_covered).
//
// No wayfire in here, so test/wall-fit.t compiles it on its own.

#include <algorithm>
#include <vector>

namespace atlas
{
struct fit_rect_t
{
    double x = 0, y = 0, w = 0, h = 0;
};

struct wall_fit_t
{
    fit_rect_t grid;      // the whole grid, layout coordinates
    double cell_w = 0;    // one cell on screen; 0: nothing fits
    double cell_h = 0;
};

// The covered rectangle with the highest score(w, h): every candidate is a
// rectangle whose edges are output edges and which the outputs cover
// entirely (anything that fits on the outputs fits in one of them). Returns
// {0,0,0,0} when no candidate scores above 0. The first candidate wins a
// tie, so the answer is the same for the same layout. Shared by the wall
// (fit_wall below) and the ring (its thumbnails' total area).
template<class Score>
fit_rect_t best_covered(const std::vector<fit_rect_t>& outs, Score score)
{
    fit_rect_t best;
    double best_score = 0;
    std::vector<double> xs, ys;
    for (auto& o : outs)
    {
        if ((o.w <= 0) || (o.h <= 0))
        {
            continue;
        }

        xs.push_back(o.x);
        xs.push_back(o.x + o.w);
        ys.push_back(o.y);
        ys.push_back(o.y + o.h);
    }

    std::sort(xs.begin(), xs.end());
    xs.erase(std::unique(xs.begin(), xs.end()), xs.end());
    std::sort(ys.begin(), ys.end());
    ys.erase(std::unique(ys.begin(), ys.end()), ys.end());
    if ((xs.size() < 2) || (ys.size() < 2))
    {
        return best;
    }

    // covered[i][j]: the strip cell between xs[i..i+1] and ys[j..j+1] lies
    // on some output (judged by its centre: outputs meet only at edges).
    const size_t X = xs.size() - 1, Y = ys.size() - 1;
    std::vector<std::vector<bool>> covered(X, std::vector<bool>(Y, false));
    for (size_t i = 0; i < X; i++)
    {
        for (size_t j = 0; j < Y; j++)
        {
            double cx = (xs[i] + xs[i + 1]) / 2, cy = (ys[j] + ys[j + 1]) / 2;
            for (auto& o : outs)
            {
                if ((cx > o.x) && (cx < o.x + o.w) &&
                    (cy > o.y) && (cy < o.y + o.h))
                {
                    covered[i][j] = true;
                    break;
                }
            }
        }
    }

    for (size_t i0 = 0; i0 < X; i0++)
    {
        for (size_t j0 = 0; j0 < Y; j0++)
        {
            // Grow right column by column; for each width, grow down while
            // every strip in the new row is covered.
            for (size_t i1 = i0; (i1 < X) && covered[i1][j0]; i1++)
            {
                for (size_t j1 = j0; j1 < Y; j1++)
                {
                    bool row = true;
                    for (size_t i = i0; i <= i1; i++)
                    {
                        row = row && covered[i][j1];
                    }

                    if (!row)
                    {
                        break;
                    }

                    fit_rect_t r{xs[i0], ys[j0], xs[i1 + 1] - xs[i0],
                        ys[j1 + 1] - ys[j0]};
                    double sc = score(r.w, r.h);
                    if (sc > best_score)
                    {
                        best_score = sc;
                        best = r;
                    }
                }
            }
        }
    }

    return best;
}

// The largest n x m grid of cells of aspect `aspect` (width / height), `gap`
// pixels between neighbours, inside the union of `outs`, centred in the
// covered rectangle that allows the widest cell.
inline wall_fit_t fit_wall(const std::vector<fit_rect_t>& outs, int n, int m,
    double aspect, double gap)
{
    wall_fit_t best;
    if ((n < 1) || (m < 1) || !(aspect > 0))
    {
        return best;
    }

    auto cell_w = [&] (double w, double h)
    {
        return std::min((w - (n - 1) * gap) / n,
            (h - (m - 1) * gap) / m * aspect);
    };
    auto r = best_covered(outs, cell_w);
    double cw = cell_w(r.w, r.h);
    if (!(cw > 0))
    {
        return best;
    }

    double ch = cw / aspect;
    double gw = n * cw + (n - 1) * gap;
    double gh = m * ch + (m - 1) * gap;
    best.cell_w = cw;
    best.cell_h = ch;
    best.grid   = {r.x + (r.w - gw) / 2, r.y + (r.h - gh) / 2, gw, gh};
    return best;
}
}

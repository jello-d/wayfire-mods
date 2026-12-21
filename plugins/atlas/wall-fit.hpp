#pragma once

// wall-fit.hpp: where atlas's wall grid goes on a desk whose outputs do not
// make a rectangle. The wall shows every workspace as a cell, each cell a
// copy of the whole desk (so of the outputs' union's aspect), with a gap in
// SCREEN pixels between cells. Fitting the grid to the union's bounding box
// put cells where no panel is: on a jagged desk most of a cell could be
// invisible. fit_wall() finds the largest grid that lies wholly on real
// outputs; everything else on every panel is letterbox.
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

// The largest n x m grid of cells of aspect `aspect` (width / height), `gap`
// pixels between neighbours, inside the union of `outs`. Every candidate is
// a rectangle whose edges are output edges and which outputs cover entirely
// (the best grid can always grow until it touches such edges); the grid is
// centred in the candidate that allows the widest cell. The first candidate
// wins a tie, so the answer is the same for the same layout.
inline wall_fit_t fit_wall(const std::vector<fit_rect_t>& outs, int n, int m,
    double aspect, double gap)
{
    wall_fit_t best;
    if (outs.empty() || (n < 1) || (m < 1) || !(aspect > 0))
    {
        return best;
    }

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

                    double rw = xs[i1 + 1] - xs[i0];
                    double rh = ys[j1 + 1] - ys[j0];
                    double cw = std::min((rw - (n - 1) * gap) / n,
                        (rh - (m - 1) * gap) / m * aspect);
                    if (!(cw > best.cell_w))
                    {
                        continue;
                    }

                    double ch = cw / aspect;
                    double gw = n * cw + (n - 1) * gap;
                    double gh = m * ch + (m - 1) * gap;
                    best.cell_w = cw;
                    best.cell_h = ch;
                    best.grid   = {xs[i0] + (rw - gw) / 2,
                        ys[j0] + (rh - gh) / 2, gw, gh};
                }
            }
        }
    }

    return best;
}
}

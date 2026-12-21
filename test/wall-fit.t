#!/bin/sh
# wall-fit.t - plugins/atlas/wall-fit.hpp on its own: the largest wall grid
# that lies wholly on real outputs, for single panels, side-by-side ones,
# jagged desks (the docked dragonfly layout among them), outputs with a void
# between them, and a gap too large for anything to fit. Every fitted grid
# is also SAMPLED: each of 41x41 points in it must be on some output.
# No compositor; the wall drawing into it is test/live.t's atlas-fit check.
set -eu
. "$(dirname "$0")/harness_lib"
harness_init wall-fit
command -v c++ >/dev/null 2>&1 || skip "needs c++"

cat > "$T/cases.cpp" <<'CPP'
#include <cmath>
#include <cstdio>
#include "atlas/wall-fit.hpp"

using atlas::fit_rect_t;
static int fails = 0, cases = 0;

static bool on_outputs(const std::vector<fit_rect_t>& o, double x, double y)
{
  for (auto& r : o) {
    if (x >= r.x && x <= r.x + r.w && y >= r.y && y <= r.y + r.h) return true;
  }
  return false;
}

// want_cw < 0: nothing may fit. Otherwise the cell width (to 0.01), the
// grid's x and width when given (>= 0), and full coverage.
static void expect(const char *name, std::vector<fit_rect_t> o, int n, int m,
                   double aspect, double gap, double want_cw,
                   double want_x = -1, double want_w = -1)
{
  cases++;
  auto f = atlas::fit_wall(o, n, m, aspect, gap);
  if (want_cw < 0) {
    if (f.cell_w > 0) {
      std::printf("FAIL %s: fitted cell %g, want none\n", name, f.cell_w);
      fails++;
    }
    return;
  }
  bool bad = std::fabs(f.cell_w - want_cw) > 0.01 ||
             std::fabs(f.cell_h - f.cell_w / aspect) > 0.01 ||
             (want_x >= 0 && std::fabs(f.grid.x - want_x) > 0.01) ||
             (want_w >= 0 && std::fabs(f.grid.w - want_w) > 0.01) ||
             std::fabs(f.grid.w - (n * f.cell_w + (n - 1) * gap)) > 0.01 ||
             std::fabs(f.grid.h - (m * f.cell_h + (m - 1) * gap)) > 0.01;
  int off = 0;
  for (int a = 0; a <= 40; a++) {
    for (int b = 0; b <= 40; b++) {
      double x = f.grid.x + f.grid.w * a / 40, y = f.grid.y + f.grid.h * b / 40;
      off += !on_outputs(o, x, y);
    }
  }
  if (bad || off) {
    std::printf("FAIL %s: cell %gx%g grid %g,%g %gx%g, %d of 1681 samples "
                "off the outputs; want cell %g x %g w %g\n", name, f.cell_w,
                f.cell_h, f.grid.x, f.grid.y, f.grid.w, f.grid.h, off,
                want_cw, want_x, want_w);
    fails++;
  }
}

int main()
{
  // One 16:9 panel, 2x2, gap 20: height-limited, (1080-20)/2 * 16/9.
  expect("single panel, centred", {{0, 0, 1920, 1080}}, 2, 2, 16.0 / 9, 20,
         530 * 16.0 / 9, (1920 - (2 * 530 * 16.0 / 9 + 20)) / 2);
  // Docked dragonfly: eDP-1 under DP-9, DP-7 portrait to the right. Union
  // 5040x4215. At 2x2 the band x 320..5040, y 975..3840 (all three panels)
  // allows (2865-20)/2 * aspect = 1700.9 (the DP-9 + eDP-1 column 1270,
  // DP-7 alone 1070); at 3x4 the column wins, (2560-40)/3 = 840 against the
  // band's 838.5.
  std::vector<fit_rect_t> dock{{0, 2415, 2880, 1800}, {2880, 0, 2160, 3840},
                               {320, 975, 2560, 1440}};
  const double da = 5040.0 / 4215, dcw = 2845 / 2.0 * da;
  expect("docked dragonfly 2x2: the band over all three", dock, 2, 2, da, 20,
         dcw, 320 + (4720 - (2 * dcw + 20)) / 2);
  expect("docked dragonfly 3x4: the DP-9 + eDP-1 column", dock, 3, 4, da, 20,
         (2560 - 40) / 3.0, 320, 2560);
  // Two panels side by side: the grid spans the seam between them.
  expect("side by side: across the seam", {{0, 0, 1920, 1080},
         {1920, 0, 1920, 1080}}, 2, 2, 3840.0 / 1080, 20,
         530 * 3840.0 / 1080);
  // An L: a big square and a short strip to its right. The square wins.
  expect("an L: the square, not the strip", {{0, 0, 2000, 2000},
         {2000, 0, 1000, 500}}, 1, 1, 1.5, 0, 2000, 0, 2000);
  // A void between two panels: never bridged.
  expect("a void is not bridged", {{0, 0, 1000, 1000},
         {1100, 0, 1000, 1000}}, 2, 1, 2.1, 20, 490, 0, 1000);
  expect("a gap too large: nothing fits", {{0, 0, 100, 100}}, 2, 2, 1, 200,
         -1);
  expect("no outputs: nothing fits", {}, 2, 2, 1, 20, -1);
  std::printf("%d cases\n", cases);
  return fails ? 1 : 0;
}
CPP
_out=$(c++ -std=c++17 -Wall -Wextra -Werror -I "$HERE/plugins" \
  "$T/cases.cpp" -o "$T/cases" 2>&1) || fail "the geometry does not compile:
$_out"
_out=$("$T/cases" 2>&1) || fail "$_out"
pass "$_out: grids on real outputs only, each sampled at 1681 points"

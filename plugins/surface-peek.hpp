#pragma once

// Shared by atlas (the only writer) and surface-names (the reader): an
// overview asks for ONE workspace's surface labels, drawn exactly as the
// pinned toggle draws them, while that workspace is selected. Both plugins
// must include this one header: the signal is found by its type.
//
// surface-names already keeps a label node for every workspace of every
// output and fades them together; a peek draws the peeked workspace's nodes
// at full alpha whatever that fade is doing, on every output, so a wall cell
// (one workspace across all outputs) carries each panel's name in place.
// The labels are surface-names' own, so position, font, size and text are
// the same as with <super>i; the writer draws nothing.
//
// Emitted on core. `ws` empty ends the peek. A writer must end its peek
// when its overview closes; surface-names forgets it at fini. Without
// surface-names loaded the signal has no listener and nothing happens.
#include <optional>

#include <wayfire/geometry.hpp>

namespace wf
{
namespace surface_peek
{
struct peek_signal
{
    std::optional<wf::point_t> ws;
};
}
}

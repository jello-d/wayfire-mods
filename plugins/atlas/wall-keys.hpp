// wall-keys.hpp
//
// The wall's single-key jumps: which key goes to which workspace. Two
// options, both generic so an integrator (tackup, from hwdp's desk) can fill
// them per desk:
//
//   atlas/wall_keys          dynamic list keyed workspace_<N> (N row-major
//                            from 1, as surface-names counts), each value
//                            one key: workspace_5 = m
//   atlas/wall_keys_default  keys handed out, in order, to every workspace
//                            the list does not name (row-major), skipping
//                            any the list already uses; empty = none
//
// A key is one character from KEYS below, matched by its evdev position (a
// US layout's legend). Every entry that cannot be honoured is LOGE'd and
// dropped: an unknown key, a workspace outside the grid, a key two entries
// both claim (the second loses).

#pragma once

#include <algorithm>
#include <cctype>
#include <cstdint>
#include <map>
#include <optional>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

#include <linux/input-event-codes.h>
#include <wayfire/geometry.hpp>
#include <wayfire/util/log.hpp>

namespace atlas
{
struct key_def_t
{
    char c;
    uint32_t code;
};

inline const std::vector<key_def_t>& wall_key_defs()
{
    static const std::vector<key_def_t> defs = {
        {'1', KEY_1}, {'2', KEY_2}, {'3', KEY_3}, {'4', KEY_4},
        {'5', KEY_5}, {'6', KEY_6}, {'7', KEY_7}, {'8', KEY_8},
        {'9', KEY_9}, {'0', KEY_0},
        {'a', KEY_A}, {'b', KEY_B}, {'c', KEY_C}, {'d', KEY_D},
        {'e', KEY_E}, {'f', KEY_F}, {'g', KEY_G}, {'h', KEY_H},
        {'i', KEY_I}, {'j', KEY_J}, {'k', KEY_K}, {'l', KEY_L},
        {'m', KEY_M}, {'n', KEY_N}, {'o', KEY_O}, {'p', KEY_P},
        {'q', KEY_Q}, {'r', KEY_R}, {'s', KEY_S}, {'t', KEY_T},
        {'u', KEY_U}, {'v', KEY_V}, {'w', KEY_W}, {'x', KEY_X},
        {'y', KEY_Y}, {'z', KEY_Z},
        {'-', KEY_MINUS}, {'=', KEY_EQUAL}, {'[', KEY_LEFTBRACE},
        {']', KEY_RIGHTBRACE}, {';', KEY_SEMICOLON},
        {'\'', KEY_APOSTROPHE}, {',', KEY_COMMA}, {'.', KEY_DOT},
        {'/', KEY_SLASH},
    };
    return defs;
}

// "m" or "M" -> KEY_M; nullopt for anything that is not one known key.
inline std::optional<uint32_t> wall_keycode(const std::string& s)
{
    if (s.size() != 1)
    {
        return std::nullopt;
    }

    char c = (char)std::tolower((unsigned char)s[0]);
    for (const auto& d : wall_key_defs())
    {
        if (d.c == c)
        {
            return d.code;
        }
    }

    return std::nullopt;
}

// KEY_M -> 'm'; nullopt for a key not in the table.
inline std::optional<char> key_char(uint32_t code)
{
    for (const auto& d : wall_key_defs())
    {
        if (d.code == code)
        {
            return d.c;
        }
    }

    return std::nullopt;
}

// The ring's hints for n thumbnails (in grid order), from an alphabet of
// space-separated keys: one key each while n fits, else two each (first
// key slowest, so the first press narrows to one group). Unknown or
// repeated keys in the alphabet are LOGE'd and skipped; thumbnails past
// the alphabet's reach get "".
inline std::vector<std::string> ring_hints(size_t n, const std::string& keys)
{
    std::vector<char> a;
    std::istringstream in(keys);
    std::string tok;
    while (in >> tok)
    {
        auto code = wall_keycode(tok);
        char c = code ? *key_char(*code) : 0;
        if (!code || (std::find(a.begin(), a.end(), c) != a.end()))
        {
            LOGE("atlas: ring_hints: `", tok, "` is unknown or repeated");
            continue;
        }

        a.push_back(c);
    }

    std::vector<std::string> out(n);
    const size_t k = a.size();
    for (size_t i = 0; i < n && k; i++)
    {
        if (n <= k)
        {
            out[i] = std::string(1, a[i]);
        } else if (i < k * k)
        {
            out[i] = std::string{a[i / k], a[i % k]};
        }
    }

    return out;
}

struct wall_key_t
{
    wf::point_t cell;
    uint32_t code;
    std::string label;   // what the badge shows: the key, upper-cased
};

// The keys for a grid of w x h workspaces, from the two options' values.
inline std::vector<wall_key_t> assign_wall_keys(int w, int h,
    const std::vector<std::pair<std::string, std::string>>& explicit_keys,
    const std::string& defaults)
{
    std::map<int, wall_key_t> by_n;   // N (row-major from 1) -> key
    std::map<uint32_t, int> owner;    // keycode -> N it went to
    auto take = [&] (int n, const std::string& key, const std::string& from)
    {
        auto code = wall_keycode(key);
        if (!code)
        {
            LOGE("atlas: ", from, ": `", key, "` is not a key atlas knows");
            return false;
        }

        if (owner.count(*code))
        {
            LOGE("atlas: ", from, ": `", key, "` already goes to workspace ",
                owner[*code]);
            return false;
        }

        std::string label(1, (char)std::toupper((unsigned char)key[0]));
        by_n[n] = {{(n - 1) % w, (n - 1) / w}, *code, label};
        owner[*code] = n;
        return true;
    };

    const std::string prefix = "workspace_";
    for (const auto& [name, value] : explicit_keys)
    {
        int n = 0;
        size_t used = 0;
        if (name.rfind(prefix, 0) == 0)
        {
            try {
                n = std::stoi(name.substr(prefix.size()), &used);
            } catch (...)
            {
                n = 0;
            }
        }

        if ((n < 1) || (n > w * h) ||
            (used != name.size() - prefix.size()))
        {
            LOGE("atlas: wall_keys/", name, ": not a workspace of the ", w,
                "x", h, " grid (want workspace_1 .. workspace_", w * h, ")");
            continue;
        }

        take(n, value, "wall_keys/" + name);
    }

    std::istringstream in(defaults);
    std::string tok;
    for (int n = 1; n <= w * h; n++)
    {
        if (by_n.count(n))
        {
            continue;
        }

        while (in >> tok)
        {
            auto code = wall_keycode(tok);
            if (code && owner.count(*code))
            {
                continue;   // an explicit entry has it; the next one, then
            }

            if (take(n, tok, "wall_keys_default"))
            {
                break;
            }
        }
    }

    std::vector<wall_key_t> out;
    for (auto& [n, k] : by_n)
    {
        out.push_back(k);
    }

    return out;
}
}

#pragma once

// The camera glide of smooth-scroll, apart from DF so it can be tested.

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <optional>
#include <utility>

namespace smooth_scroll {

// How long one step glides unless `smooth-scroll time` says otherwise.
constexpr uint32_t default_glide_ms = 400;

// Copies kept of arrays DF filled before its latest steps. With one, a held key's step that
// comes a frame early cuts the glide short; two carry the rest of it into the next glide, and
// the third still holds the tiles on screen when the key is let go right after such a step.
constexpr size_t max_ghosts = 3;

// Left edge of tile n, in pixels from the viewport origin, as DF's update_viewport_tile
// places it; floored for n < 0 so the tiles off the arrays' edge keep the same spacing.
inline int32_t tile_px(int32_t zoom, int32_t n) {
    const int64_t v = int64_t(zoom) * 32 * n;
    return int32_t(v >= 0 ? v / 128 : -((-v + 127) / 128));
}

// The keys that were down when a camera key last moved the camera, by SDL scancode. Which of
// them is the camera key is not known, so any of them going up counts as its release: if it
// was another one, the next repeat of the camera key moves on.
struct held_keys {
    std::array<uint8_t, 512> down{};

    // A camera key moved the camera; true if a key went down since the last time.
    bool press(const uint8_t *now) {
        bool fresh = false;
        for (size_t i = 0; i < down.size(); ++i) {
            fresh |= now[i] && !down[i];
            down[i] = now[i];
        }
        return fresh;
    }
    bool released(const uint8_t *now) const {
        for (size_t i = 0; i < down.size(); ++i)
            if (down[i] && !now[i])
                return true;
        return false;
    }
};

struct glide {
    // A glide never takes longer than this. Steps that come faster (a held key) glide for the
    // time between steps, so the map moves at a steady speed.
    uint32_t max_ms = default_glide_ms;
    bool vertical = false; // the axis of the glide and the ghosts
    float lag = 0;         // camera move still to show at step_ms, in tiles along the axis
    uint32_t step_ms = 0, glide_ms = 0;
    uint32_t key_ms = 0; // when a camera key's move last went through
    float pace = 0; // if not 0, the next step glides at this many ms per tile
    size_t ghosts = 0;                     // kept copies, newest first
    std::array<int32_t, max_ghosts> off{}; // corner of DF's arrays minus ghost i's corner, in tiles

    float lag_at(uint32_t now) const {
        const uint32_t t = now - step_ms;
        if (glide_ms == 0 || t >= glide_ms)
            return 0;
        return lag * (1.0f - float(t) / float(glide_ms));
    }

    // How far the map is drawn from its place at time now, in pixels.
    std::pair<int32_t, int32_t> shift_px(int32_t zoom, uint32_t now) const {
        const auto s = int32_t(std::lround(lag_at(now) * float(zoom) / 4)); // DF's zoom*32/128
        return vertical ? std::make_pair(0, s) : std::make_pair(s, 0);
    }

    // A camera key moved the camera at time now; false means the move must be undone. A held
    // key repeats every repeat_ms and the repeat let through is the one before the glide ends,
    // so a held key moves the map at the glide's speed. Timed from the key, not the step's
    // fill, so two repeats before one frame can't both pass and camera moves no key made (a
    // followed unit) never hold a key back. After a step that jumped, keys never wait.
    bool key_step(uint32_t now, uint32_t repeat_ms) {
        if (ghosts > 0 && now - key_ms + repeat_ms < max_ms)
            return false;
        key_ms = now;
        return true;
    }

    // The camera key was let go: how far to move the camera so that the map stops at the next
    // whole tile. Unless it is 0, the caller moves the camera and the next step glides there
    // at the speed the map has now.
    int32_t stop_move(uint32_t now) {
        const auto d = -int32_t(lag_at(now)); // whole tiles still to go
        if (d)
            pace = float(glide_ms) / std::fabs(lag);
        return d;
    }

    // A key was pressed anew and moved the camera by d tiles: that step takes the full time,
    // however soon it comes after the last one.
    void new_press(uint32_t now, int32_t d) {
        key_ms = now;
        pace = float(max_ms) / float(std::abs(d));
    }

    void drop() {
        lag = 0;
        pace = 0;
        ghosts = 0;
    }

    // The camera moved by (step_x, step_y) tiles and DF has refilled its arrays there. The
    // caller keeps the arrays shown before as the new ghost 0 and moves the others down one,
    // dropping the last. Returns false when the map has to jump instead; no ghost is kept.
    bool step(int32_t step_x, int32_t step_y, int32_t dim_x, int32_t dim_y, uint32_t now) {
        const bool v = step_y != 0;
        const int32_t d = v ? step_y : step_x;
        // shortcut: a diagonal step jumps, since the corners it uncovers were never filled
        // and no copy holds them; worth a ghost per axis if diagonal moves turn out common.
        if ((step_x && step_y) || std::abs(d) >= (v ? dim_y : dim_x)) {
            drop();
            return false;
        }
        float now_lag = lag_at(now);
        if (v != vertical) { // the ghosts lie along the other axis: that axis lands at once
            ghosts = 0;
            now_lag = 0;
            vertical = v;
        }
        ghosts = std::min(ghosts + 1, max_ghosts);
        for (size_t i = ghosts - 1; i > 0; --i)
            off[i] = off[i - 1] + d;
        off[0] = d;
        // Go on from where the map is drawn, as far as the kept arrays reach.
        int32_t lo = 0, hi = 0;
        for (size_t i = 0; i < ghosts; ++i) {
            lo = std::min(lo, off[i]);
            hi = std::max(hi, off[i]);
        }
        lag = std::clamp(now_lag + float(d), float(lo), float(hi));
        glide_ms = pace > 0 ? uint32_t(std::lround(pace * std::fabs(lag)))
                            : std::min(now - step_ms, max_ms);
        pace = 0;
        step_ms = now;
        return true;
    }

    // Where tile (gx, gy) of ghost i goes on screen, in pixels from the unshifted origin, for
    // a map drawn shifted by (sx, sy) pixels over arrays of dim_x by dim_y tiles. Empty when
    // DF's arrays or a newer ghost hold that map tile, or it is off the viewport.
    std::optional<std::pair<int32_t, int32_t>> ghost_tile_px(int32_t zoom, int32_t dim_x,
                                                             int32_t dim_y, int32_t sx, int32_t sy,
                                                             size_t i, int32_t gx, int32_t gy) const {
        const int32_t dim = vertical ? dim_y : dim_x;
        const int32_t n = (vertical ? gy : gx) - off[i]; // the same map tile in DF's arrays
        if (n >= 0 && n < dim)
            return std::nullopt;
        for (size_t j = 0; j < i; ++j)
            if (n + off[j] >= 0 && n + off[j] < dim)
                return std::nullopt;
        const int32_t px = sx + tile_px(zoom, vertical ? gx : n);
        const int32_t py = sy + tile_px(zoom, vertical ? n : gy);
        if (px + tile_px(zoom, 1) <= 0 || px >= tile_px(zoom, dim_x) ||
            py + tile_px(zoom, 1) <= 0 || py >= tile_px(zoom, dim_y))
            return std::nullopt;
        return std::make_pair(px, py);
    }
};

} // namespace smooth_scroll

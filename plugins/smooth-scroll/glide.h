#pragma once

// The camera glide of smooth-scroll, apart from DF so it can be tested.

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <optional>
#include <utility>

namespace smooth_scroll {

// A glide never takes longer than this. Steps that come faster (a held key) glide for the
// time between steps, so the map moves at a steady speed.
constexpr uint32_t max_glide_ms = 3000; // TEST BUILD ONLY: slow glide for screenshots

// Left edge of tile n, in pixels from the viewport origin, as DF's update_viewport_tile
// places it; floored for n < 0 so the tiles off the arrays' edge keep the same spacing.
inline int32_t tile_px(int32_t zoom, int32_t n) {
    const int64_t v = int64_t(zoom) * 32 * n;
    return int32_t(v >= 0 ? v / 128 : -((-v + 127) / 128));
}

struct glide {
    int32_t dx = 0, dy = 0;     // corner of DF's arrays minus the ghost's corner, in tiles
    float lag_x = 0, lag_y = 0; // part of the step still to go at step_ms, in tiles
    uint32_t step_ms = 0, glide_ms = 0;

    float lag_at(float lag, uint32_t now) const {
        const uint32_t t = now - step_ms;
        if (glide_ms == 0 || t >= glide_ms)
            return 0;
        return lag * (1.0f - float(t) / float(glide_ms));
    }

    // How far the map is drawn from its place at time now, in pixels.
    std::pair<int32_t, int32_t> shift_px(int32_t zoom, uint32_t now) const {
        const float w = float(tile_px(zoom, 1));
        return {int32_t(std::lround(lag_at(lag_x, now) * w)),
                int32_t(std::lround(lag_at(lag_y, now) * w))};
    }

    void drop() { lag_x = lag_y = 0; }

    // The camera moved by (step_x, step_y) tiles and the arrays are about to be refilled;
    // the caller keeps a copy of the old ones (the ghost). Returns false when the map has
    // to jump instead, and then the ghost is not needed.
    bool step(int32_t step_x, int32_t step_y, int32_t dim_x, int32_t dim_y, uint32_t now) {
        // shortcut: a diagonal step jumps, since the corners it uncovers were never filled
        // and neither copy holds them; worth a second ghost if diagonal moves turn out common.
        if ((step_x && step_y) || std::abs(step_x) >= dim_x || std::abs(step_y) >= dim_y) {
            drop();
            return false;
        }
        // Keep gliding from where the map is now on the axis that moves; the other axis
        // lands at once, since the new ghost does not hold what that axis still shows.
        const auto next = [](float lag, int32_t d) {
            return d ? std::clamp(lag + float(d), float(std::min(0, d)), float(std::max(0, d))) : 0.0f;
        };
        lag_x = next(lag_at(lag_x, now), step_x);
        lag_y = next(lag_at(lag_y, now), step_y);
        glide_ms = std::min(now - step_ms, max_glide_ms);
        step_ms = now;
        dx = step_x;
        dy = step_y;
        return true;
    }

    // Where ghost tile (gx, gy) goes on screen, in pixels from the unshifted origin, for a
    // map drawn shifted by (sx, sy) pixels over arrays of dim_x by dim_y tiles. Empty when
    // DF's arrays hold that map tile or it is off the viewport.
    std::optional<std::pair<int32_t, int32_t>> ghost_tile_px(int32_t zoom, int32_t dim_x,
                                                             int32_t dim_y, int32_t sx, int32_t sy,
                                                             int32_t gx, int32_t gy) const {
        const int32_t ix = gx - dx, iy = gy - dy; // the same map tile in DF's arrays
        if (ix >= 0 && ix < dim_x && iy >= 0 && iy < dim_y)
            return std::nullopt;
        const int32_t px = sx + tile_px(zoom, ix), py = sy + tile_px(zoom, iy);
        if (px + tile_px(zoom, 1) <= 0 || px >= tile_px(zoom, dim_x) ||
            py + tile_px(zoom, 1) <= 0 || py >= tile_px(zoom, dim_y))
            return std::nullopt;
        return std::make_pair(px, py);
    }
};

} // namespace smooth_scroll

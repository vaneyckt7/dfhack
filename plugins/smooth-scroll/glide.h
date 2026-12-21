#pragma once

// The scrolling of smooth-scroll, apart from DF so it can be tested.

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <optional>
#include <utility>

namespace smooth_scroll {

// How fast a held camera key moves the map, in tiles per second, unless `smooth-scroll speed`
// says otherwise.
constexpr float default_speed = 25;

// A camera move no held key made (a script, a followed unit) glides for at most this long.
constexpr uint32_t step_ms = 400;

// After a longer gap between two frames the map goes on from where it was.
constexpr uint32_t max_frame_ms = 100;

// Copies kept of arrays DF filled before the camera's latest moves. A diagonal scroll needs two,
// as its moves along x and y take turns and each uncovers another edge; turning back in the
// middle of it needs one more.
// shortcut: on a diagonal, part of the tile in two opposite corners stays empty. DF never filled
// those tiles, so more copies do not help; filling them needs another source than its arrays.
constexpr size_t max_ghosts = 3;

// Left edge of tile n, in pixels from the viewport origin, as DF's update_viewport_tile
// places it; floored for n < 0 so the tiles off the arrays' edge keep the same spacing.
inline int32_t tile_px(int32_t zoom, int32_t n) {
    const int64_t v = int64_t(zoom) * 32 * n;
    return int32_t(v >= 0 ? v / 128 : -((-v + 127) / 128));
}

// Calls copy(first, count) for each run of tiles that left DF's arrays when the camera moved by
// (dx, dy): all a ghost is ever asked for. DF keeps tile (x, y) at x * dim_y + y.
template <class Copy>
void lost_tiles(int32_t dx, int32_t dy, int32_t dim_x, int32_t dim_y, Copy copy) {
    const int32_t rows = std::abs(dy), first_row = dy < 0 ? dim_y - rows : 0;
    for (int32_t x = 0; x < dim_x; ++x) {
        if (x - dx < 0 || x - dx >= dim_x)
            copy(size_t(x * dim_y), size_t(dim_y));
        else if (rows)
            copy(size_t(x * dim_y + first_row), size_t(rows));
    }
}

enum direction { up, down, left, right };

// Which physical key scrolls in each direction. DF only says that a camera key was pressed, so
// the key is taken to be the one known for that direction, else the one that went down last.
struct held_keys {
    // DF may handle a tap only after the key is up; it still counts for this many frames.
    static constexpr int tap_frames = 4;
    struct physical {
        bool down = false;
        uint32_t since = 0; // when it went down, 0 once it no longer counts
        int up_frames = 0;
    };
    struct key {
        size_t code = 0; // SDL scancode, 0 for none
        bool fast = false;
        bool moved = false; // has moved the map for at least a frame
    };
    std::array<physical, 512> board{};
    std::array<key, 4> keys{};
    // The scancode seen for each direction. Until one is, DF's default: W, S, A, D.
    std::array<size_t, 4> known{26, 22, 4, 7};
    uint32_t presses = 0;

    // SDL saw a key go down (or repeat) or up.
    void event(size_t code, bool down) {
        if (code >= board.size())
            return;
        auto &p = board[code];
        if (down && !p.down)
            p.since = ++presses;
        p.down = down;
        p.up_frames = 0;
    }

    // Call before each frame's push: a key that is up stops, after at least one frame.
    void frame() {
        for (auto &p : board)
            if (!p.down && p.since && ++p.up_frames > tap_frames)
                p.since = 0;
        for (auto &k : keys) {
            if (k.moved && !board[k.code].down)
                k = {};
            k.moved = k.code != 0;
        }
    }

    // DF moved the camera for a camera key. False if no key is down that could be it (a script
    // sent it).
    bool press(direction dir, bool fast) {
        if (!keys[dir].code) {
            size_t last = 0;
            int candidates = 0;
            for (size_t i = 1; i < board.size(); ++i) {
                const bool modifier = i >= 224 && i <= 231;
                const bool taken = std::any_of(keys.begin(), keys.end(),
                                               [i](const key &k) { return k.code == i; });
                if (modifier || taken || !board[i].since)
                    continue;
                ++candidates;
                if (i == known[dir]) {
                    last = i;
                    break;
                }
                if (board[i].since > board[last].since)
                    last = i;
            }
            if (candidates == 1)
                known[dir] = last;
            keys[dir].code = last;
        }
        keys[dir].fast = fast;
        return keys[dir].code != 0;
    }

    // Where the held keys push the map along one axis: -1, 0 or 1, twice that if fast.
    int push(direction back, direction ahead) const {
        const auto one = [this](direction d) { return keys[d].code ? 1 + keys[d].fast : 0; };
        return one(ahead) - one(back);
    }
};

// One axis of the map's place on screen.
struct axis {
    float lag = 0;  // the camera's place minus the map's on screen, in tiles
    float rate = 0; // how fast the map goes to the camera, in tiles per ms

    // The map goes on towards the camera for ms.
    void settle(uint32_t ms) {
        const float d = std::min(rate * float(ms), std::fabs(lag));
        lag -= std::copysign(d, lag);
    }

    // A held key moves the map at v tiles per ms for ms. Returns the camera's new place: the
    // next whole tile ahead of the map, so DF fills the tiles coming into view. The camera goes
    // no further than lo..hi unless it is there already.
    int32_t scroll(int32_t camera, float v, uint32_t ms, int32_t lo, int32_t hi) {
        const float from = float(camera) - lag;
        float to = from + v * float(ms);
        const auto next = int32_t(v > 0 ? std::ceil(to - 1e-3f) : std::floor(to + 1e-3f));
        const int32_t n = std::clamp(next, std::min(lo, camera), std::max(hi, camera));
        to = v > 0 ? std::min(to, float(n)) : std::max(to, float(n));
        lag = float(n) - to;
        rate = std::fabs(v);
        return n;
    }
};

// When to have DF redraw the minimap, for the box that shows the camera. One redraw takes about
// 3 ms (measured under Wine), far more than the rest of the plugin, so not for every tile.
struct minimap_redraw {
    static constexpr uint32_t every_ms = 200;
    bool due = false;
    uint32_t last = 0;

    // Call each frame. True if DF should redraw now: at times during a scroll, and at its end.
    bool frame(bool moved, bool scrolling, uint32_t now) {
        due |= moved;
        if (!due || (scrolling && now - last < every_ms))
            return false;
        due = false;
        last = now;
        return true;
    }
};

struct glide {
    axis x, y;
    uint32_t jump_ms = 0;                    // time of the last camera move no held key made
    size_t ghosts = 0;                       // kept copies, newest first
    std::array<int32_t, max_ghosts> off_x{}; // corner of DF's arrays minus ghost i's corner
    std::array<int32_t, max_ghosts> off_y{};

    // How far the map is drawn from its place, in pixels.
    std::pair<int32_t, int32_t> shift_px(int32_t zoom) const {
        const auto px = [zoom](float lag) { // DF's zoom*32/128
            return int32_t(std::lround(lag * float(zoom) / 4));
        };
        return {px(x.lag), px(y.lag)};
    }

    void drop() {
        x.lag = y.lag = 0;
        ghosts = 0;
    }

    // DF has refilled its arrays with the camera moved by (dx, dy) tiles. The caller keeps the
    // arrays shown before as the new ghost 0 and moves the others down one, dropping the last.
    // Returns false when none of the old arrays is of use; the map then jumps.
    bool keep(int32_t dx, int32_t dy, int32_t dim_x, int32_t dim_y) {
        if (std::abs(dx) >= dim_x || std::abs(dy) >= dim_y) {
            drop();
            return false;
        }
        ghosts = std::min(ghosts + 1, max_ghosts);
        for (size_t i = ghosts - 1; i > 0; --i) {
            off_x[i] = off_x[i - 1] + dx;
            off_y[i] = off_y[i - 1] + dy;
        }
        off_x[0] = dx;
        off_y[0] = dy;
        return true;
    }

    // After keep, for a move no held key made: glide there, as far as the kept arrays reach.
    void follow(int32_t dx, int32_t dy, uint32_t now) {
        const uint32_t ms = std::clamp(now - jump_ms, 1u, step_ms);
        jump_ms = now;
        // shortcut: a diagonal move jumps, since the corners it uncovers were never filled
        // and no copy holds them.
        if (dx && dy) {
            x.lag = y.lag = 0;
            return;
        }
        const auto go = [&](axis &a, axis &other, int32_t d, const auto &off, const auto &off2) {
            int32_t lo = 0, hi = 0;
            for (size_t i = 0; i < ghosts && !off2[i]; ++i) {
                lo = std::min(lo, off[i]);
                hi = std::max(hi, off[i]);
            }
            a.lag = std::clamp(a.lag + float(d), float(lo), float(hi));
            a.rate = std::fabs(a.lag) / float(ms);
            other.lag = 0; // the other axis lands at once
        };
        if (dx)
            go(x, y, dx, off_x, off_y);
        else
            go(y, x, dy, off_y, off_x);
    }

    // Where tile (gx, gy) of ghost i goes on screen, in pixels from the unshifted origin, for
    // a map drawn shifted by (sx, sy) pixels over arrays of dim_x by dim_y tiles. Empty when
    // DF's arrays or a newer ghost hold that map tile, or it is off the viewport.
    std::optional<std::pair<int32_t, int32_t>> ghost_tile_px(int32_t zoom, int32_t dim_x,
                                                             int32_t dim_y, int32_t sx, int32_t sy,
                                                             size_t i, int32_t gx, int32_t gy) const {
        const auto held = [&](int32_t tx, int32_t ty) {
            return tx >= 0 && tx < dim_x && ty >= 0 && ty < dim_y;
        };
        const int32_t nx = gx - off_x[i], ny = gy - off_y[i]; // the same map tile in DF's arrays
        if (held(nx, ny))
            return std::nullopt;
        for (size_t j = 0; j < i; ++j)
            if (held(nx + off_x[j], ny + off_y[j]))
                return std::nullopt;
        const int32_t px = sx + tile_px(zoom, nx), py = sy + tile_px(zoom, ny);
        if (px + tile_px(zoom, 1) <= 0 || px >= tile_px(zoom, dim_x) ||
            py + tile_px(zoom, 1) <= 0 || py >= tile_px(zoom, dim_y))
            return std::nullopt;
        return std::make_pair(px, py);
    }

    // Calls draw(gx, gy, px) for every tile of ghost i that ghost_tile_px puts on screen, looking
    // only along the edges the shift uncovers.
    template <class Draw>
    void each_ghost_tile(int32_t zoom, int32_t dim_x, int32_t dim_y, int32_t sx, int32_t sy,
                         size_t i, Draw draw) const {
        const int32_t tile = std::max(tile_px(zoom, 1), 1);
        const int32_t reach_x = std::abs(sx) / tile + 1, reach_y = std::abs(sy) / tile + 1;
        const int32_t x_end = std::min(dim_x - off_x[i], dim_x + reach_x);
        const int32_t y_end = std::min(dim_y - off_y[i], dim_y + reach_y);
        for (int32_t x = std::max(-off_x[i], -reach_x); x < x_end; ++x)
            for (int32_t y = std::max(-off_y[i], -reach_y); y < y_end; ++y) {
                if (x >= 0 && x < dim_x && y >= 0 && y < dim_y)
                    y = dim_y; // over the tiles DF's arrays hold
                const int32_t gx = x + off_x[i], gy = y + off_y[i];
                if (y < y_end)
                    if (const auto px = ghost_tile_px(zoom, dim_x, dim_y, sx, sy, i, gx, gy))
                        draw(gx, gy, *px);
            }
    }
};

} // namespace smooth_scroll

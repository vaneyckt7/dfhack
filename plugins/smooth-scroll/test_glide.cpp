#ifdef NDEBUG
#undef NDEBUG
#endif

#include <cassert>
#include <cmath>
#include <cstdint>
#include <vector>

#include "glide.h"

using smooth_scroll::glide;
using smooth_scroll::tile_px;

namespace {

// Every pixel along the glide axis is drawn once, by a tile of DF's arrays or of a ghost:
// none left empty, none drawn over with older data.
void check_covered(const glide &g, int32_t zoom, int32_t dim_x, int32_t dim_y, uint32_t now) {
    const auto [sx, sy] = g.shift_px(zoom, now);
    const int32_t dim = g.vertical ? dim_y : dim_x, s = g.vertical ? sy : sx;
    const int32_t w = zoom * 32 / 128, view = tile_px(zoom, dim);
    std::vector<int> drawn(size_t(view), 0);
    const auto mark = [&](int32_t px) {
        for (int32_t p = std::max(px, 0); p < std::min(px + w, view); ++p)
            ++drawn[size_t(p)];
    };
    for (int32_t n = 0; n < dim; ++n)
        mark(s + tile_px(zoom, n));
    for (size_t i = 0; i < g.ghosts; ++i)
        for (int32_t n = 0; n < dim; ++n)
            if (auto px = g.ghost_tile_px(zoom, dim_x, dim_y, sx, sy, i, g.vertical ? 0 : n,
                                          g.vertical ? n : 0)) {
                const int32_t p = g.vertical ? px->second : px->first;
                assert(p + w > 0 && p < view); // never drawn outside the viewport
                mark(p);
            }
    for (int32_t p = 0; p < view; ++p)
        assert(drawn[size_t(p)] == 1);
}

} // namespace

int main() {
    // Tile spacing as DF draws it: 32 px at zoom 128, 48 px at 192, floored below 0.
    assert(tile_px(128, 1) == 32 && tile_px(192, 1) == 48 && tile_px(192, 25) == 1200);
    assert(tile_px(100, 1) == 25 && tile_px(100, -1) == -25 && tile_px(101, -1) == -26);

    // A first step glides for the longest time, starting a whole step back.
    {
        glide d;
        assert(d.step(10, 0, 25, 17, 1000) && d.glide_ms == smooth_scroll::default_glide_ms);
        glide g{.max_ms = 150};
        assert(g.step(10, 0, 25, 17, 1000));
        assert(g.glide_ms == 150 && g.lag == 10 && !g.vertical);
        assert(g.shift_px(192, 1000) == std::make_pair(480, 0));
        assert(g.shift_px(192, 1075).first == 240);
        assert(g.shift_px(192, 1150).first == 0 && g.shift_px(192, 5000).first == 0);
        // At a zoom off DF's 4-step grid, the map starts within a pixel of where it was.
        glide h{.max_ms = 150};
        assert(h.step(10, 0, 25, 17, 1000));
        const int32_t s = h.shift_px(101, 1000).first;
        for (int32_t gx = 10; gx < 25; ++gx) // drawn at tile_px(gx) before the step
            assert(std::abs(s + tile_px(101, gx - 10) - tile_px(101, gx)) <= 1);
    }

    // Held key: a step that comes early carries the rest of the glide on instead of jumping.
    {
        glide g{.max_ms = 150};
        assert(g.step(10, 0, 25, 17, 1000));
        assert(g.step(10, 0, 25, 17, 1150) && g.lag == 10 && g.glide_ms == 150);
        const float left = g.lag_at(1290); // 140 ms into a 150 ms glide: 2/3 tile to go
        assert(g.step(10, 0, 25, 17, 1290));
        assert(std::fabs(g.lag - (left + 10)) < 1e-4f && g.glide_ms == 140);
        assert(g.ghosts == 3 && g.off[0] == 10 && g.off[1] == 20 && g.off[2] == 30);
        // Beyond what the ghosts hold, the map jumps to the oldest one.
        g.new_press(1291, 10);
        assert(g.step(10, 0, 25, 17, 1291) && g.step(10, 0, 25, 17, 1292));
        assert(g.lag == 30 && g.off[0] == 10 && g.off[2] == 30);
    }

    // Reversing mid-glide keeps the map where it is drawn.
    {
        glide g{.max_ms = 150};
        assert(g.step(10, 0, 25, 17, 1000));
        assert(g.step(-10, 0, 25, 17, 1075)); // 5 tiles left to go, then 10 back
        assert(g.lag == -5.0f && g.shift_px(128, 1075).first == -160);
        check_covered(g, 128, 25, 17, 1075);
    }

    // The other axis lands at once; a diagonal or a step as wide as the view jumps.
    {
        glide g{.max_ms = 150};
        assert(g.step(10, 0, 25, 17, 1000));
        assert(g.step(0, -10, 25, 17, 1050));
        assert(g.vertical && g.lag == -10 && g.ghosts == 1 && g.off[0] == -10);
        assert(g.shift_px(192, 1050) == std::make_pair(0, -480));
        assert(!g.step(10, 10, 25, 17, 1060) && g.ghosts == 0);
        assert(g.shift_px(192, 1060) == std::make_pair(0, 0));
        assert(!g.step(25, 0, 25, 17, 1070) && !g.step(0, -17, 25, 17, 1080));
        assert(g.step(24, 0, 25, 17, 1090));
    }

    // Ghost tiles land exactly in the strip the shifted map uncovers.
    {
        glide g{.max_ms = 150};
        assert(g.step(10, 0, 25, 17, 1000)); // camera moved right: map drawn 480 px right
        int drawn = 0;
        for (int32_t gx = 0; gx < 25; ++gx)
            for (int32_t gy = 0; gy < 17; ++gy)
                if (auto px = g.ghost_tile_px(192, 25, 17, 480, 0, 0, gx, gy)) {
                    assert(gx < 10 && px->first == gx * 48 && px->second == gy * 48);
                    ++drawn;
                }
        assert(drawn == 10 * 17);
    }

    // A held key (a repeat every 150 ms) steps once per glide, at the last repeat before its end.
    {
        glide k{.max_ms = 1200};
        assert(k.key_step(1000, 150) && k.step(10, 0, 25, 17, 1005));
        assert(!k.key_step(1150, 150) && !k.key_step(2049, 150));
        assert(k.key_step(2050, 150));
        assert(!k.key_step(2060, 150)); // a second repeat before that step's frame
        assert(k.step(10, 0, 25, 17, 2065));
        k.drop(); // a jump: the next key goes at once
        assert(k.key_step(2100, 150));
        glide f{.max_ms = 1200}; // the camera followed a unit: a key goes at once
        assert(f.step(1, 0, 25, 17, 5000) && f.key_step(5010, 150));
        glide q{.max_ms = 100}; // a glide shorter than the repeat never holds a key back
        assert(q.key_step(1000, 150) && q.step(10, 0, 25, 17, 1000) && q.key_step(1001, 150));
    }

    // Letting go stops the map at the next whole tile, at the same speed, wherever it is.
    for (int32_t dir : {1, -1})
        for (uint32_t steps : {1u, 2u})
            for (uint32_t t = 1; t < 1200; ++t) {
                glide g{.max_ms = 1200};
                assert(g.step(10 * dir, 0, 25, 17, 5000));
                if (steps == 2)
                    assert(g.step(10 * dir, 0, 25, 17, 6100)); // a little of the first is left
                const uint32_t now = g.step_ms + t;
                const float was = g.lag_at(now), speed = std::fabs(g.lag) / float(g.glide_ms);
                const int32_t d = g.stop_move(now);
                assert(std::fabs(was + float(d)) < 1 && d * dir <= 0);
                if (!d)
                    continue;
                assert(g.step(d, 0, 25, 17, now));
                assert(std::fabs(g.lag_at(now) - (was + float(d))) < 1e-2f); // no jump
                assert(std::fabs(float(g.glide_ms) - std::fabs(g.lag) / speed) <= 0.51f);
                check_covered(g, 128, 25, 17, now);
                assert(g.stop_move(now) == 0);
                // The next step is an ordinary one again.
                assert(g.step(10 * dir, 0, 25, 17, now + 5000) && g.glide_ms == 1200);
            }

    // A new press soon after another step keeps the speed: let go and press again, or turn back.
    {
        glide g{.max_ms = 1200};
        assert(g.step(10, 0, 25, 17, 5000));
        g.new_press(5120, 10);
        assert(g.step(-10, 0, 25, 17, 5120)); // 9 tiles to go, then 10 back
        assert(std::fabs(g.lag + 1) < 1e-4f && g.glide_ms == 120);
        g.new_press(5250, 10);
        assert(g.step(10, 0, 25, 17, 5250) && g.lag == 10 && g.glide_ms == 1200);
        assert(!g.key_step(5400, 150)); // and holds its own repeats back
    }

    // A press is new while its key was not down before; any of the keys going up is a release.
    {
        smooth_scroll::held_keys h;
        std::array<uint8_t, 512> k{};
        assert(!h.press(k.data()) && !h.released(k.data())); // a script's key: none is down
        k[26] = 1;
        assert(h.press(k.data()) && !h.press(k.data()) && !h.released(k.data()));
        k[7] = 1;
        assert(!h.released(k.data()) && h.press(k.data()));
        k[26] = 0;
        assert(h.released(k.data()));
    }

    // Any run of steps, at any moment: no gap in the map.
    for (int32_t zoom : {64, 128, 192, 256})
    for (uint32_t max_ms : {150u, smooth_scroll::default_glide_ms, 3000u}) {
        uint32_t seed = 12345, now = 1000;
        const auto rnd = [&](uint32_t n) {
            seed = seed * 1103515245u + 12345u;
            return (seed >> 8) % n;
        };
        glide g{.max_ms = max_ms};
        int jumps = 0;
        for (int i = 0; i < 20000; ++i) {
            const int32_t d = int32_t(1 + rnd(24)) * (rnd(5) ? 1 : -1);
            const bool vertical = rnd(8) == 0;
            const uint32_t gap = 1 + rnd(200);
            check_covered(g, zoom, 25, 25, now + rnd(gap));
            now += gap;
            if (!g.step(vertical ? 0 : d, vertical ? d : 0, 25, 25, now))
                ++jumps;
            check_covered(g, zoom, 25, 25, now);
        }
        assert(jumps == 0);
    }
    return 0;
}

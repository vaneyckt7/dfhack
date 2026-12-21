#ifdef NDEBUG
#undef NDEBUG
#endif

#include <cassert>
#include <cstdint>

#include "glide.h"

using smooth_scroll::glide;
using smooth_scroll::tile_px;

int main() {
    // Tile spacing as DF draws it: 32 px at zoom 128, 48 px at 192, floored below 0.
    assert(tile_px(128, 1) == 32 && tile_px(192, 1) == 48 && tile_px(192, 25) == 1200);
    assert(tile_px(100, 1) == 25 && tile_px(100, -1) == -25 && tile_px(101, -1) == -26);

    // A first step glides for the longest time and the map starts a whole step back.
    {
        glide g;
        g.step_ms = 0;
        assert(g.step(10, 0, 25, 17, 1000));
        assert(g.glide_ms == smooth_scroll::max_glide_ms && g.lag_x == 10 && g.lag_y == 0);
        assert(g.shift_px(192, 1000).first == 480);
        assert(g.shift_px(192, 1075).first == 240);
        assert(g.shift_px(192, 1150).first == 0 && g.shift_px(192, 5000).first == 0);
    }

    // Held key: steps 150 ms apart chain into a steady glide, never more than a step behind.
    {
        glide g;
        assert(g.step(10, 0, 25, 17, 1000));
        assert(g.step(10, 0, 25, 17, 1100)); // a third of the first step left: 10 + 3.33
        assert(g.lag_x == 10 && g.glide_ms == 100);
        assert(g.step(10, 0, 25, 17, 1150));
        assert(g.glide_ms == 50);
        // Reversing mid-glide keeps the map where it is drawn, within the new step.
        assert(g.step(-10, 0, 25, 17, 1175)); // 5 left, then 5 - 10 = -5
        assert(g.lag_x == -5.0f && g.shift_px(128, 1175).first == -160);
    }

    // The other axis lands at once; a diagonal or a step as wide as the view jumps.
    {
        glide g;
        assert(g.step(10, 0, 25, 17, 1000));
        assert(g.step(0, -10, 25, 17, 1050));
        assert(g.lag_x == 0 && g.lag_y == -10 && g.dx == 0 && g.dy == -10);
        assert(!g.step(10, 10, 25, 17, 1060));
        assert(g.shift_px(192, 1060) == std::make_pair(0, 0));
        assert(!g.step(25, 0, 25, 17, 1070) && !g.step(0, -17, 25, 17, 1080));
        assert(g.step(24, 0, 25, 17, 1090));
    }

    // Ghost tiles fill exactly the strip the shifted map uncovers.
    {
        glide g;
        assert(g.step(10, 0, 25, 17, 1000)); // camera moved right: map drawn 480 px right
        const int32_t sx = g.shift_px(192, 1000).first;
        assert(sx == 480);
        int drawn = 0;
        for (int32_t gx = 0; gx < 25; ++gx)
            for (int32_t gy = 0; gy < 17; ++gy)
                if (auto px = g.ghost_tile_px(192, 25, 17, sx, 0, gx, gy)) {
                    assert(gx < 10 && px->first == gx * 48 && px->second == gy * 48);
                    ++drawn;
                }
        assert(drawn == 10 * 17);

        // Partway: only the ghost columns still on screen, butting the shifted map.
        const int32_t mid = g.shift_px(192, 1100).first; // a third left: 160 px
        assert(mid == 160);
        drawn = 0;
        for (int32_t gx = 0; gx < 25; ++gx)
            if (auto px = g.ghost_tile_px(192, 25, 17, mid, 0, gx, 0)) {
                assert(px->first + 48 > 0 && px->first < mid && gx >= 6 && gx < 10);
                ++drawn;
            }
        assert(drawn == 4); // columns at -32, 16, 64, 112 px; the first one half off screen
    }
    {
        glide g;
        assert(g.step(0, -10, 25, 17, 1000)); // camera moved up: map drawn 320 px up
        const int32_t sy = g.shift_px(128, 1000).second;
        assert(sy == -320);
        for (int32_t gy = 0; gy < 17; ++gy) {
            const auto px = g.ghost_tile_px(128, 25, 17, 0, sy, 3, gy);
            assert(px.has_value() == (gy >= 7));
            if (px)
                assert(px->second == gy * 32 && px->first == 3 * 32);
        }
    }
    return 0;
}

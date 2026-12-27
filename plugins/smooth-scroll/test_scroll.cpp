#ifdef NDEBUG
#undef NDEBUG
#endif

#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <map>
#include <optional>
#include <utility>
#include <vector>

#include "scroll.h"

using namespace smooth_scroll;

namespace {

// Each tile of the map has its own number, so that a test can tell which one is drawn.
int32_t number(df::coord2d tile) { return (tile.x + 500) * 1000 + tile.y + 500; }

// On this map each tile has a building with a top, a creature that sticks out of it in five directions,
// and a wall and slopes with shadows on all 8 tiles around it. So each tile has all the parts there are,
// by the names that DF has for them. The value of a part is the number of its owner. There is mud
// everywhere, so each tile's spatter joins that of the four neighbours next to it.
struct test_graphics {
    int32_t own = 0;
    uint8_t spatter_joins = 0; // these neighbours
    int32_t screentexpos_signpost = 0, screentexpos_up_creature = 0, screentexpos_upleft_creature = 0,
            screentexpos_upright_creature = 0, screentexpos_left_creature = 0, screentexpos_right_creature = 0;
    uint32_t screentexpos_shadow_flag = 0;

    // As the plugin does for an edge tile.
    void add_from_border(const test_graphics &from, uint8_t owners) {
        assert(from.own == own);
#define ADD(owner, name) if ((owners & owner) && !name) name = from.name;
        SMOOTH_SCROLL_PARTS(ADD)
#undef ADD
        screentexpos_shadow_flag |= from.screentexpos_shadow_flag & shadow_bits(owners);
        spatter_joins = from.spatter_joins;
    }
};

// What a tile looks like if DF knows these tiles. This says once more, by itself, where each part comes
// from, so that a mistake in scroll.h shows. DF's names for the shadows are in the comments.
template <class Known> test_graphics graphics_with(df::coord2d tile, Known known) {
    const auto owner_at = [&](int32_t dx, int32_t dy) {
        const df::coord2d owner = tile + df::coord2d(dx, dy);
        return known(owner) ? number(owner) : 0;
    };
    test_graphics graphics;
    graphics.own = number(tile);
    graphics.spatter_joins = neighbours_where(tile, known) & (north | south | west | east);
    graphics.screentexpos_signpost = owner_at(0, 1);
    graphics.screentexpos_up_creature = owner_at(0, 1);
    graphics.screentexpos_upleft_creature = owner_at(1, 1); // its body is to the lower right
    graphics.screentexpos_upright_creature = owner_at(-1, 1);
    graphics.screentexpos_left_creature = owner_at(1, 0);
    graphics.screentexpos_right_creature = owner_at(-1, 0);
    const struct { int32_t dx, dy; std::vector<int> bits; } shadows[] = {
        {0, 0, {1, 2}},                                  // ACCEPTS_SHADOW, IS_SHADOW_WALL: the tile itself
        {0, -1, {3, 23, 24, 25}}, {0, 1, {4, 12, 13, 14}}, // WALL_TO_N and x_S_OF_x, WALL_TO_S and x_N_OF_x
        {-1, 0, {5, 17, 19, 21}}, {1, 0, {6, 16, 18, 20}}, // WALL_TO_W and x_E_OF_x, WALL_TO_E and x_W_OF_x
        {-1, -1, {7, 26}}, {1, -1, {8, 22}}, {-1, 1, {9, 15}}, {1, 1, {10, 11}}};
    for (const auto &shadow : shadows)
        if (owner_at(shadow.dx, shadow.dy))
            for (const int bit : shadow.bits)
                graphics.screentexpos_shadow_flag |= 1u << (bit - 1);
    return graphics;
}

// What DF puts in its arrays for a tile: it leaves out the parts of owners outside the fill.
test_graphics fill_tile(df::coord2d tile, const df_view &fill) {
    assert(fill.contains(tile)); // DF's arrays have no other tiles
    return graphics_with(tile, [&](df::coord2d owner) { return fill.contains(owner); });
}

// DF's camera and the virtual camera as the plugin moves them, one call per frame.
struct cameras {
    smooth_scroll::virtual_camera virtual_camera;
    border_tiles<test_graphics> border;
    int32_t dim_x = 25, dim_y = 17;
    int32_t df_x, df_y;
    int32_t zoom = 32;
    int extra_fills = 0;
    uint32_t now_ms = 0;

    cameras() { jump_to(100, 100); }

    df::coord2d df_camera() const { return df::coord2d(df_x, df_y); }
    df_view view_at(int32_t x, int32_t y) const { return {df::coord2d(x, y), dim_x, dim_y}; }
    df_view view() const { return view_at(df_x, df_y); }
    float virtual_x() const { return virtual_camera.pos.x; }
    // Puts both cameras there, as when something else moved DF's.
    void jump_to(int32_t x, int32_t y) {
        df_x = x;
        df_y = y;
        virtual_camera.jump_to(df_camera());
    }
    void frame(float vx, float vy, uint32_t ms) {
        const int32_t px = df_x, py = df_y;
        const uint32_t last_ms = now_ms;
        now_ms += ms;
        const df::coord2d moved = virtual_camera.move(df_camera(), {vx, vy}, ms, df::coord2d(-12, -8), df::coord2d(179, 183));
        df_x = moved.x;
        df_y = moved.y;
        if (df_x != px || df_y != py)
            update_border(px, py, last_ms);
        if (virtual_camera.is_at(df_camera()))
            border.tiles.clear();
        else if (border.is_old(now_ms))
            border.tiles.clear();
        fill_incomplete_tiles();
        for (const auto &entry : border.tiles)
            assert(now_ms - entry.second.ms <= max_border_ms);
    }
    // As the plugin does, after the tiles that left df_view are copied.
    void fill_incomplete_tiles() {
        const auto shift = virtual_camera.shift_px(df_camera(), zoom);
        while (const auto fill = border.fill_for_incomplete_tile(shift, view())) {
            const df_view virtual_view = view().with_border(shift);
            for (int32_t x = 0; x < fill->dim_x; ++x)
                for (int32_t y = 0; y < fill->dim_y; ++y)
                    assert(virtual_view.contains(fill->df_camera + df::coord2d(x, y)));
            border.add_graphics(*fill, now_ms, view(), shift, [&](df::coord2d tile, test_graphics &graphics) {
                graphics = fill_tile(tile, *fill);
            });
            ++extra_fills;
            assert(extra_fills < 100000); // each fill must complete a tile
        }
    }
    void update_border(int32_t from_x, int32_t from_y, uint32_t ms) {
        const df_view old_df_view = view_at(from_x, from_y);
        const auto shift = virtual_camera.shift_px(df_camera(), zoom);
        border.update_graphics(old_df_view, ms, view(), shift, [&](df::coord2d tile, test_graphics &graphics) {
            graphics = fill_tile(tile, old_df_view);
        });
    }

    // Checks each tile in virtual_view: it has its own graphics, the parts of all tiles around it that
    // are in virtual_view, and spatter that joins theirs, whether these are in df_view or in the border.
    void check_parts() const {
        const auto shift = virtual_camera.shift_px(df_camera(), zoom);
        const df_view now = view();
        const auto check = [&](df::coord2d tile, const test_graphics &graphics) {
            const auto needed = graphics_with(tile, [&](df::coord2d owner) { return now.in_virtual_view(owner, shift); });
            const auto all = graphics_with(tile, [](df::coord2d) { return true; });
            // A part of an owner outside virtual_view may be there or not, but no part is ever wrong.
#define CHECK(owner, name) assert(graphics.name == all.name || (!graphics.name && !needed.name));
            CHECK(, own)
            SMOOTH_SCROLL_PARTS(CHECK)
#undef CHECK
            assert(!(needed.screentexpos_shadow_flag & ~graphics.screentexpos_shadow_flag));
            assert(!(needed.spatter_joins & ~graphics.spatter_joins));
        };
        std::map<df::coord2d, test_graphics> in_df_view;
        for (int32_t x = 0; x < dim_x; ++x)
            for (int32_t y = 0; y < dim_y; ++y)
                in_df_view[df_camera() + df::coord2d(x, y)] = fill_tile(df_camera() + df::coord2d(x, y), now);
        border.each_edge_tile_at_border(shift, now, [&](df::coord2d tile, const test_graphics &graphics, uint8_t owners) {
            // Only those in the border: the parts of the others are in df_view, and may be newer there.
            assert(owners == neighbours_where(tile, [&](df::coord2d owner) {
                return now.in_virtual_view(owner, shift) && !now.contains(owner);
            }));
            in_df_view.at(tile).add_from_border(graphics, owners);
        });
        for (const auto &[tile, graphics] : in_df_view)
            check(tile, graphics);
        now.each_border_tile_in_virtual_view(shift, [&](df::coord2d tile) {
            check(tile, border.tiles.at(tile).graphics);
        });
    }

    // Checks that the map covers virtual_view: every pixel drawn once, with the right graphics.
    void check_cover() {
        check_parts();
        const auto shift = virtual_camera.shift_px(df_camera(), zoom);
        const int32_t t = tile_start_px(zoom, 1);
        const int32_t w = tile_start_px(zoom, dim_x), h = tile_start_px(zoom, dim_y);
        std::vector<uint8_t> drawn(size_t(w * h), 0);
        const auto mark = [&](int32_t px, int32_t py) {
            assert(px >= -t && px <= w && py >= -t && py <= h); // at most just outside virtual_view
            for (int32_t j = std::max(py, 0); j < std::min(py + t, h); ++j)
                for (int32_t i = std::max(px, 0); i < std::min(px + t, w); ++i)
                    assert(!drawn[size_t(j * w + i)]++);
        };
        for (int32_t i = 0; i < dim_x; ++i)
            for (int32_t j = 0; j < dim_y; ++j) {
                const int32_t px = shift.x + tile_start_px(zoom, i);
                const int32_t py = shift.y + tile_start_px(zoom, j);
                if (px > -t && px < w && py > -t && py < h)
                    mark(px, py);
            }
        view().each_border_tile_in_virtual_view(shift, [&](df::coord2d tile) {
            mark(shift.x + tile_start_px(zoom, tile.x - df_x), shift.y + tile_start_px(zoom, tile.y - df_y));
        });
        for (const auto d : drawn)
            assert(d);
    }
};

bool near(float a, float b) { return std::fabs(a - b) < 2e-3f; }

// Tiles start where DF draws them, and the tile before df_view ends where df_view starts.
void test_tile_spacing() {
    assert(tile_start_px(128, 1) == 32 && tile_start_px(192, 1) == 48);
    assert(tile_start_px(192, 2) == 96 && tile_start_px(192, -1) == -48);
    assert(tile_start_px(101, 1) == 25 && tile_start_px(101, 4) == 101);
    for (int32_t zoom = 4; zoom < 1000; ++zoom)
        assert(tile_start_px(zoom, -1) + tile_start_px(zoom, 1) == 0);
}

// Held: the virtual camera moves at the set speed from the first frame, DF's under a tile ahead.
// Let go: it goes on at that speed to the next whole tile and no further.
void test_held_key_moves_the_map() {
    for (const float v : {0.008f, -0.008f, 0.025f, -0.025f, 0.1f})
        for (const uint32_t ms : {7u, 20u, 50u})
            for (int frames = 1; frames < 15; ++frames) {
                cameras s;
                for (int i = 1; i <= frames; ++i) {
                    s.frame(v, 0, ms);
                    assert(near(s.virtual_x(), 100 + v * float(ms) * float(i)));
                    assert((float(s.df_x) - s.virtual_x()) * (v > 0 ? 1 : -1) >= 0);
                    assert(std::fabs(float(s.df_x) - s.virtual_x()) < 1);
                }
                s.check_cover();
                const int32_t end = s.df_x;
                const float from = s.virtual_x();
                s.frame(0, 0, 1);
                assert(near(std::fabs(s.virtual_x() - from), std::min(std::fabs(v), std::fabs(float(end) - from))));
                s.frame(0, 0, 1000);
                assert(s.df_x == end && s.virtual_x() == float(end) && s.df_y == 100);
                assert(s.extra_fills == 0 || std::fabs(v) < 0.1f); // at a tile every 10 ms the border never gets old
            }
}

// Turning back starts from where the virtual camera is.
void test_turning_back() {
    cameras s;
    for (int i = 0; i < 5; ++i)
        s.frame(0.025f, 0, 20);
    s.frame(0.025f, 0, 8); // 2.7 tiles
    s.frame(-0.025f, 0, 8);
    assert(near(s.virtual_x(), 102.5f) && s.df_x == 102);
    s.check_cover();
    s.frame(0.025f, 0, 0); // no time passed: the virtual camera stands still
    assert(near(s.virtual_x(), 102.5f) && s.df_x == 103);
}

// The virtual camera stops at DF's limit. If it is already past that, it is not pulled back,
// and stops at the next whole tile.
void test_map_edge() {
    cameras s;
    for (int i = 0; i < 400; ++i)
        s.frame(0.025f, -0.025f, 20);
    assert(s.df_x == 179 && s.df_y == -8 && s.virtual_camera.is_at(s.df_camera()));
    for (int i = 0; i < 400; ++i)
        s.frame(-0.025f, 0.025f, 20);
    assert(s.df_x == -12 && s.df_y == 183 && s.virtual_camera.is_at(s.df_camera()));
    s.jump_to(185, 100);
    s.frame(0.025f, 0, 20);
    assert(s.df_x == 185 && s.virtual_x() == 185);
    s.frame(-0.025f, 0, 20);
    assert(s.df_x == 184 && near(s.virtual_x(), 184.5f));
    s.frame(0.025f, 0, 10); // turning back there goes no further out, and does not jump
    assert(s.df_x == 184 && near(s.virtual_x(), 184.25f));
    s.frame(0.025f, 0, 20); // and it stops on a whole tile
    assert(s.df_x == 184 && s.virtual_x() == 184);
    s.jump_to(-20, 100);
    s.frame(-0.025f, 0, 20);
    assert(s.df_x == -20 && s.virtual_x() == -20);
    s.frame(0.025f, 0, 20);
    s.frame(-0.025f, 0, 10);
    assert(s.df_x == -19 && near(s.virtual_x(), -19.25f));
    s.frame(-0.025f, 0, 20);
    assert(s.df_x == -19 && s.virtual_x() == -19);
}

// The virtual camera also moves many tiles in one frame: 40 at 400 tiles per second and 100 ms.
void test_big_step() {
    cameras s;
    s.frame(0.4f, 0, 100);
    assert(s.df_x == 140 && near(s.virtual_x(), 140));
    s.check_cover();
}

// Any keys at any time, straight or diagonal, leave no gap and lose no part. Also in views of a few
// tiles, and at speeds where the camera moves past a whole view in one frame.
void test_random_scrolling() {
    uint32_t seed = 12345;
    const auto rnd = [&](uint32_t n) {
        seed = seed * 1103515245u + 12345u;
        return (seed >> 8) % n;
    };
    for (const int32_t zoom : {16, 20, 32})
        for (const float speed : {0.005f, 0.025f, 0.2f})
            for (const auto &[dim_x, dim_y] : {std::pair{8, 5}, {3, 2}, {1, 4}, {1, 1}}) {
                cameras s;
                s.zoom = zoom;
                s.dim_x = dim_x;
                s.dim_y = dim_y;
                int vx = 0, vy = 0;
                for (int i = 0; i < 150; ++i) {
                    if (rnd(10) == 0) {
                        vx = int(rnd(3)) - 1;
                        vy = int(rnd(3)) - 1;
                    }
                    s.frame(speed * float(vx), speed * float(vy), 5 + rnd(35));
                    s.check_cover();
                }
            }
}

// After the key is let go the virtual camera catches up at the speed it had last, not at an earlier
// one.
void test_catch_up_speed() {
    cameras s;
    s.frame(0.024f, 0, 10); // fast, with Shift
    s.frame(0.012f, 0, 10); // Shift is let go
    s.frame(0, 0, 10);      // and the other key too
    assert(std::fabs(s.virtual_x() - 100.48f) < 0.001f);

    s.jump_to(100, 100);
    s.frame(0.012f, 0.024f, 10); // each axis has its own speed
    s.frame(0, 0, 10);
    assert(near(s.virtual_camera.pos.x, 100.24f) && near(s.virtual_camera.pos.y, 100.48f));
}

// The slowest speed, 1 tile per second, also moves the virtual camera when a frame takes 1 ms.
void test_slowest_speed() {
    cameras s;
    for (int i = 0; i < 1000; ++i)
        s.frame(0.001f, 0, 1);
    assert(std::fabs(s.virtual_x() - 101) < 0.01f);
}

// A steady diagonal scroll, whichever way, needs two extra fills for each tile it moves, also for the parts.
// It is a fast one, 41 ms for a tile, so its graphics do not get old.
void test_diagonal() {
    for (const int right : {1, -1})
        for (const int below : {1, -1}) {
            cameras s;
            for (int i = 0; i < 50; ++i) {
                s.frame(0.0241f * float(right), 0.0241f * float(below), 10);
                s.check_cover();
            }
            assert(s.df_x == 100 + 13 * right && s.df_y == 100 + 13 * below && s.extra_fills == 2 * 13);
            s.frame(0.1f * float(right), 0.1f * float(below), 45); // 4.5 tiles in one frame
            s.check_cover();
            assert(s.df_x == 100 + 17 * right && s.extra_fills == 2 * 17);
        }
}

// If the virtual camera needs longer for a tile than max_border_ms, DF fills the border again meanwhile.
// Each time takes one fill, or three in a diagonal scroll: two are for the tiles at the far ends.
void test_slow_scroll() {
    for (const int below : {0, 1, -1}) {
        cameras s;
        const int per_tile = below ? 2 : 0, per_refresh = below ? 3 : 1;
        for (int i = 1; i <= 87; ++i) { // at 1 tile per second; after that less than a pixel of the border is left
            s.frame(0.001f, 0.001f * float(below), 10);
            s.check_cover();
            // Its first graphics are from 0 ms, and at 60 ms they are too old, so in each 6th frame.
            assert(s.extra_fills == per_tile + i / 6 * per_refresh);
        }
    }
}

// Turning back again and again halfway through a tile, during a diagonal scroll, still draws the
// row that the move down took out of df_view.
void test_zigzag() {
    cameras s;
    s.frame(0.025f, 0, 20);  // DF's camera is at 101
    s.frame(0, 0.001f, 20);  // and one down
    for (int i = 0; i < 10; ++i) {
        s.frame(-0.025f, 0.001f, 20);
        s.check_cover();
        s.frame(0.025f, 0.001f, 20);
        s.check_cover();
    }
    assert(s.df_y == 101 && s.virtual_camera.pos.y < 100.5f);
}

// Any move of DF's camera, also past the edge of the map and of more than a df_view, keeps the tiles
// that virtual_view needs and no others.
void test_border_after_any_move() {
    uint32_t seed = 1;
    const auto rnd = [&](uint32_t n) {
        seed = seed * 1103515245u + 12345u;
        return int32_t((seed >> 8) % n);
    };
    cameras s;
    s.dim_x = 8;
    s.dim_y = 5;
    s.df_x = s.df_y = 0;
    for (int i = 0; i < 4000; ++i) {
        const int32_t from_x = s.df_x, from_y = s.df_y, most = i % 10 ? 3 : 12;
        s.df_x = std::clamp(from_x + rnd(uint32_t(2 * most + 1)) - most, -20, 20);
        s.df_y = std::clamp(from_y + rnd(uint32_t(2 * most + 1)) - most, -20, 20);
        s.virtual_camera.pos = {float(s.df_x) + float(rnd(3) - 1) / 2, float(s.df_y) + float(rnd(3) - 1) / 2};
        const auto shift = s.virtual_camera.shift_px(s.df_camera(), s.zoom);
        s.update_border(from_x, from_y, 0);
        for (const auto &[tile, kept] : s.border.tiles) {
            assert(s.view().in_virtual_view(tile, shift) && (!s.view().contains(tile) || s.view().in_edge(tile)));
            // A neighbour that was out of virtual_view for a while can have changed.
            assert(!(kept.known_neighbours & ~neighbours_where(tile, [&](df::coord2d neighbour) {
                return s.view().in_virtual_view(neighbour, shift);
            })));
        }
        for (int32_t tx = s.df_x - 1; tx < s.df_x + s.dim_x + 1; ++tx)
            for (int32_t ty = s.df_y - 1; ty < s.df_y + s.dim_y + 1; ++ty) {
                const auto in = [&](int32_t vx, int32_t vy) {
                    return tx >= vx && tx < vx + s.dim_x && ty >= vy && ty < vy + s.dim_y;
                };
                const auto found = s.border.tiles.find(df::coord2d(tx, ty));
                const bool known = found != s.border.tiles.end();
                const bool needed = !in(s.df_x, s.df_y) && s.view().in_virtual_view(df::coord2d(tx, ty), shift);
                assert(known || !needed || !in(from_x, from_y));
                assert(!known || found->second.graphics.own == number(df::coord2d(tx, ty)));
            }
    }
}

// The border is kept while the virtual camera is behind, and emptied when it has caught up.
void test_border_at_rest() {
    cameras s;
    s.frame(0.025f, 0, 20);
    s.frame(0, 0.025f, 20); // now only y is behind
    assert(s.virtual_x() == float(s.df_x) && s.virtual_camera.pos.y != float(s.df_y));
    assert(!s.border.tiles.empty());
    s.frame(0.025f, 0, 20); // and now only x
    assert(s.virtual_x() != float(s.df_x) && s.virtual_camera.pos.y == float(s.df_y));
    assert(!s.border.tiles.empty());
    s.frame(0, 0, 20);
    assert(s.border.tiles.empty());
}

// If DF's camera is half a tile to the right of the virtual camera, DF's picture is drawn half a
// tile to the right: 16 pixels at zoom 128.
void test_shift() {
    virtual_camera v;
    const df::coord2d df_camera(11, 20);
    v.pos.x = 10.5f;
    v.pos.y = 20.25f;
    const auto normal = v.shift_px(df_camera, 128), closer = v.shift_px(df_camera, 192);
    assert(normal.x == 16 && normal.y == -8 && closer.x == 24 && closer.y == -12);

    // It is rounded down.
    v.pos.x = 10.01f; // 31.68 pixels at zoom 128
    v.pos.y = 20.01f;
    assert(v.shift_px(df_camera, 128).x == 31 && v.shift_px(df_camera, 128).y == 0);
    v.pos.x = 10.15f; // 21.9 pixels at zoom 103, where a tile is 25.75
    assert(v.shift_px(df_camera, 103).x == 21);

    // One tile behind, the most there is, the border tiles still reach the edges of virtual_view,
    // also at zooms where a tile is not a whole number of pixels.
    v.pos.x = 10;
    v.pos.y = 21;
    for (int32_t zoom = 16; zoom <= 768; ++zoom) {
        const auto shift = v.shift_px(df_camera, zoom);
        assert(shift.x + tile_start_px(zoom, -1) <= 0);
        assert(shift.y + tile_start_px(zoom, 18) >= tile_start_px(zoom, 17)); // a df_view of 17 rows
    }

    v.jump_to(df_camera);
    assert(v.is_at(df_camera) && v.pos.x == 11 && v.pos.y == 20);
}

// virtual_view has one more column or row, on the side where the shift leaves room.
void test_virtual_view() {
    const df_view view = {df::coord2d(10, 20), 5, 4};
    for (const int32_t x : {-7, 0, 7})
        for (const int32_t y : {-7, 0, 7}) {
            const df_view all = view.with_border({x, y});
            assert(all.df_camera == df::coord2d(x > 0 ? 9 : 10, y > 0 ? 19 : 20));
            assert(all.dim_x == (x ? 6 : 5) && all.dim_y == (y ? 5 : 4));
        }
}

// The icon is at the first tile in df_view, column by column, or above it.
void test_icon_place() {
    // An L: column 3 has only its lowest tile, columns 4 and 5 have all three.
    const auto has_tile = [](df::coord2d tile) { return tile.x > 3 || tile.y == 7; };
    const auto place = [&](df_view view, df::coord2d from_tile) {
        return view.icon_place(df::coord2d(3, 5), df::coord2d(5, 7), from_tile, has_tile);
    };
    const df::coord2d on(0, 0), above(0, -1);
    assert(place({df::coord2d(0, 0), 20, 20}, on) == df::coord2d(3, 7));
    assert(place({df::coord2d(0, 0), 20, 20}, above) == df::coord2d(3, 6));
    assert(place({df::coord2d(4, 0), 20, 20}, on) == df::coord2d(4, 5));
    assert(place({df::coord2d(0, 0), 20, 7}, on) == df::coord2d(4, 5)); // without row 7
    assert(place({df::coord2d(4, 6), 20, 20}, on) == df::coord2d(4, 6));
    assert(!place({df::coord2d(4, 6), 20, 20}, above)); // row 5 is not in the view
    assert(!place({df::coord2d(0, 0), 4, 7}, on)); // has the box in it, but none of the tiles
    assert(place({df::coord2d(5, 7), 1, 1}, on) == df::coord2d(5, 7)); // the last tile
    assert(!place({df::coord2d(6, 0), 20, 20}, on));
}

// The minimap is redrawn at the first move, now and then during a scroll, and once at its end.
void test_minimap() {
    minimap_redraw m;
    int n = 0;
    for (uint32_t now = 1000; now < 1960; now += 20)
        n += m.should_redraw(true, true, now);
    assert(n == 5 && m.should_redraw(false, false, 1960) && !m.should_redraw(false, false, 2400));
    assert(m.should_redraw(true, true, 3000) && !m.should_redraw(false, true, 3300));
    // DF's camera stands still at the edge of the map while the key is still held.
    assert(m.should_redraw(true, true, 4000) && !m.should_redraw(true, true, 4100));
    assert(m.should_redraw(false, true, 4200));
}

// Keys: each direction takes the key that went down last, until that key is up.
void test_keys() {
    constexpr size_t w = 26, d = 7, v = 25, shift = 225;
    held_keys h;
    const auto set = [&](size_t code, bool is_down) {
        h.key_event(code, is_down);
        h.forget_released_keys();
    };
    h.forget_released_keys();
    assert(!h.start_scroll(up, false) && h.speed_factor(up, down) == 0); // a script's key
    set(v, true); // some other key is held all along
    set(w, true);
    assert(h.start_scroll(up, false) && h.start_scroll(up, false));
    assert(h.speed_factor(up, down) == -1);
    set(d, true);
    set(v, true); // SDL repeats the other key: it did not go down again
    assert(h.start_scroll(right, false) && h.speed_factor(left, right) == 1);
    assert(h.speed_factor(up, down) == -1);
    h.forget_released_keys();
    set(w, false);
    assert(h.speed_factor(up, down) == 0 && h.speed_factor(left, right) == 1);
    set(shift, true);
    assert(h.start_scroll(right, true) && h.speed_factor(left, right) == 2);
    set(v, false);
    for (int i = 0; i < held_keys::tap_counts_for_frames; ++i)
        h.forget_released_keys();
    assert(h.speed_factor(left, right) == 2);
    assert(!h.start_scroll(up, false)); // the one key down already scrolls right
    set(d, false);
    assert(h.speed_factor(left, right) == 0);
    for (int i = 0; i < held_keys::tap_counts_for_frames; ++i)
        h.forget_released_keys();
    assert(!h.start_scroll(left, true)); // only Shift is down

    // A tap moves the virtual camera for one frame, also if it is over before DF handles it or
    // before the next frame.
    for (const bool late : {false, true}) {
        h = {};
        h.key_event(d, true);
        if (!late)
            assert(h.start_scroll(right, false));
        h.key_event(d, false);
        if (late) {
            h.forget_released_keys();
            assert(h.start_scroll(right, false));
        }
        h.forget_released_keys();
        assert(h.speed_factor(left, right) == 1);
        h.forget_released_keys();
        assert(h.speed_factor(left, right) == 0);
    }
    h.key_event(4000, true); // no such key

    // A key SDL cannot name does not hide the scroll key.
    h = {};
    h.key_event(82, true);
    h.key_event(0, true);
    assert(h.start_scroll(up, false) && h.scroll_keys[up].code == 82 && h.learned_codes[up] == 82);

    // A script's key while two others are down tells nothing about the key for up.
    h = {};
    h.key_event(d, true);
    h.key_event(v, true);
    h.start_scroll(up, false);
    h.scroll_keys = {};
    h.key_event(w, true);
    assert(h.start_scroll(up, false) && h.scroll_keys[up].code == w);

    // Two keys down before DF handles either: each direction still gets its own key.
    for (const bool up_first : {false, true})
        for (const bool rebound : {false, true}) {
            const size_t key_up = rebound ? 82 : w, key_right = rebound ? 79 : d;
            h = {};
            if (rebound)
                for (const auto &[code, dir] : {std::pair{key_up, up}, {key_right, right}}) {
                    set(code, true); // pressed alone once, which tells the key
                    assert(h.start_scroll(dir, false));
                    h.forget_released_keys();
                    set(code, false);
                    for (int i = 0; i < held_keys::tap_counts_for_frames; ++i)
                        h.forget_released_keys();
                }
            h.key_event(up_first ? key_up : key_right, true);
            h.key_event(up_first ? key_right : key_up, true);
            assert(h.start_scroll(up_first ? up : right, false));
            assert(h.start_scroll(up_first ? right : up, false));
            h.forget_released_keys();
            assert(h.speed_factor(left, right) == 1 && h.speed_factor(up, down) == -1);
            set(key_up, false);
            assert(h.speed_factor(left, right) == 1 && h.speed_factor(up, down) == 0);
        }
}

// DF's default keys are known from the start, also when another key was pressed after them.
void test_default_keys() {
    constexpr size_t w = 26, s = 22, a = 4, d = 7, b = 5;
    for (const auto &[code, dir] : {std::pair{w, up}, {s, down}, {a, left}, {d, right}}) {
        held_keys h;
        h.key_event(code, true);
        h.key_event(b, true);
        assert(h.start_scroll(dir, false) && h.scroll_keys[dir].code == code);
    }
}

// A held key scrolls for as long as it is down. It stops when a menu takes the key, and goes on
// when DF scrolls again.
void test_held_for_long() {
    constexpr size_t w = 26, s = 22;
    held_keys h;
    h.key_event(w, true);
    for (const bool fast : {true, false}) { // with Shift, then without
        assert(h.start_scroll(up, fast) && h.speed_factor(up, down) == (fast ? -2 : -1));
        for (int i = 0; i < 100; ++i)
            h.forget_released_keys();
        assert(h.speed_factor(up, down) == (fast ? -2 : -1));
    }
    h.stop_scroll(up);
    assert(h.speed_factor(up, down) == 0);
    assert(h.start_scroll(up, false) && h.speed_factor(up, down) == -1);
    h.key_event(s, true);
    assert(h.start_scroll(down, false) && h.speed_factor(up, down) == 0); // opposite keys
}

// Keys that are not DF's default ones: the one pressed last counts, and it is learned only if it
// was the only key down.
void test_rebound_keys() {
    constexpr size_t w = 26, d = 7, v = 25, arrow_up = 82, arrow_right = 79;
    held_keys h;
    h.key_event(v, true); // some other key is held all along
    h.key_event(arrow_up, true);
    h.key_event(v, true); // SDL reports it again: that is not a press
    assert(h.start_scroll(up, false) && h.scroll_keys[up].code == arrow_up);
    assert(h.learned_codes[up] == w);

    h = {};
    h.key_event(arrow_right, true);
    h.key_event(arrow_up, true); // before DF handles the first one
    assert(h.start_scroll(right, false) && h.start_scroll(up, false));
    assert(h.learned_codes[right] == d && h.learned_codes[up] == w);
}

// A key that is let go still counts for 4 frames, but no longer. Ctrl, Shift and Alt never do.
void test_keys_that_count() {
    constexpr size_t w = 26;
    held_keys h;
    for (const int frames : {5, 4}) { // two taps: DF gets to the first one too late
        h.key_event(w, true);
        h.key_event(w, false);
        for (int i = 0; i < frames; ++i)
            h.forget_released_keys();
        assert(h.start_scroll(up, false) == (frames == 4));
    }
    for (size_t modifier = 224; modifier <= 231; ++modifier) {
        h = {};
        h.key_event(modifier, true);
        assert(!h.start_scroll(up, false));
    }
}

} // namespace

int main() {
    test_tile_spacing();
    test_held_key_moves_the_map();
    test_turning_back();
    test_map_edge();
    test_big_step();
    test_random_scrolling();
    test_catch_up_speed();
    test_slowest_speed();
    test_diagonal();
    test_slow_scroll();
    test_zigzag();
    test_border_after_any_move();
    test_border_at_rest();
    test_shift();
    test_virtual_view();
    test_icon_place();
    test_minimap();
    test_keys();
    test_default_keys();
    test_held_for_long();
    test_rebound_keys();
    test_keys_that_count();
    return 0;
}

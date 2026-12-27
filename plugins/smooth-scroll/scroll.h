#pragma once

// The logic of smooth-scroll. It never touches the game, so it can be tested without it.
//
// The idea: DF's camera can only be on a whole tile, so when it scrolls, the map jumps from tile to
// tile. While a key is held, this plugin moves a virtual camera smoothly, keeps DF's camera on the
// next whole tile ahead of it, and draws what the virtual camera sees. The words used below:
//   map             all tiles of the level the player looks at
//   df_camera       DF's own camera (window_x and window_y): the top left tile of what DF draws;
//                   always whole numbers, such as 11
//   virtual_camera  our camera: the place on the map at the top left of what the player sees; can
//                   be fractional, such as 10.3, which is 0.3 of the way into tile 10. When
//                   nothing scrolls it is where DF's camera is
//   df_view         the part of the map that DF's camera sees, and that DF has the graphics of for
//                   this frame. DF does not support fractional tiles here: it always starts at a
//                   whole tile
//   virtual_view    the part of the map that the virtual camera sees, and that the player gets to
//                   see; the same size as df_view, but it can start partway into a tile
//   shift           how far from its normal place DF's picture is drawn, in whole pixels. This is
//                   how far the virtual camera is behind DF's camera: at most a tile along x and y
//   scroll          while a key is held: the virtual camera moves at a steady speed, and DF's
//                   camera is on the next whole tile ahead of it
//   catch up        after that: the virtual camera moves on to DF's camera and stops there
//   fill            DF writes the graphics of the tiles in df_view to its arrays
//   border          the tiles exactly one tile outside df_view. The tiles that are in virtual_view,
//                   if only partly, but not in df_view are always border tiles; we keep graphics of
//                   those
//   edge            the outermost tiles of df_view, next to the border
//   part            what something draws in a tile next to its own: the top of a building, the head
//                   of a tall creature, the shadow of a slope. The tile it comes from is its owner.
//                   A fill has a part only if both tiles are in it
//   spatter         blood, mud and so on. DF picks its picture so that it joins the spatter on the
//                   tiles north, south, west and east of it, as far as these are in the fill
//   icon            what DF draws once for a whole stockpile (its sign) or zone: at the first of its
//                   tiles in the fill. So it can be at another tile in the next fill
//   incomplete tile a border or edge tile in virtual_view of which we have no graphics from a fill
//                   that also had all its neighbours in virtual_view. It can lack a part, or its
//                   spatter can stop at a neighbour that has more of it. We have DF fill it
//
// For example, along x: in a scroll to the right the virtual camera is at 10.3, so DF's camera is
// at 11 and the virtual camera is 0.7 tiles behind. Say both views are 20 tiles wide.
// df_view is then tiles 11 to 30, and virtual_view is the last 0.7 of tile 10, tiles 11 to 29 and
// the first 0.3 of tile 30. So tile 10 is a border tile in virtual_view, and is drawn from the
// graphics we kept of it. A creature on tile 10 can stick out into tile 11. DF does not draw that
// part, as tile 10 is not in df_view, so we add it to the graphics of tile 11. And if there is mud on
// both, DF draws that of tile 11 as if it ended there, so we put the picture that joins in its place.
//
// In this file:
//   tile_start_px   where a tile starts, in pixels
//   neighbour       the 8 tiles around a tile, and which parts come from which of them
//   df_view         which tiles are in it, in its edge, and in virtual_view, and where icons are
//   border_tiles    the graphics of the border and edge tiles, and which tiles are incomplete
//   held_keys       in which directions the player is scrolling now
//   virtual_camera  where the virtual camera is, and how it scrolls and catches up
//   minimap_redraw  when to have DF redraw the minimap during a scroll

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <optional>
#include <unordered_map>
#include <utility>

#include "df/coord2d.h"

namespace smooth_scroll {

// How fast a held scroll key moves the virtual camera, in tiles per second, unless
// `smooth-scroll speed` says otherwise.
constexpr float default_speed = 12;

// Each frame moves the virtual camera by its speed times the time since the frame before. After a
// hitch (DF saving, a slow frame) that would be a jump of many tiles, so a frame counts for at most
// this long: the virtual camera stands still with the game, then goes on from where it was.
constexpr uint32_t max_frame_ms = 100;

// The graphics in the border are a still picture: a creature in it does not move. So once they are
// older than this, we have DF fill them again.
constexpr uint32_t max_border_ms = 50;

// Where tile n of a row starts, in pixels from the start of tile 0, the first one of df_view; for a
// column of tiles it works the same, from top to bottom. A tile is viewport_zoom_factor / 4 pixels
// wide: DF's normal zoom is 128, and a tile is then 32 pixels. At zoom 192 it is 48 pixels, so tile
// 2 starts at 96, and tile -1, just left of df_view, at -48.
//
// This must round the same way as DF does in update_viewport_tile: at zoom 101 a tile is 25.25
// pixels, and a tile we draw next to DF's would else overlap it or leave a gap.
inline int32_t tile_start_px(int32_t viewport_zoom_factor, int32_t n) {
    return viewport_zoom_factor * n / 4;
}

// The 8 tiles around a tile. Each is a bit, so that a uint8_t can hold several: north | east. North
// is up in the picture.
enum neighbour : uint8_t {
    north_west = 1, north = 2, north_east = 4, west = 8, east = 16, south_west = 32, south = 64, south_east = 128
};

// The neighbours of a map tile for which test(map tile of that neighbour) is true.
template <class Test> uint8_t neighbours_where(df::coord2d tile, Test test) {
    static constexpr struct { neighbour which; int16_t x, y; } steps[] = {
        {north_west, -1, -1}, {north, 0, -1}, {north_east, 1, -1}, {west, -1, 0},
        {east, 1, 0}, {south_west, -1, 1}, {south, 0, 1}, {south_east, 1, 1}};
    uint8_t neighbours = 0;
    for (const auto &step : steps)
        if (test(tile + df::coord2d(step.x, step.y)))
            neighbours |= step.which;
    return neighbours;
}

// The parts that have an array of their own in df::graphic_viewportst, each with the neighbour that is
// their owner: a tile gets the top of a building from the tile south of it. up_creature is the part of
// a tall creature that sticks out upwards, and so on.
#define SMOOTH_SCROLL_PARTS(X)                                                                 \
    X(south, screentexpos_signpost) X(south, screentexpos_up_creature)                         \
    X(south_east, screentexpos_upleft_creature) X(south_west, screentexpos_upright_creature)   \
    X(east, screentexpos_left_creature) X(west, screentexpos_right_creature)

// Shadows are bits in screentexpos_shadow_flag. These are the ones whose owner is one of these
// neighbours: for each, first the shadow of a wall there, then those of slopes.
inline uint32_t shadow_bits(uint8_t owners) {
    static constexpr std::pair<neighbour, uint32_t> bits_of[] = {
        {north_west, 1 << 6 | 1 << 25}, {north, 1 << 2 | 1 << 22 | 1 << 23 | 1 << 24}, {north_east, 1 << 7 | 1 << 21},
        {west, 1 << 4 | 1 << 16 | 1 << 18 | 1 << 20}, {east, 1 << 5 | 1 << 15 | 1 << 17 | 1 << 19},
        {south_west, 1 << 8 | 1 << 14}, {south, 1 << 3 | 1 << 11 | 1 << 12 | 1 << 13}, {south_east, 1 << 9 | 1 << 10}};
    uint32_t bits = 0;
    for (const auto &[neighbour, its_bits] : bits_of)
        if (owners & neighbour)
            bits |= its_bits;
    return bits;
}

// A df_view: which part of the map DF's camera sees from one place, in whole tiles. virtual_view can
// start partway into a tile; with_border gives the whole tiles that it is in.
struct df_view {
    df::coord2d df_camera;
    int32_t dim_x = 0, dim_y = 0; // how many columns and rows of tiles it has

    bool contains(df::coord2d tile) const {
        return tile.x >= df_camera.x && tile.x < df_camera.x + dim_x && tile.y >= df_camera.y && tile.y < df_camera.y + dim_y;
    }

    // Whether a map tile is in the edge: in this view and next to its border.
    bool in_edge(df::coord2d tile) const {
        return contains(tile) && (tile.x == df_camera.x || tile.x == df_camera.x + dim_x - 1 ||
                                  tile.y == df_camera.y || tile.y == df_camera.y + dim_y - 1);
    }

    // The tile of this view that is closest to a map tile: for a border tile, the edge tile next to it.
    df::coord2d closest_tile(df::coord2d tile) const {
        return df::coord2d(std::clamp<int32_t>(tile.x, df_camera.x, df_camera.x + dim_x - 1),
                           std::clamp<int32_t>(tile.y, df_camera.y, df_camera.y + dim_y - 1));
    }

    // All tiles that are in virtual_view, if only partly: those of this view and the border tiles.
    // shift is as in each_border_tile_in_virtual_view.
    df_view with_border(DFHack::Coord2d<int32_t> shift) const {
        return {df_camera - df::coord2d(shift.x > 0, shift.y > 0), dim_x + (shift.x != 0), dim_y + (shift.y != 0)};
    }
    bool in_virtual_view(df::coord2d tile, DFHack::Coord2d<int32_t> shift) const { return with_border(shift).contains(tile); }

    // This view, moved one tile towards the border tiles in virtual_view. It has all of those, except
    // for two in a diagonal scroll: the ones at the far ends. shift is as in each_border_tile_in_virtual_view.
    df_view moved_to_border(DFHack::Coord2d<int32_t> shift) const {
        return {df_camera - df::coord2d((shift.x > 0) - (shift.x < 0), (shift.y > 0) - (shift.y < 0)), dim_x, dim_y};
    }

    // Where DF draws the icon of a stockpile or zone if it fills this view: at the top one of its tiles in
    // the leftmost column that has any, or above that tile, if from_tile is (0, -1). Nowhere if that place
    // is not in this view. Its tiles are those from first to last for which has_tile(tile) is true.
    template <class HasTile>
    std::optional<df::coord2d> icon_place(df::coord2d first, df::coord2d last, df::coord2d from_tile, HasTile has_tile) const {
        const int32_t end_x = std::min(last.x + 1, df_camera.x + dim_x), end_y = std::min(last.y + 1, df_camera.y + dim_y);
        for (int32_t x = std::max(first.x, df_camera.x); x < end_x; ++x)
            for (int32_t y = std::max(first.y, df_camera.y); y < end_y; ++y)
                if (const df::coord2d tile(x, y); has_tile(tile))
                    return contains(tile + from_tile) ? std::optional(tile + from_tile) : std::nullopt;
        return std::nullopt;
    }

    // 3 by 3 tiles in virtual_view that have this tile of it and all its neighbours in it. The tile is in
    // the middle, or on the outside if it is on the outside of virtual_view. Fewer tiles if virtual_view is
    // less than 3 wide or high.
    df_view three_by_three_with(df::coord2d tile, DFHack::Coord2d<int32_t> shift) const {
        const df_view all = with_border(shift);
        const int32_t columns = std::min(3, all.dim_x), rows = std::min(3, all.dim_y);
        return {df::coord2d(std::clamp(tile.x - 1, +all.df_camera.x, all.df_camera.x + all.dim_x - columns),
                            std::clamp(tile.y - 1, +all.df_camera.y, all.df_camera.y + all.dim_y - rows)), columns, rows};
    }

    // Calls visit(tile) for each border tile in virtual_view while DF's picture of this df_view is
    // drawn shifted by this many pixels: those on the left if it is shifted right, and so on. The
    // shift is never more than one tile, as the virtual camera is at most one tile behind.
    template <class Visit>
    void each_border_tile_in_virtual_view(DFHack::Coord2d<int32_t> shift, Visit visit) const {
        const int32_t column = shift.x > 0 ? -1 : dim_x;
        const int32_t row = shift.y > 0 ? -1 : dim_y;
        if (shift.x)
            for (int32_t y = 0; y < dim_y; ++y)
                visit(df_camera + df::coord2d(column, y));
        if (shift.y)
            for (int32_t x = 0; x < dim_x; ++x)
                visit(df_camera + df::coord2d(x, row));
        if (shift.x && shift.y)
            visit(df_camera + df::coord2d(column, row));
    }
};

// The graphics that we keep: those of the border tiles, to draw them, and those of the edge tiles, for
// the parts and the spatter in them that DF gets wrong without the border. A tile's graphics are the
// values that DF draws it from: its floor, item, creature and so on. Graphics is the type that holds
// them: tile_graphics in smooth-scroll.cpp, a few numbers in the unit test.
template <class Graphics> struct border_tiles {
    struct kept_tile {
        Graphics graphics; // all from one fill
        // The neighbours that were in that fill too. The graphics have their parts, and spatter that
        // joins theirs.
        uint8_t known_neighbours = 0;
        uint32_t ms = 0; // when that fill was
    };
    // DFHack has no std::hash for a coord2d, but calling one gives its hash.
    struct tile_hash {
        size_t operator()(df::coord2d tile) const { return tile(); }
    };

    std::unordered_map<df::coord2d, kept_tile, tile_hash> tiles;

    // Updates the graphics after DF's camera moved: removes what virtual_view no longer needs, so that
    // no old graphics can come back into it later, and adds what it needs of the tiles that were in the
    // old view. ms and read are as in add_graphics, for the old view.
    // shift is as in each_border_tile_in_virtual_view, for the new view.
    template <class Read>
    void update_graphics(const df_view &old_df_view, uint32_t ms, const df_view &new_df_view,
                         DFHack::Coord2d<int32_t> shift, Read read) {
        const auto in_virtual_view = [&](df::coord2d tile) { return new_df_view.in_virtual_view(tile, shift); };
        std::erase_if(tiles, [&](auto &entry) {
            auto &[tile, kept] = entry;
            kept.known_neighbours &= neighbours_where(tile, in_virtual_view);
            return !in_virtual_view(tile) || (new_df_view.contains(tile) && !new_df_view.in_edge(tile));
        });
        add_graphics(old_df_view, ms, new_df_view, shift, read);
    }

    // Whether DF filled any of these tiles too long ago.
    bool is_old(uint32_t now) const {
        return std::any_of(tiles.begin(), tiles.end(),
                           [now](const auto &entry) { return now - entry.second.ms > max_border_ms; });
    }

    // Adds the graphics of the border tiles in virtual_view that are in this fill, and of the edge
    // tiles next to them. ms is when DF did this fill. read(tile, graphics) must set graphics to those
    // that a map tile has in this fill.
    template <class Read>
    void add_graphics(const df_view &fill, uint32_t ms, const df_view &df_view, DFHack::Coord2d<int32_t> shift, Read read) {
        each_tile_to_keep(shift, df_view, [&](df::coord2d tile) {
            if (!fill.contains(tile))
                return;
            const uint8_t known_neighbours = neighbours_where(tile, [&](df::coord2d neighbour) {
                return fill.contains(neighbour) && df_view.in_virtual_view(neighbour, shift);
            });
            const auto [entry, is_new] = tiles.try_emplace(tile);
            // Newer graphics are better, but not if they lack a neighbour that the ones we have do not.
            auto &kept = entry->second;
            if (is_new || !(kept.known_neighbours & ~known_neighbours)) {
                read(tile, kept.graphics);
                kept.known_neighbours = known_neighbours;
                kept.ms = ms;
            }
        });
    }

    // The tiles that DF must fill to complete the first incomplete tile, if there is one. The caller has
    // DF fill them and passes that to add_graphics. They lie inside virtual_view, so that this often
    // completes other tiles too. These are 3 by 3 tiles; or, if there are no graphics at all, as many as
    // df_view has, which completes nearly all in one fill. That is so after the caller removed graphics
    // that are old, or if the virtual camera moves more than a whole df_view in one frame.
    //
    // A diagonal scroll has two 3 by 3 fills for each step of a tile. Say DF's camera goes from (10, 10)
    // to (11, 11), and df_view is 20 by 20. Column 10 and row 10 are still partly in virtual_view, down
    // to tile (10, 30) and across to tile (30, 10). The old df_view ended at column 29 and row 29,
    // so it had neither of those. Columns 10 to 12 of rows 28 to 30 complete the first one and the
    // tiles next to it. A straight scroll has no 3 by 3 fills, unless the virtual camera still catches
    // up along the other axis.
    //
    // shift is as in each_border_tile_in_virtual_view.
    std::optional<df_view> fill_for_incomplete_tile(DFHack::Coord2d<int32_t> shift, const df_view &df_view) const {
        if (tiles.empty() && (shift.x || shift.y))
            return df_view.moved_to_border(shift);
        std::optional<smooth_scroll::df_view> fill;
        each_tile_to_keep(shift, df_view, [&](df::coord2d tile) {
            if (fill)
                return;
            const auto found = tiles.find(tile);
            if (found == tiles.end() || (~found->second.known_neighbours & neighbours_where(tile, [&](df::coord2d neighbour) {
                    return df_view.in_virtual_view(neighbour, shift);
                })))
                fill = df_view.three_by_three_with(tile, shift);
        });
        return fill;
    }

    // Calls visit(tile, graphics, owners) for each edge tile next to a border tile in virtual_view.
    // owners are its neighbours in the border and in virtual_view. DF's own fill lacks their parts, and
    // spatter that joins theirs; the graphics have both, if fill_for_incomplete_tile returned nothing.
    template <class Visit>
    void each_edge_tile_at_border(DFHack::Coord2d<int32_t> shift, const df_view &df_view, Visit visit) const {
        each_tile_to_keep(shift, df_view, [&](df::coord2d tile) {
            const auto found = tiles.find(tile);
            if (found != tiles.end() && df_view.contains(tile))
                visit(tile, found->second.graphics, neighbours_where(tile, [&](df::coord2d owner) {
                    return df_view.in_virtual_view(owner, shift) && !df_view.contains(owner);
                }));
        });
    }

private:
    // Calls visit(tile) for each border tile in virtual_view and for the edge tile next to it.
    template <class Visit>
    static void each_tile_to_keep(DFHack::Coord2d<int32_t> shift, const df_view &df_view, Visit visit) {
        df_view.each_border_tile_in_virtual_view(shift, [&](df::coord2d border_tile) {
            visit(border_tile);
            visit(df_view.closest_tile(border_tile));
        });
    }
};

enum direction { up, down, left, right };

// SDL scancodes, named here so this file needs no SDL.
constexpr size_t scancode_a = 4, scancode_d = 7, scancode_s = 22, scancode_w = 26;
constexpr size_t first_modifier = 224, last_modifier = 231; // Ctrl, Shift, Alt, GUI

// In which directions the player is scrolling. DF tells us that a scroll key was pressed ("scroll
// left") but not when it is let go, and SDL tells us which keys on the keyboard go down and up but
// not what they are for. So this matches the two: when DF scrolls left, the key for left is the one
// that did so before, or else the one pressed last. The virtual camera then
// scrolls left until that key is up.
struct held_keys {
    // DF may get to a short tap only after the key is up again. So that the tap still scrolls, a
    // key can be matched for this many frames after it was let go.
    static constexpr int tap_counts_for_frames = 4;

    struct physical_key {
        bool is_down = false;
        uint32_t press_number = 0; // higher for a later press, 0 if it cannot be matched
        int frames_released = 0;
    };
    struct scroll_key {
        size_t code = 0; // the key that scrolls this way, 0 if none does now
        bool fast = false;          // DF's fast scroll (with Shift)
        bool has_moved_map = false; // for at least one frame
    };

    std::array<physical_key, 512> keyboard{}; // by scancode
    std::array<scroll_key, 4> scroll_keys{};  // by direction
    // The key we expect to scroll in each direction, to pick the right one when several are down.
    // At first these are DF's default keys. If the player uses another key, we learn it when it
    // scrolls with no other key down.
    std::array<size_t, 4> learned_codes{scancode_w, scancode_s, scancode_a, scancode_d};
    uint32_t press_count = 0; // gives each press its number

    // Call when a key on the keyboard goes down or up. DF never says that a key was let go, so this
    // is how we know when to stop scrolling. The press numbers tell which key was pressed last:
    // that is most likely the one DF scrolls for. While a key is held, SDL reports it again and
    // again; only the first report is a press.
    void key_event(size_t code, bool is_down) {
        if (code == 0 || code >= keyboard.size()) // 0: a key SDL cannot name
            return;
        auto &key = keyboard[code];
        if (is_down && !key.is_down)
            key.press_number = ++press_count;
        key.is_down = is_down;
        key.frames_released = 0;
    }

    // Ends the scroll of every key that is up, but not before it moved the virtual camera for one
    // frame, so that the shortest tap does something. Also stops matching keys that were let go
    // too long ago (see tap_counts_for_frames). Call once a frame, before speed_factor.
    void forget_released_keys() {
        for (auto &key : keyboard)
            if (!key.is_down && key.press_number && ++key.frames_released > tap_counts_for_frames)
                key.press_number = 0;
        for (auto &key : scroll_keys) {
            if (key.has_moved_map && !keyboard[key.code].is_down)
                key = {};
            key.has_moved_map = key.code != 0;
        }
    }

    // DF handled a scroll key: scroll in dir from now on, until the key is up. Returns false if no
    // key on the keyboard can have done it; then a script sent it, and nothing is held.
    bool start_scroll(direction dir, bool fast) {
        auto &key = scroll_keys[dir];
        if (!key.code)
            key.code = find_key_for(dir);
        key.fast = fast;
        return key.code != 0;
    }

    // DF got the scroll key for dir but did not move its camera: a menu used the key, or the
    // map ends there.
    void stop_scroll(direction dir) { scroll_keys[dir] = {}; }

    // How the held keys move the virtual camera along one axis, as a factor for the scroll
    // speed: 1 is forward (right or down), -1 backward, 0 not at all or both at once; 2 and -2 are
    // fast.
    int speed_factor(direction backward, direction forward) const {
        const auto factor = [this](direction dir) {
            const auto &key = scroll_keys[dir];
            return !key.code ? 0 : key.fast ? 2 : 1;
        };
        return factor(forward) - factor(backward);
    }

private:
    // Whether this key can be the one DF just scrolled for: pressed, not Shift or the like, and
    // not already scrolling in some direction.
    bool could_be_scroll_key(size_t code) const {
        const bool modifier = code >= first_modifier && code <= last_modifier;
        const bool taken = std::any_of(scroll_keys.begin(), scroll_keys.end(),
                                       [code](const auto &key) { return key.code == code; });
        return keyboard[code].press_number && !modifier && !taken;
    }

    // The key that scrolls in dir: the one we expect if it is down, else the one pressed last; 0 if
    // there is none. Learns the key only if no other key is down.
    size_t find_key_for(direction dir) {
        if (could_be_scroll_key(learned_codes[dir]))
            return learned_codes[dir];
        size_t latest = 0;
        int candidates = 0;
        for (size_t code = 1; code < keyboard.size(); ++code) {
            if (!could_be_scroll_key(code))
                continue;
            ++candidates;
            if (keyboard[code].press_number > keyboard[latest].press_number)
                latest = code;
        }
        const bool scrolling = std::any_of(scroll_keys.begin(), scroll_keys.end(),
                                           [](const auto &key) { return key.code != 0; });
        if (candidates == 1 && !scrolling)
            learned_codes[dir] = latest;
        return latest;
    }
};

// The virtual camera: where it is, and how it scrolls and catches up.
struct virtual_camera {
    DFHack::Coord2d<float> pos{0, 0};   // where it is, in tiles; can be fractional
    DFHack::Coord2d<float> speed{0, 0}; // of the last scroll along x and along y, in tiles per ms; below 0 for left or up

    // Moves the virtual camera for elapsed_ms, and returns the new place for DF's camera.
    // While a key is held, DF's camera goes ahead. The virtual camera always moves towards it and
    // stops there, so after the key is let go it catches up.
    // For example, with both cameras at 10 and then D held for two frames, at 0.25 tiles a frame:
    //   key    df_camera   virtual_camera
    //   held   11          10.25
    //   held   11          10.5
    //   up     11          10.75
    //   up     11          11
    // new_speed is how fast the held keys scroll, in tiles per ms: below 0 for left or up, and 0
    // along an axis without a held key.
    // min_df_camera and max_df_camera are the lowest and highest places on the map that DF lets its
    // camera be. The first or last tile of the map is then in the middle of df_view. For example,
    // along x that is -12 and 179 for a map of 192 tiles and a df_view of 25.
    df::coord2d move(df::coord2d old_df_camera, DFHack::Coord2d<float> new_speed,
                     uint32_t elapsed_ms, df::coord2d min_df_camera, df::coord2d max_df_camera) {
        if (new_speed.x != 0)
            speed.x = new_speed.x;
        if (new_speed.y != 0)
            speed.y = new_speed.y;

        // How far the virtual camera may go in this frame. After the key is let go, it catches up at
        // the same speed.
        const DFHack::Coord2d<float> step(std::fabs(speed.x) * float(elapsed_ms),
                                          std::fabs(speed.y) * float(elapsed_ms));

        // First DF's camera goes ahead, if a key is held.
        const df::coord2d new_df_camera(
            tile_ahead(pos.x, new_speed.x, step.x, old_df_camera.x, min_df_camera.x, max_df_camera.x),
            tile_ahead(pos.y, new_speed.y, step.y, old_df_camera.y, min_df_camera.y, max_df_camera.y));

        // Then the virtual camera moves towards it by at most step, with or without a held key. For
        // example, from 10.5 towards 11 with a step of 0.25 gives 10.75.
        pos.x = std::clamp(float(new_df_camera.x), pos.x - step.x, pos.x + step.x);
        pos.y = std::clamp(float(new_df_camera.y), pos.y - step.y, pos.y + step.y);
        return new_df_camera;
    }

    // Where DF's camera goes along x or y. With a held key that is the next whole tile ahead of the
    // virtual camera, once that has moved by step. Without one, DF's camera stays where it is.
    static int32_t tile_ahead(float virtual_camera, float new_speed, float step,
                              int32_t old_df_camera, int32_t min_df_camera, int32_t max_df_camera) {
        if (new_speed == 0)
            return old_df_camera;
        const float ahead = new_speed > 0 ? std::ceil(virtual_camera + step) : std::floor(virtual_camera - step);
        // A script may have put DF's camera past its limits; jumping back would leave a gap.
        return std::clamp(int32_t(ahead), std::min(min_df_camera, old_df_camera), std::max(max_df_camera, old_df_camera));
    }

    // Puts the virtual camera at this place, without scrolling there.
    void jump_to(df::coord2d df_camera) { pos = {float(df_camera.x), float(df_camera.y)}; }

    // Whether the virtual camera is where DF's camera is.
    bool is_at(df::coord2d df_camera) const { return pos.x == df_camera.x && pos.y == df_camera.y; }

    // How far from its normal place DF's picture is drawn, in pixels. It rounds down like
    // tile_start_px: a shift of 26 pixels for a tile of 25.75 would leave a gap of a pixel at the
    // edge of virtual_view, as the border tile starts only 25 pixels before df_view.
    DFHack::Coord2d<int32_t> shift_px(df::coord2d df_camera, int32_t viewport_zoom_factor) const {
        const auto px = [viewport_zoom_factor](float tiles) {
            return int32_t(tiles * float(viewport_zoom_factor) / 4);
        };
        return {px(df_camera.x - pos.x), px(df_camera.y - pos.y)};
    }
};

// When to have DF redraw the minimap, which shows a box where DF's camera is. A redraw takes about
// 3 ms (measured under Wine), far more than the rest of the plugin, so doing it for every tile
// would slow the scroll down.
struct minimap_redraw {
    static constexpr uint32_t interval_ms = 200; // between two redraws during a scroll
    bool redraw_due = false; // DF's camera moved since the last redraw
    uint32_t last_redraw_ms = 0;

    // Whether DF should redraw the minimap now; if so, the caller has it do that. If DF's camera
    // moved since the last redraw, that is every interval_ms during a scroll and once more when it
    // ends, so that the box ends up in the right place. Call once a frame.
    bool should_redraw(bool df_camera_moved, bool scrolling, uint32_t now_ms) {
        redraw_due |= df_camera_moved;
        const bool too_soon = scrolling && now_ms - last_redraw_ms < interval_ms;
        if (redraw_due && !too_soon) {
            redraw_due = false;
            last_redraw_ms = now_ms;
            return true;
        }
        return false;
    }
};

} // namespace smooth_scroll

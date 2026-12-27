// Scroll the map smoothly instead of jumping several tiles per key press.
//
// DF's camera can only be on a whole tile. While a scroll key is held in fort mode, DF's own move
// of its camera is undone and a virtual camera moves at a steady speed instead. DF's camera stays
// on the next whole tile ahead of it, and DF's picture is drawn shifted by the part of a tile
// between the two. When the key is let go, the virtual camera moves on to that whole tile and stops
// there. When anything else moves DF's camera, the virtual camera jumps there too, so the map jumps
// as it does without this plugin.
//
// DF fills the per-tile arrays of each viewport for exactly the tiles that its camera sees
// (df_view), so the virtual camera sees tiles that are not in them. DF keeps the arrays it showed
// last as the _old twins of the ones it fills. When a held key moves DF's camera, this plugin
// copies the graphics of the tiles that went from df_view into the border, the tiles just outside
// it, from the _old arrays. DF's own tile draw then draws the border tiles in virtual_view from
// these copies.
// Some things stick out into a tile next to their own: the top of a building, a tall creature, the
// shadow of a slope. DF fills such a part only if both tiles are in df_view. Spatter, such as mud,
// joins that on the tiles around it, but also only on those in df_view. So this plugin corrects the
// tiles next to the border after each fill, from copies of a fill that had both.
// DF draws one icon for each stockpile and zone, at the first of its tiles in df_view. That can be
// another tile in each fill, so this plugin remembers what each icon looks like and puts it in its
// copies itself, where it belongs now.
// In a diagonal scroll, virtual_view can also have corner tiles that were not in df_view before. We
// have no graphics of those, so this plugin runs DF's fill once more for each, with DF's camera
// there. It also does this for the whole border once its graphics are older than max_border_ms.
//
// scroll.h explains these words (virtual camera, df_view, virtual_view, border and so on) and has
// the logic.
//
// What runs, in order (on_sdl_event and the feed hook only on input):
//   on_sdl_event          notes which keys go down and up
//   logic hook            DF finds the tile for the hover text
//   feed hook             undoes DF's move of its camera for a held key and notes its direction
//   render hook
//     before_fill         moves the virtual camera on, and DF's camera with it if a key is held;
//                         copies the graphics of the tiles that this puts in the border
//     fill_incomplete_tiles
//                         has DF fill the tiles in virtual_view that we still lack something of
//     DF's own render     fills the viewport arrays for the tiles its camera sees
//     after_fill          notes what DF filled, for the next frame, and corrects the tiles next to
//                         the border
//   update_full_viewport  DF draws the arrays shifted, then the border tiles in virtual_view
//   update_all hook       puts DF's origin back, and DF draws the interface
//   set_viewport_zoom_factor
//                         only when DF makes its viewports again: notes that the arrays are new
// The logic, feed and render hooks run on the simulation thread, the rest on DF's main thread,
// which DFHack calls the render thread. While DF's own logic, feed and render run, the mouse is
// shifted too, so that DF takes it to be over the tile that is drawn under it.
//
// Other plugins that draw on the map only need to use the renderer's origin: it stays shifted from
// the main viewport's draw until DF draws the interface, so whatever is placed from it in between
// moves along with the virtual camera.

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <mutex>
#include <optional>
#include <set>
#include <string>
#include <thread>
#include <type_traits>
#include <unordered_map>
#include <utility>
#include <vector>

#include "Core.h"
#include "MemAccess.h"
#include "MiscUtils.h"
#include "PluginManager.h"
#include "VTableInterpose.h"
#include "modules/Buildings.h"
#include "modules/DFSDL.h"
#include "modules/Maps.h"
#include "modules/Screen.h"

#include <SDL_events.h>
#include <SDL_render.h>

#include "df/building_civzonest.h"
#include "df/building_stockpilest.h"
#include "df/coord2d.h"
#include "df/d_init.h"
#include "df/enabler.h"
#include "df/game_mode.h"
#include "df/gamest.h"
#include "df/global_objects.h"
#include "df/graphic.h"
#include "df/graphic_map_portst.h"
#include "df/graphic_viewportst.h"
#include "df/interface_key.h"
#include "df/renderer_2d_base.h"
#include "df/viewport_spatter_flag.h"
#include "df/viewscreen_dwarfmodest.h"
#include "df/world.h"

#include "scroll.h"

using namespace DFHack;
using smooth_scroll::tile_start_px;

DFHACK_PLUGIN("smooth-scroll");
DFHACK_PLUGIN_IS_ENABLED(is_enabled);

REQUIRE_GLOBAL(d_init);
REQUIRE_GLOBAL(enabler);
REQUIRE_GLOBAL(game);
REQUIRE_GLOBAL(gamemode);
REQUIRE_GLOBAL(gps);
REQUIRE_GLOBAL(window_x);
REQUIRE_GLOBAL(window_y);
REQUIRE_GLOBAL(window_z);
REQUIRE_GLOBAL(world);

namespace {

// If the map was not filled for this long, what is known of it is out of date (a new map, a
// screen that hid the map).
constexpr uint32_t stale_ms = 500;
// Slot 0 is the main viewport, the others are the lower ones.
constexpr size_t slots = 1 + std::tuple_size<decltype(df::graphic::lower_viewport)>::value;

// The arrays with the graphics of each tile in a viewport.
#define TILE_ARRAYS(X)                                                                         \
    X(screentexpos) X(screentexpos_background) X(screentexpos_background_two)                  \
    X(screentexpos_floor_flag) X(screentexpos_spatter_flag) X(screentexpos_spatter)            \
    X(screentexpos_liquid_flag) X(screentexpos_ramp_flag) X(screentexpos_shadow_flag)          \
    X(screentexpos_building_one) X(screentexpos_building_two) X(screentexpos_top_shadow)       \
    X(screentexpos_item) X(screentexpos_vehicle) X(screentexpos_projectile)                    \
    X(screentexpos_high_flow) X(screentexpos_vermin) X(screentexpos_signpost)                  \
    X(screentexpos_left_creature) X(screentexpos_right_creature)                               \
    X(screentexpos_upleft_creature) X(screentexpos_up_creature)                                \
    X(screentexpos_upright_creature) X(screentexpos_designation) X(screentexpos_interface)

// One map tile in one viewport: its value in each of those arrays.
struct viewport_tile {
#define DECLARE(name) std::remove_pointer_t<decltype(df::graphic_viewportst::name)> name{};
    TILE_ARRAYS(DECLARE)
#undef DECLARE
};
// The graphics of one map tile in each viewport; all 0 for a viewport that DF does not draw.
using tile_graphics = std::array<viewport_tile, slots>;

// Where a tile is in those arrays, for its place in df_view: (0, 0) is the top left tile. They go
// column by column, each from top to bottom: in a df_view of 20 by 20 tiles, (2, 3) is at
// 2 * 20 + 3 = 43.
size_t array_index(const df::graphic_viewportst *vp, df::coord2d place) {
    return size_t(place.x * vp->dim_y + place.y);
}

// Reads a tile from the arrays that DF just filled, or from their _old twins. DF swaps the two once
// per frame, so before a fill the _old ones hold the fill before it.
template <bool old> void read_tile(const df::graphic_viewportst *vp, df::coord2d place, viewport_tile &tile) {
    const size_t index = array_index(vp, place);
#define COPY(name) if (old) tile.name = vp->name##_old[index]; else tile.name = vp->name[index];
    TILE_ARRAYS(COPY)
#undef COPY
}

// Corrects an edge tile in the arrays that DF just filled: adds the parts that these neighbours in the
// border have in it, and has its spatter join theirs. from has the graphics of the same tile, from a
// fill that these neighbours were in. Returns whether this changed anything.
bool add_from_border(const df::graphic_viewportst *vp, df::coord2d place, const viewport_tile &from, uint8_t owners) {
    const size_t index = array_index(vp, place);
    bool changed = false;
    const auto set = [&](auto &value, auto new_value) {
        changed |= value != new_value;
        value = new_value;
    };
#define ADD(owner, name) if ((owners & smooth_scroll::owner) && !vp->name[index]) set(vp->name[index], from.name);
    SMOOTH_SCROLL_PARTS(ADD)
#undef ADD
    auto &shadow_flag = vp->screentexpos_shadow_flag[index];
    set(shadow_flag, shadow_flag | (from.screentexpos_shadow_flag & smooth_scroll::shadow_bits(owners)));
    set(vp->screentexpos_spatter[index], from.screentexpos_spatter);
    set(vp->screentexpos_spatter_flag[index].whole, from.screentexpos_spatter_flag.whole);
    return changed;
}

// Makes vp a viewport of one tile, this one.
void point_viewport_at(viewport_tile &tile, df::graphic_viewportst &vp) {
    vp.dim_x = vp.dim_y = 1;
#define POINT(name) vp.name = &tile.name;
    TILE_ARRAYS(POINT)
#undef POINT
}

// DF already keeps the array fill (simulation thread) and the draw (render thread) apart;
// the mutex makes that certain for this state.
std::mutex mtx;
smooth_scroll::virtual_camera virtual_camera;
smooth_scroll::border_tiles<tile_graphics> border;
// Whether the border needs other graphics in this frame: DF's camera moved, or they are old.
bool border_changes = false;
// What the icons of the stockpiles and zones look like that were in a fill during this scroll, by building id.
std::unordered_map<int32_t, int32_t> icons;
// The edge tiles in a viewport that need something from the border, until that changes or is emptied.
struct edge_tile {
    size_t slot;
    df::coord2d place; // in df_view
    const viewport_tile *graphics; // in border.tiles
    uint8_t owners;
};
std::vector<edge_tile> tiles_that_need_border;
smooth_scroll::minimap_redraw minimap;
std::mutex key_mtx; // for held: a key event can come in while the feed hook runs
smooth_scroll::held_keys held;
float tiles_per_second = smooth_scroll::default_speed; // while a key is held
uint32_t frame_ms = 0; // when the virtual camera last moved on
// Where DF's camera was just before DF's latest fill, after any scroll, and its level.
df::coord2d df_camera_before_fill;
int32_t z_before_fill = 0;
// DF's latest fill of the viewport arrays.
struct latest_fill {
    bool valid = false;
    smooth_scroll::df_view df_view;
    int32_t z = 0;
    int32_t viewport_zoom_factor = 0;
    df::main_bottom_mode_type mode = df::main_bottom_mode_type::NONE; // the interface array depends on it
    uint32_t ms = 0; // when
    // For each viewport, the array it went into; null if DF did not draw that viewport.
    std::array<const void *, slots> buf{};

    bool on_level(int32_t level) const { return valid && z == level; }
    bool same_size(int32_t zoom_now, const df::graphic_viewportst *main) const {
        return zoom_now == viewport_zoom_factor && main->dim_x == df_view.dim_x && main->dim_y == df_view.dim_y;
    }
} last_fill;
// The origin as DF set it, while the renderer has the shifted one; empty when it is not shifted.
std::optional<DFHack::Coord2d<int32_t>> df_origin;
decltype(&SDL_RenderSetClipRect) set_clip_rect = nullptr;

// GetTickCount, behind Core's getTickCount on Windows, moves in 15.6 ms steps: too coarse
// to move the virtual camera evenly.
uint32_t now_ms() {
    return uint32_t(std::chrono::duration_cast<std::chrono::milliseconds>(
                        std::chrono::steady_clock::now().time_since_epoch()).count());
}

// Only fort mode has scroll keys to hold, and text mode cannot draw part of a tile. In other modes
// everything is left to DF.
bool active() {
    return is_enabled && *gamemode == df::game_mode::DWARF && Screen::inGraphicsMode();
}

df::coord2d df_camera_now() { return df::coord2d(*window_x, *window_y); }
smooth_scroll::df_view df_view_now() {
    return {df_camera_now(), gps->main_viewport->dim_x, gps->main_viewport->dim_y};
}

df::graphic_viewportst *vp_in(size_t s) {
    return s == 0 ? gps->main_viewport : gps->lower_viewport[s - 1];
}

// The viewport in slot s if DF draws it the size of the main one, else null.
const df::graphic_viewportst *drawn_vp(size_t s) {
    const df::graphic_viewportst *main = gps->main_viewport;
    const df::graphic_viewportst *vp = vp_in(s);
    if (s == 0)
        return vp;
    if (!vp || !vp->flag.bits.active || vp->dim_x != main->dim_x || vp->dim_y != main->dim_y)
        return nullptr;
    return vp;
}

// Reads the graphics of one map tile, for its place in df_view.
template <bool old> void read_tile(df::coord2d place, tile_graphics &graphics) {
    for (size_t s = 0; s < slots; ++s)
        if (const auto *vp = drawn_vp(s))
            read_tile<old>(vp, place, graphics[s]);
        else
            graphics[s] = {};
}

// Where DF draws an icon, and in which array.
struct icon_kind {
    df::coord2d from_tile; // as in icon_place
    int32_t viewport_tile::*value;
    int32_t *df::graphic_viewportst::*array, *df::graphic_viewportst::*old_array;
};
#define ICON_ARRAY(name) &viewport_tile::name, &df::graphic_viewportst::name, &df::graphic_viewportst::name##_old
// On the tile above one of a stockpile, this array has only the sign of that stockpile, or a piece of its fence.
const icon_kind stockpile_sign = {df::coord2d(0, -1), ICON_ARRAY(screentexpos_signpost)};
const icon_kind zone_icon = {df::coord2d(0, 0), ICON_ARRAY(screentexpos_interface)};
#undef ICON_ARRAY

bool has_icon(const df::building_stockpilest *) { return true; }
// DF has none for the zones that only world generation makes, such as the homes in a town. The types that a
// player can make start at Dormitory.
bool has_icon(const df::building_civzonest *zone) {
    return zone->type >= df::civzone_type::Dormitory && zone->type != df::civzone_type::Shrine;
}

// Calls visit(area, kind, slot) for each stockpile and zone that DF draws an icon for if it is in df_view,
// in the order in which DF draws them. slot is that of the viewport that shows its level.
template <class Visit> void each_area_with_icon(Visit visit) {
    const auto visit_each = [&](const auto &areas, const icon_kind &kind) {
        for (auto *area : areas)
            if (const int32_t slot = *window_z - area->z; slot >= 0 && slot < int32_t(slots) && has_icon(area) && drawn_vp(slot))
                visit(area, kind, size_t(slot));
    };
    visit_each(world->buildings.other.STOCKPILE, stockpile_sign);
    // In other modes DF draws no zone icons, and this array shows what the player selects.
    if (game->main_interface.bottom_mode_selected == df::main_bottom_mode_type::ZONE)
        visit_each(world->buildings.other.ANY_ZONE, zone_icon);
}

// A place in DF's arrays where it can draw an icon.
struct icon_place {
    df::coord2d tile;
    size_t slot;
    const icon_kind *kind;

    bool operator==(const icon_place &) const = default;
    // The tile of the stockpile or zone that the icon is for.
    df::coord2d area_tile() const { return tile - kind->from_tile; }
};

struct icon_place_hash {
    size_t operator()(const icon_place &place) const {
        return (size_t(place.tile()) * 31 + place.slot) * 2 + (place.kind == &zone_icon);
    }
};

// The place of each icon, and the id of the stockpile or zone that it is for.
using icon_list = std::vector<std::pair<icon_place, int32_t>>;

// Lists the icons that DF draws if its fill has all tiles of this view, in the order in which DF draws them.
icon_list list_icons(const smooth_scroll::df_view &view) {
    icon_list list;
    each_area_with_icon([&](auto *area, const icon_kind &kind, size_t slot) {
        // DF skips the tiles that are not discovered yet.
        const auto has_tile = [area](df::coord2d tile) {
            return Buildings::containsTile(area, tile) && Maps::isTileVisible(tile.x, tile.y, area->z);
        };
        const df::coord2d first(area->x1, area->y1), last(area->x2, area->y2);
        if (const auto place = view.icon_place(first, last, kind.from_tile, has_tile))
            list.push_back({{*place, slot, &kind}, area->id});
    });
    return list;
}

// The same icons, to look up by place.
struct icons_in_view {
    smooth_scroll::df_view view;
    std::unordered_map<icon_place, int32_t, icon_place_hash> area_ids;

    icons_in_view(const smooth_scroll::df_view &view, const icon_list &list) : view(view) {
        // Zones can overlap: of the icons in one place, DF shows the last.
        for (const auto &[place, area_id] : list)
            area_ids[place] = area_id;
    }
    explicit icons_in_view(const smooth_scroll::df_view &view) : icons_in_view(view, list_icons(view)) {}

    std::optional<int32_t> area_id_at(const icon_place &place) const {
        const auto found = area_ids.find(place);
        return found == area_ids.end() ? std::nullopt : std::optional(found->second);
    }
};

// We show the icons as DF would draw them if its fill had all of virtual_view: these. Empty when nothing scrolls.
std::optional<icons_in_view> virtual_icons;
// The icons that DF drew in its latest fill. Listed at each fill, as the player can add, remove or dig out part of a
// stockpile or zone before we read that fill.
icon_list last_fill_icons;
// The places where the graphics that we copied, or DF's fill of df_view, have another icon than that, or
// lack one. With what has to be there: an icon, or what DF's icon replaces, such as a piece of fence.
// Without a value when no fill had it: then nothing is there.
std::unordered_map<icon_place, std::optional<int32_t>, icon_place_hash> icon_corrections;

// Whether a fill has the right value in this place. shown are the icons in it. A piece of fence is only there
// if the stockpile's tile below it is in the fill too.
bool has_right_value(const icon_place &place, const smooth_scroll::df_view &fill, const icons_in_view &shown) {
    return fill.contains(place.tile) && shown.area_id_at(place) == virtual_icons->area_id_at(place) &&
           shown.view.contains(place.area_tile());
}

// Takes from a fill what its icons look like, and the values that icon_corrections still lacks. old is as in
// read_tile, the others as in has_right_value.
template <bool old> void read_icons(const smooth_scroll::df_view &fill, const icons_in_view &shown) {
    const auto read = [&](const icon_place &place) {
        const auto *vp = drawn_vp(place.slot); // null if DF turned that viewport off in this fill
        return vp ? (vp->*(old ? place.kind->old_array : place.kind->array))[array_index(vp, place.tile - fill.df_camera)] : 0;
    };
    for (const auto &[place, area_id] : shown.area_ids)
        if (const int32_t icon = fill.contains(place.tile) ? read(place) : 0)
            icons[area_id] = icon;
    for (auto &[place, value] : icon_corrections) {
        if (value)
            continue;
        const auto area_id = virtual_icons->area_id_at(place);
        if (const auto icon = area_id ? icons.find(*area_id) : icons.end(); icon != icons.end())
            value = icon->second;
        else if (has_right_value(place, fill, shown))
            value = read(place);
    }
}

void forget_icons() {
    icons.clear();
    virtual_icons.reset();
    icon_corrections.clear();
}

// Draws DF's picture as is again: the virtual camera jumps to DF's. Call with mtx held.
void end_scroll() {
    virtual_camera.jump_to(df_camera_before_fill);
    border.tiles.clear();
    forget_icons();
}

// Shifts what is drawn from the origin by this many pixels. The map can start a few pixels below
// the top of the window: nothing is drawn there, so that it stays black. Call with mtx held.
void shift_origin(df::renderer_2d_base *r, DFHack::Coord2d<int32_t> shift) {
    // Direct3D 9 does not take an area that goes past the window, as the map's last tiles do.
    const SDL_Rect area = {r->origin_x, r->origin_y, r->cur_w - r->origin_x, r->cur_h - r->origin_y};
    df_origin.emplace(r->origin_x, r->origin_y);
    r->origin_x += shift.x;
    r->origin_y += shift.y;
    if (set_clip_rect)
        set_clip_rect(static_cast<SDL_Renderer *>(r->sdl_renderer), &area);
}

// Call with mtx held.
void restore_df_origin(df::renderer_2d_base *r) {
    if (!df_origin)
        return;
    if (set_clip_rect)
        set_clip_rect(static_cast<SDL_Renderer *>(r->sdl_renderer), nullptr);
    r->origin_x = df_origin->x;
    r->origin_y = df_origin->y;
    df_origin.reset();
}

int slot_of(const df::graphic_viewportst *vp) {
    for (size_t s = 0; s < slots; ++s)
        if (vp == vp_in(s))
            return int(s);
    return -1;
}

// How far DF's picture is drawn from its normal place now, in pixels. DF applies a zoom or
// resize after the fill: until the next fill the picture is drawn as is. Call with mtx held.
DFHack::Coord2d<int32_t> shift_now(int32_t viewport_zoom_factor) {
    return last_fill.same_size(viewport_zoom_factor, gps->main_viewport)
               ? virtual_camera.shift_px(df_camera_before_fill, viewport_zoom_factor)
               : DFHack::Coord2d<int32_t>(0, 0);
}

// Runs on the simulation thread just before fort mode fills the viewport arrays. DF draws
// each frame right after its fill, so moving the cameras here once a frame is enough.
void before_fill() {
    auto *r = virtual_cast<df::renderer_2d_base>(enabler->renderer);
    const df::graphic_viewportst *main = gps->main_viewport;
    if (!r || !main)
        return;

    std::lock_guard<std::mutex> lock(mtx);
    const uint32_t now = now_ms();
    const uint32_t ms = std::min(now - frame_ms, smooth_scroll::max_frame_ms);
    frame_ms = now;
    const float tiles_per_ms = tiles_per_second / 1000;
    const df::coord2d old_df_camera = df_camera_now();
    DFHack::Coord2d<float> new_speed(0, 0); // how fast the held keys scroll, in tiles per ms
    if (!last_fill.on_level(*window_z) || old_df_camera != df_camera_before_fill) {
        // Something else moved DF's camera: show that place first. The keys wait a frame.
        virtual_camera.jump_to(old_df_camera);
    } else {
        std::lock_guard<std::mutex> keys(key_mtx);
        held.forget_released_keys();
        new_speed = {
            tiles_per_ms * float(held.speed_factor(smooth_scroll::left, smooth_scroll::right)),
            tiles_per_ms * float(held.speed_factor(smooth_scroll::up, smooth_scroll::down))};
    }
    const bool scrolled = new_speed.x != 0 || new_speed.y != 0;
    // DF keeps the tile in the middle of df_view on the map. Its camera is the top left tile of
    // df_view, so its limits are the first and last tile of the map, minus the way to the middle.
    const df::coord2d to_middle(main->dim_x / 2, main->dim_y / 2);
    const df::coord2d first_tile(0, 0);
    const df::coord2d last_tile(world->map.x_count - 1, world->map.y_count - 1);
    const df::coord2d new_df_camera = virtual_camera.move(
        old_df_camera, new_speed, ms, first_tile - to_middle, last_tile - to_middle);
    if (scrolled) {
        *window_x = new_df_camera.x;
        *window_y = new_df_camera.y;
    }
    df_camera_before_fill = new_df_camera;
    z_before_fill = *window_z;
    // The _old arrays hold the last fill only if DF swapped them with the others once since then,
    // and draws the same viewports.
    bool last_fill_usable = last_fill.on_level(*window_z) &&
                            last_fill.same_size(r->viewport_zoom_factor, main) &&
                            last_fill.mode == game->main_interface.bottom_mode_selected &&
                            now - last_fill.ms < stale_ms;
    for (size_t s = 0; s < slots; ++s)
        last_fill_usable &= last_fill.buf[s] == (drawn_vp(s) ? drawn_vp(s)->screentexpos_old : nullptr);
    border_changes = df_camera_before_fill != last_fill.df_view.df_camera;
    if (!last_fill_usable) {
        // The level or the zoom changed, say: the border is for another place.
        virtual_camera.jump_to(df_camera_before_fill);
    } else if (scrolled && border_changes) {
        const auto shift = virtual_camera.shift_px(df_camera_before_fill, r->viewport_zoom_factor);
        const auto df_view = df_view_now();
        border.update_graphics(last_fill.df_view, last_fill.ms, df_view, shift, [&](df::coord2d tile, tile_graphics &graphics) {
            read_tile<true>(tile - last_fill.df_view.df_camera, graphics);
        });
    }
    // Once caught up, virtual_view is the same as df_view, and the graphics and icons would be old by
    // the next scroll.
    if (virtual_camera.is_at(df_camera_before_fill)) {
        border.tiles.clear();
        forget_icons();
    } else if (border.is_old(now)) {
        border.tiles.clear(); // fill_incomplete_tiles gets them again
        border_changes = true;
    }
    if (minimap.should_redraw(df_camera_before_fill != old_df_camera, scrolled, now)) {
        game->minimap.update = 1;
        game->minimap.mustmake = 1;
    }
}

// Has DF fill these tiles, by making df_view that small, and calls read() while its arrays have them.
// If something else moved DF's camera meanwhile, the fill is of another place. DF's camera then goes
// there, and this ends the scroll, as we lack graphics of the border there, and returns false.
// DF's normal fill has to follow: it clears and redraws all that this leaves behind.
template <class DfFill, class Read> bool fill_tiles(const smooth_scroll::df_view &fill, DfFill df_fill, Read read) {
    const auto df_view = df_view_now();
    const auto update = game->minimap.update, mustmake = game->minimap.mustmake;
    std::array<df::coord2d, slots> dims;
    for (size_t s = 0; s < slots; ++s)
        if (auto *vp = vp_in(s)) {
            dims[s] = df::coord2d(vp->dim_x, vp->dim_y);
            vp->dim_x = fill.dim_x;
            vp->dim_y = fill.dim_y;
        }
    *window_x = fill.df_camera.x;
    *window_y = fill.df_camera.y;
    game->minimap.update = game->minimap.mustmake = 0; // it would show DF's camera here

    df_fill();

    const bool camera_stayed = df_camera_now() == fill.df_camera && *window_z == z_before_fill;
    {
        std::lock_guard<std::mutex> lock(mtx);
        if (camera_stayed)
            read();
        else
            end_scroll();
    }
    for (size_t s = 0; s < slots; ++s)
        if (auto *vp = vp_in(s)) {
            vp->dim_x = dims[s].x;
            vp->dim_y = dims[s].y;
        }
    // Each axis on its own: a move to another level, say, leaves x and y as they were for this fill.
    if (*window_x == fill.df_camera.x)
        *window_x = df_view.df_camera.x;
    if (*window_y == fill.df_camera.y)
        *window_y = df_view.df_camera.y;
    game->minimap.update = update || !camera_stayed;
    game->minimap.mustmake = mustmake || !camera_stayed;
    return camera_stayed;
}

// Runs between before_fill and DF's normal fill. fill_for_incomplete_tile in scroll.h says when
// there are any.
template <class DfFill> void fill_incomplete_tiles(DfFill df_fill) {
    // While DF's camera stays where it is, virtual_view only moves on to df_view: it needs no other tiles,
    // and new graphics only once they are old.
    if (!gps->main_viewport || !border_changes || virtual_camera.is_at(df_camera_before_fill))
        return;
    const auto shift = virtual_camera.shift_px(df_camera_before_fill, last_fill.viewport_zoom_factor);
    const auto df_view = df_view_now(), virtual_view = df_view.with_border(shift);

    // The border still has the icons from before this change, if anything scrolled then.
    const auto last_virtual_icons = std::exchange(virtual_icons, icons_in_view(virtual_view));
    const icons_in_view df_icons(df_view);
    const auto last_corrections = std::exchange(icon_corrections, {});
    // What the last fill shows: DF's icons, with our corrections.
    icons_in_view last_icons(last_virtual_icons ? last_virtual_icons->view : last_fill.df_view, last_fill_icons);
    for (const auto &[place, value] : last_corrections)
        if (const auto area_id = last_virtual_icons->area_id_at(place))
            last_icons.area_ids[place] = *area_id;
        else
            last_icons.area_ids.erase(place);
    const auto look_at_places = [&](const icons_in_view &shown) {
        for (const auto &[place, area_id] : shown.area_ids)
            if (border.tiles.count(place.tile) || !has_right_value(place, df_view, df_icons))
                icon_corrections.try_emplace(place);
    };
    look_at_places(df_icons);
    look_at_places(*virtual_icons);
    look_at_places(last_icons);
    read_icons<true>(last_fill.df_view, last_icons);
    // Where the last corrections lacked a value we wrote a 0 ourselves: that says nothing about DF's value.
    for (const auto &[place, value] : last_corrections)
        if (!value && virtual_view.contains(place.tile))
            if (auto &new_value = icon_corrections[place]; new_value == 0)
                new_value.reset();

    const auto next_fill = [&] {
        std::lock_guard<std::mutex> lock(mtx);
        return border.fill_for_incomplete_tile(shift, df_view);
    };
    while (const auto fill = next_fill()) {
        const bool camera_stayed = fill_tiles(*fill, df_fill, [&] {
            border.add_graphics(*fill, frame_ms, df_view, shift, [&](df::coord2d tile, tile_graphics &graphics) {
                read_tile<false>(tile - fill->df_camera, graphics);
            });
            const icons_in_view shown(*fill);
            look_at_places(shown);
            read_icons<false>(*fill, shown);
        });
        if (!camera_stayed)
            return;
    }

    // For what DF's normal fill will not give either: as many tiles as df_view has, from each corner of virtual_view.
    // Without its area's tile in virtual_view, nothing is in that place.
    const auto lacks_value = [&](const auto &entry) {
        const auto &[place, value] = entry;
        return !value && virtual_view.contains(place.area_tile()) && !has_right_value(place, df_view, df_icons);
    };
    for (const int32_t x : {0, virtual_view.dim_x - df_view.dim_x})
        for (const int32_t y : {0, virtual_view.dim_y - df_view.dim_y}) {
            if (std::none_of(icon_corrections.begin(), icon_corrections.end(), lacks_value))
                return;
            const smooth_scroll::df_view fill = {virtual_view.df_camera + df::coord2d(x, y), df_view.dim_x, df_view.dim_y};
            const icons_in_view shown(fill);
            const bool helps = std::any_of(icon_corrections.begin(), icon_corrections.end(), [&](const auto &entry) {
                return lacks_value(entry) && has_right_value(entry.first, fill, shown);
            });
            if (helps && !fill_tiles(fill, df_fill, [&] { read_icons<false>(fill, shown); }))
                return;
        }
}

// Runs on the simulation thread just after fort mode filled the viewport arrays.
void after_fill() {
    auto *r = virtual_cast<df::renderer_2d_base>(enabler->renderer);
    df::graphic_viewportst *main = gps->main_viewport;
    if (!r || !main)
        return;

    std::lock_guard<std::mutex> lock(mtx);
    const auto df_view = df_view_now();
    const bool moved_during_fill = df_view.df_camera != df_camera_before_fill || *window_z != z_before_fill;
    if (moved_during_fill) {
        // Something else moved DF's camera: the border is for another place. Until the next fill
        // the shift is measured from df_camera_before_fill, so jumping there makes it 0.
        end_scroll();
    }
    for (size_t s = 0; s < slots; ++s)
        last_fill.buf[s] = drawn_vp(s) ? drawn_vp(s)->screentexpos : nullptr;
    last_fill.valid = !moved_during_fill; // DF may have filled the arrays before or after that move
    last_fill.df_view = df_view;
    last_fill.z = *window_z;
    last_fill.viewport_zoom_factor = r->viewport_zoom_factor;
    last_fill.mode = game->main_interface.bottom_mode_selected;
    last_fill.ms = now_ms();

    last_fill_icons = list_icons(df_view);
    if (border_changes && !icon_corrections.empty()) {
        read_icons<false>(df_view, icons_in_view(df_view, last_fill_icons));
        for (const auto &[place, value] : icon_corrections)
            if (const auto found = border.tiles.find(place.tile); found != border.tiles.end())
                found->second.graphics[place.slot].*place.kind->value = value.value_or(0);
    }
    for (const auto &[place, value] : icon_corrections)
        if (const auto *vp = drawn_vp(place.slot); vp && df_view.contains(place.tile))
            (vp->*place.kind->array)[array_index(vp, place.tile - df_view.df_camera)] = value.value_or(0);

    // DF's fill lacks what comes from the border, as that is not in df_view. The edge tiles that need it
    // are the same ones until the border changes again.
    if (border_changes || border.tiles.empty())
        tiles_that_need_border.clear();
    if (border_changes) {
        const auto shift = shift_now(r->viewport_zoom_factor);
        border.each_edge_tile_at_border(shift, df_view,
                                        [&](df::coord2d tile, const tile_graphics &graphics, uint8_t owners) {
            const df::coord2d place = tile - df_view.df_camera;
            for (size_t s = 0; s < slots; ++s)
                if (const auto *vp = drawn_vp(s); vp && add_from_border(vp, place, graphics[s], owners))
                    tiles_that_need_border.push_back({s, place, &graphics[s], owners});
        });
    } else {
        for (const auto &tile : tiles_that_need_border)
            if (const auto *vp = drawn_vp(tile.slot))
                add_from_border(vp, tile.place, *tile.graphics, tile.owners);
    }
}

// DF takes the mouse to be over the tile at its place in the arrays. While the picture is
// drawn shifted, that is not the tile the player sees there, so DF gets a virtual mouse: its own
// one, shifted back.
// Not while the middle button drags the map: DF then moves its camera by the mouse, and the
// shift, which follows from that camera, would keep it moving. Nor over the minimap (the 24 by
// 16 text cells at the top right), which does not move with the virtual camera.
class mouse_on_map {
    int32_t df_mouse_x = gps->precise_mouse_x, df_mouse_y = gps->precise_mouse_y;
    int32_t virtual_mouse_x = df_mouse_x, virtual_mouse_y = df_mouse_y;

public:
    mouse_on_map() {
        const auto *main = gps->main_viewport;
        if (!active() || df_mouse_x < 0 || df_mouse_y < 0 || !main || enabler->mouse_mbut_down)
            return;
        if (gps->mouse_x >= gps->dimx - 24 && gps->mouse_y < 16)
            return;
        std::lock_guard<std::mutex> lock(mtx);
        const int32_t viewport_zoom_factor = gps->viewport_zoom_factor;
        const auto shift = shift_now(viewport_zoom_factor);
        const int32_t width = tile_start_px(viewport_zoom_factor, main->dim_x);
        const int32_t height = tile_start_px(viewport_zoom_factor, main->dim_y);
        // Kept over the arrays: a negative place means no mouse.
        if (shift.x)
            virtual_mouse_x = std::clamp(df_mouse_x - shift.x, 0, std::max(width - 1, df_mouse_x));
        if (shift.y)
            virtual_mouse_y = std::clamp(df_mouse_y - shift.y, 0, std::max(height - 1, df_mouse_y));
        gps->precise_mouse_x = virtual_mouse_x;
        gps->precise_mouse_y = virtual_mouse_y;
    }
    ~mouse_on_map() {
        if (gps->precise_mouse_x == virtual_mouse_x && gps->precise_mouse_y == virtual_mouse_y) {
            gps->precise_mouse_x = df_mouse_x;
            gps->precise_mouse_y = df_mouse_y;
        }
    }
    mouse_on_map(const mouse_on_map &) = delete;
    mouse_on_map &operator=(const mouse_on_map &) = delete;
};

// The keys DF moves its camera with in fort mode (the keyboard cursor has its own). DF does not say
// which key on the keyboard was pressed: held_keys in scroll.h finds that out.
struct df_scroll_key {
    df::interface_key key;
    smooth_scroll::direction dir;
    bool fast;

    bool along_x() const { return dir == smooth_scroll::left || dir == smooth_scroll::right; }
};
constexpr df_scroll_key df_scroll_keys[] = {
    {df::interface_key::CURSOR_UP, smooth_scroll::up, false},
    {df::interface_key::CURSOR_DOWN, smooth_scroll::down, false},
    {df::interface_key::CURSOR_LEFT, smooth_scroll::left, false},
    {df::interface_key::CURSOR_RIGHT, smooth_scroll::right, false},
    {df::interface_key::CURSOR_UP_FAST, smooth_scroll::up, true},
    {df::interface_key::CURSOR_DOWN_FAST, smooth_scroll::down, true},
    {df::interface_key::CURSOR_LEFT_FAST, smooth_scroll::left, true},
    {df::interface_key::CURSOR_RIGHT_FAST, smooth_scroll::right, true},
};

// Called by SDL for every event. DF's own key queue does not say which
// physical key it came from or when that key is let go.
int SDLCALL on_sdl_event(void *, SDL_Event *ev) {
    if (ev->type == SDL_KEYDOWN || ev->type == SDL_KEYUP) {
        std::lock_guard<std::mutex> lock(key_mtx);
        held.key_event(size_t(ev->key.keysym.scancode), ev->type == SDL_KEYDOWN);
    }
    return 0;
}

// How far DF moves its camera for a key, a setting of the player's. A longer move in the same
// feed is a click that took the camera somewhere.
int32_t df_key_step(const df_scroll_key &k) {
    const auto &d = d_init->dwarf;
    if (k.along_x())
        return k.fast ? d.horizontal_scroll_speed_fast : d.horizontal_scroll_speed;
    return k.fast ? d.vertical_scroll_speed_fast : d.vertical_scroll_speed;
}

// DF got key k and moved its camera by `df_moved` tiles along its axis. Notes whether k is held,
// and returns whether to undo that move, so that before_fill moves the virtual camera instead. Call
// with key_mtx held.
bool take_over_key(const df_scroll_key &k, int32_t df_moved) {
    if (!df_moved) { // a menu took the key, or the map ends here: the virtual camera stops too
        held.stop_scroll(k.dir);
        return false;
    }
    return held.start_scroll(k.dir, k.fast) && std::abs(df_moved) <= df_key_step(k);
}

struct dwarfmode_hook : df::viewscreen_dwarfmodest {
    typedef df::viewscreen_dwarfmodest interpose_base;
    DEFINE_VMETHOD_INTERPOSE(void, feed, (std::set<df::interface_key> * input)) {
        const std::set<df::interface_key> keys = *input;
        const df::coord2d old_df_camera = df_camera_now();
        const auto update = game->minimap.update, mustmake = game->minimap.mustmake;
        {
            mouse_on_map mouse;
            INTERPOSE_NEXT(feed)(input);
        }
        if (!active())
            return;
        const df::coord2d df_moved = df_camera_now() - old_df_camera;
        std::lock_guard<std::mutex> lock(key_mtx);
        for (const auto &k : df_scroll_keys) {
            if (!keys.count(k.key))
                continue;
            if (k.along_x()) {
                if (take_over_key(k, df_moved.x))
                    *window_x = old_df_camera.x;
            } else {
                if (take_over_key(k, df_moved.y))
                    *window_y = old_df_camera.y;
            }
        }
        // All undone: same minimap.
        if ((df_moved.x || df_moved.y) && df_camera_now() == old_df_camera) {
            game->minimap.update = update;
            game->minimap.mustmake = mustmake;
        }
    }
    DEFINE_VMETHOD_INTERPOSE(void, logic, ()) { // DF finds the tile for the hover text here
        mouse_on_map mouse;
        INTERPOSE_NEXT(logic)();
    }
    DEFINE_VMETHOD_INTERPOSE(void, render, (uint32_t curtick)) {
        if (active())
            before_fill();
        {
            mouse_on_map mouse;
            if (active())
                fill_incomplete_tiles([&] { INTERPOSE_NEXT(render)(curtick); });
            INTERPOSE_NEXT(render)(curtick);
        }
        if (active())
            after_fill();
    }
};
IMPLEMENT_VMETHOD_INTERPOSE(dwarfmode_hook, render);
IMPLEMENT_VMETHOD_INTERPOSE(dwarfmode_hook, logic);
IMPLEMENT_VMETHOD_INTERPOSE(dwarfmode_hook, feed);

// DF draws one row and one column of text squares too many, and never sets their size: it takes whatever was left in that
// memory. Without this plugin that is a height of 0, but what our own calls leave there showed as a black line under the
// toolbar. This puts zeros there. It must be a real call: then its memory is the same that DF's functions use next. And it
// must be a loop over volatile values: the compiler leaves out `leftovers[512] = {}`, as nothing reads it.
#ifdef _MSC_VER
__declspec(noinline)
#else
__attribute__((noinline))
#endif
void clear_our_leftovers() {
    volatile char leftovers[512];
    for (auto &leftover : leftovers)
        leftover = 0;
}

struct renderer_hook : df::renderer_2d_base {
    typedef df::renderer_2d_base interpose_base;

    DEFINE_VMETHOD_INTERPOSE(void, update_full_viewport, (df::graphic_viewportst * vp)) {
        std::lock_guard<std::mutex> lock(mtx); // held while DF draws: plugin_shutdown waits for it
        restore_df_origin(this); // only if update_all did not run since the last map draw
        const int slot = active() ? slot_of(vp) : -1;
        const auto shift = slot < 0 ? DFHack::Coord2d<int32_t>(0, 0) : shift_now(viewport_zoom_factor);
        if (shift.x == 0 && shift.y == 0)
            return INTERPOSE_NEXT(update_full_viewport)(vp);

        shift_origin(this, shift);
        const int32_t shifted_x = origin_x, shifted_y = origin_y;
        INTERPOSE_NEXT(update_full_viewport)(vp);
        df::graphic_viewportst one_tile;
        one_tile.flag = vp->flag; // whether DF shows water and magma depths as numbers
        last_fill.df_view.each_border_tile_in_virtual_view(shift, [&](df::coord2d tile) {
            const auto found = border.tiles.find(tile);
            if (found == border.tiles.end())
                return;
            point_viewport_at(found->second.graphics[size_t(slot)], one_tile);
            const df::coord2d place = tile - last_fill.df_view.df_camera;
            origin_x = shifted_x + tile_start_px(viewport_zoom_factor, place.x);
            origin_y = shifted_y + tile_start_px(viewport_zoom_factor, place.y);
            update_viewport_tile(&one_tile, 0, 0);
        });
        origin_x = shifted_x;
        origin_y = shifted_y;
        // DF draws the main viewport after the lower ones, then the world map if shown.
        const auto *map_port = gps->main_map_port;
        if (slot != 0 || (map_port && map_port->flag.bits.active))
            restore_df_origin(this);
    }

    DEFINE_VMETHOD_INTERPOSE(void, update_all, ()) {
        {
            std::lock_guard<std::mutex> lock(mtx);
            restore_df_origin(this);
        }
        clear_our_leftovers();
        INTERPOSE_NEXT(update_all)();
    }

    // DF calls this whenever it makes its viewports again, also if they stay the same size. The new arrays are empty, but
    // can be in the memory of the old ones, so the check of last_fill.buf does not notice.
    DEFINE_VMETHOD_INTERPOSE(void, set_viewport_zoom_factor, (int32_t nfactor)) {
        {
            std::lock_guard<std::mutex> lock(mtx);
            last_fill.valid = false;
        }
        INTERPOSE_NEXT(set_viewport_zoom_factor)(nfactor);
    }
};
IMPLEMENT_VMETHOD_INTERPOSE(renderer_hook, update_full_viewport);
// This hook puts DF's origin back, so it must run after those of plugins that draw on the map
// (priority 0, the default): they need the shifted one.
IMPLEMENT_VMETHOD_INTERPOSE_PRIO(renderer_hook, update_all, -100);
IMPLEMENT_VMETHOD_INTERPOSE(renderer_hook, set_viewport_zoom_factor);

template <class Function> Function sdl_function(const char *name) {
    return reinterpret_cast<Function>(LookupPlugin(DFSDL::obtain_library_handle(), name));
}
using watch_call = void (*)(SDL_EventFilter, void *);

bool hooks_applied = false;

void remove_hooks() {
    INTERPOSE_HOOK(dwarfmode_hook, render).remove();
    INTERPOSE_HOOK(dwarfmode_hook, logic).remove();
    INTERPOSE_HOOK(dwarfmode_hook, feed).remove();
    INTERPOSE_HOOK(renderer_hook, update_full_viewport).remove();
    INTERPOSE_HOOK(renderer_hook, update_all).remove();
    INTERPOSE_HOOK(renderer_hook, set_viewport_zoom_factor).remove();
    hooks_applied = false;
}

command_result smooth_scroll_command(color_ostream &out, std::vector<std::string> &params) {
    std::lock_guard<std::mutex> lock(mtx);
    if (params.size() == 2 && params[0] == "speed") {
        const int tiles = string_to_int(params[1]);
        if (tiles < 1 || tiles > 200)
            return CR_WRONG_USAGE;
        tiles_per_second = float(tiles);
    } else if (!params.empty()) {
        return CR_WRONG_USAGE;
    }
    out.print("smooth-scroll is {}: a held key moves the map {} tiles per second\n",
              is_enabled ? "enabled" : "disabled", tiles_per_second);
    return CR_OK;
}

} // namespace

DFhackCExport command_result plugin_init(color_ostream &, std::vector<PluginCommand> &commands) {
    // Without the watch no key counts as held, and the map jumps as it does without this plugin.
    if (auto add = sdl_function<watch_call>("SDL_AddEventWatch"))
        add(on_sdl_event, nullptr);
    set_clip_rect = sdl_function<decltype(set_clip_rect)>("SDL_RenderSetClipRect");
    commands.emplace_back("smooth-scroll", "Scroll the map smoothly instead of jumping.", smooth_scroll_command);
    return CR_OK;
}

DFhackCExport command_result plugin_enable(color_ostream &out, bool enable) {
    if (is_enabled == enable)
        return CR_OK;
    if (enable && !hooks_applied) {
        // The hooks stay in place while disabled and only pass through, so turning the
        // plugin off never patches a vtable the render thread may be running.
        if (!INTERPOSE_HOOK(dwarfmode_hook, render).apply() ||
            !INTERPOSE_HOOK(dwarfmode_hook, logic).apply() ||
            !INTERPOSE_HOOK(dwarfmode_hook, feed).apply() ||
            !INTERPOSE_HOOK(renderer_hook, update_full_viewport).apply() ||
            !INTERPOSE_HOOK(renderer_hook, update_all).apply() ||
            !INTERPOSE_HOOK(renderer_hook, set_viewport_zoom_factor).apply()) {
            out.printerr("smooth-scroll: could not hook the map screen and the 2D renderer\n");
            remove_hooks();
            return CR_FAILURE;
        }
        hooks_applied = true;
    }
    {
        std::lock_guard<std::mutex> lock(mtx);
        last_fill.valid = false;
        std::lock_guard<std::mutex> keys(key_mtx);
        held.scroll_keys = {};
        virtual_camera.jump_to(df_camera_before_fill);
    }
    is_enabled = enable;
    return CR_OK;
}

DFhackCExport command_result plugin_shutdown(color_ostream &) {
    is_enabled = false;
    if (auto del = sdl_function<watch_call>("SDL_DelEventWatch"))
        del(on_sdl_event, nullptr);
    // A frame that is being drawn still needs the update_all hook to put DF's origin back.
    const auto frame_under_way = [] {
        std::lock_guard<std::mutex> lock(mtx);
        return df_origin.has_value();
    };
    while (frame_under_way())
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    remove_hooks();
    // No new map draw comes here now, but one that already did must finish before the code is gone.
    std::lock_guard<std::mutex> lock(mtx);
    return CR_OK;
}

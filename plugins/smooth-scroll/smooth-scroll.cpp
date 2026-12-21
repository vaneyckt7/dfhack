// Glide the map to its new place when the camera moves, instead of jumping there.
//
// DF fills the per-tile arrays of each viewport for exactly the tiles on screen, so a map
// drawn part of a step away from its place leaves a strip with no data. DF keeps the arrays
// it showed last as the _old twins of the ones it fills; when a fill follows a camera step,
// this plugin copies the _old arrays (a ghost). While the glide lasts, the map is drawn
// shifted by the part of the step still to go, and the strip that uncovers is drawn from
// the ghosts by DF's own tile draw. The shifted origin is kept from the main viewport's draw
// until DF draws the interface, so smooth-movement's creatures, drawn in between, glide too.

#include <algorithm>
#include <array>
#include <charconv>
#include <chrono>
#include <cstdint>
#include <mutex>
#include <set>
#include <string>
#include <type_traits>
#include <vector>

#include "Core.h"
#include "MemAccess.h"
#include "PluginManager.h"
#include "VTableInterpose.h"
#include "modules/DFSDL.h"

#include "df/enabler.h"
#include "df/global_objects.h"
#include "df/graphic.h"
#include "df/graphic_map_portst.h"
#include "df/graphic_viewportst.h"
#include "df/init.h"
#include "df/interface_key.h"
#include "df/renderer_2d_base.h"
#include "df/viewport_spatter_flag.h"
#include "df/viewscreen_dungeonmodest.h"
#include "df/viewscreen_dwarfmodest.h"

#include "glide.h"

using namespace DFHack;
using smooth_scroll::tile_px;

DFHACK_PLUGIN("smooth-scroll");
DFHACK_PLUGIN_IS_ENABLED(is_enabled);

REQUIRE_GLOBAL(enabler);
REQUIRE_GLOBAL(gps);
REQUIRE_GLOBAL(init);
REQUIRE_GLOBAL(window_x);
REQUIRE_GLOBAL(window_y);
REQUIRE_GLOBAL(window_z);

namespace {

// If the map was not filled for this long, the next camera move jumps (a new map, a
// screen that hid the map).
constexpr uint32_t stale_ms = 500;
constexpr size_t slots = 1 + std::tuple_size<decltype(df::graphic::lower_viewport)>::value;

// The per-tile arrays renderer_2d_base::update_viewport_tile reads.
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

// A copy of one viewport's arrays.
struct ghost_viewport {
    df::graphic_viewportst vp;
    bool valid = false;
#define DECLARE(name) std::vector<std::remove_pointer_t<decltype(df::graphic_viewportst::name)>> name;
    TILE_ARRAYS(DECLARE)
#undef DECLARE

    // Copies the arrays DF showed before its latest fill.
    void copy_shown(const df::graphic_viewportst *src) {
        const size_t n = size_t(src->dim_x) * size_t(src->dim_y);
        vp.flag = src->flag;
        vp.dim_x = src->dim_x;
        vp.dim_y = src->dim_y;
#define COPY(name) name.assign(src->name##_old, src->name##_old + n); vp.name = name.data();
        TILE_ARRAYS(COPY)
#undef COPY
        valid = true;
    }
};

// DF already keeps the array fill (simulation thread) and the draw (render thread) apart;
// the mutex makes that certain for this state.
std::mutex mtx;
smooth_scroll::glide glide;
smooth_scroll::held_keys held;
// SDL's live key states by scancode, or null if this SDL has no such call.
const uint8_t *key_state = nullptr;
std::array<std::array<ghost_viewport, smooth_scroll::max_ghosts>, slots> ghosts; // newest first
bool have_fill = false;
int32_t fill_x = 0, fill_y = 0, fill_z = 0; // camera corner of the latest fill
int32_t fill_zoom = 0, fill_dim_x = 0, fill_dim_y = 0;
uint32_t fill_ms = 0;
const void *fill_buf = nullptr; // the main viewport's array that fill went into
std::array<bool, slots> fill_drawn{}; // viewports DF drew at that fill
// The origin as DF set it, while the shifted one is kept for update_all's draws over the map.
bool origin_kept = false;
int32_t kept_x = 0, kept_y = 0;
// The shift of the frame being drawn, worked out once so every viewport gets the same.
int32_t frame_key = -1;
std::pair<int32_t, int32_t> frame_shift;

// GetTickCount, behind Core's getTickCount on Windows, moves in 15.6 ms steps: too coarse
// for a glide of a few frames.
uint32_t now_ms() {
    return uint32_t(std::chrono::duration_cast<std::chrono::milliseconds>(
                        std::chrono::steady_clock::now().time_since_epoch()).count());
}

// The viewport in slot s if DF draws it the size of the main one, else null.
const df::graphic_viewportst *drawn_vp(size_t s) {
    const df::graphic_viewportst *main = gps->main_viewport, *vp = s ? gps->lower_viewport[s - 1] : main;
    return vp && (!s || (vp->flag.bits.active && vp->dim_x == main->dim_x &&
                         vp->dim_y == main->dim_y)) ? vp : nullptr;
}

// Call with mtx held.
void restore_origin(df::renderer_2d_base *r) {
    if (!origin_kept)
        return;
    r->origin_x = kept_x;
    r->origin_y = kept_y;
    origin_kept = false;
}

int slot_of(const df::graphic_viewportst *vp) {
    if (vp == gps->main_viewport)
        return 0;
    for (size_t i = 0; i + 1 < slots; ++i)
        if (vp == gps->lower_viewport[i])
            return int(i + 1);
    return -1;
}

// Runs on the simulation thread just after a map screen filled the viewport arrays.
void after_fill() {
    auto *r = virtual_cast<df::renderer_2d_base>(enabler->renderer);
    df::graphic_viewportst *main = gps->main_viewport;
    if (!r || !main)
        return;

    std::lock_guard<std::mutex> lock(mtx);
    const uint32_t now = now_ms();
    const int32_t x = *window_x, y = *window_y, z = *window_z;
    // The _old arrays hold the previous fill only if DF swapped once since then.
    const bool same_view = have_fill && z == fill_z && r->viewport_zoom_factor == fill_zoom &&
                           main->dim_x == fill_dim_x && main->dim_y == fill_dim_y &&
                           main->screentexpos_old == fill_buf && now - fill_ms < stale_ms;
    if (!same_view) {
        glide.drop();
    } else if ((x != fill_x || y != fill_y) &&
               glide.step(x - fill_x, y - fill_y, main->dim_x, main->dim_y, now)) {
        for (size_t s = 0; s < slots; ++s) {
            auto &g = ghosts[s];
            std::rotate(g.rbegin(), g.rbegin() + 1, g.rend()); // reuse the oldest for the new one
            const df::graphic_viewportst *vp = drawn_vp(s);
            // _old of a viewport DF did not draw last time holds some other view.
            if (vp && fill_drawn[s])
                g[0].copy_shown(vp);
            else
                g[0].valid = false;
        }
    }
    for (size_t s = 0; s < slots; ++s)
        fill_drawn[s] = drawn_vp(s) != nullptr;
    have_fill = true;
    fill_x = x;
    fill_y = y;
    fill_z = z;
    fill_zoom = r->viewport_zoom_factor;
    fill_dim_x = main->dim_x;
    fill_dim_y = main->dim_y;
    fill_ms = now;
    fill_buf = main->screentexpos;
}

// The keys that move fort mode's camera along one axis (the keyboard cursor has its own).
bool camera_key(const std::set<df::interface_key> &input) {
    using namespace df::enums::interface_key;
    for (auto k : {CURSOR_UP, CURSOR_DOWN, CURSOR_LEFT, CURSOR_RIGHT, CURSOR_UP_FAST,
                   CURSOR_DOWN_FAST, CURSOR_LEFT_FAST, CURSOR_RIGHT_FAST})
        if (input.count(k))
            return true;
    return false;
}

// When a camera key is let go, ends the glide at the next whole tile. Runs just before the
// fill, so the frame that sees the release already has the new camera.
// shortcut: a tap let go before DF even handles it (under a frame) looks like a script's key
// and goes the whole step; an SDL event watch would tell them apart.
void stop_on_release() {
    if (!key_state || !held.released(key_state))
        return;
    if (*window_x != fill_x || *window_y != fill_y || *window_z != fill_z)
        return; // the step is not filled yet: stop it at the next frame
    held = {};
    (glide.vertical ? *window_y : *window_x) += glide.stop_move(now_ms());
}

struct dwarfmode_hook : df::viewscreen_dwarfmodest {
    typedef df::viewscreen_dwarfmodest interpose_base;
    // A key repeat would move the camera long before the glide ends: put the camera back. A
    // new press always goes through.
    // No mtx, so DF's input never waits for a map draw: glide is only written on this thread
    // (after_fill) or by commands, which run while this thread waits in Core::Update.
    DEFINE_VMETHOD_INTERPOSE(void, feed, (std::set<df::interface_key> * input)) {
        const bool cam = is_enabled && camera_key(*input);
        const int32_t x = *window_x, y = *window_y;
        INTERPOSE_NEXT(feed)(input);
        if (!cam || (*window_x == x && *window_y == y))
            return;
        const uint32_t now = now_ms();
        if (key_state && held.press(key_state))
            glide.new_press(now, *window_x != x ? *window_x - x : *window_y - y);
        else if (!glide.key_step(now, uint32_t(std::max(init->input.repeat_time, 0)))) {
            *window_x = x;
            *window_y = y;
        }
    }
    DEFINE_VMETHOD_INTERPOSE(void, render, (uint32_t curtick)) {
        if (is_enabled)
            stop_on_release();
        INTERPOSE_NEXT(render)(curtick);
        if (is_enabled)
            after_fill();
    }
};
IMPLEMENT_VMETHOD_INTERPOSE(dwarfmode_hook, render);
IMPLEMENT_VMETHOD_INTERPOSE(dwarfmode_hook, feed);

struct dungeonmode_hook : df::viewscreen_dungeonmodest {
    typedef df::viewscreen_dungeonmodest interpose_base;
    DEFINE_VMETHOD_INTERPOSE(void, render, (uint32_t curtick)) {
        INTERPOSE_NEXT(render)(curtick);
        if (is_enabled)
            after_fill();
    }
};
IMPLEMENT_VMETHOD_INTERPOSE(dungeonmode_hook, render);

struct renderer_hook : df::renderer_2d_base {
    typedef df::renderer_2d_base interpose_base;

    DEFINE_VMETHOD_INTERPOSE(void, update_full_viewport, (df::graphic_viewportst * vp)) {
        std::unique_lock<std::mutex> lock(mtx);
        restore_origin(this); // only if update_all did not run since the last map draw
        const int slot = is_enabled ? slot_of(vp) : -1;
        if (slot < 0) {
            lock.unlock();
            return INTERPOSE_NEXT(update_full_viewport)(vp);
        }

        if (frame_key != gps->refresh_buffer_val) {
            frame_key = gps->refresh_buffer_val;
            // DF applies a zoom or resize here, after the fill: until the next fill, draw as is.
            const auto *main = gps->main_viewport;
            frame_shift = viewport_zoom_factor == fill_zoom && main->dim_x == fill_dim_x &&
                                  main->dim_y == fill_dim_y
                              ? glide.shift_px(viewport_zoom_factor, now_ms())
                              : std::make_pair(0, 0);
        }
        const auto [sx, sy] = frame_shift;
        if (sx == 0 && sy == 0)
            return INTERPOSE_NEXT(update_full_viewport)(vp);

        const int32_t base_x = origin_x, base_y = origin_y;
        origin_x = base_x + sx;
        origin_y = base_y + sy;
        INTERPOSE_NEXT(update_full_viewport)(vp);
        const int32_t zoom = viewport_zoom_factor;
        for (size_t i = 0; i < glide.ghosts; ++i) {
            ghost_viewport &g = ghosts[slot][i];
            if (!g.valid || g.vp.dim_x != vp->dim_x || g.vp.dim_y != vp->dim_y)
                continue;
            for (int32_t gx = 0; gx < g.vp.dim_x; ++gx)
                for (int32_t gy = 0; gy < g.vp.dim_y; ++gy)
                    if (auto px = glide.ghost_tile_px(zoom, vp->dim_x, vp->dim_y, sx, sy, i, gx, gy)) {
                        // update_viewport_tile draws tile n at origin + tile_px(n).
                        origin_x = base_x + px->first - tile_px(zoom, gx);
                        origin_y = base_y + px->second - tile_px(zoom, gy);
                        update_viewport_tile(&g.vp, gx, gy);
                    }
        }
        origin_x = base_x + sx;
        origin_y = base_y + sy;
        // DF draws the main viewport after the lower ones, then the world map if shown.
        const auto *map_port = gps->main_map_port;
        if (slot == 0 && !(map_port && map_port->flag.bits.active)) {
            origin_kept = true;
            kept_x = base_x;
            kept_y = base_y;
        } else {
            origin_x = base_x;
            origin_y = base_y;
        }
    }

    DEFINE_VMETHOD_INTERPOSE(void, update_all, ()) {
        {
            std::lock_guard<std::mutex> lock(mtx);
            restore_origin(this);
        }
        INTERPOSE_NEXT(update_all)();
    }
};
IMPLEMENT_VMETHOD_INTERPOSE(renderer_hook, update_full_viewport);
// Below smooth-movement's hook (priority 0), so its draws still see the shifted origin.
IMPLEMENT_VMETHOD_INTERPOSE_PRIO(renderer_hook, update_all, -100);

bool hooks_applied = false;

void remove_hooks() {
    INTERPOSE_HOOK(dwarfmode_hook, render).remove();
    INTERPOSE_HOOK(dwarfmode_hook, feed).remove();
    INTERPOSE_HOOK(dungeonmode_hook, render).remove();
    INTERPOSE_HOOK(renderer_hook, update_full_viewport).remove();
    INTERPOSE_HOOK(renderer_hook, update_all).remove();
    hooks_applied = false;
}

command_result smooth_scroll_command(color_ostream &out, std::vector<std::string> &params) {
    std::lock_guard<std::mutex> lock(mtx);
    if (params.size() == 2 && params[0] == "time") {
        const std::string &s = params[1];
        uint32_t ms = 0;
        const auto [end, err] = std::from_chars(s.data(), s.data() + s.size(), ms);
        if (err != std::errc() || end != s.data() + s.size() || ms > 5000)
            return CR_WRONG_USAGE;
        glide.max_ms = ms;
    } else if (!params.empty()) {
        return CR_WRONG_USAGE;
    }
    out.print("smooth-scroll: a step glides for {} ms\n", glide.max_ms);
    return CR_OK;
}

} // namespace

DFhackCExport command_result plugin_init(color_ostream &, std::vector<PluginCommand> &commands) {
    if (auto get = reinterpret_cast<const uint8_t *(*)(int *)>(
            LookupPlugin(DFSDL::obtain_library_handle(), "SDL_GetKeyboardState")))
        key_state = get(nullptr);
    commands.emplace_back("smooth-scroll", "Glide the map when the camera moves instead of jumping.",
                          smooth_scroll_command);
    return CR_OK;
}

DFhackCExport command_result plugin_enable(color_ostream &out, bool enable) {
    if (is_enabled == enable)
        return CR_OK;
    if (enable && !hooks_applied) {
        // The hooks stay in place while disabled and only pass through, so turning the
        // plugin off never patches a vtable the render thread may be running.
        if (!INTERPOSE_HOOK(dwarfmode_hook, render).apply() ||
            !INTERPOSE_HOOK(dwarfmode_hook, feed).apply() ||
            !INTERPOSE_HOOK(dungeonmode_hook, render).apply() ||
            !INTERPOSE_HOOK(renderer_hook, update_full_viewport).apply() ||
            !INTERPOSE_HOOK(renderer_hook, update_all).apply()) {
            out.printerr("smooth-scroll: could not hook the map screens and the 2D renderer\n");
            remove_hooks();
            return CR_FAILURE;
        }
        hooks_applied = true;
    }
    {
        std::lock_guard<std::mutex> lock(mtx);
        have_fill = false;
        held = {};
        glide.drop();
    }
    is_enabled = enable;
    return CR_OK;
}

DFhackCExport command_result plugin_shutdown(color_ostream &) {
    is_enabled = false;
    remove_hooks();
    // A frame between the map's draw and update_all would leave the shifted origin for good.
    std::lock_guard<std::mutex> lock(mtx);
    if (auto *r = virtual_cast<df::renderer_2d_base>(enabler->renderer))
        restore_origin(r);
    return CR_OK;
}

// Instantly gather or destroy items marked for dumping.

#include "Console.h"
#include "DataDefs.h"
#include "Export.h"
#include "PluginManager.h"
#include "TileTypes.h"

#include "modules/Gui.h"
#include "modules/Items.h"
#include "modules/Job.h"
#include "modules/Maps.h"

#include "df/general_ref.h"
#include "df/item.h"
#include "df/job.h"
#include "df/job_item_ref.h"
#include "df/proj_itemst.h"
#include "df/world.h"

#include <algorithm>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

using std::map;
using std::string;
using std::vector;

using namespace DFHack;
using namespace df::enums;

DFHACK_PLUGIN("autodump");
REQUIRE_GLOBAL(gps);
REQUIRE_GLOBAL(world);

command_result df_autodump(color_ostream &out, vector<string> &parameters);
command_result df_autodump_destroy_here(color_ostream &out, vector<string> &parameters);
command_result df_autodump_destroy_item(color_ostream &out, vector<string> &parameters);

DFhackCExport command_result plugin_init(color_ostream &out, vector<PluginCommand> &commands) {
    commands.push_back(PluginCommand(
        "autodump",
        "Teleport items marked for dumping to the keyboard cursor.",
        df_autodump));
    commands.push_back(PluginCommand(
        "autodump-destroy-here",
        "Destroy items marked for dumping under the keyboard cursor.",
        df_autodump_destroy_here,
        Gui::cursor_hotkey));
    commands.push_back(PluginCommand(
        "autodump-destroy-item",
        "Destroy the selected item.",
        df_autodump_destroy_item,
        Gui::any_item_hotkey));
    return CR_OK;
}

DFhackCExport command_result plugin_shutdown(color_ostream &out) {
    return CR_OK;
}

typedef map<DFCoord, uint32_t> coordmap;

// Projectile flags for falling items.
static constexpr uint32_t proj_flags = (
    df::projectile_flags::mask_no_impact_destroy |
    df::projectile_flags::mask_bouncing |
    df::projectile_flags::mask_piercing |
    df::projectile_flags::mask_parabolic |
    df::projectile_flags::mask_no_adv_pause |
    df::projectile_flags::mask_no_collide
);

struct PendingDestroy
{
    df::item_flags flags; // from before the item was marked
    vector<int32_t> contents; // ids of the items that were moved out of it
};

// Items marked for destruction, so the marking can be reverted while the game
// is still paused (once a frame passes, the garbage collector may have already
// deleted the items)
static map<int, PendingDestroy> pending_destroy;
static int last_frame = 0;

static void reset_pending_destroy()
{
    if (world->frame_counter != last_frame)
    {
        last_frame = world->frame_counter;
        pending_destroy.clear();
    }
}

// the frame counter is 0 again after each load, so it does not show that another save was loaded
DFhackCExport command_result plugin_onstatechange(color_ostream &out, state_change_event event) {
    if (event == SC_MAP_UNLOADED)
        pending_destroy.clear();
    return CR_OK;
}

static df::item *get_outermost_container(df::item *itm)
{
    while (auto container = Items::getContainer(itm))
        itm = container;
    return itm;
}

// Moves an item into a container, or to the ground at pos if container is null. The Items functions refuse an item that is
// used by a job, so its links to jobs are taken off during the move. Afterwards, the jobs go on with the moved item.
static bool move_and_keep_jobs(df::item *itm, df::item *container, df::coord pos = {})
{
    auto &refs = itm->specific_refs;
    auto first_job = std::stable_partition(refs.begin(), refs.end(),
        [](auto ref) { return ref->type != specific_ref_type::JOB; });
    vector<df::specific_ref *> job_refs(first_job, refs.end());
    refs.erase(first_job, refs.end());
    // Ask the jobs, not the in_job flag: DF also sets it on a falling item, and never for a job that only fills the item
    bool in_job = std::ranges::any_of(job_refs, [&](auto ref) {
        return std::ranges::any_of(ref->data.job->items, [&](auto job_item) {
            return job_item->item == itm && job_item->role != df::job_role_type::TargetContainer;
        });
    });
    bool moved = container ? Items::moveToContainer(itm, container) : Items::moveToGround(itm, pos);
    // the move itself can add a link, e.g. from a tame vermin to its loose self
    refs.insert(refs.end(), job_refs.begin(), job_refs.end());
    if (in_job)
        itm->flags.bits.in_job = true;
    return moved;
}

// returns false if the item no longer exists
static bool undo_destroy(int id)
{
    auto pending = pending_destroy[id];
    pending_destroy.erase(id);

    // Items already garbage collected or deleted by another plugin
    // are no longer in items.all, so find() returns NULL for them.
    auto itm = df::item::find(id);
    if (!itm)
        return false;

    for (auto child_id : pending.contents)
    {
        auto child = df::item::find(child_id);
        // moveToContainer clears garbage_collect on a liquid or powder, also if that item is marked for destruction itself
        if (child && move_and_keep_jobs(child, itm) && pending_destroy.contains(child_id))
            child->flags.bits.garbage_collect = true;
    }

    // DF removes a liquid or powder that is moved to the ground. It needs garbage_collect until moveToContainer brings it back.
    if (!itm->flags.bits.removed)
        itm->flags.bits.garbage_collect = pending.flags.bits.garbage_collect;
    itm->flags.bits.hidden = pending.flags.bits.hidden;
    itm->flags.bits.dump = pending.flags.bits.dump;
    itm->flags.bits.forbid = pending.flags.bits.forbid;
    return true;
}

// Moves the contents to the ground first: DF does not do that when it deletes a container, so they would be left without
// a position. Returns false, and changes nothing, if an item can't be moved out.
static bool mark_for_destroy(color_ostream &out, df::item *itm)
{
    if (Items::getGeneralRef(itm, general_ref_type::CONTAINS_UNIT))
    {
        out.printerr("Not destroying {}: there is a creature inside.\n", Items::getDescription(itm, 0, true));
        return false;
    }

    auto &pending = pending_destroy[itm->id];
    pending.flags = itm->flags;

    vector<df::item *> contained_items;
    Items::getContainedItems(itm, &contained_items);
    auto pos = Items::getPosition(itm);
    for (auto child : contained_items)
    {
        if (!pos.isValid() || !move_and_keep_jobs(child, nullptr, pos))
        {
            out.printerr("Not destroying {}: could not move its contents to the ground.\n", Items::getDescription(itm, 0, true));
            undo_destroy(itm->id);
            return false;
        }
        pending.contents.push_back(child->id);
    }

    itm->flags.bits.garbage_collect = true;
    // Cosmetic changes: make them disappear from view instantly.
    itm->flags.bits.forbid = true;
    itm->flags.bits.hidden = true;
    return true;
}

static command_result autodump_main(color_ostream &out, vector<string> &parameters)
{   // Command line options.
    bool destroy = false;
    bool undestroy = false;
    bool here = false;
    bool need_visible = false;
    bool need_hidden = false;
    bool need_forbidden = false;
    for (size_t i = 0; i < parameters.size(); i++)
    {
        string &p = parameters[i];
        if(p == "destroy")
            destroy = true;
        else if (p == "destroy-here")
            destroy = here = true;
        else if (p == "undestroy")
            undestroy = true;
        else if (p == "visible")
            need_visible = true;
        else if (p == "hidden")
            need_hidden = true;
        else if (p == "forbidden")
            need_forbidden = true;
        else
            return CR_WRONG_USAGE;
    }

    if (need_visible && need_hidden) {
        out.printerr("An item can't be both hidden and visible.\n");
        return CR_WRONG_USAGE;
    }
    else if (!Maps::IsValid()) {
        out.printerr("Map is not available!\n");
        return CR_FAILURE;
    }

    reset_pending_destroy();

    if (undestroy)
    {   // Revert items marked for destruction while the game is still paused.
        int restored_total = 0;
        while (!pending_destroy.empty())
        {
            if (undo_destroy(pending_destroy.begin()->first))
                restored_total++;
        }
        out.print("Done. {} items unmarked for destruction.\n", restored_total);
        return CR_OK;
    }

    int dumped_total = 0;
    bool make_projectile = false;

    df::coord pos_cursor;
    if(!destroy || here)
    {
        pos_cursor = Gui::getCursorPos();
        if (!pos_cursor.isValid()) {
            out.printerr("Keyboard cursor must be over a suitable map tile.\n");
            return CR_FAILURE;
        }
    }

    if (!destroy) {
        auto ttype = Maps::getTileType(pos_cursor);
        if(!ttype) {
            out.printerr("Cursor is in an invalid/uninitialized area.\n");
            return CR_FAILURE;
        }
        else if(!isWalkable(*ttype) && tileShape(*ttype) != tiletype_shape::FORTIFICATION)
        {   // Not floor, stair, ramp, nor fortification.
            if (tileShapeBasic(tileShape(*ttype)) == tiletype_shape_basic::Wall) {
                out.printerr("Can't dump inside walls.\n");
                return CR_FAILURE;
            }
            make_projectile = true;
        }
    }

    // Proceed with the dumpification operation.
    // Loop over a copy: DF takes a liquid or powder out of IN_PLAY when it is moved to the ground.
    auto items = world->items.other.IN_PLAY;
    for (auto itm : items) {
        // Only dump valid stuff marked for dumping.
        if (!itm->flags.bits.dump ||
            itm->flags.bits.garbage_collect ||
            itm->flags.bits.construction ||
            itm->flags.bits.in_building ||
            itm->flags.bits.artifact
        )
            continue;
        else if ((need_visible && itm->flags.bits.hidden)
            || (need_hidden && !itm->flags.bits.hidden)
            || (need_forbidden && !itm->flags.bits.forbid)
            || (!need_forbidden && itm->flags.bits.forbid)
        )
            continue;

        if (!destroy)
        {   // Move to cursor.
            if (pos_cursor != itm->pos)
            {   // Don't move items if they're already at the cursor.
                if (itm->flags.bits.in_job) {
                    if (auto job_ref = Items::getSpecificRef(itm, specific_ref_type::JOB))
                        Job::removeJob(job_ref->data.job);
                }
                if (Items::moveToGround(itm, pos_cursor))
                {   // Change flags to indicate the dump was completed, as if by super-dwarves.
                    itm->flags.bits.dump = false;
                    itm->flags.bits.trader = false;
                    itm->flags.bits.forbid = true;
                    if (make_projectile)
                    {   // Convert to projectile if dumping in air.
                        if (auto proj = Items::makeProjectile(itm))
                            proj->flags.whole = proj_flags;
                    }
                }
                else
                    out.print("Could not move item: {}\n", Items::getDescription(itm, 0, true));
            }
        }
        else { // Destroy
            if (here && Items::getPosition(itm) != pos_cursor)
                continue;
            // Don't destroy items in unit inventories (including items inside
            // carried containers); deleting them leaves unit equipment refs
            // dangling.
            if (Items::getGeneralRef(get_outermost_container(itm), general_ref_type::UNIT_HOLDER))
                continue;
            if (!mark_for_destroy(out, itm))
                continue;
        }
        dumped_total++;
    }

    out.print("Done. {} items {}.\n", dumped_total, destroy ? "marked for destruction" : "quickdumped");
    return CR_OK;
}

command_result df_autodump(color_ostream &out, vector<string> &parameters) {
    return autodump_main(out, parameters);
}

command_result df_autodump_destroy_here(color_ostream &out, vector<string> &parameters) {
    if (!parameters.empty())
        return CR_WRONG_USAGE;

    vector<string> args;
    args.push_back("destroy-here");

    return autodump_main(out, args);
}

command_result df_autodump_destroy_item(color_ostream &out, vector<string> &parameters)
{
    if (!parameters.empty())
        return CR_WRONG_USAGE;

    df::item *item = Gui::getSelectedItem(out);
    if (!item)
        return CR_FAILURE;

    // Allow undoing the destroy.
    reset_pending_destroy();

    if (pending_destroy.contains(item->id))
    {
        undo_destroy(item->id);
        return CR_OK;
    }

    // Check the item is good to destroy.
    if (item->flags.bits.garbage_collect) {
        out.printerr("Item is already marked for destroy.\n");
        return CR_FAILURE;
    }

    if (item->flags.bits.construction ||
        item->flags.bits.in_building ||
        item->flags.bits.artifact)
    {
        out.printerr("Choosing not to destroy buildings, constructions and artifacts.\n");
        return CR_FAILURE;
    }

    if (Items::getGeneralRef(get_outermost_container(item), general_ref_type::UNIT_HOLDER)) {
        out.printerr("Choosing not to destroy items in unit inventory.\n");
        return CR_FAILURE;
    }

    if (!mark_for_destroy(out, item))
        return CR_FAILURE;
    item->flags.bits.dump = true;
    return CR_OK;
}

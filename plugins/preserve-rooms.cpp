#include "Debug.h"
#include "LuaTools.h"
#include "PluginManager.h"
#include "PluginLua.h"

#include "modules/Buildings.h"
#include "modules/Gui.h"
#include "modules/Units.h"
#include "modules/World.h"

#include "df/army.h"
#include "df/army_controller.h"
#include "df/building_civzonest.h"
#include "df/entity_position.h"
#include "df/entity_position_assignment.h"
#include "df/historical_entity.h"
#include "df/historical_figure.h"
#include "df/historical_figure_info.h"
#include "df/histfig_hf_link.h"
#include "df/plotinfost.h"
#include "df/state_profilest.h"
#include "df/unit.h"
#include "df/world.h"

#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

using std::pair;
using std::string;
using std::unordered_map;
using std::unordered_set;
using std::vector;

using namespace DFHack;

DFHACK_PLUGIN("preserve-rooms");
DFHACK_PLUGIN_IS_ENABLED(is_enabled);

REQUIRE_GLOBAL(plotinfo);
REQUIRE_GLOBAL(world);

namespace DFHack {
    DBG_DECLARE(preserverooms, control, DebugCategory::LINFO);
    DBG_DECLARE(preserverooms, cycle, DebugCategory::LINFO);
}

static const string CONFIG_KEY = string(plugin_name) + "/config";
static PersistentDataItem config;

// zone id, hfids (main, spouse)
typedef vector<pair<int32_t, pair<int32_t, int32_t>>> ZoneAssignments;
static ZoneAssignments last_known_assignments_bedroom;
static ZoneAssignments last_known_assignments_office;
static ZoneAssignments last_known_assignments_dining;
static ZoneAssignments last_known_assignments_tomb;
// hfid -> zone ids
static unordered_map<int32_t, vector<int32_t>> pending_reassignment;
// zone id -> hfids
static unordered_map<int32_t, vector<int32_t>> reserved_zones;

// zone id -> noble/administrative position code
static unordered_map<int32_t, vector<string>> noble_zones;

// as a "system" plugin, we do not persist plugin enabled state, just feature enabled state
enum ConfigValues {
    CONFIG_TRACK_MISSIONS = 0,
    CONFIG_TRACK_ROLES = 1,
};

static const int32_t CYCLE_TICKS = 109;
static int32_t cycle_timestamp = 0;  // world->frame_counter at last cycle

static command_result do_command(color_ostream &out, vector<string> &parameters);
static void do_cycle(color_ostream &out);

DFhackCExport command_result plugin_init(color_ostream &out, std::vector <PluginCommand> &commands) {
    DEBUG(control,out).print("initializing {}\n", plugin_name);
    commands.push_back(PluginCommand(
        plugin_name,
        "Manage room assignments for off-map units and noble roles.",
        do_command));
    return CR_OK;
}

DFhackCExport command_result plugin_enable(color_ostream &out, bool enable) {
    is_enabled = enable;
    DEBUG(control, out).print("now {}\n", is_enabled ? "enabled" : "disabled");
    return CR_OK;
}

DFhackCExport command_result plugin_shutdown(color_ostream &out) {
    DEBUG(control,out).print("shutting down {}\n", plugin_name);
    return CR_OK;
}

static void clear_track_missions_state() {
    last_known_assignments_bedroom.clear();
    last_known_assignments_office.clear();
    last_known_assignments_dining.clear();
    last_known_assignments_tomb.clear();
    pending_reassignment.clear();
    reserved_zones.clear();
}

static void clear_track_roles_state() {
    noble_zones.clear();
}

static PersistentDataItem get_config(const char * suffix, bool create = false) {
    string key = CONFIG_KEY + "/" + suffix;

    PersistentDataItem c = World::GetPersistentSiteData(key);
    if (!c.isValid())
        c = World::AddPersistentSiteData(key);

    return c;
}

static string serialize_zone_assignments(const ZoneAssignments & data) {
    vector<string> elems;
    for (auto elem : data) {
        vector<int32_t> ints = {elem.first, elem.second.first, elem.second.second};
        elems.push_back(join_strings("/", ints));
    }
    return join_strings(",", elems);
}

static void store_zone_assignments(const ZoneAssignments & data, const char * suffix) {
    get_config(suffix, true).set_str(serialize_zone_assignments(data));
}

static void load_zone_assignments(ZoneAssignments * data, const char * suffix) {
    PersistentDataItem c = get_config(suffix);
    if (!c.isValid())
        return;

    vector<string> elems;
    split_string(&elems, c.get_str(), ",");
    for (auto elem : elems) {
        vector<string> ints;
        split_string(&ints, elem, "/");
        if (ints.size() != 3)
            continue;
        data->emplace_back(string_to_int(ints[0], -1),
            std::make_pair(string_to_int(ints[1], -1), string_to_int(ints[2], -1)));
    }
}

static string serialize_associations(const unordered_map<int32_t, vector<int32_t>> & data) {
    vector<string> elems;
    for (auto &[key, vec] : data) {
        vector<int32_t> combined = vec;
        combined.push_back(key);
        elems.push_back(join_strings("/", combined));
    }
    return join_strings(",", elems);
}

static void store_associations(const unordered_map<int32_t, vector<int32_t>> & data, const char * suffix) {
    get_config(suffix, true).set_str(serialize_associations(data));
}

static void load_associations(unordered_map<int32_t, vector<int32_t>> * data, const char * suffix) {
    PersistentDataItem c = get_config(suffix);
    if (!c.isValid())
        return;

    vector<string> elems;
    split_string(&elems, c.get_str(), ",");
    for (auto elem : elems) {
        vector<string> combined;
        split_string(&combined, elem, "/");
        if (combined.size() <= 1)
            continue;
        int32_t key = string_to_int(combined.back(), -1);
        combined.pop_back();
        vector<int32_t> vals;
        for (auto str : combined)
            vals.push_back(string_to_int(str, -1));
        data->emplace(key, vals);
    }
}

static string serialize_noble_map(const unordered_map<int32_t, vector<string>> & data) {
    vector<string> elems;
    for (auto &[key, vec] : data)
        elems.push_back(int_to_string(key) + "/" + join_strings("/", vec));
    return join_strings(",", elems);
}

static void store_noble_map(const unordered_map<int32_t, vector<string>> & data, const char * suffix) {
    get_config(suffix, true).set_str(serialize_noble_map(data));
}

static void load_noble_map(unordered_map<int32_t, vector<string>> * data, const char * suffix) {
    PersistentDataItem c = get_config(suffix);
    if (!c.isValid())
        return;

    vector<string> elems;
    split_string(&elems, c.get_str(), ",");
    for (auto elem : elems) {
        vector<string> key_and_codes;
        split_string(&key_and_codes, elem, "/");
        if (key_and_codes.size() < 2)
            continue;
        int32_t key = string_to_int(key_and_codes[0], -1);
        key_and_codes.erase(key_and_codes.begin());
        data->emplace(key, key_and_codes);
    }
}

DFhackCExport command_result plugin_load_site_data(color_ostream &out) {
    cycle_timestamp = 0;
    config = World::GetPersistentSiteData(CONFIG_KEY);

    if (!config.isValid()) {
        DEBUG(control,out).print("no config found in this save; initializing\n");
        config = World::AddPersistentSiteData(CONFIG_KEY);
        config.set_bool(CONFIG_TRACK_MISSIONS, true);
        config.set_bool(CONFIG_TRACK_ROLES, true);
    }

    clear_track_missions_state();
    clear_track_roles_state();

    load_zone_assignments(&last_known_assignments_bedroom, "bedroom");
    load_zone_assignments(&last_known_assignments_office, "office");
    load_zone_assignments(&last_known_assignments_dining, "dining");
    load_zone_assignments(&last_known_assignments_tomb, "tomb");
    load_associations(&pending_reassignment, "pending");
    load_associations(&reserved_zones, "reserved");
    load_noble_map(&noble_zones, "noble");

    return CR_OK;
}

DFhackCExport command_result plugin_save_site_data (color_ostream &out) {
    store_zone_assignments(last_known_assignments_bedroom, "bedroom");
    store_zone_assignments(last_known_assignments_office, "office");
    store_zone_assignments(last_known_assignments_dining, "dining");
    store_zone_assignments(last_known_assignments_tomb, "tomb");
    store_associations(pending_reassignment, "pending");
    store_associations(reserved_zones, "reserved");
    store_noble_map(noble_zones, "noble");

    return CR_OK;
}

DFhackCExport command_result plugin_onupdate(color_ostream &out) {
    if (!Core::getInstance().isMapLoaded() || !World::isFortressMode())
        return CR_OK;
    if (world->frame_counter - cycle_timestamp >= CYCLE_TICKS)
        do_cycle(out);
    return CR_OK;
}

static command_result do_command(color_ostream &out, vector<string> &parameters) {
    if (!World::isFortressMode() || !Core::getInstance().isMapLoaded()) {
        out.printerr("Cannot run {} without a loaded fort.\n", plugin_name);
        return CR_FAILURE;
    }

    bool show_help = false;
    if (!Lua::CallLuaModuleFunction(out, "plugins.preserve-rooms", "parse_commandline", std::make_tuple(parameters),
            1, [&](lua_State *L) {
                show_help = !lua_toboolean(L, -1);
            })) {
        return CR_FAILURE;
    }

    return show_help ? CR_WRONG_USAGE : CR_OK;
}

/////////////////////////////////////////////////////
// cycle logic
//

static int32_t get_spouse_hfid(color_ostream &out, df::historical_figure *hf) {
    for (auto link : hf->histfig_links) {
        if (link->getType() == df::histfig_hf_link_type::SPOUSE)
            return link->target_hf;
    }
    return -1;
}

// includes holders who are away and whose unit DF has unloaded
static vector<df::historical_figure *> get_role_holders(const string & code) {
    vector<df::historical_figure *> holders;
    for (int32_t entity_id : {plotinfo->civ_id, plotinfo->group_id}) {
        auto entity = df::historical_entity::find(entity_id);
        if (!entity)
            continue;
        for (auto assignment : entity->positions.assignments) {
            auto position = binsearch_in_vector(entity->positions.own, assignment->position_id);
            if (!position || position->code != code)
                continue;
            if (auto hf = df::historical_figure::find(assignment->histfig))
                holders.push_back(hf);
        }
    }
    return holders;
}

// also true for a spouse's room if spouses share rooms of that type
static bool has_room(color_ostream &out, df::historical_figure *hf, df::building_civzonest *zone) {
    if (zone->assigned_unit_id == -1)
        return false;
    if (hf->unit_id == zone->assigned_unit_id)
        return true;
    auto spouse_hf = df::historical_figure::find(get_spouse_hfid(out, hf));
    return spouse_hf && zone->canUseSpouseRoom() && spouse_hf->unit_id == zone->assigned_unit_id;
}

static void assign_nobles(color_ostream &out) {
    for (auto &[zone_id, group_codes] : noble_zones) {
        auto zone = virtual_cast<df::building_civzonest>(df::building::find(zone_id));
        if (!zone)
            continue;
        bool assigned = false;
        for (auto it = group_codes.rbegin(); it != group_codes.rend(); it++) {
            auto code = *it;
            auto holders = get_role_holders(code);
            // if zone is already assigned to a proper unit (or their spouse), skip
            if (std::ranges::any_of(holders, [&](auto hf){ return has_room(out, hf, zone); })) {
                assigned = true;
                break;
            }
            // assign to a relevant noble that does not already have a registered zone of this type assigned
            for (auto hf : holders) {
                auto unit = df::unit::find(hf->unit_id);
                if (!unit || !Units::isCitizen(unit, true))
                    continue;
                // ask the rooms: a unit can forget that it owns a room (see fix/ownership)
                if (std::ranges::any_of(noble_zones, [&](auto & entry){
                    auto other = virtual_cast<df::building_civzonest>(df::building::find(entry.first));
                    return other && other->type == zone->type && entry.second[0] == group_codes[0] && has_room(out, hf, other);
                }))
                    continue;
                zone->spec_sub_flag.bits.active = true;
                Buildings::setOwner(zone, unit);
                assigned = true;
                INFO(cycle,out).print("preserve-rooms: assigning {} to a {}-associated {}\n",
                    DF2CONSOLE(Units::getReadableName(unit)),
                    toLower_cp437(code),
                    ENUM_KEY_STR(civzone_type, zone->type));
                break;
            }
            if (assigned)
                break;
        }
        if (!assigned && (zone->spec_sub_flag.bits.active || zone->assigned_unit_id != -1)) {
            DEBUG(cycle,out).print("noble zone now reserved for eventual office holder: {}\n", zone_id);
            zone->spec_sub_flag.bits.active = false;
            Buildings::setOwner(zone, NULL);
        }
    }
}

// clear the reservation for a zone
static void clear_reservation(color_ostream &out, int32_t zone_id, df::building_civzonest * zone = NULL) {
    auto it = reserved_zones.find(zone_id);
    if (it == reserved_zones.end())
        return;
    for (int32_t hfid : it->second) {
        auto & zone_ids = pending_reassignment[hfid];
        vector_erase_at(zone_ids, linear_index(zone_ids, zone_id));
        if (zone_ids.empty())
            pending_reassignment.erase(hfid);
    }
    reserved_zones.erase(zone_id);
    if (!zone)
        zone = virtual_cast<df::building_civzonest>(df::building::find(zone_id));
    if (zone)
        zone->spec_sub_flag.bits.active = true;
}

static bool is_expected_back(int32_t hfid, int32_t zone_id) {
    auto it = pending_reassignment.find(hfid);
    return it != pending_reassignment.end() && linear_index(it->second, zone_id) >= 0;
}

// stop reserving zones for dead units or units that are no longer in an army
static void scrub_reservations(color_ostream &out) {
    std::erase_if(pending_reassignment, [&](auto & entry) {
        int32_t hfid = entry.first;
        auto hf = df::historical_figure::find(hfid);
        if (hf) {
            // don't scrub alive units that are still in traveling armies
            if (hf->died_year == -1 && hf->info && hf->info->whereabouts && hf->info->whereabouts->army_id > -1)
                return false;
            // don't scrub units that have returned but are not yet active
            if (auto unit = df::unit::find(hf->unit_id)) {
                if (unit->flags1.bits.incoming)
                    return false;
            }
        }
        DEBUG(cycle,out).print("removed reservation for dead, culled, or non-army hfid {}: {}\n", hfid,
            hf ? DF2CONSOLE(Units::getReadableName(hf)) : "culled");
        return true;
    });
    // release rooms that nobody is expected back for; other rooms keep all their hfids, so the first one stays the room's own owner
    std::erase_if(reserved_zones, [](auto & entry) {
        if (std::ranges::any_of(entry.second, [&](int32_t hfid){ return is_expected_back(hfid, entry.first); }))
            return false;
        if (auto zone = virtual_cast<df::building_civzonest>(df::building::find(entry.first)))
            zone->spec_sub_flag.bits.active = true;
        return true;
    });
}

static bool was_expelled(df::historical_figure *hf) {
    if (!hf || !hf->info || !hf->info->whereabouts)
        return false;
    auto army = df::army::find(hf->info->whereabouts->army_id);
    if (!army || !army->controller)
        return false;
    return army->controller->goal == df::army_controller_goal_type::MOVE_TO_SITE;
}

static bool lives_here(df::unit *unit) {
    return !Units::isVisiting(unit) && !Units::isInvader(unit);
}

// handles when units disappear from their assignments compared to the last scan
static void handle_missing_assignments(color_ostream &out,
    const unordered_set<int32_t> & active_unit_ids,
    ZoneAssignments::iterator *pit,
    const ZoneAssignments::iterator & it_end,
    bool share_with_spouse,
    int32_t next_zone_id)
{
    for (auto & it = *pit; it != it_end && (next_zone_id == -1 || it->first <= next_zone_id); ++it) {
        int32_t zone_id = it->first;
        if (noble_zones.contains(zone_id)) {
            // let noble assignment logic handle the noble zones
            continue;
        }
        int32_t hfid = it->second.first;
        int32_t spouse_hfid = it->second.second;
        auto hf = df::historical_figure::find(hfid);
        // if the historical figure was culled, is dead, or was expelled, don't keep a reservation
        if (!hf || hf->died_year > -1 || was_expelled(hf))
            continue;
        if (auto unit = df::unit::find(hf->unit_id)) {
            if (Units::isActive(unit) && !Units::isDead(unit) && active_unit_ids.contains(unit->id)) {
                // unit is still alive on the map; assume the unassigment was intentional/expected
                continue;
            }
        }
        auto zone = virtual_cast<df::building_civzonest>(df::building::find(zone_id));
        // DF keeps rooms assigned to units that leave the map, and the player may have given the room to someone else
        if (!zone || zone->assigned_unit_id != -1)
            continue;
        // unit is off-map; if we can assign room to spouse then we don't need to reserve the room
        auto spouse_hf = df::historical_figure::find(spouse_hfid);
        auto spouse = spouse_hf ? df::unit::find(spouse_hf->unit_id) : nullptr;
        if (spouse_hf && share_with_spouse) {
            if (spouse && Units::isActive(spouse) && !Units::isDead(spouse) && lives_here(spouse) &&
                active_unit_ids.contains(spouse->id))
            {
                DEBUG(cycle,out).print("assigning zone {} ({}) to spouse {}\n",
                    zone_id, ENUM_KEY_STR(civzone_type, zone->type),
                    DF2CONSOLE(Units::getReadableName(spouse)));
                Buildings::setOwner(zone, spouse);
                continue;
            }
        }
        // register the hf ids for reassignment and reserve the room
        DEBUG(cycle,out).print("registering primary unit for reassignment to zone {} ({}): {} {}\n",
            zone_id, ENUM_KEY_STR(civzone_type, zone->type), hf->unit_id,
            DF2CONSOLE(Units::getReadableName(hf)));
        pending_reassignment[hfid].push_back(zone_id);
        reserved_zones[zone_id].push_back(hfid);
        if (share_with_spouse && spouse_hf) {
            DEBUG(cycle,out).print("registering spouse unit for reassignment to zone {} ({}): hfid={}\n",
                zone_id, ENUM_KEY_STR(civzone_type, zone->type), spouse_hfid);
            pending_reassignment[spouse_hfid].push_back(zone_id);
            reserved_zones[zone_id].push_back(spouse_hfid);
        }
        INFO(cycle,out).print("preserve-rooms: reserving {} for the return of {}{}\n",
                    toLower_cp437(ENUM_KEY_STR(civzone_type, zone->type)),
                    DF2CONSOLE(Units::getReadableName(hf)),
                    spouse_hf ? " or their spouse, " : "",
                    spouse_hf ? DF2CONSOLE(Units::getReadableName(spouse_hf)) : "");

        zone->spec_sub_flag.bits.active = false;
    }
}

static void process_rooms(color_ostream &out,
    const unordered_set<int32_t> & active_unit_ids,
    ZoneAssignments & last_known,
    const vector<df::building_civzonest *> & vec,
    bool share_with_spouse=true)
{
    ZoneAssignments assignments;
    auto it = last_known.begin();
    auto it_end = last_known.end();
    for (auto zone : vec) {
        auto idx = linear_index(df::global::world->buildings.all, (df::building*)(zone));
        if (idx == -1) {
            WARN(cycle, out).print("invalid building pointer {} in building vector\n", static_cast<void*>(zone));
            continue;
        }
        if (zone->assigned_unit_id == -1) {
            handle_missing_assignments(out, active_unit_ids, &it, it_end, share_with_spouse, zone->id);
            // remember the spouse if they just got the room
            if (zone->assigned_unit_id == -1)
                continue;
        }
        auto owner = Buildings::getOwner(zone);
        if (!owner) {
            DEBUG(cycle, out).print("building {} has owner id {} but no such unit exists\n", zone->id, zone->assigned_unit_id);
            continue;
        }
        auto hf = df::historical_figure::find(owner->hist_figure_id);
        if (!hf)
            continue;
        int32_t spouse_hfid = share_with_spouse ? get_spouse_hfid(out, hf) : -1;
        assignments.emplace_back(zone->id, std::make_pair(hf->id, spouse_hfid));
    }
    handle_missing_assignments(out, active_unit_ids, &it, it_end, share_with_spouse, -1);

    last_known = assignments;
}

static bool unit_or_spouse_has_room(color_ostream &out, df::unit *unit, df::civzone_type ztype) {
    auto hf = df::historical_figure::find(unit->hist_figure_id);
    // ask the rooms: a unit can forget that it owns a room (see fix/ownership), and a spouse who is away may not be loaded
    return hf && std::ranges::any_of(world->buildings.all, [&](auto bld){
        auto zone = virtual_cast<df::building_civzonest>(bld);
        return zone && zone->type == ztype && has_room(out, hf, zone);
    });
}

static void restore_rooms(color_ostream &out) {
    // first everyone's own rooms, so it is known who still needs one of their spouse's
    for (bool own : {true, false}) {
        for (auto unit : world->units.active) {
            auto hfid = unit->hist_figure_id;
            auto it = pending_reassignment.find(hfid);
            if (it == pending_reassignment.end() || !Units::isActive(unit))
                continue;
            auto zone_ids = it->second;
            if (!own)
                pending_reassignment.erase(it);
            for (auto zone_id : zone_ids) {
                auto reserved = reserved_zones.find(zone_id);
                // the first hfid is the room's own owner; older saves can still list a room that the spouse already got back
                if (reserved == reserved_zones.end() || (reserved->second[0] == hfid) != own)
                    continue;
                auto zone = virtual_cast<df::building_civzonest>(df::building::find(zone_id));
                // leave the room to its owner if this unit doesn't need it or doesn't live here
                if (!own && zone && (!lives_here(unit) || unit_or_spouse_has_room(out, unit, zone->type))) {
                    vector_erase_at(reserved->second, linear_index(reserved->second, hfid));
                    continue;
                }
                clear_reservation(out, zone_id, zone);
                if (!zone || zone->assigned_unit_id != -1)
                    continue;
                INFO(cycle,out).print("preserve-rooms: restoring room ownership for {}\n",
                    DF2CONSOLE(Units::getReadableName(unit)));
                Buildings::setOwner(zone, unit);
            }
        }
    }
}

static void do_cycle(color_ostream &out) {
    cycle_timestamp = world->frame_counter;

    TRACE(cycle,out).print("running {} cycle\n", plugin_name);

    // first, so the restored rooms are remembered and scrub_reservations() doesn't drop the reservation of a returned unit
    restore_rooms(out);

    if (config.get_bool(CONFIG_TRACK_MISSIONS)) {
        unordered_set<int32_t> active_unit_ids;
        std::transform(world->units.active.begin(), world->units.active.end(),
            std::inserter(active_unit_ids, active_unit_ids.end()), [](auto & unit){ return unit->id; });

        process_rooms(out, active_unit_ids, last_known_assignments_bedroom, world->buildings.other.ZONE_BEDROOM);
        process_rooms(out, active_unit_ids, last_known_assignments_office, world->buildings.other.ZONE_OFFICE);
        process_rooms(out, active_unit_ids, last_known_assignments_dining, world->buildings.other.ZONE_DINING_HALL);
        process_rooms(out, active_unit_ids, last_known_assignments_tomb, world->buildings.other.ZONE_TOMB, false);

        DEBUG(cycle,out).print("tracking zone assignments: bedrooms: {}, offices: {}, dining halls: {}, tombs: {}\n",
            last_known_assignments_bedroom.size(), last_known_assignments_office.size(),
            last_known_assignments_dining.size(), last_known_assignments_tomb.size());

        scrub_reservations(out);
    }

    if (config.get_bool(CONFIG_TRACK_ROLES)) {
        assign_nobles(out);
    }
}

/////////////////////////////////////////////////////
// Lua API
//

static void preserve_rooms_cycle(color_ostream &out) {
    DEBUG(control,out).print("preserve_rooms_cycle\n");
    do_cycle(out);
}

static bool preserve_rooms_setFeature(color_ostream &out, bool enabled, string feature) {
    DEBUG(control,out).print("preserve_rooms_setFeature: enabled={}, feature={}\n",
        enabled, feature);
    if (feature == "track-missions") {
        config.set_bool(CONFIG_TRACK_MISSIONS, enabled);
        if (is_enabled && enabled)
            do_cycle(out);
    } else if (feature == "track-roles") {
        config.set_bool(CONFIG_TRACK_ROLES, enabled);
    } else {
        return false;
    }

    return true;
}

static bool preserve_rooms_getFeature(color_ostream &out, string feature) {
    TRACE(control,out).print("preserve_rooms_getFeature: feature={}\n", feature);
    if (feature == "track-missions")
        return config.get_bool(CONFIG_TRACK_MISSIONS);
    if (feature == "track-roles")
        return config.get_bool(CONFIG_TRACK_ROLES);
    return false;
}

static bool preserve_rooms_resetFeatureState(color_ostream &out, string feature) {
    DEBUG(control,out).print("preserve_rooms_resetFeatureState: feature={}\n", feature);
    if (feature == "track-missions") {
        vector<int32_t> zone_ids;
        std::transform(reserved_zones.begin(), reserved_zones.end(), std::back_inserter(zone_ids), [](auto & elem){ return elem.first; });
        for (auto zone_id : zone_ids)
            clear_reservation(out, zone_id);
        clear_track_missions_state();
    } else if (feature == "track-roles") {
        clear_track_roles_state();
    } else {
        return false;
    }

    return true;
}

static int preserve_rooms_assignToRole(lua_State *L) {
    color_ostream *out = Lua::GetOutput(L);
    if (!out)
        out = &Core::getInstance().getConsole();
    int zone_id = luaL_checkint(L, 2);
    auto zone = zone_id == -1 ? Gui::getSelectedCivZone(*out, true) :
        virtual_cast<df::building_civzonest>(df::building::find(zone_id));
    if (!zone)
        return 0;
    DEBUG(control,*out).print("preserve_rooms_assignToRole: zone_id={}\n", zone->id);

    vector<string> group_codes;
    Lua::GetVector(L, group_codes);

    if (group_codes.empty() || group_codes[0] == "") {
        // if we're removing an assignment, activate the zone
        if (auto it = noble_zones.find(zone->id); it != noble_zones.end()) {
            zone->spec_sub_flag.bits.active = true;
            noble_zones.erase(it);
        }
        return 0;
    }
    noble_zones[zone->id] = group_codes;
    do_cycle(*out);

    return 0;
}

static string get_role_assignment(color_ostream &out, df::building_civzonest * zone) {
    if (!zone)
        return "";
    TRACE(control,out).print("get_role_assignment: zone_id={}\n", zone->id);
    auto it = noble_zones.find(zone->id);
    if (it == noble_zones.end() || it->second.empty())
        return "";
    return it->second[0];
}


static string preserve_rooms_getRoleAssignmentForZone(color_ostream &out, df::building_civzonest * zone) {
    return get_role_assignment(out, zone);
}

static string preserve_rooms_getRoleAssignment(color_ostream &out) {
    return get_role_assignment(out, Gui::getSelectedCivZone(out, true));
}

static bool preserve_rooms_isReserved(color_ostream &out) {
    auto zone = Gui::getSelectedCivZone(out, true);
    if (!zone)
        return false;
    TRACE(control,out).print("preserve_rooms_isReserved: zone_id={}\n", zone->id);
    auto it = reserved_zones.find(zone->id);
    return it != reserved_zones.end() && it->second.size() > 0;
}

static string preserve_rooms_getReservationName(color_ostream &out) {
    auto zone = Gui::getSelectedCivZone(out, true);
    if (!zone)
        return "";
    TRACE(control,out).print("preserve_rooms_getReservationName: zone_id={}\n", zone->id);
    auto it = reserved_zones.find(zone->id);
    if (it != reserved_zones.end()) {
        for (int32_t hfid : it->second) {
            auto hf = df::historical_figure::find(hfid);
            if (hf && is_expected_back(hfid, zone->id))
                return Units::getReadableName(hf);
        }
    }
    return "";
}

static bool preserve_rooms_clearReservation(color_ostream &out) {
    auto zone = Gui::getSelectedCivZone(out, true);
    if (!zone)
        return false;
    DEBUG(control,out).print("preserve_rooms_clearReservation: zone_id={}\n", zone->id);
    clear_reservation(out, zone->id, zone);
    return true;
}

static int preserve_rooms_getState(lua_State *L) {
    color_ostream *out = Lua::GetOutput(L);
    if (!out)
        out = &Core::getInstance().getConsole();
    DEBUG(control,*out).print("preserve_rooms_getState\n");

    unordered_map<string, bool> features;
    features.emplace("track-missions", config.get_bool(CONFIG_TRACK_MISSIONS));
    features.emplace("track-roles", config.get_bool(CONFIG_TRACK_ROLES));
    Lua::Push(L, features);

    unordered_map<string, size_t> stats;
    stats.emplace("travelers", pending_reassignment.size());
    stats.emplace("reservations", reserved_zones.size());
    stats.emplace("nobles", noble_zones.size());
    Lua::Push(L, stats);

    return 2;
}

static int preserve_rooms_getDebugState(lua_State *L) {
    color_ostream *out = Lua::GetOutput(L);
    if (!out)
        out = &Core::getInstance().getConsole();
    DEBUG(control,*out).print("preserve_rooms_getDebugState\n");

    unordered_map<string, string> ret;
    ret.emplace("bedroom", serialize_zone_assignments(last_known_assignments_bedroom));
    ret.emplace("office", serialize_zone_assignments(last_known_assignments_office));
    ret.emplace("dining", serialize_zone_assignments(last_known_assignments_dining));
    ret.emplace("tomb", serialize_zone_assignments(last_known_assignments_tomb));
    ret.emplace("pending", serialize_associations(pending_reassignment));
    ret.emplace("reserved", serialize_associations(reserved_zones));
    ret.emplace("noble", serialize_noble_map(noble_zones));
    Lua::Push(L, ret);

    return 1;
}

DFHACK_PLUGIN_LUA_FUNCTIONS{
    DFHACK_LUA_FUNCTION(preserve_rooms_cycle),
    DFHACK_LUA_FUNCTION(preserve_rooms_setFeature),
    DFHACK_LUA_FUNCTION(preserve_rooms_getFeature),
    DFHACK_LUA_FUNCTION(preserve_rooms_resetFeatureState),
    DFHACK_LUA_FUNCTION(preserve_rooms_getRoleAssignment),
    DFHACK_LUA_FUNCTION(preserve_rooms_getRoleAssignmentForZone),
    DFHACK_LUA_FUNCTION(preserve_rooms_isReserved),
    DFHACK_LUA_FUNCTION(preserve_rooms_getReservationName),
    DFHACK_LUA_FUNCTION(preserve_rooms_clearReservation),
    DFHACK_LUA_END};

DFHACK_PLUGIN_LUA_COMMANDS{
    DFHACK_LUA_COMMAND(preserve_rooms_assignToRole),
    DFHACK_LUA_COMMAND(preserve_rooms_getState),
    DFHACK_LUA_COMMAND(preserve_rooms_getDebugState),
    DFHACK_LUA_END};

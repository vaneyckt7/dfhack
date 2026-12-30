// Dynamically enables and disables cooking restrictions for plants and seeds
// in order to limit the number of seeds available for each crop type

// With thanks to peterix for DFHack and Quietust for information
// http://www.bay12forums.com/smf/index.php?topic=91166.msg2605147#msg2605147

#include "Debug.h"
#include "LuaTools.h"
#include "PluginManager.h"
#include "PluginLua.h"
#include "TileTypes.h"

#include "modules/Items.h"
#include "modules/Kitchen.h"
#include "modules/Maps.h"
#include "modules/Persistence.h"
#include "modules/Units.h"
#include "modules/World.h"

#include "df/item.h"
#include "df/item_flags.h"
#include "df/items_other_id.h"
#include "df/plant_raw.h"
#include "df/world.h"

#include <unordered_map>

using namespace DFHack;
using namespace df::enums;

using std::map;
using std::string;
using std::unordered_map;
using std::vector;

DFHACK_PLUGIN("seedwatch");
DFHACK_PLUGIN_IS_ENABLED(is_enabled);

REQUIRE_GLOBAL(world);

namespace DFHack {
    // for configuration-related logging
    DBG_DECLARE(seedwatch, control, DebugCategory::LINFO);
    // for logging during the periodic scan
    DBG_DECLARE(seedwatch, cycle, DebugCategory::LINFO);
}

// abbreviations for the standard plants
static unordered_map<string, const char *> abbreviations;
static map<string, int32_t> world_plant_ids;
static const int DEFAULT_TARGET = 30;
static const int TARGET_BUFFER = 20; // seed number buffer; 20 is reasonable

static const string CONFIG_KEY = string(plugin_name) + "/config";
static const string SEED_CONFIG_KEY_PREFIX = string(plugin_name) + "/seed/";
static PersistentDataItem config;
static unordered_map<int, PersistentDataItem> watched_seeds;

enum ConfigValues {
    CONFIG_IS_ENABLED = 0,
    CONFIG_COOK_ONLY_PLANTS_ALLOWED = 1, // not set in saves from versions that banned plants that can only be cooked
};

enum SeedConfigValues {
    SEED_CONFIG_ID = 0,
    SEED_CONFIG_TARGET = 1,
    SEED_CONFIG_SEEDWATCH_BANNED_PLANT = 2, // whether seedwatch, not the player, banned cooking the plant
};

static void allow_cookery(int32_t plant_id, df::item_type item_type, df::plant_material_def material) {
    auto plant = df::plant_raw::find(plant_id);
    if (!plant)
        return;
    df::kitchen_exc_type cook_type;
    cook_type.bits.Cook = true;
    Kitchen::removeExclusion(cook_type, item_type, -1, plant->material_defs.type[material], plant->material_defs.idx[material]);
}

static PersistentDataItem & ensure_seed_config(color_ostream &out, int id) {
    if (watched_seeds.count(id))
        return watched_seeds[id];
    string keyname = SEED_CONFIG_KEY_PREFIX + int_to_string(id);
    DEBUG(control,out).print("creating new persistent key for seed type {}\n", id);
    watched_seeds.emplace(id, World::GetPersistentSiteData(keyname, true));
    watched_seeds[id].set_int(SEED_CONFIG_ID, id);
    // seedwatch has not banned anything for this entry yet, so a ban that is already there is the player's
    watched_seeds[id].set_bool(SEED_CONFIG_SEEDWATCH_BANNED_PLANT, false);
    return watched_seeds[id];
}
static void remove_seed_config(color_ostream &out, int id) {
    if (!watched_seeds.count(id))
        return;
    // the record of who banned the plant is about to be lost, so lift seedwatch's own ban now
    if (watched_seeds[id].get_bool(SEED_CONFIG_SEEDWATCH_BANNED_PLANT))
        allow_cookery(id, item_type::PLANT, plant_material_def::basic_mat);
    DEBUG(control,out).print("removing persistent key for seed type {}\n", id);
    World::DeletePersistentData(watched_seeds[id]);
    watched_seeds.erase(id);
}

// this validation removes configuration data from versions prior to 50.09-r3
// it can be removed once saves from 50.09 are no longer loadable

static bool validate_seed_config(color_ostream& out, PersistentDataItem c)
{
    int seed_id = c.get_int(SEED_CONFIG_ID);
    auto plant = df::plant_raw::find(seed_id);
    if (!plant) {
        WARN(control,out).print("discarded invalid seed id: {}\n", seed_id);
        return false;
    }
    bool valid = (!plant->flags.is_set(df::enums::plant_raw_flags::TREE));
    if (!valid) {
        DEBUG(control, out).print("invalid configuration for {} discarded\n", plant->id);
    }
    return valid;
}

static const int32_t CYCLE_TICKS = 1229;
static int32_t cycle_timestamp = 0;  // world->frame_counter at last cycle

static command_result do_command(color_ostream &out, vector<string> &parameters);
static void do_cycle(color_ostream &out, int32_t *num_enabled_seeds = NULL, int32_t *num_disabled_seeds = NULL);
static void seedwatch_setTarget(color_ostream &out, string name, int32_t num);

DFhackCExport command_result plugin_init(color_ostream &out, std::vector <PluginCommand> &commands) {
    DEBUG(control,out).print("initializing {}\n", plugin_name);

    // provide a configuration interface for the plugin
    commands.push_back(PluginCommand(
        plugin_name,
        "Automatically toggle seed cooking based on quantity available.",
        do_command));

    // fill in the abbreviations map
    abbreviations["bs"] = "SLIVER_BARB";
    abbreviations["bt"] = "TUBER_BLOATED";
    abbreviations["bw"] = "WEED_BLADE";
    abbreviations["cw"] = "GRASS_WHEAT_CAVE";
    abbreviations["dc"] = "MUSHROOM_CUP_DIMPLE";
    abbreviations["fb"] = "BERRIES_FISHER";
    abbreviations["hr"] = "ROOT_HIDE";
    abbreviations["kb"] = "BULB_KOBOLD";
    abbreviations["lg"] = "GRASS_LONGLAND";
    abbreviations["mr"] = "ROOT_MUCK";
    abbreviations["pb"] = "BERRIES_PRICKLE";
    abbreviations["ph"] = "MUSHROOM_HELMET_PLUMP";
    abbreviations["pt"] = "GRASS_TAIL_PIG";
    abbreviations["qb"] = "BUSH_QUARRY";
    abbreviations["rr"] = "REED_ROPE";
    abbreviations["rw"] = "WEED_RAT";
    abbreviations["sb"] = "BERRY_SUN";
    abbreviations["sp"] = "POD_SWEET";
    abbreviations["vh"] = "HERB_VALLEY";
    abbreviations["ws"] = "BERRIES_STRAW";
    abbreviations["wv"] = "VINE_WHIP";

    return CR_OK;
}

DFhackCExport command_result plugin_enable(color_ostream &out, bool enable) {
    if (!Core::getInstance().isMapLoaded() || !World::isFortressMode()) {
        out.printerr("Cannot enable {} without a loaded fort.\n", plugin_name);
        return CR_FAILURE;
    }

    if (enable != is_enabled) {
        is_enabled = enable;
        DEBUG(control,out).print("{} from the API; persisting\n",
                                is_enabled ? "enabled" : "disabled");
        config.set_bool(CONFIG_IS_ENABLED, is_enabled);
        if (enable)
            do_cycle(out);
    } else {
        DEBUG(control,out).print("{} from the API, but already {}; no action\n",
                                is_enabled ? "enabled" : "disabled",
                                is_enabled ? "enabled" : "disabled");
    }
    return CR_OK;
}

DFhackCExport command_result plugin_shutdown (color_ostream &out) {
    DEBUG(control,out).print("shutting down {}\n", plugin_name);

    return CR_OK;
}

DFhackCExport command_result plugin_load_world_data (color_ostream &out) {
    world_plant_ids.clear();
    for (size_t i = 0; i < world->raws.plants.all.size(); ++i) {
        auto & plant = world->raws.plants.all[i];
        if (plant->material_defs.type[plant_material_def::seed] != -1 &&
            !plant->flags.is_set(df::enums::plant_raw_flags::TREE))
            world_plant_ids[plant->id] = i;
    }
    return CR_OK;
}

DFhackCExport command_result plugin_load_site_data (color_ostream &out) {
    cycle_timestamp = 0;

    watched_seeds.clear();
    vector<PersistentDataItem> seed_configs;
    World::GetPersistentSiteData(&seed_configs, SEED_CONFIG_KEY_PREFIX, true);
    const size_t num_seed_configs = seed_configs.size();
    for (size_t idx = 0; idx < num_seed_configs; ++idx) {
        auto& c = seed_configs[idx];
        if (validate_seed_config(out, c))
            watched_seeds.emplace(c.get_int(SEED_CONFIG_ID), c);
    }

    config = World::GetPersistentSiteData(CONFIG_KEY);

    if (!config.isValid()) {
        DEBUG(control,out).print("no config found in this save; initializing\n");
        config = World::AddPersistentSiteData(CONFIG_KEY);
        config.set_bool(CONFIG_IS_ENABLED, is_enabled);
        seedwatch_setTarget(out, "all", DEFAULT_TARGET);
    } else if (config.get_bool(CONFIG_IS_ENABLED) && !config.get_bool(CONFIG_COOK_ONLY_PLANTS_ALLOWED)) {
        // if seedwatch is off, it may never have run here (DF itself bans all seeds in a new fort), so keep the plant bans
        df::kitchen_exc_type cook_type;
        cook_type.bits.Cook = true;
        for (auto &entry : watched_seeds) {
            // seedwatch always banned the seeds too, so if only the plant is banned, the player did it
            if (Kitchen::canPlantLeaveSeeds(entry.first) || Kitchen::isSeedCookeryAllowed(entry.first))
                continue;
            auto &defs = world->raws.plants.all[entry.first]->material_defs;
            Kitchen::removeExclusion(cook_type, item_type::PLANT, -1,
                defs.type[plant_material_def::basic_mat], defs.idx[plant_material_def::basic_mat]);
        }
    }
    config.set_bool(CONFIG_COOK_ONLY_PLANTS_ALLOWED, true);

    is_enabled = config.get_bool(CONFIG_IS_ENABLED);
    DEBUG(control,out).print("loading persisted enabled state: {}\n",
                            is_enabled ? "true" : "false");

    // Older saves have no record (-1) of who banned a plant. If seedwatch is off, it may never have run in this fort, so
    // keep the plant bans. If it is on, assume it set the ban, unless the seeds are allowed: it never bans only the plant.
    for (auto &[id, seed_config] : watched_seeds) {
        if (seed_config.get_int(SEED_CONFIG_SEEDWATCH_BANNED_PLANT) == -1)
            seed_config.set_bool(SEED_CONFIG_SEEDWATCH_BANNED_PLANT,
                is_enabled && !Kitchen::isPlantCookeryAllowed(id) && !Kitchen::isSeedCookeryAllowed(id));
    }
    return CR_OK;
}

DFhackCExport command_result plugin_onstatechange(color_ostream &out, state_change_event event) {
    if (event == DFHack::SC_WORLD_UNLOADED) {
        if (is_enabled) {
            DEBUG(control,out).print("world unloaded; disabling {}\n",
                                    plugin_name);
            is_enabled = false;
        }
    }
    return CR_OK;
}

DFhackCExport command_result plugin_onupdate(color_ostream &out) {
    if (world->frame_counter - cycle_timestamp >= CYCLE_TICKS) {
        int32_t num_enabled_seeds, num_disabled_seeds;
        do_cycle(out, &num_enabled_seeds, &num_disabled_seeds);
        if (0 < num_enabled_seeds)
            out.print("{}: enabled {} seed types for cooking\n",
                    plugin_name, num_enabled_seeds);
        if (0 < num_disabled_seeds)
            out.print("{}: protected {} seed types from cooking\n",
                    plugin_name, num_disabled_seeds);
    }
    return CR_OK;
}

static command_result do_command(color_ostream &out, vector<string> &parameters) {
    if (!Core::getInstance().isMapLoaded() || !World::isFortressMode()) {
        out.printerr("Cannot run {} without a loaded fort.\n", plugin_name);
        return CR_FAILURE;
    }

    bool show_help = false;
    if (!Lua::CallLuaModuleFunction(out, "plugins.seedwatch", "parse_commandline", parameters,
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

struct BadFlags {
    uint32_t whole;

    BadFlags() {
        df::item_flags flags;
        #define F(x) flags.bits.x = true;
        F(dump); F(forbid); F(garbage_collect);
        F(hostile); F(on_fire); F(rotten); F(trader);
        F(in_building); F(construction); F(artifact);
        F(in_job); F(owned); F(removed);
        F(encased); F(spider_web);
        #undef F
        whole = flags.whole;
    }
};

static bool is_accessible_item(df::item *item, const vector<df::unit *> &citizens) {
    const df::coord pos = Items::getPosition(item);
    for (auto &unit : citizens) {
        if (Maps::canWalkBetween(Units::getPosition(unit), pos))
            return true;
    }
    return false;
}

static void scan_seeds(color_ostream &out, unordered_map<int32_t, int32_t> *accessible_counts,
        unordered_map<int32_t, int32_t> *inaccessible_counts = NULL) {
    static const BadFlags bad_flags;

    vector<df::unit *> citizens;
    Units::getCitizens(citizens, true);

    for (auto &item : world->items.other[items_other_id::SEEDS]) {
        MaterialInfo mat(item);
        if (mat.plant->index < 0 || !mat.isPlant())
            continue;
        auto plant = df::plant_raw::find(mat.plant->index);
        if (!plant || plant->flags.is_set(df::enums::plant_raw_flags::TREE))
            continue;
        if ((bad_flags.whole & item->flags.whole) || !is_accessible_item(item, citizens)) {
            if (inaccessible_counts)
                ++(*inaccessible_counts)[mat.plant->index];
        } else {
            if (accessible_counts)
                ++(*accessible_counts)[mat.plant->index];
        }
    }
}

static void do_cycle(color_ostream &out, int32_t *num_enabled_seed_types, int32_t *num_disabled_seed_types) {
    DEBUG(cycle,out).print("running {} cycle\n", plugin_name);

    // mark that we have recently run
    cycle_timestamp = world->frame_counter;

    if (num_enabled_seed_types)
        *num_enabled_seed_types = 0;
    if (num_disabled_seed_types)
        *num_disabled_seed_types = 0;

    unordered_map<int32_t, int32_t> accessible_counts;
    scan_seeds(out, &accessible_counts);

    for (auto &entry : watched_seeds) {
        int32_t id = entry.first;
        if (id < 0 || (size_t)id >= world->raws.plants.all.size())
            continue;
        int32_t target = entry.second.get_int(SEED_CONFIG_TARGET);
        // leave the plant's own cooking setting alone if banning it would not save any seeds
        bool manage_plant = Kitchen::canPlantLeaveSeeds(id);
        const bool plant_allowed = Kitchen::isPlantCookeryAllowed(id);
        const bool seed_allowed = Kitchen::isSeedCookeryAllowed(id);

        // if the player allowed the plant since the last cycle, a later ban is the player's
        bool seedwatch_banned_plant = manage_plant && !plant_allowed && entry.second.get_bool(SEED_CONFIG_SEEDWATCH_BANNED_PLANT);

        if (accessible_counts[id] <= target && ((manage_plant && plant_allowed) || seed_allowed)) {
            DEBUG(cycle,out).print("disabling seed mat: {}\n", id);
            if (num_disabled_seed_types)
                ++*num_disabled_seed_types;
            Kitchen::denyPlantSeedCookery(id);
            seedwatch_banned_plant |= plant_allowed;
        } else if (target + TARGET_BUFFER < accessible_counts[id] &&
                (seedwatch_banned_plant || !seed_allowed)) {
            DEBUG(cycle,out).print("enabling seed mat: {}\n", id);
            if (num_enabled_seed_types)
                ++*num_enabled_seed_types;
            allow_cookery(id, item_type::SEEDS, plant_material_def::seed);
            if (seedwatch_banned_plant)
                allow_cookery(id, item_type::PLANT, plant_material_def::basic_mat);
            seedwatch_banned_plant = false;
        }
        entry.second.set_bool(SEED_CONFIG_SEEDWATCH_BANNED_PLANT, seedwatch_banned_plant);
    }
}

/////////////////////////////////////////////////////
// Lua API
// core will already be suspended when coming in through here
//

static void set_target(color_ostream &out, int32_t id, int32_t target) {
    if (target == 0)
        remove_seed_config(out, id);
    else {
        if (id < 0 || (size_t)id >= world->raws.plants.all.size()) {
            WARN(control,out).print(
                    "cannot set target for unknown plant id: {}\n", id);
            return;
        }
        PersistentDataItem &c = ensure_seed_config(out, id);
        c.set_int(SEED_CONFIG_TARGET, target);
    }
}

// searches abbreviations, returns expansion if so, returns original if not
static string searchAbbreviations(string in) {
    if(abbreviations.count(in) > 0)
        return abbreviations[in];
    return in;
};

static void seedwatch_setTarget(color_ostream &out, string name, int32_t num) {
    DEBUG(control,out).print("entering seedwatch_setTarget\n");

    if (num < 0) {
        out.printerr("target must be at least 0\n");
        return;
    }

    if (name == "all") {
        for (auto &entry : world_plant_ids) {
            set_target(out, entry.second, num);
        }
        return;
    }

    string token = searchAbbreviations(name);
    if (!world_plant_ids.count(token)) {
        token = toUpper_cp437(token);
        if (!world_plant_ids.count(token)) {
            out.printerr("{} has not been found as a material.\n", token);
            return;
        }
    }

    set_target(out, world_plant_ids[token], num);
}

static int seedwatch_getData(lua_State *L) {
    color_ostream *out = Lua::GetOutput(L);
    if (!out)
        out = &Core::getInstance().getConsole();
    DEBUG(control,*out).print("entering seedwatch_getData\n");
    unordered_map<int32_t, int32_t> watch_map, accessible_counts;
    scan_seeds(*out, &accessible_counts);
    for (auto &entry : watched_seeds) {
        watch_map.emplace(entry.first, entry.second.get_int(SEED_CONFIG_TARGET));
    }
    Lua::Push(L, watch_map);
    Lua::Push(L, accessible_counts);
    return 2;
}

DFHACK_PLUGIN_LUA_FUNCTIONS {
    DFHACK_LUA_FUNCTION(seedwatch_setTarget),
    DFHACK_LUA_END
};

DFHACK_PLUGIN_LUA_COMMANDS {
    DFHACK_LUA_COMMAND(seedwatch_getData),
    DFHACK_LUA_END
};

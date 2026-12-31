#include "PluginManager.h"

#include "modules/Buildings.h"
#include "modules/Maps.h"
#include "modules/Materials.h"

#include "df/block_square_event.h"
#include "df/block_square_event_item_spatterst.h"
#include "df/block_square_event_material_spatterst.h"
#include "df/building.h"
#include "df/builtin_mats.h"
#include "df/item_actual.h"
#include "df/map_block.h"
#include "df/material.h"
#include "df/plant.h"
#include "df/plant_growth.h"
#include "df/plant_raw.h"
#include "df/plant_spatter.h"
#include "df/spatter.h"
#include "df/unit.h"
#include "df/unit_spatter.h"
#include "df/world.h"

using std::vector;
using std::string;
using namespace DFHack;
using namespace df::enums;

DFHACK_PLUGIN("cleaners");
REQUIRE_GLOBAL(world);
REQUIRE_GLOBAL(cursor);

// returns whether there was mud to remove
static bool clean_mud_safely(df::block_square_event_material_spatterst *spatter,
    const df::coord &block_pos, const df::coord &offset)
{
    auto &amount = spatter->amount[offset.x][offset.y];
    if (!amount)
        return false;
    df::coord pos = block_pos + offset;
    auto bld = Buildings::findAtTile(pos);
    if (bld && bld->getType() == building_type::FarmPlot)
        return false;
    amount = 0;
    return true;
}

static bool is_blood(df::block_square_event_material_spatterst *spatter)
{
    MaterialInfo mat(spatter);
    return mat.isValid() && mat.material->flags.is_set(material_flags::BLOOD_MAP_DESCRIPTOR);
}

static bool is_leaves(df::block_square_event_item_spatterst *spatter)
{
    if (spatter->item_type != item_type::PLANT_GROWTH)
        return false;
    // flowers and fruit are plant growths too; the subtype is the index of the growth in the plant raws
    MaterialInfo mat(spatter->mattype, spatter->matindex);
    auto growth = mat.plant ? vector_get(mat.plant->growths, spatter->item_subtype) : NULL;
    return growth && growth->id == "LEAVES";
}

command_result cleanmap (color_ostream &out, bool only, bool snow, bool mud, bool item_spatter, bool leaves, bool blood)
{
    // Invoked from clean(), already suspended
    int num_blocks = 0;
    for (auto block : world->map.map_blocks)
    {
        bool cleaned = false;
        // arrow debris has no option of its own, so "only" keeps it
        for(int x = 0; !only && x < 16; x++)
        {
            for(int y = 0; y < 16; y++)
            {
                block->occupancy[x][y].bits.arrow_color = 0;
                block->occupancy[x][y].bits.arrow_variant = 0;
            }
        }
        for (size_t j = 0; j < block->block_events.size(); j++)
        {
            df::block_square_event *evt = block->block_events[j];
            if (evt->getType() == block_square_event_type::material_spatter)
            {
                // type verified - recast to subclass
                df::block_square_event_material_spatterst *spatter = (df::block_square_event_material_spatterst *)evt;

                if (spatter->mat_type == builtin_mats::WATER
                    && spatter->mat_state == (short)matter_state::Powder)
                {
                    if (!snow)
                        continue;
                }
                else if (spatter->mat_type == builtin_mats::MUD
                    && spatter->mat_state == (short)matter_state::Solid)
                {
                    // save the farm plots
                    if (mud)
                        for (size_t x = 0; x < 16; ++x)
                            for (size_t y = 0; y < 16; ++y)
                                cleaned |= clean_mud_safely(spatter, block->map_pos, df::coord(x, y, 0));
                    continue;
                }
                else if (only && !(blood && is_blood(spatter)))
                    continue;
            }
            else if (evt->getType() == block_square_event_type::item_spatter)
            {
                if (!item_spatter && !(leaves && is_leaves((df::block_square_event_item_spatterst *)evt)))
                    continue;
            }
            else
                continue;

            delete evt;
            block->block_events.erase(block->block_events.begin() + j);
            j--;
            cleaned = true;
        }
        num_blocks += cleaned;
    }

    if(num_blocks)
        out.print("Cleaned {} of {} map blocks.\n", num_blocks, world->map.map_blocks.size());
    return CR_OK;
}

command_result cleanitems (color_ostream &out)
{
    // Invoked from clean(), already suspended
    int cleaned_items = 0, cleaned_total = 0;
    for (auto i : world->items.other.IN_PLAY) {
        // currently, all item classes extend item_actual, so this should be safe
        df::item_actual *item = virtual_cast<df::item_actual>(i);
        if (item && item->contaminants && item->contaminants->size())
        {
            std::vector<df::spatter*> saved;
            for (size_t j = 0; j < item->contaminants->size(); j++)
            {
                auto obj = (*item->contaminants)[j];
                if (obj->flags.whole & 0x8000) // DFHack-generated contaminant
                    saved.push_back(obj);
                else
                    delete obj;
            }
            cleaned_items++;
            cleaned_total += item->contaminants->size() - saved.size();
            item->contaminants->swap(saved);
        }
    }
    if (cleaned_total)
        out.print("Removed {} contaminants from {} items.\n", cleaned_total, cleaned_items);
    return CR_OK;
}

command_result cleanunits (color_ostream &out)
{
    // Invoked from clean(), already suspended
    int cleaned_units = 0, cleaned_total = 0;
    for (auto unit : world->units.active)
    {
        if (unit->body.spatters.size())
        {
            for (size_t j = 0; j < unit->body.spatters.size(); j++)
                delete unit->body.spatters[j];
            cleaned_units++;
            cleaned_total += unit->body.spatters.size();
            unit->body.spatters.clear();
        }
    }
    if (cleaned_total)
        out.print("Removed {} contaminants from {} creatures.\n", cleaned_total, cleaned_units);
    return CR_OK;
}

command_result cleanplants (color_ostream &out)
{
    // Invoked from clean(), already suspended
    int cleaned_plants = 0, cleaned_total = 0;
    for (auto plant : world->plants.all)
    {
        if (plant->contaminants.size())
        {
            for (size_t j = 0; j < plant->contaminants.size(); j++)
                delete plant->contaminants[j];
            cleaned_plants++;
            cleaned_total += plant->contaminants.size();
            plant->contaminants.clear();
        }
    }
    if (cleaned_total)
        out.print("Removed {} contaminants from {} plants.\n", cleaned_total, cleaned_plants);
    return CR_OK;
}

command_result spotclean (color_ostream &out, vector <string> & parameters)
{
    if (cursor->x < 0)
    {
        out.printerr("The cursor is not active.\n");
        return CR_WRONG_USAGE;
    }
    if (!Maps::IsValid())
    {
        out.printerr("Map is not available.\n");
        return CR_FAILURE;
    }
    df::map_block *block = Maps::getTileBlock(cursor->x, cursor->y, cursor->z);
    if (block == NULL)
    {
        out.printerr("Invalid map block selected!\n");
        return CR_FAILURE;
    }

    for (auto evt : block->block_events)
    {
        if (evt->getType() != block_square_event_type::material_spatter)
            continue;
        // type verified - recast to subclass
        df::block_square_event_material_spatterst *spatter = (df::block_square_event_material_spatterst *)evt;
        clean_mud_safely(spatter, block->map_pos, df::coord(cursor->x % 16, cursor->y % 16, 0));
    }
    return CR_OK;
}

command_result clean (color_ostream &out, vector <string> & parameters)
{
    bool map = false;
    bool only = false;
    bool snow = false;
    bool mud = false;
    bool item_spatter = false;
    bool leaves = false;
    bool blood = false;
    bool units = false;
    bool items = false;
    bool plants = false;
    for(size_t i = 0; i < parameters.size();i++)
    {
        if(parameters[i] == "map")
            map = true;
        else if(parameters[i] == "units")
            units = true;
        else if(parameters[i] == "items")
            items = true;
        else if(parameters[i] == "plants")
            plants = true;
        else if(parameters[i] == "all")
        {
            map = true;
            items = true;
            units = true;
            plants = true;
        }
        else if(parameters[i] == "snow")
            snow = true;
        else if(parameters[i] == "mud")
            mud = true;
        else if(parameters[i] == "item")
            item_spatter = true;
        else if(parameters[i] == "leaves")
            leaves = true;
        else if(parameters[i] == "blood")
            blood = true;
        else if(parameters[i] == "only")
            only = true;
        else
            return CR_WRONG_USAGE;
    }
    if(!map && !units && !items && !plants)
        return CR_WRONG_USAGE;
    // refuse combinations that would remove more than what was named
    if(only && (units || items || plants || !(snow || mud || item_spatter || leaves || blood)))
        return CR_WRONG_USAGE;
    if(blood && !only)
        return CR_WRONG_USAGE;

    if(map)
        cleanmap(out,only,snow,mud,item_spatter,leaves,blood);
    if(units)
        cleanunits(out);
    if(items)
        cleanitems(out);
    if(plants)
        cleanplants(out);
    return CR_OK;
}

DFhackCExport command_result plugin_init ( color_ostream &out, std::vector <PluginCommand> &commands)
{
    commands.push_back(PluginCommand(
        "clean",
        "Remove contaminants from tiles, items, and creatures.",
        clean));
    commands.push_back(PluginCommand(
        "spotclean",
        "Clean the map tile under the cursor.",
        spotclean,Gui::cursor_hotkey));
    return CR_OK;
}

DFhackCExport command_result plugin_shutdown ( color_ostream &out )
{
    return CR_OK;
}

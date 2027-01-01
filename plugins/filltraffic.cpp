// Wide-area traffic designation utility.
// Flood-fill from cursor or fill entire map.

#include <stack>
#include <ctype.h>      //For toupper().
#include <algorithm>    //for min().
#include <map>
#include <vector>
#include "Console.h"
#include "Export.h"
#include "PluginManager.h"
#include "modules/Maps.h"
#include "modules/MapCache.h"
#include "modules/Gui.h"

#include "df/map_block.h"
#include "df/world.h"

using std::stack;
using MapExtras::MapCache;
using namespace DFHack;
using namespace df::enums;

//Function pointer type for whole-map tile checks.
typedef void (*checkTile)(DFCoord, MapExtras::MapCache &);

//Forward Declarations for Commands
command_result filltraffic(color_ostream &out, std::vector<std::string> & params);
command_result alltraffic(color_ostream &out, std::vector<std::string> & params);
command_result restrictLiquid(color_ostream &out, std::vector<std::string> & params);
command_result restrictIce(color_ostream &out, std::vector<std::string> & params);

//Forward Declarations for Utility Functions
command_result setAllMatching(color_ostream &out, checkTile checkProc);

void restrictLiquidProc(DFCoord coord, MapExtras::MapCache &map);
void restrictIceProc(DFCoord coord, MapExtras::MapCache &map);

DFHACK_PLUGIN("filltraffic");
REQUIRE_GLOBAL(world);

//Writes to the map directly: MapCache::WriteAll() removes the designation jobs on every tile set through the cache.
static void setTraffic(DFCoord coord, df::tile_traffic traffic)
{
    if (auto des = Maps::getTileDesignation(coord))
        des->bits.traffic = traffic;
}

DFhackCExport command_result plugin_init ( color_ostream &out, std::vector <PluginCommand> &commands)
{
    commands.push_back(PluginCommand(
        "filltraffic",
        "Flood-fill selected traffic designation from cursor.",
        filltraffic, Gui::cursor_hotkey));
    commands.push_back(PluginCommand(
        "alltraffic",
        "Set traffic designation for the entire map.",
        alltraffic));
    commands.push_back(PluginCommand(
        "restrictliquids",
        "Restrict traffic on every visible square with liquid.",
        restrictLiquid));
    commands.push_back(PluginCommand(
        "restrictice",
        "Restrict traffic on squares above visible ice.",
        restrictIce));
    return CR_OK;
}

DFhackCExport command_result plugin_shutdown ( color_ostream &out )
{
    return CR_OK;
}

command_result filltraffic(color_ostream &out, std::vector<std::string> & params)
{
    //Maximum map size.
    uint32_t x_max,y_max,z_max;
    //Source and target traffic types.
    df::tile_traffic source = tile_traffic::Normal;
    df::tile_traffic target = tile_traffic::Normal;
    //Option flags
    bool updown        = false;
    bool checkpit      = true;
    bool checkbuilding = true;

    //Loop through parameters
    for(size_t i = 0; i < params.size();i++)
    {
        if (params[i] == "help" || params[i] == "?" || params[i].size() != 1)
            return CR_WRONG_USAGE;

        switch (toupper(params[i][0]))
        {
        case 'H':
            target = tile_traffic::High; break;
        case 'N':
            target = tile_traffic::Normal; break;
        case 'L':
            target = tile_traffic::Low; break;
        case 'R':
            target = tile_traffic::Restricted; break;
        case 'X':
            updown = true; break;
        case 'B':
            checkbuilding = false; break;
        case 'P':
            checkpit = false; break;
        default:
            return CR_WRONG_USAGE;
        }
    }

    if (!Maps::IsValid())
    {
        out.printerr("Map is not available!\n");
        return CR_FAILURE;
    }

    int32_t cx, cy, cz;
    Maps::getSize(x_max,y_max,z_max);
    uint32_t tx_max = x_max * 16;
    uint32_t ty_max = y_max * 16;
    Gui::getCursorCoords(cx,cy,cz);
    while(cx == -30000)
    {
        out.printerr("Cursor is not active.\n");
        return CR_FAILURE;
    }

    DFCoord xy ((uint32_t)cx,(uint32_t)cy,cz);
    auto block = Maps::getTileBlock(xy);
    if (!block)
    {
        out.printerr("There is no map data at the cursor.\n");
        return CR_FAILURE;
    }

    df::tiletype tt = index_tile(block->tiletype, xy);

    source = (df::tile_traffic)index_tile(block->designation, xy).bits.traffic;
    if(source == target)
    {
        out.printerr("This tile is already set to the target traffic type.\n");
        return CR_FAILURE;
    }

    if(isWallTerrain(tt))
    {
        out.printerr("This tile is a wall. Please select a passable tile.\n");
        return CR_FAILURE;
    }

    if(checkpit && isOpenTerrain(tt))
    {
        out.printerr("This tile is a hole. Please select a passable tile.\n");
        return CR_FAILURE;
    }

    if(checkbuilding && index_tile(block->occupancy, xy).bits.building)
    {
        out.printerr("This tile contains a building. Please select an empty tile.\n");
        return CR_FAILURE;
    }

    out.print("{}/{}/{}  ... FILLING!\n", cx,cy,cz);

    //Naive four-way or six-way flood fill with possible tiles on a stack.
    stack <DFCoord> flood;
    flood.push(xy);

    while(!flood.empty())
    {
        xy = flood.top();
        flood.pop();

        block = Maps::getTileBlock(xy);
        if (!block) continue;

        auto &des = index_tile(block->designation, xy);
        if (des.bits.traffic != source) continue;

        tt = index_tile(block->tiletype, xy);

        if(isWallTerrain(tt)) continue;
        if(checkpit && isOpenTerrain(tt)) continue;
        if(checkbuilding && index_tile(block->occupancy, xy).bits.building) continue;

        //This tile is ready.  Set its traffic level and add surrounding tiles.
        des.bits.traffic = target;

        if (xy.x > 0)
        {
            flood.push(DFCoord(xy.x - 1, xy.y, xy.z));
        }
        if (xy.x < int32_t(tx_max) - 1)
        {
            flood.push(DFCoord(xy.x + 1, xy.y, xy.z));
        }
        if (xy.y > 0)
        {
            flood.push(DFCoord(xy.x, xy.y - 1, xy.z));
        }
        if (xy.y < int32_t(ty_max) - 1)
        {
            flood.push(DFCoord(xy.x, xy.y + 1, xy.z));
        }

        if (updown)
        {
            if (xy.z > 0 && LowPassable(tt))
            {
                flood.push(DFCoord(xy.x, xy.y, xy.z - 1));
            }
            if (xy.z < int32_t(z_max) && HighPassable(tt))
            {
                flood.push(DFCoord(xy.x, xy.y, xy.z + 1));
            }
        }
    }

    return CR_OK;
}

command_result alltraffic(color_ostream &out, std::vector<std::string> & params)
{
    df::tile_traffic traffic = tile_traffic::Normal;

    //Loop through parameters
    for(size_t i = 0; i < params.size();i++)
    {
        if (params[i] == "help" || params[i] == "?" || params[i].size() != 1)
            return CR_WRONG_USAGE;

        switch (toupper(params[i][0]))
        {
        case 'H':
            traffic = tile_traffic::High; break;
        case 'N':
            traffic = tile_traffic::Normal; break;
        case 'L':
            traffic = tile_traffic::Low; break;
        case 'R':
            traffic = tile_traffic::Restricted; break;
        default:
            return CR_WRONG_USAGE;
        }
    }

    if (!Maps::IsValid())
    {
        out.printerr("Map is not available!\n");
        return CR_FAILURE;
    }

    out.print("Setting traffic...\n");

    for (auto block : world->map.map_blocks)
        for (auto &column : block->designation)
            for (auto &des : column)
                des.bits.traffic = traffic;

    out.print("Complete!\n");
    return CR_OK;
}

command_result restrictLiquid(color_ostream &out, std::vector<std::string> & params)
{
  return setAllMatching(out, restrictLiquidProc);
}

command_result restrictIce(color_ostream &out, std::vector<std::string> & params)
{
    return setAllMatching(out, restrictIceProc);
}

//Helper function for writing new functions that check every tile on the map.
command_result setAllMatching(color_ostream &out, checkTile checkProc)
{
    if (!Maps::IsValid())
    {
        out.printerr("Map is not available!\n");
        return CR_FAILURE;
    }

    //Maximum map size.
    uint32_t x_max,y_max,z_max;
    Maps::getSize(x_max,y_max,z_max);
    uint32_t tx_max = x_max * 16;
    uint32_t ty_max = y_max * 16;

    MapExtras::MapCache MCache;

    out.print("Setting traffic...\n");

    //Loop through every single tile, one z-level at a time: map blocks are 16x16 tiles on one level.
    for(uint32_t z = 0; z < z_max; z++)
    {
        for(uint32_t x = 0; x < tx_max; x++)
        {
            for(uint32_t y = 0; y < ty_max; y++)
            {
                checkProc(DFCoord(x, y, z), MCache);
            }
        }
    }

    out.print("Complete!\n");
    return CR_OK;
}

//Restrict traffic if tile is visible and liquid is present.
void restrictLiquidProc(DFCoord coord, MapExtras::MapCache &map)
{
    auto des = Maps::getTileDesignation(coord);
    if (des && (des->bits.hidden == 0) && (des->bits.flow_size != 0))
        des->bits.traffic = tile_traffic::Restricted;
}

//Restrict traffice if tile is above visible ice wall.
void restrictIceProc(DFCoord coord, MapExtras::MapCache &map)
{
    //There is no ice below the bottom of the map.
    if (coord.z == 0)
        return;

    DFCoord tile_below = DFCoord(coord.x, coord.y, coord.z - 1);
    auto tt = Maps::getTileType(tile_below);
    auto des = Maps::getTileDesignation(tile_below);
    if (tt && des && (des->bits.hidden == 0) && (tileMaterial(*tt) == tiletype_material::FROZEN_LIQUID))
        setTraffic(coord, tile_traffic::Restricted);
}

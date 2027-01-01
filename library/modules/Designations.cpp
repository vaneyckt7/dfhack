#include "DataDefs.h"
#include "Error.h"
#include "TileTypes.h"

#include "modules/Designations.h"
#include "modules/Job.h"
#include "modules/Maps.h"

#include "df/job.h"
#include "df/map_block.h"
#include "df/plant.h"
#include "df/plant_tree_info.h"
#include "df/plant_tree_tile.h"
#include "df/tile_dig_designation.h"
#include "df/world.h"

#include <algorithm>
#include <vector>

using namespace DFHack;
using namespace df::enums;

using df::global::world;

static df::map_block *getPlantBlock(const df::plant *plant)
{
    if (!world)
        return nullptr;
    return Maps::getTileBlock(Designations::getPlantDesignationTile(plant));
}

df::coord Designations::getPlantDesignationTile(const df::plant *plant)
{
    CHECK_NULL_POINTER(plant);

    if (!plant->tree_info)
        return plant->pos;

    if (!plant->tree_info->body || !plant->tree_info->body[0])
        return df::coord(); // tree data is corrupt

    int dimx = plant->tree_info->dim_x;
    int dimy = plant->tree_info->dim_y;
    int cx = dimx / 2;
    int cy = dimy / 2;

    // Find the southeast trunk tile
    int x = cx;
    int y = cy;

    while (x + 1 < dimx && y + 1 < dimy)
    {
        if (plant->tree_info->body[0][(y * dimx) + (x + 1)].bits.trunk)
            ++x;
        else if (plant->tree_info->body[0][((y + 1) * dimx) + x].bits.trunk)
            ++y;
        else
            break;
    }

    return df::coord(plant->pos.x - cx + x, plant->pos.y - cy + y, plant->pos.z);
}

// The tiles of this plant that DF's own tool can mark. For a tree that is every trunk tile on every level, except a sloping
// trunk. Where trees grow into each other, the trunk tile can also belong to the other tree: see isPlantTile.
static std::vector<df::coord> getMarkableTiles(const df::plant *plant)
{
    if (!plant->tree_info)
        return {plant->pos};

    std::vector<df::coord> tiles;
    int dimx = plant->tree_info->dim_x;
    int dimy = plant->tree_info->dim_y;
    for (int z = 0; z < plant->tree_info->body_height; ++z)
    {
        if (!plant->tree_info->body || !plant->tree_info->body[z])
            continue; // tree data is corrupt

        for (int i = 0; i < dimx * dimy; ++i)
        {
            // not bits.trunk: on a shared tile, the tree that DF fells can have only a branch or leaves there
            if (!(plant->tree_info->body[z][i].whole & ~df::plant_tree_tile::mask_blocked))
                continue;

            df::coord pos(plant->pos.x - dimx / 2 + i % dimx, plant->pos.y - dimy / 2 + i / dimx, plant->pos.z + z);
            auto *tt = Maps::getTileType(pos);
            if (tt && tileMaterial(*tt) == tiletype_material::TREE &&
                (tileShape(*tt) == tiletype_shape::WALL || tileShape(*tt) == tiletype_shape::TRUNK_BRANCH))
            {
                tiles.push_back(pos);
            }
        }
    }
    return tiles;
}

// When trees share a tile, DF fells the one that getPlantAtTile returns
static bool isPlantTile(const df::plant *plant, const df::coord &pos)
{
    return !plant->tree_info || Maps::getPlantAtTile(pos) == plant;
}

static bool isMarkedTile(const df::plant *plant, const df::coord &pos)
{
    auto *des = Maps::getTileDesignation(pos);
    return des && des->bits.dig == tile_dig_designation::Default && isPlantTile(plant, pos);
}

static bool isPlantJob(const df::job *job, const df::plant *plant, const std::vector<df::coord> &tiles)
{
    return job && (job->job_type == job_type::FellTree || job->job_type == job_type::GatherPlants) &&
        std::find(tiles.begin(), tiles.end(), job->pos) != tiles.end() && isPlantTile(plant, job->pos);
}

bool Designations::isPlantMarked(const df::plant *plant)
{
    CHECK_NULL_POINTER(plant);

    auto tiles = getMarkableTiles(plant);
    for (auto &pos : tiles)
    {
        if (isMarkedTile(plant, pos))
            return true;
    }

    for (auto *link = world->jobs.list.next; link; link = link->next)
    {
        if (isPlantJob(link->item, plant, tiles))
            return true;
    }
    return false;
}

bool Designations::canMarkPlant(const df::plant *plant)
{
    CHECK_NULL_POINTER(plant);

    if (!getPlantBlock(plant))
        return false;

    return !isPlantMarked(plant);
}

bool Designations::markPlant(const df::plant *plant)
{
    CHECK_NULL_POINTER(plant);

    if (canMarkPlant(plant))
    {
        df::coord des_pos = getPlantDesignationTile(plant);
        df::map_block *block = Maps::getTileBlock(des_pos);
        block->designation[des_pos.x % 16][des_pos.y % 16].bits.dig = tile_dig_designation::Default;
        block->flags.bits.designated = true;
        return true;
    }
    else
    {
        return false;
    }
}

bool Designations::canUnmarkPlant(const df::plant *plant)
{
    return isPlantMarked(plant);
}

bool Designations::unmarkPlant(const df::plant *plant)
{
    CHECK_NULL_POINTER(plant);

    if (canUnmarkPlant(plant))
    {
        auto tiles = getMarkableTiles(plant);
        for (auto &pos : tiles)
        {
            if (isMarkedTile(plant, pos))
            {
                df::map_block *block = Maps::getTileBlock(pos);
                block->designation[pos.x % 16][pos.y % 16].bits.dig = tile_dig_designation::No;
                block->flags.bits.designated = true;
            }
        }

        auto *link = world->jobs.list.next;
        while (link)
        {
            auto *next = link->next;
            if (isPlantJob(link->item, plant, tiles))
                Job::removeJob(link->item);
            link = next;
        }

        return true;
    }
    else
    {
        return false;
    }
}

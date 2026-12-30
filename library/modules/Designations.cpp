#include "DataDefs.h"
#include "Error.h"

#include "modules/Designations.h"
#include "modules/Job.h"
#include "modules/Maps.h"

#include "df/block_square_event_designation_priorityst.h"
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

// A player can mark any trunk tile of a thick tree, not only the one from getPlantDesignationTile
static std::vector<df::coord> getMarkableTiles(const df::plant *plant)
{
    if (!plant->tree_info)
        return {plant->pos};

    std::vector<df::coord> tiles;
    int dimx = plant->tree_info->dim_x;
    int dimy = plant->tree_info->dim_y;
    for (int y = 0; y < dimy; ++y)
        for (int x = 0; x < dimx; ++x)
            if (plant->tree_info->body[0][(y * dimx) + x].bits.trunk)
                tiles.emplace_back(plant->pos.x - dimx / 2 + x, plant->pos.y - dimy / 2 + y, plant->pos.z);
    return tiles;
}

static bool isPlantJob(const df::job *job, const std::vector<df::coord> &tiles)
{
    return job && (job->job_type == job_type::FellTree || job->job_type == job_type::GatherPlants) &&
        std::find(tiles.begin(), tiles.end(), job->pos) != tiles.end();
}

bool Designations::isPlantMarked(const df::plant *plant)
{
    CHECK_NULL_POINTER(plant);

    auto tiles = getMarkableTiles(plant);
    for (auto &pos : tiles)
    {
        auto *des = Maps::getTileDesignation(pos);
        if (des && des->bits.dig == tile_dig_designation::Default)
            return true;
    }

    for (auto *link = world->jobs.list.next; link; link = link->next)
    {
        if (isPlantJob(link->item, tiles))
            return true;
    }
    return false;
}

int Designations::getPlantPriority(const df::plant *plant)
{
    if (!isPlantMarked(plant))
        return 0;

    df::coord des_pos = getPlantDesignationTile(plant);
    auto *event = Maps::getPriorityEvent(Maps::getTileBlock(des_pos));
    return event ? event->priority[des_pos.x % 16][des_pos.y % 16] / 1000 : 0;
}

bool Designations::canMarkPlant(const df::plant *plant)
{
    CHECK_NULL_POINTER(plant);

    if (!getPlantBlock(plant))
        return false;

    return !isPlantMarked(plant);
}

bool Designations::markPlant(const df::plant *plant, int priority)
{
    CHECK_NULL_POINTER(plant);
    CHECK_INVALID_ARGUMENT(priority >= 1 && priority <= 7);

    if (canMarkPlant(plant))
    {
        df::coord des_pos = getPlantDesignationTile(plant);
        df::map_block *block = Maps::getTileBlock(des_pos);
        block->designation[des_pos.x % 16][des_pos.y % 16].bits.dig = tile_dig_designation::Default;
        Maps::getPriorityEvent(block, true)->priority[des_pos.x % 16][des_pos.y % 16] = priority * 1000;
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
    CHECK_NULL_POINTER(plant);

    if (!getPlantBlock(plant))
        return false;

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
            if (df::map_block *block = Maps::getTileBlock(pos))
            {
                block->designation[pos.x % 16][pos.y % 16].bits.dig = tile_dig_designation::No;
                if (auto *event = Maps::getPriorityEvent(block))
                    event->priority[pos.x % 16][pos.y % 16] = 0;
                block->flags.bits.designated = true;
            }
        }

        auto *link = world->jobs.list.next;
        while (link)
        {
            auto *next = link->next;
            if (isPlantJob(link->item, tiles))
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

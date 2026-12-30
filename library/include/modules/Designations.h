#pragma once

#include "df/coord.h"

namespace df {
    struct plant;
}

namespace DFHack {
    namespace Designations {
        // Mark or un-mark a plant (e.g. fell trees, gather plants)
        // Return value indicates whether the plant's designation was changed or not
        // (This can be false if markPlant() is called on an already-designated plant, for example)
        // The priority is the level that DF shows: 1 (first) to 7 (last)
        DFHACK_EXPORT bool markPlant(const df::plant *plant, int priority = 4);
        DFHACK_EXPORT bool unmarkPlant(const df::plant *plant);
        DFHACK_EXPORT bool canMarkPlant(const df::plant *plant);
        DFHACK_EXPORT bool canUnmarkPlant(const df::plant *plant);
        DFHACK_EXPORT bool isPlantMarked(const df::plant *plant);
        // Return the priority (1-7) of a marked plant, or 0 if the plant is not marked or has no priority
        DFHACK_EXPORT int getPlantPriority(const df::plant *plant);

        // Return the tile that should be designated for this plant
        DFHACK_EXPORT df::coord getPlantDesignationTile(const df::plant *plant);
    }
}

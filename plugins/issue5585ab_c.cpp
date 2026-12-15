// THROWAWAY issue #5585 (never for merge): the globals the *_c copies read, as const pointers. Dynamic
// initialisation of a const object is legal; this runs at plugin load, after DFHack's InitGlobals, and
// nothing writes these afterwards.
#include "DataDefs.h"
#include "df/global_objects.h"

namespace ab_const {   // defined in issue5585ab_c.cpp, dynamically initialised from df::global at plugin load
    extern decltype(df::global::building_next_id) const building_next_id;
    extern decltype(df::global::item_next_id) const item_next_id;
    extern decltype(df::global::world) const world;
}

decltype(df::global::building_next_id) const ab_const::building_next_id = df::global::building_next_id;
decltype(df::global::item_next_id) const ab_const::item_next_id = df::global::item_next_id;
decltype(df::global::world) const ab_const::world = df::global::world;

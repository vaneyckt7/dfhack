config.mode = 'fortress'
config.target = 'core'

local utils = require('utils')

---TODO when we get LuaLS integrated, declare coord in just one place.
---@alias coord { x:integer, y:integer, z:integer } | df.coord

---@param pos coord
---@return df.tile_occupancy
local function tile_occupancy(pos)
    return select(2, dfhack.maps.getTileFlags(pos))
end

---@return df.unit, df.unit
local function two_citizens()
    local a, b
    for _, unit in ipairs(df.global.world.units.active) do
        if dfhack.units.isCitizen(unit) then
            if not a then
                a = unit
            else
                b = unit
                break
            end
        end
    end
    return a, b
end

-- find an allocated, walkable tile with no unit occupancy near pos
---@param pos coord
---@return coord?
---@return string?
local function free_tile_near(pos)
    for dx = -4, 4 do for dy = -4, 4 do
        if dx ~= 0 or dy ~= 0 then
            local other = xyz2pos(pos.x + dx, pos.y + dy, pos.z)
            local occ = tile_occupancy(other)
            if occ and not occ.unit and not occ.unit_grounded
                    and occ.building == df.tile_building_occ.None
                    and df.tiletype_shape.attrs[
                        df.tiletype.attrs[
                            dfhack.maps.getTileType(other)].shape].walkable then
                return other
            end
        end
    end end
    return nil, 'no free tile near the shared tile'
end

-- recompute the unit occupancy flags of the given tiles from the given
-- units, so fabricated flag states do not leak into later tests
---@param tiles coord[]
---@param units df.unit[]
local function resync_occupancy(tiles, units)
    for _, pos in ipairs(tiles) do
        local occ = tile_occupancy(pos)
        if occ then
            occ.unit = false
            occ.unit_grounded = false
        end
    end
    for _, unit in ipairs(units) do
        local occ = tile_occupancy(unit.pos)
        if occ then
            if unit.flags1.on_ground then
                occ.unit_grounded = true
            else
                occ.unit = true
            end
        end
    end
end

-- teleporting one of two grounded units off a shared tile must keep the
-- unit_grounded flag, since the other unit is still there (#5938)
function test.teleport_keeps_grounded_flag_with_other_grounded_unit()
    local a, b = two_citizens()
    expect.ne(nil, b, 'need at least two citizens')
    if not a or not b then return end

    local shared = copyall(b.pos)
    local dest, err = free_tile_near(b.pos)
    expect.ne(nil, dest, err)
    if not dest then return end

    local orig_a_pos, orig_a_ground = copyall(a.pos), a.flags1.on_ground
    local orig_b_ground = b.flags1.on_ground

    return dfhack.with_finalize(function()
        dfhack.units.teleport(a, orig_a_pos)
        dfhack.units.teleport(b, shared)
        a.flags1.on_ground = orig_a_ground
        b.flags1.on_ground = orig_b_ground
        resync_occupancy({orig_a_pos, shared, dest}, {a, b})
    end, function()
        -- teleporting onto a standing unit forces the mover to lie down
        expect.true_(dfhack.units.teleport(a, shared))
        expect.true_(a.flags1.on_ground)
        expect.true_(tile_occupancy(shared).unit_grounded)

        -- fabricate a second grounded unit on the shared tile
        b.flags1.on_ground = true

        expect.true_(dfhack.units.teleport(a, dest))
        -- b is still grounded on the shared tile, so the flag must remain
        expect.true_(tile_occupancy(shared).unit_grounded)
        expect.true_(tile_occupancy(dest).unit_grounded)

        -- removing the last grounded unit still clears the flag
        expect.true_(dfhack.units.teleport(b, orig_a_pos))
        expect.false_(tile_occupancy(shared).unit_grounded)
    end)
end

-- the same invariant applies to the standing 'unit' flag
function test.teleport_keeps_unit_flag_with_other_standing_unit()
    local a, b = two_citizens()
    expect.ne(nil, b, 'need at least two citizens')
    if not a or not b then return end

    local shared = copyall(b.pos)
    local dest, err = free_tile_near(b.pos)
    expect.ne(nil, dest, err)
    if not dest then return end

    local orig_a_pos, orig_a_ground = copyall(a.pos), a.flags1.on_ground
    local orig_b_ground = b.flags1.on_ground

    return dfhack.with_finalize(function()
        dfhack.units.teleport(a, orig_a_pos)
        dfhack.units.teleport(b, shared)
        a.flags1.on_ground = orig_a_ground
        b.flags1.on_ground = orig_b_ground
        resync_occupancy({orig_a_pos, shared, dest}, {a, b})
    end, function()
        expect.true_(dfhack.units.teleport(a, shared))
        expect.true_(a.flags1.on_ground)

        -- make a stand again so both units are standing on the shared tile
        a.flags1.on_ground = false
        tile_occupancy(shared).unit_grounded = false

        expect.true_(dfhack.units.teleport(a, dest))
        expect.true_(tile_occupancy(shared).unit)
        expect.true_(tile_occupancy(dest).unit)

        -- removing the last standing unit still clears the flag
        expect.true_(dfhack.units.teleport(b, orig_a_pos))
        expect.false_(tile_occupancy(shared).unit)
    end)
end

-- riders and dead units don't take up a tile
function test.teleport_ignores_riders_and_dead_units()
    local a, b = two_citizens()
    expect.ne(nil, b, 'need at least two citizens')
    if not a or not b then return end

    local shared = copyall(b.pos)
    local dest, err = free_tile_near(shared)
    expect.ne(nil, dest, err)
    if not dest then return end

    local orig_a_pos, orig_a_ground = copyall(a.pos), a.flags1.on_ground
    local orig_b_ground = b.flags1.on_ground

    return dfhack.with_finalize(function()
        b.flags1.rider = false
        b.flags1.inactive = false
        b.relationship_ids.RiderMount = -1
        dfhack.units.teleport(a, orig_a_pos)
        dfhack.units.teleport(b, shared)
        a.flags1.on_ground = orig_a_ground
        b.flags1.on_ground = orig_b_ground
        resync_occupancy({orig_a_pos, shared, dest}, {a, b})
    end, function()
        b.flags1.on_ground = false
        for _, flag in ipairs{'rider', 'inactive'} do
            a.flags1.on_ground = false
            b.flags1[flag] = true
            -- the second time, a already stands on the tile itself
            for _ = 1, 2 do
                expect.true_(dfhack.units.teleport(a, shared))
                expect.false_(a.flags1.on_ground, flag)
            end
            -- moving b itself sets no flag either
            expect.true_(dfhack.units.teleport(b, dest))
            expect.false_(tile_occupancy(dest).unit, flag)
            expect.true_(dfhack.units.teleport(b, shared))
            expect.false_(b.flags1.on_ground, flag)
            b.flags1[flag] = false
        end

        -- a rider that is not with its mount is taken off it, so it lies down where a stands
        for _, mount in ipairs(dfhack.units.getCitizens(true)) do
            if not same_xyz(mount.pos, shared) then
                b.relationship_ids.RiderMount = mount.id
                break
            end
        end
        b.flags1.rider = true
        expect.true_(dfhack.units.teleport(b, shared))
        expect.false_(b.flags1.rider)
        expect.true_(b.flags1.on_ground)
    end)
end

function test.setPathGoal()
    -- catch regression of issue #5978, setPathGoal() is missing CHECK_NULL_POINTER(unit)
    expect.error(function()
            ---@diagnostic disable-next-line: param-type-mismatch
            dfhack.units.setPathGoal(nil, xyz2pos(1, 2, 3), df.unit_path_goal.None)
        end,
        "dfhack.units.setPathGoal should have thrown an error.")

    local unit
    for _,u in ipairs(dfhack.units.getCitizens()) do
        if #u.path.path.x > 0 then
            unit = u
            break
        end
    end
    expect.ne(unit, nil)

    local oldpath = utils.clone(unit.path, true)

    local retval = dfhack.units.setPathGoal(unit, xyz2pos(1, 2, 3), df.unit_path_goal.None)
    expect.nil_(retval)
    expect.eq(df.unit_path_goal.None, unit.path.goal)
    expect.table_eq(xyz2pos(1, 2, 3), utils.clone(unit.path.dest, true))
    expect.table_eq({ x = {}, y = {}, z = {} }, utils.clone(unit.path.path, true))

    unit.path:assign(oldpath)
    expect.eq(oldpath.goal, unit.path.goal)
    expect.table_eq(oldpath.dest, utils.clone(unit.path.dest, true))
    expect.table_eq(oldpath.path, utils.clone(unit.path.path, true))
end

function test.assignTrainer_domesticated()
    local units = dfhack.units
    local unit
    for _, u in ipairs(df.global.world.units.active) do
        if units.isActive(u) and units.isFortControlled(u) and units.isTamable(u) and units.isDomesticated(u) and
            not units.isMarkedForTraining(u)
        then
            unit = u
            break
        end
    end
    expect.true_(unit, 'no domesticated animal in this fort')
    if not unit then return end

    local WAR, HUNT = df.job_type.TrainWarAnimal, df.job_type.TrainHuntingAnimal
    local caste_flags, unit_flags = units.getCasteRaw(unit).flags, unit.enemy.caste_flags
    local old_war, old_hunt = caste_flags.TRAINABLE_WAR, caste_flags.TRAINABLE_HUNTING
    local old_pet, old_exotic, old_learn = caste_flags.PET, caste_flags.PET_EXOTIC, unit_flags.CAN_LEARN
    local old_level, old_mood = unit.training_level, unit.mood
    local old_flags1, old_added_flags = unit.flags1.whole, unit.uwss_add_caste_flag.whole
    local old_prof, old_prof2, old_owner = unit.profession, unit.profession2, unit.relationship_ids.PetOwner
    dfhack.with_finalize(function()
        units.unassignTrainer(unit)
        caste_flags.TRAINABLE_WAR, caste_flags.TRAINABLE_HUNTING = old_war, old_hunt
        caste_flags.PET, caste_flags.PET_EXOTIC, unit_flags.CAN_LEARN = old_pet, old_exotic, old_learn
        unit.training_level, unit.mood = old_level, old_mood
        unit.flags1.whole, unit.uwss_add_caste_flag.whole = old_flags1, old_added_flags
        unit.profession, unit.profession2, unit.relationship_ids.PetOwner = old_prof, old_prof2, old_owner
    end, function()
        caste_flags.TRAINABLE_WAR, caste_flags.TRAINABLE_HUNTING = true, false
        unit.profession, unit.profession2 = df.profession.STANDARD, df.profession.STANDARD
        unit.relationship_ids.PetOwner = -1

        expect.false_(units.assignTrainer(unit), 'nothing left to tame')
        unit.training_level = df.animal_training_level.Trained
        expect.true_(units.assignTrainer(unit))
        expect.true_(units.isMarkedForTaming(unit))
        expect.true_(units.unassignTrainer(unit))
        unit.training_level = df.animal_training_level.Domesticated

        expect.false_(units.assignTrainer(unit, -1, df.job_type.Dig), 'not a training job')
        expect.false_(units.assignTrainer(unit, -1, HUNT), 'caste cannot be trained for hunting')
        for _, profession in ipairs{'CHILD', 'TRAINED_WAR', 'TRAINED_HUNTER'} do
            unit.profession = df.profession[profession]
            expect.false_(units.assignTrainer(unit, -1, WAR), profession)
        end
        unit.profession = df.profession.STANDARD
        unit.relationship_ids.PetOwner = unit.id
        expect.false_(units.assignTrainer(unit, -1, WAR), 'owned pet')
        unit.relationship_ids.PetOwner = -1
        unit_flags.CAN_LEARN = true
        expect.false_(units.assignTrainer(unit, -1, WAR), 'animal person')
        unit_flags.CAN_LEARN = old_learn
        for _, flag in ipairs{'inactive', 'active_invader', 'merchant', 'forest', 'diplomat'} do
            unit.flags1[flag] = true
            expect.false_(units.assignTrainer(unit, -1, WAR), flag)
            unit.flags1[flag] = false
        end
        for _, flag in ipairs{'OPPOSED_TO_LIFE', 'CRAZED'} do
            unit.uwss_add_caste_flag[flag] = true
            expect.false_(units.assignTrainer(unit, -1, WAR), flag)
            unit.uwss_add_caste_flag[flag] = false
        end
        unit.mood = df.mood_type.Berserk
        expect.false_(units.assignTrainer(unit, -1, WAR), 'berserk')
        unit.mood = old_mood

        -- DF also trains animals that lack both pet tags
        caste_flags.PET, caste_flags.PET_EXOTIC = false, false
        expect.true_(units.assignTrainer(unit, nil, WAR))
        expect.true_(units.isMarkedForWarTraining(unit))
        expect.false_(units.isMarkedForHuntTraining(unit))
        expect.false_(units.assignTrainer(unit, -1, WAR), 'already has a trainer')
        expect.true_(units.unassignTrainer(unit))

        caste_flags.TRAINABLE_HUNTING = true
        expect.true_(units.assignTrainer(unit, -1, HUNT))
        expect.true_(units.isMarkedForHuntTraining(unit))
        expect.false_(units.isMarkedForWarTraining(unit))
    end)
end

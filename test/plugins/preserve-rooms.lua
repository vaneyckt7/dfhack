config.mode = 'fortress'
config.target = 'preserve-rooms'

local pr = require('plugins.preserve-rooms')
local utils = require('utils')

-- feature enabled state persists across sessions; restore it
local saved_features

config.wrapper = function(test_fn)
    local features = pr.preserve_rooms_getState()
    saved_features = {}
    for k, v in pairs(features) do
        saved_features[k] = v
    end
    return dfhack.with_finalize(function()
        for k, v in pairs(saved_features) do
            pr.preserve_rooms_setFeature(v, k)
        end
    end, test_fn)
end

function test.status_lists_features()
    local output = dfhack.run_command_silent('preserve-rooms', 'status')
    expect.str_find('track%-missions', output)
    expect.str_find('track%-roles', output)
end

function test.enable_disable_feature()
    pr.preserve_rooms_setFeature(false, 'track-missions')
    dfhack.run_command_silent('preserve-rooms', 'enable', 'track-missions')
    local features = pr.preserve_rooms_getState()
    expect.true_(features['track-missions'])
    dfhack.run_command_silent('preserve-rooms', 'disable', 'track-missions')
    features = pr.preserve_rooms_getState()
    expect.false_(features['track-missions'])
end

function test.enable_unknown_feature_errors()
    local output, status = dfhack.run_command_silent('preserve-rooms',
                                                   'enable', 'bogus-feature')
    expect.true_(output:find('unknown feature', 1, true) ~= nil)
end

function test.reset_feature()
    dfhack.run_command_silent('preserve-rooms', 'reset', 'track-roles')
    local output, status = dfhack.run_command_silent('preserve-rooms',
                                                   'reset', 'bogus-feature')
    expect.true_(output:find('unknown feature', 1, true) ~= nil)
end

-- also true if the spouse never came to the fort, which unit.relationship_ids does not show
local function has_spouse_link(hf)
    for _, link in ipairs(hf.histfig_links) do
        if df.histfig_hf_link_spousest:is_instance(link) then return true end
    end
end

-- calls fn with two married citizens, each with a bedroom as their only room, and a function that takes one of them
-- off the map or brings them back
local function with_couple(fn)
    local active = df.global.world.units.active
    local units, hfs, zones, old_rooms = {}, {}, {}, {}
    for _, unit in ipairs(dfhack.units.getCitizens(true)) do
        local hf = df.historical_figure.find(unit.hist_figure_id)
        if #units < 2 and hf and hf.info and hf.info.whereabouts and unit.relationship_ids.Spouse == -1
            and not has_spouse_link(hf) then
            table.insert(units, unit)
            table.insert(hfs, hf)
        end
    end
    expect.eq(2, #units, 'need two unmarried citizens')
    if #units < 2 then return end
    local army_ids = {hfs[1].info.whereabouts.army_id, hfs[2].info.whereabouts.army_id}

    local function set_on_map(i, on_map)
        local idx = utils.linear_index(active, units[i].id, 'id')
        if on_map and not idx then
            active:insert('#', units[i])
        elseif not on_map and idx then
            active:erase(idx)
        end
        hfs[i].info.whereabouts.army_id = on_map and army_ids[i] or 999999
    end

    dfhack.with_finalize(function()
        for i, unit in ipairs(units) do
            set_on_map(i, true)
            unit.flags2.visitor = false
            hfs[i].died_year = -1
        end
        -- clears the reservations
        pr.preserve_rooms_cycle()
        for _, zone in ipairs(zones) do
            dfhack.buildings.setOwner(zone, nil)
            dfhack.buildings.deconstruct(zone)
        end
        for i, unit in ipairs(units) do
            unit.relationship_ids.Spouse = -1
            local links = hfs[i].histfig_links
            for j = #links - 1, 0, -1 do
                if df.histfig_hf_link_spousest:is_instance(links[j]) then
                    links[j]:delete()
                    links:erase(j)
                end
            end
        end
        for _, room in ipairs(old_rooms) do dfhack.buildings.setOwner(room.zone, room.owner) end
    end, function()
        -- a scan must not give them a room that is linked to a role
        pr.preserve_rooms_resetFeatureState('track-roles')
        -- gives back a room that is still reserved for one of them
        pr.preserve_rooms_setFeature(true, 'track-missions')
        pr.preserve_rooms_cycle()
        -- ask the zones, as a unit can have lost a room from its own list
        for _, zone in ipairs(df.global.world.buildings.other.ANY_ZONE) do
            local owner = dfhack.buildings.getOwner(zone)
            if owner == units[1] or owner == units[2] then
                table.insert(old_rooms, {zone=zone, owner=owner})
                dfhack.buildings.setOwner(zone, nil)
            end
        end
        for i, unit in ipairs(units) do
            unit.relationship_ids.Spouse = units[3 - i].id
            hfs[i].histfig_links:insert('#', {new=df.histfig_hf_link_spousest, target_hf=hfs[3 - i].id, link_strength=100})
        end
        for i, unit in ipairs(units) do
            zones[i] = dfhack.buildings.constructBuilding{type=df.building_type.Civzone, subtype=df.civzone_type.Bedroom,
                abstract=true, pos=xyz2pos(dfhack.units.getPosition(unit)), width=1, height=1}
            zones[i].spec_sub_flag.active = true
            dfhack.buildings.setOwner(zones[i], unit)
        end
        pr.preserve_rooms_cycle()
        fn(units, zones, set_on_map, hfs)
    end)
end

function test.traveler_keeps_room_when_spouse_has_their_own()
    with_couple(function(units, zones, set_on_map)
        set_on_map(1, false)
        pr.preserve_rooms_cycle()
        expect.eq(units[1].id, zones[1].assigned_unit_id, 'not given to the spouse')
        expect.true_(zones[1].spec_sub_flag.active)
        expect.eq(units[2].id, zones[2].assigned_unit_id)
    end)
end

function test.cycle_gives_reserved_rooms_back()
    with_couple(function(units, zones, set_on_map)
        for i, zone in ipairs(zones) do
            set_on_map(i, false)
            dfhack.buildings.setOwner(zone, nil)
        end
        pr.preserve_rooms_cycle()
        expect.false_(zones[1].spec_sub_flag.active, 'reserved')
        -- the second one's room is listed last
        set_on_map(2, true)
        pr.preserve_rooms_cycle()
        expect.eq(units[2].id, zones[2].assigned_unit_id)
        expect.true_(zones[2].spec_sub_flag.active)
        expect.false_(zones[1].spec_sub_flag.active, 'still reserved for the spouse')
        set_on_map(1, true)
        pr.preserve_rooms_cycle()
        expect.eq(units[1].id, zones[1].assigned_unit_id)
        expect.true_(zones[1].spec_sub_flag.active)
    end)
end

function test.owner_gets_room_when_spouse_returns_at_the_same_time()
    with_couple(function(units, zones, set_on_map)
        dfhack.buildings.setOwner(zones[1], nil)
        pr.preserve_rooms_cycle()
        for i in ipairs(units) do set_on_map(i, false) end
        dfhack.buildings.setOwner(zones[2], nil)
        pr.preserve_rooms_cycle()
        expect.false_(zones[2].spec_sub_flag.active, 'reserved')
        for i in ipairs(units) do set_on_map(i, true) end
        pr.preserve_rooms_cycle()
        expect.eq(units[2].id, zones[2].assigned_unit_id)
    end)
end

function test.room_stays_reserved_when_returning_spouse_forgot_their_own()
    with_couple(function(units, zones, set_on_map)
        for i in ipairs(units) do set_on_map(i, false) end
        dfhack.buildings.setOwner(zones[1], nil)
        pr.preserve_rooms_cycle()
        -- the room still has its owner, but the units no longer list it; fix/ownership repairs the same state
        for _, unit in ipairs(units) do
            local idx = utils.linear_index(unit.owned_buildings, zones[2].id, 'id')
            if idx then unit.owned_buildings:erase(idx) end
        end
        set_on_map(2, true)
        pr.preserve_rooms_cycle()
        expect.eq(-1, zones[1].assigned_unit_id)
        set_on_map(1, true)
        pr.preserve_rooms_cycle()
        expect.eq(units[1].id, zones[1].assigned_unit_id)
    end)
end

function test.room_of_dead_owner_is_released_when_spouse_has_their_own()
    with_couple(function(units, zones, set_on_map, hfs)
        for i, zone in ipairs(zones) do
            set_on_map(i, false)
            dfhack.buildings.setOwner(zone, nil)
        end
        pr.preserve_rooms_cycle()
        hfs[1].died_year = df.global.cur_year
        pr.preserve_rooms_cycle()
        expect.false_(zones[1].spec_sub_flag.active, 'still reserved for the spouse')
        set_on_map(2, true)
        pr.preserve_rooms_cycle()
        expect.eq(-1, zones[1].assigned_unit_id)
        expect.true_(zones[1].spec_sub_flag.active)
        expect.eq(units[2].id, zones[2].assigned_unit_id)
    end)
end

function test.room_passed_to_spouse_is_reserved_when_spouse_leaves()
    with_couple(function(units, zones, set_on_map)
        -- otherwise the first one would share that room after the return
        dfhack.buildings.setOwner(zones[2], nil)
        set_on_map(1, false)
        dfhack.buildings.setOwner(zones[1], nil)
        pr.preserve_rooms_cycle()
        expect.eq(units[2].id, zones[1].assigned_unit_id)
        set_on_map(2, false)
        dfhack.buildings.setOwner(zones[1], nil)
        -- as after a save and reload
        local all = df.global.world.units.all
        local idx = utils.linear_index(all, units[1].id, 'id')
        all:erase(idx)
        dfhack.with_finalize(function() all:insert(idx, units[1]) end, pr.preserve_rooms_cycle)
        expect.eq(-1, zones[1].assigned_unit_id)
        expect.false_(zones[1].spec_sub_flag.active, 'reserved')
        set_on_map(1, true)
        pr.preserve_rooms_cycle()
        expect.eq(units[1].id, zones[1].assigned_unit_id)
        -- a room that the player then frees stays free
        dfhack.buildings.setOwner(zones[1], nil)
        set_on_map(2, true)
        pr.preserve_rooms_cycle()
        expect.eq(-1, zones[1].assigned_unit_id)
    end)
end

function test.visiting_spouse_does_not_get_room_of_leaving_owner()
    with_couple(function(units, zones, set_on_map)
        dfhack.buildings.setOwner(zones[2], nil)
        pr.preserve_rooms_cycle()
        units[2].flags2.visitor = true
        set_on_map(1, false)
        dfhack.buildings.setOwner(zones[1], nil)
        pr.preserve_rooms_cycle()
        expect.eq(-1, zones[1].assigned_unit_id)
        set_on_map(1, true)
        pr.preserve_rooms_cycle()
        expect.eq(units[1].id, zones[1].assigned_unit_id)
    end)
end

function test.visiting_spouse_does_not_get_reserved_room()
    with_couple(function(units, zones, set_on_map)
        dfhack.buildings.setOwner(zones[2], nil)
        -- while the spouse is still here, so that room is not reserved for them
        pr.preserve_rooms_cycle()
        for i in ipairs(units) do set_on_map(i, false) end
        dfhack.buildings.setOwner(zones[1], nil)
        pr.preserve_rooms_cycle()
        units[2].flags2.visitor = true
        set_on_map(2, true)
        pr.preserve_rooms_cycle()
        expect.eq(-1, zones[1].assigned_unit_id)
        expect.false_(zones[1].spec_sub_flag.active, 'still reserved for the owner')
        set_on_map(1, true)
        pr.preserve_rooms_cycle()
        expect.eq(units[1].id, zones[1].assigned_unit_id)
    end)
end

-- as with_couple, and also passes the seat of the MANAGER role; rooms can be linked to that role
local function with_manager_seat(fn)
    local positions = df.historical_entity.find(df.global.plotinfo.group_id).positions
    local _, position = utils.linear_index(positions.own, 'MANAGER', 'code')
    local _, seat = utils.linear_index(positions.assignments, position.id, 'position_id')
    local holder_hfid = seat.histfig
    with_couple(function(units, zones, set_on_map, hfs)
        dfhack.with_finalize(function()
            seat.histfig = holder_hfid
            for _, zone in ipairs(zones) do pr.preserve_rooms_assignToRole({''}, zone.id) end
        end, function()
            pr.preserve_rooms_setFeature(true, 'track-roles')
            seat.histfig = hfs[1].id
            fn(units, zones, set_on_map, hfs, seat)
        end)
    end)
end

function test.role_holder_gets_one_room_and_keeps_it_when_unit_is_unloaded()
    local all = df.global.world.units.all
    with_manager_seat(function(units, zones, set_on_map, hfs)
        local idx = utils.linear_index(all, units[1].id, 'id')
        dfhack.with_finalize(function()
            hfs[2].unit_id = units[2].id
            if not utils.linear_index(all, units[1].id, 'id') then all:insert(idx, units[1]) end
        end, function()
            dfhack.buildings.setOwner(zones[1], nil)
            hfs[2].unit_id = -1
            pr.assignToRole('MANAGER', zones[1])
            expect.eq(units[1].id, zones[1].assigned_unit_id, 'given to the holder, whose spouse has no unit')
            hfs[2].unit_id = units[2].id
            set_on_map(1, false)
            all:erase(idx)
            pr.preserve_rooms_cycle()
            expect.eq(units[1].id, zones[1].assigned_unit_id)
            expect.true_(zones[1].spec_sub_flag.active)
            all:insert(idx, units[1])
            set_on_map(1, true)
            -- the room still has its owner, but the holder no longer lists it
            local owned = units[1].owned_buildings
            local owned_idx = utils.linear_index(owned, zones[1].id, 'id')
            if owned_idx then owned:erase(owned_idx) end
            dfhack.buildings.setOwner(zones[2], nil)
            pr.assignToRole('MANAGER', zones[2])
            expect.eq(-1, zones[2].assigned_unit_id, 'the holder already has a room')
            expect.false_(zones[2].spec_sub_flag.active, 'kept for a later holder')
        end)
    end)
end

function test.tomb_follows_role_to_spouse_of_old_holder()
    with_manager_seat(function(units, zones, _, hfs, seat)
        -- added to the list so that it is cleaned up as well
        zones[3] = dfhack.buildings.constructBuilding{type=df.building_type.Civzone, subtype=df.civzone_type.Tomb,
            abstract=true, pos=xyz2pos(dfhack.units.getPosition(units[1])), width=1, height=1}
        pr.assignToRole('MANAGER', zones[3])
        expect.eq(units[1].id, zones[3].assigned_unit_id)
        seat.histfig = hfs[2].id
        pr.preserve_rooms_cycle()
        expect.eq(units[2].id, zones[3].assigned_unit_id, 'spouses do not share tombs')
    end)
end

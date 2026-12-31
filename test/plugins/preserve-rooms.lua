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

function test.traveler_keeps_room_when_spouse_has_their_own()
    local active = df.global.world.units.active
    local units, hfs, zones = {}, {}, {}
    for _, unit in ipairs(dfhack.units.getCitizens(true)) do
        local hf = df.historical_figure.find(unit.hist_figure_id)
        if #units < 2 and hf and unit.relationship_ids.Spouse == -1 then
            table.insert(units, unit)
            table.insert(hfs, hf)
        end
    end
    expect.eq(2, #units, 'need two unmarried citizens')
    if #units < 2 then return end
    local traveler_idx = utils.linear_index(active, units[1].id, 'id')

    dfhack.with_finalize(function()
        if not utils.linear_index(active, units[1].id, 'id') then
            active:insert(traveler_idx, units[1])
        end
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
    end, function()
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
        pr.preserve_rooms_setFeature(true, 'track-missions')
        pr.preserve_rooms_cycle()

        active:erase(traveler_idx)
        pr.preserve_rooms_cycle()
        expect.eq(units[1].id, zones[1].assigned_unit_id, 'not given to the spouse')
        expect.true_(zones[1].spec_sub_flag.active)
        expect.eq(units[2].id, zones[2].assigned_unit_id)
    end)
end

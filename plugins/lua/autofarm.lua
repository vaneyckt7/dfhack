local _ENV = mkmodule('plugins.autofarm')

local gui = require('gui')
local overlay = require('plugins.overlay')
local widgets = require('gui.widgets')

local function get_farm()
    local bld = dfhack.gui.getSelectedBuilding(true)
    if bld and bld:getType() == df.building_type.FarmPlot then
        return bld
    end
end

local function farm_is_managed(farm)
    return farm and autofarm_isFarmExcluded and
        not autofarm_isFarmExcluded(farm.id)
end

-- while a farm is being built or removed, its info sheet shows the status of that job instead of the crops
local function farm_shows_crops(farm)
    return farm and farm:getBuildStage() == farm:getMaxBuildStage() and not dfhack.buildings.markedForRemoval(farm)
end

-- returns a list of the other seasons that the crop of the given season can grow in but is not yet planted in.
-- the list is empty if the given season is fallow.
local function get_seasons_to_plant(farm, season)
    local seasons = {}
    local plant_id = farm.plant_id[season]
    local raw = df.plant_raw.find(plant_id)
    if raw then
        for other_season, other_plant_id in ipairs(farm.plant_id) do
            if other_plant_id ~= plant_id and raw.flags[df.season[other_season]:upper()] then
                table.insert(seasons, other_season)
            end
        end
    end
    return seasons
end

function plant_in_all_seasons(farm, season)
    for _, other_season in ipairs(get_seasons_to_plant(farm, season)) do
        farm.plant_id[other_season] = farm.plant_id[season]
    end
end

-- on the farm plot info sheet, the selected sub tab is the season being shown
local function get_shown_season()
    return df.global.game.main_interface.view_sheets.active_sub_tab
end

--------------------------------
-- FarmControlsOverlay
--
-- toggle strip shown on the farm plot info sheet: enables/disables autofarm
-- globally, marks the inspected farm as managed or manually controlled,
-- provides a link to the autofarm configuration GUI, and plants the crop of
-- the shown season in the other seasons

FarmControlsOverlay = defclass(FarmControlsOverlay, overlay.OverlayWidget)
FarmControlsOverlay.ATTRS{
    desc='Adds autofarm controls to the farm plot info sheet.',
    default_pos={x=-43, y=13},
    version=3,
    default_enabled=true,
    viewscreens='dwarfmode/ViewSheets/BUILDING/FarmPlot',
    frame={w=50, h=3},
    frame_background=gui.CLEAR_PEN,
    visible=function() return farm_shows_crops(get_farm()) end,
}

function FarmControlsOverlay:init()
    self:addviews{
        widgets.ToggleHotkeyLabel{
            view_id='autofarm_enabled',
            frame={t=0, l=0},
            label='autofarm is',
            key='CUSTOM_CTRL_A',
            options={{value=true, label='enabled', pen=COLOR_GREEN},
                     {value=false, label='disabled', pen=COLOR_RED}},
            on_change=function(val) setEnabled(val) end,
        },
        widgets.ToggleHotkeyLabel{
            view_id='farm_managed',
            frame={t=1, l=0},
            label='this farm is',
            key='CUSTOM_CTRL_M',
            enabled=function() return isEnabled() end,
            options={{value=true, label='managed by autofarm', pen=COLOR_GREEN},
                     {value=false, label='managed manually', pen=COLOR_YELLOW}},
            on_change=function(val)
                local farm = get_farm()
                if farm then autofarm_setFarmExcluded(farm.id, not val) end
            end,
        },
        widgets.TextButton{
            frame={t=0, r=0, w=19, h=1},
            label='configure',
            key='CUSTOM_CTRL_C',
            on_activate=function() dfhack.run_script('gui/autofarm') end,
        },
        widgets.HotkeyLabel{
            frame={t=2, l=0},
            label='plant this crop in all seasons',
            key='CUSTOM_CTRL_E',
            enabled=function()
                local farm = get_farm()
                if not farm or (isEnabled() and farm_is_managed(farm)) then return false end
                return #get_seasons_to_plant(farm, get_shown_season()) > 0
            end,
            on_activate=function()
                local farm = get_farm()
                if farm then plant_in_all_seasons(farm, get_shown_season()) end
            end,
        },
    }
end

function FarmControlsOverlay:render(dc)
    self.subviews.autofarm_enabled:setOption(isEnabled())
    self.subviews.farm_managed:setOption(farm_is_managed(get_farm()))
    FarmControlsOverlay.super.render(self, dc)
end

--------------------------------
-- FarmCoverOverlay
--
-- opaque panel shown over the crop list of farms managed by autofarm. warns
-- the player that manual crop selection is overridden by autofarm and
-- provides links to the autofarm configuration GUI and to per-farm control

local function get_crop_name(plant_id)
    if not plant_id or plant_id < 0 then return 'fallow' end
    local raw = df.plant_raw.find(plant_id)
    return raw and raw.name or 'unknown'
end

FarmCoverOverlay = defclass(FarmCoverOverlay, overlay.OverlayWidget)
FarmCoverOverlay.ATTRS{
    desc='Covers the crop list of farm plots managed by autofarm.',
    default_pos={x=-40, y=16},
    version=4,
    default_enabled=true,
    viewscreens='dwarfmode/ViewSheets/BUILDING/FarmPlot',
    frame={w=57, h=22},
    frame_style=gui.FRAME_MEDIUM,
    frame_background=gui.CLEAR_PEN,
    visible=function()
        local farm = get_farm()
        return isEnabled() and farm_is_managed(farm) and farm_shows_crops(farm)
    end,
}

function FarmCoverOverlay:init()
    self:addviews{
        widgets.Label{
            frame={t=1, l=2},
            text='This farm is managed by autofarm',
            text_pen=COLOR_LIGHTGREEN,
        },
        widgets.Label{
            view_id='now_planting',
            frame={t=2, l=2},
            text='Now planting: ?',
        },
        widgets.WrappedLabel{
            frame={t=3, l=2, r=2},
            text_to_wrap='Crops are chosen automatically based on your'..
                ' configured stock thresholds. Manual crop selection'..
                ' will be overridden.',
        },
        widgets.WrappedLabel{
            view_id='fallow_note',
            frame={t=6, l=2, r=2},
            text_pen=COLOR_YELLOW,
        },
        widgets.TextButton{
            frame={b=4, l=2, r=2, h=1},
            label='configure autofarm',
            key='CUSTOM_CTRL_C',
            on_activate=function() dfhack.run_script('gui/autofarm') end,
        },
        widgets.TextButton{
            frame={b=3, l=2, r=2, h=1},
            label='manage this farm manually',
            key='CUSTOM_CTRL_M',
            on_activate=function()
                local farm = get_farm()
                if farm then autofarm_setFarmExcluded(farm.id, true) end
            end,
        },
    }
end

function FarmCoverOverlay:render(dc)
    local farm = get_farm()
    if farm then
        self.subviews.now_planting:setText{
            'Now planting: ',
            {text=get_crop_name(farm.plant_id[df.global.cur_season]),
             pen=COLOR_LIGHTCYAN},
        }
        local all_fallow = true
        for i=0,3 do
            if farm.plant_id[i] >= 0 then
                all_fallow = false
                break
            end
        end
        self.subviews.fallow_note:setText(all_fallow and
            'All seasons are fallow: no plantable seeds available, or all'..
            ' crops are above their thresholds.' or '')
    end
    FarmCoverOverlay.super.render(self, dc)
end

-- swallow mouse input over the covered area so that the underlying crop
-- list cannot be manipulated while autofarm is in control
function FarmCoverOverlay:onInput(keys)
    if FarmCoverOverlay.super.onInput(self, keys) then return true end
    if (keys._MOUSE_L or keys._MOUSE_R) and self:getMousePos() then
        return true
    end
    return false
end

--------------------------------
-- FarmBiomeOverlay
--
-- shown under the name of the farm plot on its info sheet: lists the biomes
-- that the farm covers and warns about the ones that no crop can grow in

-- one line per biome, the ones without crops first
function get_biome_lines(farm)
    local has_crops = {}
    for biome_type, can_grow in pairs(autofarm_getFarmBiomes(farm)) do
        -- an underground tile counts as all three subterranean biomes
        local name = df.biome_type[biome_type]:startswith('SUBTERRANEAN') and 'Underground' or
            df.biome_type.attrs[biome_type].caption
        has_crops[name] = has_crops[name] or can_grow
    end
    local lines = {}
    for name, can_grow in pairs(has_crops) do
        table.insert(lines, can_grow and {text='Biome: '..name, pen=COLOR_GREY} or
            {text='No crops: '..name, pen=COLOR_LIGHTRED})
    end
    -- descending, so that "No crops" comes before "Biome"
    table.sort(lines, function(a, b) return a.text > b.text end)
    return lines
end

FarmBiomeOverlay = defclass(FarmBiomeOverlay, overlay.OverlayWidget)
FarmBiomeOverlay.ATTRS{
    desc='Shows the biomes of a farm plot and warns if no crops can grow there.',
    default_pos={x=-48, y=8},
    default_enabled=true,
    viewscreens='dwarfmode/ViewSheets/BUILDING/FarmPlot',
    -- the longest line is 41 wide, and a scrollbar takes 2
    frame={w=43, h=2},
    frame_background=gui.CLEAR_PEN,
    overlay_onupdate_max_freq_seconds=1,
}

function FarmBiomeOverlay:init()
    self:addviews{
        -- a farm with more than two biomes gets a scrollbar
        widgets.Label{
            view_id='biomes',
            auto_height=false,
            scroll_keys={},
        },
    }
end

-- digging away the ground above a farm changes its biome, so this runs again every second
function FarmBiomeOverlay:overlay_onupdate()
    local farm = get_farm()
    if not farm then return end
    local text = {}
    for _, line in ipairs(get_biome_lines(farm)) do
        table.insert(text, line)
        table.insert(text, NEWLINE)
    end
    local biomes = self.subviews.biomes
    -- setText scrolls back to the top
    local scrolled = farm.id == self.farm_id and biomes.start_line_num - 1 or 0
    self.farm_id = farm.id
    biomes:setText(text)
    biomes:scroll(scrolled)
end

function FarmBiomeOverlay:render(dc)
    local farm = get_farm()
    if farm and farm.id ~= self.farm_id then self:overlay_onupdate() end
    FarmBiomeOverlay.super.render(self, dc)
end

OVERLAY_WIDGETS = {
    farm_controls=FarmControlsOverlay,
    farm_cover=FarmCoverOverlay,
    farm_biome=FarmBiomeOverlay,
}

return _ENV

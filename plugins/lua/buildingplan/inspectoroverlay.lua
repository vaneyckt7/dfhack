local _ENV = mkmodule('plugins.buildingplan.inspectoroverlay')

local gui = require('gui')
local overlay = require('plugins.overlay')
local widgets = require('gui.widgets')

reset_inspector_flag = false

local FILTER_INDENT = 2
local MIN_FRAME_HEIGHT = 15

-- returns the label text that describes each item that the building needs
local function get_items_text(bld, width)
    local buildingplan = require('plugins.buildingplan')
    local text = {}
    local filters = dfhack.buildings.getFiltersByType({}, bld:getType(), bld:getSubtype(), bld:getCustomType())
    for idx = 0, #filters - 1 do
        local queue_pos = buildingplan.getQueuePosition(bld, idx)
        table.insert(text, buildingplan.getDescString(bld, idx))
        table.insert(text, NEWLINE)
        table.insert(text, {gap=FILTER_INDENT,
            text=queue_pos <= 0 and 'Item attached' or ('Position in line: %d'):format(queue_pos)})
        table.insert(text, NEWLINE)
        local filter_desc = buildingplan.getFilterDescString(bld, idx)
        if #filter_desc > 0 then
            for _, line in ipairs(filter_desc:wrap(width - FILTER_INDENT, {return_as_table=true})) do
                table.insert(text, {gap=FILTER_INDENT, text=line, pen=COLOR_LIGHTCYAN})
                table.insert(text, NEWLINE)
            end
        end
    end
    return text
end

--------------------------------
-- InspectorOverlay
--

InspectorOverlay = defclass(InspectorOverlay, overlay.OverlayWidget)
InspectorOverlay.ATTRS{
    desc='Adds information to planned buildings about what materials are still needed.',
    default_pos={x=-41,y=14},
    default_enabled=true,
    viewscreens='dwarfmode/ViewSheets/BUILDING',
    frame={w=30, h=MIN_FRAME_HEIGHT},
    frame_style=gui.FRAME_MEDIUM,
    frame_background=gui.CLEAR_PEN,
}

function InspectorOverlay:init()
    self:addviews{
        widgets.Label{
            frame={t=0, l=0},
            text='Waiting for items:',
        },
        widgets.Label{
            view_id='items',
            frame={t=2, l=0, b=2},
            auto_height=false,
            scroll_keys={}, -- the cursor keys move the map
        },
        widgets.HotkeyLabel{
            frame={b=1, l=0},
            label='adjust filters',
            key='CUSTOM_CTRL_F',
            visible=false, -- until implemented
        },
        widgets.HotkeyLabel{
            frame={b=0, l=0},
            label='make top priority',
            key='CUSTOM_CTRL_T',
            on_activate=self:callback('make_top_priority'),
        },
    }
end

function InspectorOverlay:preUpdateLayout(parent_rect)
    -- room for the frame, the title, the buttons, and the blank lines between them
    local wanted_height = self.subviews.items:getTextHeight() + 7
    -- a panel that doesn't fit below (or above) its position would be moved for good; longer text scrolls instead
    -- two rows stay free: gui/overlay ties a moved panel to the screen edge when at most one row is left
    local free_height = parent_rect.height - (self.frame.t or self.frame.b) - 2
    self.frame.h = math.max(MIN_FRAME_HEIGHT, math.min(wanted_height, free_height))
end

function InspectorOverlay:postUpdateLayout()
    self.subviews.items:scroll(0) -- don't stay scrolled past the end when the panel became taller
end

function InspectorOverlay:refresh(bld)
    local items = self.subviews.items
    -- setText() goes back to the first line; stay at the same line when the same building is refreshed
    local scrolled_lines = self.bld_id == bld.id and items.start_line_num - 1 or 0
    -- leave 3 columns for the scrollbar, like WrappedLabel
    items:setText(get_items_text(bld, self.frame_body.width - 3))
    self:updateLayout()
    items:scroll(scrolled_lines)
    self.bld_id = bld.id
    reset_inspector_flag = false
end

function InspectorOverlay:make_top_priority()
    require('plugins.buildingplan').makeTopPriority(dfhack.gui.getSelectedBuilding())
    reset_inspector_flag = true
end

local RESUME_BUTTON_FRAME = {t=15, h=3, r=73, w=25}

local function mouse_is_over_resume_button(rect)
    local x,y = dfhack.screen.getMousePos()
    if not x then return false end
    if y < RESUME_BUTTON_FRAME.t or y > RESUME_BUTTON_FRAME.t + RESUME_BUTTON_FRAME.h - 1 then
        return false
    end
    if x > rect.x2 - RESUME_BUTTON_FRAME.r + 1 or x < rect.x2 - RESUME_BUTTON_FRAME.r - RESUME_BUTTON_FRAME.w + 2 then
        return false
    end
    return true
end

function InspectorOverlay:onInput(keys)
    if not require('plugins.buildingplan').isPlannedBuilding(dfhack.gui.getSelectedBuilding(true)) then
        return false
    end
    if keys._MOUSE_L and mouse_is_over_resume_button(self.frame_parent_rect) then
        return true
    end
    return InspectorOverlay.super.onInput(self, keys)
end

function InspectorOverlay:render(dc)
    local bld = dfhack.gui.getSelectedBuilding(true)
    if not require('plugins.buildingplan').isPlannedBuilding(bld) then
        return
    end
    if reset_inspector_flag or self.bld_id ~= bld.id then
        self:refresh(bld)
    end
    InspectorOverlay.super.render(self, dc)
end

return _ENV

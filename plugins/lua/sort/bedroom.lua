local _ENV = mkmodule('plugins.sort.bedroom')

local overlay = require('plugins.overlay')
local widgets = require('gui.widgets')

-- ----------------------
-- BedroomFilterOverlay
--

BedroomFilterOverlay = defclass(BedroomFilterOverlay, overlay.OverlayWidget)
BedroomFilterOverlay.ATTRS{
    desc='Adds a filter for units without a bedroom to the bedroom assignment panel.',
    default_pos={x=50, y=-4},
    default_enabled=true,
    viewscreens='dwarfmode/UnitSelector/ZONE_BEDROOM_ASSIGNMENT',
    frame={w=35, h=1},
}

function BedroomFilterOverlay:init()
    self:addviews{
        widgets.BannerPanel{
            subviews={
                widgets.ToggleHotkeyLabel{
                    view_id='only_without_bedroom',
                    frame={l=1, t=0, r=1},
                    label='Only without bedroom:',
                    -- not a shifted letter, since those can be typed in the vanilla search box
                    key='CUSTOM_CTRL_B',
                    initial_option=false,
                },
            },
        },
    }
end

function BedroomFilterOverlay:render(dc)
    -- DF makes a new unit list each time the panel opens, so the filter has to be set again
    require('plugins.sort').sort_set_bedroom_filter(self.subviews.only_without_bedroom:getOptionValue())
    BedroomFilterOverlay.super.render(self, dc)
end

function BedroomFilterOverlay:overlay_ondisable()
    require('plugins.sort').sort_set_bedroom_filter(false)
end

return _ENV

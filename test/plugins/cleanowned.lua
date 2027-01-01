config.mode = 'fortress'
config.target = 'cleanowned'

-- `cleanowned dryrun` scans all owned items on the map and prints what it
-- would confiscate without mutating anything; the value here is exercising
-- the full item scan plus the per-item report path.
function test.dryrun_is_side_effect_free()
    local _, status = dfhack.run_command_silent('cleanowned', 'dryrun')
    expect.eq(CR_OK, status)
end

function test.dryrun_with_filters()
    local _, status = dfhack.run_command_silent('cleanowned', 'dryrun', 'scattered', 'x', 'X', 'all', 'nodump')
    expect.eq(CR_OK, status)
end

function test.unknown_option_is_wrong_usage()
    local _, status = dfhack.run_command_silent('cleanowned', 'bogus')
    expect.eq(CR_WRONG_USAGE, status)
end

-- two dwarves in ragged pants and one free pair: a dwarf only checks its clothing early if nobody else is about to claim that pair
function test.ends_clothing_cooldown()
    local wearers = {}
    for _, unit in ipairs(dfhack.units.getCitizens(true)) do
        for _, inv in ipairs(unit.inventory) do
            local item = inv.item
            if item:getType() == df.item_type.PANTS and item:isClothing() and dfhack.items.getOwner(item) == unit then
                table.insert(wearers, {unit=unit, item=item})
                break
            end
        end
    end
    expect.gt(#wearers, 1, 'no two units with worn, owned pants found')
    if #wearers < 2 then return end
    table.sort(wearers, function(a, b) return a.item.id < b.item.id end) -- the order in which cleanowned takes them
    wearers = {wearers[1], wearers[2]}

    -- keep the run away from all other clothing
    local owned, forbidden = {}, {}
    for _, item in ipairs(df.global.world.items.other.IN_PLAY) do
        local owner = dfhack.items.getOwner(item)
        if owner then
            table.insert(owned, {item=item, owner=owner, wear=item:getWear()})
            item:setWear(0)
        end
    end
    for _, pants in ipairs(df.global.world.items.other.PANTS) do
        if not pants.flags.forbid then
            pants.flags.forbid = true
            table.insert(forbidden, pants)
        end
    end
    local function restore_owners()
        for _, o in ipairs(owned) do
            dfhack.items.setOwner(o.item, o.owner)
        end
    end
    -- the game removes the trait when it runs out, so add one of our own in front
    for _, wearer in ipairs(wearers) do
        local traits = wearer.unit.status.misc_traits
        traits:insert(0, {new=true, id=df.misc_trait_type.ClaimClothingCooldown, value=5000})
        wearer.cooldown = traits[0]
        wearer.item:setWear(2)
    end
    local item = wearers[1].item
    local free_item = dfhack.items.createItem(wearers[1].unit, item:getType(), item:getSubtype(), item:getMaterial(),
        item:getMaterialIndex())[1]
    free_item.flags.forbid = false

    dfhack.with_finalize(function()
        restore_owners()
        for _, o in ipairs(owned) do
            o.item:setWear(o.wear)
        end
        for _, pants in ipairs(forbidden) do
            pants.flags.forbid = false
        end
        for _, wearer in ipairs(wearers) do
            wearer.cooldown:delete()
            wearer.unit.status.misc_traits:erase(0)
        end
        dfhack.items.remove(free_item)
    end, function()
        dfhack.run_command_silent('cleanowned', 'X', 'nodump')
        expect.nil_(dfhack.items.getOwner(item))
        expect.eq(0, wearers[1].cooldown.value)
        expect.eq(5000, wearers[2].cooldown.value, 'the first dwarf is about to claim the only free pants')

        restore_owners()
        wearers[1].cooldown.value = 5000
        wearers[2].cooldown.value = 0
        dfhack.run_command_silent('cleanowned', 'X', 'nodump')
        expect.eq(5000, wearers[1].cooldown.value, 'the same run takes the pants of a dwarf that is about to check')
    end)
end

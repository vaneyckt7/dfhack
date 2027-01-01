config.mode = 'fortress'
config.target = 'tailor'

function test.status()
    local output = dfhack.run_command_silent('tailor')
    expect.str_find('tailor is', output)
    expect.str_find('confiscating tattered clothing', output)
end

function test.wrong_command_shows_usage()
    local output, status = dfhack.run_command_silent('tailor', 'bogus')
    expect.true_(status ~= 0)
end

local CLOTHING_JOBS = {
    [df.job_type.MakeArmor] = true,
    [df.job_type.MakeHelm] = true,
    [df.job_type.MakeGloves] = true,
    [df.job_type.MakeShoes] = true,
    [df.job_type.MakePants] = true,
}

local function pending_clothing_items()
    local total = 0
    for _, o in ipairs(df.global.world.manager_orders.all) do
        if CLOTHING_JOBS[o.job_type] then
            total = total + o.amount_left
        end
    end
    return total
end

function test.repeated_run_does_not_duplicate_orders()
    dfhack.run_command_silent('tailor', 'now')
    local after_first = pending_clothing_items()
    dfhack.run_command_silent('tailor', 'now')
    local after_second = pending_clothing_items()
    -- pending orders must count toward needs, so an immediate second run
    -- cannot commit more items than the first run did
    expect.eq(after_first, after_second,
              ('second tailor run added %d duplicate pending items'):format(
                  after_second - after_first))
end

-- two dwarves in ragged loincloths under intact pants, and one free loincloth: a dwarf only checks its clothing early if nobody
-- else is about to claim that loincloth
function test.ends_clothing_cooldown()
    local WORN = df.inv_item_role_type.Worn
    local loincloth = df.global.world.raws.itemdefs.pants[dfhack.items.findSubtype('PANTS:ITEM_PANTS_LOINCLOTH')]

    local citizens = dfhack.units.getCitizens()
    local wearers, wears, forbidden, new_items = {}, {}, {}, {}
    for _, unit in ipairs(citizens) do
        local pants, has_loincloth
        for _, inv in ipairs(unit.inventory) do
            local item = inv.item
            if inv.mode == WORN and item:getType() == df.item_type.PANTS and item:isClothing() then
                pants = inv
                has_loincloth = has_loincloth or item.subtype.props.layer == loincloth.props.layer
            end
        end
        if pants and not has_loincloth and #wearers < 2 then
            table.insert(wearers, {unit=unit, pants=pants.item, body_part=pants.body_part_id})
        end
    end
    expect.eq(2, #wearers, 'no two units with pants and without a loincloth found')
    if #wearers < 2 then return end

    for _, unit in ipairs(citizens) do
        -- keep the run away from all other clothing
        for _, inv in ipairs(unit.inventory) do
            if inv.item:isClothing() then
                table.insert(wears, {item=inv.item, wear=inv.item:getWear()})
                inv.item:setWear(0)
            end
        end
        -- the game removes the trait when it runs out, so add one of our own in front
        unit.status.misc_traits:insert(0, {new=true, id=df.misc_trait_type.ClaimClothingCooldown, value=5000})
    end
    for _, pants in ipairs(df.global.world.items.other.PANTS) do
        -- other pants stay free, or tailor would order new ones
        if not pants.flags.forbid and pants.subtype.props.layer == loincloth.props.layer then
            pants.flags.forbid = true
            table.insert(forbidden, pants)
        end
    end

    dfhack.with_finalize(function()
        for _, item in ipairs(new_items) do
            dfhack.items.setOwner(item, nil)
            dfhack.items.remove(item)
        end
        for _, w in ipairs(wears) do
            w.item:setWear(w.wear)
        end
        for _, pants in ipairs(forbidden) do
            pants.flags.forbid = false
        end
        for _, unit in ipairs(citizens) do
            unit.status.misc_traits[0]:delete()
            unit.status.misc_traits:erase(0)
        end
    end, function()
        for i = 1, 3 do -- the third one stays free
            local wearer = wearers[i] or wearers[1]
            new_items[i] = dfhack.items.createItem(wearer.unit, df.item_type.PANTS, loincloth.subtype,
                wearer.pants:getMaterial(), wearer.pants:getMaterialIndex())[1]
            new_items[i].flags.forbid = false
        end
        for i, wearer in ipairs(wearers) do
            new_items[i]:setWear(1)
            expect.true_(dfhack.items.moveToInventory(new_items[i], wearer.unit, WORN, wearer.body_part))
            wearer.cooldown = wearer.unit.status.misc_traits[0]
        end
        local function run_tailor(other_cooldown)
            wearers[1].cooldown.value, wearers[2].cooldown.value = 5000, other_cooldown
            for i, wearer in ipairs(wearers) do
                dfhack.items.setOwner(new_items[i], wearer.unit)
            end
            dfhack.run_command_silent('tailor', 'now')
            expect.nil_(dfhack.items.getOwner(new_items[1]))
            expect.nil_(dfhack.items.getOwner(new_items[2]))
        end

        run_tailor(5000)
        expect.eq(0, wearers[1].cooldown.value)
        expect.eq(5000, wearers[2].cooldown.value, 'the first dwarf is about to claim the only free loincloth')

        run_tailor(0)
        expect.eq(5000, wearers[1].cooldown.value, 'the same run takes the loincloth of a dwarf that is about to check')
    end)
end

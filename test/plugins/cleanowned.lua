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

function test.floor_food_in_use_by_a_job_is_not_dropped()
    local unit = dfhack.units.getCitizens(true)[1]
    local mat = dfhack.matinfo.find('PLANT:MUSHROOM_HELMET_PLUMP:STRUCTURAL')
    local item = dfhack.items.createItem(unit, df.item_type.PLANT, -1, mat.type, mat.index)[1]
    dfhack.with_finalize(
        function()
            item.flags.in_job = false
            dfhack.items.setOwner(item, nil)
            dfhack.items.remove(item)
        end,
        function()
            expect.true_(dfhack.items.moveToGround(item, xyz2pos(dfhack.units.getPosition(unit))))
            expect.true_(dfhack.items.setOwner(item, unit))
            local id = ('[%d]'):format(item.id)

            local output = dfhack.run_command_silent('cleanowned', 'dryrun')
            expect.true_(output:find(id, 1, true), 'dropped food is confiscated')

            item.flags.in_job = true
            for _, option in ipairs{'nodump', 'scattered', 'all'} do
                output = dfhack.run_command_silent('cleanowned', 'dryrun', option)
                expect.nil_(output:find(id, 1, true), 'food in use is left alone with ' .. option)
            end
        end)
end

function test.unknown_option_is_wrong_usage()
    local _, status = dfhack.run_command_silent('cleanowned', 'bogus')
    expect.eq(CR_WRONG_USAGE, status)
end

function test.wear_options_by_location()
    local unit = dfhack.units.getCitizens(true)[1]
    local pos = xyz2pos(dfhack.units.getPosition(unit))
    local mat = dfhack.matinfo.find('PLANT:MUSHROOM_HELMET_PLUMP:STRUCTURAL')
    local box = dfhack.items.createItem(unit, df.item_type.BOX, -1, mat.type, mat.index)[1]
    local item = dfhack.items.createItem(unit, df.item_type.FIGURINE, -1, mat.type, mat.index)[1]

    local function expect_confiscated(location, wear, expected)
        item.wear = wear
        for option, confiscated in pairs(expected) do
            local output, status = dfhack.run_command_silent('cleanowned', 'dryrun', option)
            expect.eq(CR_OK, status)
            expect.eq(confiscated, not not output:find(('[%d]'):format(item.id), 1, true),
                ('%s, wear %d, %s'):format(location, wear, option))
        end
    end

    dfhack.with_finalize(
        function()
            dfhack.items.setOwner(item, nil)
            dfhack.items.remove(item)
            dfhack.items.remove(box)
        end,
        function()
            expect.true_(dfhack.items.setOwner(item, unit))
            expect.true_(dfhack.items.moveToGround(box, pos))

            expect.true_(dfhack.items.moveToGround(item, pos))
            expect_confiscated('floor', 0, {scattered=true, ['scattered-x']=false, ['scattered-X']=false})
            expect_confiscated('floor', 1, {['scattered-x']=true, ['scattered-X']=false, ['stored-x']=false})
            expect_confiscated('floor', 2, {['scattered-X']=true, ['stored-X']=false, X=false})

            expect.true_(dfhack.items.moveToContainer(item, box))
            expect_confiscated('box', 0, {['stored-x']=false})
            expect_confiscated('box', 1, {['stored-x']=true, ['stored-X']=false, ['scattered-x']=false})
            expect_confiscated('box', 2, {['stored-X']=true, X=true})

            expect.true_(dfhack.items.moveToInventory(box, unit))
            expect_confiscated('carried box', 2, {['stored-x']=false, X=true})
        end)
end

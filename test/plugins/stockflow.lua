config.target = 'stockflow'

local stockflow = require('plugins.stockflow')

local workshops = {[7]={id=7}, [8]={id=8}, [9]={id=9}}

local function with_mocks(fn)
    local order = df.manager_order:new()
    order.job_type = df.job_type.CustomReaction
    order.reaction_name = 'STOCKFLOW_TEST' -- matches no order of a loaded fort
    dfhack.with_finalize(function() order:delete() end, function()
        mock.patch({
            {df.building, 'find', function(id) return workshops[id] end},
            {dfhack.persistent, 'saveSiteData', mock.func()},
            {stockflow, 'reaction_list', {{name='Make charcoal', order=order}}},
            {stockflow, 'saved_orders', {}},
            {stockflow, 'jobs_to_create', {}},
            {stockflow, 'check_pile', mock.func(0, 10)},
        }, fn)
    end)
end

function test.toggle_workshop()
    with_mocks(function()
        local sp = {id=1, links={give_to_workshop={workshops[8]}, take_from_workshop={workshops[7], workshops[8]}}}
        stockflow.toggle_workshop(sp)
        expect.nil_(stockflow.saved_orders[1], 'no order to choose a workshop for')

        local saved = {name='Make charcoal', order_number=1, trigger_number=1}
        stockflow.saved_orders[1] = saved
        for _, expected in ipairs{7, 8, -1, 7} do
            stockflow.toggle_workshop(sp)
            expect.eq(expected, saved.workshop_id or -1)
        end
        expect.eq(7, dfhack.persistent.saveSiteData.call_args[4][2]['1'].workshop_id)

        saved.workshop_id = 9 -- exists, but is no longer linked
        stockflow.toggle_workshop(sp)
        expect.eq(7, saved.workshop_id)

        stockflow.store_order(sp, 1)
        expect.nil_(saved.workshop_id, 'selecting a job resets the workshop')
    end)
end

function test.collect_orders_keeps_settings()
    with_mocks(function()
        local pile = df.building_stockpilest:new()
        dfhack.with_finalize(function() pile:delete() end, function()
            mock.patch(df.building, 'find', mock.func(pile), function()
                for _, order_number in ipairs{1, 2} do -- 2: the job number has changed since the save
                    local stored = {name='Make charcoal', order_number=order_number, trigger_number=3, workshop_id=7}
                    mock.patch(dfhack.persistent, 'getSiteData', mock.func({['1']=stored}), function()
                        local spec = stockflow.collect_orders()[1]
                        expect.eq(pile, spec.stockpile)
                        expect.eq(1, spec.order_number)
                        expect.eq(3, spec.trigger_number)
                        expect.eq(7, spec.workshop_id)
                    end)
                end
            end)
        end)
    end)
end

function test.orders_per_workshop()
    with_mocks(function()
        local all = df.global.world.manager_orders.all
        local num_before = #all
        dfhack.with_finalize(function()
            for i = #all-1, num_before, -1 do
                all[i]:delete()
                all:erase(i)
            end
        end, function()
            -- the workshop of the last pile does not exist
            for i, workshop_id in ipairs{7, 7, 8, -1, 100} do
                stockflow.saved_orders[i] = {stockpile={id=i}, name='Make charcoal', order_number=1, trigger_number=1,
                    workshop_id=workshop_id ~= -1 and workshop_id or nil}
            end
            expect.table_eq({{[7]=20, [8]=10, [-1]=20}}, stockflow.check_stockpiles())

            stockflow.create_orders(stockflow.reaction_list[1].order, 15, 7)
            stockflow.create_orders(stockflow.reaction_list[1].order, 5, 9) -- no pile chose 9: counts for any workshop
            stockflow.start_bookkeeping()
            stockflow.finish_bookkeeping()
            local amounts = {}
            for i = num_before, #all-1 do
                local id = all[i].workshop_id
                amounts[id] = (amounts[id] or 0) + all[i].amount_left
            end
            expect.table_eq({[7]=20, [8]=10, [9]=5, [-1]=15}, amounts)
            expect.eq(num_before + 5, #all, 'each workshop gets its own order')

            stockflow.saved_orders = {stockflow.saved_orders[1]} -- wants 10 from workshop 7, which has 20 queued
            stockflow.start_bookkeeping()
            stockflow.finish_bookkeeping()
            expect.eq(num_before + 5, #all, 'enough orders are queued')
        end)
    end)
end

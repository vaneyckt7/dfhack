config.target = 'core'

local FAKE_ID = 1000000000  -- higher than any real id, because the vectors must stay sorted by id
local LINK = df.histfig_entity_link_type

local function add_position_link(hf, entity_id, assignment_id)
    hf.entity_links:insert('#', {new=df.histfig_entity_link_positionst,
        entity_id=entity_id, assignment_id=assignment_id, start_year=1})
end

-- calls fn with a unit that leads a squad and trains with it, its historical figure, the squad, and the leader's post
local function with_squad_leader(fn)
    local world = df.global.world
    local units, figures, squads = world.units.all, world.history.figures, world.squads.all
    local entities, activities, events = world.entities.all, world.activities.all, world.history.events
    local num_events, next_event_id = #events, df.global.hist_event_next_id

    dfhack.with_finalize(function()
        for _, vector in ipairs{units, figures, squads, entities, activities} do
            local last = #vector > 0 and vector[#vector - 1]
            if last and last.id == FAKE_ID then
                vector:erase(#vector - 1)
                last:delete()
            end
        end
        while #events > num_events do
            local event = events[#events - 1]
            events:erase(#events - 1)
            event:delete()
        end
        df.global.hist_event_next_id = next_event_id
    end, function()
        units:insert('#', {new=true, id=FAKE_ID, hist_figure_id=FAKE_ID, military={squad_id=FAKE_ID, squad_position=0}})
        figures:insert('#', {new=true, id=FAKE_ID, unit_id=FAKE_ID})
        activities:insert('#', {new=true, id=FAKE_ID,
            events={{new=df.activity_event_training_sessionst, event_id=3, activity_id=FAKE_ID}}})
        squads:insert('#', {new=true, id=FAKE_ID, entity_id=FAKE_ID, positions={
            {new=true, occupant=FAKE_ID, activities={resize=false, [0]=FAKE_ID}, events={resize=false, [0]=3}}, {new=true}}})
        entities:insert('#', {new=true, id=FAKE_ID, positions={own={{new=true, id=3}}, assignments={
            {new=true, id=7, position_id=3, squad_id=FAKE_ID, histfig=FAKE_ID, histfig2=FAKE_ID}}}})
        fn(units[#units - 1], figures[#figures - 1], squads[#squads - 1],
            entities[#entities - 1].positions.assignments[0])
    end)
end

function test.removing_leader_keeps_other_position_links()
    with_squad_leader(function(unit, hf, squad, post)
        add_position_link(hf, FAKE_ID, 8)      -- another post in the same entity
        add_position_link(hf, FAKE_ID + 1, 7)  -- a post with the same id in another entity
        add_position_link(hf, FAKE_ID, 7)      -- the squad leader post
        expect.true_(dfhack.military.removeFromSquad(unit.id))

        expect.eq(-1, unit.military.squad_id)
        expect.eq(-1, squad.positions[0].occupant)
        expect.eq(-1, squad.positions[0].activities[0])
        expect.eq(-1, squad.positions[0].events[0])
        expect.eq(-1, post.histfig)
        expect.eq(-1, post.histfig2)
        local links = hf.entity_links
        expect.eq(3, #links)
        expect.eq(LINK.POSITION, links[0]:getType())
        expect.eq(8, links[0].assignment_id)
        expect.eq(LINK.POSITION, links[1]:getType())
        expect.eq(FAKE_ID + 1, links[1].entity_id)
        expect.eq(LINK.FORMER_POSITION, links[2]:getType())
        expect.eq(7, links[2].assignment_id)
    end)
end

function test.removing_old_leader_keeps_new_leader()
    with_squad_leader(function(unit, hf, squad, post)
        add_position_link(hf, FAKE_ID, 7)
        local new_leader = FAKE_ID + 1
        squad.positions[0].occupant = new_leader
        post.histfig = new_leader
        post.histfig2 = new_leader
        expect.true_(dfhack.military.removeFromSquad(unit.id))

        expect.eq(-1, unit.military.squad_id)
        expect.eq(new_leader, squad.positions[0].occupant)
        expect.eq(FAKE_ID, squad.positions[0].activities[0])
        expect.eq(3, squad.positions[0].events[0])
        expect.eq(new_leader, post.histfig)
        expect.eq(new_leader, post.histfig2)
        expect.eq(LINK.FORMER_POSITION, hf.entity_links[0]:getType())
    end)
end

function test.add_to_squad_takes_only_free_position()
    with_squad_leader(function(unit, hf, squad)
        unit.military.squad_id = -1
        unit.military.squad_position = -1
        squad.positions[1].occupant = FAKE_ID + 1
        expect.false_(dfhack.military.addToSquad(unit.id, squad.id, 1), 'occupied')
        expect.false_(dfhack.military.addToSquad(unit.id, squad.id, 2), 'past the end')
        expect.false_(dfhack.military.addToSquad(unit.id, squad.id, -2), 'negative')
        expect.false_(dfhack.military.addToSquad(unit.id, squad.id, -1), 'full squad')
        expect.eq(FAKE_ID + 1, squad.positions[1].occupant)
        expect.eq(-1, unit.military.squad_id)
        expect.eq(0, #hf.entity_links)

        squad.positions[1].occupant = -1
        expect.true_(dfhack.military.addToSquad(unit.id, squad.id, -1), 'first free position')
        expect.eq(FAKE_ID, squad.positions[1].occupant)
        expect.eq(FAKE_ID, unit.military.squad_id)
        expect.eq(1, unit.military.squad_position)
        expect.eq(1, #hf.entity_links)
    end)
end

fastdwarf
=========

.. dfhack-tool::
    :summary: Citizens walk fast and and finish jobs instantly.
    :tags: fort armok units

.. dfhack-command:: teledwarf
    :summary: Citizens teleport to their job destinations.

Usage
-----

::

    enable fastdwarf
    fastdwarf [status]
    fastdwarf <fast mode> [<tele mode>]
    teledwarf [status]
    teledwarf <tele mode>

``teledwarf`` changes only the tele mode and keeps the current fast mode.
``fastdwarf <fast mode>`` without a tele mode turns teleportation off.

Examples
--------

``enable fastdwarf`` or ``fastdwarf 1``
    Make all your citizens move and work at maximum speed.
``fastdwarf``
    Print out current configuration.
``fastdwarf 1 1``
    In addition to working at maximum speed, dwarves also teleport to their
    destinations. It is possible that units end up in places they shouldn't be,
    and you may need to `teleport` stranded units back to safety.
``fastdwarf 3``
    Make your citizens, tame animals, and friendly visitors move and work at
    maximum speed, but not wildlife or hostiles.
``teledwarf 1``
    Make your citizens teleport to their destinations, without changing how fast
    they move and work.

Options
-------

Fast modes:

:0: Citizens move and work at normal rates.
:1: Citizens move and work at maximum speed.
:2: ALL units move (and work) at maximum speed, including creatures, visitors,
    long-term residents, and hostiles.
:3: Friendly units move and work at maximum speed. These are your citizens and
    long-term residents, tame animals, and visitors that are not hostile,
    including merchants (and their guards and animals) and diplomats. Visitors
    stay fast even if your squads attack them. Trade wagons keep their normal
    speed, as they do in mode 2.

Tele modes:

:0: No teleportation.
:1: Citizens teleport to their job destinations.
:2: Friendly units (the same ones as in fast mode 3) teleport to their job
    destinations. Animals rarely have jobs, so they will usually still walk.

Note that a unit will only teleport when:

- They are not pushing anything (like a wheelbarrow)
- They are not dragging anything/anyone or being dragged
- They are not following anyone or being followed
- They have a job with a valid destination

So you may still see dwarves walking normally or just standing still if they do
not have a job to teleport to. Since jobs get done so much faster, you will
likely see groups of dwarves just standing around, with individual dwarves
periodically disappearing and reappearing moments later when they have a job
to do.

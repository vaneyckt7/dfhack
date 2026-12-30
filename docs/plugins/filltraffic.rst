.. _restrictice:
.. _restrictliquids:

filltraffic
===========

.. dfhack-tool::
    :summary: Set traffic designations using flood-fill starting at the cursor.
    :tags: fort design productivity map

.. dfhack-command:: alltraffic
    :summary: Set traffic designations for every single tile of the map.

.. dfhack-command:: restrictice
    :summary: Restrict traffic on all tiles on top of visible ice.

.. dfhack-command:: restrictliquids
    :summary: Restrict traffic on all visible tiles with liquid.

Usage
-----

::

    filltraffic <designation> [<options>]
    alltraffic <designation>
    restrictice [<border designation>]
    restrictliquids [<border designation>]

For ``filltraffic``, flood filling stops at walls and doors.

``restrictliquids`` restricts the visible tiles with liquid, and ``restrictice``
the tiles above visible ice. With a border designation of ``L`` or ``R``, they
also set that traffic designation on the visible tiles around those tiles
(including diagonally), so that dwarves keep a tile of distance. If a liquid is
not covered by a floor, a bridge, or anything else that dwarves can walk on, the
border is also set one z-level up, where the bank of a pool or river is. For
ice, the border is only set around tiles above ice walls. Tiles that are already
restricted stay restricted.

Examples
--------

``filltraffic H``
    When used in a room with doors, it will set traffic to HIGH in just that
    room.
``restrictliquids L``
    Restrict traffic on all visible tiles with liquid, and set the tiles around
    them to LOW.

Options
-------

Traffic designations:

:H:     High Traffic.
:N:     Normal Traffic.
:L:     Low Traffic.
:R:     Restricted Traffic.

Filltraffic extra options:

:X:     Fill across z-levels.
:B:     Include buildings and stockpiles.
:P:     Include empty space.

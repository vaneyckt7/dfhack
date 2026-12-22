smooth-scroll
=============

.. dfhack-tool::
    :summary: Scroll the map smoothly instead of jumping.
    :tags: fort adventure interface

While you hold a camera key in fort mode, the map moves in that direction at a
steady speed instead of jumping ten tiles at a time. It stops at the next tile
when you let go. Hold two keys to scroll diagonally; hold :kbd:`Shift` for twice
the speed.

Other camera moves, such as following a unit or walking in adventure mode, glide
to their new place in under half a second.

The plugin requires graphics mode. Changes of z-level or zoom, moves of a whole
screen or more, and diagonal moves that no held key made still jump. Creatures
that `smooth-movement` animates move along with the map.

While the map moves, it is drawn slightly behind the camera, so the tile picked with
the mouse can be off. Click once the map has stopped.

Usage
-----

::

    enable smooth-scroll
    smooth-scroll [speed <tiles>]

``smooth-scroll`` shows how fast a held key moves the map; ``speed`` sets it, from 1
to 200 tiles per second. The default is 12. The speed is not saved; to keep it, add
the command to your ``dfhack-config/init/dfhack.init`` file.

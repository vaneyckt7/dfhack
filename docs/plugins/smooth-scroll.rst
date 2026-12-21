smooth-scroll
=============

.. dfhack-tool::
    :summary: Glide the map when the camera moves instead of jumping.
    :tags: fort adventure interface

When you move the camera with the keyboard, the map glides to its new place
over a fraction of a second instead of jumping ten tiles at once. In fort mode
the map moves for as long as you hold the key, always at the same speed, and
stops at the next tile when you let go, so a short tap moves it only a few
tiles.

The plugin requires graphics mode. Diagonal moves and moves that change the
z-level or zoom still jump. During a glide, DFHack overlays and the mouse
cursor follow the camera's real position, not the gliding map. Creatures that
`smooth-movement` animates glide with the map.

Usage
-----

::

    enable smooth-scroll
    smooth-scroll [time <ms>]

``smooth-scroll`` shows how long one step glides; ``time`` sets it, from 0 (steps jump)
to 5000. The default is 400 ms.

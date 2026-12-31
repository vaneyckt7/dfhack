cleanconst
==========

.. dfhack-tool::
    :summary: Cleans up construction materials.
    :tags: fort fps buildings

This tool alters all constructions on the map so that they spawn their building
component when they are disassembled, allowing their actual build items to be
safely deleted. This can improve FPS when you have many constructions on the
map.

Usage
-----

::

    cleanconst

Limitations
-----------

- When a construction is built in the same tile as another one (e.g. a wall on a
  constructed floor), only one item per tile is cleaned, since DF only recreates
  one. The others stay in the stocks.
- If you build in the same tile as a construction that was already cleaned, the
  item of the cleaned one is lost. To keep it, remove the cleaned construction
  first. Building on the level above a cleaned wall is safe.
- Reinforced walls are skipped, since DF would only recreate one of their items.

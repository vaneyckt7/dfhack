stockflow
=========

.. dfhack-tool::
    :summary: Queue manager jobs based on free space in stockpiles.
    :tags: fort auto workorders stockpile

With this plugin, you can tally up free space in specific stockpiles and
automatically queue jobs through the manager to produce items to fill the free
space.

When the plugin is enabled, selecting a stockpile in the UI will show the
stockflow overlay panel with three options:

* :kbd:`j`:  Select a job to order, from an interface like the manager's screen.
* :kbd:`J`:  Cycle between several options for how many such jobs to order.
* :kbd:`Ctrl`:kbd:`W`:  Cycle between any workshop and each workshop that is
  linked to the stockpile, to choose where the job is done.

About once per in-game day, new work orders will be placed on the manager's
queue for each such selection, reduced by the number of identical orders
already in the queue for the same workshop. An order for a workshop that no
stockpile with the same job has chosen counts as one for any workshop.

If the job fills the stockpile, link the workshop so that it gives to the
stockpile. If the job uses up the stored items, link it so that it takes from the
stockpile. A workshop that takes from stockpiles only uses materials from them,
so link a stockpile for every material the job needs, including fuel. A workshop
that gives to stockpiles only puts its products there.

A job for a chosen workshop is only done there, so choose a workshop that can do
it. To tell workshops of the same type apart, give them names. If you select
another job or the chosen workshop is deconstructed, new orders go to any
workshop. Removing only the link keeps the choice.
Orders that are already in the queue do not change when you choose a workshop.
Remove them if you do not want both.

This plugin is similar to `workflow`, but uses stockpiles to manage job triggers
instead of abstract stock quantities.

Usage
-----

``enable stockflow``
    Enable the plugin.
``stockflow status``
    Display whether the plugin is enabled.
``stockflow list``
    List any work order settings for your stockpiles.

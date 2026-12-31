pet-uncapper
============

.. dfhack-tool::
    :summary: Modify the pet population cap.
    :tags: fort gameplay animals

In vanilla DF, pets will not reproduce unless the population is below 50 and the
number of children of that species is below a certain percentage. This plugin
allows removing these restrictions and setting your own thresholds. Pets still
require PET or PET_EXOTIC tags in order to reproduce. In order to make
population more stable and avoid sudden population booms as you go below the
raised population cap, this plugin counts pregnancies toward the new population
cap. It can still go over, but only in the case of multiple births.

Usage
-----

``enable pet-uncapper``
    Enables the plugin and starts running with default settings.
``pet-uncapper [status]``
    Print out current settings.
``pet-uncapper now``
    Impregnate adult female pets that have access to a compatible male, up to
    the population cap.
``pet-uncapper cap <value>``
    Set the new population cap per species to the specified value. If set to 0,
    then there is no cap (good luck with all those animals!). The default cap
    is 100.
``pet-uncapper cap <value> <race> [<race> ...]``
    Set the population cap for the specified races, which then ignore the cap
    above. If set to 0, then there is no cap for these races.
``pet-uncapper cap default <race> [<race> ...]``
    Make the specified races use the cap for all species again.
``pet-uncapper every <ticks>``
    Set how often the plugin will cause pregnancies. The default frequency is
    every 10,000 ticks (a little over 8 game days).
``pet-uncapper pregtime <ticks>``
    Sets the pregnancy duration to the specified number of ticks. The default
    value is 200,000 ticks, which is the natural pet pregnancy duration.

To see a list of all races, run this command::

    devel/query --table df.global.world.raws.creatures.all --search ^creature_id --maxdepth 1

Example
-------

``pet-uncapper cap 20 DOG CAT``
    Cause dog pregnancies only while there are fewer than 20 dogs, and cat
    pregnancies only while there are fewer than 20 cats. The cap for all other
    species stays as it is. Animals can still breed on their own, as in vanilla
    DF, whatever the cap is.

# What! Where? When?!

A World of Warcraft: Forever addon that keeps a local history of NPC kills with the NPC's level, your character's level at the time, server time, and your map coordinates.

## Install

Copy this folder into the `Interface\AddOns\` folder inside your WoW Forever installation, alongside your other addons. Make sure the folder contains `whatwherewhen.toc` and `WhatWhereWhen.lua`. Enable **What! Where? When?!** in the AddOns list and reload the UI.

## Use

- Type `/wi` to open or close the kill history.
- Type `/wi clear` to erase all saved kill data immediately.
- Type `/wi icon` to show or hide the minimap icon.
- Type `/wi settings` or click **Settings** to change tracking filters.
- Type `/wi filter` or click **Filter** to narrow the saved kill history.
- The addon is silent in chat; new kills appear in the history window.
- The minimap icon opens the history window; drag it around the minimap to reposition it.
- Use the window's **Show minimap icon** checkbox to hide or restore the icon.
- The addon keeps up to 500 entries per character. Each entry expires 30 days after it was recorded.

Each log row shows the NPC level and your level beneath the NPC name. If Forever has not exposed an NPC's level to the addon, it is shown as `?`.

Select a kill to see its NPC portrait when Forever can resolve it, along with server time, zone, and map coordinates in separate labeled fields. The zone is stored with the coordinates so the same coordinate pair is not mistaken for a location in another zone. NPC portraits are resolved from the creature ID and cached on the kill record; a generic icon remains when a portrait cannot be resolved.

The **Filter** window searches NPC names, zones, and NPC IDs; narrows the visible list by location or NPC/player level ranges; and can show only XP-awarding, elite, rare, or non-gray mobs. These view filters do not remove saved kills. Use **Clear filters** to show the full history again.

Settings can limit new records to XP-awarding mobs, mobs within a chosen level range (±1 to ±10), elites, rares, or non-gray mobs. You can also choose **Anywhere**, **Open world only**, or **Dungeons only**. Dungeons means 5-player instances; raids and PvP instances are excluded. These tracking settings only affect new kills.

The history keeps Blizzard's `BasicFrameTemplateWithInset`, standard panel controls and game fonts, with a two-pane journal layout, near-black framing, warm brown cards, gold accents, and restrained red highlights inspired by the supplied Dungeon Journal screenshot. The addon is silent in chat. The minimap button uses custom parchment-and-pin artwork with a Blizzard border and highlight.

The addon listens for Forever's `PARTY_KILL` event and localized NPC experience-gain messages. It does not rely on `COMBAT_LOG_EVENT_UNFILTERED`. NPCs that give no experience and whose name is not visible to the addon may appear as `NPC #<id>` when the event still exposes their creature ID; some kills can be missed if Forever hides the event details.

Coordinates are map percentages from 0 to 100. The timestamp is taken from `GetServerTime()` and displayed using the realm clock offset reported by `GetGameTime()`.

## License

Released under the MIT License. See [LICENSE](LICENSE).

<img src="logo.png" width="96" align="right">

# QuestRoute (WoW Forever)

A live questing route and arrow built from Questie's data, plus gear upgrades (auction house and
quest rewards), a bag helper, and a journal with a zone planner, dungeons, stats and quest-log cleanup. `/qroute`

QuestRoute shows information and advice; you do the actions yourself (the one shortcut, auto turn-in, is explained below).

## Install with WowUp
1. WowUp 2.24.1 or newer, with your WoW Forever install selected.
2. Open WowUp and go to Get Addons > Install from URL > paste `https://github.com/loonwow/QuestRoute` > Install.
3. After that, new versions show up as Update in WowUp. `/reload` in game after updating.

## Addons it uses (Forever versions)
- **<ins>Required:</ins>** **Questie** (with **QuestieDB**). The route, quests and objectives all come from its data.
- **<ins>Recommended:</ins>** an **auction house add-on**. Without one, the Gear tab can't list auction house upgrades and bag
  items show no gold value.
- **<ins>Strongly recommended:</ins>** **TradeSkillMaster** with the **TSM desktop app**, for near-live prices without having to scan
  at the auction house.
- **<ins>Recommended:</ins>** **ForeverDungeonJournal**. It feeds the Dungeons page (which dungeon is worth a run now for its
  quests' XP and its loot, and which quests to grab before you go), the level 60 gear plan (dungeon drops), and
  keeps dungeons above your level out of the suggestions.
- **<ins>Optional:</ins>** **RestedXP Guides** (the free version is enough). It gives flight times between flight masters and
  its stat weights for judging gear from the start. Without it, QuestRoute finds flight masters through Questie,
  learns flight times as you fly, and uses its own stat weights. Planned: if you own a RestedXP guide, QuestRoute
  will use the guide's quest order as a hint, while still planning around your own quest log and where you are.

## Tips
These are also in the game: **More > Tips** on the QuestRoute panel, or **Tips** beside your quest log.

- **More >** at the end of the panel's tabs opens the Journal: Zones (where your XP per minute is best, with a
  recommended box; click a column header to sort), Dungeons, Stats, and Quest log cleanup.
- **Auto turn-in:** talking to an NPC accepts your route's quests and hands in finished ones. Hold **Shift** to do it
  yourself, or turn it off in Options > AddOns > QuestRoute.
- With the **quest log** open, a small QuestRoute strip beside it opens Zones, Quest log cleanup and Tips.
- **Quest log cleanup** shows which quests are safe to drop and why. Each Drop button drops one quest.
- **Alt-click** two pieces of gear (in your bags, on your character, or in the Gear or Vendor/AH list) to compare them
  side by side.
- **Max per 1%** on the Gear tab is the most gold you'll pay for each 1% of upgrade. While leveling, gear gets
  replaced quickly, so cheap upgrades are usually the better buy.
- Quest rewards count as upgrades: the Gear tab won't tell you to buy a slot a quest in your log will fill.
  Rewards you've seen in a quest window are remembered too.
- Open your **bank** once so the Gear tab knows what's in it, and open a **flight master's map** once, so routes know
  which flight paths you have.
- The quest item button (use the item a quest needs) can get a key: Key Bindings > AddOns > QuestRoute.
- Settings, including the minimap button and auto accept / hand-in: Options > AddOns > QuestRoute.
- QuestRoute never takes a flight for you. RestedXP has its own option to fly you automatically when you open a
  flight master's map; if you don't want that, turn off its flight path automation in RestedXP's settings.
- The route improves as you play: it learns things like how long escort quests make you wait.

## Blizzard's rules
QuestRoute only does what Blizzard lets add-ons do: it shows you information and doesn't play for you. Buying,
selling and dropping quests are always your own clicks. The one exception is auto accept and hand-in (like
Questie's), which you can turn off in Options > AddOns > QuestRoute.

## Update notices
QuestRoute tells you when a big update is out. It sends its version number over WoW's add-on message channel, the
normal way add-ons like Questie and Details talk to each other (party, raid, guild, and a QuestRouteUpdates channel
you'll see in your chat settings). Nothing shows in chat, and the version number (for example `1.1.13`) is all it
sends. If you turn on bug reports (below), errors go the same way, only to the name you enter.

## Found a bug?
Bug reports are the fastest way to get something fixed: each one shows exactly what broke and where, so the fix
can go out in the next update.

- **Bug reports (off by default):** in Options > AddOns > QuestRoute, type the character name of whoever shared
  QuestRoute with you (hint: PP Longcocking, Revered Holy Paladin of the Light) under "Bug reports". Your copy then sends them QuestRoute's errors in the background, once
  per error, only while you're both online. Leave the name empty to send nothing.
- Each report is stripped down to what's needed to fix it: the version, the file and line, and the error text
  (folder paths removed, item links turned into plain names, 200 characters at most). For example:
  - `1.1.13 | UI.lua:120: attempt to index a nil value (field 'step')`
  - `1.1.13 | Gear.lua:88: bad argument #1 to 'format' [Thorium Poleaxe]`
- Or install BugSack or BugTabs: they catch errors quietly so you can copy the text.
- Feel free to DM me a description and a screenshot of what's happening.

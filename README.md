# QuestRoute (WoW Forever)

A live questing route and arrow built from Questie's data, plus gear upgrades (auction house and
quest rewards), a bag helper, and a journal with a zone planner, dungeons, stats and quest-log cleanup. `/qroute`

QuestRoute shows information and advice; you do the actions yourself (see below for the one exception).

## Install with WowUp
1. WowUp 2.24.1 or newer, with your WoW Forever install selected.
2. Get Addons > Install from URL > paste `https://github.com/loonwow/QuestRoute` > Install.
3. After that, new versions show up as Update in WowUp. `/reload` in game after updating.

## Addons it uses (Forever versions)
- **Required:** Questie (with QuestieDB). The route, quests and objectives all come from its data.
- **Recommended:** an auction house add-on for price data: TradeSkillMaster or Auctionator. Without one, the Gear
  tab can't list auction house upgrades and bag items show no gold value. With Auctionator, prices come from your
  own scans at the auction house.
- **Strongly recommended:** TradeSkillMaster with the TSM desktop app, for near-live prices without having to scan
  at the auction house.
- **Recommended:** RestedXP Guides. The free version is all it needs; you don't need to buy or follow a guide.
  QuestRoute plans its own route from Questie and only reads RestedXP's built-in data: where every flight master
  is, flight times between them, the flight paths you've learned, and its stat weights for each class (used to
  judge gear). Without it, QuestRoute learns flight masters as you open flight maps and uses its own stat weights.
  If you also follow a RestedXP guide, you'll just have two arrows.
- **Recommended:** ForeverDungeonJournal. It feeds the Dungeons page (which dungeon is worth a run now for its
  quests' XP and its loot, and which quests to grab before you go), the level 60 gear plan (dungeon drops), and
  keeps dungeons above your level out of the suggestions.

## Tips
These are also in the game: **More > Tips** on the QuestRoute panel, or **Tips** beside your quest log.

- **More >** at the end of the panel's tabs opens the Journal: Zones (where your XP per minute is best, with a
  recommended box; click a column header to sort), Dungeons, Stats, and Quest log cleanup.
- **Auto turn-in:** talking to an NPC accepts your route's quests and hands in finished ones. Hold **Shift** to do it
  yourself, or turn it off in Options > AddOns > QuestRoute.
- With the **quest log** open, a small QuestRoute strip beside it opens Zones, Quest log cleanup and Tips.
- **Quest log cleanup** shows which quests are safe to drop and why. Each Drop button drops one quest.
- **Alt-click** two pieces of gear (in your bags, on your character, or in the Gear or Bags list) to compare them
  side by side.
- **Max per 1%** on the Gear tab is the most gold you'll pay for each 1% of upgrade. While leveling, gear gets
  replaced quickly, so cheap upgrades are usually the better buy.
- Quest rewards count as upgrades: the Gear tab won't tell you to buy a slot a quest in your log will fill.
  Rewards you've seen in a quest window are remembered too.
- Open your **bank** once so the Gear tab knows what's in it, and open a **flight map** once per continent if you
  don't use RestedXP, so routes can use flights.
- The quest item button (use the item a quest needs) can get a key: Key Bindings > AddOns > QuestRoute.
- Settings, including the minimap button and auto accept / hand-in: Options > AddOns > QuestRoute.
- QuestRoute never takes a flight for you. RestedXP has its own option to fly you automatically when you open a
  flight master's map; if you don't want that, turn off its flight path automation in RestedXP's settings.
- The route improves as you play: it learns things like how long escort quests make you wait.

## Made with Blizzard's rules in mind
QuestRoute was built to stay within Blizzard's Terms of Use and add-on rules. It only uses the add-on tools the
game itself provides, and it mostly shows information and advice: it never moves your character, buys, or drops
anything for you. Anything like buying an item or dropping a quest is one click by you per action, the same as
without the add-on.

One convenience is on by default, the same one Questie, Leatrix Plus and RestedXP offer: when you open a quest
window by talking to an NPC, QuestRoute accepts quests on your route and hands in finished ones. It never picks
between rewards. Hold Shift to do it yourself, or turn it off in Options > AddOns > QuestRoute.

That's a design goal, not a promise from Blizzard: they decide what's allowed.

## What it sends to other players
Only its version number, so you hear when a big update is out. Copies of QuestRoute share it in the background
(the hidden addon-message channel) with your party, raid and guild, and over a chat channel it joins called
**QuestRouteUpdates**. Nothing from that channel is ever shown in your chat; you'll only see it listed in your
chat settings. Like any chat channel, others in it can see your character's name in its member list. No gear, quest or location data is sent anywhere, and everything else QuestRoute saves
stays on your PC.

## Found a bug?
Install BugSack or BugTabs (free, on CurseForge and WowUp). They catch add-on errors quietly instead of popping
them up mid-fight, and keep them so you can copy the text later. When something goes wrong, say what you were
doing and what you saw, and include a screenshot or the error text from BugSack or BugTabs.

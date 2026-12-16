# QuestRoute (WoW Forever)

A live questing route and arrow built from Questie's data, plus gear upgrades (auction house and
quest rewards), a bag helper, and a journal with a zone planner, dungeons, stats and quest-log cleanup. `/qroute`

QuestRoute only shows information and advice. You do every action yourself.

## Install with WowUp
1. WowUp 2.24.1 or newer, with your WoW Forever install selected.
2. Get Addons > Install from URL > paste `https://github.com/loonwow/QuestRoute` > Install.
3. After that, new versions show up as Update in WowUp. `/reload` in game after updating.

## Addons it uses (Forever versions)
- **Required:** Questie (with QuestieDB).
- **Recommended:** an auction house add-on for price data: TradeSkillMaster or Auctionator. Without one, the Gear
  tab can't list auction house upgrades and bag items show no gold value. With Auctionator, prices come from your
  own scans at the auction house.
- **Strongly recommended:** TradeSkillMaster with the TSM desktop app, for near-live prices without having to scan
  at the auction house.
- **Recommended:** RestedXP Guides: flight times and stat weights right away. Without it QuestRoute learns flight
  masters as you open flight maps and uses its own stat weights.
- **Optional:** Bagnon, Details, ForeverDungeonJournal (Dungeons page), BugSack or BugTabs (to copy errors).

## Made with Blizzard's rules in mind
QuestRoute was built to stay within Blizzard's Terms of Use and add-on rules. It only uses the add-on tools the
game itself provides, and it only shows information and advice: it never moves your character, clicks, buys,
accepts or drops anything for you. Anything that changes something in game (buying an item, dropping a quest)
is one click by you per action, the same as without the add-on. That's a design goal, not a promise from
Blizzard: they decide what's allowed.

## What it sends to other players
Only its version number, so you hear when a big update is out. Copies of QuestRoute share it in the background
(the hidden addon-message channel) with your party, raid and guild, and over a chat channel it joins called
**QuestRouteUpdates**. Nothing from that channel is ever shown in your chat; you'll only see it listed in your
chat settings. No character, gear, quest or location data is sent anywhere, and everything else QuestRoute saves
stays on your PC.

## Found a bug?
Say what you were doing and what you saw. A screenshot or the error text from BugSack/BugTabs helps.

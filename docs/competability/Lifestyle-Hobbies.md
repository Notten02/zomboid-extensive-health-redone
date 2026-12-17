# Lifestyle: Hobbies

- **Mod id:** `LifestyleHobbies`
- **Workshop id:** `3403870858` (v0.4.1.0.b, author Angry, for 42.23+)
- **Status:** works beside us, with no ties, since 2026-12-17. Its code was read, the clash is covered by offline
  tests (`tests/saved_state_spec.lua`), and both mods ran together on a 42.23.0 dedicated server with one client
  (`tests/e2e/EHRLifestyleE2E`): no Lua error on either side, our state was put back after a stale save sent the way
  Lifestyle sends it, and it was still there after a server restart. **Not yet run together in single player.**
- **History:** supported with ties from 2026-10-21, blocked in `mod.info` from 2026-11-02 to 2026-12-17 because it
  made the health state stop saving (found in single player on 42.21, with v0.4.0.3).

## The clash: it rewrites the player's modData

Lifestyle keeps its state in the client's copy of the player's modData. In Build 42 multiplayer the character is saved
on the server, so it uploads the whole table to have it saved, and it does so in single player too.

- **Theirs:** `sendClientCommand(character, "LS", "SavePlayerData", {character:getModData()})`, from
  `client/ZLSUpdate.lua` on a game-time timer (sandbox `LS.ModdataUpdate`, which has no "off"; with its default and a
  `DayLength` of 4 to 6 it is once per game hour) and from its ambitions, player tracker and helper code. The handler,
  `server/LSservercommands.lua`, writes every key back: `for k, v in pairs(data) do playerData[k] = v end`. A
  command's arguments arrive as a copy, so every table in the player's modData is replaced by a snapshot,
  `ExtensiveHealthRedone` included.
- **Its command guard** (`server/LSCommandGuard.lua`, new in 0.4.1): on a dedicated server it drops entries nested
  deeper than 6 levels or with more than 4000 keys before they are written. Not enforced in single player.
- **Ours:** the server loads the state table from `modData.ExtensiveHealthRedone` once, when the player is attached
  (`Server/PlayerState`), and keeps simulating that table. With a copy in the modData, the game would save the copy
  and everything after Lifestyle's first save would be lost on the next load.

## How we are compatible

**We put our state back after each of its saves.** `Server/Lifestyle` listens for the `LS` / `SavePlayerData` client
command and asks the runtime for one check on the next tick (`Runtime.restoreSaved`), after every listener of the
command ran, so it doesn't matter whether Lifestyle's handler runs before or after ours. The live table goes back
under `ExtensiveHealthRedone`. Nothing of Lifestyle's is changed, and its own keys stay as its save wrote them.

- **Cost:** nothing without Lifestyle, and nothing between its saves. There is no polling for it.
- **Log:** one info line at the start of a game with Lifestyle enabled, and one warning per run that names it
  (`Lifestyle: Hobbies replaced the saved health state with a copy; the live state was put back`). Later restores are
  logged at debug level.
- **Unknown culprits:** `Runtime.attach` checks at every simulation step (once per game minute), so any other mod
  doing the same is caught within a minute, with its own warning.
- **Add-on sections** (Extensive Food Redone's meal journal and reserves) live inside our state and are covered.

**Seen on the dedicated server (2026-12-17):** a client that rejoins holds a copy of our state in its own modData,
from the login. Lifestyle's own saves in those runs did not carry our key to the server's handler (its guard drops
large entries, or our test listened after it; not told apart), so in multiplayer it may never overwrite us at all.
The restore does not depend on that.

**Not protected: other mods.** A mod that keeps a reference to a table in the player's modData on the server loses it
at Lifestyle's next save, with or without us. On a server, a key that both sides hold gets the client's version.
That is Lifestyle's doing; a report about another mod losing data with Lifestyle enabled is not ours.

**Shared vanilla methods:** its wraps of `ISEatFoodAction.complete`, `ISToolTipInv.render` and
`SandboxOptionsScreen.setSandboxVars`, which we patch too, call the original and pass `self` through.

**Pain and colds:** it adds pain to body parts, and we only track the pain we added. Its hygiene module can give a
vanilla cold, which we leave alone unless our own common cold is active; then our strength wins, and when ours ends
the cold is cleared once.

## No ties

Until 2026-11-02 Lifestyle changed our simulation. None of this came back:

- the recovery pace from its hygiene, shower, sitting comfort and yoga readings;
- a Lifestyle shower counting as bathing for the heat and cold meters;
- the `bladder` client effect, through which dysentery and furosemide raised its bathroom need, and the
  anti-diarrheal's `bathroomNeed` relief;
- the tub animations and positions in the heat-stroke cold bath, which always uses the plain crouch.

The modData keys and animation names those ties used still exist in v0.4.1.0.b (names checked, meaning not). The code
is in git before commit `3183c5a`. Saves that ran with the ties keep a stale `effects.bladder` field; nothing reads it.

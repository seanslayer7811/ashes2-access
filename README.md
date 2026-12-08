# Ashes 2 Access

Speaks the menus of Ashes of the Singularity II through NVDA (the Windows voice if NVDA is not running).
Covered so far: the main menu, Options (all tabs), Skirmish setup, the multiplayer screens (mode select,
lobby browser, matchmaking, lobby) and the in-match pause menu, plus much of the match (see Keys).

Crash on 2026-11-10 (Crash_1.0.0.207_20261110_161751): an access violation on one of the game's job worker
threads (Ashes2.exe+17F473, a lookup loop reading past a table). No address of the mod's DLL or of the
NVDA client was on that thread's stack (`tools\dump.py`), and the game's Lua log had no errors from the
mod. An eight-minute match with the mod (4,096 ticks, past the crash's 1,536) ran without a crash.

## Keys

The game's own keyboard navigation drives the menus; the mod adds speech and a few keys where the game
has none.

- **Arrows** move, **Enter** chooses, **Escape** goes back (in Skirmish: leaves the setup screen).
- Dropdowns: Enter opens the list, Up/Down read the entries ("High, 3 of 3"), Enter picks, Escape closes
  without changing. The dropdown is read again with its value when the list closes. The game always opens
  a list on its first entry and wraps around at both ends; entries the game hides are not counted. The
  value picked is taken from the game's own pick callback (some screens never tell the game's scripts).
  When the mod's guess of which dropdown has the focus was wrong, opening its list corrects it (the open
  list's rows move on screen) and the right dropdown is named first.
- F2 in menus: the game swallows F2, so the DLL hands it on as F11; the menu key handlers take F11 as F2.
- Multiplayer (`ASMP_*` screens, all in the main menu's Lua VM):
  - Each screen says what it is when it opens and, on the keyboard, puts the focus on a harmless first
    control (mode select: Back; lobby browser: New Public Lobby; matchmaking: Cancel search). The game only
    does that for a gamepad, so arriving used to be silent.
  - Mode select: controls are named by their column ("Quick Play faction, dropdown, United Earth",
    "Ranked, Go, button"), and the column's description is read when moving into it. F1: keys.
  - Lobby browser: rows read "kane lives, 1 of 8 players, 0 of 2 observers, Infernal Divide, Large,
    Artemis, version 1.0.0.207, 1 of 22"; games already playing say "in progress, cannot be joined"; why an
    open lobby cannot be joined is read from its tooltip. Sort headers read "Sort by map, sorted
    ascending" and are read again after Enter. The count is announced once the list settles ("2 open
    lobbies, 19 games in progress"). F1: keys. F2: count and sort. F3: go to the first game in the list.
  - Matchmaking: "Searching for a Quick Play match"; status changes are spoken. F2: time searching and
    status. F3: your rating, wins, games, win rate and play time. "Search stopped" when it ends.
  - Error popups (lobby full, version mismatch, server disconnected...) are read and their button focused.
  - Lobby (`ASMP_LobbyDetails`, which mounts the Skirmish XML `ASMM_NewGame.xml`: the mod maps it to that
    XML's labels): "Lobby Sean's Game, private lobby, you are the host, 1 person in it, Game Options tab".
    Slots read "Sean, you, host, ready, slot, dropdown, ...". People joining and leaving, getting ready
    or not, a new host, new chat messages (not your own), "Everyone is ready" (host) and "Game starting"
    are announced. Keys: F1 keys; F2 map details; F3 everyone in the lobby with faction and team; F4 the
    last 5 chat messages; F5 go to the chat box (Enter starts typing, Enter again sends, Escape stops
    typing); F6 ready / not ready; Page Down on the Players tab starts the game for the host, or says why
    it cannot start (who is not ready, only the host can start, Game Options not visited); Page Up on the
    first tab does not leave (Escape leaves the lobby). F7: the game's settings menu. Map details are read
    when the map changes. The map search, filter dialog and colour names work as on the Skirmish screen.
- Sliders: Left/Right change the value, which is spoken. Enter is held back on a slider (the game would set
  it to 0%) and the mod says "Use left and right arrows to change".
- Skirmish setup. Next, Back, the two tabs and the gear (settings) button cannot be reached with the arrows
  (the game marks them PreventNavigation and binds them to a gamepad), so they have keys:
  - **Page Down**: next tab; on the Players tab it starts the game, or says why it cannot ("add at least
    one AI player").
  - **Page Up**: previous tab. On the first tab it does not leave (the game would, losing the setup);
    Escape goes back to the main menu.
  - **F1**: the keys and the layout. **F2**: details of the selected map (location, temperature, terrain,
    description...); for the Custom map its size, biome, layout and seed. **F3**: the map and every
    player slot (name, difficulty, faction, team, colour, start). **F7**: the game's settings menu; the
    focus goes into it, and back to the screen when it closes.
  - Search box above the map list: Enter starts typing ("Typing. Enter when done."), each letter is
    echoed, and how many maps match is said as the list narrows ("3 of 17 maps listed"). The same echo
    works in the map seed box.
  - Filter button: opens the map filter dialog and puts the focus in it (the game only did that for a
    gamepad, so the keyboard stayed on the map list behind it). Chips read "Map size small, button, off"
    and, after Enter, "on. 8 of 17 maps listed"; then the sort buttons, Clear filters, Cancel and Apply.
    Page Down or Apply keeps the filters, Escape, Page Up or Cancel undoes them; the focus goes back to the
    Filter button ("filters in use" when any are on).
  - Players tab: each slot's slot button reads "Slot 3, closed, button. Enter adds an AI player" or
    "Slot 2, Baker, AI, button. Enter closes the slot", and is read again after Enter. Colours, which the
    game shows as blank swatches, are named: "sky blue, colour 1", "dark red", "green", "yellow", "violet",
    "orange", "pink", "brown", "olive", "cyan", "purple", "dark green".
  - New random seed (Custom map): says the new seed and the layout it gives.
  - Arrows that wrap around the screen onto a dropdown (Left from the map list goes to the game options
    column) cannot be followed, since a dropdown reports no name; the mod then puts the focus on the
    dropdown it names, so what is said and what has the focus agree.
- In a match the mod changes no key at all.
- Build menu (B in a match): the arrows move between the buildings and each is read with its name, locked
  or unavailable, costs, build time, hotkey and description ("Barracks, 300 durantium, 10 power, build time
  20, key Q. Produces the UEF's light combat units."). Enter picks the building ("Placing Barracks. Escape
  cancels."); Escape closes the menu ("Build menu closed"). The game's own build menu input mode keeps the
  camera keys off while the menu is open; the mod turns the game's key navigation on when the menu opens
  and the game turns it off when it closes, so after Enter or Escape the arrows move the camera again.
  The letter hotkeys (Q, W, E, ...) still pick a building directly.
- Scanner (in a match, `lua/A2Scanner.lua`):
  - **Ctrl+Page Down / Ctrl+Page Up**: next / previous category, with how many it holds and how many are
    still unexplored: Resources: Durantium and Elerite; Regions; Turinium generators; Caches and Nano
    Fabricators; Your buildings; Your armies; Enemy buildings; Enemy armies; Allied buildings; Allied
    armies; Neutral buildings (not the neutral relays, which are Regions); Neutral guardians.
  - The scanner is live: every Page Up / Page Down rebuilds the category from the game, so owners, power,
    distances and new or lost objects are always current, and End / Ctrl+End / Shift+End use where the
    object is right now. The order (nearest first) keeps the point it was measured from when the category
    was opened (renewed after 20 seconds without scanner keys), so jumping the camera with End does not
    reshuffle it. When the object you were on is gone: "Army 3 is gone", then the next one.
  - Turinium generators are always listed, fog or not (the game shows them on the map and in its score panel
    from the start; unexplored ones say "in unexplored territory"): "Turinium Generator, yours, producing" (score only comes from a generator whose
    region you hold and is powered), "yours, not producing, its region has no power", or for others the
    region's capture status ("neutral, can capture, would be connected to your base"); End goes to the
    capture point of its region when it is not yours.
  - **Page Down / Page Up**: next / previous object, nearest first: "Durantium Deposit, in your region,
    1 of 111, 770 west". Distances are map units (one camera arrow press is about 300) from where the
    camera is looking; north is up on the map.
  - **End**: swing the camera to the object (the game's only camera move, quick) and, once it arrives, put
    the mouse exactly at the centre of the game window, which is on the object. For a region it goes to
    its **capture point**: open ground about 250 from the region centre on the side facing your HQ, clear
    of buildings and deposits (units capture within 700 of the centre; the centre building itself cannot
    be ordered onto, which made the units answer "can't do that"). Right-click there (NVDA: numpad star)
    to send the selected army.
  - **Shift+End**: send the selected armies there with the game's own move order (no mouse needed):
    "Army moving to Power Relay region, capture point". **Ctrl+End**: select it (your buildings and
    armies). **Ctrl+Shift+End**: say where distances are measured from.
  - Connection to your base is the game's own power network (`GSC_MapUtils.poweredRegions`, the same data
    the minimap's "no power" marks and the score use): a region is connected when it is powered for your
    team, so it can also connect through a teammate's regions.
  - Every region is listed from the start (the game's minimap marks every region centre and HQ through the
    fog): "Regions, 84, 79 of them unexplored". An unexplored region that is not yours or an ally's says
    "unexplored" instead of its holder (enemy HQs are named, the minimap shows them), and what is in it is
    only read once explored.
  - Order: your regions (connected ones first), regions you can capture now (neutral, then enemy), allied
    regions, then the rest by how many captures they need; nearest your HQ first within each group.
  - Each region says whether capturing it connects it, and what to capture first if not (the capture plan:
    the fewest captures along the game's region links from your team's powered network; regions you
    already hold cost nothing to pass, enemy HQs cannot be captured, neutral routes win ties):
    - "can capture, would be connected to your base" (it borders the network; ", would reconnect 1 of
      your regions" when it would also link cut-off regions back);
    - "would not be connected to your base yet: capture 2 regions first, starting with the neutral Power
      Relay region 2110 north east" (distance and direction from where the camera looks);
    - your own cut-off region: "not connected to your base: capture 1 region to reconnect it, starting
      with ...";
    - "an HQ, cannot be captured"; "cannot be connected from your territory" (only behind enemy HQs).
  - Each match logs a `PLAN check`: how many regions need 1, 2, 3 ... captures, enemy HQs, unreachable
    regions, and a self-check that every "would be connected" region and every first step really borders
    the network.
  - Territory changes are announced (checked every second; a capture is announced 2 seconds later, once the
    game has updated its network): "Power Relay region captured, connected to your base" / "... captured,
    not connected to your base", "... lost", "... cut off from your base" (a region you still own that lost
    power) and "... reconnected to your base". Several at once are read together.
  - A region of yours that is not connected has no power: it reads "no power until connected", and smart
    build does not offer it (the game takes a region's power from the network, as its build menu does).
  - Regions you or allies own read their free build slots, free power and buildings: "Command HQ region,
    yours, 6 of 7 build slots free, 90 of 100 power free: Barracks 26% built. 1 of 5, 350 east". The slot limit is
    the game's own (`MaxRegionSlots`, read from `GCData.MapUtils`); the region centre and buildings the game
    flags `ignoresSlotLimit` (most defences, caches) take no slot. Buildings under construction take one.
    Every building takes one slot at most (the game data has no larger slot costs). Tested: with 7 Barracks
    in a region the game refused an 8th on open ground where a turret fitted. The game's own region banner
    calls power "build slots" (TXT_BUILD_SLOTS = "Power"), so both limits are read.
  - Fog of war follows the game's rules (GameCore/FOW.zdata): enemy buildings and armies are listed only
    while something has eyes on them (in a region you or an ally owns, or within the vision range of one of
    your or your allies' buildings or armies, read from their vision modules); regions, the resources and
    relays in them, and neutral buildings and guardians are listed once explored, and stay listed.
    Category totals say how many are unexplored ("Regions, 5, 79 unexplored").
- Army recruitment (R, or select a factory) and research (T) work like the build menu: arrows move, Enter
  picks, Escape closes, and the arrows go back to the camera afterwards (the mod turns the game's key
  navigation off when research closes; the game itself does not).
  - Items read short: name, locked or unavailable and why, costs, hotkey ("Motor Pool, locked, needs
    Barracks, not built, 500 durantium, 15 power, key W"). **F4** reads the details: build time, health,
    damage and description. After adding a unit the count in the army is read.
  - Research (tech tree factions): "Research, 0 points to spend". Items: "Titan Initiative, needs earlier
    research in its track: BattleFoundry Initialized", "no research points, next point at 430/3500 Quanta",
    "Not available in this mission", "researched", "available"; then the description.
  - Every locked or unavailable item in these menus says why, from the game's own hover card: the research
    or capture it needs, the buildings it needs ("Barracks, not built" / "no power"), missing Elerite
    income, and for buildings a region whose power is used up.
  - When the game asks for a map position (placing a new army after Confirm), Enter picks the point the
    camera looks at; End first moves the camera to the scanner item.
- **F2** (anywhere in a match, menus included): Durantium and Elerite amounts with income per second,
  Quanta (with the split between research and reserves where the faction has one), Logistics free of
  total, and Turinium. The game swallows F2 itself, so the DLL catches it and hands it on as F11 (F11 also
  works).
- Placing a building (after picking it in the build menu): "Placing Barracks. Ctrl+Down for recommended
  spots, Enter builds at the mouse, Escape cancels."
  - **Ctrl+Down / Ctrl+Up**: next / previous recommended spot. The camera and mouse go there and the spot
    is read once the game confirms the building fits there; spots the game rejects (cliffs, water) are
    skipped silently. Order: the region the camera is in first (if it is yours and has room), then your
    other regions nearest your HQ. Only regions with a free build slot and enough power are offered.
    Extractors get the matching free deposits in those regions ("Durantium Deposit, this region, 4 build
    slots free"); other buildings get open ground around each region's centre, clear of every building
    and deposit ("This region, west of centre, room for 5 more, 1 of 6", room being the smaller of free
    slots and free power). Defences that take no slot: "no build slot needed, power for 15 more"; border
    regions first. With nowhere to build: "Cannot place Barracks, no free build slots in your regions"
    (or "not enough power", or "no open ground left").
  - **Enter**: build at the mouse ("Building Barracks", or "Cannot build here"). **Escape**: cancel.

## What is spoken

- Each item: its name, kind (button, tab, check box, dropdown, slider), value or state, "unavailable", and
  the game's own description of the option where it has one.
- Skirmish: "Skirmish setup, Game Options tab" on arrival; maps as "Ice Lakes, Small, 2 to 4 players,
  selected, 3 of 17" (the list starts on the selected map); choosing a map reads its details; game options
  as "Durantium Income, dropdown, Normal. Standard Durantium income rate."; player slots as
  "Calloway faction, dropdown, Random".

## How it works

- `XInput9_1_0.dll` in the game's `bin` folder is loaded by the game (the copy the game ships there is
  32-bit and unused). XInput calls go on to the system DLL unchanged.
- The UI is Luau + XML (`Assets/Scripts`, `Assets/UI`). The installer adds two lines to each top-level UI
  script (`AppStateMainMenu.lua`, `GameView.lua`, `Options.lua`, `SaveBrowser.lua`): `Init` at the top and
  `Tick` in `Update`. Each of those scripts is its own Luau VM with its own copy of `A2Access.lua`.
- `A2Access.lua` reads the focus with `UI.GetSelectedControl()`, and records what the scripts do by
  wrapping `UIControl.SetText`, `SetDisabled`, `SetHide`, `SetToolTip`, the pulldown, check box and slider
  calls, `UI.BuildInstance` and every control callback.
- Labels come from that recorded text or from the XML (`lua/A2AccessData.lua`, made by `tools/xmldata.py`:
  each control's string, caption, tooltip, ancestors and Hidden flag).
- Dropdowns and sliders report an empty control name when focused, and repeated rows (settings rows, map
  entries) share one name. The mod works out which one from the arrow pressed (the screen's virtual input
  callback) and the controls' screen positions (`UIControl.GetScreenBounds`), among the visible ones on
  the focused screen. Mouse-enter events (the navigator sends them for buttons) and click callbacks correct
  it whenever they arrive.
- Speech: Lua prints `A2A|S|text`; the game writes it to `%LOCALAPPDATA%\Ashes of the Singularity II\logs\Luau.log`;
  the DLL reads that file as it grows and speaks the lines. `A2A|M|menu/game` and `A2A|F|slider/other` tell
  the DLL the state; it holds Enter back from a menu slider through the game's keyboard hook if the game
  installs one.
- Skirmish: the mod keeps the screen's `GameSetupCommon` object (it wraps `GameSetupCommon.new`), adds a raw
  key callback to the screen, and sends the screen's own input callback `vkMainMenuNavForward` /
  `vkMainMenuNavBackward`, the commands of the pad's Y and B.

## Log (always on)

`%LOCALAPPDATA%\Ashes2 Access\a2access.log`, a new one each time the game starts; the twenty before it are
kept (`a2access-previous.log` ... `a2access-previous20.log`). Every line has the time (to the millisecond):

- `KEY Ctrl+End` / `KEY Up released (held 1.4 s)`: every key pressed while the game is in front ("sent by a
  program" for keys the mod or a test script typed). `MOUSE right click at 1920,1080 (in game ..., the centre)`.
- `LUA GAMEKEY KEY_END used by the mod` / `... left to the game`: what the mod did with each key.
- `SPOKEN! text` (interrupting) / `SPOKEN text` (queued); a note says when NVDA did not take it and SAPI
  spoke instead, or when nothing could speak.
- `LUA CMD UnitsPlayerActions.OrderArmy(...)`: every game command sent by the game's scripts or the mod
  (orders, building, research, queues, selection, camera, pause) with its result or `FAILED: error`.
  Anything called constantly is cut to 25 lines per 10 seconds, with a count of the rest.
- `LUA UI LClick Entry.Button`, `LUA VKEY vkGroup1`: menu clicks and the game's key actions.
- `LUA END ... camera to x,y`, `LUA CAMERA arrived ...` / `did not arrive FAILED`, `MOUSE centred ... FAILED`,
  `LUA SELECTION`, `LUA ORDER`, `LUA TERRITORY`, `LUA SPOTS`: the mod's own steps.
- `LUA MAP check` (once per match: regions, connections, whether the HQ region is powered),
  `LUA POWER prediction ... OK / WRONG` (after each capture: what the scanner had said against the game's
  verdict), `LUA POWER model check` (when the game's network and the mod's own model disagree).
- `GAME ...`: the game scripts' own log (Luau.log); `ENGINE ...`: the engine's log (default.log) without
  graphics and asset chatter: state changes, errors, rejected actions.
- `ERROR` / `FAILED` / `WRONG`: search for these first.

## Files

- Log: `%LOCALAPPDATA%\Ashes2 Access\a2access.log` (`SPOKEN` lines are everything said, `LUA FOCUS` the
  focus and how it was worked out). Two previous sessions are kept.

## Build and install

- `build.cmd` builds `build\XInput9_1_0.dll` (x64, MSVC 2022 Build Tools).
- `python -I tools\xmldata.py` regenerates `lua\A2AccessData.lua` after a game update.
- Close the game, then `powershell -ExecutionPolicy Bypass -File install.ps1`. Run it again after a game
  update (it re-adds the script lines). `install.ps1 -Uninstall` removes everything.
- `tools\keys.ps1 Down Enter ...` types keys into the running game and prints the new log lines.

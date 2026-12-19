TAFFER'S CO-OP  0.24.0  (experimental)
=====================================

WHAT IT DOES
  Two to four players play the campaign together, each on their own PC,
  from one mission to the next. One player hosts and loads a save or starts
  a new game; the others join through a Steam invite, the lobby code, the
  list of public games, or the host's address. Everyone sees
  everyone else, the guards chase whoever they notice, and doors, levers,
  pickups, crystals, footlockers and arrows fired by another player show up
  on every screen.

  The game's own network code (left in the Remastered build but switched
  off) does the work. A small program, tfcoop.dll, switches it back on and
  fills in the parts Thief never had: starting a session from the menu,
  sending the host's save to the other players, and keeping the games
  going when one player opens a menu or leaves.

PLAYING
  Every player: main menu > Co-op.

  The host picks Host Game. That opens the lobby: the players on the
  left, the mission and the rules on the right. With Steam running, the
  lobby shows a lobby code such as K7M2-QX9R-4TD5 (Copy Code puts it on
  the clipboard), and Invite Friend opens Steam's friends list to send an
  invite. The code is new every time the host picks Host Game, and its
  last five characters are a secret for this game: without them nobody
  but the host's Steam friends gets in. "Who can join" in Settings (S in
  the lobby, or Change under Rules) decides whether strangers can find
  the game: Private (the default) keeps it to invites, the code and Steam
  friends; Public also lists it under Public on other players' Join Game
  page while there is room, and then no code is needed. "Max players"
  sets how many can play: 2, 3 or 4 (4 at first); once the lobby is
  full, anyone else who tries is told so.

  The host chooses what to play with Load Game or New Game, as usual, and
  the choice shows in every lobby. Each of the other players presses
  Ready, and once everyone is ready the host presses Start. The other
  players' games then load the same thing by themselves.

  Each of the other players either accepts the Steam invite (or uses "Join
  Game" on the host in the Steam friends list), which opens the lobby by
  itself, or picks Join Game. Its tabs (Page Up and Page Down, or the
  shoulder buttons) list Friends hosting, Public games, games on the Local
  Network and Recent hosts, each with the campaign, the mission, how many
  are playing, the difficulty and the delay. Pick one, or type the host's
  lobby code and press Enter or Join. Direct Connect takes the host's
  address, only to join without Steam. A host on the local network or a
  recent one still needs the code, unless the game is Public. Public
  games come from a Steam search every 10 seconds (F5 searches again),
  from anywhere in the world. A greyed game can't be joined from this PC;
  pick it to see why (usually different mods). When the host refuses a
  join, a box says why and lists the mods that differ. The lobby lists
  every player, whether they are ready, what they are doing and the delay
  to each, and shows the save being played.

  - Each player has their own gold and their own equipment, and everyone
    gets the briefing and the shop before every new mission (New Game
    too). The other players' Play Mission starts once the host's mission
    has begun; a small window waits until then.
  - When the host saves, what each of the other players carries, their
    loot and their shop money are kept with that save (on the host's PC),
    and they get them back when the host loads it, as long as they join
    under the same name (their Steam name). A save made before co-op, or
    with other people, gives a player it doesn't know a copy of the host's
    equipment instead.
  - The host decides in Settings what each player has to spend in the
    next shop: the loot they stole themselves, everything everyone stole,
    or an equal share of that. Gold saved with Persistent Purse stays with
    the player who saved it.
  - The host can also share the shop's stock: what one player buys is
    gone from the other players' shops, and what they put back returns to
    them. Something sold out can't come back.
  - Loot objectives ("steal 700 worth") count what all players stole.
  - The host's settings files for the other mods (tp_shop.json,
    tp_tools.json and the rest, in Saved Games) are used by every player,
    so prices, stock and what items do are the same in every game. Each
    player keeps their own Weapon Wheel+, Night Skies, Smoke and Mist,
    Item Looks and co-op settings. Back in single player, your own files
    apply again. The host can turn this off with "shareSettings": "off"
    in its tp_coop.json; then each player uses their own files. A change
    counts from the next time a player joins or a mission starts.
  - Every player can knock out and fight the guards. The guards turn on
    whoever hit them, and the mission stats count it for that player.
  - Any player can pick up a knocked-out or dead guard, carry him and put
    him down; the body moves in every game. Pickpocketing works for
    everyone, and a door one player opens, unlocks with a key or picks is
    open for everyone.
  - Everyone plays at the host's difficulty. Each player earns their own
    achievements and stats: being seen by a guard costs only that player
    Ghost and "Detected?".
  - Arrows, flash bombs and mines thrown by one player work in the other
    players' games too, following the thrower's flight and landing where
    the thrower saw them land.
  - With Taffer's Tools, its thrown tools land in every game the same way:
    smoke bombs, decoy bells, flash mines, burning flares, scouting orbs,
    vine arrows and their vines. A flash mine goes off when the host's game
    says so, in every game at once. A flare in your hand lights you in the
    other players' games too. While you're under an Invisibility Potion the
    host's guards can't see you, but in co-op they won't notice you by
    sound or touch either. A sleep dart that glances off an alert guard
    drops from him in every game.
  - Meat Bait lands in every game too. The host's creatures go to it, and
    once they have eaten it, it's gone from every game. A Votive Candle set
    down burns in every game; the host's undead keep away from it. Grave
    Dust and Blessed Oil work for every player: the undead live in the
    host's game, so it does what the tool asks, whoever used it. Grave Dust
    covers only the player who used it: the undead still go for the others.
  - After a failed mission, once the host has chosen Restart, another
    player's Restart takes them to their own briefing and shop, as it
    would in single player. If they click it before the host has chosen,
    it takes them to the lobby, where they wait while the host
    restarts the mission or loads a save; either one starts again for
    everyone.
  - Only the host can save. Saves are the host's normal saves, and they
    hold the campaign for everyone: the other players need no saves of
    their own. To carry on another day, the host opens the lobby, the
    others join, and the host loads the last save and presses Start.
  - During a mission the host can load a save, quick load or restart the
    mission, and the other players' games follow. On a restart every
    player goes to their own briefing and shop, with their own money, and
    the mission starts once everyone has pressed Play. To be asked before
    a load, the host sets "confirmLoad" to "on" in its tp_coop.json; quick
    load then needs a second press within 3 seconds. The other players
    can't load or restart.
  - Opening the game menu (Esc, objectives, map) pauses only your own game.
    The guards run on the host's game, so they stand still while the host
    is in a menu.
  - If another player leaves or their game is lost, the others carry on
    and their figure is gone. If the host leaves, everyone else's mission
    ends. While someone is connected, Leave Lobby (Esc) asks first.
  - A player can join a mission that is already running (someone coming
    back after a crash, or someone new). The host reads "<name> wants to
    join" at the top left; Esc opens the question, and Accept saves
    the mission and loads it again for everyone. The new player starts
    next to the host. A player who comes back gets the equipment they had
    at the host's last save; someone new gets a copy of the host's. No
    answer within a minute counts as Decline. One player joins at a
    time: a second one is asked to try again a minute later. "Join in
    progress" in Settings: Ask me (the default), Always, or Between
    missions.
  - When one player dies, the mission fails for everyone, as in the
    original game, and the host restarts it or loads a save. The host can
    change this in Settings (On death): the dead player comes back
    after a while, or watches another player until the mission ends (the
    nearest one still alive; if that player leaves or dies, the view moves
    to another). A choice saved there with an earlier version is kept.
    Each player chooses how they watch (Spectate view, In Mission tab). Guards and creatures leave
    a dead player alone until they're back.
  - You see where the others are: each one's name over them while they're
    on your screen (grey when a wall is between you), and an arrow above
    the light gem that turns to point to the nearest of them (up is
    straight ahead). Each player picks names and arrow, only one of them,
    or neither, in Settings, and whether to show how far away they are, in
    metres.
  - Each player picks how they look to the others under Your Thief: Garrett,
    a hooded thief, the City watch, Bafford's guard, a mage tower guard or a
    Hammerite, and a colour for it (crimson, midnight blue, forest green or
    ash grey, or as they are). The page shows a picture of your choice.
  - The other players hold what they really hold: their sword, the
    blackjack, or a bow while an arrow is ready, carried upright at their
    side. You see and hear their sword swings, blackjack blows and bow
    shots, and see them flinch when they are hurt. When they draw the bow
    they aim it where they look, up or down. A body they carry lies over
    their shoulder, and on a ladder they climb hand over hand, facing it.
    On a rope or vine they hold on above their head and grip it with their
    legs. In water they tread water or swim. At a lock they crouch and
    work at it, and you see the lock's handle turn as they pick it. They
    reach out when they open a door, pull a lever or pick something up.
  - Co-op messages (who you're waiting for, the host being in a menu,
    another player dying) appear in a small panel at the top left.
  - After a mission, View Stats shows every player side by side with a
    Together column: loot (with gold, gems and goods), pockets, locks,
    knockouts, damage, kills and so on, the loot there was to find, and
    the shop money you get from it under the host's gold setting. The
    host's stats page keeps a column for a player who left before the mission
    ended.

  Every player needs the same game version and the same mods, in the same
  order. If anything differs, the lobby and Join Game say so and list the
  mods that differ. When only the mods differ, the box offers to fix it:
  "Get Host's Mods" downloads the mods you are missing, or have in
  another version, from the host; "Use Host's Mods" when you already
  have them all. Your game then switches to the host's mods, in the
  host's order, without a restart, and joins again. The box says what
  the fix will download and which mods it switches on or off. When you
  leave the game, your own mods come back. Downloaded versions are kept
  in Saved Games\Nightdive Studios\Thief Remastered\tfcoop_mods, so the
  next switch needs no download; one unused for 30 days is deleted.
  The host's Share mods setting (Settings, Connection) decides what can
  be sent: any mod that is one file in their mods folder, or only
  Taffer's packs. The mods that come with the game, and Taffer's Co-op
  itself, are never sent: everyone needs the same game update and the
  same co-op release. For a game you found under Public it asks first,
  as mods bring their own scripts.
  A host's mod from the Steam Workshop comes from Steam, not the host:
  the fix subscribes you to it, Steam downloads it (or updates yours),
  and then it switches. You stay subscribed afterwards, so the mod is
  yours to use on your own in Extras > Mods.
  Fan missions you get from a host are yours to keep too: the file stays
  in your fms folder, or the Workshop subscription stays.

  Everyone also plays the same campaign: the original one, or the same
  fan mission, chosen with Campaign on the main menu. A player who loads
  another campaign while the others are connected leaves the co-op game.
  The Public and Local Network tabs name each host's fan mission, in
  yellow when it isn't the campaign you have loaded. When the campaign is
  all that differs, the box that says so offers the fix:
  - you have the host's fan mission: "Load It and Join" does both;
  - you don't: "Get Host's Version" fetches it into your fms folder,
    loads it and joins again. For a game you found under Public it asks
    first, as a fan mission brings its own scripts. Esc stops the
    download;
  - it's from the Steam Workshop: "Subscribe on the Workshop" subscribes
    you, Steam downloads it, and it loads and joins once it's there. When
    Steam has a newer version than yours, it says "Update from the
    Workshop";
  - the host plays the original campaign: "Load the Original Campaign".
  A fan mission's own menu look (its main menu background) shows with
  co-op on too.

  Plugins (DLLs in tfengine\plugins, for Taffer's Engine) are checked
  too. A plugin that changes the game needs the same build on every PC;
  one that only changes what you see or how you play (Taffer's Tweaks)
  is your own and never stops a join. When the plugins are all that
  differs, the box offers to set your next start of the game up like the
  host's: plugins you have are switched on for it, ones the host doesn't
  run are left out of it, and the game restarts and joins again by
  itself. Your own choices on the Plugins tab (Extras > Taffer's Engine)
  count again the start after.
  A plugin is a program with full access to your PC, so one you don't
  have only comes from the host when all of these are true:
  - Accept plugins is on in your Settings (Connection). It is off
    unless you turn it on;
  - the host is one of your Steam friends and you joined through Steam
    (an invite, the friends list or their code). Never from a game in
    the Public list, or one joined by address;
  - you said yes to the list that names each file, its size and its
    SHA-256 (a check sum), before anything is downloaded.
  A downloaded plugin stays in tfengine\plugins_downloaded, switched off.
  The Plugins tab lists it with the player it came from: switch it on
  there to use it on your own, or Remove it.

CONNECTING OVER THE INTERNET
  With Steam, nothing needs setting up: an invite or the join code goes
  through Steam, which links each player's game with the host's directly
  when it can and through Valve's relay servers when a router is in the
  way. The lobby says which. The game is a Steam lobby that only the Co-op
  page uses; Steam friends see "Join Game" on the host while it is open.

  Without Steam (or to use an address anyway): on the same home network the
  host appears under Local Network (the search uses UDP port 5070), or
  use the address the host's lobby shows (Direct Connect). Either way the
  other players also enter the host's code; without Steam the host's lobby
  shows a short code beside the address for this. Over the internet the host needs one
  of these:
  - port 5069 forwarded to their PC, both TCP and UDP. If the router
    allows it (UPnP), the host's game can ask for this by itself while
    hosting: switch on "UPnP port forwarding" in Settings (Connection tab;
    it is off at first), and the lobby shows the public address to give
    out. Otherwise set the forward up in the router. The other players
    join with the host's public address and code.
  - a virtual network such as Tailscale or ZeroTier on every PC. The other
    players join with the address that program shows for the host's PC.

  Every player's game talks only to the host's, and the host's game passes
  on what the others send each other, so the host's connection carries
  more with each player.

KNOWN LIMITATIONS
  - Four players at most.
  - A player who joins a running mission soon after their old game was
    lost (up to about a minute) waits until the host's game lets go of
    the old one.
  - The game pauses until every player is in the mission; the panel at
    the top left says who you are waiting for.
  - Not tested yet: playing a fan mission's own maps in co-op, gongs,
    and a few mission-specific achievements for the other players.
  - Connecting over the internet hasn't been tested yet either; everything
    else was tested with two, three and four copies of the game on one PC.
  - Windows 11's Smart App Control blocks DLLs that aren't signed, and
    neither dxgi.dll nor tfcoop.dll is. With it on, Windows may refuse to
    load them, and Co-op is missing from the main menu. The setting is in
    Windows Security > App & browser control > Smart App Control.
  - Another mod that is also a dxgi.dll, such as ReShade, can be used
    beside co-op: rename its dxgi.dll to dxgi_chain.dll. Taffer's Engine's
    README.txt says which ones have been tried.

INSTALLING
  Unpack the download into the game folder, e.g.
    ...\steamapps\common\Thief The Dark Project Remastered\
  It adds dxgi.dll (Taffer's Engine, which loads tfcoop.dll) and the
  folder tfengine (tfengine\plugins\tfcoop.dll) next to
  Thief1Remastered.exe, and tfcoop.kpf and tfengine.kpf to the "mods"
  folder. Unpack over an older version: its dxgi.dll is replaced, and the
  "local" folder that versions before 0.17.0 put next to
  Thief1Remastered.exe can be deleted. Then start the game, open Extras >
  Mods, select TFCOOP under Available Mods, click Add, do the same for
  TFENGINE (Taffer's Engine's settings page, and what other mods add to
  the menus through it; co-op works without it), then Apply, and restart
  the game.

  Removing co-op only: delete tfengine\plugins\tfcoop.dll, the folder
  tfengine\tfcoop and mods\tfcoop.kpf. Removing Taffer's Engine too:
  delete dxgi.dll, the "tfengine" folder and mods\tfengine.kpf.

  With co-op enabled or not, Taffer's Engine also fixes a few of the
  game's own problems: Extras > Mods shows each mod's picture (the game
  shows its default picture for every mod in the mods folder), removing a
  mod's HUD icon no longer blanks the picture of another, mods can show
  256 overlay items (HUD icons and the like) instead of 64 and load 1024
  pictures for them instead of 128, an item keeps its picture when a mod
  skips drawing it or the pause menu opens, items made from pictures with
  soft edges or shadows keep them, a mod can take one of its overlay
  handlers away at any time (the game could crash), uncompressed 32-bit
  .dds textures get their own colours, and shop rows scrolled in with the
  mouse wheel get their pictures. Mods can also add their own actions to
  Options > Controls, put map pages anywhere among a mission's pages, ask
  the engine for its version and settings from their scripts, add tabs to
  the pause menu and Options and buttons to the menus, and bring their own
  text in every language. Their page additions hear when a page is hidden
  or closed, a setting or the language changes, a key is pressed or
  something is bought, and their scripts hear when a mission starts, is
  loaded or ends, when an objective changes and what was bought in the
  shop. With a game version it doesn't recognise, co-op stays off, and so
  does each fix whose code has moved.

  Logs: %USERPROFILE%\Saved Games\Nightdive Studios\Thief Remastered\
  tfcoop_<number>.log for co-op and tfengine_<number>.log for Taffer's
  Engine (one per game start, older than three days are deleted).

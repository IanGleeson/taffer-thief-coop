TAFFER'S CO-OP  0.11.0  (experimental)
=====================================

WHAT IT DOES
  Two to four players play the campaign together, each on their own PC,
  from one mission to the next. One player hosts and loads a save or starts
  a new game; the others join through a Steam invite, a short code from the
  host's page, the open games list, or the host's address. Everyone sees
  everyone else, the guards chase whoever they notice, and doors, levers,
  pickups, crystals, footlockers and arrows fired by another player show up
  on every screen.

  The game's own network code (left in the Remastered build but switched
  off) does the work. A small program, dxgi.dll, switches it back on and
  fills in the parts Thief never had: starting a session from the menu,
  sending the host's save to the other players, and keeping the games
  going when one player opens a menu or leaves.

PLAYING
  Every player: main menu > Co-op.

  The host clicks Host. With Steam running, Invite Friend opens Steam's
  friends list to send an invite, and the page shows a join code such as
  K7M2-QX9R-4TD5 (Copy puts it on the clipboard). The code is new every
  time the host clicks Host, and its last five characters are a secret
  for this game: without them nobody but the host's Steam friends gets
  in. The page also shows the host's address, for players on the same
  network; they enter the code as well. "Who can join" on the same page
  decides whether strangers can find the game: "players you invite or
  give the code" (the default) keeps it to invites, the code and Steam
  friends; "anyone, in the open games list" also shows it under Open
  games on other players' Join pages while there is room, and then no
  code is needed. A game they can't join (another game version or other
  mods) is greyed out there. "Players in a game, you included" in
  Settings sets how many can play: 2, 3 or 4 (4 at first); once the game
  is full, anyone else who tries is told so. Once the others have joined,
  choose a save with Load Game or start one with New Game, as usual. The
  other players' games load the same thing by themselves.

  Each of the other players either accepts the Steam invite (or uses "Join
  Game" on the host in the Steam friends list), which opens the Co-op page
  and joins by itself, or clicks Join, types the code (and, only to join
  without Steam, the host's address under it), or picks the host from
  "Steam friends hosting", "Open games", "On this network" or "Recent",
  and presses Enter or Connect. A host on this network or a recent one
  still needs the code, unless the game is listed. Open games come from a
  Steam search every 10 seconds, from anywhere in the world, with an
  estimate of the delay to each. A greyed game can't be joined from this
  PC; click it to see why (usually different mods). Then they stay on the
  Co-op page until the mission loads. The host's page lists every player,
  what each is doing and the delay to each; another player's page lists
  the host and the players with them. The page also shows how the games
  are linked and the save being played.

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
    it takes them to the Co-op page, where they wait while the host
    restarts the mission or loads a save; either one starts again for
    everyone.
  - Only the host can save. Saves are the host's normal saves, and they
    hold the campaign for everyone: the other players need no saves of
    their own. To carry on another day, everyone opens the Co-op page, the
    others join, and the host loads the last save.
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
    ends. While someone is connected, Leave or Esc on the Co-op page asks
    first.
  - A player can join a mission that is already running (someone coming
    back after a crash, or someone new). The host reads "<name> wants to
    join" at the top left; Esc opens the question, and "Let them in" saves
    the mission and loads it again for everyone. The new player starts
    next to the host. A player who comes back gets the equipment they had
    at the host's last save; someone new gets a copy of the host's. No
    answer within a minute counts as "not now". One player joins at a
    time: a second one is asked to try again a minute later. "Players can
    join a running mission" in Settings: "yes, if you let them in" (the
    default), "yes, straight in", or "no, only between missions".
  - When one player dies, the mission fails for everyone, as in the
    original game, and the host restarts it or loads a save. The host can
    change this on the Co-op page (Settings): the dead player comes back
    after a while, or watches another player until the mission ends (the
    nearest one still alive; if that player leaves or dies, the view moves
    to another). A choice saved there with an earlier version is kept.
    Each player chooses there how they watch. Guards and creatures leave
    a dead player alone until they're back.
  - You see where the others are: each one's name over them while they're
    on your screen (grey when a wall is between you), and an arrow above
    the light gem that turns to point to the nearest of them (up is
    straight ahead). Each player picks names and arrow, only one of them,
    or neither, in Settings, and whether to show how far away they are, in
    metres.
  - Each player picks how they look to the others in Settings: Garrett,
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
    host's page keeps a column for a player who left before the mission
    ended.

  Every player needs the same game version and the same mods, in the same
  order. If anything differs, the Co-op pages say so and list the mods
  that differ.

  Everyone also plays the same campaign: the original one, or the same
  fan mission, chosen with Campaign on the main menu. A player who loads
  another campaign while the others are connected leaves the co-op game.
  The open games list and "On this network" name each host's fan
  mission, in yellow when it isn't the campaign you have loaded.
  When the campaign is all that differs, the Join page helps:
  - you have the host's fan mission: "Load the fan mission <name> and
    join again" does both;
  - you don't: "Download it from the host" fetches it into your fms
    folder, loads it and joins again. For a game you found in the open
    games list it asks first, as a fan mission brings its own scripts.
    Cancel stops the download;
  - it's from the Steam Workshop: "Subscribe on the Steam Workshop and
    join again" subscribes you, Steam downloads it, and it loads and
    joins once it's there. When Steam has a newer version than yours,
    the link says "Update it from the Steam Workshop and join again";
  - the host plays the original campaign: "Load the original campaign
    and join again".
  A fan mission's own menu look (its main menu background) shows with
  co-op on too.

CONNECTING OVER THE INTERNET
  With Steam, nothing needs setting up: an invite or the join code goes
  through Steam, which links each player's game with the host's directly
  when it can and through Valve's relay servers when a router is in the
  way. The page says which. The game is a Steam lobby that only our Co-op
  page uses; Steam friends see "Join Game" on the host while it is open.

  Without Steam (or to use an address anyway): on the same home network the
  host appears under "On this network" (the search uses UDP port 5070), or
  use the address the host's page shows. Either way the other players also
  enter the host's code; without Steam the host's page shows a short
  code beside the address for this. Over the internet the host needs one
  of these:
  - port 5069 forwarded to their PC, both TCP and UDP. If the router
    allows it (UPnP), the host's game can ask for this by itself while
    hosting: switch on "Ask the router to forward port 5069" in Settings
    (it is off at first), and the page shows the public address to give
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
  - If two players trip one of Garrett's spoken lines at the same moment,
    each may hear it twice.
  - Connecting over the internet hasn't been tested yet either; everything
    else was tested with two, three and four copies of the game on one PC.

INSTALLING
  Unpack the download into the game folder, e.g.
    ...\steamapps\common\Thief The Dark Project Remastered\
  It adds dxgi.dll and a "local" folder next to Thief1Remastered.exe, and
  tfcoop.kpf to the "mods" folder. Then start the game, open Extras > Mods,
  select TFCOOP under Available Mods, click Add, then Apply, and restart
  the game.

  Removing: delete dxgi.dll, the "local" folder and mods\tfcoop.kpf.
  While TFCOOP isn't enabled, dxgi.dll only fixes the pictures in Extras >
  Mods: without it the game shows its default picture for every mod in the
  mods folder. With a game version it doesn't recognise it does nothing.

  Logs: %USERPROFILE%\Saved Games\Nightdive Studios\Thief Remastered\
  tfcoop_<number>.log (one per game start, older than three days are
  deleted).

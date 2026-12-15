TAFFER'S CO-OP  0.11.0  (experimental)
=====================================

WHAT IT DOES
  Two players play the campaign together, each on their own PC, from one
  mission to the next. One player hosts and loads a save or starts a new
  game; the other joins through a Steam invite, a short
  code from the host's page, the open games list, or the host's address. Both
  see each other, the guards chase whoever they notice, and doors, levers,
  pickups, crystals, footlockers and arrows fired by the other player show
  up on both screens.

  The game's own network code (left in the Remastered build but switched
  off) does the work. A small program, dxgi.dll, switches it back on and
  fills in the parts Thief never had: starting a session from the menu,
  sending the host's save to the other player, and keeping both games
  going when one player opens a menu or leaves.

PLAYING
  Both players: main menu > Co-op.

  The host clicks Host. With Steam running, Invite Friend opens Steam's
  friends list to send an invite, and the page shows a join code such as
  K7M2-QX9R-4TD5 (Copy puts it on the clipboard). The code is new every
  time the host clicks Host, and its last five characters are a secret
  for this game: without them nobody but the host's Steam friends gets
  in. The page also shows the host's address, for players on the same
  network; they enter the code as well. "Who can join" on the same page
  decides whether strangers can find the game: "players you invite or
  give the code" (the default) keeps it to invites, the code and Steam
  friends; "anyone, in the open games list" also shows it on every Join
  page whose player has the same game version and mods, until someone
  joins, and then no code is needed. Once the other player has joined, choose a save
  with Load Game or start one with New Game, as usual. The other player's
  game loads the same thing by itself.

  The other player either accepts the Steam invite (or uses "Join Game" on
  the host in the Steam friends list), which opens the Co-op page and
  joins by itself, or clicks Join, types the code (and, only to join
  without Steam, the host's address under it), or picks the host from
  "Steam friends hosting", "Open games", "On this network" or "Recent",
  and presses Enter or Connect. A host on this network or a recent one
  still needs the code, unless the game is listed. Open games come
  from a Steam search every 10 seconds, from anywhere in the world, with
  an estimate of the delay to each. A greyed game can't be joined from
  this PC; click it to see why (usually different mods). Then they stay on the Co-op page
  until the mission loads. The page shows both players, what each is
  doing, the connection's delay, how the two games are linked, and the
  save being played.

  - Each player has their own gold and their own equipment, and both get
    the briefing and the shop before every new mission (New Game too).
    The other player's Play Mission starts once the host's mission has
    begun; a small window waits until then.
  - When the host saves, what the other player carries, their loot and
    their shop money are kept with that save (on the host's PC), and they
    get them back when the host loads it, as long as they join under the
    same name (their Steam name). A save made before co-op, or with
    someone else, gives them a copy of the host's equipment instead.
  - The host decides in Settings what each player has to spend in the
    next shop: the loot they stole themselves, everything both players
    stole, or half of that. Gold saved with Persistent Purse stays with
    the player who saved it.
  - The host can also share the shop's stock: what one player buys is
    gone from the other's shop, and what they put back returns to it.
    Something sold out can't come back.
  - Loot objectives ("steal 700 worth") count what both players stole.
  - The host's settings files for the other mods (tp_shop.json,
    tp_tools.json and the rest, in Saved Games) are used by both players,
    so prices, stock and what items do are the same in both games. Each
    player keeps their own Weapon Wheel+, Night Skies, Smoke and Mist,
    Item Looks and co-op settings. Back in single player, your own files
    apply again. The host can turn this off with "shareSettings": "off"
    in its tp_coop.json; then each player uses their own files. A change
    counts from the next time the partner joins or a mission starts.
  - Both players can knock out and fight the guards. The guards turn on
    whoever hit them, and the mission stats count it for that player.
  - Either player can pick up a knocked-out or dead guard, carry him and
    put him down; the body moves in both games. Pickpocketing works for
    both, and a door one player opens, unlocks with a key or picks is open
    for both.
  - Both play at the host's difficulty. Each player earns their own
    achievements and stats: being seen by a guard costs only that player
    Ghost and "Detected?".
  - Arrows, flash bombs and mines thrown by one player work in the other
    player's game too, following the thrower's flight and landing where
    the thrower saw them land.
  - With Taffer's Tools, its thrown tools land in both games the same way:
    smoke bombs, decoy bells, flash mines, burning flares and scouting
    orbs. A flash mine goes off when the host's game says so, in both
    games at once. A flare in your hand lights you in the other player's
    game too. While you're under an Invisibility Potion the host's guards
    can't see you, but in co-op they won't notice you by sound or touch
    either.
  - Meat Bait lands in both games too. The host's creatures go to it, and
    once they have eaten it, it's gone from both games. A Votive Candle set
    down burns in both games; the host's undead keep away from it. Grave
    Dust and Blessed Oil work for both players: the undead live in the
    host's game, so it does what the tool asks, whoever used it. Grave Dust
    covers only the player who used it: the undead still go for the other.
  - After a failed mission, once the host has chosen Restart, the other
    player's Restart takes them to their own briefing and shop, as it
    would in single player. If they click it before the host has chosen,
    it takes them to the Co-op page, where they wait while the host
    restarts the mission or loads a save; either one starts again for
    both.
  - Only the host can save. Saves are the host's normal saves, and they
    hold the campaign for both of you: the other player needs no save of
    their own. To carry on another day, both open the Co-op page, the other
    player joins, and the host loads the last save.
  - During a mission the host can load a save, quick load or restart the
    mission, and the other player's game follows. On a restart both
    players go to their own briefing and shop, with their own money, and
    the mission starts once both have pressed Play. To be asked before a load, the host sets "confirmLoad" to "on"
    in its tp_coop.json; quick load then needs a second press within 3
    seconds. The other player can't load or restart.
  - Opening the game menu (Esc, objectives, map) pauses only your own game.
    The guards run on the host's game, so they stand still while the host
    is in a menu.
  - If the other player leaves or their game is lost, the host can carry on
    alone. If the host leaves, the other player's mission ends. While
    someone is connected, Leave or Esc on the Co-op page asks first.
  - A player can join a mission that is already running (the host's
    partner coming back after a crash, or someone new). The host reads
    "<name> wants to join" at the top left; Esc opens the question, and
    "Let them in" saves the mission and loads it again for both players.
    The new player starts next to the host. A player who comes back gets
    the equipment they had at the host's last save; someone new gets a
    copy of the host's. No answer within a minute counts as "not now".
    "Players can join a running mission" in Settings: "yes, if you let
    them in" (the default), "yes, straight in", or "no, only between
    missions".
  - When one player dies, the mission fails for both, as in the original
    game, and the host restarts it or loads a save. The host can change this
    on the Co-op page (Settings): the dead player comes back after a while,
    or watches the other one until the mission ends. A choice saved there
    with an earlier version is kept.
    Each player chooses there how they watch the other one. Guards and
    creatures leave a dead player alone until they're back.
  - You see where the other player is: their name over them while they're
    on your screen (grey when a wall is between you), and an arrow above
    the light gem that turns to point their way (up is straight ahead).
    Each player picks name and arrow, only one of them, or neither, in
    Settings, and whether to show how far away they are, in metres.
  - Each player picks how they look to the other one in Settings: Garrett,
    a hooded thief, the City watch, Bafford's guard, a mage tower guard or a
    Hammerite, and a colour for it (crimson, midnight blue, forest green or
    ash grey, or as they are). The page shows a picture of your choice.
  - The other player holds what they really hold: their sword, the
    blackjack, or a bow while an arrow is ready, carried upright at their
    side. You see and hear their sword swings, blackjack blows and bow
    shots, and see them flinch when they are hurt. When they draw the bow
    they aim it where they look, up or down. A body they carry lies over
    their shoulder, and on a ladder they climb hand over hand, facing it.
    On a rope or vine they hold on above their head and grip it with their
    legs. In water they tread water or swim. At a lock they crouch and
    work at it, and you see the lock's handle turn as they pick it. They
    reach out when they open a door, pull a lever or pick something up.
  - Co-op messages (who you're waiting for, the host being in a menu, the
    other player dying) appear in a small panel at the top left.
  - After a mission, View Stats shows both players side by side with a
    Together column: loot (with gold, gems and goods), pockets, locks,
    knockouts, damage, kills and so on, the loot there was to find, and
    the shop money each of you gets from it under the host's gold setting.

  Both players need the same game version and the same mods, in the same
  order. If anything differs, both players' Co-op pages say so and list
  the mods that differ.

CONNECTING OVER THE INTERNET
  With Steam, nothing needs setting up: an invite or the join code goes
  through Steam, which links the two games directly when it can and
  through Valve's relay servers when a router is in the way. The page says
  which. The game is a Steam lobby that only our Co-op page uses; Steam
  friends see "Join Game" on the host while it is open.

  Without Steam (or to use an address anyway): on the same home network the
  host appears under "On this network" (the search uses UDP port 5070), or
  use the address the host's page shows. Either way the other player also
  enters the host's code; without Steam the host's page shows a short
  code beside the address for this. Over the internet the host needs one
  of these:
  - port 5069 forwarded to their PC, both TCP and UDP. If the router
    allows it (UPnP), the host's game can ask for this by itself while
    hosting: switch on "Ask the router to forward port 5069" in Settings
    (it is off at first), and the page shows the public address to give
    out. Otherwise set the forward up in the router. The other player
    joins with the host's public address and code.
  - a virtual network such as Tailscale or ZeroTier on both PCs. The other
    player joins with the address that program shows for the host's PC.

KNOWN LIMITATIONS
  - Two players.
  - A player who joins a running mission soon after their old game was
    lost (up to about a minute) waits until the host's game lets go of
    the old one.
  - The game pauses until both players are in the mission; the panel at
    the top left says who you are waiting for.
  - Not tested yet: gongs, and a few mission-specific achievements for the
    other player.
  - If both players trip one of Garrett's spoken lines at the same moment,
    each may hear it twice.
  - Connecting over the internet hasn't been tested yet either; everything
    else was tested with two copies of the game on one PC.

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

# Changelog

Feature status follows `docs/FEATURE_STATUS.md`. "Not 2-PC tested" means the feature works solo or
offline but has not yet been confirmed between two players.

## 0.7.0 (2026-12-27)
### New
- **Prices and opening hours sync:** ticket prices, shop prices and opening hours now match for both players. Shop prices not 2-PC tested. <!-- icon:coin -->
- **Conservation Credits sync:** your friend now sees the host's credits. <!-- icon:star -->
- **Faster joining:** the zoo downloads faster when both connections have room for it. Offline only, not verified in game. <!-- icon:download -->
- **Automatic reconnect:** if a guest's connection drops, the mod tries to rejoin the same room for 2 minutes. Offline only, not verified in game. <!-- icon:network -->
- **Poor connection notice:** you now see a message on screen when the connection is bad. Offline only, not verified in game. <!-- icon:warning -->
- **Lake looks sync:** a tropical or swamp lake now looks the same for your friend. Not 2-PC tested. <!-- icon:water -->
### Fixed
- **Guest crash in Career zoos:** found and fixed a crash caused by the host's staff. <!-- icon:shield -->
- **Much faster undo and redo:** 500 parts now take 2 to 3 seconds to reach your friend instead of 12 to 25. Redoing a habitat takes about 2 seconds instead of over a minute. <!-- icon:undo -->
- **Faster big builds:** when you place 500 parts, your friend is now less than a second behind you. <!-- icon:speed -->
- **Undo crash:** undoing or replacing a ready-made habitat no longer crashes your friend's game. <!-- icon:hammer -->
- **Staff who are hired again** now show up for your friend. <!-- icon:person -->
- **Weather, season and time** now match, whichever player changes them. <!-- icon:weather -->
- **Vehicle station crash:** moving or deleting a station while someone sits in its car no longer crashes the game. Not 2-PC tested. <!-- icon:vehicle -->
- **Friends' cars** are now drawn where they really are, not behind. Offline only, not verified in game. <!-- icon:speed -->
- **Path and stair fences** now stop you on foot. Not 2-PC tested. <!-- icon:fence -->
- **Getting stuck on foot:** if you are trapped, you are put back on your own track. Not 2-PC tested. <!-- icon:path -->
- **Sitting down and standing up** is smoother for your own character. Not 2-PC tested. <!-- icon:person -->
- **Tab key:** your character stays visible when you come back. Not 2-PC tested. <!-- icon:keyboard -->
### In progress
- **Long sessions:** not tested for this version yet. The host's game closed by itself once in testing, and we are looking for the cause. <!-- icon:clock -->
- **Aquarium and DLC fish** do not always show up for your friend. <!-- icon:water -->
- **Vehicles:** a new station can duplicate cars, and the engine sound does not follow a friend's car. <!-- icon:vehicle -->
- **Guests changing to the driver seat** still needs work. The host setting for it is off by default. <!-- icon:vehicle -->
- **Jumping** over small ledges and low borders does not always work. <!-- icon:path -->
- **Seeing your friend:** a friend can stay invisible for up to 40 seconds. <!-- icon:co-op -->

## 0.6.8 (2026-12-22)
### Fixed
- **Guest Career crash:** removed the toy re-seat that came right before every reported guest crash. Likely fix, not reproduced or 2-PC tested. <!-- icon:shield -->
- **Season and weather reach the guest:** changes made by the host now show up for the guest. Not 2-PC tested. <!-- icon:weather -->
- **Better undo and redo:** redo no longer leaves gaps in paths or puts habitat walls beside their place. Not 2-PC tested. <!-- icon:undo -->
- **Less building flicker:** adding a wall to a building no longer makes the whole building vanish and load again for your friend. Offline only, not verified in game. <!-- icon:hammer -->
- **Vehicles:** passengers no longer see driving keys. Not 2-PC tested. <!-- icon:vehicle -->
- **Guests can knock toys around again** in the host's zoo. Offline only, not verified in game. <!-- icon:toy -->
- **Joining players** no longer appear on top of the entrance bus. Not 2-PC tested. <!-- icon:person -->
- **Tab key:** no longer hangs a guest, and returns you to Explore if you came from there. Not 2-PC tested. <!-- icon:keyboard -->
### In progress
- **Guests changing to the driver seat:** the host setting for it is in (off by default), but moving from passenger to driver still needs work. <!-- icon:vehicle -->
- **Path fences:** curved fences stop you on foot, but you can still get through some fences and the ones along stairs. <!-- icon:fence -->
- **Jumping:** the jump plays, but it does not get you over small ledges and low borders yet. <!-- icon:path -->
- **Tab key and your character:** your own character is invisible for a moment after you come back. <!-- icon:keyboard -->
- **Sitting down and standing up:** you can snap back and forth, and the wrong stand-up animation can play. <!-- icon:person -->
- **Vehicles:** a new station can duplicate cars, a friend's car can run at a slightly different speed, and its engine sound does not follow it. <!-- icon:vehicle -->
- **Aquarium and DLC fish** do not always show up for your friend. <!-- icon:water -->
- **Fired staff who are hired again** do not show up for your friend. <!-- icon:person -->
- **Seeing your friend:** a friend can stay invisible for up to 40 seconds. <!-- icon:co-op -->

## 0.6.7 (2026-12-18)
### New
- **Education boards sync:** changing a habitat education board's species now syncs between players. Not 2-PC tested. <!-- icon:paw -->
### Fixed
- **Career feeder crash guard:** capped repeated toy re-seats and paused them right after placing enrichment to prevent the guest Career crash. Not 2-PC tested. <!-- icon:shield -->
- **Faster aquarium undo:** undoing wide-spread builds now deletes parts in one batch instead of one by one. Not 2-PC tested. <!-- icon:undo -->
- **Step height climbs ledges:** raised step height now lets avatars climb ledges cleanly. Not 2-PC tested. <!-- icon:path -->
- **Cash $0.01 drift fix:** guest cash now compares in integer cents to avoid one-cent rounding drift. Not 2-PC tested. <!-- icon:coin -->
- **Bug reporter & UI polish:** added scrolling, Shift+Enter newlines, Ctrl+A/C/X/V clipboard support, white tag icons, and accurate crash-log metadata. Clipboard keys not verified in game. <!-- icon:menu -->
- **Explore camera cleanup:** removed door-open animations and Donate / Read Info popups while walking. Offline only, not verified in game. <!-- icon:co-op -->
### Known issues
- **Season & education lag:** investigating why host season slider changes do not reach the guest and why guest education score updates lag in Career. <!-- icon:sync -->

## 0.6.6 (2026-12-15)
### Fixed
- **Undo works after placing large habitats:** Ctrl+Z could stop working after placing a big ready-made habitat. Not 2-PC tested. <!-- icon:undo -->
- **Fixed a crash when adding feeders:** the game could crash if a second feeder was placed over one an animal was using. Likely fix, not reproduced or 2-PC tested. <!-- icon:paw -->
- **Co-op menu now shows on slower PCs:** if your game took a while to start, the co-op options could be missing from the main menu. Not 2-PC tested. <!-- icon:menu -->
### Known issues
- **Looking into connection freezes:** the guest can sometimes stop receiving updates from the host, so we now log more to find out why. <!-- icon:sync -->

## 0.4.0 (2026-11-28)

This release was packaged without a fresh live autotest run (offline tests pass 23/23).

### New
- **4-seat Research Vehicles:** the buggy works in every Sandbox, Challenge and Career zoo with the Research
  Outpost unlocked. It has a driver, a front passenger and two back passengers, with seat prompts at each door,
  `Q` / D-pad Up to swap seats, passenger first- and third-person cameras, seated emotes, headlights (`L`),
  door exits that avoid obstacles, auto-opening safari and habitat gates, and vehicle recall. Solo seating and
  clipping are verified; multiplayer ride-along is not 2-PC tested yet.
- **Career / Story mode sync:** chapter, stage and objective progress stays in step between Host and Guest, so
  shared tutorial steps no longer softlock or drift apart. Not 2-PC tested.
- **Terrain sync:** terrain brush strokes, shape stamps (cube, sphere, cylinder, pyramid, wedge) and height stamps
  (mountains, valleys, canyons) now sync. Remote terrain edits wait while you are sculpting, which prevents a
  known terrain-preview crash. Not 2-PC tested.
- **World interactions:** sit on benches, chairs and picnic tables (both sides), walk up to seats naturally,
  open single and double scenery doors, and hold props in hand.
- **Walk together:** head tracking follows the camera with natural neck limits, avatars follow slopes and stairs
  more smoothly, avatars float in deep water, and you can walk through scenery door frames, archways and glass
  tunnel gates. Aquarium staff doors stay blocked.
- **Premade blueprints** from the game's own database are sent whole, including habitat, roof net, decoration,
  water and terrain edits. Offline only, NOT verified in game.

### Fixed
- Premade aviaries no longer arrive as several copies, as copies with only walls and a net, or without their
  terrain changes. Offline only, NOT verified in game.
- Placing a friend's habitat no longer removes the roof net from a neighbouring habitat.
- Mirrored paths no longer land 83 cm too low, and drawing your own path right after a friend's edit is no
  longer dropped. Paths are still PARTIAL (see Known issues).
- Batch demolishes (Multi-Select) now send every selected part, not only one of them.
- A friend's blueprint now flattens and joins the terrain the same way the game does for your own.
- The terrain grid preview no longer stays visible after a friend places a blueprint.
- Name tags no longer show a localisation parse error for player names.
- Animals that drift far from their position on the host are corrected, and a habitat animal missing on the
  Guest is spawned once.
- "Return to Menu" from a Career or Scenario completion screen is now handled by the save guard.

### Known issues
- Paths: chunks can be missing, duplicated or left behind, and undo/redo of path edits is unreliable.
- Fences and habitat walls are not applied on the receiving side (turned off: rebuilding them froze the game).
- Steam invite join, redo (`Ctrl+Y`), and lake removal/undo still need 2-PC testing.

## 0.3.0 (2026-11-26)

- Initial public release.

# AeroRef — Per-System Monetization Roadmap

Business model: each schematic system type sells separately in the App Store. Users pay to
unlock each type, so each one needs its own unique, attractive animation to justify a
standalone purchase.

**Pricing decision (locked in):**
- Free tier: **OXYGEN system** — the simplest of all systems, chosen specifically for this
  role. Built (see §0) — catalog items, medium file, and signature shimmer/color all in place.
- All other systems: paid, purchased either separately per system (à la carte) — buying one
  system type unlocks only that type, for any current or future aircraft — or as a bundle via
  the paywall's own BUY ALL SYSTEMS 20% OFF! button (unlocks every paid systemType at once;
  same "simulate, no real payment" testing backdoor as the single-system purchase, see
  `simulatePurchaseAllSystemsPressed`, main.lua). Revises this doc's earlier "no bundle option"
  call. Exact per-system/bundle price TBD — decided when the app is ready to ship, not before.

## Pick up here (on the Mac, as of 2026-12-31)
Done and pushed: a system that's no longer owned opens view only, and the StoreKit 2 bridge is written and tested
against a stand-in for StoreKit. It isn't in the LÖVE Xcode project yet, so refunds don't lock anything so far.
1. [ ] Pull `master` in AeroRef
2. [ ] Commit or back up `~/softDev/love2d_AeroRef`, which is only on the Mac
3. [ ] Install the bridge there: open Claude Code in that folder and have it follow the install steps in AeroRef's
       `devAdmin/ios/README.md` (it replaces the StoreKit 1 code in `src/common/ios.mm`)
4. [ ] Pack and inject the app so the build has the new `main.lua`, and build it in Xcode
5. [ ] Run it with `AeroRef.storekit` selected and go through the test checklist in that README, refunds first
6. [ ] Then check off "Native half of the above" in §1

Can be done on either computer:
- [ ] **Before release:** with purchases turned off on a device (parental controls), the paywall falls back to the
      simulated purchase and unlocks the system for free (`purchaseSchematicPressed`, `purchaseAllSystemsPressed`,
      `_openSchematicPaywall`). On iOS it should say purchases aren't allowed; keep the simulation for desktop
- [ ] Two GUI tests are both named `gdsGui_general_isTouchInSafeArea(correct)_test`, so the second never runs:
      rename one (`unitTests_gdsGuiLib.lua`)

## 0. Build the OXYGEN system (new, free-tier anchor)
- [x] Design its catalog: SOURCE (OXYGEN TANK, bottle/generator), PATH (MANIFOLD, reusing the
      existing generated tube-split pattern), GATE (SHUTOFF VALVE, reusing SWITCH sprites), SINK
      (OXYGEN OUTLET — the same generic "user-named sink" treatment ACTUATOR got, via
      `suggestedName`; since split into CREW MASK, PASSENGER MASK and THERAPEUTIC MASK)
- [x] Decide its medium: a pressurized-gas system like BLEED AIR/PRESSURIZATION (DUCT
      connectors, shimmer flow) — registered via `model/media/oxygen.lua`, same shape as
      `hydraulic.lua`/`bleedAir.lua`
- [x] Give it its own signature idle/flow animation (see §2) — own saturated green + shimmer
      speed/band/alpha tuned between BLEED AIR's and PRESSURIZATION's
- [x] Add the new system type to `SCHEMATIC_CATALOG` (listed first) — the systems gallery
      derives its tiles from `SCHEMATIC_CATALOG` directly, so no separate gallery wiring was
      needed. No `SYSTEM_THUMBNAILS` entry yet (needs a dedicated sprite asset) — falls back to
      the gallery's default elements/wires mini-diagram preview until one is made

## 1. Paywall / entitlement architecture
- [x] Decide the free tier — see pricing decision above (OXYGEN free, rest paid separately per
      system — à la carte, no bundle — at a TBD price each)
- [x] Add an `entitlements` table (which systemTypes are unlocked) — persisted like `appSettings`
      (`appSettings.entitlements`, keyed by systemType, OXYGEN never gets a key and reads as
      entitled unconditionally via `_isSystemTypeEntitled`). StoreKit-launch validation still
      TODO — this is the local-flag half only, same placeholder status `schematicUnlocked` already
      had. The paywall's "Simulate Purchase" button is the testing backdoor —
      `unlockSystemTypeForTesting(systemType)` grants only the one systemType the paywall was
      opened for (matches the à la carte pricing decision above; revised from an earlier
      all-paid-systems-at-once version once that decision changed). `_openSchematicPaywall`
      (main.lua) tracks which systemType a given paywall visit is about
      (`_paywallTargetSystemType`), set by both real redirect sites so the paywall's title/body
      name the specific system and Simulate Purchase only unlocks that one
- [x] Gate the systems gallery: a locked tile (`_systemGalleryItems`' `item.locked`/`.lockedLabel`)
      draws dimmed with a padlock + "PREMIUM" via the gallery widget's new `_galleryLock.draw`
      (schematic_gdsGuiLib.lua) — purely cosmetic, same arm's-length relationship `_galleryBadge`
      already has. The real gate is in `schematicSystemGallerySelected`, which redirects to
      `SchematicPaywall` for a locked systemType on either the "not yet created" placeholder tile
      or an already-created system's tile, before ever creating/opening/menu-ing it. No specific
      price shown yet (exact number still TBD at ship time, per the pricing decision above). No
      hero teaser *animation* yet — that's tied to §2's per-system signature animations, still TBD
- [x] Gate schematic creation/editing itself (not just the gallery tap) — removed the old
      whole-feature `schematicUnlocked` paywall check from `navBackToSchematicHome`/
      `navGoToSystemSchematic` entirely (OXYGEN must stay reachable with zero purchases at all,
      per the free-tier decision), and added the same `_isSystemTypeEntitled` check to
      `navGoToSystemSchematic`'s "jump straight back into the live canvas" shortcut (the one other
      path, besides the gallery tap, that can reach `_openSystemIntoCanvas` for an existing
      system) — a system opened while entitled, or opened before entitlements existed, no longer
      stays reachable once its systemType is locked. No deep-link/duplicate mechanism exists in
      this app to worry about beyond that. Still open: `appSettings.entitlements` itself can get
      out of sync with a real purchase once StoreKit exists (see the unchecked bullets below)
- [x] "Restore Purchases" button, and a launch-time StoreKit sync so a reinstall/new device recognizes
      prior purchases — see §3's own detailed entry on the native bridge + `main.lua` wiring. The
      button (Settings page) always alerts on completion/failure; the launch-time sync (`love.load`)
      runs the identical call silently (`_iapRestoreIsUserInitiated` gates the alert) so a normal
      boot that restores nothing doesn't pop a dialog every time
- [x] Decide bundle pricing (all systems at a discount) vs. à la carte only — both: à la carte
      per-system purchase stays the default, and a 20%-off buy-all-systems bundle is now also
      offered from the paywall (see pricing decision above)
- [x] Handle "already have a schematic in a system you no longer own" (refund, family-sharing revoke): it opens
      view only (`_isViewOnlySystem`), with no editing, controls or dock, and its saved work is left alone until
      it's bought again. One with nothing on it goes to the paywall
- [ ] Native half of the above: `devAdmin/ios/AeroRefStore.swift`, a StoreKit 2 bridge that reports everything
      the user owns at launch and on every change. Written, but not yet in the LÖVE Xcode project: install and test it
      on the Mac as its README.md says. Until then nothing re-locks, and a new device needs RESTORE PURCHASES

## 2. Per-system "signature animation"
The mechanical pieces exist (flow dashes, shimmer, leak spray/puffs, idle pulse). What's missing is a
distinct *identity* per system, not just functional cues:
- [x] **ELECTRICAL** — define its own idle/hero motion: decided the existing breathing glow pulse
      (`_glow` in schematic_gdsGuiLib.lua) IS the signature, as-is — no traveling-spark/dash motion
      added on top. (Considered: fast marching dashes reusing HYDRAULIC/FUEL's mechanism, discrete
      spark dots, an irregular/flickering pulse — user chose to keep the current smooth breathing
      glow unchanged.)
- [x] **HYDRAULIC** — red/orange dashes + leak spray + idle pulse (built). Confirmed reachable: traced
      `_colorForSource`/`_colorForPoweredNode` (main.lua) and they're medium-agnostic — not a bug.
      The gray came from `_colorForSource`'s own deliberate rule that a source with no PRESSURE
      value entered yet (still `entity.voltage` internally) shows flat gray rather than a guessed
      powered color — same rule ELECTRICAL's sources are subject to, just never hit because every
      electrical demo/seed/test canvas sets a VOLTAGE and nothing analogous seeds HYDRAULIC's
      PRESSURE. Locked in with a new test,
      `colorForPoweredNode_hydraulicPressureReachesPoweredColorTest`, proving the real red-orange
      constant (`model/media/hydraulic.lua`'s `style.powered`) is reached once PRESSURE is set.
      No code change needed. Follow-up not done here: PRESSURE isn't actually enforced as required
      on a HYDRAULIC source (the main.lua comment calling it "Required" is aspirational, unchecked
      anywhere) — worth revisiting under §4's save/validation sweep if a tester hits this again
- [x] **FUEL** — the amber tint already existed (`model/media/fuel.lua`'s `style.powered`), and the
      dash speed/length were already slower/longer than HYDRAULIC's — just not enough of a
      qualitative difference on their own. Leaned into the tank wave-fill per the TODO's own
      suggestion: added a per-medium `wave` override (`model/media/fuel.lua`'s new `wave` table —
      slower speed, fewer cycles, smaller amplitude than the shared default), threaded through a
      new `gdsGui_schematic_setWaveStyle`/`canvas.waveStyle` (schematic_gdsGuiLib.lua), read by
      `_shapePoly.drawLevel`, same optional-override-with-fallback shape `flowStyle` already has
      for the dash/shimmer animation. HYDRAULIC's RESERVOIR is untouched — no `wave` table of its
      own, so it keeps the original shared constants unchanged. FUEL's tank now visibly sloshes
      lazier/flatter (viscous) than a hydraulic reservoir's quicker multi-ripple
- [x] **BLEED AIR** — added a real heat-haze wiggle: `_pipes.strokePieceWavy`
      (`schematic_gdsGuiLib.lua`) samples each shimmer band as a polyline and offsets it
      perpendicular to the duct by a sine wave (amplitude, period, speed all opt-in via the
      flow table's new `wiggleAmp`/`wigglePeriodPx`/`wiggleSpeed`), scaled down per band by the
      same `crossFrac` the band's own width already scales by so the narrow bright core wobbles
      less than the wide faint glow. `model/media/bleedAir.lua`'s `flow` table is the only one
      that sets these three fields — a plain `_pipes.strokePiece` straight stroke otherwise,
      zero behavior change for FUEL/HYDRAULIC's dashes or PRESSURIZATION's own shimmer
- [x] **PRESSURIZATION** — stays smooth (no wiggle — cooled, settled cabin air next to hot
      engine/APU bleed air), and its pacing now actually ties to live cabin-altitude data instead
      of a fixed dial, closing the "just gentler" gap the code comment flagged. Added real numeric
      plumbing for CONTROLLER's `RATE` property (its own `defaultProperties` row, free text until
      now, same as every other system's custom properties): a new
      `gdsGui_schematic_setNumericPropertyKeys`/`canvas.numericPropertyKeys` hook
      (`schematic_gdsGuiLib.lua`) flags a key's property-grid row numeric at both placement and
      edit time, fed from `model/media/pressurization.lua`'s new `numericPropertyKeys = {RATE =
      true}` (`CABIN ALT` stays plain free text — it's a setpoint, not a tempo, and nothing reads
      it back). `main.lua`'s new `_pressurizationControllerRateFPM` scans the canvas for a numeric
      `RATE` value; `_refreshPressurizationFlowPace` (gated on `systemType == "PRESSURIZATION"`,
      same explicit-check pattern `schematicRefreshGlow` uses for ELECTRICAL) maps `|RATE|` up to
      2000fpm onto the shimmer's `speedPxPerSec` (16 px/s idle/no-CONTROLLER up to 40 px/s at a
      brisk climb/descent) and overwrites `canvas.flowStyle` with it — called once when the system
      opens and again from `schematicCanvasChanged()`, so typing a new RATE re-paces the shimmer
      immediately, not just on next open. Locked in with
      `pressurizationControllerRateFPM_readsNumericRatePropertyTest` and
      `..._blankOrMissingReturnsNilTest`
- [x] Per system: a short looping "hero" preview (2-4s) usable both as the in-app locked-tile teaser and
      as App Store marketing material — built the in-app half: a new, self-contained animation primitive
      (`gdsGui_schematicHeroPreview_draw`/`_heroPreview.*`, schematic_gdsGuiLib.lua) that redraws a
      throwaway elements/wires/controls list scaled into an arbitrary rect, with each wire carrying its
      medium's own signature motion — marching dashes for a "dash" medium, a soft traveling pulse for a
      "shimmer" medium, or just `_glow`'s existing breathing-alpha pulse for a medium with no `.flow` table
      at all (ELECTRICAL/FLIGHT CONTROLS). Deliberately a separate function from the existing static
      `_drawMiniDiagram`, not an extra parameter on it, so this new path can't regress that function's own
      already-shipped gallery-tile rendering. Wired into the SchematicPaywall page (previously just a
      generic "PREMIUM FEATURE" text block, identical for every system) via `_buildPaywallPreview`/
      `_drawSchematicPaywallPreview` (main.lua): `_openSchematicPaywall` now builds and caches one
      system's own demo circuit (reusing `_buildDemoCatalogSystem`, the same data that backs the free DEMO
      AIRCRAFT showcase) plus its medium's `.style.powered` color/`.flow` table, drawn every frame via the
      existing `preButtonDrawHook` slot. Found and fixed a real bug along the way while tracing this:
      `demoAircraftBaked.lua`'s baked-override table was still keyed `"BLEED AIR"` (both the outer key and
      the inner `systemType` field) from before that system was renamed to PNEUMATICS (see §2's own
      history above) — `_buildDemoCatalogSystem` looks up the override by the *current* systemType string,
      so PNEUMATICS' hand-built demo circuit was silently dead/unreachable until this fix; it (and every
      other system's hero preview) now actually shows its own real wired circuit, not the generic
      1-source/1-sink fallback template. Locked in with `heroPreviewPolylineLengthTest` (gui suite, pure
      polyline-length math, no graphics context needed) and `paywallPreviewResolvesMediumTest` (app suite —
      HYDRAULIC resolves its own dash motion/color, ELECTRICAL resolves no motion at all). Verified the
      app loads and runs with no errors via an isolated throwaway-identity `love` instance (separate save
      directory, never touching the real one) rather than real on-device interaction — live visual
      confirmation of the paywall screen itself is still outstanding. Still open: the actual *App Store
      marketing material* half — screen-recording this running loop into a video/GIF — is a manual capture
      step outside what LÖVE2D/this codebase can produce (no video/GIF export exists, or is planned,
      in-engine)
- [x] Settle on a consistent visual language across the 5 (color, motion style, leak behavior) so they read
      as a family of products, not unrelated reskins — audited all three axes across all 6 media files
      (`model/media/*.lua`):
      - **Color**: already fully consistent — every medium shares the identical
        `unpowered = {0.55,0.55,0.55,1}` gray (the one anchor that reads as "one app's design system"),
        each medium's own `powered` hue is unique across all 6 (yellow/red-orange/amber/light-blue/
        pale-green-cyan/saturated-green, no collisions), and `magnitudeLabel`/`magnitudeUnit` follow one
        shared VOLTAGE-or-PRESSURE/V-or-PSI convention. No change needed.
      - **Motion style**: already a coherent, physically-grounded split, not arbitrary per-system
        tuning — liquid media (HYDRAULIC/FUEL) march dashes, gas media (BLEED AIR/PRESSURIZATION/OXYGEN)
        sweep a soft shimmer, ELECTRICAL breathes a glow pulse — tied to what each medium actually IS
        (droplets vs. compressible gas vs. current), not a style pick per system. IDLE PULSE (a liquid
        pipe holding pressurized fluid but not moving) is deliberately liquid-only too
        (`_pipes.drawAllFlow`'s own comment: "a gas duct has no such in-between state... looksPowered is
        binary") — confirmed intentional, not a gap: a gas DUCT's powered/unpowered split has no
        third "holding still" state the way a liquid's fluidPercent/fluidMoving pair does.
      - **Leak behavior**: found and fixed a real inconsistency here. `_pipes.drawOpenPortLeaks`
        (schematic_gdsGuiLib.lua) — a source/manifold's own disconnected port spraying/puffing, as
        opposed to `_pipes.drawLeak`'s wire-dead-end case — was gated `if not _pipes.isLiquid(canvas)...
        then return end`, categorically excluding every gas DUCT system, while `_pipes.hasFlow`'s own
        header comment already establishes the house rule that only the genuinely liquid-specific passes
        (drained-pipe visual) should ever gate on `isLiquid` outright — every other flow/leak pass is
        meant to dispatch BY medium, not exclude one. Changed the gate to `canvas.mode ~= "control"` only,
        with `isLiquid` now purely picking the renderer (`drawLeakSprayAt` droplets vs. `drawAirPuffsAt`
        puff rings), matching `drawLeak`'s own existing dispatch shape exactly. Updated `hasFlow`'s own
        header comment to state the corrected rule. Verified live (placed a BLEED AIR SOURCE with an
        unwired port in a throwaway test aircraft, switched to control mode): no visible change today —
        traced why and confirmed it's expected, not a bug in the fix: no "source" catalog item in ANY
        system (liquid included) authors an explicit `terminals` array, and the MANIFOLD "path" branch's
        own wetness check (`pathElementIsWet`'s `w.fluidMoving`) is liquid-only (model/fluid.lua never
        runs for gas), so neither branch is reachable by today's catalog for gas regardless of this fix.
        The fix is still correct and worth keeping — it removes an unjustified categorical exclusion and
        future-proofs the day a gas catalog item gets explicit terminals (or `pathElementIsWet` is
        ever generalized), rather than needing this same discovery repeated later. Test aircraft/data
        used for the live check was deleted afterward — no save-file residue

### Remaining element sprites
**Workflow for every item below — follow in order, don't skip ahead:**
1. Suggest the next catalog item below that still needs its own artwork.
2. Wait for the user to confirm which element to actually do next.
3. Present 3 sprite concepts for it. For each, open the generated PNG at min/mid/max
   zoom-level sizes, for every visual status that element has (powered/unpowered tint,
   on/off, any other sprite-swap state) — not one static preview at one size.
4. Wait for the user to select and approve exactly one of the 3 concepts.
5. Only then wire the approved sprite into (a) the SCHEMATIC_CATALOG entry (spritePath,
   plus a `_convertLegacySchematicSystem` migration if an existing save could have one
   already placed) AND (b) the DEMO AIRCRAFT system (`_DEMO_CIRCUITS`/
   `_buildDemoCatalogSystem`, or a `demoAircraftBaked.lua` override) so the finished
   element actually shows up in the free showcase, not just reachable from the catalog.

These catalog elements still draw as plain circles/rectangles and need their own artwork
(38 elements, 44 catalog items; checked ones are done: 38 of 38, all done). OXYGEN, FIRE PROTECTION,
PRESSURIZATION, FUEL, POWERPLANT, AIR CONDITIONING, ICE AND RAIN PROTECTION and FLIGHT CONTROLS are finished. DUCT (PNEUMATICS, ICE AND RAIN PROTECTION) dropped off this list — renamed to
DUCT MANIFOLD and confirmed it already gets the same procedurally-generated tube-split graphic
every other MANIFOLD does (same componentType "path" + shapeType "rect" + no sprite signature
`schematicElementPlacementConfigured` matches), so it never needed dedicated artwork; it was only
ever a naming gap. CONTROLLER (PRESSURIZATION) is done: twin round gauge dials (CABIN ALT, RATE)
on the same mounting-plate/corner-rivet house style as the other sprites, `_CONTROLLER_SPRITE_PATH`
("Sprites/element_controller.png"), wired onto the catalog entry and backfilled for existing saves
via a new `_convertLegacySchematicSystem` block (same shape/size as always, so only the spritePath
needed adding). SAFETY VALVE (PRESSURIZATION) is done too, following the new workflow above: 3
concepts presented (poppet vent valve, spring-loaded profile, pop-off cap with slash), user picked
the poppet vent valve — concentric bezel rings + 4 radial vent slots + a poppet seat ring, all three
cutouts doubling as the FLOW sprite's "escaping air" zones (`_safetyValve.BODY`/`.FLOW`,
"Sprites/element_safetyValve.png"/"...Flow.png"). Wired onto the catalog entry (shapeType flipped
circle -> rect, same as every other circle-to-sprite conversion), backfilled via
`_convertLegacySchematicSystem`, and already live in the DEMO AIRCRAFT since `_DEMO_CIRCUITS.
PRESSURIZATION` has used SAFETY VALVE as its `sink` all along — bumped `_DEMO_AIRCRAFT_REVISION`
19 -> 20 so existing saved demo aircraft rebuild and pick up the new art. MODE SWITCH
(PRESSURIZATION) is done: 3 concepts presented (rotary selector, toggle switch, split legend button),
user picked the toggle — lever up at AUTO, down at MANUAL (`_MODE_SWITCH_SPRITE_PATHS`), now 4 x 4 like
TEST SWITCH, backfilled for existing saves, and added to the DEMO AIRCRAFT, whose
PRESSURIZATION system now has one of everything in its catalog (`_DEMO_AIRCRAFT_REVISION` 20 -> 24). In control mode it also works, with a
CONTROLLER placed: the controller's sheet sets the cabin altitude and rate, up to the limits in its
PROPERTIES menu, and at AUTO it works the outflow valve to get there; at MANUAL the user sets
how far open the valve is on that sheet (50% holds the cabin);
CABIN DUMP on the sheet holds it open over either (`_cabin`, main.lua). ENGINE (FUEL, POWERPLANT) is done: a turbine
engine cut open and seen from above, now 13 x 8 and placed with its inlet up, a port on each side of its combustor. While fuel or oil reaches it in control mode the
compressor stages turn, the burner cans glow red and the turbine stages turn four times as fast
(`_engine`, main.lua; drawn by the library's `gdsGui_schematic_setRotorSprite`). Saved engines grow
to the new size clear of their neighbors where there's room (`_growSavedElement`), and
`_DEMO_AIRCRAFT_REVISION` went 24 -> 29. OIL COOLER (POWERPLANT)
is done: 3 concepts presented (serpentine radiator, round core, core in an air duct), user picked the
serpentine, 6 x 4, its tube filling with oil (`_oilCooler`), and it sits in the demo's oil line
(`_DEMO_AIRCRAFT_REVISION` 30). OIL FILTER (POWERPLANT) is done too: canister, in-line strainer and
filter symbol presented, user picked the symbol, 4 x 4 (`_oilFilter`), ahead of the cooler in the demo
(`_DEMO_AIRCRAFT_REVISION` 31). STARTER (POWERPLANT) is done: rotary selector, push button and starter
motor presented, user picked the motor, 4 x 4; ON slides its pinion into the ring gear and both turn in
control mode (`_starter`), and the demo has one (`_DEMO_AIRCRAFT_REVISION` 32). IGNITION (POWERPLANT) is done: igniter plug,
exciter box with igniter, and lighted button presented, user picked the exciter box, 4 x 4; ON lights its
bolt and the plug sparks (`_ignition`), in the demo too (`_DEMO_AIRCRAFT_REVISION` 33). PACK (AIR
CONDITIONING) is done: air cycle machine, cut-open unit and hot-to-cold box presented, user picked the
air cycle machine, 6 x 4, its two wheels spinning while air flows (`_pack`), in the demo
(`_DEMO_AIRCRAFT_REVISION` 34). `_inlineArt` converts saved plain or split-pipe ones. HEAT EXCHANGER (AIR CONDITIONING) is done: cross-flow core, shell and tube, and
diagram symbol presented, user picked shell and tube, 6 x 4, cooling air drifting round its tubes
(`_heatExchanger`), ahead of the pack in the demo (`_DEMO_AIRCRAFT_REVISION` 35). WATER SEPARATOR (AIR CONDITIONING) is
done: cyclone, vane box and diagram symbol presented, user picked the symbol, 4 x 4, its drop blue
while air flows (`_waterSeparator`), after the pack in the demo (`_DEMO_AIRCRAFT_REVISION` 36). RECIRCULATION FAN (AIR
CONDITIONING) is done: duct fan, blower and fan with circling arrows presented, user picked the arrows,
4 x 4, inlet and outlet like a pump (`_recircFan`), feeding the demo's air outlet past a check valve
(`_DEMO_AIRCRAFT_REVISION` 37). CABIN TEMP CONTROLLER (AIR CONDITIONING) is done: variants of the pressure
CONTROLLER's plate presented, user picked the dial and thermometer, 4 x 3; its control-mode sheet
sets a cabin temperature that is reached while pack air flows (`_cabinTemp`), in the demo
(`_DEMO_AIRCRAFT_REVISION` 38). ANTI-ICE OUTLET (ICE AND RAIN PROTECTION) is done: wing leading edge, spray
tube and no-ice symbol presented, user picked the spray tube, 4 x 4, warm air blowing from its holes while
air flows (`_antiIceOutlet`), in the demo (`_DEMO_AIRCRAFT_REVISION` 39). ICE DETECTOR (ICE AND
RAIN PROTECTION) is done: probe, detector box and light beam presented, user picked the probe, 4 x 4, its
control-mode ICE/CLEAR button growing ice on it (`_iceDetector`), in the demo
(`_DEMO_AIRCRAFT_REVISION` 40). ICE WARNING LIGHT (ICE AND RAIN PROTECTION) is done: ICE lettering, snowflake,
and both presented, user picked the lettering, 4 x 4, amber on the fire light's plate; now an element lit by
its linked ice detectors (`_iceLight`), in the demo (`_DEMO_AIRCRAFT_REVISION` 41). PITOT HEAT (ICE AND RAIN PROTECTION)
is done: plain tube, tube with heating coil and tube with rising heat presented, user asked for the tube red
when ON and picked the coil, 4 x 4 (`_pitotHeat`), in the demo (`_DEMO_AIRCRAFT_REVISION` 42). `_knobArt`
converts saved plain knobs. WINDSHIELD HEAT (ICE AND RAIN PROTECTION) is done: cockpit windshield, single pane and
defrost symbol presented, user asked for one windshield as wide as the jet background's, with an even number of
panes up to 6; wall to wall on the nose (about 20 x 7.5), PANES 2, 4 or 6 at placement and in PROPERTIES (`_windshieldHeat`), the first control that
isn't square (`gdsGui_schematic_setControlHeightRatio`), on the demo's nose (`_DEMO_AIRCRAFT_REVISION` 43).
AUTOPILOT SERVO (FLIGHT CONTROLS) is done: motor with cable drum, servo with swinging arm and lighted AP button presented,
user picked the arm, 4 x 4, green and tilted when ON and swinging in control mode (`_autopilotServo`, the library's
`swing`); the demo has one on each elevator and one on the rudder, unwired (`_DEMO_AIRCRAFT_REVISION` 44). FLIGHT CONTROLS also has two kinds of connector now, CABLE and
HYDRAULIC LINE (`_FLIGHT_CONTROL_LINES`, `w.connectorKind`); older lines are cables.
CABLE RUN is gone from the catalog, since a CABLE does its job; cables run round a pulley at each bend.
Both kinds are drawn as a supply line and its return, running opposite ways, and only between a source and a sink that's
on the move (`_feedConnectors`, the library's `markRuns` and `drawPair`).
HYDRAULIC's pipes are the same kind of pair (its medium's `isClosedLoop`): an actuator's rod slides, fluid moves only
meanwhile (or for a leak or a filling tank), and what an actuator takes comes back to the reservoir.
CONTROL SURFACE needs no sprite: a 6 x 3 rectangle, reshapable as a fuel tank, with 2 (UP, DOWN) or 4 (UP, 1, 2, FULL)
POSITIONS and two hinges on its HINGE SIDE, moved from its control-mode pop-up while force reaches it (`_surface`, `_DEMO_AIRCRAFT_REVISION` 45).
BELLCRANK (FLIGHT CONTROLS) is new and done: torque tube, bellcrank and torque tube with clutch presented, user picked the
bellcrank, 6 x 6; its LINK, SAME or OPPOSITE, makes the surfaces on its two cables move together (`_bellcrank`, the
library's `setTiltingSprite`), in the demo between two ailerons (`_DEMO_AIRCRAFT_REVISION` 46).
CONTROL COLUMN (FLIGHT CONTROLS) is done: yoke, column from the side, center stick and the view from above presented, user
settled on the yoke with its column and base below, 6 x 6. A tap in control mode shows four arrows round it (the library's `_nudge`),
each press a fifth of the way; surfaces follow by their MOVES AS (`_column`, `_surface.role`), `_DEMO_AIRCRAFT_REVISION` 47.
TRIM ACTUATOR (FLIGHT CONTROLS) is done: jackscrew, trim tab and trim wheel presented, user picked the jackscrew, 4 x 4, its nut
riding the screw in control mode in the color of the WIRE on it (`_trimActuator`, the library's `slide` and `wireColorAt`), with
ports on its motor and gearbox. WIRE is FLIGHT CONTROLS' third connector, for electrically powered controls: a single line,
ELECTRICAL's yellow when live (`isWire`, `_pipes.drawKindWire`). The demo's drives a surface of its own (`_DEMO_AIRCRAFT_REVISION` 48).
STALL WARNING (FLIGHT CONTROLS) is done: stick shaker, STALL light and stall vane presented, user picked the stick shaker, 4 x 4,
its weight and shake marks red when ON, shaking in control mode (`_stallWarning`, the library's `shake`), unwired in the demo
(`_DEMO_AIRCRAFT_REVISION` 49).
FEEL COMPUTER (FLIGHT CONTROLS) is done: feel graph, spring and piston and light to heavy dial presented, user picked the graph, 4 x 4,
its dot at the AIRSPEED set in control mode and its curve steeper with GAIN, now LOW, NORMAL or HIGH (`_feelComputer`, the library's
`setGraphSprite`); it shows the feel only, and is unwired in the demo (`_DEMO_AIRCRAFT_REVISION` 50):
- [x] ANTI-ICE OUTLET (ICE AND RAIN PROTECTION)
- [x] AUTOPILOT SERVO (FLIGHT CONTROLS)
- [x] BELLCRANK (FLIGHT CONTROLS)
- [x] BLEED AIR SOURCE (PNEUMATICS, PRESSURIZATION)
- [x] CABIN TEMP CONTROLLER (AIR CONDITIONING)
- [x] CONTROL COLUMN (FLIGHT CONTROLS)
- [x] CONTROL SURFACE (FLIGHT CONTROLS)
- [x] CONTROLLER (PRESSURIZATION)
- [x] CREW MASK (OXYGEN)
- [x] DISCHARGE NOZZLE (FIRE PROTECTION)
- [x] ENGINE (FUEL, POWERPLANT)
- [x] FEEL COMPUTER (FLIGHT CONTROLS)
- [x] FIRE BOTTLE (FIRE PROTECTION)
- [x] FIRE DETECTOR (FIRE PROTECTION)
- [x] FIRE WARNING LIGHT (FIRE PROTECTION)
- [x] HEAT EXCHANGER (AIR CONDITIONING)
- [x] ICE DETECTOR (ICE AND RAIN PROTECTION)
- [x] ICE WARNING LIGHT (ICE AND RAIN PROTECTION)
- [x] IGNITION (POWERPLANT)
- [x] MODE SWITCH (PRESSURIZATION)
- [x] OIL COOLER (POWERPLANT)
- [x] OIL FILTER (POWERPLANT)
- [x] PACK (AIR CONDITIONING)
- [x] PASSENGER MASK (OXYGEN)
- [x] PITOT HEAT (ICE AND RAIN PROTECTION)
- [x] PRESSURE GAUGE (OXYGEN, FIRE PROTECTION)
- [x] PRESSURE REGULATOR (OXYGEN)
- [x] RECIRCULATION FAN (AIR CONDITIONING)
- [x] RELIEF VALVE (OXYGEN, FUEL)
- [x] SAFETY VALVE (PRESSURIZATION)
- [x] STALL WARNING (FLIGHT CONTROLS)
- [x] STARTER (POWERPLANT)
- [x] TEST SWITCH (FIRE PROTECTION)
- [x] THERAPEUTIC MASK (OXYGEN)
- [x] THERMAL DISCHARGE INDICATOR (FIRE PROTECTION)
- [x] TRIM ACTUATOR (FLIGHT CONTROLS)
- [x] WATER SEPARATOR (AIR CONDITIONING)
- [x] WINDSHIELD HEAT (ICE AND RAIN PROTECTION)

## 3. In-App Purchase / App Store technical setup
- [x] Feasibility investigated — see Appendix below. **Verdict: feasible.**
- [x] Pick StoreKit 1 (Objective-C++, fits existing `ios.mm` pattern, no new language) vs. StoreKit 2
      (Swift, nicer API, needs a bridging header) — went with StoreKit 1, per the Appendix's own
      MVP recommendation; implemented below
- [x] Link `StoreKit.framework` in `love.xcodeproj` — added the same 4-touchpoint way
      `UniformTypeIdentifiers.framework` was (PBXBuildFile/PBXFileReference/Frameworks build phase/
      Frameworks group); only `love.xcodeproj` needed it, not `liblove.xcodeproj` (which compiles
      `ios.mm` but never links — confirmed `AVFoundation`/`UniformTypeIdentifiers` aren't referenced
      there either)
- [x] Add native purchase/restore/query functions (`ios.mm` + a small Lua-facing wrap, mirroring the
      existing `vibrate()`/`pickFile()` pattern) — scaffolding built across all 4 of this codebase's
      own layers for a native iOS feature: `common/ios.h`/`ios.mm` (the actual StoreKit 1 calls:
      `SKProductsRequest`/`SKPaymentQueue`/`SKPaymentTransactionObserver`, the observer installed via
      a `+load` the same way `LoveIOSOpenURLSwizzler` already is, so it's registered before Lua even
      runs), `modules/system/System.h`/`System.cpp` (the cross-platform dispatch layer, no-op on
      non-iOS same as `pickFile`/`shareFile`), and `modules/system/wrap_System.cpp` (the Lua API:
      `love.system.iapCanMakePayments/iapRequestProducts/iapPurchase/iapRestorePurchases`, plus two
      poll functions, `iapPollProductsResult`/`iapPollTransaction`, generalizing `pickFileResult()`'s
      own poll-and-clear shape to a small FIFO queue since a products request can answer several ids
      at once and a restore can replay several past purchases in a row). Handles the one real
      StoreKit-1-specific gotcha: `SKPayment` needs a resolved `SKProduct`, not a bare identifier
      string, so `iapPurchase()` looks one up from a cache `iapRequestProducts()`'s own response
      populates, and reports a clean "failed" transaction (not a silent no-op) if asked to buy
      something never resolved first. Syntax-checked clean against the real iOS 17 SDK with ARC
      (all 4 touched source files, plus the `love.xcodeproj` pbxproj edit through `plutil -lint`) —
      not yet built through Xcode itself or run on-device/simulator.
- [x] Wire `main.lua`'s paywall flow to the real bridge above, rather than just the local-flag
      testing backdoor: `love.load()` calls `iapRequestProducts()` for every paid systemType + the
      BUY ALL SYSTEMS bundle up front (classic StoreKit needs a resolved `SKProduct` before a
      purchase can succeed); `love.update()` drains both poll queues every frame via a new
      `_pollIAPEvents()`. The paywall's own buttons now call `purchaseSchematicPressed`/
      `purchaseAllSystemsPressed` — each takes the real `iapPurchase()` path when
      `iapCanMakePayments()` says the device/account actually can, falling back to the existing
      Simulate Purchase testing backdoor (`simulatePurchaseSchematic`/
      `simulatePurchaseAllSystemsPressed`, unchanged) on every platform/build without a working
      native binding yet (desktop, or iOS before this ships). `_openSchematicPaywall`'s own body
      text now only shows the "no real payment is processed" line in that same fallback case — it
      would otherwise be a false claim on a build that can really charge a card. A new
      `_handleIAPTransaction` resolves each StoreKit event: "purchased"/"restored" flips the same
      `appSettings.entitlements` flag `unlockSystemTypeForTesting` always did (factored both onto a
      shared `_grantEntitlement`), "cancelled" is silent (the user backed out themselves), "failed"/
      "restorefailed" surface via `gdsGui_choiceMenu_open`. Added a RESTORE PURCHASES row to the
      Settings page (reuses the paywall's own generic `button_continue_*.png` icon — no dedicated
      sprite exists yet) wired to a new `restorePurchasesPressed`, plus a silent equivalent call in
      `love.load()` for the launch-time sync half — `_iapRestoreIsUserInitiated` tells
      `_handleIAPTransaction` which of the two triggered a given restore, so only the user-tapped
      one ever pops a "Restore complete."/failed alert; the boot-time one unlocks whatever it finds
      just as silently, closing §1's own "Restore Purchases button + launch-time sync" item below.
      Product ids are derived mechanically from `SCHEMATIC_CATALOG`'s
      own systemType strings (`_iapProductIdForSystemType`), never hand-counted — see the Appendix's
      now-corrected stale "5 products" note. Verified: `main.lua` parses clean
      (`loadfile` under luajit) and the unpatched `love 12.0` boots and navigates normally with
      every new call site correctly no-op'd (its stock `love.system` has none of the new functions
      yet). Real purchase flow confirmed live in the Simulator (see the item below): paywall showed
      the real BUY copy/price, the native StoreKit Testing purchase sheet appeared, confirming it
      actually unlocked the system.
- [x] Added a local `AeroRef.storekit` Xcode StoreKit Testing config (`platform/xcode/`) — one
      `NonConsumable` product per current paid `SCHEMATIC_CATALOG` systemType (10) plus the bundle
      (11 total), ids hand-verified to match `_iapProductIdForSystemType`'s own derivation exactly
      via a live `luajit` run, not just eyeballed. Placeholder pricing only ($4.99 each / $39.99
      bundle — TODO.md's own pricing decision above is still TBD at ship time). Added as a project
      file reference (`love.xcodeproj`, alongside `love.entitlements`) and wired into the
      `love-ios.xcscheme`'s `LaunchAction`/`TestAction` via `StoreKitConfigurationFileReference`.
      That scheme file (and the rest of `xcshareddata/`) is untracked/gitignored in this checkout,
      generated by the `gds love2d` tooling rather than committed — a future `-inject`/`-xcode`
      run, or a fresh clone, could regenerate it without this wiring; if Xcode doesn't show the
      config auto-selected, set it manually once via Scheme Editor → Run/Test → Options → StoreKit
      Configuration (trivial, just flagging the schema's exact XML shape wasn't verified against a
      live Xcode session from here).
- [x] Xcode build + Simulator smoke test, purchase path: built via the `gds love2d -pack/-inject/
      -xcode` pipeline, ran on an iOS Simulator against the local `AeroRef.storekit` config. Opened
      a locked paid system on a real (non-demo) aircraft — paywall correctly showed the real BUY
      copy, not the simulate-purchase fallback text (confirms `iapCanMakePayments()` and
      `iapRequestProducts()` both resolved correctly). Tapped BUY → the native StoreKit Testing
      purchase sheet appeared → confirmed it → entitlement granted. In-app Lua unit test suite
      (the `gdsGui_dev_testExecute` one, unrelated to this native path) also re-run clean after the
      `_grantEntitlement`/`_landOnUnlockedSystem` refactor. Console log showed only expected/benign
      noise (`shouldAddStorePayment:` — an optional promoted-IAP delegate method this app doesn't
      need; assorted CoreAudio/Core Foundation Simulator noise unrelated to StoreKit). The
      `love-ios.xcscheme`'s `StoreKitConfigurationFileReference` was confirmed live too: Xcode
      itself rewrote/normalized it on open (scheme version bumped 1.7→1.8, path corrected), which
      only happens for a reference Xcode actually recognized and resolved.
- [x] Same smoke test for restore and cancel — both confirmed live, same session. Cancel: dismissing
      the purchase sheet instead of confirming silently returned to the paywall, no alert (the
      `"cancelled"` status in `_handleIAPTransaction`). Restore: re-locked via Settings' RESET APP
      (FRESH INSTALL), then RESTORE PURCHASES re-granted the entitlement with no new purchase sheet
      — confirms `_iapRestoreIsUserInitiated` correctly drove the "Restore complete." alert this
      time (user-tapped), and that `iapRestorePurchases()`/the `"restored"` transaction status both
      work. Still unexercised: a forced failure (Xcode's Debug menu → StoreKit → Manage Transactions
      can inject one) — the one `_handleIAPTransaction` branch (`"failed"`/`"restorefailed"`) never
      actually fired yet. Lower priority: a `"failed"` purchase and a declined/cancelled purchase
      are the main real-world case, which cancel above already covers; an outright StoreKit error is
      rare and its handling (`gdsGui_choiceMenu_open` with the error message) is the same simple
      alert path already proven for every other failure message in this codebase.
- [ ] Create one non-consumable In-App Purchase product per paid `SCHEMATIC_CATALOG` systemType in App
      Store Connect, plus one for the BUY ALL SYSTEMS bundle, per the pricing decision above (count is
      whatever the catalog currently has, not a fixed number — see the stale "5" note above), ids
      matching `AeroRef.storekit`'s own `productID` fields exactly
- [ ] Sandbox-test purchase, restore, and failure/cancel flows on-device against the REAL App Store
      Connect products above (distinct from the local `.storekit` pass two items up, which is done)
      — before anything else here matters
- [ ] Receipt validation: the StoreKit 2 bridge has StoreKit verify each purchase on the device, which is enough at
      this scale — check this off once it's installed
- [x] Price tier decision — separate per-system price, à la carte, no bundle (OXYGEN free); exact
      numbers TBD at ship time

## 4. Functional polish / known gaps
- [x] Fix the fluid-vanishing bug in `model/fluid.lua`'s `step()` (a self-looping pipe run drains its
      source with no credited receiver) — fixed; verified live (reservoir held steady at 27%/102L for
      60s of idle simulation, vs. continuous drain before the fix)
- [x] Verify the ELECTRICAL "powered" color actually triggers in normal use (inference/prediction path) —
      traced the real write path end to end: a typed VOLTAGE genuinely reaches `entity.voltage` through
      the PROPERTIES-edit grid's own SAVE handler (`gdsGui_schematic_internal_onPropertiesSaved`,
      schematic_gdsGuiLib.lua — the same generic `entity[row.key] = tonumber(row.value)` write the
      placement grid's `_applyPlacementExtraRows` also uses), and a bus-tie/relay gate with no learned
      position yet withholds power rather than guessing (model/solver.lua's own documented safe default) —
      correct, not a gap. The existing `colorForPoweredNode_*` tests all hand-injected `entity.voltage`
      into a bare fixture rather than exercising that real write path in one shot — closed with
      `schematicPropertiesSavedVoltageReachesPoweredColorTest` (main.lua), which drives the real SAVE
      function then chains into the same `buildGraph -> solve -> solveSourceAttribution` path
      `schematicVoltageTieBreakIntegrationTest` already uses
- [x] Sweep each system's catalog for the same "generic sink, user-named" treatment ACTUATOR got, where
      it makes sense (e.g. does ELECTRICAL need a generic LOAD beyond LIGHT/MOTOR/HEATER?) — ELECTRICAL
      needs no catalog change: a load's NAME is already free text pre-filled by whichever of
      LIGHT/MOTOR/HEATER was tapped (`_openLoadPropertiesGrid`), and a BUS's own green "+" row reaches the
      identical ADD LOAD flow with no catalog item at all, already fully generic. The real gap the sweep
      found was BLEED AIR: the only system with zero "sink"-tagged catalog item at all, already flagged in
      a code comment as "deliberately blank for now, not a bug" (`_openFundamentalsMenu`,
      main.lua) rather than an oversight — gave it its own BLEED AIR OUTLET (componentType "sink",
      suggestedName = "USER#_OUT", same template OXYGEN OUTLET uses), and corrected that now-stale comment
      (ELECTRICAL already has sink-tagged LIGHT/MOTOR/HEATER loads from this same session's earlier §2 work)
- [x] Confirm save/load round-trips cleanly for a schematic in each system after a purchase lapses/returns —
      `appSettings.entitlements` and `schematicStore` are two entirely separate `love.filesystem.write`
      targets (`_saveAppSettings`/`_saveSchematicStore`); nothing in either save path or
      `gdsGui_saveLoad_loadFileContents` reads entitlement state at all, so a locked system's data
      saves/loads byte-for-byte the same as an unlocked one — only the NAVIGATION path to it
      (`schematicSystemGallerySelected`/`navGoToSystemSchematic`) is gated. Locked in with
      `schematicStoreRoundTripsLockedSystemTypeTest` (main.lua): a real disk save/reload round trip (its
      own throwaway save filename, never the real one) of a HYDRAULIC system saved while
      `entitlements.HYDRAULIC == false`, confirming its element data survives intact
- [x] Undo/redo and snapshot behavior sanity-checked per system now that each is a standalone paid feature —
      confirmed by tracing `_openSystemIntoCanvas` (main.lua): every system switch unconditionally calls
      `gdsGui_schematic_clearUndo("mainCanvas")` first (the function's own comment already names the exact
      risk — "a leftover undo snapshot could otherwise splice a DIFFERENT system's elements/wires/controls
      back in") and repopulates `canvas.snapshots` from that system's own saved `sys.snapshots`, so neither
      ever bleeds across a system switch; the "jump straight back into the live canvas" shortcut
      (`navGoToSystemSchematic`) only skips this when `_canvasLoadedSystemId == schematicStore.currentSystemId`
      — the SAME system, never a different one. All of this is systemType-agnostic by construction (one
      shared canvas populate/clear routine, no per-system branches), and entitlement gating only added an
      earlier check in front of it, never touched it. No test added here — the only way to exercise this
      for real touches the single live "mainCanvas" singleton, which this codebase's own existing tests
      already deliberately avoid doing (see `schematicOpenGateShowsUnpoweredColorTest`'s own comment on
      the identical constraint) since a test run mid-session (the dev panel's re-run button) would
      otherwise hijack whatever real schematic the user has open
- [x] Open every element's control-mode actions (fire detector, thermal disc, fire bottle, pressure
      regulator, tanks) in the iOS-style sheet instead of the property grid
- [x] Let the user link fire detectors to a FIRE WARNING LIGHT, and warning lights to a TEST SWITCH, from
      their PROPERTIES menus
- [x] GROUND SWITCH DEPENDENT was lost when a system was reopened, along with a source's VDC/VAC TYPE,
      custom properties on controls, and snapshots keyed only on GEAR: `_openSystemIntoCanvas` (main.lua)
      now copies them all back
- [x] Fix the `schematicPump_everyPumpHasPorts` unit test: it no longer expects an exact number of pumps
- [x] Fix the `schematicGallery_holdThenDragRearrangesAndPersists` unit test: its plain tap was opening the
      paywall, which took the page away before the hold-and-drag
- [x] Control-mode side dock buttons: nine aircraft-wide controls below GEAR, on the full screen page too (`_dock`,
      main.lua). A button nothing in the open system responds to is hidden; GEAR always shows. Each setting is
      shared by all of an aircraft's systems (`aircraft.flight`), except COLUMN, whose position each system keeps
      1. [x] GEAR: up or down, drives the ground switch (was already there)
      2. [x] FLAPS: UP, 1, 2, FULL; moves every 4-position CONTROL SURFACE that force reaches
      3. [x] COLUMN: four arrows for pitch and roll; moves every CONTROL COLUMN and what follows it
      4. [x] TRIM: a slider; the TRIM ACTUATORs run until their nuts get there
      5. [x] AUTOPILOT: ON or OFF; engages the AUTOPILOT SERVOs
      6. [x] ENGINES: RUN or OFF; engines, bleed air sources, generators, and hydraulic and oil pumps, each of which
         can be set not to depend on them (ENGINE DRIVEN in PROPERTIES)
      7. [x] AIRSPEED: a slider; FEEL COMPUTER, and STALL WARNING from 40 up to 110 KT
      8. [x] ALTITUDE: a slider; the cabin can't go above it, and its sheet says who needs oxygen
      9. [x] ICE: ON or OFF; icing for every ICE DETECTOR
      10. [x] FIRE: starts or clears a fire at the FIRE DETECTORs
- [x] Demo aircraft: FLIGHT CONTROLS has a pair of flaps, which the dock's FLAPS moves
- [x] Demo aircraft: FLIGHT CONTROLS' parts sit where they'd be on the jet background (`places` and `routes` in `_DEMO_CIRCUITS`)
- [x] FLIGHT CONTROLS: a CONTROL SURFACE has a TRIM TAB row, ON or OFF; ON gives it a port of its own for any kind of connector, and power or a TRIM ACTUATOR moves it
- [x] FLIGHT CONTROLS: RUDDER, RUDDER PEDALS and TILLER have their artwork, in the menu and the demo; left and right arrows move the pedals, the rudder with them, and the tiller (`_steering`)
- [x] FLIGHT CONTROLS: CONTROL LOCK is no longer in the catalog; it's a padlock beside the CONTROL COLUMN's arrows in control mode (`_column.setLock`)

## 5. Compliance & store readiness
- [ ] Remove the TESTING (DEV ONLY) settings before release, including `_devDemoEditUnlocked` and its saved
      `appSettings.devDemoEditUnlocked` (kept between launches for now, for testing)
- [ ] Update `terms.txt` / privacy policy to cover payments, restore, and refunds
- [ ] App Store privacy "nutrition label" update (does payment processing collect anything new?)
- [ ] Screenshots + preview video per system for its own App Store listing section (ties to §2's hero animations)
- [ ] Age rating re-check if not already done
- [ ] App Store review notes explaining the unlock model clearly

---

## Appendix: §3 feasibility notes (StoreKit on this LÖVE2D/Xcode build)

**Verdict: feasible, moderate one-time native-iOS effort, no changes to the existing automated
pipeline's assumptions required.**

Findings:
- `~/softDev/love2d_AeroRef` is a full from-source checkout of love2d/love (not a prebuilt player),
  with its own git history, already archived once (`platform/xcode/build/AeroRef.xcarchive` exists).
  This means custom native code additions are realistic, not blocked by a black-box runtime.
- `gds love2d -inject` (in `~/softDev/projects/gdsLinuxDev/love2d/love2d.sh`) is idempotent and
  surgical: it only clones love2d/love if the directory is missing, and all its pbxproj/plist patches
  check for existing markers before writing. Manual edits (linking a new framework, adding source
  files) will **not** be clobbered by future `-inject`/`-bundleId` runs.
- Precedent already exists for exactly this kind of native bridge: `love.system.vibrate()` is
  implemented in `src/common/ios.mm` (Objective-C++) and exposed to Lua via
  `src/modules/system/wrap_System.cpp`. A StoreKit bridge would follow the identical shape.
- `IPHONEOS_DEPLOYMENT_TARGET` is currently 17.0 — comfortably above StoreKit 2's iOS 15 minimum,
  so the modern API is available if desired.
- **StoreKit.framework is not yet linked** and no IAP code exists anywhere in the checkout — clean slate.

Two viable paths:
- **StoreKit 1 (classic, Objective-C++)** — `SKProductsRequest` / `SKPaymentQueue` /
  `SKPaymentTransactionObserver`, written directly in `ios.mm` using the same
  `@interface ... : NSObject <...Delegate>` style already used there for
  `LoveAudioInterruptionListener`. No new language, no bridging header, fits the current toolchain
  exactly. **Recommended for the MVP.**
- **StoreKit 2 (Swift)** — nicer async/await API, no manual receipt parsing, but Swift has no public
  StoreKit 2 API from Objective-C/C++ directly — needs a small `@objc`-annotated Swift class plus a
  bridging header added to the Xcode project once (manual, one-time; not scripted by `love2d.sh`
  today). Better long-term API, more upfront setup risk.

Implementation shape (either path):
1. Link `StoreKit.framework` to the `love` target.
2. Add native functions (`requestProducts`, `purchase`, `restorePurchases`, `isPurchased`) to
   `ios.h`/`ios.mm`, following `vibrate()`'s pattern — async StoreKit callbacks update a native-side
   cache; Lua polls it each frame rather than needing LÖVE's event-queue internals touched.
3. Expose the functions to Lua via `wrap_System.cpp` (or a small new module), e.g.
   `love.system.iapPurchase(id)` / `love.system.iapIsPurchased(id)`.
4. No-op sensibly on non-iOS platforms (same dispatch pattern `vibrate()` already uses).
5. Validate locally first with Xcode's StoreKit Testing (a local `.storekit` config file) before any
   App Store Connect product exists — de-risks the native bridge before the business side is set up.
6. Only then create the real App Store Connect IAP products and sandbox-test end to end.

Estimated effort: ~1-2 focused days for a developer comfortable with Xcode/Objective-C, most of it in
steps 1-3 above; App Store Connect product setup and sandbox testing (§3 checklist items) is separate,
parallelizable work once the native bridge exists.

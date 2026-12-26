-- Copyright (c) 2025-2026 Gateway Dynamic Software, LLC. All rights reserved.
--[[ Main.lua
    Author: Jonathan Pazmino
    Description: Core entry file for LÖVE app with timer and GUI integration
]]

-------------------------------------------------------------------------------
-- CRASH LOGGING — several freeze/blank-canvas reports on iOS (electrical
-- glow, pinch-zoom) show no visible error text on-device, so LÖVE's own
-- error screen apparently isn't rendering there either. This captures
-- whatever love.errorhandler is given (an uncaught Lua error's message
-- plus a full stack traceback, taken here while it's still live) to a
-- file AND the system clipboard, so it's retrievable with no Xcode/cable
-- needed: after a crash, just paste. _defaultErrorHandler is LÖVE's own
-- handler, already installed by boot.lua by the time this file is
-- require()d -- called through to afterward so its normal on-screen
-- display (whatever that is on this device) still happens too. Every step
-- here is pcall-guarded: a failure writing the file or touching the
-- clipboard must never stop the real error from reaching the real handler.
local _defaultErrorHandler = love.errorhandler
function love.errorhandler(msg)
    pcall(function()
        local full = debug.traceback(tostring(msg), 1)
        local text = os.date("!%Y-%m-%d %H:%M:%S UTC") .. "\n" .. full
        love.filesystem.write("crashlog.txt", text)
        love.system.setClipboardText(text)
    end)
    return _defaultErrorHandler(msg)
end

-- Surfaces the PREVIOUS session's crash (if love.errorhandler above wrote
-- one) by putting it back on the clipboard once at this next launch too --
-- covers the case where the user wasn't in a position to copy it
-- immediately when it happened — then clears the file so it doesn't keep
-- resurfacing on every future launch.
do
    local ok, info = pcall(love.filesystem.getInfo, "crashlog.txt")
    if ok and info then
        local okRead, text = pcall(love.filesystem.read, "crashlog.txt")
        if okRead and text then pcall(love.system.setClipboardText, text) end
        pcall(love.filesystem.remove, "crashlog.txt")
    end
end

-------------------------------------------------------------------------------
-- LIBRARIES LOAD
-------------------------------------------------------------------------------
require("Libraries.gds_love2d_gui.loader_gdsGuiLib")

-- Pure-Lua, love.*-free inference model layer (graph/solver/media) — see the
-- inference-schematic-assistance plan. Kept separate from the GUI library:
-- these modules never touch canvas/globApp directly, only the plain-table
-- shapes the adapter functions below build from the live schematic.
local ModelGraph = require("model.graph")
local ModelSolver = require("model.solver")
local ModelLearner = require("model.learner")
local ModelSuggest = require("model.suggest")
local ELECTRICAL_MEDIUM = require("model.media.electrical")
-- Self-registering media (see model/media/registry.lua) -- no local needed,
-- loading them once for the side effect is enough for _currentMedium()'s
-- own require("model.media.registry").get(systemType) to find them later.
require("model.media.hydraulic")
require("model.media.fuel")
require("model.media.pneumatics")
require("model.media.pressurization")
require("model.media.oxygen")
require("model.media.fireProtection")
require("model.media.powerplant")
require("model.media.iceRainProtection")
require("model.media.flightControls")
require("model.media.airConditioning")
-- Global, not local: this file is at Lua's 200-top-level-local ceiling.
ModelFluid = require("model.fluid")

APP_VERSION = "1.0.41"

-- Shape version of schematicProjects.lua's data, independent of APP_VERSION
-- (an app update can ship with no data-shape change at all, or vice versa).
-- Bump only when the aircraft/system/element/wire/control/annunciator record
-- shape actually changes, and add a matching step to
-- _verifyAndRepairSchematicStore's migration handling.
-- v2: elements/controls gained an optional componentType tag (source/path/
-- gate/directionalGate/sink) for the inference model's graph — nil-safe on
-- any record saved before this existed, so no migration step was needed.
-- v3: a system gained an optional rules field ({gateId -> ruleTable} learned
-- by model/learner.lua's findSimplestRule, or user-locked — see
-- _recomputeGateRules) — nil-safe (sys.rules or {}) on any record saved
--  before this existed, same convention as v2, no migration step needed.
SCHEMATIC_SCHEMA_VERSION = 3

-- Original orieBntation the app was designed for; used by the GUI library to
-- establish the reference container width at first finalize (portrait = 1 col).
globApp.appOriginalOrientation = "portrait"

-- Create base pages
globApp.appColor = {.2, .2, .2, 1} --initializes bg color
gdsGui_page_create(3, "MainMenu",           false, false, globApp.appColor, 12, 0, {.5, 1, .6, .6, "LT"}, "max")
gdsGui_page_create(4, "TermsAndConditions", false, false, globApp.appColor, 12, 0, {.5, 1, .6, .6, "LT"}, "max")
gdsGui_page_create(5, "Learn",              false, false, globApp.appColor, 12, 0, {.5, 1, .6, .6, "LT"}, "max")
gdsGui_page_create(6, "Settings",           false, false, globApp.appColor, 12, 0, {.5, 1, .6, .6, "LT"}, "max")
gdsGui_page_create(7, "SystemSchematic",    false, false, globApp.appColor, 12, 0, {.5, 1, .6, .6, "LT"}, "max")
gdsGui_page_create(8, "SchematicPaywall",   false, false, globApp.appColor, 12, 0, {.5, 1, .6, .6, "LT"}, "max")
gdsGui_page_create(9, "SchematicHome",          false, false, globApp.appColor, 12, 0, {.5, 1, .6, .6, "LT"}, "max")
gdsGui_page_create(10, "SchematicFullScreen",   false, false, globApp.appColor, 12, 0, {.5, 1, .6, .6, "LT"}, "max")
gdsGui_page_create(11, "SchematicManageGallery", false, false, globApp.appColor, 12, 0, {.5, 1, .6, .6, "LT"}, "max")
gdsGui_page_create(12, "AircraftGallery",        false, false, globApp.appColor, 12, 0, {.5, 1, .6, .6, "LT"}, "max")

-------------------------------------------------------------------------------
-- GLOBAL STATE
-------------------------------------------------------------------------------
local utc = {}
local lastUtcMin = -1
local lastSavedCountDownTime = 0
local font

-- Pre-defined colors to avoid creating tables in love.update
local colorYellow  = {1, 1, 0, 1}
local colorWarning = {1, 0.55, 0, 1}

-- Timer object
local timer = {
    mode = "COUNT UP",   -- Options: "COUNT UP" or "COUNT DOWN"
    duration = 90,       -- Default countdown duration (in seconds)
    t = 0,               -- Current timer value (in seconds)
    running = false      -- Timer running state
}

local dutyMaxHours    = 1    -- 1–20 hrs
local dutyStartMins   = 0    -- total minutes from 00:00Z (0–1435, 5-min steps)
local lastFlightHours = 0.0  -- 0.0–18.0 in 0.1-hr steps

-- Dirty-flag sentinels: values that can never match real state on first frame.
local _prevTimerT        = -1
local _prevTimerMode     = ""
local _prevAltitude      = -1
local _prevTime          = -1
local _prevDegree        = -1e9
local _prevWindDir       = -1
local _prevWindSpeed     = -1
local _prevWindGust      = -1
local _prevKnobPos       = -1
local _prevDutyMaxHours    = -1
local _prevDutyStartMins   = -1
local _prevLastFlightHours = -1e9

-- Countdown finished blink state
local blink = {active = false, timer = 0, state = false, navSent = false, navigatingToMain = false}

-- True once the user has scrolled to the bottom of the T&C text at least once.
local _tcScrolledToBottom = false

-- Alarm sound (double chime) and settings feedback sound (single chime)
local beepSound
local singleChimeSound

-- Ack button images loaded separately so they can be drawn as an overlay on top
local _ackReleasedImg
local _ackPushedImg

-- App settings (persisted across sessions): loaded from appSettings.lua if it exists
appSettings = {}

-- Keeps globApp.skipPageLoadingScreens (gdsGui_page_switch's "land instantly,
-- no loading-page wait" switch — see pages_gdsGuiLib.lua) in sync with the
-- paid-feature entitlement flag: once System Schematic is unlocked, every
-- page transition in the whole app becomes instant. Called everywhere
-- appSettings.schematicUnlocked can change value (initial load, Simulate
-- Purchase, the unit-test restore, and a data erase).
local function _syncPaidLoadingScreenSkip()
    globApp.skipPageLoadingScreens = (appSettings.schematicUnlocked == true)
end

-- System Schematic (premium feature): a named collection of AIRCRAFT, each
-- owning its own named SYSTEMS (schematicStore.aircraft[].systems), each
-- system its own elements/wires/controls/snapshot-rules. currentAircraftId
-- tracks which aircraft the user is "inside" (its systems gallery);
-- currentSystemId tracks which of that aircraft's systems is currently
-- loaded into the live "mainCanvas" (nil when the canvas page hasn't been
-- opened this session). Loaded/migrated/seeded in love.load(), persisted via
-- the same table.show()/loadFileContents() round trip as appSettings, into
-- schematicProjects.lua.
schematicStore = nil

-- Set once in love.load() (see _buildSchematicCompatNotice) when the
-- one-time-per-APP_VERSION schematic data compatibility check has something
-- to tell the user; drawn as a one-button info popup the first moment the
-- user actually lands on the SystemSchematic page (see love.update below),
-- then cleared. nil the rest of the time (including every version after the
-- first one it's shown for).
local _pendingSchematicCompatNotice = nil

-- Set once in love.load(), right after the store is loaded and before
-- anything can re-save it (which would overwrite the evidence): true when
-- the save on disk was last written by a different, non-nil APP_VERSION
-- (i.e. an update was just installed over the previous build) AND no system
-- was open at the time (currentSystemId nil), meaning the user never got
-- past the aircraft picker last session. In that case, landing back on
-- SchematicHome risks looking like data vanished, so the schematic-flow
-- entry points below send the user to AircraftGallery ("MY AIRCRAFT")
-- instead, where their existing aircraft are immediately visible.
local _schematicJustUpdatedNoSystemOpen = false

-- Set once in love.load(), same moment and same "disk was last written by a
-- different, non-nil APP_VERSION" test as _schematicJustUpdatedNoSystemOpen
-- above, but without its extra "no system was open" restriction — this one
-- fires on ANY update, whether or not a system was left open last session.
-- Consulted only by navGoToSystemSchematic (the footer dock icon): if the
-- user already has at least one aircraft, the first trip into the schematic
-- flow this version lands straight on AircraftGallery instead of jumping
-- into a live canvas or the SchematicHome picker, so the per-aircraft
-- compatibility badges _verifyAndRepairSchematicStore just computed (see
-- _aircraftCompatStatus) are the first thing the user sees. Cleared the
-- first time navGoToSystemSchematic actually uses it, so every nav after
-- that behaves exactly as it always has. Global, not local: main.lua is at
-- Lua's 200-local ceiling (same reason schematicStore/appSettings are global).
_schematicVersionJustUpdated = false

-- Per-aircraft compatibility result from the load that just ran (see
-- _verifyAndRepairSchematicStore's "perAircraft" field), keyed by aircraft
-- id: {failed, modified}, both booleans. Read by _aircraftGalleryItems to set
-- each tile's compatBadge ("issues" red !, "fixed" yellow ! + green check,
-- or "ok" a plain green check). Recomputed fresh on every love.load() — not
-- persisted, and not gated to once per APP_VERSION the way the popup notice
-- is, since a badge is passive and should always reflect the data's actual,
-- current state rather than a one-time announcement. Global, not local: see
-- _schematicVersionJustUpdated just above.
_aircraftCompatStatus = {}

-- Which systemId mainCanvas was actually populated with (by
-- _openSystemIntoCanvas) this session, or nil if nothing has been loaded
-- into it yet. navGoToSystemSchematic (the footer dock icon) assumes
-- mainCanvas already holds schematicStore.currentSystemId's content and
-- jumps straight to the canvas without reloading it -- true once some
-- schematic-flow page has actually been visited this session, but false on
-- the very first trip in after a cold boot that lands on MainMenu (cold
-- boot itself never resumes straight into the canvas -- see the
-- schematicLastPage handling in love.load), when currentSystemId still
-- points at whatever was open last session but mainCanvas itself is still
-- the empty one love.load() started with. Compared against
-- schematicStore.currentSystemId there to tell the two cases apart. Global,
-- not local: see _schematicVersionJustUpdated just above.
_canvasLoadedSystemId = nil

-- Which schematic-flow page (SystemSchematic/SchematicManageGallery/
-- AircraftGallery/SchematicHome) was actually on screen the last time the
-- user was anywhere in that flow this session -- kept current by
-- _navSyncAll below, every time one of those four pages becomes active. nil
-- until the flow has been visited at all this session (e.g. a cold boot
-- that lands on MainMenu first).
--
-- navGoToSystemSchematic (the footer dock icon, the one shortcut into this
-- flow from anywhere else in the app) reads this to know WHERE to resume,
-- not just WHETHER a system happens to still be sitting in the canvas:
-- schematicStore.currentSystemId stays set to the last system ever opened
-- into mainCanvas even after the user steps back out to that system's own
-- catalog gallery (SchematicManageGallery) to browse others -- without this,
-- the dock icon would jump straight back into that stale canvas instead of
-- the gallery the user actually last had open. Session-only, deliberately
-- not persisted alongside appSettings.schematicLastPage (which only
-- captures a quit/background snapshot for cold-boot resume, via
-- _saveSchematicResumeState) -- this needs to track every in-session page
-- change live, which writing to disk that often would be wasteful for.
-- Global, not local: see _schematicVersionJustUpdated's own comment on the
-- same 200-top-level-local ceiling.
_lastSchematicFlowPage = nil

-- Set by _importAircraftFile the moment a file import actually happens, this
-- boot -- checked by _performColdBootSchematicResume (see its own comment
-- and _coldBootResumePending below) so an "Open In AeroRef"/share-sheet cold
-- launch (SDL turns that into love.filedropped -- see its own comment above
-- _importAircraftFile) always wins over just resuming whichever page the
-- app happened to be on when it was last backgrounded/quit, instead of the
-- two racing to decide where the user actually lands.
_fileImportedThisBoot = false

-- Set once by love.load(), consumed on love.update's very first tick -- see
-- _performColdBootSchematicResume's own comment for why the decision is
-- deferred by exactly one frame instead of being made synchronously inside
-- love.load() itself.
_coldBootResumePending = false

-------------------------------------------------------------------------------
-- HELPER FUNCTIONS
-------------------------------------------------------------------------------


-- Syncs all footer nav buttons so the button matching activeDest is PRESSED
-- and all others are RELEASED, across every page that has a footer. Any page
-- inside the System Schematic flow (aircraft gallery, the systems gallery —
-- which doubles as "opening an aircraft" now, no separate home page in
-- between — the canvas itself) keeps the schematic dock icon pressed.
local function _navSyncAll(activeDest)
    local schematicFlow = (activeDest == "SystemSchematic" or activeDest == "SchematicHome"
        or activeDest == "SchematicManageGallery" or activeDest == "AircraftGallery")
    -- See _lastSchematicFlowPage's own comment -- only overwritten on an
    -- actual schematic-flow page so navGoToSystemSchematic can tell a
    -- genuine "last on SchematicManageGallery" from "last on Settings",
    -- not just get stomped to false/nil by every other page's own sync.
    if schematicFlow then _lastSchematicFlowPage = activeDest end
    for _, pfx in ipairs({"mainMenu", "schematic", "schematicHome", "schematicManage",
        "aircraftGallery", "learn", "settings"}) do
        gdsGui_button_setState(pfx .. "_navMainMenu",  activeDest == "MainMenu" and "pushed" or "released")
        gdsGui_button_setState(pfx .. "_navSchematic", schematicFlow and "pushed" or "released")
        gdsGui_button_setState(pfx .. "_navLearn",     activeDest == "Learn"    and "pushed" or "released")
        gdsGui_button_setState(pfx .. "_navSettings",  activeDest == "Settings" and "pushed" or "released")
    end
end

-- Format seconds into mm:ss
function format_time(s)
    if s < 0 then s = 0 end
    local minutes = math.floor(s / 60)
    local seconds = math.floor(s % 60)
    return string.format("%02d:%02d", minutes, seconds)
end

-- Required descent/climb rate is undefined at zero minutes unless the
-- altitude change is also zero (nothing to do either way) -- shown as
-- "N/A" rather than a plain "0", which reads as "no rate needed" instead
-- of "this isn't a computable answer".
function _formatRequiredFPM(altitude, time)
    if time > 0 then
        return "REQ FPM:\n" .. math.ceil(altitude / time)
    elseif altitude == 0 then
        return "REQ FPM:\n0"
    else
        return "REQ FPM:\nN/A"
    end
end

local _THEME_DARK = {
    app         = {0.20, 0.20, 0.20, 1},
    bg          = {0.18, 0.18, 0.18, 1},
    header      = {0.25, 0.25, 0.25, 1},
    border      = {0.35, 0.35, 0.35, 1},
    text        = {1.00, 1.00, 1.00, 1},
    progressBar = {1.00, 1.00, 0.00, 1},
    canvasBg    = {0.10, 0.10, 0.12, 1},
    canvasGrid  = {80 / 255, 80 / 255, 80 / 255, 0.06},
}
local _THEME_LIGHT = {
    app         = {0.88, 0.88, 0.88, 1},
    bg          = {0.82, 0.82, 0.82, 1},
    header      = {0.72, 0.72, 0.72, 1},
    border      = {0.55, 0.55, 0.55, 1},
    text        = {0.05, 0.10, 0.25, 1},
    progressBar = {0.05, 0.10, 0.40, 1},
    canvasBg    = {0.80, 0.80, 0.83, 1},
    canvasGrid  = {0.00, 0.00, 0.00, 0.08},
}

-- Learn textbox segment data (text + subtitle flag; colors resolved per theme).
local _LEARN_TIMER_RAW = {
    {text="UTC CLOCK", sub=true},
    {text="Current UTC time is displayed in the Main Menu header in HHMM UTC format (e.g. 2359 UTC), always visible regardless of scroll position. Updates each minute. Sourced from the device system clock; verify against a certified time source for time-critical operations.\n"},
    {text="NAVIGATION", sub=true},
    {text="Use the tab bar at the bottom to switch between Main Menu, Learn, and Settings.\n"},
    {text="TIMER MODE", sub=true},
    {text="Press the mode button to switch between COUNT UP and COUNT DOWN.\n"},
    {text="COUNT DOWN", sub=true},
    {text="Use the +/- buttons to set minutes (left pair) and seconds (right pair). Press play/pause to start. The app navigates here automatically 3 seconds before zero. Alarm sounds and the screen flashes red at zero. Press ACK to dismiss. The alarm requires the app to be open and in the foreground. The device silent switch, Focus/Do Not Disturb mode, and low volume settings can prevent the alarm from sounding.\n"},
    {text="COUNT UP", sub=true},
    {text="Press play/pause to start counting from zero.\n"},
    {text="RESET", sub=true},
    {text="Stops the timer. In COUNT DOWN, returns to the last set time. In COUNT UP, returns to zero."},
}
local _LEARN_WIND_RAW = {
    {text="CROSSWIND CALCULATOR", sub=true},
    {text="Calculates headwind and crosswind components from runway heading and wind data.\n"},
    {text="RUNWAY HEADING", sub=true},
    {text="Rotate the outer knob ring to select runway (RWY 01-36) one increment at a time.\n"},
    {text="WIND DIRECTION", sub=true},
    {text="Rotate the inner knob ring to set reported wind direction in 10 degree steps (010-360).\n"},
    {text="WIND SPEED", sub=true},
    {text="Left scrollbar sets steady wind speed from 0 to 45 kt.\n"},
    {text="WIND GUST", sub=true},
    {text="Right scrollbar sets gust speed. Range adjusts dynamically from current speed up to 60 kt.\n"},
    {text="RESULT", sub=true},
    {text="Shows runway, sustained crosswind and headwind/tailwind components. When a gust is set, also shows gust crosswind components and gust factor.\n"},
    {text="AIRCRAFT LIMITS", sub=true},
    {text="Compare results against your aircraft's AFM/POH maximum crosswind component. This calculator has no knowledge of your aircraft type or its published limitations."},
}
local _LEARN_CALC_RAW = {
    {text="ASCENT / DESCENT CALCULATOR", sub=true},
    {text="Calculates required vertical rate and start-of-descent distance.\n"},
    {text="TIME", sub=true},
    {text="Left scrollbar sets time to change altitude (0-25 min).\n"},
    {text="ALTITUDE", sub=true},
    {text="Center scrollbar sets altitude change (0-51,000 ft in 1,000 ft steps).\n"},
    {text="ANGLE", sub=true},
    {text="Right scrollbar sets desired descent angle (0-8.00 degrees in 0.25 degree steps).\n"},
    {text="RESULTS", sub=true},
    {text="REQ FPM — required vertical rate in feet per minute.\nREQ DIST — start-of-descent distance in nautical miles.\n"},
    {text="ASSUMPTIONS", sub=true},
    {text="REQ DIST assumes constant groundspeed. Actual distance varies with wind and aircraft configuration. Verify against your aircraft's performance charts."},
}
local _LEARN_DUTY_RAW = {
    {text="FOR REFERENCE ONLY", sub=true},
    {text="This calculator uses a simplified single-flight model. It does not substitute for applicable duty and rest regulations, your operator's operations specifications, or company fatigue policies. Always verify against the regulations and ops specs governing your operation.\n"},
    {text="DUTY / FLIGHT TIME", sub=true},
    {text="Calculates the latest departure time that keeps your last flight within the duty period.\n"},
    {text="DUTY START", sub=true},
    {text="Scrollbar sets when the duty period begins in UTC (00:00Z – 23:55Z in 5-minute steps).\n"},
    {text="MAX DUTY", sub=true},
    {text="Scrollbar sets the maximum allowed duty period length (1 – 20 hours).\n"},
    {text="LAST FLT BLOCK TIME", sub=true},
    {text="Scrollbar sets the expected block time of the last flight (0.0 – 18.0 hours in 0.1-hour steps).\n"},
    {text="DUTY OUT", sub=true},
    {text="Shows the end of the duty period: Duty Start + Max Duty.\n"},
    {text="DEPART BY", sub=true},
    {text="Latest UTC time to depart so the last flight lands before duty out: Duty Out − Last Flt Block Time."},
}
local _LEARN_SETTINGS_RAW = {
    {text="ACCESS", sub=true},
    {text="Tap the gear icon in the navigation bar to open Settings.\n"},
    {text="DARK / LIGHT MODE", sub=true},
    {text="Toggle between dark background with white text and light background with dark text. Your preference is saved between sessions.\n"},
    {text="TIMER SOUND", sub=true},
    {text="Enable or disable the beep that sounds when the countdown timer reaches zero.\n"},
    {text="HAPTICS", sub=true},
    {text="Enable or disable vibration on button taps and at timer alarm.\n"},
    {text="FONT SIZE", sub=true},
    {text="Drag the scrollbar to set the display font size between 12 pt and 16 pt. The change is applied immediately and saved between sessions."},
}
-- Global, not local like the other _LEARN_*_RAW tables above -- this file
-- is already at Lua's 200-top-level-local ceiling (see the "Nested here...
-- to stay under this file's 200-local ceiling" comment elsewhere in this
-- file for the same constraint), and the handful of reads this table gets
-- work exactly as well through a global.
_LEARN_SCHEMATIC_RAW = {
    {text="WHAT IT IS", sub=true},
    {text="The System Schematics tool lets you draw a simplified wiring/plumbing diagram for an aircraft system — electrical, hydraulic, fuel, oxygen, and more — out of a small shared set of building blocks, then simulate it and paint what's live.\n"},
    {text="AIRCRAFT", sub=true},
    {text="Each aircraft you create holds its own set of systems. From the AIRCRAFT screen: start a new aircraft, reopen one you already have, or import one exported from another device.\n"},
    {text="SOURCE", sub=true},
    {text="Where power, pressure, or flow originates — a battery, generator, pump, or fuel tank. Some sources are always on once placed (a battery, a fuel tank); others are switched by the pilot (a generator, a pump switch).\n"},
    {text="PATH", sub=true},
    {text="Just carries whatever reaches it, with no logic of its own — a bus, manifold, or duct.\n"},
    {text="GATE", sub=true},
    {text="Can block or allow flow through itself — a switch, breaker, or shutoff valve. Closed lets it through; open blocks it.\n"},
    {text="ONE-WAY GATE", sub=true},
    {text="Lets flow pass in only one direction — a diode or check valve. Which direction is set by how the symbol is rotated on the diagram, the same way the real part only ever conducts the one way.\n"},
    {text="SINK", sub=true},
    {text="Where flow ends up and gets used — a light, motor, or engine.\n"},
    {text="INDEPENDENT SYSTEMS", sub=true},
    {text="Each system is modeled entirely on its own. A hydraulic schematic has no effect on, and no knowledge of, the electrical one — every system's wiring, switch positions, and captured snapshots are kept separate.\n"},
    {text="FREE & PAID SYSTEMS", sub=true},
    {text="OXYGEN is free on every aircraft. Every other system type is unlocked separately — buying one system type unlocks it for every aircraft you have, now and in the future; the rest stay locked until bought on their own.\n"},
    {text="DEMO AIRCRAFT", sub=true},
    {text="A built-in aircraft with every system type already wired up, free to open and simulate without buying anything, so you can try a system before deciding whether to unlock it. Its systems can be run but not edited or deleted.\n"},
    {text="SHARE AN AIRCRAFT", sub=true},
    {text="EXPORT AIRCRAFT, in an aircraft's action menu, saves it to a file you can share — e.g. through \"Open in AeroRef\" from the Files app. IMPORT, on the AIRCRAFT screen, brings an exported aircraft back in, on this device or another.\n"},
    {text="HOW IT LEARNS", sub=true},
    {text="Every time you CAPTURE a snapshot — the current switch/valve positions plus the colors you've painted to show what's live — the app studies it. After a few snapshots with different positions, it starts noticing patterns, e.g. \"this relay is closed exactly when that bus is powered and that switch is off,\" and turns a confirmed pattern into a rule it applies automatically from then on.\n"},
    {text="NEVER A GUESS", sub=true},
    {text="If the evidence is incomplete or contradicts itself, the app says so rather than making something up — a rule only forms once your own captured snapshots actually confirm it, and each one shows how many snapshots back it.\n"},
    {text="FOR REFERENCE ONLY", sub=true},
    {text="A modeling and training aid, not a certified systems diagram. Always verify against your aircraft's actual wiring diagrams and AFM/POH."},
}

local function _learnSegsColored(rawSegs, isDark)
    local sc = isDark and {1, 0, 0, 1}          or {0.00, 0.12, 0.40, 1}
    local bc = isDark and {1, 1, 1, 1}          or {0.20, 0.20, 0.20, 1}
    local out = {}
    for _, s in ipairs(rawSegs) do
        out[#out+1] = {text=s.text, color=s.sub and sc or bc}
    end
    return out
end

-- True if fileName parses as Lua (compiles only, doesn't run it).
-- love.filesystem.load throws on a syntax error in some LÖVE versions and
-- returns nil in others, so both count as "doesn't parse".
local function _compilesAsLua(fileName)
    local okLoad, chunk = pcall(love.filesystem.load, fileName)
    return okLoad and chunk ~= nil
end

-- Writes appSettings, first copying the current file (if it still parses) to
-- appSettings.lua.bak, so a write cut short by the app being killed leaves a
-- good copy for _loadAppSettings to fall back to. Does nothing while the unit
-- tests run (_appSettingsSaveSuspended, set by the "app" suite): they call
-- settings handlers like fontSizeChanged directly, and at startup they run
-- before love.load has even read the real settings in.
local function _saveAppSettings()
    if _appSettingsSaveSuspended then return end
    if love.filesystem.getInfo("appSettings.lua") and _compilesAsLua("appSettings.lua") then
        local prevContents = love.filesystem.read("appSettings.lua")
        if prevContents then love.filesystem.write("appSettings.lua.bak", prevContents) end
    end
    love.filesystem.write("appSettings.lua", table.show(appSettings, "appSettings"))
end

-- Loads appSettings from appSettings.lua, else from its backup, else leaves it
-- empty for the nil-guard defaults in love.load to fill in. A damaged file
-- never stops the app from starting.
local function _loadAppSettings()
    appSettings = {}
    for _, fileName in ipairs({ "appSettings.lua", "appSettings.lua.bak" }) do
        if gdsGui_saveLoad_loadFileContents(fileName) and type(appSettings) == "table" then return end
        appSettings = {}
    end
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC HELPERS (premium feature)
-- Thin aviation-specific wrappers over the generic schematic_gdsGuiLib.lua
-- primitives, plus the multi-project persistence round trip (schematicProjects.lua).
-------------------------------------------------------------------------------

-- Catalog for the design-mode "ADD" cascading menu: SYSTEM -> TYPE -> (for
-- controls with more than one position preset) -> POSITION SET. Aviation
-- naming lives here, not in the generic schematic_gdsGuiLib.lua module.
-- Every element, wire and control starts out the palette's LIGHT GRAY (the
-- library's own default, themed for dark/white mode at draw time) — no
-- per-system wire color, so a fresh schematic reads as one uniform gray until
-- it's painted.

-- Shared by every binary (2-position) switch/valve control below: index 1
-- (the "open"/blocked/non-conducting position, always listed first in that
-- control's own presets) gets the open/disconnected-looking icon, index 2
-- (the "closed"/flowing/conducting position) gets the closed/connected-
-- looking one — true for every one of these presets even when a given
-- item's own words differ (e.g. FUEL/BLEED SWITCH still say OFF/ON), since
-- what's actually drawn tracks MEANING (does current/fluid flow through
-- it), not the position's name. Not used for MODE SWITCH (AUTO/MANUAL) —
-- that's a mode selector, not a connected/disconnected state, so these
-- icons wouldn't read correctly there. A 3-position preset (SWITCH's
-- OPEN/CLOSED/STBY) just has no 3rd entry, falling back to the plain
-- vector icon for STBY only (see gdsGui_schematic_addControl's
-- spritePaths param).
local _SWITCH_SPRITE_PATHS = {"Sprites/control_switchOpen.png", "Sprites/control_switchClosed.png"}

-- A generator's housing is the same icon for OFF and ON (unlike a SWITCH's
-- open/closed pair above, which has a distinct icon per position) — the gear
-- overlay spinning in control mode (see gdsGui_schematic_addControl's
-- overlaySpritePath) is what shows it's live, not a change of base icon.
local _GENERATOR_SPRITE_PATHS = {"Sprites/control_generatorHousing.png", "Sprites/control_generatorHousing.png"}
local _GENERATOR_OVERLAY_SPRITE_PATH = "Sprites/control_generatorGear.png"
-- Every fluid pump's two ports: inlet on the left, outlet on the right at
-- rotation 0, so rotating the pump turns its flow direction with it. The
-- flow marks are what model/graph.lua reads to make its pipes one-way.
_FLUID_PUMP_TERMINALS = {
    { x = -0.5, y = 0, exitX = -1, exitY = 0, flow = "in" },
    { x =  0.5, y = 0, exitX =  1, exitY = 0, flow = "out" },
}

-- A fluid pump's case is one icon for OFF and ON, like GENERATOR's housing
-- above — its impeller overlay (spinning in control mode, same affordance as
-- the generator's gear) is what shows it's live. The case art's own shading
-- is darker over the inlet (left, matching _FLUID_PUMP_TERMINALS' flow "in")
-- and lighter over the outlet (right) side, so the direction fluid moves
-- through it reads from the icon itself, not just the port arrows.
-- Globals, not locals: this file sits at Lua's 200-local ceiling.
_FLUID_PUMP_SPRITE_PATHS = {"Sprites/control_fluidPumpHousing.png", "Sprites/control_fluidPumpHousing.png"}
_FLUID_PUMP_OVERLAY_SPRITE_PATH = "Sprites/control_fluidPumpRotor.png"

-- A MANIFOLD's one fixed trunk port — its single inlet. Placeholder only:
-- the instant one's actually placed, schematicElementPlacementConfigured
-- throws this away and calls _manifoldShapeAndTerminals(n) instead, for
-- however many OUTFLOW PORTS the pilot just asked for on the placement grid
-- (_manifoldPortCountRow) — see that generator's own comment for the real
-- shape/port design. Kept around only as what a MANIFOLD catalog entry
-- hands addElement before that hook ever runs, and as _shapePoly's own
-- "no ports yet" starting point if that hook is ever skipped (a test
-- fixture, say). Global, not local: this file sits at Lua's 200-local
-- ceiling.
_MANIFOLD_TERMINALS = {
    { x = -0.5, y = 0, exitX = -1, exitY = 0 },
}

-- A MANIFOLD's generated "tube-like splits" — n individual outflow tubes
-- fanned out from a vertical header spine, fed by one trunk entering the
-- spine's own left side, each tube its own row 1 empty row apart from its
-- neighbors so it reads as a separate tube rather than one solid slab (see
-- the "#"/"." rows this builds, same _shapePoly.pointsFromRows authoring
-- format a reshaped tank's own outline saves as). Replaces the old "tap
-- ADD PORT once per pipe" workflow for a freshly placed MANIFOLD — the
-- pilot states the count up front (_manifoldPortCountRow, at placement)
-- and the whole graphic is built from it in one step.
--
-- Trunk row: the row the single inlet leaves from, as close to vertical
-- center as an odd total row count allows — lines up with an actual tube
-- only when n is odd (there's no single "center" tube when n is even; the
-- trunk still reads fine feeding the spine between two tubes either way).
-- Returns gridRows, terminals (terminals[1] is always the trunk; [2..n+1]
-- are the n outflow tubes, top to bottom), cols, rows — cols/rows are the
-- shape's own grid footprint, which the caller resizes the element to
-- (gdsGui_schematic_gridUnitsToFrac) since it depends on n, unlike every
-- other catalog item's fixed gridW/gridH.
--
-- Deliberately NO flow = "in"/"out" on these terminals, unlike
-- _FLUID_PUMP_TERMINALS' own — a manifold is componentType "path"
-- ("just carries whatever reaches it", per model/graph.lua's own node-role
-- comment), not a direction-imposing component the way a pump or check
-- valve is. Tagging a flow here used to BLOCK conduction outright on
-- whichever tube happened to disagree with a downstream check valve's own
-- rotation (model/graph.lua's buildGraph: an exact flow tag that disagrees
-- with a directionalGate's geometric "which way does it conduct" guess is
-- blocked, not merely overridden, when that gate has no terminals of its
-- own to overrule its rotation — exactly CHECK VALVE's own case) — fine
-- for a pump, which really does have one fixed, meaningful "wrong side";
-- wrong for a fan-out manifold, whose tubes legitimately leave in several
-- different physical directions none of which should need a downstream
-- valve specially rotated just to agree with it.
_MANIFOLD_TRUNK_LEN_GRID, _MANIFOLD_HEADER_W_GRID, _MANIFOLD_TUBE_LEN_GRID = 2, 1, 3
function _manifoldShapeAndTerminals(n)
    n = math.max(1, math.floor(n or 1))
    local rows = 2 * n - 1
    local cols = _MANIFOLD_TRUNK_LEN_GRID + _MANIFOLD_HEADER_W_GRID + _MANIFOLD_TUBE_LEN_GRID
    local trunkRow = math.floor((rows - 1) / 2)
    local gridRows = {}
    for r = 0, rows - 1 do
        local line = {}
        for c = 0, cols - 1 do
            local filled
            if c < _MANIFOLD_TRUNK_LEN_GRID then
                filled = (r == trunkRow)
            elseif c < _MANIFOLD_TRUNK_LEN_GRID + _MANIFOLD_HEADER_W_GRID then
                filled = true
            else
                filled = (r % 2 == 0)
            end
            line[c + 1] = filled and "#" or "."
        end
        gridRows[r + 1] = table.concat(line)
    end
    local trunkY = (trunkRow + 0.5) / rows - 0.5
    local terminals = {
        { x = -0.5, y = trunkY, exitX = -1, exitY = 0 },
    }
    -- The same geometry as routes a real pipe could follow: the trunk
    -- straight into the spine's own centerline, then each tube either
    -- straight on (the one tube that shares the trunk's own row, when n is
    -- odd — see _drawPipeTreeSymbol's own "no bend" case) or a single
    -- rounded bend up/down the spine to its own row and back out —
    -- schematicElementPlacementConfigured stores this on e.pipeRoutes,
    -- which is what actually draws a MANIFOLD (shapeType "pipeTree") now,
    -- in place of the generated outline's own flat polygon fill.
    local spineX = (_MANIFOLD_TRUNK_LEN_GRID + _MANIFOLD_HEADER_W_GRID / 2) / cols - 0.5
    local pipeRoutes = { { { -0.5, trunkY }, { spineX, trunkY } } }
    for k = 1, n do
        local tubeRow = (k - 1) * 2
        local tubeY = (tubeRow + 0.5) / rows - 0.5
        table.insert(terminals, { x = 0.5, y = tubeY, exitX = 1, exitY = 0 })
        if math.abs(tubeY - trunkY) < 1e-9 then
            table.insert(pipeRoutes, { { spineX, trunkY }, { 0.5, tubeY } })
        else
            table.insert(pipeRoutes, { { spineX, trunkY }, { spineX, tubeY }, { 0.5, tubeY } })
        end
    end
    return gridRows, terminals, cols, rows, pipeRoutes
end

-- The OUTFLOW PORTS row on a MANIFOLD's placement grid (see
-- schematicElementPlacementExtraRows) — how many tubes
-- _manifoldShapeAndTerminals builds the fresh graphic for. 1-8: a real
-- manifold rarely needs more, and _shapePoly's own outline-point limits
-- (segmentsTouch's O(corners^2) self-intersection check, run once per edit)
-- start costing more than this ever needs to spend. Defaults to 2, the
-- smallest count that actually reads as "splitting."
function _manifoldPortCountRow(entity)
    return { key = "manifoldPortCount", label = "OUTFLOW PORTS", target = "field", numeric = true,
        value = tostring(entity and entity.manifoldPortCount or 2),
        slider = { min = 1, max = 8, unit = "" } }
end

-- BATTERY's one wire terminal, the top of the cap in its artwork. Globals, not
-- locals: this file sits at Lua's 200-local ceiling. Also read by
-- _convertLegacySchematicSystem, which gives it to batteries saved before they had one.
_BATTERY_SPRITE_PATH = "Sprites/element_battery.png"
_BATTERY_TERMINALS = { { x = -0.011, y = -0.476, exitX = 0, exitY = -1 } }

-- OXYGEN TANK's one port, the tip of the valve's side outlet in its artwork.
-- Also read by _convertLegacySchematicSystem, for ones saved as plain circles.
_OXYGEN_CYLINDER_SPRITE_PATH = "Sprites/element_oxygenCylinder.png"
_OXYGEN_CYLINDER_TERMINALS = { { x = 0.255, y = -0.346, exitX = 1, exitY = 0 } }

-- CONTROLLER (PRESSURIZATION): twin round gauges (CABIN ALT, RATE) on a
-- mounting plate, same "avionics logic box" as the catalog entry's own
-- comment describes — no terminals, no flow/powered state, just the one
-- static image.
_CONTROLLER_SPRITE_PATH = "Sprites/element_controller.png"

-- MODE SWITCH (PRESSURIZATION): a toggle on the same plate, its lever up at
-- AUTO and down at MANUAL.
_MODE_SWITCH_SPRITE_PATHS = { "Sprites/control_modeSwitchAuto.png", "Sprites/control_modeSwitchManual.png" }

-- PRESSURIZATION's cabin, simulated in control mode only. The CONTROLLER's
-- control-mode sheet sets the cabin altitude to hold and the rate to get there
-- (e.cabinSetAlt feet, e.cabinSetRate feet per minute), up to the limits set in
-- its PROPERTIES menu (e.cabinMaxAlt, e.cabinMaxRate); e.cabinAlt is where the
-- cabin is now. Each OUTFLOW VALVE is some percent open (c.openPercent): at
-- BALANCE it lets out what the supply brings in and the cabin holds; more open it
-- climbs, less it descends, the rate limit at either end. With no air coming in it
-- can only climb. With every MODE SWITCH at AUTO the controller works the valves,
-- which can't be tapped; at MANUAL they stay where it left them, and the
-- controller's sheet has a slider for them instead. The CABIN DUMP button (e.cabinDump)
-- overrides both: every valve is held open and the cabin climbs to its limit at DUMP_RATE, air or
-- no air, until it's stopped. Rates are in real time. Design mode leaves the valves
-- free, so any combination can still be taught.
_cabin = { DEFAULT_MAX_ALT = 10000, DEFAULT_MAX_RATE = 2000, DEFAULT_SET_ALT = 8000, DEFAULT_SET_RATE = 500,
    MIN_RATE = 100, STEP = 100, DUMP_RATE = 10000,
    BALANCE = 50, VALVE_STEP = 5 }

function _cabin.isController(e) return e.spritePath == _CONTROLLER_SPRITE_PATH end

function _cabin.maxAlt(e)
    local max = tonumber(e.cabinMaxAlt)
    return max and max > 0 and max or _cabin.DEFAULT_MAX_ALT
end

function _cabin.maxRate(e)
    local max = tonumber(e.cabinMaxRate)
    return max and max > 0 and math.max(_cabin.MIN_RATE, max) or _cabin.DEFAULT_MAX_RATE
end

function _cabin.setAlt(e)
    return math.max(0, math.min(_cabin.maxAlt(e), tonumber(e.cabinSetAlt) or _cabin.DEFAULT_SET_ALT))
end

function _cabin.setRate(e)
    return math.max(_cabin.MIN_RATE, math.min(_cabin.maxRate(e), tonumber(e.cabinSetRate) or _cabin.DEFAULT_SET_RATE))
end

function _cabin.alt(e)
    return math.max(0, math.min(_cabin.maxAlt(e), tonumber(e.cabinAlt) or 0))
end

-- The placement grid's and PROPERTIES menu's rows for the sliders' top ends.
function _cabin.limitRows(e)
    return {
        { key = "cabinMaxAlt", label = "MAX CABIN ALT FT", target = "field", numeric = true, numericOnly = true,
          value = string.format("%.12g", _cabin.maxAlt(e or {})) },
        { key = "cabinMaxRate", label = "MAX RATE FPM", target = "field", numeric = true, numericOnly = true,
          value = string.format("%.12g", _cabin.maxRate(e or {})) },
    }
end

function _cabin.controller(canvas)
    for _, e in ipairs(canvas.elements) do
        if _cabin.isController(e) then return e end
    end
    return nil
end

function _cabin.isAuto(canvas)
    if canvas.mode ~= "control" or not _cabin.controller(canvas) then return false end
    local hasSwitch = false
    for _, c in ipairs(canvas.controls) do
        if c.spritePaths and c.spritePaths[1] == _MODE_SWITCH_SPRITE_PATHS[1] then
            if c.detentIndex ~= 0 then return false end
            hasSwitch = true
        end
    end
    return hasSwitch
end

function _cabin.isValve(c)
    return c.componentType == "gate" and tostring(c.id):find("^OUTFLOW VALVE_%d+$") ~= nil
end

-- Called with every solve: pressureAt(id) is the PSI reaching it, or nil.
function _cabin.sense(canvas, pressureAt)
    for _, c in ipairs(canvas.controls) do
        if _cabin.isValve(c) then c.hasSupply = (pressureAt(c.id) or 0) > 0 end
    end
end

-- How open a valve is. Its position wins if something else moved it: only 0
-- percent is shut.
function _cabin.openPercent(c)
    local isOpen = c.detentIndex == c.numDetents - 1
    local percent = tonumber(c.openPercent)
    if not percent or (percent > 0) ~= isOpen then return isOpen and 100 or 0 end
    return math.min(100, percent)
end

-- Returns whether that opened or shut it.
function _cabin.setOpenPercent(c, percent)
    local detent = percent > 0 and c.numDetents - 1 or 0
    local hasMoved = c.detentIndex ~= detent
    c.openPercent, c.detentIndex = percent, detent
    return hasMoved
end

-- How open the valves are between them, or nil with none.
function _cabin.valvePercent(canvas)
    local total, n = 0, 0
    for _, c in ipairs(canvas.controls) do
        if _cabin.isValve(c) then total, n = total + _cabin.openPercent(c), n + 1 end
    end
    return n > 0 and total / n or nil
end

-- Runs the cabin for dt seconds. Returns whether its altitude is worth saving (it
-- got where it was going, or passed another STEP feet: a climb takes minutes, and
-- a save copies the whole system), and whether a valve opened or shut.
function _cabin.step(canvas, dt)
    local isAuto, e = _cabin.isAuto(canvas), _cabin.controller(canvas)
    local isRunning = e ~= nil and canvas.mode == "control"
    local isDumping = isRunning and e.cabinDump == true
    local valves, hasAir, hasMoved, percent = {}, false, false, _cabin.valvePercent(canvas)
    for _, c in ipairs(canvas.controls) do
        if _cabin.isValve(c) then
            table.insert(valves, c)
            c.noOperate = isAuto or isDumping or nil
            c.statusText = nil
            hasAir = hasAir or c.hasSupply == true
        end
    end
    canvas._cabinHasAir, canvas._cabinTrend = hasAir, 0
    if not isRunning then return false, false end
    local alt, maxAlt, maxRate, balance = _cabin.alt(e), _cabin.maxAlt(e), _cabin.maxRate(e), _cabin.BALANCE
    local target, rate = alt, 0
    if #valves == 0 then -- nothing to work it with
    elseif isDumping then
        target, rate, percent = maxAlt, math.max(_cabin.DUMP_RATE, maxRate), 100
    elseif isAuto then
        if hasAir then target, rate = _cabin.setAlt(e), _cabin.setRate(e) end
        local way = target > alt and 1 or target < alt and -1 or 0
        percent = hasAir and balance + way * rate / maxRate * (way > 0 and 100 - balance or balance) or 0
    else
        local lean = percent / 100
        if hasAir then lean = (percent - balance) / (percent > balance and 100 - balance or balance) end
        target, rate = lean > 0 and maxAlt or lean < 0 and 0 or alt, math.abs(lean) * maxRate
    end
    canvas._cabinTrend = target > alt and 1 or target < alt and -1 or 0
    for _, c in ipairs(valves) do
        if isDumping or isAuto then
            if _cabin.setOpenPercent(c, (isDumping or c.hasSupply) and percent or 0) then hasMoved = true end
        end
        local open = _cabin.openPercent(c)
        c.statusText = open > 0 and string.format("%.0f%% OPEN", open) or "CLOSED"
    end
    if target == alt then return false, hasMoved end
    local change = rate * dt / 60
    e.cabinAlt = target > alt and math.min(target, alt + change) or math.max(target, alt - change)
    return e.cabinAlt == target or math.floor(e.cabinAlt / _cabin.STEP) ~= math.floor(alt / _cabin.STEP), hasMoved
end

function _cabin.statusText(canvas, e)
    local trend = canvas._cabinTrend or 0
    local doing = trend > 0 and "CLIMBING" or trend < 0 and "DESCENDING" or not canvas._cabinHasAir and "NO AIR"
        or _cabin.alt(e) >= _cabin.maxAlt(e) and "AT MAX" or "HOLDING"
    return (e.cabinDump and "DUMP  " or _cabin.isAuto(canvas) and "AUTO  " or "MANUAL  ") .. doing
end

-- FIRE BOTTLE: a sphere of agent, its one port the discharge neck at the bottom.
-- Its charge is e.fillPercent (nil is full), the level its fluid is drawn at;
-- its pressure falls with it. Once something lets the agent out it all goes in
-- DISCHARGE_SECONDS (see _fireBottle.tick), and stays out until recharged.
_fireBottle = {
    BODY = "Sprites/element_fireBottle.png",
    FLOW = "Sprites/element_fireBottleFlow.png",
    TERMINALS = { { x = 0, y = 0.5, exitX = 0, exitY = 1 } },
    DISCHARGE_SECONDS = 2,
}
gdsGui_schematic_setControlFluidSprite(_fireBottle.BODY, _fireBottle.FLOW)
gdsGui_schematic_setFluidLevelRange(_fireBottle.BODY, 199 / 1080, 781 / 1080)

-- Any source's pressure right now: what was entered for it, less what a fire
-- bottle has let out.
function _fireBottle.psi(source)
    local full = tonumber(source.voltage)
    if source.spritePath ~= _fireBottle.BODY or not full or not source.fillPercent then return source.voltage end
    return math.floor(full * source.fillPercent / 100 + 0.5)
end

-- {bottle id -> how} for every bottle whose agent has a way out: a nozzle it
-- reaches, or a duct's open end ("open"), or a blown thermal disc ("disc", when
-- it has both). A gauge or a disc still in place lets nothing out.
-- attribution: {node id -> set of the sources reaching it}.
function _fireBottle.findVenting(canvas, attribution)
    local venting = {}
    local function letsOut(nodeId, how)
        for sourceId in pairs(attribution[nodeId] or {}) do
            if venting[sourceId] ~= "disc" then venting[sourceId] = how or "open" end
        end
    end
    for _, e in ipairs(canvas.elements) do
        if _thermalDisc.isDisc(e) then
            if e.discBlown then letsOut(e.id, "disc") end
        elseif e.componentType == "sink" and e.spritePath ~= _pressureGauge.BODY then
            letsOut(e.id)
        end
    end
    for _, w in ipairs(canvas.wires) do
        if w.leaking then letsOut(w.pumpedDirection == "forward" and w.toElementId or w.fromElementId) end
    end
    return venting
end

-- Lets dt seconds of agent out of every venting bottle. Returns whether any
-- charge changed, and whether one just ran out.
function _fireBottle.discharge(elements, venting, dt)
    local changed, emptied = false, false
    for _, e in ipairs(elements) do
        local charge = e.fillPercent or 100
        if e.spritePath == _fireBottle.BODY and venting[e.id] and charge > 0 then
            e.fillPercent = math.max(0, charge - 100 * dt / _fireBottle.DISCHARGE_SECONDS)
            changed, emptied = true, emptied or e.fillPercent == 0
        end
    end
    return changed, emptied
end

-- HYDRAULIC's ACTUATOR: the same barrel twice, rod in and rod out, so swapping
-- them only moves the piston. Its one port is the barrel's left end, the side
-- that pushes the rod out. A global table: this file is at the 200-local ceiling.
_actuator = {
    RETRACTED = "Sprites/element_hydraulicActuatorRetracted.png",
    EXTENDED = "Sprites/element_hydraulicActuatorExtended.png",
    FLUID = "Sprites/element_hydraulicActuatorFluid.png",
    TERMINALS = { { x = -0.481, y = 0, exitX = -1, exitY = 0 } },
}
-- Rod out, the barrel holds fluid in the feeding pipe's color; the actuator
-- itself stays pipe-wall gray, rod in or out.
gdsGui_schematic_setControlFluidSprite(_actuator.EXTENDED, _actuator.FLUID, _actuator.RETRACTED)
function _actuator.isActuator(e)
    return e.spritePath == _actuator.RETRACTED or e.spritePath == _actuator.EXTENDED
end
-- Rod out on every actuator with pressure at it, in on the rest.
-- pressureAt(id): the PSI reaching that element, nil for none. It's not
-- compared to the actuator's own PSI REQUIREMENT, which is still just text.
function _actuator.updateSprites(canvas, pressureAt)
    for _, e in ipairs(canvas.elements) do
        if _actuator.isActuator(e) then
            e.spritePath = (pressureAt(e.id) or 0) > 0 and _actuator.EXTENDED or _actuator.RETRACTED
        end
    end
end

-- AIR OUTLET: a round gasper vent seen from the front. BLEED AIR OUTLET: a
-- flanged duct end seen from the side, with an arrow of air leaving it. Both
-- meet their duct at the left edge and stay pipe-wall gray; the air takes the
-- feeding duct's color, and shows only while air reaches the outlet.
_airOutlet = {
    BODY = "Sprites/element_airOutlet.png",
    FLOW = "Sprites/element_airOutletFlow.png",
    TERMINALS = { { x = -0.469, y = 0, exitX = -1, exitY = 0 } },
    BLEED_BODY = "Sprites/element_bleedAirOutlet.png",
    BLEED_FLOW = "Sprites/element_bleedAirOutletFlow.png",
    BLEED_TERMINALS = { { x = -0.477, y = 0, exitX = -1, exitY = 0 } },
}
gdsGui_schematic_setControlFluidSprite(_airOutlet.BODY, _airOutlet.FLOW)
gdsGui_schematic_setControlFluidSprite(_airOutlet.BLEED_BODY, _airOutlet.BLEED_FLOW)

-- BLEED AIR SOURCE: an engine compressor cut open and seen from above, intake
-- toward the nose, its bleed port low on the right edge, on a grid line at its
-- 4 x 4 size. Air fills it only while it has a pressure set.
_bleedSource = {
    BODY = "Sprites/element_bleedAirSource.png",
    FLOW = "Sprites/element_bleedAirSourceFlow.png",
    TERMINALS = { { x = 0.5, y = 0.25, exitX = 1, exitY = 0 } },
}
gdsGui_schematic_setControlFluidSprite(_bleedSource.BODY, _bleedSource.FLOW)

-- The oxygen masks, by catalog label. CREW MASK: a quick-donning mask seen
-- from the front. PASSENGER MASK: a drop-down cup seen from the side, its
-- reservoir bag below. THERAPEUTIC MASK: a medical mask seen from the front,
-- its cross a separate sprite that keeps its own colors. Each one's hose meets the duct low on the left edge, on
-- a grid line at their 4 x 4 size, and what the oxygen fills (hose, harness,
-- bag, flow indicator) follows the same rules as the outlets above.
_oxygenMask = {
    BODY = {
        ["CREW MASK"]      = "Sprites/element_crewMask.png",
        ["PASSENGER MASK"] = "Sprites/element_passengerMask.png",
        ["THERAPEUTIC MASK"] = "Sprites/element_therapeuticMask.png",
    },
    FLOW = {
        ["CREW MASK"]      = "Sprites/element_crewMaskFlow.png",
        ["PASSENGER MASK"] = "Sprites/element_passengerMaskFlow.png",
        ["THERAPEUTIC MASK"] = "Sprites/element_therapeuticMaskFlow.png",
    },
    CROSS = "Sprites/element_therapeuticMaskCross.png",
    TERMINALS = { { x = -0.5, y = 0.25, exitX = -1, exitY = 0 } },
}

-- Body sprites whose flow layer shows only while a source reaches them.
_airOutlet.flowBodies = { [_airOutlet.BODY] = true, [_airOutlet.BLEED_BODY] = true }
for label, body in pairs(_oxygenMask.BODY) do
    gdsGui_schematic_setControlFluidSprite(body, _oxygenMask.FLOW[label])
    _airOutlet.flowBodies[body] = true
end
gdsGui_schematic_setElementTrueColorSprite(_oxygenMask.BODY["THERAPEUTIC MASK"], _oxygenMask.CROSS)

-- PRESSURE GAUGE: a small display board. Its screen shows the pressure reaching
-- it (see schematicElementScreenText) and the light under it follows the flow
-- rules above. The square art is drawn for a 4 x 3 board, and GLASS is where
-- its screen sits, as fractions of that board.
_pressureGauge = {
    BODY = "Sprites/element_pressureGauge.png",
    FLOW = "Sprites/element_pressureGaugeFlow.png",
    SCREEN = "Sprites/element_pressureGaugeScreen.png",
    GLASS = { 120 / 1080, 190 / 810, 840 / 1080, 430 / 810 },
}
gdsGui_schematic_setControlFluidSprite(_pressureGauge.BODY, _pressureGauge.FLOW)
gdsGui_schematic_setElementTrueColorSprite(_pressureGauge.BODY, _pressureGauge.SCREEN)
gdsGui_schematic_setElementScreen(_pressureGauge.BODY, unpack(_pressureGauge.GLASS))
_airOutlet.flowBodies[_pressureGauge.BODY] = true

-- PRESSURE REGULATOR: high pressure in on the wide left side, reduced pressure
-- out on the narrow right one, on a grid line at its 4 x 4 size. It holds its
-- outlet at e.regulatorSetPsi, or at whatever reaches it when that's lower. The
-- set pressure is picked on its control-mode slider (see _elementControlRows),
-- from 0, which shuts it like a closed valve with its fluid stopping at the
-- seat, up to e.regulatorMaxPsi, asked for at placement.
_regulator = {
    BODY = "Sprites/element_pressureRegulator.png",
    FLOW = "Sprites/element_pressureRegulatorFlow.png",
    CLOSED_FLOW = "Sprites/element_pressureRegulatorFlowClosed.png",
    DEFAULT_SET_PSI = 70, -- a usual crew oxygen supply pressure
    DEFAULT_MAX_PSI = 100,
    TERMINALS = {
        { x = -0.5, y = 0.25, exitX = -1, exitY = 0, flow = "in" },
        { x =  0.5, y = 0.25, exitX =  1, exitY = 0, flow = "out" },
    },
}
gdsGui_schematic_setControlFluidSprite(_regulator.BODY, _regulator.FLOW)
_airOutlet.flowBodies[_regulator.BODY] = true

function _regulator.maxPsi(e)
    local max = tonumber(e.regulatorMaxPsi)
    return max and max > 0 and max or _regulator.DEFAULT_MAX_PSI
end

function _regulator.setPsi(e)
    return math.max(0, math.min(_regulator.maxPsi(e), tonumber(e.regulatorSetPsi) or _regulator.DEFAULT_SET_PSI))
end

-- The placement grid's and PROPERTIES menu's row for the slider's top end.
function _regulator.maxRow(e)
    return { key = "regulatorMaxPsi", label = "MAX OUTLET PSI", target = "field", numeric = true, numericOnly = true,
        value = string.format("%.12g", _regulator.maxPsi(e or {})) }
end

-- Makes every closed regulator in graph block like an open gate, and picks the
-- fluid each one shows. Returns {id -> set PSI} for ModelSolver.solveSourceLimits,
-- nil when there's no regulator at all.
function _regulator.apply(elements, graph)
    local limits
    for _, e in ipairs(elements) do
        if e.spritePath == _regulator.BODY and graph.nodes[e.id] then
            limits = limits or {}
            limits[e.id] = _regulator.setPsi(e)
            if limits[e.id] == 0 then graph.nodes[e.id].role = "gate" end
            e.fluidSpritePath = limits[e.id] == 0 and _regulator.CLOSED_FLOW or nil
        end
    end
    return limits
end

-- RELIEF VALVE: a spring-loaded valve on a branch, its port at the bottom and
-- its vent on the right. It opens by itself while more than e.reliefPsi reaches
-- it, holding its stretch of line at that pressure by venting the rest (see
-- ModelSolver.pressureZone), and shuts again when the supply falls back. Which
-- sprite it shows is its state.
_relief = {
    BODY = "Sprites/element_reliefValve.png",
    FLOW = "Sprites/element_reliefValveFlow.png",
    OPEN_BODY = "Sprites/element_reliefValveOpen.png",
    OPEN_FLOW = "Sprites/element_reliefValveOpenFlow.png",
    TERMINALS = { { x = 0, y = 0.5, exitX = 0, exitY = 1 } },
    DEFAULT_PSI = 90,
}
gdsGui_schematic_setControlFluidSprite(_relief.BODY, _relief.FLOW)
gdsGui_schematic_setControlFluidSprite(_relief.OPEN_BODY, _relief.OPEN_FLOW)
_airOutlet.flowBodies[_relief.BODY] = true
_airOutlet.flowBodies[_relief.OPEN_BODY] = true

function _relief.isRelief(e)
    return e.spritePath == _relief.BODY or e.spritePath == _relief.OPEN_BODY
end

function _relief.psi(e)
    local psi = tonumber(e.reliefPsi)
    return psi and psi > 0 and psi or _relief.DEFAULT_PSI
end

-- The placement grid's and PROPERTIES menu's row for its opening pressure.
function _relief.psiRow(e)
    return { key = "reliefPsi", label = "OPENS AT PSI", target = "field", numeric = true, numericOnly = true,
        value = string.format("%.12g", _relief.psi(e or {})) }
end

-- Opens or shuts every relief valve for the pressure reaching it. limits: what
-- _regulator.apply returned; the same with each open valve's stretch of line
-- held to its pressure comes back, nil if there's neither kind. The lowest set
-- goes first, since its opening can keep a higher one shut. voltageOf(id): a
-- source's own pressure.
function _relief.settle(elements, graph, sourceStates, gateStates, limits, voltageOf)
    local valves, regulators = {}, limits or {}
    for _, e in ipairs(elements) do
        if _relief.isRelief(e) and graph.nodes[e.id] then table.insert(valves, e) end
    end
    if #valves == 0 then return limits end
    table.sort(valves, function(a, b)
        if _relief.psi(a) ~= _relief.psi(b) then return _relief.psi(a) < _relief.psi(b) end
        return a.id < b.id
    end)
    local held = {}
    for id, limit in pairs(regulators) do held[id] = limit end
    for _, e in ipairs(valves) do
        local set, isOpen = _relief.psi(e), false
        for id, limit in pairs(ModelSolver.solveSourceLimits(graph, sourceStates, gateStates, held)[e.id] or {}) do
            local psi = tonumber(voltageOf(id))
            if psi and math.min(psi, limit) > set then isOpen = true end
        end
        e.spritePath = isOpen and _relief.OPEN_BODY or _relief.BODY
        if isOpen then
            for id in pairs(ModelSolver.pressureZone(graph, e.id, gateStates, regulators)) do
                held[id] = math.min(held[id] or math.huge, set)
            end
        end
    end
    return held
end

-- A shut relief valve takes no liquid: for model/fluid.lua, which would drain
-- into any "sink".
function _relief.sealShut(elements, graph)
    for _, e in ipairs(elements) do
        if e.spritePath == _relief.BODY and graph.nodes[e.id] then graph.nodes[e.id].role = "gate" end
    end
end

-- SAFETY VALVE: a round poppet valve cap, its vent slots and seat ring the
-- only cutouts — symmetric, so it has no single port side to line up (no
-- explicit terminals, same generic fallback connection every other
-- catalog item without one gets). Not wired into any pressure-threshold
-- model yet (see the catalog entry's own comment), so unlike RELIEF VALVE
-- it never swaps bodies — just the one BODY, with FLOW showing cabin air
-- through its cutouts while something reaches it.
_safetyValve = {
    BODY = "Sprites/element_safetyValve.png",
    FLOW = "Sprites/element_safetyValveFlow.png",
}
gdsGui_schematic_setControlFluidSprite(_safetyValve.BODY, _safetyValve.FLOW)
_airOutlet.flowBodies[_safetyValve.BODY] = true

-- DISCHARGE NOZZLE: a flared cone, its port the middle of its left edge. It
-- sprays, in the feeding duct's color, only while agent reaches it.
_dischargeNozzle = {
    BODY = "Sprites/element_dischargeNozzle.png",
    FLOW = "Sprites/element_dischargeNozzleFlow.png",
    TERMINALS = { { x = -0.5, y = 0, exitX = -1, exitY = 0 } },
}
gdsGui_schematic_setControlFluidSprite(_dischargeNozzle.BODY, _dischargeNozzle.FLOW)
_airOutlet.flowBodies[_dischargeNozzle.BODY] = true

-- THERMAL DISCHARGE INDICATOR: the disc on the aircraft's skin that a fire
-- bottle's pressure blows out when it overheats, its port the middle of its left
-- edge. e.discBlown is set by its pop-up's OVERHEAT button (there's no
-- temperature model). Which sprite it shows is its state: in place, blown with
-- agent still leaving, or blown and empty. The disc keeps its own colors.
_thermalDisc = {
    BODY = "Sprites/element_thermalDisc.png",
    FLOW = "Sprites/element_thermalDiscFlow.png",
    CAP = "Sprites/element_thermalDiscCap.png",
    VENTING_BODY = "Sprites/element_thermalDiscVenting.png",
    VENTING_FLOW = "Sprites/element_thermalDiscVentingFlow.png",
    VENTING_RED = "Sprites/element_thermalDiscVentingRed.png",
    BLOWN_BODY = "Sprites/element_thermalDiscBlown.png",
    TERMINALS = { { x = -0.5, y = 0, exitX = -1, exitY = 0 } },
}
gdsGui_schematic_setControlFluidSprite(_thermalDisc.BODY, _thermalDisc.FLOW, _thermalDisc.BLOWN_BODY)
gdsGui_schematic_setControlFluidSprite(_thermalDisc.VENTING_BODY, _thermalDisc.VENTING_FLOW)
gdsGui_schematic_setElementTrueColorSprite(_thermalDisc.BODY, _thermalDisc.CAP)
gdsGui_schematic_setElementTrueColorSprite(_thermalDisc.VENTING_BODY, _thermalDisc.VENTING_RED)
_airOutlet.flowBodies[_thermalDisc.BODY] = true
_airOutlet.flowBodies[_thermalDisc.VENTING_BODY] = true

function _thermalDisc.isDisc(e)
    return e.spritePath == _thermalDisc.BODY or e.spritePath == _thermalDisc.VENTING_BODY
        or e.spritePath == _thermalDisc.BLOWN_BODY
end

-- attribution: {node id -> set of the sources reaching it}.
function _thermalDisc.updateSprites(canvas, attribution)
    for _, e in ipairs(canvas.elements) do
        if _thermalDisc.isDisc(e) then
            local isFed = attribution[e.id] and next(attribution[e.id])
            e.spritePath = not e.discBlown and _thermalDisc.BODY
                or isFed and _thermalDisc.VENTING_BODY or _thermalDisc.BLOWN_BODY
        end
    end
end

-- FIRE DETECTOR: the box a sensing loop plugs into, its two ports the plugs on
-- its top edge. They take only SENSING LOOP lines, never the agent's duct. Which
-- sprite it shows is its state, set by its pop-up's FIRE/CLEAR button (there's no
-- temperature model). In a fire its lamp and every loop on it glow.
_fireDetector = {
    BODY = "Sprites/element_fireDetector.png",
    FIRE_BODY = "Sprites/element_fireDetectorFire.png",
    FIRE_RED = "Sprites/element_fireDetectorFireRed.png",
    LOOP = "SENSING LOOP",
    TERMINALS = { { x = -0.25, y = -0.5, exitX = 0, exitY = -1, name = "A" },
                  { x = 0.25, y = -0.5, exitX = 0, exitY = -1, name = "B" } },
}
gdsGui_schematic_setSpriteLineKind(_fireDetector.BODY, _fireDetector.LOOP)
gdsGui_schematic_setSpriteLineKind(_fireDetector.FIRE_BODY, _fireDetector.LOOP, true)
gdsGui_schematic_setControlFluidSprite(_fireDetector.BODY, nil, _fireDetector.FIRE_BODY)
gdsGui_schematic_setElementTrueColorSprite(_fireDetector.FIRE_BODY, _fireDetector.FIRE_RED)

function _fireDetector.isDetector(e)
    return e.spritePath == _fireDetector.BODY or e.spritePath == _fireDetector.FIRE_BODY
end

-- FIRE WARNING LIGHT: an annunciator lit by the canvas's fire detectors. It
-- watches every detector until its PROPERTIES menu links it to only some of
-- them (e.linkedDetectors, a list of their ids; nil is all, including any added
-- later). Which sprite it shows is worked out from theirs, never set by hand.
_fireLight = {
    BODY = "Sprites/element_fireWarningLight.png",
    ON_BODY = "Sprites/element_fireWarningLightOn.png",
    ON_RED = "Sprites/element_fireWarningLightOnRed.png",
}
gdsGui_schematic_setControlFluidSprite(_fireLight.BODY, nil, _fireLight.ON_BODY)
gdsGui_schematic_setElementTrueColorSprite(_fireLight.ON_BODY, _fireLight.ON_RED)

function _fireLight.isLight(e)
    return e.spritePath == _fireLight.BODY or e.spritePath == _fireLight.ON_BODY
end

-- TEST SWITCH: a push-to-test button. At TEST it lights the fire warning lights
-- it's linked to, whatever their detectors sense; the detectors don't change.
-- Linked like a light is to its detectors, in c.linkedLights.
_fireLight.SWITCH = { "Sprites/control_testSwitch.png", "Sprites/control_testSwitchOn.png" }
gdsGui_schematic_setControlFluidSprite(_fireLight.SWITCH[1], nil, _fireLight.SWITCH[2])
gdsGui_schematic_setElementTrueColorSprite(_fireLight.SWITCH[2], "Sprites/control_testSwitchOnAmber.png")

function _fireLight.isSwitch(c)
    return c.spritePaths ~= nil and c.spritePaths[1] == _fireLight.SWITCH[1]
end

-- For a light or a test switch: the field its links are in, and what tells the
-- elements it can be linked to. nil for anything else.
function _fireLight.linkKind(entity)
    if _fireLight.isLight(entity) then return "linkedDetectors", _fireDetector.isDetector end
    if _fireLight.isSwitch(entity) then return "linkedLights", _fireLight.isLight end
end

function _fireLight.isLinked(entity, targetId)
    local links = entity[(_fireLight.linkKind(entity))]
    if not links then return true end
    for _, id in ipairs(links) do
        if id == targetId then return true end
    end
    return false
end

-- Lights each light on canvas that has a linked detector sensing a fire, or is
-- linked to a switch at TEST.
function _fireLight.update(canvas)
    for _, light in ipairs(canvas.elements) do
        if _fireLight.isLight(light) then
            local isOn = false
            for _, d in ipairs(canvas.elements) do
                if d.spritePath == _fireDetector.FIRE_BODY and _fireLight.isLinked(light, d.id) then isOn = true end
            end
            for _, c in ipairs(canvas.controls) do
                if _fireLight.isSwitch(c) and c.detentIndex == 1 and _fireLight.isLinked(c, light.id) then isOn = true end
            end
            light.spritePath = isOn and _fireLight.ON_BODY or _fireLight.BODY
        end
    end
end

-- The PROPERTIES menu's list: everything on the canvas that entity can be
-- linked to, linked or not.
function _fireLight.linkRows(canvas, entity)
    local rows = {}
    local _, isTarget = _fireLight.linkKind(entity)
    for _, e in ipairs(canvas.elements) do
        if isTarget(e) then
            table.insert(rows, { key = e.id, label = e.label or e.id, target = "fireLink",
                choices = { "LINKED", "UNLINKED" }, value = _fireLight.isLinked(entity, e.id) and "LINKED" or "UNLINKED" })
        end
    end
    if #rows == 0 then
        rows[1] = { key = "__noLinks", label = _fireLight.isLight(entity) and "FIRE DETECTORS" or "WARNING LIGHTS",
            target = "derived", choices = { "NONE PLACED" }, value = "" }
    end
    return rows
end

-- Links or unlinks one of them, dropping any that are gone from the canvas.
function _fireLight.setLink(canvas, entity, targetId, isLinked)
    local ids, isAll = {}, true
    local field, isTarget = _fireLight.linkKind(entity)
    for _, e in ipairs(canvas.elements) do
        if isTarget(e) then
            local keep = _fireLight.isLinked(entity, e.id)
            if e.id == targetId then keep = isLinked end
            if keep then table.insert(ids, e.id) else isAll = false end
        end
    end
    entity[field] = not isAll and ids or nil
    _fireLight.update(canvas)
end

-- What a gauge's screen says for a sensed value like "1850PSI", and whether
-- it's lit: whole numbers, or one decimal under 100, and an unlit 0 for none.
function _pressureGauge.reading(sensed)
    local value = tonumber((tostring(sensed or ""):match("^%-?[%d%.]+")))
    if not value or value == 0 then return "0", false end
    local isWhole = math.abs(value) >= 100 or value == math.floor(value)
    return string.format(isWhole and "%.0f" or "%.1f", value), true
end
-- attribution: {nodeId -> set of the sources reaching it}, see model/solver.lua.
function _airOutlet.updateFlow(canvas, attribution)
    for _, e in ipairs(canvas.elements) do
        if _airOutlet.flowBodies[e.spritePath or ""] then
            e.fluidHidden = not (attribution[e.id] and next(attribution[e.id]))
        elseif e.spritePath == _bleedSource.BODY then
            e.fluidHidden = (tonumber((tostring(e.voltage or ""):match("^[%d%.]+"))) or 0) == 0
        end
    end
end

-- EJECTOR's ports: motive in on the left, discharge out on the right, and
-- suction at the very center of its artwork. The suction port leaves on the
-- vertical axis with no side of its own, so its pipe runs straight up or
-- straight down, whichever way the far end lies, without turning the ejector.
-- Also read by _convertLegacySchematicSystem, which gives every saved ejector
-- these on load, so one placed before a change here picks it up.
_EJECTOR_SPRITE_PATH = "Sprites/element_ejector.png"
_EJECTOR_TERMINALS = {
    { x = -0.5, y = 0, exitX = -1, exitY = 0, flow = "in" },
    { x =  0,   y = 0, exitX =  0, exitY = 1, flow = "in", suction = true },
    { x =  0.5, y = 0, exitX =  1, exitY = 0, flow = "out" },
}

-- Every CHECK VALVE's own two ports -- anode/input on the left, cathode/
-- output on the right at rotation 0, same positions ELECTRICAL's DIODE
-- above already uses (both draw via the identical _drawDiodeSymbol, so the
-- same offsets line up on either one). A connector can now only land on
-- one of these two exact points, not the valve's body generally -- see
-- _terminals.nearest, which already requires a terminals array to resolve
-- any terminal at all; an anchor with none (every CHECK VALVE, until now)
-- falls through to a generic, anywhere-on-the-body connection instead.
_CHECK_VALVE_TERMINALS = {
    { x = -0.416, y = 0.03,  exitX = -1, exitY = 0, flow = "in" },
    { x =  0.419, y = 0.009, exitX =  1, exitY = 0, flow = "out" },
}

-- Every single-pole SWITCH-like gate's own two ports -- measured off
-- control_switchClosed.png's own two terminal rings (top common, bottom
-- contact; see that sprite), shared by every system's reskin of the same
-- control (SWITCH, SHUTOFF VALVE, FUEL SHUTOFF VALVE, BLEED VALVE,
-- OUTFLOW VALVE). Same "terminals array required to land a connector
-- there at all" reasoning as _CHECK_VALVE_TERMINALS above -- DPST SWITCH
-- and BUS TIE already define their own for this same reason.
_SWITCH_TERMINALS = {
    { x = 0, y = -0.42, exitX = 0, exitY = -1 },
    { x = 0, y =  0.42, exitX = 0, exitY =  1 },
}

-- Every piped system's non-directional valve (SHUTOFF VALVE, FUEL SHUTOFF
-- VALVE, BLEED VALVE, OUTFLOW VALVE, PACK VALVE, ...): a gate across a
-- pipe, its walls running the full height of the art. Index 1 is the
-- no-flow position, same convention as _SWITCH_SPRITE_PATHS, which for a
-- valve is the CLOSED art; index 2, the flowing position, is the OPEN art.
-- While the open art shows, the library draws control_fluidValveFluid.png
-- under it in the connected pipe's own fluid color (see
-- gdsGui_schematic_setControlFluidSprite). Globals, not locals: this file
-- sits at Lua's 200-local ceiling.
_FLUID_VALVE_SPRITE_PATHS = {"Sprites/control_fluidValveClosed.png", "Sprites/control_fluidValveOpen.png"}
_FLUID_VALVE_FLUID_SPRITE_PATH = "Sprites/control_fluidValveFluid.png"
gdsGui_schematic_setControlFluidSprite(_FLUID_VALVE_SPRITE_PATHS[2], _FLUID_VALVE_FLUID_SPRITE_PATH, _FLUID_VALVE_SPRITE_PATHS[1])

-- The fluid art runs the sprite's full height, so the two ports sit at
-- its top and bottom edges, where the fluid ends.
_FLUID_VALVE_TERMINALS = {
    { x = 0, y = -0.5, exitX = 0, exitY = -1 },
    { x = 0, y =  0.5, exitX = 0, exitY =  1 },
}

-- A BUS's load: entity.loads, an array of {name, amps} added one at a time
-- from its own PROPERTIES menu's "+ ADD LOAD" row (or the catalog's LIGHT/
-- MOTOR/HEATER shortcuts — see _openLoadPropertiesGrid) and shown summed in
-- its diagram label. entity.busLoadAmps (nil reads as 0) is the older
-- single-slider value this replaced — a bus saved before loads had their
-- own list still has one and no entity.loads, so _busLoadText adds both
-- rather than picking one, with no migration step needed either way.
_BUS_SPRITE_PATH = "Sprites/element_bus.png"
_BUS_LOAD_MAX_AMPS = 100

function _busLoadText(entity)
    local amps = entity.busLoadAmps or 0
    for _, load in ipairs(entity.loads or {}) do amps = amps + (load.amps or 0) end
    return string.format("%g %s", amps, amps == 1 and "amp" or "amps")
end

-- abbrev: the short (up to 4-letter) name the ELEMENT PROPERTIES grid
-- suggests for a newly placed item, as ABBREV_N (e.g. BATT_1) — see
-- schematicCatalogItemChosen/_suggestedPlacementName.
-- pipeConnectors: this system's connectors draw as pipes with fluid inside
-- (see schematic_gdsGuiLib.lua's gdsGui_schematic_setPipeConnectors), rather
-- than as plain wires, and this is what its menus call them: PIPE for a system
-- carrying liquid, DUCT for one carrying gas. connectorName: a more specific name
-- for the menus. loopName: a second connector the ADD menu lists beside it, one
-- only the elements given that line kind take (see _fireDetector).
--
-- Changing an existing item below (its sprite(s), terminals, componentType,
-- default shape, ...)? Read _convertLegacySchematicSystem's own CHECKLIST
-- comment first — every instance already placed from the old version of
-- this entry needs its own matching fix-up there, or it's stuck looking/
-- behaving like the old entry forever.
local SCHEMATIC_CATALOG = {
    -- The app's one free-tier system (see TODO.md) -- listed first so it's
    -- the gallery's own first impression. A gas DUCT system like PNEUMATICS/
    -- PRESSURIZATION, with its own medium (model/media/oxygen.lua).
    { system = "OXYGEN", pipeConnectors = "DUCT", items = {
        -- The bottle/generator itself -- always "there" whenever placed,
        -- same always-on-when-placed role BLEED AIR SOURCE/PRESSURIZATION's
        -- own BLEED AIR SOURCE play in their own systems. No
        -- defaultProperties -- PRESSURE already comes from the placement
        -- grid's own source TYPE/VALUE row (same reasoning BATTERY's own
        -- comment, above in the ELECTRICAL catalog, gives for VOLTAGE).
        { label = "OXYGEN TANK", abbrev = "OTNK", kind = "element", shapeType = "rect",
          spritePath = _OXYGEN_CYLINDER_SPRITE_PATH,
          gridW = 3, gridH = 5, componentType = "source", terminals = _OXYGEN_CYLINDER_TERMINALS },
        -- Steps the bottle's own high stored pressure down to regulated line
        -- pressure before it ever reaches MANIFOLD -- a real fitting between
        -- OXYGEN TANK and the rest of the system, same inline placement a
        -- real aircraft's own reducer sits at. componentType "path" ("just
        -- carries whatever reaches it", per model/graph.lua's own node-role
        -- comment), not "gate": it isn't pilot-operated, so there's nothing
        -- to switch, just a slider for its outlet pressure (see _regulator).
        { label = "PRESSURE REGULATOR", abbrev = "OREG", kind = "element", shapeType = "rect",
          spritePath = _regulator.BODY, terminals = _regulator.TERMINALS,
          gridW = 4, gridH = 4, componentType = "path" },
        -- Same generated, NOT reshapable, relocate/cardinal-rotate-only
        -- design as every other system's own MANIFOLD above (see
        -- HYDRAULIC's own entry for the full comment) -- one trunk duct
        -- splitting into n outflow lines off a header spine.
        { label = "MANIFOLD", abbrev = "OMFD", kind = "element", shapeType = "rect",
          gridW = 8, gridH = 3, componentType = "path", terminals = _MANIFOLD_TERMINALS },
        -- The bottle/manifold's own automatic overpressure relief -- vents on
        -- its own if PRESSURE REGULATOR ever lets line pressure climb too
        -- high, same "just the vented end itself" role FUEL's own RELIEF
        -- VALVE and PRESSURIZATION's own SAFETY VALVE play one system over
        -- (see either entry's own comment) -- componentType "sink", not
        -- "gate": it isn't pilot-operated, so there's no switch position to
        -- give it; it opens by itself (see _relief).
        { label = "RELIEF VALVE", abbrev = "ORLV", kind = "element", shapeType = "rect",
          spritePath = _relief.BODY, terminals = _relief.TERMINALS,
          gridW = 4, gridH = 4, componentType = "sink" },
        -- Non-user-operated, one-way flow -- same role/geometry-derived
        -- conduction direction as every other system's own CHECK VALVE above
        -- (see HYDRAULIC's own entry for the full comment), e.g. isolating a
        -- walk-around bottle so it can't bleed back into the main supply.
        { label = "CHECK VALVE", abbrev = "OCVL", kind = "element", shapeType = "diode",
          gridW = 2, gridH = 2, componentType = "directionalGate", terminals = _CHECK_VALVE_TERMINALS },
        -- The pilot-operated shutoff itself, same single-item pattern as
        -- HYDRAULIC/FUEL's own SHUTOFF VALVE.
        { label = "SHUTOFF VALVE", abbrev = "OSOV", kind = "control",
          presets = { {"CLOSED", "OPEN"} },
          spritePaths = _FLUID_VALVE_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _FLUID_VALVE_TERMINALS },
        -- A digital readout of the pressure reaching it (see _pressureGauge),
        -- on a branch of its own or in line: a "sink" carries pressure on to
        -- whatever else is wired to it, and is never a leaking open end. No
        -- terminals, so a duct can meet its board on any side.
        { label = "PRESSURE GAUGE", abbrev = "OGAU", kind = "element", shapeType = "rect",
          spritePath = _pressureGauge.BODY, gridW = 4, gridH = 3, componentType = "sink" },
        -- The consuming ends, one per kind of mask. Each is a "sink" asking
        -- nothing extra on the placement grid; NAME starts as the usual
        -- ABBREV_N. These replaced a single generic OXYGEN OUTLET: one saved
        -- from it stays a plain circle, since nothing records which kind of
        -- mask it stood for.
        { label = "CREW MASK", abbrev = "CMSK", kind = "element", shapeType = "rect",
          spritePath = _oxygenMask.BODY["CREW MASK"], terminals = _oxygenMask.TERMINALS,
          gridW = 4, gridH = 4, componentType = "sink" },
        { label = "PASSENGER MASK", abbrev = "PMSK", kind = "element", shapeType = "rect",
          spritePath = _oxygenMask.BODY["PASSENGER MASK"], terminals = _oxygenMask.TERMINALS,
          gridW = 4, gridH = 4, componentType = "sink" },
        { label = "THERAPEUTIC MASK", abbrev = "TMSK", kind = "element", shapeType = "rect",
          spritePath = _oxygenMask.BODY["THERAPEUTIC MASK"], terminals = _oxygenMask.TERMINALS,
          gridW = 4, gridH = 4, componentType = "sink" },
    }},
    { system = "ELECTRICAL", items = {
        -- componentType: this item's role in the inference model's graph
        -- (model/graph.lua) — "source" | "path" | "gate" | "directionalGate"
        -- | "sink" — see schematicCatalogItemChosen/PresetChosen below,
        -- which pass it straight through to armElementPlacement/
        -- armControlPlacement. Every system below is tagged now (the
        -- model/media/registry.lua medium registry is what makes a second
        -- tagged system safe — see that file's own header comment) — each
        -- system's own elements/wires/controls are a separate canvas
        -- (schematicStore.aircraft[].systems[].{elements,wires,controls}),
        -- so one aircraft's HYDRAULIC schematic and its ELECTRICAL
        -- schematic are solved/deduced completely independently; nothing
        -- here lets a gate or rule in one system see, let alone affect,
        -- another's state. PRESSURIZATION's CONTROLLER and MODE SWITCH are
        -- the one deliberate exception, left untagged below — neither is a
        -- flow/propagation node (a mode selector and an avionics box, not
        -- something current/fluid/air passes through), so forcing a
        -- source/path/gate/sink role onto either would just be wrong, not
        -- merely incomplete (see that entry's own comment).
        -- gridSize: diameter in grid units (see schematic_gdsGuiLib.lua's
        -- _GRID_SPACING_PX) — every element/control size in this catalog is
        -- authored this way now, not as a multiplier on some shared default.
        { label = "GENERATOR", abbrev = "GENR", kind = "control", presets = { {"OFF", "ON"} },
          spritePaths = _GENERATOR_SPRITE_PATHS, overlaySpritePath = _GENERATOR_OVERLAY_SPRITE_PATH,
          gridSize = 2, componentType = "source" },
        -- No defaultProperties (placement grid asks for NAME/TYPE/VOLTAGE/
        -- POWERED COLOR only) — VOLTAGE already comes from the placement
        -- grid's own source TYPE/VOLTAGE row (componentType == "source";
        -- see schematicElementPlacementExtraRows) and CURRENT is sensed-
        -- only (schematicElementSensedCurrent, never modeled) — either as
        -- a manual property would just sit there duplicating/disagreeing
        -- with it, same reasoning BUS below has for its own VOLTAGE/CURRENT.
        { label = "BATTERY", abbrev = "BATT",   kind = "element", shapeType = "rect",
          spritePath = _BATTERY_SPRITE_PATH,
          gridW = 2, gridH = 3, componentType = "source", terminals = _BATTERY_TERMINALS },
        -- No defaultProperties (placement grid asks for NAME only) — a
        -- bus's own VOLTAGE/CURRENT are SENSED, not authored (see
        -- schematicElementSensedValues' read-only PROPERTIES-menu header),
        -- so a manually-typed VOLTAGE/CURRENT property would only ever sit
        -- there unused, disagreeing with whatever the solver actually infers.
        { label = "BUS", abbrev = "BUS",       kind = "element", shapeType = "rect",
          spritePath = _BUS_SPRITE_PATH,
          gridW = 4, gridH = 2, componentType = "path" },
        -- Anode (flow "in") on the left, cathode (flow "out") on the right,
        -- matching rotation 0 conducting +x (model/graph.lua's
        -- _CARDINAL_FORWARD). A wire on either terminal is the exact
        -- conducting direction, not a geometric guess — see buildGraph.
        { label = "DIODE", abbrev = "DIOD",     kind = "element", shapeType = "diode",
          spritePath = "Sprites/element_diodeTerminals.png",
          gridW = 2, gridH = 2, componentType = "directionalGate",
          terminals = {
              { x = -0.416, y = 0.03,  exitX = -1, exitY = 0, flow = "in" },
              { x =  0.419, y = 0.009, exitX =  1, exitY = 0, flow = "out" },
          } },
        { label = "SWITCH", abbrev = "SWCH",    kind = "control", presets = { {"OPEN", "CLOSED"}, {"OPEN", "CLOSED", "STBY"} },
          spritePaths = _SWITCH_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _SWITCH_TERMINALS },
        -- Double pole, single throw: two mechanically-ganged switch poles
        -- (the crossbar linking them in the artwork) that open/close
        -- together — an interactive OPEN/CLOSED gate like SWITCH above, just
        -- its own icon pair (inline, not a file-scope local like
        -- _SWITCH_SPRITE_PATHS: main.lua sits at Lua's 200-local ceiling)
        -- and 4 wire terminals at the artwork's own terminal circles
        -- (offsets are fractions of the icon box from its center, before
        -- rotation; exitX/exitY is the way a wire leaves that terminal).
        -- Terminal order: top-left, top-right, bottom-left, bottom-right.
        -- Each pole joins its own top terminal
        -- to the bottom one beneath it and never touches the other pole —
        -- see model/graph.lua's "gatePole" role.
        { label = "DPST SWITCH", abbrev = "DPST", kind = "control", presets = { {"OPEN", "CLOSED"} },
          spritePaths = {"Sprites/control_dpstOpen.png", "Sprites/control_dpstClosed.png"},
          gridSize = 3, componentType = "gate",
          terminals = {
              { x = -0.415, y = -0.42, exitX = 0, exitY = -1, pole = 1 },
              { x =  0.153, y = -0.42, exitX = 0, exitY = -1, pole = 2 },
              { x = -0.415, y =  0.42, exitX = 0, exitY =  1, pole = 1 },
              { x =  0.153, y =  0.42, exitX = 0, exitY =  1, pole = 2 },
          } },
        -- Bus tie: a relay joining two buses (one per bus bar in the
        -- artwork) — nobody sets it directly. Its position comes from logic
        -- learned from snapshots (see _relays): what each bus terminal
        -- senses and the position of its command switch, auto-placed above
        -- it and wired to the `signal` terminal at the blade's pivot (see
        -- schematicSourceElementPlaced). The artwork shows open/closed per
        -- that learned position (_relays.updateSprites). Terminals: left
        -- bar, right bar, then the pivot.
        { label = "BUS TIE", abbrev = "BTIE", kind = "element", shapeType = "rect",
          spritePath = "Sprites/control_busTieOpen.png", gridW = 3, gridH = 3, componentType = "gate",
          terminals = {
              { x = -0.48,  y = -0.017, exitX = -1, exitY = 0 },
              { x =  0.479, y = -0.017, exitX =  1, exitY = 0 },
              { x =  0.008, y = -0.18,  exitX =  0, exitY = -1, signal = true },
          } },
        -- These three aren't drawn on the canvas at all — a bus's actual
        -- loads (entity.loads, see _BUS_SPRITE_PATH's own comment above)
        -- are data hanging off the BUS element, not nodes of their own in
        -- model/graph.lua, same reasoning ENGINE's own FUEL FLOW property
        -- gives for not modeling current draw. kind = "load" is its own
        -- catalog dispatch branch (schematicCatalogItemChosen) rather than
        -- "element"/"control": tapping one skips placement entirely and
        -- goes straight to "which bus is this on" (_openLoadBusPicker),
        -- which is itself a shortcut into the same ADD LOAD flow the green
        -- "+" on a bus's own PROPERTIES menu opens (see
        -- schematicElementPropertiesExtraRows) — just with the bus already
        -- decided by the catalog tap instead of asked for up front. LIGHT/
        -- MOTOR/HEATER differ only in the NAME a new load's own properties
        -- grid starts pre-filled with (_openLoadPropertiesGrid); nothing
        -- downstream ever distinguishes "kind" of load beyond that.
        { label = "LIGHT",  kind = "load", componentType = "sink" },
        { label = "MOTOR",  kind = "load", componentType = "sink" },
        { label = "HEATER", kind = "load", componentType = "sink" },
    }},
    { system = "HYDRAULIC", pipeConnectors = "PIPE", items = {
        -- ACCUMULATOR/PUMP mirror BATTERY/GENERATOR's own split exactly: a
        -- passive always-pressurized element (stored residual pressure,
        -- present whenever placed, like a battery) plus a pilot-switchable
        -- source control (its own case/impeller art — see
        -- _FLUID_PUMP_SPRITE_PATHS — with the same spinning-overlay-means-
        -- running affordance as GENERATOR's gear). Placing either asks for
        -- its nominal PRESSURE the same way a new electrical source asks for
        -- VOLTAGE, right in the unified placement grid (model/media/hydraulic.lua's
        -- own magnitudeLabel — see main.lua's schematicElementPlacementExtraRows).
        -- No defaultProperties — PRESSURE already comes from the placement
        -- grid's own source TYPE/VALUE row (same reasoning BATTERY's own
        -- comment, above in the ELECTRICAL catalog, gives for VOLTAGE).
        { label = "ACCUMULATOR", abbrev = "ACUM", kind = "element", shapeType = "rect",
          gridW = 2, gridH = 3, componentType = "source" },
        { label = "PUMP", abbrev = "PUMP", kind = "control", presets = { {"OFF", "ON"} },
          spritePaths = _FLUID_PUMP_SPRITE_PATHS, overlaySpritePath = _FLUID_PUMP_OVERLAY_SPRITE_PATH,
          gridSize = 2, componentType = "source", terminals = _FLUID_PUMP_TERMINALS },
        -- No defaultProperties — PRESSURE is SENSED (schematic
        -- ElementSensedValues' read-only PROPERTIES-menu header), not
        -- authored, same as BUS above.
        -- NOT reshapable (deliberately no reshapable = true, unlike FUEL
        -- TANK below) — its real graphic, one fixed trunk port feeding n
        -- individual "tube-like" outflow stubs off a header spine, is
        -- generated once, right after placement, from the OUTFLOW PORTS
        -- count the pilot answers on the placement grid (see
        -- _manifoldPortCountRow and schematicElementPlacementConfigured's
        -- own MANIFOLD block, which calls _manifoldShapeAndTerminals(n) and
        -- resizes the element to whatever footprint that count needs) —
        -- the GENERATED shape is the whole design surface; hand-reshaping
        -- or ADD/MOVE/REMOVE PORTing it afterward would only fight that.
        -- With reshapable unset it keeps every OTHER element's own default
        -- editing instead: RELOCATE (drag) and ROTATE in 90-degree cardinal
        -- turns only (a reshapable item is the one exception that rotates
        -- to any free angle — see gdsGui_schematic_setReshapableKind). The
        -- element itself still draws from e.shapePoints regardless —
        -- drawing never checks reshapable, only the edit menu does — so the
        -- generated outline renders exactly the same either way.
        -- gridW/gridH below only size the brief placement-drag PREVIEW —
        -- before NAME/OUTFLOW PORTS is even asked, _pendingElementSizeFrac
        -- already needs some footprint to snap/collision-check against —
        -- not the final shape, which replaces both the instant it's known.
        { label = "MANIFOLD", abbrev = "MNFD", kind = "element", shapeType = "rect",
          gridW = 8, gridH = 3, componentType = "path", terminals = _MANIFOLD_TERMINALS },
        -- Non-user-operated, one-way flow — same role/geometry-derived
        -- conduction direction as ELECTRICAL's own DIODE above (see
        -- model/graph.lua's _resolveDirectionalEdges), just reusing that
        -- same vector symbol for a check valve rather than a dedicated
        -- fluid-power glyph (no art asset for one exists yet).
        { label = "CHECK VALVE", abbrev = "CVLV", kind = "element", shapeType = "diode",
          gridW = 2, gridH = 2, componentType = "directionalGate", terminals = _CHECK_VALVE_TERMINALS },
        -- A 3rd AUTO position (e.g. a PTU/priority valve) behaves exactly
        -- like SWITCH's own STBY above — not "CLOSED", so it reads as the
        -- inactive/open position for gate-blocking purposes, just a named
        -- 3rd detent rather than a special case.
        { label = "SHUTOFF VALVE", abbrev = "HSOV", kind = "control",
          presets = { {"CLOSED", "OPEN"}, {"CLOSED", "OPEN", "AUTO"} },
          spritePaths = _FLUID_VALVE_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _FLUID_VALVE_TERMINALS },
        -- componentType "source", not "sink" -- same role FUEL TANK plays
        -- one system over (model/graph.lua's own role-vocabulary comment
        -- already lists "a fuel/hydraulic tank" as a source example), and
        -- the only way to get its fluid-level animation/LEVEL-QUANTITY
        -- placement rows for free: both _holdsFluid (gates _tankRows AND
        -- model/fluid.lua's drain/fill simulation) and _drawElement's own
        -- wave-fill dispatch key off entity.componentType == "source" /
        -- entity.fillPercent, not off any RESERVOIR-specific check. A
        -- fixed vertical rect (3x5), NOT reshapable (deliberately no
        -- reshapable = true, unlike FUEL TANK) -- mirrors ACCUMULATOR's own
        -- fixed/no-terminals pattern just above rather than FUEL TANK's
        -- freeform-outline one; _shapePoly.drawLevel itself never needs
        -- e.shapePoints (falls back to the plain gridW/gridH rect when
        -- absent), so the wave animation and rounded corners both still
        -- apply with no reshape editing (no ADD PORT/MIRROR/free rotation)
        -- opted into.
        { label = "RESERVOIR", abbrev = "RSVR", kind = "element", shapeType = "rect",
          gridW = 3, gridH = 5, componentType = "source" },
        -- An actuator: pressurized fluid is used up here and never returns
        -- to the system -- same "the consuming end itself" role ENGINE plays
        -- for FUEL FLOW one system over, and RELIEF VALVE/SAFETY VALVE play
        -- for their own vent, componentType "sink" either way. One generic
        -- entry rather than a separate FLAP/GEAR/RUDDER ACTUATOR apiece --
        -- NAME on the placement grid is free text regardless (always has
        -- been, for every catalog item), so the pilot names this one
        -- whatever it actually is (GEAR, FLAPS, RUDDER, SPOILERS, ...) right
        -- there instead of picking from a handful of catalog rows that could
        -- never cover every airframe's own actuator list anyway.
        -- defaultProperties = {"PSI REQUIREMENT"} asks for this actuator's
        -- own minimum operating pressure right on that same grid, same
        -- free-text row ENGINE's own FUEL FLOW already is -- NOT yet wired
        -- into any pressure-threshold model (same deliberate scope limit
        -- RELIEF VALVE/SAFETY VALVE's own comments already explain for
        -- their systems); just the element and its own stated requirement
        -- for now, read back off entity.properties the same way any other
        -- custom property is. Placed with its rod in; _actuator.updateSprites
        -- runs it out while a source with any pressure reaches it.
        -- suggestedName = "USER#_ACT" (gdsGui_schematic_armElementPlacement's
        -- own optional override, see its own comment) pre-fills the
        -- placement grid's NAME with that literal text instead of the usual
        -- "ACT_1" auto-increment -- reading as a fill-in-the-blank template:
        -- the pilot overwrites "USER#" with whatever this one actually is
        -- (GEAR, FLAPS, RUDDER, ...), leaving "_ACT" in place, same as
        -- retyping the whole field has always worked too. abbrev stays
        -- "ACT" (same short-code convention every other item's own abbrev
        -- follows) purely for this one's own generated element id, since
        -- suggestedName now covers the NAME row entirely.
        { label = "ACTUATOR", abbrev = "ACT", kind = "element", shapeType = "rect",
          spritePath = _actuator.RETRACTED, terminals = _actuator.TERMINALS,
          defaultProperties = {"PSI REQUIREMENT"}, gridW = 5, gridH = 2, componentType = "sink",
          suggestedName = "USER#_ACT" },
    }},
    { system = "FUEL", pipeConnectors = "PIPE", items = {
        -- reshapable: its outline can be redrawn and it rotates to any angle
        -- on the canvas — see gdsGui_schematic_setReshapableKind. Its MAX
        -- CAPACITY, LEVEL and QUANTITY rows come from _tankRows, not
        -- defaultProperties, since LEVEL is a slider linked to QUANTITY.
        { label = "FUEL TANK", abbrev = "FTNK", kind = "element", shapeType = "rect",
          gridW = 3, gridH = 3, componentType = "source", reshapable = true },
        -- A tank's own vent: wired to it the same way ENGINE or any other
        -- sink is, so a FUEL TANK with one actually reaches a "sink" node in
        -- the graph and one without doesn't — a real, checkable fact about
        -- the wiring (model/graph.lua can walk it) rather than a flag
        -- bolted onto the tank. componentType "sink" (not "directionalGate"
        -- — a valve that'd otherwise read as one-way, but there's no
        -- "atmosphere" node on its other side to be directional BETWEEN):
        -- it's the vented end itself, same role ENGINE plays for FUEL FLOW.
        --
        -- Opens by itself on the pressure of the tanks and pumps reaching it,
        -- and takes fuel only while open (see _relief). A tank's own
        -- negative-pressure buildup is a separate, not-yet-built feature.
        { label = "RELIEF VALVE", abbrev = "RLFV", kind = "element", shapeType = "rect",
          spritePath = _relief.BODY, terminals = _relief.TERMINALS,
          gridW = 4, gridH = 4, componentType = "sink" },
        -- Boost pump: mirrors HYDRAULIC's own PUMP control above (and
        -- ELECTRICAL's GENERATOR) — a pilot-switchable source, not the
        -- always-present FUEL TANK itself.
        { label = "FUEL PUMP", abbrev = "FPMP", kind = "control", presets = { {"OFF", "ON"} },
          spritePaths = _FLUID_PUMP_SPRITE_PATHS, overlaySpritePath = _FLUID_PUMP_OVERLAY_SPRITE_PATH,
          gridSize = 2, componentType = "source", terminals = _FLUID_PUMP_TERMINALS },
        -- No defaultProperties — PRESSURE is sensed, not authored (same
        -- reasoning MANIFOLD's own comment, above in the HYDRAULIC catalog,
        -- gives). Same generated, NOT reshapable, relocate/cardinal-rotate-
        -- only design as HYDRAULIC's own MANIFOLD above — see that entry's
        -- own comment.
        { label = "FUEL MANIFOLD", abbrev = "FMFD", kind = "element", shapeType = "rect",
          gridW = 8, gridH = 3, componentType = "path", terminals = _MANIFOLD_TERMINALS },
        -- Same non-user-operated, one-way role as HYDRAULIC's own CHECK
        -- VALVE above (e.g. an anti-siphon or crossfeed check valve).
        { label = "CHECK VALVE", abbrev = "CKVL", kind = "element", shapeType = "diode",
          gridW = 2, gridH = 2, componentType = "directionalGate", terminals = _CHECK_VALVE_TERMINALS },
        -- A jet pump: no moving parts and nothing to switch, so an element. Fuel a
        -- pump drives into its motive port draws more in through its suction port,
        -- and both leave through its discharge (see model/fluid.lua). A one-way role
        -- like CHECK VALVE's, so its ports alone set the direction.
        { label = "EJECTOR", abbrev = "EJCT", kind = "element", shapeType = "diode",
          spritePath = _EJECTOR_SPRITE_PATH,
          gridW = 3, gridH = 3, componentType = "directionalGate",
          terminals = _EJECTOR_TERMINALS },
        { label = "FUEL SHUTOFF VALVE", abbrev = "FSOV", kind = "control",
          presets = { {"CLOSED", "OPEN"}, {"CLOSED", "OPEN", "AUTO"} },
          spritePaths = _FLUID_VALVE_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _FLUID_VALVE_TERMINALS },
        { label = "ENGINE", abbrev = "ENGN", kind = "element", shapeType = "rect",
          defaultProperties = {"FUEL FLOW"}, gridW = 3, gridH = 2, componentType = "sink" },
    }},
    { system = "PNEUMATICS", pipeConnectors = "DUCT", items = {
        -- The engine/APU's own bleed air supply — always "there" whenever
        -- the engine's running, same always-on-when-placed role as BATTERY/
        -- FUEL TANK above (this system has no separate switchable-source
        -- control; bleed is throttled downstream by BLEED VALVE instead).
        -- No defaultProperties — PRESSURE already comes from the placement
        -- grid's own source TYPE/VALUE row (same reasoning BATTERY's own
        -- comment, above in the ELECTRICAL catalog, gives for VOLTAGE).
        { label = "BLEED AIR SOURCE", abbrev = "BSRC", kind = "element", shapeType = "rect",
          spritePath = _bleedSource.BODY, terminals = _bleedSource.TERMINALS,
          gridW = 4, gridH = 4, componentType = "source" },
        -- No defaultProperties — PRESSURE is sensed, not authored (same
        -- reasoning MANIFOLD's own comment, above in the HYDRAULIC catalog,
        -- gives). Smaller single-tap sibling of MANIFOLD below — same
        -- generated, NOT reshapable, relocate/cardinal-rotate-only
        -- tube-split graphic (one trunk splitting into n outflow ducts off a
        -- header spine), just a smaller default footprint for a local
        -- branch tap rather than a full distribution header. Renamed from
        -- plain DUCT to make that manifold relationship explicit in the
        -- catalog rather than something pilots discover by placing it.
        { label = "DUCT MANIFOLD", abbrev = "BDMF", kind = "element", shapeType = "rect",
          gridW = 4, gridH = 2, componentType = "path" },
        -- Same generated tube-split graphic as DUCT MANIFOLD above
        -- (componentType "path" + shapeType "rect" + no sprite is the only
        -- signature schematicElementPlacementConfigured matches to build it
        -- — see its own comment) — just the larger default footprint, a
        -- full header spine vs. DUCT MANIFOLD's single tap.
        { label = "MANIFOLD", abbrev = "BMFD", kind = "element", shapeType = "rect",
          gridW = 8, gridH = 3, componentType = "path", terminals = _MANIFOLD_TERMINALS },
        -- Same non-user-operated, one-way role as the other systems' own
        -- CHECK VALVE above (e.g. an engine-to-engine isolation check
        -- valve preventing backflow).
        { label = "CHECK VALVE", abbrev = "BCVL", kind = "element", shapeType = "diode",
          gridW = 2, gridH = 2, componentType = "directionalGate", terminals = _CHECK_VALVE_TERMINALS },
        -- A jet pump, same role/physics as FUEL's own EJECTOR above (see its
        -- comment): no moving parts and nothing to switch, so an element;
        -- bleed air an engine/APU drives into its motive port draws more in
        -- through its suction port (e.g. a precooler/anti-ice ejector pulling
        -- ambient air), both leaving through its discharge (model/fluid.lua).
        -- A one-way role like CHECK VALVE's, so its ports alone set the
        -- direction. Shares FUEL's own sprite/terminals globals -- the
        -- symbol and port geometry are medium-agnostic (see those globals'
        -- own comment).
        { label = "EJECTOR", abbrev = "BEJC", kind = "element", shapeType = "diode",
          spritePath = _EJECTOR_SPRITE_PATH,
          gridW = 3, gridH = 3, componentType = "directionalGate",
          terminals = _EJECTOR_TERMINALS },
        -- The pilot-operated shutoff itself, same single-item pattern as
        -- ELECTRICAL's own SWITCH (the valve body IS the control; there's
        -- no separate static "valve element" + "switch control" pair).
        { label = "BLEED VALVE", abbrev = "BVLV", kind = "control", presets = { {"CLOSED", "OPEN"} },
          spritePaths = _FLUID_VALVE_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _FLUID_VALVE_TERMINALS },
        -- TODO.md §4's catalog sweep: this system had no "sink"-tagged item
        -- at all (see _openFundamentalsMenu's own comment, which already
        -- flagged this as "deliberately blank for now, not a bug" rather
        -- than an oversight) -- the one gap HYDRAULIC ACTUATOR's own
        -- "generic sink, user-named" treatment hadn't reached yet. Same
        -- reasoning as that one: the real consuming end here (an
        -- anti-ice valve, a pack/pressurization supply point, an APU
        -- starter duct, ...) varies per airframe and per system-canvas --
        -- this system models only the supply side, so whatever actually
        -- uses the air is this one generic, freely-renamed entry rather
        -- than a separate catalog row per use. suggestedName = "USER#_OUT"
        -- is the same fill-in-the-blank template as ACTUATOR's own
        -- "USER#_ACT" -- overwrite "USER#" with whatever this one
        -- actually is, leaving "_OUT" in place.
        { label = "BLEED AIR OUTLET", abbrev = "BOUT", kind = "element", shapeType = "rect",
          spritePath = _airOutlet.BLEED_BODY, terminals = _airOutlet.BLEED_TERMINALS,
          gridW = 4, gridH = 3, componentType = "sink", suggestedName = "USER#_OUT" },
    }},
    { system = "PRESSURIZATION", pipeConnectors = "DUCT", items = {
        -- The cabin's own pressurization air supply -- bled off the
        -- engines/APU, the same physical air PNEUMATICS' own BLEED AIR
        -- SOURCE represents one system over, just given its own element
        -- here since a PRESSURIZATION system models the cabin side of
        -- that air, not the duct run feeding it from the engine (that's
        -- PNEUMATICS' own job). Always "there" whenever placed, same
        -- always-on-when-placed role BLEED AIR SOURCE/BATTERY/FUEL TANK
        -- play in their own systems -- this system has no separate
        -- switchable source control. No defaultProperties -- PRESSURE
        -- already comes from the placement grid's own source TYPE/VALUE
        -- row (same reasoning BATTERY's own comment, above in the
        -- ELECTRICAL catalog, gives for VOLTAGE).
        { label = "BLEED AIR SOURCE", abbrev = "PSRC", kind = "element", shapeType = "rect",
          spritePath = _bleedSource.BODY, terminals = _bleedSource.TERMINALS,
          gridW = 4, gridH = 4, componentType = "source" },
        -- The cabin's own automatic positive-pressure relief valve --
        -- vents excess cabin pressure on its own if OUTFLOW VALVE (and
        -- CONTROLLER/MODE SWITCH behind it) ever let differential
        -- pressure climb too high, same "just the vented end itself" role
        -- FUEL's own RELIEF VALVE plays one system over (see that entry's
        -- own comment) -- componentType "sink", not "gate": it isn't
        -- pilot-operated, so there's no switch position to give it. NOT
        -- wired into any pressure-threshold model yet, same deliberate
        -- scope limit FUEL's RELIEF VALVE comment already explains --
        -- this is just the element.
        { label = "SAFETY VALVE", abbrev = "SFVL", kind = "element", shapeType = "rect",
          spritePath = _safetyValve.BODY, gridW = 2, gridH = 2, componentType = "sink" },
        -- Converted from a static element to a control (like ELECTRICAL's
        -- own SWITCH) — a real outflow valve IS pilot-operable in MANUAL
        -- mode, not a fixed symbol. componentType = "gate": open lets
        -- cabin air escape, closed holds pressure, same role SHUTOFF
        -- VALVE/BLEED VALVE play in their own systems.
        { label = "OUTFLOW VALVE", abbrev = "OFVL", kind = "control", presets = { {"CLOSED", "OPEN"} },
          spritePaths = _FLUID_VALVE_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _FLUID_VALVE_TERMINALS },
        -- Same generated, NOT reshapable, relocate/cardinal-rotate-only
        -- design as HYDRAULIC's own MANIFOLD above (see that entry's own
        -- comment) — this system's first "path" element, splitting one
        -- duct into several (e.g. feeding more than one OUTFLOW VALVE off
        -- a single cabin pressure line).
        { label = "MANIFOLD", abbrev = "PMFD", kind = "element", shapeType = "rect",
          gridW = 8, gridH = 3, componentType = "path", terminals = _MANIFOLD_TERMINALS },
        -- Deliberately untagged: an avionics logic box, not a flow node —
        -- nothing current/fluid/air passes THROUGH a controller the way it
        -- does through every componentType above, so no source/path/gate/
        -- sink role fits it (see this system's own header comment).
        { label = "CONTROLLER", abbrev = "CTLR", kind = "element", shapeType = "rect",
          spritePath = _CONTROLLER_SPRITE_PATH, gridW = 4, gridH = 3 },
        -- At AUTO the CONTROLLER works the OUTFLOW VALVE (see _cabin).
        -- Deliberately untagged: AUTO/MANUAL is a mode selector (which
        -- logic drives OUTFLOW VALVE), not a connected/disconnected flow
        -- state — so it has a toggle of its own instead of the shared
        -- open/closed art (see _SWITCH_SPRITE_PATHS' own comment).
        { label = "MODE SWITCH", abbrev = "MSWT", kind = "control", presets = { {"AUTO", "MANUAL"} },
          spritePaths = _MODE_SWITCH_SPRITE_PATHS, gridSize = 4 },
    }},
    -- Agent discharge into an engine nacelle/APU compartment is physically
    -- the same gas-under-pressure topology OXYGEN's own crew supply is (a
    -- DUCT system — see that system's own header comment) -- a bottle, its
    -- distribution tubing, and the nozzle that actually releases the agent.
    -- Detection/warning/test are a separate concern layered on top, same
    -- deliberately-untagged "logic box, not a flow node" treatment
    -- PRESSURIZATION's own CONTROLLER/MODE SWITCH already use (see either
    -- entry's own comment) -- nothing current/fluid/air passes through a
    -- detector, warning light, or test switch the way it does through a
    -- bottle, manifold, or nozzle.
    { system = "FIRE PROTECTION", pipeConnectors = "DUCT", connectorName = "EXTINGUISHER DUCT", loopName = _fireDetector.LOOP, items = {
        -- The extinguishing-agent cylinder itself -- always "there" whenever
        -- placed, same always-on-when-placed role OXYGEN TANK/BLEED AIR
        -- SOURCE play in their own systems. No defaultProperties -- PRESSURE
        -- already comes from the placement grid's own source TYPE/VALUE row
        -- (same reasoning BATTERY's own comment, above in the ELECTRICAL
        -- catalog, gives for VOLTAGE).
        { label = "FIRE BOTTLE", abbrev = "FPBT", kind = "element", shapeType = "rect",
          spritePath = _fireBottle.BODY, terminals = _fireBottle.TERMINALS,
          gridW = 4, gridH = 4, componentType = "source" },
        -- The squib-operated discharge valve itself, same single-item
        -- pattern as every other system's own SHUTOFF VALVE/BLEED VALVE --
        -- ARMED/FIRED in place of CLOSED/OPEN since this valve is a one-shot
        -- pyrotechnic fire, not a reusable on/off position, but it still
        -- gates flow the identical way: closed (ARMED, agent held in the
        -- bottle) until switched (FIRED, agent released downstream).
        { label = "DISCHARGE VALVE", abbrev = "FPDV", kind = "control",
          presets = { {"ARMED", "FIRED"} },
          spritePaths = _FLUID_VALVE_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _FLUID_VALVE_TERMINALS },
        -- Same generated, NOT reshapable, relocate/cardinal-rotate-only
        -- design as every other system's own MANIFOLD above (see
        -- HYDRAULIC's own entry for the full comment) -- one trunk duct
        -- splitting into n outflow lines off a header spine (e.g. one
        -- bottle feeding both engine nacelles).
        { label = "MANIFOLD", abbrev = "FPMF", kind = "element", shapeType = "rect",
          gridW = 8, gridH = 3, componentType = "path", terminals = _MANIFOLD_TERMINALS },
        -- Non-user-operated, one-way flow -- same role/geometry-derived
        -- conduction direction as every other system's own CHECK VALVE above
        -- (see HYDRAULIC's own entry for the full comment), e.g. isolating a
        -- two-bottle cross-feed manifold so firing one bottle can't also
        -- vent back out through the other's own discharge line.
        { label = "CHECK VALVE", abbrev = "FPCV", kind = "element", shapeType = "diode",
          gridW = 2, gridH = 2, componentType = "directionalGate", terminals = _CHECK_VALVE_TERMINALS },
        -- The actual release point into the protected zone (engine nacelle,
        -- APU compartment, cargo bay, ...), whatever it actually is. One
        -- generic entry rather than a separate catalog row per zone, same
        -- reasoning HYDRAULIC's own ACTUATOR entry gives: NAME is free text
        -- regardless, so the pilot names this one ENG1/ENG2/APU/etc. right
        -- there. suggestedName = "USER#_NOZ" is the same fill-in-the-blank
        -- template BLEED AIR OUTLET's own "USER#_OUT" is (see
        -- gdsGui_schematic_armElementPlacement's own comment) -- overwrite
        -- "USER#" with whatever this one actually is, leaving "_NOZ" in
        -- place. No defaultProperties, same as BLEED AIR OUTLET.
        { label = "DISCHARGE NOZZLE", abbrev = "FPNZ", kind = "element", shapeType = "rect",
          spritePath = _dischargeNozzle.BODY, terminals = _dischargeNozzle.TERMINALS,
          gridW = 4, gridH = 4, componentType = "sink", suggestedName = "USER#_NOZ" },
        -- The bottle's own thermal-relief blowout disc -- vents on its own
        -- if the bottle overheats, same "just the vented end itself" role
        -- FUEL's own RELIEF VALVE and PRESSURIZATION's own SAFETY VALVE play
        -- (see either entry's own comment) -- componentType "sink", not
        -- "gate": it isn't pilot-operated, so there's no switch position to
        -- give it; its pop-up's OVERHEAT button blows it (see _thermalDisc).
        { label = "THERMAL DISCHARGE INDICATOR", abbrev = "FPTD", kind = "element", shapeType = "rect",
          spritePath = _thermalDisc.BODY, terminals = _thermalDisc.TERMINALS,
          gridW = 4, gridH = 4, componentType = "sink" },
        -- The bottle's charge, same live readout as OXYGEN's own PRESSURE GAUGE.
        { label = "PRESSURE GAUGE", abbrev = "FPGA", kind = "element", shapeType = "rect",
          spritePath = _pressureGauge.BODY, gridW = 4, gridH = 3, componentType = "sink" },
        -- Deliberately untagged: a heat/smoke sensing loop, not a flow node
        -- -- nothing current/fluid/air passes THROUGH a detector the way it
        -- does through a bottle, manifold, or nozzle, same reasoning
        -- PRESSURIZATION's own CONTROLLER gives (see that entry's own
        -- comment). defaultProperties = {"ZONE"} notes which protected zone
        -- this particular loop covers (ENG1/ENG2/APU/...), same free-text
        -- row CONTROLLER's own CABIN ALT/RATE are. Its pop-up's FIRE button
        -- sets it off (see _fireDetector).
        { label = "FIRE DETECTOR", abbrev = "FPDT", kind = "element", shapeType = "rect",
          spritePath = _fireDetector.BODY, terminals = _fireDetector.TERMINALS, defaultProperties = {"ZONE"}, gridW = 4, gridH = 4 },
        -- Deliberately untagged: an indicator lamp, not a flow node. An element,
        -- not a control: its linked detectors light it (see _fireLight), so it
        -- has no position to set, or to be part of a snapshot's combination.
        { label = "FIRE WARNING LIGHT", abbrev = "FPWL", kind = "element", shapeType = "rect",
          spritePath = _fireLight.BODY, gridW = 4, gridH = 4 },
        -- Deliberately untagged, same reasoning FIRE WARNING LIGHT just
        -- above gives -- a system self-test button, not a flow node.
        { label = "TEST SWITCH", abbrev = "FPTS", kind = "control", presets = { {"OFF", "TEST"} },
          spritePaths = _fireLight.SWITCH, gridSize = 4 },
    }},
    -- The engine's own oil circuit -- a liquid PIPE system like HYDRAULIC/
    -- FUEL (OIL TANK -> OIL PUMP -> OIL FILTER/OIL COOLER -> OIL MANIFOLD ->
    -- ENGINE), carrying oil instead of hydraulic fluid/fuel (model/media/
    -- powerplant.lua -- its own darker amber-brown and the slowest, longest-
    -- dashed flow of the three liquid media, reading as the most viscous).
    -- Plus a handful of start/ignition controls layered on top (STARTER/
    -- IGNITION below) -- same "logic box, not a flow node" treatment
    -- PRESSURIZATION's CONTROLLER/MODE SWITCH and FIRE PROTECTION's
    -- detector/warning light/test switch already established: nothing
    -- current/fluid passes THROUGH a start sequence, so forcing a source/
    -- path/gate/sink role onto either would be wrong, not merely incomplete.
    { system = "POWERPLANT", pipeConnectors = "PIPE", items = {
        -- Same reshapable, wave-filled always-there source as FUEL TANK
        -- above (see that entry's own comment) -- its own LEVEL/QUANTITY
        -- rows come from _tankRows, not defaultProperties, for the same
        -- reason FUEL TANK's own comment gives.
        { label = "OIL TANK", abbrev = "PPTK", kind = "element", shapeType = "rect",
          gridW = 3, gridH = 3, componentType = "source", reshapable = true },
        -- Engine-driven oil pump: mirrors FUEL PUMP/HYDRAULIC's own PUMP
        -- exactly (same case/impeller art, same spinning-overlay-means-
        -- running affordance) -- a pilot-switchable source, not the always-
        -- present OIL TANK itself. No defaultProperties -- PRESSURE already
        -- comes from the placement grid's own source TYPE/VALUE row (same
        -- reasoning BATTERY's own comment, above in the ELECTRICAL catalog,
        -- gives for VOLTAGE).
        { label = "OIL PUMP", abbrev = "PPPM", kind = "control", presets = { {"OFF", "ON"} },
          spritePaths = _FLUID_PUMP_SPRITE_PATHS, overlaySpritePath = _FLUID_PUMP_OVERLAY_SPRITE_PATH,
          gridSize = 2, componentType = "source", terminals = _FLUID_PUMP_TERMINALS },
        -- New catalog concept (no other system has one yet): a static
        -- in-line strainer, not user-operated and nothing to switch, so an
        -- element rather than a control -- same "just carries whatever
        -- reaches it" componentType "path" DUCT/MANIFOLD use, per model/
        -- graph.lua's own node-role comment. No sprite of its own yet
        -- (shapeType "rect" is a plain placeholder, same bare-geometry
        -- treatment DUCT/BUS already get) -- a dedicated filter-element
        -- symbol can replace this once real art exists.
        { label = "OIL FILTER", abbrev = "PPFL", kind = "element", shapeType = "rect",
          gridW = 3, gridH = 2, componentType = "path" },
        -- Same new-concept, non-user-operated "path" treatment as OIL
        -- FILTER just above -- a heat exchanger cooling oil before it
        -- returns to OIL TANK/ENGINE, not a switchable item. Placeholder
        -- rect geometry for the same reason OIL FILTER's own comment gives.
        { label = "OIL COOLER", abbrev = "PPCL", kind = "element", shapeType = "rect",
          gridW = 3, gridH = 2, componentType = "path" },
        -- Same generated, NOT reshapable, relocate/cardinal-rotate-only
        -- design as every other system's own MANIFOLD above (see
        -- HYDRAULIC's own entry for the full comment) -- one trunk pipe
        -- splitting into n outflow lines off a header spine (e.g. feeding
        -- more than one engine's own oil galleries off a single supply).
        { label = "OIL MANIFOLD", abbrev = "PPMF", kind = "element", shapeType = "rect",
          gridW = 8, gridH = 3, componentType = "path", terminals = _MANIFOLD_TERMINALS },
        -- Non-user-operated, one-way flow -- same role/geometry-derived
        -- conduction direction as every other system's own CHECK VALVE above
        -- (see HYDRAULIC's own entry for the full comment), e.g. preventing
        -- oil from draining back through OIL PUMP once it's shut down.
        { label = "CHECK VALVE", abbrev = "PPCV", kind = "element", shapeType = "diode",
          gridW = 2, gridH = 2, componentType = "directionalGate", terminals = _CHECK_VALVE_TERMINALS },
        -- The pilot-operated shutoff itself, same single-item pattern as
        -- HYDRAULIC/FUEL/PNEUMATICS' own SHUTOFF VALVE/FUEL SHUTOFF VALVE/
        -- BLEED VALVE.
        { label = "OIL SHUTOFF VALVE", abbrev = "PPSO", kind = "control",
          presets = { {"CLOSED", "OPEN"} },
          spritePaths = _FLUID_VALVE_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _FLUID_VALVE_TERMINALS },
        -- The consuming end itself -- oil is used up lubricating/cooling the
        -- engine's own bearings and galleries and never returns to this
        -- circuit the same way, same "consuming end" role FUEL's own ENGINE
        -- plays one system over, componentType "sink" either way. shapeType
        -- "rect" reuses FUEL's own ENGINE look rather than inventing new art.
        -- defaultProperties = {"OIL PRESSURE REQUIREMENT"} asks for this
        -- engine's own minimum operating oil pressure right on the placement
        -- grid, same free-text row ACTUATOR's own "PSI REQUIREMENT" already
        -- is -- NOT yet wired into any pressure-threshold model, same
        -- deliberate scope limit RELIEF VALVE/SAFETY VALVE's own comments
        -- already explain for their own systems.
        { label = "ENGINE", abbrev = "PPEN", kind = "element", shapeType = "rect",
          defaultProperties = {"OIL PRESSURE REQUIREMENT"}, gridW = 3, gridH = 2, componentType = "sink" },
        -- Deliberately untagged, same reasoning this system's own header
        -- comment gives -- the engine-start sequence itself, not a flow
        -- node: nothing current/fluid passes THROUGH a starter motor's own
        -- ON/OFF the way it does through a pump or valve. No spritePaths/
        -- terminals of its own, so it falls back to this library's plain
        -- default control look, same as PRESSURIZATION's own MODE SWITCH.
        { label = "STARTER", abbrev = "PPST", kind = "control", presets = { {"OFF", "ON"} }, gridSize = 2 },
        -- Deliberately untagged, same reasoning STARTER just above gives --
        -- the ignition system's own ON/OFF, not a flow node.
        { label = "IGNITION", abbrev = "PPIG", kind = "control", presets = { {"OFF", "ON"} }, gridSize = 2 },
    }},
    -- Wing/engine anti-ice bleed-air ducting -- a gas DUCT system like
    -- PNEUMATICS/PRESSURIZATION/OXYGEN/FIRE PROTECTION (model/media/
    -- iceRainProtection.lua -- its own pale icy blue-white, between
    -- PNEUMATICS' own energetic sweep and PRESSURIZATION's slower trickle).
    -- Plus a handful of electric-heat controls layered on top (PITOT HEAT/
    -- WINDSHIELD HEAT/ICE DETECTOR/ICE WARNING LIGHT below) -- same
    -- "logic box, not a flow node" treatment PRESSURIZATION's CONTROLLER/
    -- MODE SWITCH and FIRE PROTECTION's detector/warning light already
    -- established: a heated pitot tube or windshield panel is a separate
    -- electrically-heated element, not something bleed air passes THROUGH,
    -- so forcing a source/path/gate/sink role onto any of them would be
    -- wrong, not merely incomplete.
    { system = "ICE AND RAIN PROTECTION", pipeConnectors = "DUCT", items = {
        -- The wing's own anti-ice shutoff, same single-item pattern as
        -- every other system's own SHUTOFF VALVE/BLEED VALVE.
        { label = "ANTI-ICE VALVE", abbrev = "IRAV", kind = "control",
          presets = { {"CLOSED", "OPEN"} },
          spritePaths = _FLUID_VALVE_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _FLUID_VALVE_TERMINALS },
        -- A second, separate shutoff for the engine cowl/inlet's own
        -- anti-ice tap -- real airframes gate wing and engine anti-ice
        -- independently (an engine can run cowl anti-ice through an icing
        -- encounter with the wings left off, and vice versa), so this is
        -- its own control rather than ANTI-ICE VALVE doing double duty.
        { label = "ENGINE ANTI-ICE VALVE", abbrev = "IREV", kind = "control",
          presets = { {"CLOSED", "OPEN"} },
          spritePaths = _FLUID_VALVE_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _FLUID_VALVE_TERMINALS },
        -- No defaultProperties — PRESSURE is sensed, not authored (same
        -- reasoning MANIFOLD's own comment, above in the HYDRAULIC catalog,
        -- gives). Smaller single-tap sibling of MANIFOLD below — same
        -- generated, NOT reshapable, relocate/cardinal-rotate-only
        -- tube-split graphic as every other system's own MANIFOLD (see
        -- HYDRAULIC's own entry for the full comment), just a smaller
        -- default footprint for a local branch tap (e.g. feeding one wing
        -- leading edge off a single bleed line) rather than a full header
        -- spine feeding both.
        { label = "DUCT MANIFOLD", abbrev = "IRDM", kind = "element", shapeType = "rect",
          gridW = 4, gridH = 2, componentType = "path" },
        -- Same generated tube-split graphic as DUCT MANIFOLD above, just the
        -- larger default footprint — a full header spine feeding both wing
        -- leading edges off a single bleed tap, vs. DUCT MANIFOLD's single
        -- tap.
        { label = "MANIFOLD", abbrev = "IRMF", kind = "element", shapeType = "rect",
          gridW = 8, gridH = 3, componentType = "path", terminals = _MANIFOLD_TERMINALS },
        -- Non-user-operated, one-way flow -- same role/geometry-derived
        -- conduction direction as every other system's own CHECK VALVE above
        -- (see HYDRAULIC's own entry for the full comment), e.g. isolating
        -- the wing anti-ice manifold from the engine anti-ice tap so one
        -- valve closing can't pull bleed air backward through the other.
        { label = "CHECK VALVE", abbrev = "IRCV", kind = "element", shapeType = "diode",
          gridW = 2, gridH = 2, componentType = "directionalGate", terminals = _CHECK_VALVE_TERMINALS },
        -- The consuming end — a wing leading edge, tail, or engine inlet's
        -- own anti-ice piccolo tube, whatever it actually is. One generic
        -- entry rather than a separate catalog row per location, same
        -- reasoning BLEED AIR OUTLET's own comment gives.
        -- suggestedName = "USER#_OUT" is the identical fill-in-the-blank
        -- template that one already uses.
        { label = "ANTI-ICE OUTLET", abbrev = "IROU", kind = "element", shapeType = "circle",
          gridW = 2, gridH = 2, componentType = "sink", suggestedName = "USER#_OUT" },
        -- Deliberately untagged, same reasoning this system's own header
        -- comment gives -- an ice-sensing probe, not a flow node: nothing
        -- bleed air passes THROUGH a detector the way it does through a
        -- valve, duct, or manifold, same reasoning FIRE DETECTOR's own
        -- comment gives one system over. defaultProperties = {"ZONE"} notes
        -- which surface this particular probe covers (WING/TAIL/ENGINE/...),
        -- same free-text row FIRE DETECTOR's own ZONE already is.
        { label = "ICE DETECTOR", abbrev = "IRID", kind = "element", shapeType = "rect",
          defaultProperties = {"ZONE"}, gridW = 3, gridH = 2 },
        -- Deliberately untagged, same reasoning ICE DETECTOR just above
        -- gives -- an electrically-heated pitot tube, not a bleed-air flow
        -- node: current, not duct air, is what actually heats this one. No
        -- spritePaths/terminals of its own, so it falls back to this
        -- library's plain default control look, same as PRESSURIZATION's
        -- own MODE SWITCH.
        { label = "PITOT HEAT", abbrev = "IRPH", kind = "control", presets = { {"OFF", "ON"} }, gridSize = 2 },
        -- Same electrically-heated, deliberately untagged treatment PITOT
        -- HEAT just above gives -- a heated windshield panel, not a
        -- bleed-air flow node.
        { label = "WINDSHIELD HEAT", abbrev = "IRWH", kind = "control", presets = { {"OFF", "ON"} }, gridSize = 2 },
        -- Deliberately untagged, same reasoning FIRE WARNING LIGHT's own
        -- comment gives one system over -- an indicator lamp, not a
        -- connected/disconnected flow state, lit by ICE DETECTOR sensing
        -- ice, not by anything passing through it.
        { label = "ICE WARNING LIGHT", abbrev = "IRWL", kind = "control", presets = { {"OFF", "ON"} }, gridSize = 2 },
    }},
    -- The yoke-to-surface command chain -- a plain WIRE network like
    -- ELECTRICAL (no pipeConnectors below), not a PIPE/DUCT carrying a
    -- fluid/gas: a control column's own input, a cable run, and a servo's
    -- own output are all the same "FORCE" magnitude (model/media/
    -- flightControls.lua), not a voltage or a pressure. source = a pilot's
    -- own manual input or an autopilot/trim's own powered one, path = the
    -- cable/linkage run between them, gate = a lock/disconnect, sink = the
    -- surface actually being driven -- the same source/path/gate/sink
    -- vocabulary every other system already uses, just read as mechanical
    -- linkage instead of current/fluid/air.
    { system = "FLIGHT CONTROLS", items = {
        -- The pilot's own primary input -- always "there" whenever placed,
        -- same always-on-when-placed role BATTERY/FUEL TANK play in their
        -- own systems (this system has no separate switchable-source
        -- control for manual input; the column itself IS the source). No
        -- defaultProperties — FORCE already comes from the placement grid's
        -- own source TYPE/VALUE row (same reasoning BATTERY's own comment,
        -- above in the ELECTRICAL catalog, gives for VOLTAGE).
        { label = "CONTROL COLUMN", abbrev = "FCCC", kind = "element", shapeType = "rect",
          gridW = 2, gridH = 3, componentType = "source" },
        -- An alternate, pilot-switchable input: mirrors GENERATOR/PUMP's own
        -- split from BATTERY/ACCUMULATOR exactly -- CONTROL COLUMN above is
        -- the always-present manual source, this is the powered one that
        -- can be engaged/disengaged on top of it.
        { label = "AUTOPILOT SERVO", abbrev = "FCAP", kind = "control", presets = { {"OFF", "ON"} },
          gridSize = 2, componentType = "source" },
        -- Same powered, switchable source role AUTOPILOT SERVO just above
        -- plays, its own separate control since a real airframe engages
        -- trim and autopilot independently (trim can run with the autopilot
        -- off, and vice versa).
        { label = "TRIM ACTUATOR", abbrev = "FCTA", kind = "control", presets = { {"OFF", "ON"} },
          gridSize = 2, componentType = "source" },
        -- No defaultProperties — FORCE is sensed, not authored (same
        -- reasoning MANIFOLD's own comment, above in the HYDRAULIC catalog,
        -- gives). The cable/pushrod/linkage run itself -- same plain
        -- through-node role BUS plays one system over.
        { label = "CABLE RUN", abbrev = "FCCR", kind = "element", shapeType = "rect",
          gridW = 4, gridH = 2, componentType = "path" },
        -- Ground gust lock -- same single-item pattern as every other
        -- system's own SHUTOFF VALVE/SWITCH: the lock itself IS the
        -- control, CLOSED meaning locked (surfaces held, command chain
        -- open) same as every other gate's own CLOSED/OPEN convention.
        { label = "CONTROL LOCK", abbrev = "FCCL", kind = "control", presets = { {"CLOSED", "OPEN"} },
          spritePaths = _SWITCH_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _SWITCH_TERMINALS },
        -- The pilot's own manual override -- disengages AUTOPILOT SERVO/
        -- TRIM ACTUATOR from the command chain, same CLOSED/OPEN gate role
        -- CONTROL LOCK plays just above, just downstream of the powered
        -- sources instead of upstream of the whole chain.
        { label = "DISCONNECT SWITCH", abbrev = "FCDS", kind = "control", presets = { {"CLOSED", "OPEN"} },
          spritePaths = _SWITCH_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _SWITCH_TERMINALS },
        -- Deliberately untagged: an artificial-feel computer, not a flow
        -- node -- same "logic box" reasoning PRESSURIZATION's own
        -- CONTROLLER gives one system over (nothing current/fluid/force
        -- passes THROUGH a feel computer the way it does through a column,
        -- cable run, or servo; it only shapes how much force the pilot
        -- feels back). defaultProperties = {"GAIN"} is the same free-text
        -- row CONTROLLER's own CABIN ALT/RATE are.
        { label = "FEEL COMPUTER", abbrev = "FCFC", kind = "element", shapeType = "rect",
          defaultProperties = {"GAIN"}, gridW = 4, gridH = 3 },
        -- Deliberately untagged, same reasoning FIRE WARNING LIGHT's own
        -- comment gives one system over -- an indicator/stick-shaker, not a
        -- connected/disconnected flow state.
        { label = "STALL WARNING", abbrev = "FCSW", kind = "control", presets = { {"OFF", "ON"} }, gridSize = 2 },
        -- The consuming end — an aileron, elevator, rudder, flap, or
        -- spoiler, whatever it actually is. One generic entry rather than a
        -- separate catalog row per surface, same reasoning HYDRAULIC's own
        -- ACTUATOR entry gives: NAME is free text regardless, so the pilot
        -- names this one whatever it actually is right there.
        -- suggestedName = "USER#_SURF" is the same fill-in-the-blank
        -- template HYDRAULIC's own ACTUATOR ("USER#_ACT") already is.
        { label = "CONTROL SURFACE", abbrev = "FCSF", kind = "element", shapeType = "circle",
          gridW = 2, gridH = 2, componentType = "sink", suggestedName = "USER#_SURF" },
    }},
    -- The pack/distribution side of cabin conditioning -- a gas DUCT system
    -- like PNEUMATICS/PRESSURIZATION/ICE AND RAIN PROTECTION (model/media/
    -- airConditioning.lua -- its own teal/cyan, PNEUMATICS' own bleed air
    -- downstream of this, cooled/conditioned before it ever reaches the
    -- cabin). Plus CABIN TEMP CONTROLLER, deliberately untagged on top --
    -- same "logic box, not a flow node" treatment PRESSURIZATION's own
    -- CONTROLLER already established: nothing conditioned air passes
    -- THROUGH a zone-temperature controller the way it does through a
    -- valve, pack, or manifold -- it only decides how much trim air to
    -- call for.
    { system = "AIR CONDITIONING", pipeConnectors = "DUCT", items = {
        -- The pack's own bleed-air inlet shutoff, same single-item pattern
        -- as every other system's own SHUTOFF VALVE/BLEED VALVE/ANTI-ICE
        -- VALVE.
        { label = "PACK VALVE", abbrev = "ACPV", kind = "control",
          presets = { {"CLOSED", "OPEN"} },
          spritePaths = _FLUID_VALVE_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _FLUID_VALVE_TERMINALS },
        -- The air cycle machine itself -- non-user-operated and nothing to
        -- switch (PACK VALVE above already gates whether bleed air reaches
        -- it at all), so an element rather than a control, same "just
        -- carries/conditions whatever reaches it" componentType "path"
        -- DUCT/MANIFOLD use. Placeholder rect geometry, same bare-geometry
        -- treatment DUCT/BUS already get, until real art exists.
        { label = "PACK", abbrev = "ACPK", kind = "element", shapeType = "rect",
          gridW = 4, gridH = 3, componentType = "path" },
        -- Same new-concept, non-user-operated "path" treatment PACK just
        -- above gives -- a ram-air-cooled heat exchanger, not a switchable
        -- item.
        { label = "HEAT EXCHANGER", abbrev = "ACHX", kind = "element", shapeType = "rect",
          gridW = 3, gridH = 2, componentType = "path" },
        -- Same new-concept "path" treatment HEAT EXCHANGER gives -- strips
        -- condensed moisture out of the cooled air before it ever reaches
        -- MIX MANIFOLD.
        { label = "WATER SEPARATOR", abbrev = "ACWS", kind = "element", shapeType = "rect",
          gridW = 3, gridH = 2, componentType = "path" },
        -- Modulates hot bleed air mixed back into the cooled pack air for
        -- temperature trim -- same CLOSED/OPEN gate pattern PACK VALVE
        -- above (and every other system's own SHUTOFF VALVE) uses.
        { label = "TRIM AIR VALVE", abbrev = "ACTV", kind = "control",
          presets = { {"CLOSED", "OPEN"} },
          spritePaths = _FLUID_VALVE_SPRITE_PATHS, gridSize = 2, componentType = "gate", terminals = _FLUID_VALVE_TERMINALS },
        -- Same generated, NOT reshapable, relocate/cardinal-rotate-only
        -- design as every other system's own MANIFOLD above (see
        -- HYDRAULIC's own entry for the full comment) -- one trunk duct
        -- splitting into n outflow lines off a header spine, just named for
        -- what it actually does here: combining TRIM AIR VALVE's hot bleed
        -- with WATER SEPARATOR's cooled, dried pack air before distribution.
        { label = "MIX MANIFOLD", abbrev = "ACMM", kind = "element", shapeType = "rect",
          gridW = 8, gridH = 3, componentType = "path", terminals = _MANIFOLD_TERMINALS },
        -- Non-user-operated, one-way flow -- same role/geometry-derived
        -- conduction direction as every other system's own CHECK VALVE above
        -- (see HYDRAULIC's own entry for the full comment), e.g. isolating
        -- one pack's own discharge so the other pack can't push conditioned
        -- air backward through it.
        { label = "CHECK VALVE", abbrev = "ACCV", kind = "element", shapeType = "diode",
          gridW = 2, gridH = 2, componentType = "directionalGate", terminals = _CHECK_VALVE_TERMINALS },
        -- An alternate, pilot-switchable source feeding MIX MANIFOLD --
        -- mirrors GENERATOR/PUMP's own split from BATTERY/ACCUMULATOR
        -- exactly: pulls cabin air back into the mix on top of whatever
        -- PACK/HEAT EXCHANGER/WATER SEPARATOR are already supplying.
        { label = "RECIRCULATION FAN", abbrev = "ACRF", kind = "control", presets = { {"OFF", "ON"} },
          gridSize = 2, componentType = "source" },
        -- Deliberately untagged, same reasoning this system's own header
        -- comment gives -- a zone-temperature logic box, not a flow node.
        -- defaultProperties = {"ZONE TEMP"} is the same free-text row
        -- PRESSURIZATION's own CONTROLLER CABIN ALT/RATE already is.
        { label = "CABIN TEMP CONTROLLER", abbrev = "ACTC", kind = "element", shapeType = "rect",
          defaultProperties = {"ZONE TEMP"}, gridW = 4, gridH = 3 },
        -- The consuming end — a cabin zone's own distribution vent,
        -- whatever it actually is. One generic entry rather than a
        -- separate catalog row per zone, same reasoning BLEED AIR OUTLET/
        -- ANTI-ICE OUTLET's own comments give. suggestedName = "USER#_OUT"
        -- is the identical fill-in-the-blank template those already use.
        { label = "AIR OUTLET", abbrev = "ACOU", kind = "element", shapeType = "rect",
          spritePath = _airOutlet.BODY, terminals = _airOutlet.TERMINALS,
          gridW = 3, gridH = 3, componentType = "sink", suggestedName = "USER#_OUT" },
    }},
}

-- Every system is locked to exactly one of these types for its whole
-- lifetime, and an aircraft has at most one system per type — the systems
-- gallery shows a tile for every catalog type whether or not it's been
-- created yet (see _systemGalleryItems) — SCHEMATIC_CATALOG is the single
-- source of truth for which types exist and what each one's ADD ELEMENT/
-- CONTROL catalog offers.
-- A pump saved before pumps had ports: the generator-artwork source control
-- in a piped liquid system. _convertLegacySchematicSystem gives it ports on
-- load; its wires then settle onto the nearer port (see gdsGui_schematic_addWire).
function _isUnportedFluidPump(sys, control)
    if control.terminals or control.componentType ~= "source" then return false end
    if control.overlaySpritePath ~= _GENERATOR_OVERLAY_SPRITE_PATH then return false end
    return sys.systemType == "HYDRAULIC" or sys.systemType == "FUEL"
end

-- A pump still showing GENERATOR's own housing/gear art from before it had
-- dedicated fluid-pump sprites (_FLUID_PUMP_SPRITE_PATHS/
-- _FLUID_PUMP_OVERLAY_SPRITE_PATH) — independent of whether it's ALSO
-- unported (_isUnportedFluidPump just above): a pump ported in the gap
-- between that change and this one already has terminals (so the function
-- above says false) but still the old art, so this can't just reuse it.
-- Sprites are baked onto a control at placement time, not looked up fresh
-- from the catalog on every draw, so an existing one needs this same
-- "unported" treatment — _convertLegacySchematicSystem updates it on load.
function _isGeneratorArtFluidPump(sys, control)
    if control.componentType ~= "source" then return false end
    if control.overlaySpritePath ~= _GENERATOR_OVERLAY_SPRITE_PATH then return false end
    return sys.systemType == "HYDRAULIC" or sys.systemType == "FUEL"
end

local function _findCatalogEntryForType(systemType)
    for _, sys in ipairs(SCHEMATIC_CATALOG) do
        if sys.system == systemType then return sys end
    end
    return nil
end

-- Every SCHEMATIC_CATALOG systemType except OXYGEN (TODO.md §1's paid tier --
-- OXYGEN is the one free-tier anchor, unconditionally, and never gets an
-- entitlements entry at all -- see _isSystemTypeEntitled). Deliberately a
-- global, not "local function" like most of this file's other small
-- catalog helpers -- main.lua sits at Lua's 200-local ceiling (see
-- schematicStore/appSettings's own comment, above), and this one has no
-- need to be local: nothing here calls it before it's defined.
function _paidSystemTypes()
    local types = {}
    for _, sys in ipairs(SCHEMATIC_CATALOG) do
        if sys.system ~= "OXYGEN" then table.insert(types, sys.system) end
    end
    return types
end

-- Real App Store Connect/StoreKit product id for one paid systemType --
-- derived mechanically from SCHEMATIC_CATALOG's own systemType string
-- (lowercased, spaces -> underscores) rather than hand-maintained, so a
-- catalog addition/rename can never silently drift out of sync with the
-- ids this app actually asks StoreKit to resolve/buy (see TODO.md §3's own
-- note on the Appendix's stale "5 products" count for exactly the kind of
-- drift this avoids). Must match the local .storekit testing config's own
-- productID fields exactly -- see AeroRef.storekit.
function _iapProductIdForSystemType(systemType)
    return "com.gds.aeroref.system." .. systemType:lower():gsub(" ", "_")
end

-- BUY ALL SYSTEMS -20%! bundle product id (see purchaseAllSystemsPressed,
-- below SCHEMATIC_PAYWALL CALLBACKS). Not local: see this function's own
-- comment on main.lua's 200-local ceiling.
_IAP_BUNDLE_PRODUCT_ID = "com.gds.aeroref.bundle.allsystems"

-- Reverse lookup for _handleIAPTransaction/_pollIAPEvents, which only ever
-- hear back a bare product id string from StoreKit. "__BUNDLE__" is a
-- sentinel, never a real systemType -- every caller already branches on it
-- explicitly before treating a result as one.
function _iapSystemTypeForProductId(productId)
    if productId == _IAP_BUNDLE_PRODUCT_ID then return "__BUNDLE__" end
    for _, systemType in ipairs(_paidSystemTypes()) do
        if _iapProductIdForSystemType(systemType) == productId then return systemType end
    end
    return nil
end

-- Per-systemType paid-feature gate (TODO.md §1): OXYGEN is always
-- accessible, no matter what appSettings.entitlements says (or whether it's
-- even been initialized yet -- see love.load's nil-guard below); every other
-- systemType depends on its own appSettings.entitlements[systemType] entry.
function _isSystemTypeEntitled(systemType)
    if systemType == "OXYGEN" then return true end
    return appSettings.entitlements ~= nil and appSettings.entitlements[systemType] == true
end

-- "Fire Protection" from "FIRE PROTECTION", for a friendlier default system name.
local function _titleCase(s)
    local words = {}
    for word in s:gmatch("%S+") do
        table.insert(words, word:sub(1, 1):upper() .. word:sub(2):lower())
    end
    return table.concat(words, " ")
end

-- What each DEMO AIRCRAFT system is made of: one source, one gate, one sink,
-- by catalog label. from: the system whose catalog has the source, for the two
-- fed by engine bleed air rather than a source of their own. ELECTRICAL's sink
-- is a BUS carrying a load, since its loads only exist on a bus. OXYGEN has a
-- gauge in line before its gate, and after it a regulator, a second
-- gauge with a relief valve on it, and a manifold feeding one sink per branch instead. positions:
-- only where the catalog's own order doesn't match the switch art's
-- open-then-closed order. A global, like the functions below: this file is at
-- Lua's 200-local ceiling.
_DEMO_CIRCUITS = {
    ["OXYGEN"]                  = { source = "OXYGEN TANK", gauge = "PRESSURE GAUGE", gate = "SHUTOFF VALVE", supply = 1850,
                                    regulator = "PRESSURE REGULATOR", regulatorSetPsi = 70, relief = "RELIEF VALVE", manifold = "MANIFOLD",
                                    branches = { "CREW MASK", "PASSENGER MASK", "THERAPEUTIC MASK" } },
    ["ELECTRICAL"]              = { source = "BATTERY", gate = "SWITCH", sink = "BUS", supply = 28,
                                    loads = { { name = "LIGHT", amps = 5 } } },
    ["HYDRAULIC"]               = { source = "ACCUMULATOR", gate = "SHUTOFF VALVE", sink = "ACTUATOR", supply = 3000 },
    ["FUEL"]                    = { source = "FUEL TANK", gate = "FUEL SHUTOFF VALVE", sink = "ENGINE" },
    ["PNEUMATICS"]              = { source = "BLEED AIR SOURCE", gate = "BLEED VALVE", sink = "BLEED AIR OUTLET", supply = 45 },
    ["PRESSURIZATION"]          = { source = "BLEED AIR SOURCE", gate = "OUTFLOW VALVE", sink = "SAFETY VALVE", supply = 45,
                                    cabin = "MANIFOLD", controller = "CONTROLLER", modeSwitch = "MODE SWITCH" },
    ["FIRE PROTECTION"]         = { source = "FIRE BOTTLE", gauge = "PRESSURE GAUGE", gate = "DISCHARGE VALVE", sink = "DISCHARGE NOZZLE", supply = 600,
                                    tee = "MANIFOLD", disc = "THERMAL DISCHARGE INDICATOR", checkValve = "CHECK VALVE",
                                    detector = "FIRE DETECTOR", zone = "ENG 1", panel = { "FIRE WARNING LIGHT", "TEST SWITCH" } },
    ["POWERPLANT"]              = { source = "OIL TANK", gate = "OIL SHUTOFF VALVE", sink = "ENGINE" },
    ["ICE AND RAIN PROTECTION"] = { source = "BLEED AIR SOURCE", from = "PNEUMATICS", gate = "ANTI-ICE VALVE",
                                    sink = "ANTI-ICE OUTLET", supply = 45 },
    ["FLIGHT CONTROLS"]         = { source = "CONTROL COLUMN", gate = "DISCONNECT SWITCH", sink = "CONTROL SURFACE",
                                    positions = { "OPEN", "CLOSED" }, supply = 20 },
    ["AIR CONDITIONING"]        = { source = "BLEED AIR SOURCE", from = "PNEUMATICS", gate = "PACK VALVE",
                                    sink = "AIR OUTLET", supply = 45 },
}

-- Bump whenever the demo's shipped content changes: a saved DEMO AIRCRAFT from
-- another revision is rebuilt on the next launch (see love.load()).
_DEMO_AIRCRAFT_REVISION = 24

function _demoCatalogItem(systemType, label)
    for _, entry in ipairs(SCHEMATIC_CATALOG) do
        if entry.system == systemType then
            for _, item in ipairs(entry.items) do
                if item.label == label then return item end
            end
        end
    end
end

-- mainCanvas' unzoomed size in pixels, which the catalog's grid sizes are
-- fractions of; its size in the default window before the canvas exists.
function _demoCanvasSize()
    for _, canvas in ipairs(globApp.objects.schematics or {}) do
        if canvas.name == "mainCanvas" then return canvas.contentW, canvas.contentH end
    end
    return 212, 409
end

-- One pre-built, read-only system per SCHEMATIC_CATALOG type, shipped
-- together inside the DEMO AIRCRAFT (see _buildDemoAircraft) so every paid
-- system type has something to look at, in CONTROL mode, with no purchase at
-- all: a source, a gate that starts shut, and a sink (OXYGEN: a gauge before the
-- gate; a regulator, gauge, manifold and its sinks after; FIRE PROTECTION: one of
-- everything in its catalog), left to right (see _DEMO_CIRCUITS), each exactly what placing that catalog item would create.
-- No snapshots -- the solver colors it as the gate is worked. Not local: see
-- _paidSystemTypes' own comment on main.lua's 200-local ceiling.
function _buildDemoCatalogSystem(catalogEntry)
    local systemType = catalogEntry.system
    local now = os.date("%Y-%m-%d %H:%M:%S")

    -- A baked override for this systemType (see demoAircraftBaked.lua's own
    -- header comment) replaces the generic template below entirely --
    -- regenerated wholesale by IMPORT DEMO AIRCRAFT every time a
    -- demoAircraftExport.lua is imported while running from source. id/
    -- systemType/createdAt/modifiedAt are always assigned fresh here
    -- regardless, same as the generic template path below, so a baked
    -- record can never ship with a stale timestamp or an id that drifts
    -- from what _findAircraft/_findSystem elsewhere in this file expect.
    demoAircraftBakedOverrides = nil
    gdsGui_saveLoad_loadFileContents("demoAircraftBaked.lua")
    local override = demoAircraftBakedOverrides and demoAircraftBakedOverrides[systemType]
    demoAircraftBakedOverrides = nil
    if override then
        local function copy(t)
            if type(t) ~= "table" then return t end
            local out = {}
            for k, v in pairs(t) do out[k] = copy(v) end
            return out
        end
        local baked = copy(override)
        baked.id, baked.systemType, baked.createdAt, baked.modifiedAt =
            "sys_demo_" .. systemType, systemType, now, now
        return baked
    end

    local sys = {
        id = "sys_demo_" .. tostring(systemType), name = _titleCase(systemType or "Demo") .. " System", systemType = systemType,
        createdAt = now, modifiedAt = now,
        elements = {}, wires = {}, controls = {}, annunciators = {}, snapshots = {},
    }
    local circuit = _DEMO_CIRCUITS[systemType]
    if not circuit then return sys end

    local source = _demoCatalogItem(circuit.from or systemType, circuit.source)
    local gate   = _demoCatalogItem(systemType, circuit.gate)
    local sink   = circuit.sink and _demoCatalogItem(systemType, circuit.sink)
    local gauge  = circuit.gauge and _demoCatalogItem(systemType, circuit.gauge)
    local regulator = circuit.regulator and _demoCatalogItem(systemType, circuit.regulator)
    local manifold = circuit.manifold and _demoCatalogItem(systemType, circuit.manifold)
    local branches = {}
    for i, label in ipairs(circuit.branches or {}) do branches[i] = _demoCatalogItem(systemType, label) end
    -- Same shape and ports as placing one and asking for this many outflows.
    local mRows, mTerminals, mCols, mGridH, mRoutes
    if manifold then mRows, mTerminals, mCols, mGridH, mRoutes = _manifoldShapeAndTerminals(#branches) end
    -- FIRE PROTECTION: the bottle's outlet splits to its gauge, its thermal disc
    -- and the discharge valve, so the first two read the bottle whatever the
    -- valve does; a check valve and the nozzle follow it.
    local tee = circuit.tee and _demoCatalogItem(systemType, circuit.tee)
    if tee then mRows, mTerminals, mCols, mGridH, mRoutes = _manifoldShapeAndTerminals(3) end
    -- PRESSURIZATION: the supply splits to the safety valve above and the outflow
    -- valve (the gate) below, which vents overboard, so nothing follows it.
    local cabin = circuit.cabin and _demoCatalogItem(systemType, circuit.cabin)
    if cabin then mRows, mTerminals, mCols, mGridH, mRoutes = _manifoldShapeAndTerminals(2) end
    local checkValve = circuit.checkValve and _demoCatalogItem(systemType, circuit.checkValve)
    local isPipe = _findCatalogEntryForType(systemType).pipeConnectors == "PIPE"
    local canvasW, canvasH = _demoCanvasSize()
    local function gray() return { 0.75, 0.75, 0.75, 1 } end
    local function copyList(list)
        if not list then return nil end
        local out = {}
        for i, item in ipairs(list) do
            out[i] = item
            if type(item) == "table" then
                out[i] = {}
                for k, v in pairs(item) do out[i][k] = v end
            end
        end
        return out
    end

    -- Grid units (2 pixels each) around the gate's center, with GAP units of
    -- pipe on each side of it. A port on an item's side is lined up with the
    -- gate so its pipe runs straight; one on top (BATTERY) sits below it, and one
    -- at the bottom (FIRE BOTTLE) above.
    local GAP, gateHalf = 4, gate.gridSize / 2
    local function offsetY(item)
        local port = item.terminals and item.terminals[1]
        if not port then return 0 end
        if port.exitY ~= 0 then return -3 * port.exitY - port.y * item.gridH end
        return -port.y * item.gridH
    end
    local BRANCH_SPACING = 7 -- a 4-tall mask, its two-line label, and some air
    local branchW = 0
    for _, item in ipairs(branches) do branchW = math.max(branchW, item.gridW) end
    local downstreamW = sink and sink.gridW or (mCols + GAP + branchW)
    if checkValve then downstreamW = downstreamW + checkValve.gridW + GAP end
    if cabin then downstreamW = 0 end
    local cabinY = cabin and 1 - BRANCH_SPACING -- its upper tube, a unit above, runs straight to the safety valve
    local gaugeW = (tee or cabin) and mCols + GAP or gauge and gauge.gridW + GAP or 0 -- between source and gate
    if regulator then downstreamW = downstreamW + regulator.gridW + GAP + gaugeW end
    local centerX = (source.gridW + gaugeW - downstreamW) / 2 -- of the whole row, from the gate
    local function toX(units) return 0.5 + (units + centerX) * 2 / canvasW end
    local centerY = circuit.detector and -5 or 0 -- up, making room for the detector below
    local function toY(units) return 0.5 + (units + centerY) * 2 / canvasH end
    -- portY: the height its port sits at, in units below the gate's center.
    local function addElement(item, centerUnits, voltage, portY)
        local y = offsetY(item) + (portY or 0)
        local n = 1
        for _, other in ipairs(sys.elements) do
            if other.id == item.label .. "_" .. n then n = n + 1 end
        end
        local e = {
            id = item.label .. "_" .. n, label = item.abbrev .. "_" .. n, shapeType = item.shapeType,
            spritePath = item.spritePath, componentType = item.componentType, terminals = copyList(item.terminals),
            x = toX(centerUnits - item.gridW / 2), y = toY(y - item.gridH / 2),
            w = item.gridW * 2 / canvasW, h = item.gridH * 2 / canvasH,
            rotation = 0, defaultColor = gray(), properties = {}, voltage = voltage,
        }
        table.insert(sys.elements, e)
        return e
    end
    -- supply: PSI, volts or pounds, by system. Never nil: a source with no value
    -- set colors nothing (see _colorForSource), so an unpressurized tank is 0.
    local src = addElement(source, -(gateHalf + GAP + gaugeW + source.gridW / 2), circuit.supply or 0,
        cabinY)
    local medium = require("model.media.registry").get(systemType)
    src.poweredColor = copyList(medium and medium.style and medium.style.powered)
    local gateId = gate.label .. "_1"
    local links = {}
    -- outflows: what each of its tubes leads to, for its port count.
    local function addManifold(item, left, outflows, portY)
        local m = addElement({ label = item.label, abbrev = item.abbrev, componentType = item.componentType,
            shapeType = "pipeTree", gridW = mCols, gridH = mGridH, terminals = mTerminals }, left + mCols / 2, nil, portY)
        m.shapePoints, m.pipeRoutes, m.manifoldPortCount = _shapePoly.pointsFromRows(mRows), mRoutes, outflows
        return m
    end
    if cabin then
        local m = addManifold(cabin, -(gateHalf + GAP + mCols), 2, cabinY)
        local safety = addElement(sink, 0, nil, -BRANCH_SPACING)
        links = { { src.id, m.id, 1, 1 }, { m.id, safety.id, 2 }, { m.id, gateId, 3, 1 } }
    elseif tee then
        local m = addManifold(tee, -(gateHalf + GAP + mCols), 3)
        local d = addElement(_demoCatalogItem(systemType, circuit.disc), 1, nil, -9)
        local g = addElement(gauge, 1, nil, 9)
        links = { { src.id, m.id, 1, 1 }, { m.id, d.id, 2, 1 }, { m.id, gateId, 3, 1 }, { m.id, g.id, 4 } }
    elseif gauge then
        local g = addElement(gauge, -(gateHalf + GAP + gauge.gridW / 2))
        links[1] = { src.id, g.id, src.terminals and 1 }
        links[2] = { g.id, gateId, nil, 1 }
    else
        links[1] = { src.id, gateId, src.terminals and 1, 1 }
    end
    if cabin then -- all wired above
    elseif sink then
        local left, feedId = gateHalf + GAP, gateId
        if checkValve then
            local c = addElement(checkValve, left + checkValve.gridW / 2)
            table.insert(links, { gateId, c.id, 2, 1 })
            left, feedId = left + checkValve.gridW + GAP, c.id
        end
        local out = addElement(sink, left + sink.gridW / 2)
        out.loads = copyList(circuit.loads)
        table.insert(links, { feedId, out.id, 2, out.terminals and 1 })
    else
        local left, feedId, feedPort = gateHalf + GAP, gateId, 2
        if regulator then
            local reg = addElement(regulator, left + regulator.gridW / 2)
            reg.regulatorSetPsi = circuit.regulatorSetPsi
            left = left + regulator.gridW + GAP
            table.insert(links, { gateId, reg.id, 2, 1 })
            feedId, feedPort = reg.id, 2
            if gauge then
                local g = addElement(gauge, left + gauge.gridW / 2)
                left = left + gaugeW
                table.insert(links, { reg.id, g.id, 2 })
                local relief = circuit.relief and _demoCatalogItem(systemType, circuit.relief)
                if relief then -- straight up from the gauge
                    local r = addElement(relief, left - gaugeW + gauge.gridW / 2, nil,
                        -(gauge.gridH + relief.gridH) / 2 - GAP - offsetY(relief))
                    table.insert(links, { g.id, r.id, nil, 1 })
                end
                feedId, feedPort = g.id, nil
            end
        end
        local m = addManifold(manifold, left, #branches)
        table.insert(links, { feedId, m.id, feedPort, 1 })
        for i, item in ipairs(branches) do
            local out = addElement(item, left + mCols + GAP + item.gridW / 2, nil,
                (i - (#branches + 1) / 2) * BRANCH_SPACING)
            table.insert(links, { m.id, out.id, 1 + i, out.terminals and 1 })
        end
    end
    -- Full, and with no capacity set it stays full however long it's left running.
    if isPipe then src.fillPercent = 100 end

    sys.controls[1] = {
        id = gateId, label = gate.abbrev .. "_1", x = toX(0), y = toY(0),
        positions = copyList(circuit.positions or gate.presets[1]), numDetents = 2, detentIndex = 0,
        spritePaths = copyList(gate.spritePaths), terminals = copyList(gate.terminals),
        componentType = gate.componentType, defaultColor = gray(), colorDarkenMul = 1,
        rotation = 270, -- its two ports, top and bottom in the art, face left and right
        radiusScale = gate.gridSize / (0.045 * math.min(canvasW, canvasH)), -- see the library's _controlGridRadiusScale
    }
    for i, ends in ipairs(links) do
        sys.wires[i] = {
            id = ends[1] .. "_to_" .. ends[2], fromElementId = ends[1], toElementId = ends[2],
            fromTerminal = ends[3] or nil, toTerminal = ends[4] or nil, defaultColor = gray(),
            -- Liquid only moves without a pump along pipes marked downhill.
            gravityDirection = isPipe and "forward" or nil,
        }
    end
    -- A control on its own, wired to nothing.
    local function addPanelControl(item, centerUnits, y)
        table.insert(sys.controls, {
            id = item.label .. "_1", label = item.abbrev .. "_1", x = toX(centerUnits), y = toY(y),
            positions = copyList(item.presets[1]), numDetents = 2, detentIndex = 0,
            spritePaths = copyList(item.spritePaths), componentType = item.componentType, defaultColor = gray(), colorDarkenMul = 1, rotation = 0,
            radiusScale = item.gridSize / (0.045 * math.min(canvasW, canvasH)),
        })
    end
    -- Below the ducts, the controller and mode switch: logic, not flow, so unwired.
    if cabin then
        local controller = addElement(_demoCatalogItem(systemType, circuit.controller), -(gateHalf + GAP + mCols / 2), nil, 9)
        controller.cabinSetAlt, controller.cabinSetRate, controller.cabinAlt = 8000, 500, 7500 -- a minute to go
        addPanelControl(_demoCatalogItem(systemType, circuit.modeSwitch), 0, 9)
    end
    -- The detector under the nozzle, its sensing loop run around the zone the
    -- nozzle protects, with its warning light and test switch below.
    local detector = circuit.detector and _demoCatalogItem(systemType, circuit.detector)
    if detector then
        local zoneX = gateHalf + GAP + checkValve.gridW + GAP + sink.gridW / 2
        local d = addElement(detector, zoneX)
        d.y = toY(8)
        d.properties = { { key = "ZONE", value = circuit.zone } }
        local path = {}
        for i, p in ipairs({ { -1, 6 }, { -4, 6 }, { -4, -5 }, { 4, -5 }, { 4, 6 }, { 1, 6 } }) do
            path[i] = { x = toX(zoneX + p[1]), y = toY(p[2]) }
        end
        table.insert(sys.wires, { id = d.id .. "_to_" .. d.id, fromElementId = d.id, toElementId = d.id,
            fromTerminal = 1, toTerminal = 2, defaultColor = gray(), waypoints = path })
        for i, label in ipairs(circuit.panel) do
            local item = _demoCatalogItem(systemType, label)
            local centerUnits = zoneX + (i == 1 and -4 or 4)
            if item.kind == "element" then
                addElement(item, centerUnits).y = toY(18 - item.gridH / 2)
            else
                addPanelControl(item, centerUnits, 18)
            end
        end
    end
    return sys
end

-- The app's one shipped, non-editable showcase aircraft: every
-- SCHEMATIC_CATALOG system type, pre-built (see _buildDemoCatalogSystem), so
-- the paywall never applies to it (schematicSystemGallerySelected/
-- _systemGalleryItems both special-case aircraft.isDemo) and it's viewable
-- in CONTROL mode only -- DESIGN mode, RENAME, and DELETE are all
-- unreachable for it, by aircraft and by system (schematicModeToggled,
-- schematicAircraftGallerySelected, schematicSystemGallerySelected). Seeded
-- once, idempotently, on every love.load (not only a fresh install) so an
-- existing save picks it up too -- see the "missing demo aircraft" check
-- right after schematicStore's own migration branches.
function _buildDemoAircraft()
    local now = os.date("%Y-%m-%d %H:%M:%S")
    local systems = {}
    for _, catalogEntry in ipairs(SCHEMATIC_CATALOG) do
        table.insert(systems, _buildDemoCatalogSystem(catalogEntry))
    end
    return {
        id = "aircraft_demo", name = "DEMO AIRCRAFT", isDemo = true,
        createdAt = now, modifiedAt = now, thumbnail = "jet", systems = systems,
        demoRevision = _DEMO_AIRCRAFT_REVISION,
        bgAircraft = true, bgAsu = true, bgGpu = true, bgFuel = true,
    }
end

-- TEMPORARY backdoor for building/editing the shipped DEMO AIRCRAFT's own
-- system content before release (see the "TESTING (DEV ONLY)" section of the
-- Settings page, testingDemoEditToggled/testingExportDemoAircraftPressed)
-- -- kept between launches in appSettings.devDemoEditUnlocked while testing.
-- REMOVE BOTH BEFORE RELEASE: a saved flag would otherwise stay on (TODO.md §5).
-- true makes schematicSystemGallerySelected/schematicModeToggled/
-- navGoToSystemSchematic all treat the demo aircraft's systems as perfectly
-- ordinary (entitled, editable) ones -- ordinary DESIGN mode, ordinary DELETE,
-- no paywall. Edits land in the live save file, same as any real aircraft;
-- testingExportDemoAircraftPressed is the deliberate, human-reviewed step
-- that turns that into something pasted back into _buildDemoCatalogSystem's
-- source before shipping.
_devDemoEditUnlocked = false

-- App-layer state for the in-progress cascading menu / control-select flow
-- (menu selection and placement itself are handled inside the library; this
-- only remembers which catalog branch / control a prior menu level chose).
local _catalogChosenSystem      = nil
local _catalogChosenControlItem = nil
local _controlMenuIds           = {}
local _controlMenuSelectedId    = nil
local _pendingSnapshotPlan      = nil

-- RELAY GATES (a BUS TIE contactor): a "gate" whose position nobody sets
-- directly, decided instead by logic learned from painted snapshots — see
-- model/relay.lua. One table rather than separate locals: main.lua sits at
-- Lua's 200-local ceiling, so this also carries the GATE RULES detail
-- menu's pending gate id (pendingRuleGateId).
local _relays = {
    model = require("model.relay"),
    spritePaths = { open = "Sprites/control_busTieOpen.png", closed = "Sprites/control_busTieClosed.png" },
    -- {signature -> {relayId -> "open"|"closed"}}: each relay's position as
    -- its own snapshot paints it. Derived, never persisted — rebuilt with
    -- the gate rules by _recomputeDeducedGateStates.
    deducedBySignature = {},
    -- {relayId -> logic table the user set}, rebuilt the same way.
    rules = {},
    pendingRuleGateId = nil,
    -- The open SET LOGIC grid: {relayId, rows} (see _relays.openLogicGrid).
    editing = nil,
    -- Set whenever a relay may have gained unset combinations; polled in
    -- love.update to open the mandatory SET LOGIC grid.
    checkLogic = false,
}
-- Which ambiguous node the open ATTRIBUTION RULES detail menu's LOCK
-- action targets — see _openAttributionRulesListMenu below.
local _pendingAttributionRuleNodeId = nil
-- Which "source"-role node the open PER-SOURCE SETTINGS detail menu's
-- VOLTAGE action targets — see _openPerSourceSettingDetailMenu below.
local _pendingPerSourceTargetId = nil

-- Which aircraft/system a gallery's open "manage" action menu (or the rename
-- prompt it leads to) refers to. Two separate trackers since the aircraft
-- gallery (AircraftGallery) and the systems-within-an-aircraft gallery
-- (SchematicManageGallery) are different screens with different menus.
local _manageMenuAircraftId = nil
local _manageMenuSystemId   = nil

-- Control-mode "full screen" viewing: mainCanvas is reassigned onto its own
-- dedicated page (no header/footer/dock to crowd the view) and resized to
-- fill it, then handed back to its normal embedded layout on return. The
-- normal layout is captured once at creation time (see love.load() below)
-- since schCanvasYFrac/schCanvasHFrac are local to that function.
local _schematicFullScreen        = false
local _schematicCanvasNormalLayout = nil
-- The wider layout the embedded canvas progressively grows into as zoom
-- increases past 1x (see gdsGui_schematic_setZoomedLayout) — full screen
-- width, same height as the normal layout. Captured once at creation time
-- alongside _schematicCanvasNormalLayout for the same reason (schCanvasYFrac/
-- schCanvasHFrac are local to love.load()), and reapplied by
-- schematicFullScreenReturnPressed() since schematicFullScreenTogglePressed()
-- clears it (the full-screen page is already at its maximum, so zooming in
-- there has nothing further to expand into).
local _schematicCanvasZoomedLayout = nil

-- Floating tool dock at the canvas's top-right (ADD / PAINT / ANNUNCIATOR,
-- top to bottom), each in its own fixed slot — see _enterSchematicTool.
local _SCHEMATIC_DOCK_TOOLS = {
    add         = "schematicAddBtn",
    paint       = "schematicPaintBtn",
    annunciator = "schematicAnnunciatorBtn",
    backGround  = "schematicBackGroundBtn",
}
-- Same column, same toggle, shown instead of _SCHEMATIC_DOCK_TOOLS while in
-- control mode (the two sets are mode-exclusive, never shown together —
-- see schematicDockTogglePressed). Only GEAR today (schematicGearCtlBtn,
-- replacing its old fixed CT slot above the canvas); add future control-mode
-- tools here and they'll pick up open/closed dock behavior for free.
local _SCHEMATIC_CONTROL_DOCK_TOOLS = {
    gear = "schematicGearCtlBtn",
}
-- Ordered top-to-bottom sequence for each mode's dock column, used only by
-- the scrollable "wheel" below (_schematicDockLayoutApply) to know each
-- button's slot index — _SCHEMATIC_DOCK_TOOLS/_SCHEMATIC_CONTROL_DOCK_TOOLS
-- above are keyed by role instead of ordered, so they can't drive layout
-- math on their own. Global, not local: main.lua is at Lua's 200-local
-- ceiling.
_SCHEMATIC_DOCK_ORDER_DESIGN = {
    "schematicAddBtn", "schematicPaintBtn", "schematicAnnunciatorBtn",
    "schematicGearBtn", "schematicAiBtn", "schematicBackGroundBtn",
}
_SCHEMATIC_DOCK_ORDER_CONTROL = { "schematicGearCtlBtn" }
-- COMBINATION PREV/NEXT's own fixed width (see their create calls near
-- schCombBtnYFrac below) — shared with _aiPanelRect, which insets its own
-- width by exactly this much on each side so the AI panel fits between the
-- two buttons rather than under them. Global, not local: see
-- _SCHEMATIC_DOCK_ORDER_DESIGN above.
_SCHEMATIC_COMB_BTN_W = 32
local _activeSchematicTool = nil  -- nil | "add" | "paint" | "annunciator"
local _prevSchematicZoomText = nil
local _schematicZoomFullScreenFont = nil

-- Whether the floating tool dock above (its own toggle button,
-- schematicDockToggle, fixed just above ADD at the canvas's top-right
-- corner) is expanded. true = ADD/PAINT/ANNUNCIATOR/GEAR/AI all show in
-- their normal slots; false = the dock is collapsed to just the toggle
-- arrow. Starts open so the five tools stay
-- exactly as discoverable as before this existed; the user's own choice to
-- collapse it persists only for the rest of this run (not written to
-- appSettings) since it's a screen-space convenience, not a durable
-- preference. Global, not local: main.lua is at Lua's 200-local ceiling.
_schematicDockOpen = true
-- Paints the dock's own metallic backing panel (drawSchematicDockBackground
-- below) between the schematic canvas's own draw pass and the dock buttons'
-- -- see general_gdsGuiLib.lua's own comment on this hook.
globApp.preButtonDrawHook = "drawSchematicDockBackground"

-- Same open/closed convenience for the SchematicFullScreen page's own
-- RETURN/GEAR column (schematicFullScreenDockToggle, that page's top-right
-- corner — see schematicFullScreenDockTogglePressed), independent of
-- _schematicDockOpen since it's a different page with its own toggle
-- button. Starts open for the same discoverability reason. Global, not
-- local: see _schematicDockOpen above.
_schematicFullScreenDockOpen = true

-- Hides a dock tool button for EITHER reason it can be hidden: the mode
-- doesn't allow it right now (hiddenByMode — e.g. ADD/PAINT/ANNUNCIATOR/AI
-- are design-only, GEAR's control-mode copy is control-only), or the dock
-- itself is collapsed (_schematicDockOpen false). Every call site that used
-- to call gdsGui_button_setHidden directly for one of these dock tools goes
-- through this instead, so the two reasons compose instead of one silently
-- overwriting the other. Global, not local: see _schematicDockOpen above.
function _schematicDockSetToolHidden(name, hiddenByMode)
    gdsGui_button_setHidden(name, hiddenByMode or not _schematicDockOpen or _schematicDockScrolledOut[name] or false)
end

-- Scrollable "wheel" for the dock column above: the user drags directly on
-- the tool buttons (gdsGui_button_dockGateMoved/_Pressed/_Released in
-- buttons_gdsGuiLib.lua, wired up through gdsGui_button_setScrollDockRect
-- below) to reveal tools that don't fit within
-- _SCHEMATIC_DOCK_WHEEL_HEIGHT_FRAC of the live canvas's own height —
-- anything outside that window is fully hidden (not just scrolled
-- off-screen), per _schematicDockLayoutApply below. schematicDockToggle
-- itself sits outside the drag rect (see _syncSchematicDockScrollRect) and
-- never moves with it. 0 = scrolled to the top (every mode starts here).
-- Global, not local: see _schematicDockOpen above.
_schematicDockScrollY = 0
-- Per-button "would this slot fall outside the wheel's own visible window"
-- flag, keyed by button name — populated fresh every
-- _schematicDockLayoutApply call and consulted by _schematicDockSetToolHidden
-- above so a scroll doesn't need its own copy of the mode/dock-open hidden
-- logic. Global, not local: see _schematicDockOpen above.
_schematicDockScrolledOut = {}
-- Fixed fraction pitch between consecutive dock slots (set once, alongside
-- the buttons themselves, in createSchematicObjects — see schDockPitchFrac's
-- own comment there) — multiplying it by the CURRENT safeScreenArea.h
-- below gives the live pixel pitch, so this stays correct across a resize
-- without needing its own resize hook. Global, not local: see
-- _schematicDockOpen above.
_schematicDockPitchFrac = 0
_SCHEMATIC_DOCK_WHEEL_HEIGHT_FRAC = 0.75

function _findButtonByName(name)
    for _, b in ipairs(globApp.objects.buttons) do
        if b.name == name then return b end
    end
    return nil
end

-- Shared by _schematicDockLayoutApply/_syncSchematicDockScrollRect below:
-- the wheel's own on-screen window, top/height in pixels. Height is
-- _SCHEMATIC_DOCK_WHEEL_HEIGHT_FRAC of the live canvas height EXCEPT it
-- never reaches past COMBINATION NEXT's own top edge -- on a small enough
-- canvas, 3/4 of its height can be taller than the gap above NEXT (NEXT's
-- own height is a fixed 64px, not a fraction of the canvas, so that gap
-- doesn't shrink in lockstep with the 3/4 window the way two fractions of
-- the same thing would), and a tool button sitting in that leftover sliver
-- would draw UNDER NEXT with nothing to hide it -- the exact overlap this
-- wheel exists to prevent. Returns nil if there's no toggle/canvas to
-- measure against yet. Global, not local: see _schematicDockOpen above.
function _schematicDockWindow()
    local toggle = _findButtonByName("schematicDockToggle")
    local cx, cy, cw, ch = gdsGui_schematic_getCanvasRect("mainCanvas")
    if not toggle or not cx then return nil end
    -- One pitch below the toggle's own TOP (not its bottom edge) -- exactly
    -- where ADD/schematicGearCtlBtn's own fraction-based y already placed
    -- them pre-wheel (schCanvasYFrac + 1*schDockPitchFrac), 2px further down
    -- than the toggle's bottom edge to preserve that same inter-tool gap.
    local pitch     = _schematicDockPitchFrac * globApp.safeScreenArea.h
    local windowTop = toggle.myy + pitch
    local windowH   = ch * _SCHEMATIC_DOCK_WHEEL_HEIGHT_FRAC
    local nextBtn   = _findButtonByName("schematicCombNextBtn")
    if nextBtn then
        windowH = math.min(windowH, nextBtn.myy - windowTop)
    end
    return toggle, windowTop, math.max(0, windowH)
end

-- Repositions every dock tool in the CURRENTLY ACTIVE mode's column against
-- _schematicDockScrollY, clamping that offset to whatever actually overflows
-- the wheel's own window (see _schematicDockWindow above), and marks any
-- slot that falls outside it as hidden through the normal
-- _schematicDockSetToolHidden chokepoint (hiddenByMode false — an
-- active-mode member is never hidden for mode reasons). Cheap enough (at
-- most 6 buttons) to call unconditionally every frame (see love.update) as
-- well as on every drag move, so resize/mode-change/scroll all self-correct
-- without needing their own separate call sites.
function _schematicDockLayoutApply()
    local toggle, windowTop, windowH = _schematicDockWindow()
    if not toggle then return end
    local designing = gdsGui_schematic_getMode("mainCanvas") == "design"
    local order = designing and _SCHEMATIC_DOCK_ORDER_DESIGN or _SCHEMATIC_DOCK_ORDER_CONTROL
    local pitch     = _schematicDockPitchFrac * globApp.safeScreenArea.h
    local btnH      = toggle.myheight
    local contentH  = (#order - 1) * pitch + btnH
    local maxScroll = math.max(0, contentH - windowH)
    _schematicDockScrollY = math.max(0, math.min(maxScroll, _schematicDockScrollY))
    for i, name in ipairs(order) do
        local btn = _findButtonByName(name)
        if btn then
            local y = windowTop + (i - 1) * pitch - _schematicDockScrollY
            btn.myy    = math.floor(y)
            btn.myMaxy = btn.myy + btn.myheight
            -- Buttons have no partial-clip draw mode (fully shown or fully
            -- gdsGui_button_setHidden'd, nothing in between) -- so ANY
            -- overlap with the window edge hides the whole button, not just
            -- a button that's entirely past it, or a half-cut button would
            -- hang below the wheel's own window and into whatever sits
            -- right under it (originally COMBINATION NEXT, the exact
            -- overlap this wheel exists to fix).
            _schematicDockScrolledOut[name] = (y < windowTop) or (y + btn.myheight > windowTop + windowH)
            _schematicDockSetToolHidden(name, false)
        end
    end
end

-- Keeps the drag-catching rect (gdsGui_button_setScrollDockRect) flush with
-- the wheel's own current window every frame (resize-safe, same convention
-- as _syncAiPanelInputBlock) — cleared entirely while the dock is collapsed
-- so an empty-looking strip over the canvas doesn't swallow a pan/select tap
-- meant for whatever's drawn underneath it.
function _syncSchematicDockScrollRect()
    local toggle, windowTop, windowH = _schematicDockWindow()
    if not toggle or not _schematicDockOpen or gdsGui_page_currentName() ~= "SystemSchematic" then
        gdsGui_button_setScrollDockRect("schematicToolDock", "SystemSchematic", nil, nil)
        return
    end
    gdsGui_button_setScrollDockRect("schematicToolDock", "SystemSchematic",
        { x = toggle.myx, y = windowTop, w = toggle.mywidth, h = windowH },
        "schematicDockScrolled")
end

-- gdsGui_button_setScrollDockRect's own by-name drag callback (see
-- _syncSchematicDockScrollRect above) — deltaY is a raw pixel offset since
-- the drag's last move (positive = finger moved down); content follows the
-- finger, so it's subtracted from the stored offset.
function schematicDockScrolled(deltaY)
    _schematicDockScrollY = _schematicDockScrollY - deltaY
    _schematicDockLayoutApply()
end

-- Small metallic gray backing panel for the dock column -- a vertical top/
-- highlight/bottom gray gradient (gdsGui_general_drawRoundedRectGradient)
-- plus a soft drop shadow and a thin dark rim, so the toggle/tools read as
-- mounted on a brushed-metal plate instead of floating bare over the
-- canvas. Registered as globApp.preButtonDrawHook above, so this paints
-- after the schematic canvas's own draw pass but before the dock buttons
-- themselves. Spans from the toggle's own top down to the scrollable
-- wheel's own bottom edge (_schematicDockWindow) -- the toggle sits on the
-- SAME plate as the tools below it even though it doesn't scroll with
-- them, since visually they're one dock. Hidden entirely while the dock is
-- collapsed (only the toggle would be left to back, not worth a whole
-- plate for).
_SCHEMATIC_DOCK_PANEL_PAD    = 5
_SCHEMATIC_DOCK_PANEL_RADIUS = 12
function drawSchematicDockBackground(pageName)
    -- Shares this one preButtonDrawHook slot with the dock-panel chrome
    -- below (globApp.preButtonDrawHook only ever names a single function) --
    -- see _drawSchematicPaywallPreview's own header comment for what this
    -- branch actually paints.
    if pageName == "SchematicPaywall" then
        _drawSchematicPaywallPreview()
        return
    end
    if pageName ~= "SystemSchematic" or not _schematicDockOpen then return end
    local toggle, windowTop, windowH = _schematicDockWindow()
    if not toggle then return end
    local pad = _SCHEMATIC_DOCK_PANEL_PAD
    local px  = toggle.myx - pad
    local py  = toggle.myy - pad
    local pw  = toggle.mywidth + 2 * pad
    local ph  = (windowTop + windowH) - toggle.myy + 2 * pad
    gdsGui_general_drawShadow(px, py, pw, ph, _SCHEMATIC_DOCK_PANEL_RADIUS, 0, 2, 7, 0.30)
    gdsGui_general_drawRoundedRectGradient(px, py, pw, ph, _SCHEMATIC_DOCK_PANEL_RADIUS,
        { 0.44, 0.45, 0.47 }, { 0.78, 0.79, 0.81 }, { 0.18, 0.19, 0.21 }, 0.14)
    love.graphics.setColor(0.10, 0.10, 0.11, 0.9)
    love.graphics.setLineWidth(1)
    love.graphics.rectangle("line", px + 0.5, py + 0.5, pw - 1, ph - 1,
        _SCHEMATIC_DOCK_PANEL_RADIUS, _SCHEMATIC_DOCK_PANEL_RADIUS)
    love.graphics.setColor(1, 1, 1, 1)
end

-- The dock's own open/closed arrow (schematicDockToggle): collapses/expands
-- whichever tool set applies to the current mode — the five design tools
-- (_SCHEMATIC_DOCK_TOOLS plus GEAR/AI) or the control tools
-- (_SCHEMATIC_CONTROL_DOCK_TOOLS) — without touching whatever any of them is
-- already doing (an armed PAINT mode, an open ADD cascade, an open
-- ANNUNCIATOR panel, etc. all stay exactly as they were — only their
-- buttons' visibility changes), so reopening the dock picks up right where
-- it was left. newState is this toggle's OWN new state (PRESSED = open, its
-- sprite's chevron pointing up; RELEASED = closed, pointing down). Works in
-- both modes now — the toggle is no longer deactivated in control mode (see
-- schematicModeToggled). All three design tools (_SCHEMATIC_DOCK_TOOLS) stay
-- visible together regardless of which one (if any) is active — see
-- _enterSchematicTool. Global, not local: see _schematicDockOpen above.
function schematicDockTogglePressed(newState)
    _schematicDockOpen = (newState == globApp.BUTTON_STATES.PRESSED)
    local designing = gdsGui_schematic_getMode("mainCanvas") == "design"
    for _, name in pairs(_SCHEMATIC_DOCK_TOOLS) do
        _schematicDockSetToolHidden(name, not designing)
    end
    _schematicDockSetToolHidden("schematicGearBtn", not designing)
    _schematicDockSetToolHidden("schematicAiBtn", not designing)
    for _, name in pairs(_SCHEMATIC_CONTROL_DOCK_TOOLS) do
        _schematicDockSetToolHidden(name, designing)
    end
end

-- Sentinels for the combination-readout poll in love.update() below (see
-- "Schematic combination readout") — same dirty-flag-rendering convention as
-- _prevSchematicZoomText above: only pushes a widget update when the
-- underlying value actually changed.
local _prevSchematicCombText        = nil
local _prevSchematicCombHasSnapshot = nil
local _prevSchematicCombCanCycle    = nil
local _prevSchematicCombHidden      = nil

-- Backing cache for _schematicCombControlsChanged below — reused across
-- frames (mutated in place, never reallocated) so detecting "nothing
-- relevant changed" costs no garbage, only a per-control scalar compare.
local _schematicCombCache      = {}
local _schematicCombCacheValid = false
local _schematicCombLastSystemId = nil
local _schematicCombIndex, _schematicCombTotal, _schematicCombSig = 1, 1, ""

-- gdsGui_schematic_getCombinationIndex/computeSignature each re-sort
-- canvas.controls from scratch (see _sortedControls/buildSignature in the
-- library) — fine for the occasional call, wasteful for this readout, which
-- polls every frame because there's no single discrete event to push from
-- (see the call site below). This detects whether anything that index/
-- signature actually depend on — a control's id/detentIndex/numDetents, or
-- having switched to a different system entirely — changed since the last
-- frame, purely by comparing values (not by hunting down every place
-- canvas.controls can be mutated: add/remove, undo, clear-page, reload all
-- fall out of this automatically). Deliberately NOT extended to cover
-- canvas.snapshots/hasSnapshot — that can change (a capture) without any
-- control changing, and the lookup itself is already O(1), so it's left to
-- run fresh every frame off of whichever signature this returns.
local function _schematicCombControlsChanged(canvas)
    local changed = not _schematicCombCacheValid
    if schematicStore.currentSystemId ~= _schematicCombLastSystemId then
        changed = true
        _schematicCombLastSystemId = schematicStore.currentSystemId
    end
    if #_schematicCombCache ~= #canvas.controls then changed = true end
    for i, c in ipairs(canvas.controls) do
        local cached = _schematicCombCache[i]
        if not cached then cached = {}; _schematicCombCache[i] = cached end
        if cached.id ~= c.id or cached.detentIndex ~= c.detentIndex or cached.numDetents ~= c.numDetents then
            changed = true
            cached.id, cached.detentIndex, cached.numDetents = c.id, c.detentIndex, c.numDetents
        end
    end
    for i = #canvas.controls + 1, #_schematicCombCache do _schematicCombCache[i] = nil end
    _schematicCombCacheValid = true
    return changed
end
local _prevSchematicSnapshotCount   = nil
local _prevSchematicPaintActive     = nil
local _prevSchematicAddBtnEnabled   = nil
local _prevSchematicAnnunciatorPanelOpen = nil

local function _findSchematicCanvas()
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "mainCanvas" then return c end
    end
    return nil
end

-- Bare count only -- the "SNAP" caption sitting above this value
-- (schematicSnapshotCaption, see its own create call) carries the label now,
-- so the value itself doesn't need to repeat it. schematicSnapshotLabel is
-- "label"-mode (see its own create call) -- it truncates on its own if this
-- ever got absurdly long, same technique schematic_pageTitle uses, so a
-- plain setText is all a count change needs (no shrink-to-fit refit).
local function _setSnapshotLabelText(count)
    gdsGui_outputTxtBox_setText("schematicSnapshotLabel", tostring(count))
end

local function _findAircraft(aircraftId)
    for _, a in ipairs(schematicStore.aircraft) do
        if a.id == aircraftId then return a end
    end
    return nil
end

local function _findCurrentAircraft()
    return schematicStore.currentAircraftId and _findAircraft(schematicStore.currentAircraftId) or nil
end

-- Aircraft "type" thumbnails offered at creation time (see
-- schematicNewAircraftConfirmed below) — required so every aircraft tile in
-- the gallery shows a recognizable icon instead of a blank box. Only the
-- short key is persisted on the aircraft record (aircraft.thumbnail); the
-- generic schematicGallery widget just wants an image path (see
-- _aircraftGalleryItems), not this domain-specific naming.
-- helicopter/propeller point at their own CANVAS_BACKGROUND_BY_TYPE
-- watermark art (below) rather than a dedicated aircraftThumb_*.png — those
-- two dedicated files wouldn't render in the live picker (content verified
-- correct on disk, still blank/not showing in-app after a full restart), so
-- these reuse art already confirmed working elsewhere in the running app.
-- jet has no CANVAS_BACKGROUND_BY_TYPE entry of its own (falls back to
-- CANVAS_BACKGROUND_DEFAULT, not jet-specific), so it keeps its own
-- dedicated thumbnail file, which does render correctly.
local AIRCRAFT_THUMBNAILS = {
    { key = "helicopter", label = "HELICOPTER", path = "Sprites/bg_schematicCanvas_helicopter.png" },
    { key = "jet",        label = "JET",        path = "Sprites/aircraftThumb_jet.png" },
    { key = "propeller",  label = "PROP PLANE",  path = "Sprites/bg_schematicCanvas_propeller.png" },
}

local function _aircraftThumbnailPath(key)
    for _, t in ipairs(AIRCRAFT_THUMBNAILS) do
        if t.key == key then return t.path end
    end
    return nil
end

-- Per-aircraft-type watermark shown behind mainCanvas (see
-- gdsGui_schematic_setBackgroundImage and _openSystemIntoCanvas below), keyed
-- by the same AIRCRAFT_THUMBNAILS.key as the gallery tile. A type with no
-- entry here (e.g. "jet") falls back to CANVAS_BACKGROUND_DEFAULT.
local CANVAS_BACKGROUND_BY_TYPE = {
    propeller  = "Sprites/bg_schematicCanvas_propeller.png",
    helicopter = "Sprites/bg_schematicCanvas_helicopter.png",
}
local CANVAS_BACKGROUND_DEFAULT = "Sprites/bg_schematicCanvas.png"

-- POWERPLANT's own full-canvas watermark (a turbofan side profile, inlet
-- left / exhaust right) replaces the aircraft-type art entirely while that
-- system is open, and is the ONLY background layer available there -- see
-- _applySchematicBackgrounds and _openBackgroundMenu below, both of which
-- branch on systemType == POWERPLANT_SYSTEM_TYPE. Global, not local: this
-- file is already at Lua's 200-top-level-local ceiling (see
-- _LEARN_SCHEMATIC_RAW's own comment on the same constraint).
POWERPLANT_SYSTEM_TYPE = "POWERPLANT"
POWERPLANT_CANVAS_BACKGROUND = "Sprites/bg_schematicCanvas_powerplant.png"

local function _canvasBackgroundPath(aircraft)
    return (aircraft and CANVAS_BACKGROUND_BY_TYPE[aircraft.thumbnail]) or CANVAS_BACKGROUND_DEFAULT
end

-- The BACKGROUND tool's four independent layers, in the order its menu
-- lists them (see _openBackgroundMenu) — AIRCRAFT is the full-canvas
-- watermark (path nil; resolved per-aircraft through _canvasBackgroundPath
-- instead, same as CANVAS_BACKGROUND_BY_TYPE above); ASU/GPU/FUEL are fixed
-- corner watermarks (gdsGui_schematic_setCorner*BackgroundImage) — despite
-- their generic Corner/CornerRight/CornerTopRight filenames (named for WHERE
-- they're drawn, not what they depict), these ARE actual ASU/GPU/FUEL truck
-- art, confirmed by opening each file: the "Corner" one reads "ASU",
-- "CornerRight" reads "AC/DC" (ground power), "CornerTopRight" reads "FUEL".
-- setter is a by-name global (resolved via _G — see _applySchematicBackgrounds
-- below), same "callbacks by name" convention every button/menu callback in
-- this app already uses. Each layer is stored on the aircraft record as its
-- own nil-guarded boolean (aircraft.bgAircraft/bgAsu/bgGpu/bgFuel — see
-- _verifyAndRepairSchematicStore, which defaults a legacy record missing
-- these to true so an existing save keeps looking exactly as it did before
-- this toggle existed) so each aircraft remembers its own choice, same as
-- its thumbnail/type. Global, not local: this file is already at Lua's
-- 200-top-level-local ceiling (see _LEARN_SCHEMATIC_RAW's own comment on
-- the same constraint). Not used at all while a POWERPLANT system is open --
-- see _applySchematicBackgrounds.
_BACKGROUND_LAYERS = {
    { label = "AIRCRAFT",   field = "bgAircraft", path = nil,
        setter = "gdsGui_schematic_setBackgroundImage" },
    { label = "ASU",        field = "bgAsu",  path = "Sprites/bg_schematicCanvasCorner.png",
        setter = "gdsGui_schematic_setCornerBackgroundImage" },
    { label = "GPU",        field = "bgGpu",  path = "Sprites/bg_schematicCanvasCornerRight.png",
        setter = "gdsGui_schematic_setCornerRightBackgroundImage" },
    { label = "FUEL TRUCK", field = "bgFuel", path = "Sprites/bg_schematicCanvasCornerTopRight.png",
        setter = "gdsGui_schematic_setCornerTopRightBackgroundImage" },
}

-- Applies aircraft's four background-layer flags (bgAircraft/bgAsu/bgGpu/
-- bgFuel — see _BACKGROUND_LAYERS) to mainCanvas's watermark images, each
-- independently: on sets its layer's own path (AIRCRAFT's resolved per
-- aircraft type via _canvasBackgroundPath, same as before this toggle
-- existed), off clears it (nil). aircraft nil (no aircraft open yet, e.g.
-- at startup before one's chosen) reads as every layer on, same as a
-- brand-new/legacy aircraft record with no flags saved yet — matching the
-- look this app had before the BACKGROUND tool existed. sys (the system
-- currently loaded into mainCanvas, if any — see _openSystemIntoCanvas)
-- overrides all of that when it's POWERPLANT: ASU/GPU/FUEL TRUCK don't apply
-- to an engine schematic, so those three are forced off, and the full-canvas
-- layer becomes POWERPLANT_CANVAS_BACKGROUND gated by the system's own
-- bgEngine flag instead of the aircraft's bgAircraft/type art — the user
-- gets a straight choice between the engine background or no background.
-- Global, not local: see _BACKGROUND_LAYERS' own comment.
function _applySchematicBackgrounds(aircraft, sys)
    if sys and sys.systemType == POWERPLANT_SYSTEM_TYPE then
        local on = sys.bgEngine ~= false
        gdsGui_schematic_setBackgroundImage("mainCanvas", on and POWERPLANT_CANVAS_BACKGROUND or nil)
        gdsGui_schematic_setCornerBackgroundImage("mainCanvas", nil)
        gdsGui_schematic_setCornerRightBackgroundImage("mainCanvas", nil)
        gdsGui_schematic_setCornerTopRightBackgroundImage("mainCanvas", nil)
        return
    end
    for _, layer in ipairs(_BACKGROUND_LAYERS) do
        local on = not aircraft or aircraft[layer.field] ~= false
        local path = on and (layer.path or _canvasBackgroundPath(aircraft)) or nil
        _G[layer.setter]("mainCanvas", path)
    end
end

-- Maps schematicStore.aircraft into the aircraftGallery's item list, adding
-- a resolved thumbnailPath per item without polluting the persisted aircraft
-- record with a derived/absolute-ish path. compatBadge likewise resolved
-- here from _aircraftCompatStatus (set in love.load() — see its own
-- declaration) rather than stored on the aircraft record: "issues" (red !)
-- if any of its systems failed the compatibility check's conversion step,
-- "fixed" (yellow ! + green check) if one needed converting but came
-- through fine, else "ok" (plain green check).
local function _aircraftGalleryItems()
    local items = {}
    for _, aircraft in ipairs(schematicStore.aircraft) do
        local item = {}
        for k, v in pairs(aircraft) do item[k] = v end
        item.thumbnailPath = _aircraftThumbnailPath(aircraft.thumbnail)
        local status = _aircraftCompatStatus[aircraft.id]
        item.compatBadge = status and (status.failed and "issues" or status.modified and "fixed" or "ok") or nil
        table.insert(items, item)
    end
    return items
end

-- Systems are scoped to the current aircraft — a system id only has to be
-- unique within its own aircraft's systems list.
local function _findSystem(systemId)
    local aircraft = _findCurrentAircraft()
    if not aircraft then return nil end
    for _, s in ipairs(aircraft.systems) do
        if s.id == systemId then return s end
    end
    return nil
end

-- The active medium for whichever system is currently open — looked up by
-- that system's own systemType against model/media/registry.lua's
-- {systemType -> medium} registry, which is the seam
-- model/media/electrical.lua's own header comment anticipates for a future
-- hydraulic.lua/fuel.lua: every caller below resolves "the" medium through
-- here instead of naming ELECTRICAL_MEDIUM directly, so plugging in a
-- second medium only ever means registering it, never touching this
-- function's callers. Falls back to ELECTRICAL_MEDIUM -- the same default
-- this app had unconditionally before the registry existed -- whenever no
-- system is open yet (schematicStore nil/currentSystemId unset, e.g. every
-- existing unit test building a throwaway canvas outside schematicStore
-- entirely) or that system's systemType has no registered medium, so
-- nothing already working regresses.
local function _currentMedium()
    local sys = schematicStore and _findSystem(schematicStore.currentSystemId)
    return (sys and require("model.media.registry").get(sys.systemType)) or ELECTRICAL_MEDIUM
end

-- Only ELECTRICAL sources (BATTERY, GENERATOR, ...) ever need a VDC/VAC
-- distinction — a HYDRAULIC/FUEL/PNEUMATICS source's magnitude is a PRESSURE
-- (PSI), which has no AC/DC concept at all. Gates the extra SOURCE TYPE menu
-- step in both the new-source-placement and PER-SOURCE SETTINGS voltage
-- flows below. Global, not local — this file is already at Lua's
-- 200-top-level-local ceiling (see _openFundamentalsMenu's own comment on
-- the same constraint).
function _mediumUsesVoltageType()
    return _currentMedium().name == "ELECTRICAL"
end

-- Per-systemType gallery tile thumbnail, keyed by SCHEMATIC_CATALOG's own
-- system names (not a separate chosen-at-creation field like a aircraft's
-- thumbnail — a system's type already fully determines its icon). A
-- systemType with no entry here just falls back to the gallery's default
-- elements/wires mini-diagram preview (see _drawGalleryTilePreview in
-- schematic_gdsGuiLib.lua). pressedPath (optional): swapped in for the
-- brief span a tile is actually held down, same released/pressed sprite-
-- pair convention a real button uses (see gallery.pressedTileIndex).
local SYSTEM_THUMBNAILS = {
    ELECTRICAL = { path = "Sprites/systemThumb_electrical_released.png",
                   pressedPath = "Sprites/systemThumb_electrical_pressed.png" },
    HYDRAULIC  = { path = "Sprites/systemThumb_hydraulic_released.png",
                   pressedPath = "Sprites/systemThumb_hydraulic_pressed.png" },
    FUEL       = { path = "Sprites/systemThumb_fuel_released.png",
                   pressedPath = "Sprites/systemThumb_fuel_pressed.png" },
    PNEUMATICS = { path = "Sprites/systemThumb_pneumatics_released.png",
                   pressedPath = "Sprites/systemThumb_pneumatics_pressed.png" },
    PRESSURIZATION = { path = "Sprites/systemThumb_pressurization_released.png",
                        pressedPath = "Sprites/systemThumb_pressurization_pressed.png" },
    OXYGEN     = { path = "Sprites/systemThumb_oxygen_released.png",
                   pressedPath = "Sprites/systemThumb_oxygen_pressed.png" },
    ["FIRE PROTECTION"] = { path = "Sprites/systemThumb_fireProtection_released.png",
                            pressedPath = "Sprites/systemThumb_fireProtection_pressed.png" },
    POWERPLANT = { path = "Sprites/systemThumb_powerplant_released.png",
                   pressedPath = "Sprites/systemThumb_powerplant_pressed.png" },
    ["ICE AND RAIN PROTECTION"] = { path = "Sprites/systemThumb_iceRainProtection_released.png",
                                     pressedPath = "Sprites/systemThumb_iceRainProtection_pressed.png" },
    ["FLIGHT CONTROLS"] = { path = "Sprites/systemThumb_flightControls_released.png",
                             pressedPath = "Sprites/systemThumb_flightControls_pressed.png" },
    ["AIR CONDITIONING"] = { path = "Sprites/systemThumb_airConditioning_released.png",
                              pressedPath = "Sprites/systemThumb_airConditioning_pressed.png" },
}

-- Builds the manageGallery's item list from SCHEMATIC_CATALOG, not from
-- aircraft.systems directly — every catalog type gets a tile, in catalog
-- order, whether or not this aircraft has actually created it yet. A type
-- the aircraft hasn't created gets a synthetic empty placeholder whose id
-- is the catalog type name itself (e.g. "ELECTRICAL") rather than a real
-- GDS-format serial — schematicSystemGallerySelected tells the two apart by
-- trying _findSystem first, and creates the real record lazily the moment
-- that placeholder is actually tapped. Also adds resolved thumbnailPath/
-- thumbnailPressedPath per item (when its systemType has one — see
-- SYSTEM_THUMBNAILS) without polluting the persisted system record, same
-- "derive it at read time" shape as _aircraftGalleryItems.
local function _systemGalleryItems(aircraft)
    local items = {}
    if not aircraft then return items end
    -- SCHEMATIC_CATALOG, reordered per THIS aircraft's own drag-to-reorder
    -- choices (aircraft.systemGalleryOrder — see
    -- schematicSystemGalleryReordered; per-aircraft, not a global appSettings
    -- field, so it travels with EXPORT AIRCRAFT/_exportAircraft like any
    -- other aircraft field), falling back to the catalog's own listed order
    -- for any systemType the user hasn't touched yet (including one added to
    -- the catalog after their save was written). A stale saved systemType no
    -- longer in the catalog is silently dropped rather than erroring.
    -- Declared local to THIS function, not the file's top level, since
    -- main.lua is at Lua's 200-local ceiling for its main chunk (a nested
    -- function's own locals don't count against that).
    local function orderedCatalogEntries()
        local byType = {}
        for _, catalogEntry in ipairs(SCHEMATIC_CATALOG) do
            byType[catalogEntry.system] = catalogEntry
        end
        local ordered, seen = {}, {}
        for _, systemType in ipairs(aircraft.systemGalleryOrder or {}) do
            local entry = byType[systemType]
            if entry and not seen[systemType] then
                table.insert(ordered, entry)
                seen[systemType] = true
            end
        end
        for _, catalogEntry in ipairs(SCHEMATIC_CATALOG) do
            if not seen[catalogEntry.system] then
                table.insert(ordered, catalogEntry)
                seen[catalogEntry.system] = true
            end
        end
        return ordered
    end
    local byType = {}
    -- A system missing systemType (a stray legacy record, or one caught
    -- mid-creation) is tolerated everywhere else this field is read (e.g.
    -- _convertLegacySchematicSystem, _findCatalogEntryForType callers below)
    -- via "sys.systemType and ..." -- this was the one spot indexing a table
    -- by it directly, with no guard, crashing instead of just leaving that
    -- system unmatched to a catalog tile the same way those do.
    for _, sys in ipairs(aircraft.systems) do
        if sys.systemType then byType[sys.systemType] = sys end
    end
    for _, catalogEntry in ipairs(orderedCatalogEntries()) do
        local sys = byType[catalogEntry.system]
        local item
        if sys then
            item = {}
            for k, v in pairs(sys) do item[k] = v end
        else
            item = {
                id = catalogEntry.system, name = _titleCase(catalogEntry.system) .. " System",
                systemType = catalogEntry.system,
                elements = {}, wires = {}, controls = {}, snapshots = {},
            }
        end
        local thumb = SYSTEM_THUMBNAILS[catalogEntry.system]
        if thumb then
            item.thumbnailPath = thumb.path
            item.thumbnailPressedPath = thumb.pressedPath
        end
        -- Entitlement gate (TODO.md §1): item.locked/.lockedLabel are purely
        -- cosmetic fields the gallery widget knows how to dim and badge (see
        -- _galleryLock in schematic_gdsGuiLib.lua) -- the real gate is in
        -- schematicSystemGallerySelected above, which the widget calls
        -- regardless of how a tile looks. No specific price yet (TODO.md's
        -- pricing decision: exact number TBD at ship time), so this just
        -- says "paid", not how much. The DEMO AIRCRAFT (aircraft.isDemo) is
        -- never locked -- every one of its tiles is pre-built and viewable
        -- for free, in CONTROL mode only (see _buildDemoAircraft).
        if not aircraft.isDemo and not _isSystemTypeEntitled(catalogEntry.system) then
            item.locked = true
            item.lockedLabel = "PREMIUM"
        elseif #item.elements > 0 or #item.wires > 0 or #(item.controls or {}) > 0 then
            -- An owned (entitled) system the user has actually started
            -- building gets a small green checkmark badge in its tile's top-
            -- right corner (item.compatBadge — same cosmetic field/glyph the
            -- aircraft gallery uses for its own "ok" update-compatibility
            -- result; this gallery never set it before, so it's free to reuse
            -- for "has user data" here -- _galleryBadge.draw is agnostic to
            -- what "ok" means, see its own header comment). A still-empty
            -- placeholder (never created, or created but never edited) gets
            -- no badge. Shown for the DEMO AIRCRAFT too, not just real
            -- aircraft -- every one of its catalog tiles is already a real,
            -- pre-built system (_buildDemoCatalogSystem never leaves one
            -- empty, unlike a normal aircraft's not-yet-created placeholder
            -- tiles), so every DEMO AIRCRAFT tile gets this badge: all of
            -- them genuinely are "available," none are a future empty slot.
            item.compatBadge = "ok"
        end
        table.insert(items, item)
    end
    return items
end

-- Verify-then-promote write: a bad serialize must never be able to clobber
-- the last good save, and there must always be one prior generation to
-- recover from. See _loadSchematicStoreSafely below for the matching load
-- side of this.
-- fileName defaults to the real save; unit tests pass a throwaway name so
-- they can exercise this without ever touching the user's actual save data.
local function _saveSchematicStore(fileName)
    fileName = fileName or "schematicProjects.lua"
    schematicStore.schemaVersion     = SCHEMATIC_SCHEMA_VERSION
    schematicStore.savedByAppVersion = APP_VERSION

    local serialized = table.show(schematicStore, "schematicStore")
    local tmpName = fileName .. ".tmp"
    love.filesystem.write(tmpName, serialized)

    -- Round-trips the just-written chunk through load() (compiles only,
    -- doesn't run it) before it's ever allowed to touch the real file — a
    -- table.show() edge case that produced invalid Lua source must never get
    -- the chance to overwrite a good save with garbage.
    if not _compilesAsLua(tmpName) then
        love.filesystem.remove(tmpName)
        print("WARNING: " .. fileName .. " save aborted -- serialized data failed to parse back. Previous save left untouched.")
        return
    end

    -- Roll the current good file into a one-generation backup before
    -- overwriting it, so even a write that parses fine but is wrong in some
    -- other way still leaves a last-known-good copy to fall back to.
    if love.filesystem.getInfo(fileName) then
        local prevContents = love.filesystem.read(fileName)
        if prevContents then
            love.filesystem.write(fileName .. ".bak", prevContents)
        end
    end

    love.filesystem.write(fileName, serialized)
    love.filesystem.remove(tmpName)
end

-- Loads/executes a serialized Lua data file inside pcall, so a truncated or
-- otherwise broken save can never crash love.load() outright the way
-- gdsGui_saveLoad_loadFileContents's unguarded loadData() call would.
-- Returns true only if the file existed AND executed without error.
local function _tryLoadLuaDataFile(fileName)
    if not love.filesystem.getInfo(fileName) then return false end
    local okLoad, chunk = pcall(love.filesystem.load, fileName)
    if not okLoad or not chunk then return false end
    return pcall(chunk)
end

-- A corrupt save is archived under a timestamped name, never deleted outright
-- — always hand-recoverable even in the worst case.
local function _archiveCorruptSchematicFile(fileName)
    local contents = love.filesystem.read(fileName)
    if contents then
        love.filesystem.write(fileName .. ".corrupt-" .. os.time(), contents)
    end
    love.filesystem.remove(fileName)
end

-- Loads a serialized aircraft/systems store with a fallback chain so a
-- corrupted save can never silently lose a user's aircraft: primary file ->
-- <fileName>.bak (one rolling generation, see _saveSchematicStore above) ->
-- nil, which the caller's own existing fresh-install migration/seed logic in
-- love.load() already handles exactly as before. fileName defaults to the
-- real save; unit tests pass a throwaway name instead. An old-but-valid
-- shape (e.g. the legacy flat project list) is still a plain table and is
-- left alone here — only a file that fails to parse/execute, or that
-- executes into something that isn't even a table, counts as corruption.
-- Returns a status string consumed only by the one-time compat notice.
local function _loadSchematicStoreSafely(fileName)
    fileName = fileName or "schematicProjects.lua"
    schematicStore = nil
    local primaryExisted = love.filesystem.getInfo(fileName) ~= nil
    local execOk = _tryLoadLuaDataFile(fileName)
    local primaryUsable = execOk and (schematicStore == nil or type(schematicStore) == "table")

    if primaryUsable or not primaryExisted then
        return "ok"
    end

    _archiveCorruptSchematicFile(fileName)

    schematicStore = nil
    local bakOk = _tryLoadLuaDataFile(fileName .. ".bak")
    if bakOk and type(schematicStore) == "table" then
        love.filesystem.write(fileName, table.show(schematicStore, "schematicStore"))
        return "restoredFromBackup"
    end

    schematicStore = nil
    return "recoveredNone"
end

-- Suffixes the id of any list item whose id collides with an earlier item's
-- (by idField) with _2, _3, ... — the same scheme already proven for wires
-- (_uniqueWireId in schematic_gdsGuiLib.lua) — generalized here so a
-- duplicate id anywhere in a loaded save can never make _findElement/
-- _findWire/_findControl-style lookups resolve ambiguously. Renames the
-- second (and later) occurrence; never deletes either record. notes is
-- appended to via describe(oldId, newId) for the compat notice.
local function _dedupeIds(list, idField, describe, notes)
    local allIds = {}
    for _, item in ipairs(list) do
        if item[idField] ~= nil then allIds[item[idField]] = true end
    end
    local firstSeen = {}
    for _, item in ipairs(list) do
        local id = item[idField]
        if id ~= nil then
            if not firstSeen[id] then
                firstSeen[id] = true
            else
                local n = 2
                while allIds[id .. "_" .. n] do n = n + 1 end
                local newId = id .. "_" .. n
                allIds[newId] = true
                table.insert(notes, describe(id, newId))
                item[idField] = newId
            end
        end
    end
end

-- Converts one saved system, in place, from any shape an earlier version of
-- the app wrote into the shape this version reads, so an old project opens
-- exactly like one made today instead of relying on scattered fix-ups at open
-- time. Every step is idempotent (a system already in the current shape
-- passes through untouched) and keyed off the data itself rather than
-- schemaVersion, since several of these shape changes shipped without a
-- schema bump. report(what) is called once per kind of change made, for the
-- compat notice. Global, not local: main.lua is at Lua's 200-local ceiling.
--
-- CHECKLIST — read this before editing SCHEMATIC_CATALOG: an element/control
-- is only ever BUILT from its catalog entry at the moment it's first placed
-- (gdsGui_schematic_armElementPlacement/armControlPlacement -> addElement/
-- addControl). Every field that lands on it that way — spritePath/
-- spritePaths/overlaySpritePath, terminals, componentType, gridW/gridH (via
-- its placed w/h), shapePoints (see schematicElementPlacementConfigured's own
-- post-placement hook, for the one item that needs one) — is baked onto that
-- SAVED INSTANCE forever after, never re-read from the catalog again. So
-- changing any of those in the catalog (new sprite, new/changed terminals, a
-- newly reshapable item, a different default shape, ...) ONLY ever affects a
-- NEWLY placed one — every instance already saved from before the change
-- keeps looking/behaving exactly as it did, permanently, unless a matching
-- step is added below to bring it forward too. The ejector/battery/pump
-- port, pump artwork, and manifold outline blocks below are the pattern:
-- detect "still looks like the old shape" (by sprite path, missing
-- terminals, shapeType, whatever's actually distinctive — never by label,
-- which the pilot can rename), then write the new field(s) on it, same as a
-- fresh placement would set them, and bump() a one-line description for the
-- compat notice. A catalog change with no matching step here will look
-- correct for every NEW item and silently wrong for every existing one —
-- exactly the gap this function exists to close, so don't ship one without
-- checking whether this needs an entry too.
function _convertLegacySchematicSystem(sys, report)
    local counts = {}
    local function bump(what) counts[what] = (counts[what] or 0) + 1 end
    -- Port layouts are flat arrays of flat records, so a one-level copy and
    -- compare is enough (_deepCopyTable is a local declared further down).
    local function copyPorts(ports)
        local out = {}
        for i, p in ipairs(ports) do
            out[i] = {}
            for k, v in pairs(p) do out[i][k] = v end
        end
        return out
    end
    local function samePorts(a, b)
        if type(a) ~= "table" or #a ~= #b then return false end
        for i, p in ipairs(b) do
            if type(a[i]) ~= "table" then return false end
            for k, v in pairs(p) do if a[i][k] ~= v then return false end end
            for k, v in pairs(a[i]) do if p[k] ~= v then return false end end
        end
        return true
    end

    -- The LOAD element was removed along with its sprite: any saved one goes,
    -- with its wires, since its image no longer exists to draw.
    local retired = {}
    for i = #sys.elements, 1, -1 do
        if sys.elements[i].spritePath == "Sprites/element_load.png" then
            retired[sys.elements[i].id] = true
            table.remove(sys.elements, i)
            bump("removed retired LOAD element(s)")
        end
    end
    for i = #sys.wires, 1, -1 do
        local w = sys.wires[i]
        if retired[w.fromElementId] or retired[w.toElementId] then table.remove(sys.wires, i) end
    end

    -- The tank-like reshapable item specifically (componentType == "source")
    -- — both fixes below (round tanks, old QUANTITY property) are tank-only
    -- concerns, and a system can now have more than one reshapable item
    -- (e.g. FUEL's own FUEL TANK alongside FUEL MANIFOLD — see
    -- gdsGui_schematic_setReshapableKind's own comment), so "whichever one
    -- the catalog lists last" is no longer a safe way to find it.
    local catalogEntry = sys.systemType and _findCatalogEntryForType(sys.systemType)
    local reshapableItem
    for _, item in ipairs(catalogEntry and catalogEntry.items or {}) do
        if item.reshapable and item.componentType == "source" then reshapableItem = item end
    end

    for _, e in ipairs(sys.elements) do
        -- Reshaped tanks saved back when their outline was rows of grid squares.
        if e.shapeRows then
            e.shapePoints = _shapePoly.pointsFromRows(e.shapeRows)
            e.shapeRows = nil
            bump("converted grid-square tank outline(s) to polygons")
        end
        -- Ejectors always carry the current port layout, so one placed before
        -- a change to _EJECTOR_TERMINALS picks it up.
        if e.spritePath == _EJECTOR_SPRITE_PATH and not samePorts(e.terminals, _EJECTOR_TERMINALS) then
            e.terminals = copyPorts(_EJECTOR_TERMINALS)
            bump("updated ejector port(s)")
        end
        -- Batteries saved before they had a wire terminal.
        if e.spritePath == _BATTERY_SPRITE_PATH and not e.terminals then
            e.terminals = copyPorts(_BATTERY_TERMINALS)
            bump("added battery terminal(s)")
        end
        -- Oxygen tanks saved while they were a plain circle (OXYGEN TANK is the
        -- only "source" element that system's catalog has), or while the
        -- cylinder was 3 x 3 grid units: both become 3 wide by 5 tall about
        -- the same center, kept inside the canvas.
        if (sys.systemType == "OXYGEN" and e.componentType == "source"
            and e.shapeType == "circle" and not e.spritePath)
           or (e.spritePath == _OXYGEN_CYLINDER_SPRITE_PATH and not samePorts(e.terminals, _OXYGEN_CYLINDER_TERMINALS)) then
            e.shapeType = "rect"
            e.spritePath = _OXYGEN_CYLINDER_SPRITE_PATH
            e.terminals = copyPorts(_OXYGEN_CYLINDER_TERMINALS)
            if e.y and e.h then
                local h = e.h * 5 / 3
                e.y = math.max(0, math.min(1 - h, e.y - (h - e.h) / 2))
                e.h = h
            end
            bump("updated oxygen tank(s) to the current cylinder")
        end
        -- Actuators saved while they were a 2 x 2 circle (ACTUATOR is the only
        -- "sink" element HYDRAULIC's catalog has): now 5 wide, growing to the
        -- right so the port end stays where it was, kept inside the canvas.
        if sys.systemType == "HYDRAULIC" and e.componentType == "sink"
           and e.shapeType == "circle" and not e.spritePath then
            e.shapeType = "rect"
            e.spritePath = _actuator.RETRACTED
            e.terminals = copyPorts(_actuator.TERMINALS)
            if e.x and e.w then
                e.w = e.w * 5 / 2
                e.x = math.max(0, math.min(1 - e.w, e.x))
            end
            bump("updated actuator(s) to actuator artwork")
        end
        -- Air outlets saved while they were a 2 x 2 circle (the only "sink"
        -- element either catalog has), or a bleed air one while it shared the
        -- 3 x 3 gasper: now 3 x 3 (4 x 3 for bleed air), from the same top
        -- left corner.
        local isBleed = sys.systemType == "PNEUMATICS"
        if (isBleed or sys.systemType == "AIR CONDITIONING") and e.componentType == "sink"
           and ((e.shapeType == "circle" and not e.spritePath) or (isBleed and e.spritePath == _airOutlet.BODY)) then
            local oldSize = e.spritePath and 3 or 2 -- grid units, both ways
            e.shapeType = "rect"
            e.spritePath = isBleed and _airOutlet.BLEED_BODY or _airOutlet.BODY
            e.terminals = copyPorts(isBleed and _airOutlet.BLEED_TERMINALS or _airOutlet.TERMINALS)
            if e.x and e.y and e.w and e.h then
                e.w, e.h = e.w * (isBleed and 4 or 3) / oldSize, e.h * 3 / oldSize
                e.x = math.max(0, math.min(1 - e.w, e.x))
                e.y = math.max(0, math.min(1 - e.h, e.y))
            end
            bump("updated air outlet(s) to current artwork")
        end
        -- Oxygen masks saved while they were a 2 x 2 circle, told apart from the
        -- system's other circular sinks by their id, which placement builds
        -- from the catalog label and renaming never touches: now 4 x 4 about
        -- the same center, kept inside the canvas.
        local maskBody = sys.systemType == "OXYGEN" and e.shapeType == "circle" and not e.spritePath
            and _oxygenMask.BODY[tostring(e.id):match("^(.-)_%d+$") or ""]
        if maskBody then
            e.shapeType = "rect"
            e.spritePath = maskBody
            e.terminals = copyPorts(_oxygenMask.TERMINALS)
            if e.x and e.y and e.w and e.h then
                e.x = math.max(0, math.min(1 - e.w * 2, e.x - e.w / 2))
                e.y = math.max(0, math.min(1 - e.h * 2, e.y - e.h / 2))
                e.w, e.h = e.w * 2, e.h * 2
            end
            bump("updated oxygen mask(s) to mask artwork")
        end
        -- Pressure gauges saved while they were a 2 x 2 circle, told apart the
        -- same way: now a 4 x 3 board about the same center. A PSI READING
        -- typed on one stays among its properties.
        if (sys.systemType == "OXYGEN" or sys.systemType == "FIRE PROTECTION") and e.shapeType == "circle"
           and not e.spritePath and tostring(e.id):find("^PRESSURE GAUGE_%d+$") then
            e.shapeType = "rect"
            e.spritePath = _pressureGauge.BODY
            if e.x and e.y and e.w and e.h then
                e.x = math.max(0, math.min(1 - e.w * 2, e.x - e.w / 2))
                e.y = math.max(0, math.min(1 - e.h * 1.5, e.y - e.h / 4))
                e.w, e.h = e.w * 2, e.h * 1.5
            end
            bump("updated pressure gauge(s) to the digital gauge")
        end
        -- Pressure regulators saved while they were a 2 x 2 circle, told apart
        -- the same way: now 4 x 4 about the same center, at the
        -- default set pressure.
        if sys.systemType == "OXYGEN" and e.shapeType == "circle" and not e.spritePath
           and tostring(e.id):find("^PRESSURE REGULATOR_%d+$") then
            e.shapeType = "rect"
            e.spritePath = _regulator.BODY
            e.terminals = copyPorts(_regulator.TERMINALS)
            if e.x and e.y and e.w and e.h then
                e.x = math.max(0, math.min(1 - e.w * 2, e.x - e.w / 2))
                e.y = math.max(0, math.min(1 - e.h * 2, e.y - e.h / 2))
                e.w, e.h = e.w * 2, e.h * 2
            end
            bump("updated pressure regulator(s) to regulator artwork")
        end
        -- Controllers saved before they had their own artwork: same shape and
        -- size as always (a plain 4 x 3 rect, CONTROLLER's own catalog entry
        -- never changed), so just the sprite gets added, no geometry to fix up.
        if sys.systemType == "PRESSURIZATION" and not e.spritePath
           and tostring(e.id):find("^CONTROLLER_%d+$") then
            e.spritePath = _CONTROLLER_SPRITE_PATH
            bump("updated controller(s) to the gauge artwork")
        end
        -- Controllers saved while their settings were typed in as properties: now
        -- what its control-mode sliders set, with room for them under the limits.
        if _cabin.isController(e) then
            for i = #(e.properties or {}), 1, -1 do
                local key = tostring(e.properties[i].key):upper()
                local field = key == "CABIN ALT" and "Alt" or key == "RATE" and "Rate"
                if field then
                    local value = tonumber((tostring(e.properties[i].value or ""):gsub(",", ""):match("%d+%.?%d*")))
                    if value then
                        e["cabinSet" .. field] = value
                        if value > _cabin["max" .. field](e) then e["cabinMax" .. field] = value end
                    end
                    table.remove(e.properties, i)
                    bump("moved controller setting(s) to its control-mode sliders")
                end
            end
        end
        -- Safety valves saved while they were a plain 2 x 2 circle, told apart
        -- the same way (SAFETY VALVE is the only "sink" PRESSURIZATION's
        -- catalog has): same size as always, just now a rect so the sprite
        -- actually draws (see every other circle-to-sprite conversion above).
        if sys.systemType == "PRESSURIZATION" and e.componentType == "sink"
           and e.shapeType == "circle" and not e.spritePath then
            e.shapeType = "rect"
            e.spritePath = _safetyValve.BODY
            bump("updated safety valve(s) to valve artwork")
        end
        -- Fire bottles saved while they were a 3 x 3 circle, told apart the
        -- same way: now 4 x 4 about the same center.
        if sys.systemType == "FIRE PROTECTION" and e.shapeType == "circle" and not e.spritePath
           and tostring(e.id):find("^FIRE BOTTLE_%d+$") then
            e.shapeType = "rect"
            e.spritePath = _fireBottle.BODY
            e.terminals = copyPorts(_fireBottle.TERMINALS)
            if e.x and e.y and e.w and e.h then
                local w, h = e.w * 4 / 3, e.h * 4 / 3
                e.x = math.max(0, math.min(1 - w, e.x - (w - e.w) / 2))
                e.y = math.max(0, math.min(1 - h, e.y - (h - e.h) / 2))
                e.w, e.h = w, h
            end
            bump("updated fire bottle(s) to fire bottle artwork")
        end
        -- Bleed air sources saved while they were a 3 x 3 circle, told apart the
        -- same way in any system (a copy of the demo has them in four): now
        -- 4 x 4 about the same center. Their ducts settle onto the port when the
        -- system is next opened.
        if e.shapeType == "circle" and not e.spritePath and tostring(e.id):find("^BLEED AIR SOURCE_%d+$") then
            e.shapeType = "rect"
            e.spritePath = _bleedSource.BODY
            e.terminals = copyPorts(_bleedSource.TERMINALS)
            if e.x and e.y and e.w and e.h then
                local w, h = e.w * 4 / 3, e.h * 4 / 3
                e.x = math.max(0, math.min(1 - w, e.x - (w - e.w) / 2))
                e.y = math.max(0, math.min(1 - h, e.y - (h - e.h) / 2))
                e.w, e.h = w, h
            end
            bump("updated bleed air source(s) to compressor artwork")
        end
        -- Discharge nozzles and thermal discs saved while they were a 2 x 2
        -- circle, told apart the same way: now 4 x 4 about the same center.
        local isDisc = tostring(e.id):find("^THERMAL DISCHARGE INDICATOR_%d+$")
        if sys.systemType == "FIRE PROTECTION" and e.shapeType == "circle" and not e.spritePath
           and (isDisc or tostring(e.id):find("^DISCHARGE NOZZLE_%d+$")) then
            local art = isDisc and _thermalDisc or _dischargeNozzle
            e.shapeType = "rect"
            e.spritePath = art.BODY
            e.terminals = copyPorts(art.TERMINALS)
            if e.x and e.y and e.w and e.h then
                e.x = math.max(0, math.min(1 - e.w * 2, e.x - e.w / 2))
                e.y = math.max(0, math.min(1 - e.h * 2, e.y - e.h / 2))
                e.w, e.h = e.w * 2, e.h * 2
            end
            bump("updated discharge nozzle(s) and thermal disc(s) to their artwork")
        end
        -- Fire detectors saved while they were a plain 3 x 2 box, told apart the
        -- same way: now 4 x 4 about the same center. One saved with artwork but
        -- no plugs is given them.
        if sys.systemType == "FIRE PROTECTION" and e.shapeType == "rect" and not e.terminals
           and (_fireDetector.isDetector(e) or not e.spritePath and tostring(e.id):find("^FIRE DETECTOR_%d+$")) then
            if not e.spritePath and e.x and e.y and e.w and e.h then
                local w, h = e.w * 4 / 3, e.h * 2
                e.x = math.max(0, math.min(1 - w, e.x - (w - e.w) / 2))
                e.y = math.max(0, math.min(1 - h, e.y - (h - e.h) / 2))
                e.w, e.h = w, h
            end
            e.spritePath = e.spritePath or _fireDetector.BODY
            e.terminals = copyPorts(_fireDetector.TERMINALS)
            bump("updated fire detector(s) to current artwork")
        end
        -- Relief valves saved while they were a 2 x 2 circle, told apart the
        -- same way: now 4 x 4 about the same center, at the default pressure.
        if (sys.systemType == "OXYGEN" or sys.systemType == "FUEL") and e.shapeType == "circle"
           and not e.spritePath and tostring(e.id):find("^RELIEF VALVE_%d+$") then
            e.shapeType = "rect"
            e.spritePath = _relief.BODY
            e.terminals = copyPorts(_relief.TERMINALS)
            if e.x and e.y and e.w and e.h then
                e.x = math.max(0, math.min(1 - e.w * 2, e.x - e.w / 2))
                e.y = math.max(0, math.min(1 - e.h * 2, e.y - e.h / 2))
                e.w, e.h = e.w * 2, e.h * 2
            end
            bump("updated relief valve(s) to relief valve artwork")
        end
        -- A MANIFOLD/FUEL MANIFOLD not yet on the current generated design
        -- (no sprite, and MANIFOLD is the only componentType "path" rect
        -- element either system ever had — BUS's own "path" rect always has
        -- a spritePath, DUCT's lives only in PNEUMATICS, never HYDRAULIC/FUEL
        -- — still "rect": a fully-upgraded one is switched to shapeType
        -- "pipeTree" below, so this never re-matches one already done)
        -- picks up the current design the first time its system loads —
        -- same _manifoldShapeAndTerminals a freshly placed one's own
        -- OUTFLOW PORTS answer builds (shapePoints for hit-testing,
        -- pipeRoutes for the actual "real pipe" drawing — see
        -- _drawPipeTreeSymbol — and shapeType "pipeTree" so it draws that
        -- way), just with no pilot to ask at load time, so n is instead
        -- guessed from however many wires are already actually touching it
        -- (minus 1 for the trunk side, floored at 1) — a closer-to-reality
        -- starting point than any fixed default, though still only a guess
        -- (free-attached wires don't record which "side" of the manifold
        -- each one was ever on). Never touches e.terminals itself: an
        -- existing manifold's wires are already free-attached wherever they
        -- each individually land, and forcing them all onto newly-placed
        -- ports would just visibly bunch them there instead of leaving each
        -- one put. Runs regardless of whether an EARLIER version of this
        -- same fix already gave it a shapePoints outline (or flow-tagged
        -- terminals, stripped below either way) — e.pipeRoutes is what's
        -- actually missing on any of those older partial states.
        if (sys.systemType == "HYDRAULIC" or sys.systemType == "FUEL") and e.componentType == "path"
           and e.shapeType == "rect" and not e.spritePath and not e.pipeRoutes then
            local wireCount = 0
            for _, w in ipairs(sys.wires or {}) do
                if w.fromElementId == e.id or w.toElementId == e.id then wireCount = wireCount + 1 end
            end
            local guessedN = math.max(1, math.min(8, wireCount - 1))
            local gridRows, _, _, _, pipeRoutes = _manifoldShapeAndTerminals(guessedN)
            e.shapePoints = _shapePoly.pointsFromRows(gridRows)
            e.pipeRoutes = pipeRoutes
            e.shapeType = "pipeTree"
            bump("gave existing manifold(s) the current pipe design")
        end
        -- A MANIFOLD/FUEL MANIFOLD generated (see the block just above, from
        -- before e.shapeType switched to "pipeTree") while
        -- _manifoldShapeAndTerminals still tagged its own terminals flow =
        -- "in"/"out" — see that function's own comment on why that was wrong
        -- for a "path" node and got dropped. A flow tag there could BLOCK a
        -- tube's wire outright (not just mis-route it) wherever it fed a
        -- check valve whose own rotation happened to geometrically disagree
        -- (model/graph.lua's buildGraph) — strips it from every terminal
        -- this MANIFOLD/FUEL MANIFOLD already generated so an already-built
        -- one stops silently not conducting through some of its tubes.
        if (sys.systemType == "HYDRAULIC" or sys.systemType == "FUEL") and e.componentType == "path"
           and (e.shapeType == "rect" or e.shapeType == "pipeTree") and not e.spritePath and e.terminals then
            local hadFlow = false
            for _, t in ipairs(e.terminals) do
                if t.flow then hadFlow = true; t.flow = nil end
            end
            if hadFlow then bump("removed incorrect flow direction from manifold port(s)") end
        end
        if reshapableItem and e.componentType == reshapableItem.componentType then
            -- Tanks saved back when the catalog placed them as circles.
            if e.shapeType == "circle" then
                e.shapeType = reshapableItem.shapeType
                bump("converted round tank(s) to reshapable tanks")
            end
            -- Tanks placed with a plain QUANTITY property, superseded by
            -- MAX CAPACITY + LEVEL (see schematicDropOldTankQuantity).
            if e.shapeType == reshapableItem.shapeType then
                local before = #(e.properties or {})
                schematicDropOldTankQuantity(e)
                if #(e.properties or {}) ~= before then bump("dropped old tank QUANTITY field(s)") end
            end
        end
    end

    -- Fire warning lights saved while they were an OFF/ON control, told apart by
    -- the id the catalog gave them: now an element, twice the size about the same
    -- center, under the same id. Its position leaves every snapshot's combination; of two that
    -- differed only by it, the one with the light off stays.
    for i = #sys.controls, 1, -1 do
        local c = sys.controls[i]
        if sys.systemType == "FIRE PROTECTION" and not c.spritePaths
           and tostring(c.id):find("^FIRE WARNING LIGHT_%d+$") then
            local canvasW, canvasH = _demoCanvasSize()
            local size = 4 * (c.radiusScale or 1) * 0.045 * math.min(canvasW, canvasH)
            local w, h = size / canvasW, size / canvasH
            table.insert(sys.elements, {
                id = c.id, label = c.label, shapeType = "rect", spritePath = _fireLight.BODY,
                x = math.max(0, math.min(1 - w, (c.x or 0.5) - w / 2)), y = math.max(0, math.min(1 - h, (c.y or 0.5) - h / 2)),
                w = w, h = h, rotation = c.rotation or 0, defaultColor = c.defaultColor, properties = c.properties or {},
                groundDependent = c.groundDependent,
            })
            table.remove(sys.controls, i)
            local kept, wasOff = {}, {}
            for signature, snapshot in pairs(sys.snapshots or {}) do
                local parts, isOff = {}, true
                for part in signature:gmatch("[^,]+") do
                    local id, detent = part:match("^(.-)=(%-?%d+)$")
                    if id == c.id then isOff = detent == "0" else table.insert(parts, part) end
                end
                local key = table.concat(parts, ",")
                if snapshot.controls then snapshot.controls[c.id] = nil end
                if not kept[key] or isOff and not wasOff[key] then kept[key], wasOff[key] = snapshot, isOff end
            end
            sys.snapshots = kept
            bump("updated fire warning light(s) to light with their detectors")
        end
    end

    -- Fire test switches saved while they were a plain knob, told apart by the id
    -- the catalog gave them: twice the size about the same center.
    for _, c in ipairs(sys.controls) do
        if sys.systemType == "FIRE PROTECTION" and not c.spritePaths and tostring(c.id):find("^TEST SWITCH_%d+$") then
            c.spritePaths = { _fireLight.SWITCH[1], _fireLight.SWITCH[2] }
            c.radiusScale = (c.radiusScale or 1) * 2
            bump("updated fire test switch(es) to push-to-test artwork")
        end
    end

    -- Mode switches saved while they were a plain knob, told apart the same way:
    -- twice the size about the same center.
    for _, c in ipairs(sys.controls) do
        if sys.systemType == "PRESSURIZATION" and not c.spritePaths and tostring(c.id):find("^MODE SWITCH_%d+$") then
            c.spritePaths = { _MODE_SWITCH_SPRITE_PATHS[1], _MODE_SWITCH_SPRITE_PATHS[2] }
            c.radiusScale = (c.radiusScale or 1) * 2
            bump("updated mode switch(es) to toggle artwork")
        end
    end

    -- Pumps saved before pumps had ports. Their wires are left without a
    -- terminal index; gdsGui_schematic_addWire settles each onto the nearer
    -- port the first time the system is opened.
    for _, c in ipairs(sys.controls) do
        if _isUnportedFluidPump(sys, c) then
            c.terminals = copyPorts(_FLUID_PUMP_TERMINALS)
            bump("added inlet/outlet ports to pump(s)")
        end
    end

    -- Pumps saved before they had dedicated fluid-pump artwork — still
    -- showing GENERATOR's own housing/gear (see _isGeneratorArtFluidPump's
    -- own comment on why this can't just reuse the unported check above).
    for _, c in ipairs(sys.controls) do
        if _isGeneratorArtFluidPump(sys, c) then
            c.spritePaths = _FLUID_PUMP_SPRITE_PATHS
            c.overlaySpritePath = _FLUID_PUMP_OVERLAY_SPRITE_PATH
            bump("updated pump(s) to dedicated fluid-pump artwork")
        end
    end

    -- Valves in a piped system saved while they still wore the electrical
    -- SWITCH art: move them to the valve art and its top/bottom ports.
    -- Every _SWITCH_SPRITE_PATHS control a piped system's catalog places is
    -- one of these valves.
    if catalogEntry and catalogEntry.pipeConnectors then
        for _, c in ipairs(sys.controls) do
            if type(c.spritePaths) == "table" and c.spritePaths[1] == _SWITCH_SPRITE_PATHS[1]
               and c.spritePaths[2] == _SWITCH_SPRITE_PATHS[2] then
                c.spritePaths = { _FLUID_VALVE_SPRITE_PATHS[1], _FLUID_VALVE_SPRITE_PATHS[2] }
                c.terminals = copyPorts(_FLUID_VALVE_TERMINALS)
                bump("updated valve(s) to fluid-valve artwork")
            end
        end
    end

    for what, n in pairs(counts) do report(what .. " (" .. n .. ")") end
end

-- Runs on every load (not just once per APP_VERSION — a duplicate-id issue
-- isn't tied to app updates) and mutates store in place: nil-guards every
-- expected array field per aircraft/system instead of ever discarding a
-- record for a missing one, and de-duplicates aircraft/system/element/wire/
-- control/annunciator ids via _dedupeIds. Also converts every system saved
-- by an earlier app version into the current shape (see
-- _convertLegacySchematicSystem) and drops wires left pointing at nothing.
-- Returns {notes, conversions, failures, perAircraft, aircraftCount, systemCount} for the
-- one-time compat notice (and the aircraft gallery's per-tile badges — see
-- perAircraft below) to summarize.
local function _verifyAndRepairSchematicStore(store)
    local notes, conversions, failures = {}, {}, {}
    -- One {failed, modified} record per aircraft id, both booleans: failed if
    -- any of its systems' legacy-shape conversion actually errored (couldn't
    -- be made compatible), modified if anything about it needed converting
    -- but came through fine. Consulted by _aircraftGalleryItems for each
    -- tile's compatBadge. An aircraft with neither flag set needed no repair
    -- at all — already fully compatible.
    local perAircraft = {}
    local aircraftList = (store and store.aircraft) or {}
    _dedupeIds(aircraftList, "id", function(old, new)
        return "aircraft id '" .. old .. "' was duplicated — second instance renamed to '" .. new .. "'"
    end, notes)

    local aircraftCount, systemCount = 0, 0
    for _, aircraft in ipairs(aircraftList) do
        aircraftCount = aircraftCount + 1
        local status = { failed = false, modified = false }
        if aircraft.id ~= nil then perAircraft[aircraft.id] = status end
        aircraft.systems = aircraft.systems or {}
        -- Nil-guarded defaults for the BACKGROUND tool's four layer flags
        -- (see _BACKGROUND_LAYERS/_applySchematicBackgrounds) — true so an
        -- aircraft saved before this toggle existed keeps looking exactly
        -- as it always did (every layer shown). Not flagged as "modified":
        -- same convention as sys.elements/wires/etc. just below, a filled-in
        -- default rather than a notable legacy conversion.
        if aircraft.bgAircraft == nil then aircraft.bgAircraft = true end
        if aircraft.bgAsu      == nil then aircraft.bgAsu      = true end
        if aircraft.bgGpu      == nil then aircraft.bgGpu      = true end
        if aircraft.bgFuel     == nil then aircraft.bgFuel     = true end
        -- The systems gallery's own per-aircraft tile order (hold a tile 2+
        -- seconds to drag-reorder it — see schematicSystemGalleryReordered/
        -- _systemGalleryItems' own orderedCatalogEntries), a list of
        -- systemType strings. Per-aircraft (not a global appSettings field)
        -- so it travels with _exportAircraft/EXPORT AIRCRAFT like any other
        -- aircraft field — table.show(aircraft, ...) serializes it with no
        -- extra wiring needed. Empty means "just use SCHEMATIC_CATALOG's own
        -- order."
        aircraft.systemGalleryOrder = aircraft.systemGalleryOrder or {}
        _dedupeIds(aircraft.systems, "id", function(old, new)
            return "system id '" .. old .. "' was duplicated in aircraft '" .. (aircraft.name or aircraft.id) ..
                "' — second instance renamed to '" .. new .. "'"
        end, notes)
        for _, sys in ipairs(aircraft.systems) do
            systemCount = systemCount + 1
            sys.elements     = sys.elements     or {}
            sys.wires        = sys.wires        or {}
            sys.controls     = sys.controls     or {}
            sys.annunciators = sys.annunciators or {}
            sys.snapshots    = sys.snapshots    or {}
            -- Nil-guarded default for the BACKGROUND tool's POWERPLANT-only
            -- ENGINE switch (see _applySchematicBackgrounds) — true so a
            -- POWERPLANT system saved before this background existed shows
            -- it by default, same convention as aircraft.bgAircraft etc.
            -- just above.
            if sys.bgEngine == nil then sys.bgEngine = true end
            local sysLabel = sys.name or sys.id or "?"
            local conversionsBefore = #conversions
            -- Guarded: a malformed record in one system must not stop the app
            -- from starting; it's left as saved and reported instead.
            local converted, convertErr = pcall(_convertLegacySchematicSystem, sys, function(what)
                table.insert(conversions, "system '" .. sysLabel .. "': " .. what)
            end)
            if not converted then
                table.insert(failures, "system '" .. sysLabel .. "': couldn't convert from an earlier version (" ..
                    tostring(convertErr) .. ") — left as saved")
                status.failed = true
            end
            _dedupeIds(sys.elements, "id", function(old, new)
                return "system '" .. sysLabel .. "': duplicate element id '" .. old .. "' renamed to '" .. new .. "'"
            end, notes)
            _dedupeIds(sys.wires, "id", function(old, new)
                return "system '" .. sysLabel .. "': duplicate wire id '" .. old .. "' renamed to '" .. new .. "'"
            end, notes)
            _dedupeIds(sys.controls, "id", function(old, new)
                return "system '" .. sysLabel .. "': duplicate control id '" .. old .. "' renamed to '" .. new .. "'"
            end, notes)
            _dedupeIds(sys.annunciators, "id", function(old, new)
                return "system '" .. sysLabel .. "': duplicate annunciator id '" .. old .. "' renamed to '" .. new .. "'"
            end, notes)
            -- After the dedupe, so a wire to a renamed duplicate still
            -- resolves to the first instance rather than counting as dangling.
            local anchors = {}
            for _, e in ipairs(sys.elements) do if e.id ~= nil then anchors[e.id] = true end end
            for _, c in ipairs(sys.controls) do if c.id ~= nil then anchors[c.id] = true end end
            local dangling = 0
            for i = #sys.wires, 1, -1 do
                local w = sys.wires[i]
                if not (anchors[w.fromElementId] and anchors[w.toElementId]) then
                    table.remove(sys.wires, i)
                    dangling = dangling + 1
                end
            end
            if dangling > 0 then
                table.insert(conversions, "system '" .. sysLabel .. "': removed " .. dangling ..
                    " wire(s) whose element or control no longer exists")
            end
            if #conversions > conversionsBefore then status.modified = true end
        end
    end

    return { notes = notes, conversions = conversions, failures = failures, perAircraft = perAircraft,
        aircraftCount = aircraftCount, systemCount = systemCount }
end

-- Builds the one-time-per-APP_VERSION info-popup message (see love.load()'s
-- use of _pendingSchematicCompatNotice and love.update()'s display of it).
local function _buildSchematicCompatNotice(loadStatus, repair)
    local summary
    if loadStatus == "restoredFromBackup" then
        summary = "A saved aircraft file could not be read and was restored from the last backup."
    elseif loadStatus == "recoveredNone" then
        summary = "A saved aircraft file could not be read and no backup was available. " ..
            "Your previous file was kept as a '.corrupt' file (visible in the app's save folder) " ..
            "for support; a starter project was loaded instead."
    else
        summary = string.format("%d aircraft / %d system(s) verified compatible with v%s.",
            repair.aircraftCount, repair.systemCount, APP_VERSION)
    end
    if #repair.notes > 0 then
        summary = summary .. " Repaired " .. #repair.notes .. " duplicate ID issue(s) automatically — nothing was lost."
    end
    local conversions = repair.conversions or {}
    if #conversions > 0 then
        summary = summary .. " Converted " .. #conversions .. " item(s) saved by an earlier version to the current format: " ..
            table.concat(conversions, "; ") .. "."
    end
    local failures = repair.failures or {}
    if #failures > 0 then
        summary = summary .. " " .. table.concat(failures, "; ") .. "."
    end
    return summary
end

-- No-op onSelect for the compat notice's single "OK" row (see love.update()
-- below) — resolved by name via _G[...], same convention every other
-- schematic menu callback uses.
function schematicCompatNoticeDismissed()
end

-- Minimum real time between two _saveSchematicStore() disk writes made via
-- _requestSchematicSave below. table.show()+write there serializes the
-- ENTIRE store (every aircraft, every system) — not just the system that
-- changed — so firing it synchronously on every discrete edit (a drag
-- commit, a snapshot capture, even one PREV/NEXT tap) costs O(total
-- accumulated data) instead of O(the edit), on the main thread, every time.
-- Edits landing within this window of the last write are coalesced into one
-- write at the end of it — love.update() below performs that deferred write
-- once the window elapses even if no further edit triggers it.
local _SCHEMATIC_SAVE_THROTTLE_SECONDS = 1.5
local _schematicLastSaveTime = -math.huge

-- Set true by every call site below that's about to mutate mainCanvas and
-- then call _saveCurrentSystem() or _requestSchematicSave() right away;
-- cleared once a write actually runs. Lets _saveCurrentSystemIfDirty() (used
-- only by the defensive "just in case" nav-away saves further down — footer
-- nav, back buttons) skip the deep-copy-the-whole-store-and-rewrite-
-- the-whole-file work when the edit that would've needed it already saved
-- moments ago, which — since every mutation path is synchronous and single-
-- threaded — is always the case in normal use. love.quit()/love.focus(false)
-- deliberately keep calling the unconditional _saveCurrentSystem() instead
-- of this, as a last-line-of-defense that can't be defeated by a future
-- mutation path that forgets to set this flag.
local _schematicDirty = false

-- Deep-copies a plain data table (arrays/maps of numbers/strings/booleans/
-- nested tables). Used to keep the live mainCanvas and the persisted
-- schematicStore record of each system as fully independent tables — never
-- the SAME table by reference — in both directions. Without this, clearing/
-- repopulating mainCanvas for one system (table.remove on canvas.elements,
-- etc. in _clearMainCanvas) would also mutate whichever other system's
-- stored record last happened to alias that same table, silently wiping it.
local function _deepCopyTable(t)
    if type(t) ~= "table" then return t end
    local copy = {}
    for k, v in pairs(t) do copy[k] = _deepCopyTable(v) end
    return copy
end

-- Pulls the live mainCanvas state back into its system record. Called before
-- leaving the canvas page (navigating away, or opening a different system).
-- Deep-copies rather than aliasing (see _deepCopyTable) so this system's
-- stored data survives mainCanvas later being cleared/reloaded for another
-- system.
local function _captureCurrentSystemFromCanvas()
    if not schematicStore.currentSystemId then return end
    local sys = _findSystem(schematicStore.currentSystemId)
    local canvas = _findSchematicCanvas()
    if not sys or not canvas then return end
    sys.elements      = _deepCopyTable(canvas.elements)
    sys.wires         = _deepCopyTable(canvas.wires)
    sys.controls      = _deepCopyTable(canvas.controls)
    sys.annunciators  = _deepCopyTable(canvas.annunciators)
    sys.snapshots     = _deepCopyTable(canvas.snapshots)
    sys.rules         = _deepCopyTable(canvas.rules)
    sys.attributionRules = _deepCopyTable(canvas.attributionRules)
    sys.voltageColors = _deepCopyTable(canvas.voltageColors)
    sys.modifiedAt    = os.date("%Y-%m-%d %H:%M:%S")
end

local function _saveCurrentSystem()
    _captureCurrentSystemFromCanvas()
    _saveSchematicStore()
    _schematicDirty = false
    _schematicLastSaveTime = love.timer.getTime()
end

-- Only the defensive nav-away saves scattered below (footer nav, back
-- buttons) call this instead of _saveCurrentSystem()
-- directly — see _schematicDirty's own comment above for why that's safe.
local function _saveCurrentSystemIfDirty()
    if _schematicDirty then _saveCurrentSystem() end
end

-- Used by every rapid-fire-prone edit site (a design-mode drag commit, a
-- snapshot capture, a PREV/NEXT combination step) instead of
-- _saveCurrentSystem() directly. The capture half (cheap — proportional only
-- to the current system, see _deepCopyTable) always runs right away, so
-- schematicStore in memory is correct immediately; only the expensive
-- full-store disk write is throttled (see _SCHEMATIC_SAVE_THROTTLE_SECONDS),
-- with love.update() below guaranteeing a deferred write still lands even if
-- no further edit comes along to trigger one.
local function _requestSchematicSave()
    _captureCurrentSystemFromCanvas()
    _schematicDirty = true
    local now = love.timer.getTime()
    if now - _schematicLastSaveTime >= _SCHEMATIC_SAVE_THROTTLE_SECONDS then
        _saveSchematicStore()
        _schematicDirty = false
        _schematicLastSaveTime = now
    end
end

local function _clearMainCanvas()
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    for i = #canvas.elements, 1, -1 do table.remove(canvas.elements, i) end
    for i = #canvas.wires, 1, -1 do table.remove(canvas.wires, i) end
    for i = #canvas.controls, 1, -1 do table.remove(canvas.controls, i) end
    for i = #canvas.annunciators, 1, -1 do table.remove(canvas.annunciators, i) end
    canvas.snapshots = {}
    canvas.rules = {}
    canvas.attributionRules = {}
    canvas.voltageColors = {}
    canvas.selectedElementId = nil
    -- Every id-bearing thing this counter could ever collide with (every
    -- element/control/annunciator above) is already gone at this point —
    -- nothing left for a stale high counter to protect against, so a reset
    -- page should mint ids starting back at _1 like a brand-new canvas does
    -- (see schematic_gdsGuiLib.lua's own canvas._placementCounter = 0 at
    -- creation), not silently keep climbing from wherever it left off.
    canvas._placementCounter = 0
end

-------------------------------------------------------------------------------
-- INFERENCE MODEL ADAPTER
-- Translates the live mainCanvas (elements/controls/wires + their
-- componentType tags, see SCHEMATIC_CATALOG) into the plain-table shapes
-- model/graph.lua and model/solver.lua expect, and translates the solved
-- result back into colors gdsGui_schematic_applySolvedColors can apply. See
-- the inference-schematic-assistance plan's Phase 1 — electrical domain
-- only; componentType is nil (untagged) for every other system's catalog
-- items today, so _solveCurrentSchematic is a no-op for them.
-------------------------------------------------------------------------------

local function _buildComponentTypeMap(canvas)
    local map = {}
    for _, e in ipairs(canvas.elements) do if e.componentType then map[e.id] = e.componentType end end
    for _, c in ipairs(canvas.controls) do if c.componentType then map[c.id] = c.componentType end end
    return map
end

-- {id -> {x, y, rotation}} for every element AND control on canvas, fed to
-- ModelGraph.buildGraph as its optional 5th param so it can resolve a
-- "directionalGate" (DIODE) edge's real conducting direction
-- geometrically — from the diode's own rotation and which side of it a
-- neighbor physically sits on — instead of from whichever element the wire
-- happened to be DRAWN from first (model/graph.lua's own prior, admittedly
-- fragile convention; see its own comment). x/y is each node's own CENTER,
-- in the same 0-1-of-canvas fractional space every element/control is
-- already stored in: an element's x/y is its box's top-left corner (so
-- center = x + w/2, y + h/2), while a control's x/y already IS its center
-- (see schematic_gdsGuiLib.lua's own _anchorCenter, same "element box vs.
-- control point" split, just in fraction space here rather than pixels —
-- fine for this purpose since only the SIGN of a same-axis delta ever
-- matters, never true distance). rotation defaults to 0 (nil-safe) and is
-- only ever consulted for a "directionalGate" node — carried for every
-- node uniformly rather than filtered, since it's cheap and harmless for
-- every other role.
local function _nodePositionsForGraph(canvas)
    local positions = {}
    for _, e in ipairs(canvas.elements) do
        positions[e.id] = { x = e.x + (e.w or 0) / 2, y = e.y + (e.h or 0) / 2, rotation = e.rotation or 0 }
    end
    for _, c in ipairs(canvas.controls) do
        positions[c.id] = { x = c.x, y = c.y, rotation = c.rotation or 0 }
    end
    return positions
end

-- The live element OR control table for id, whichever array it's actually
-- in — a "source" node can be either (BATTERY is an element, GENERATOR is
-- a control). Used by _colorForPoweredNode's per-source color/voltage
-- lookup below, and by the per-source settings menus further down.
local function _findSourceEntity(canvas, id)
    for _, e in ipairs(canvas.elements) do if e.id == id then return e end end
    for _, c in ipairs(canvas.controls) do if c.id == id then return c end end
    return nil
end

-- "ON"/"CLOSED" is the v1 convention for "this control is in its
-- conducting position" (a gate that's closed, or a source that's on) --
-- the plan's open design question flags a per-catalog-item
-- closedPositionLabels table as a possible refinement, but a hard-coded
-- literal check is the stated Phase 1 baseline, not a stand-in for it.
--
-- A fluid valve (wearing _FLUID_VALVE_SPRITE_PATHS) is the opposite of an
-- electrical switch: an OPEN valve passes fluid, a CLOSED one blocks it.
-- Its flowing positions are OPEN and FIRED (FIRE PROTECTION's DISCHARGE
-- VALVE); CLOSED, ARMED and AUTO block. Callers passing a stand-in table
-- must carry the control's spritePaths along for this check.
local function _isActivePosition(control)
    local label = control.positions and control.positions[control.detentIndex + 1]
    local sprites = control.spritePaths
    if type(sprites) == "table" and sprites[2] == _FLUID_VALVE_SPRITE_PATHS[2] then
        return label == "OPEN" or label == "FIRED" or label == "ON"
    end
    return label == "ON" or label == "CLOSED"
end

local function _currentGateStates(canvas, componentTypes)
    local states = {}
    for _, c in ipairs(canvas.controls) do
        if componentTypes[c.id] == "gate" then
            states[c.id] = _isActivePosition(c) and "closed" or "open"
        end
    end
    return states
end

-- A "source" element (e.g. BATTERY) has no detent of its own, so it's
-- simply on whenever it's present; a "source" control (e.g. GENERATOR) is
-- on only in its active position. A store that's run dry (see _fluidTick) stops
-- once the last of its fluid has left its pipes too.
local function _currentSourceStates(canvas, componentTypes)
    local states = {}
    for _, e in ipairs(canvas.elements) do
        if componentTypes[e.id] == "source" then
            states[e.id] = e.fillPercent ~= 0 or (canvas._fluidStillFeeding and canvas._fluidStillFeeding[e.id]) or false
        end
    end
    for _, c in ipairs(canvas.controls) do
        if componentTypes[c.id] == "source" then states[c.id] = _isActivePosition(c) end
    end
    return states
end

-- Like _currentGateStates/_currentSourceStates above, but for a CANDIDATE
-- detents table (model/suggest.lua's own {id -> detentIndex} shape) rather
-- than canvas.controls' own live detentIndex -- lets _computeAiPanelStats'
-- targeted-suggestion scorer ask "what would this gate/source look like
-- UNDER a combination that hasn't actually been navigated to" without
-- touching the live canvas at all. A control missing from detents falls
-- back to its own current detentIndex, same "control added since this
-- reference point existed" safety as _pastGateAndSourceStates' own
-- signature-parsing fallback.
local function _gateAndSourceStatesForDetents(canvas, componentTypes, detents)
    local gateStates, sourceStates = {}, {}
    for _, e in ipairs(canvas.elements) do
        if componentTypes[e.id] == "source" then sourceStates[e.id] = true end
    end
    for _, c in ipairs(canvas.controls) do
        local isActive = _isActivePosition({ positions = c.positions, detentIndex = detents[c.id] or c.detentIndex, spritePaths = c.spritePaths })
        if componentTypes[c.id] == "gate" then
            gateStates[c.id] = isActive and "closed" or "open"
        elseif componentTypes[c.id] == "source" then
            sourceStates[c.id] = isActive
        end
    end
    return gateStates, sourceStates
end

-- Index of anchor's `signal` terminal (a relay's command input — see
-- model/graph.lua's signalTerminals), or nil.
function _relays.signalTerminal(anchor)
    for i, t in ipairs(anchor.terminals or {}) do
        if t.signal then return i end
    end
    return nil
end

-- {id -> true} for every relay on canvas: a "gate" with a signal terminal.
function _relays.idSet(canvas)
    local ids = {}
    for _, e in ipairs(canvas.elements) do
        if e.componentType == "gate" and _relays.signalTerminal(e) then ids[e.id] = true end
    end
    for _, c in ipairs(canvas.controls) do
        if c.componentType == "gate" and _relays.signalTerminal(c) then ids[c.id] = true end
    end
    return ids
end

-- Every relay on canvas in model/relay.lua's shape: {id, terminalNodeIds =
-- {A, B}, command}. A/B are the graph nodes wired to its first two power
-- terminals (nil when unwired); command is the position label of the
-- control wired to its signal terminal, at detentById's position when given
-- (a past snapshot's combination), else its live one.
function _relays.list(canvas, graph, detentById)
    local relays = {}
    local anchors = {}
    for _, e in ipairs(canvas.elements) do table.insert(anchors, e) end
    for _, c in ipairs(canvas.controls) do table.insert(anchors, c) end
    for _, anchor in ipairs(anchors) do
        local signalIndex = anchor.componentType == "gate" and _relays.signalTerminal(anchor)
        if signalIndex then
            local relay = { id = anchor.id, terminalNodeIds = {}, command = _relays.model.NO_COMMAND,
                gear = _relays.model.NO_GEAR }
            local gearControl = _relays.gearControl(canvas)
            if gearControl then
                local detent = (detentById and detentById[gearControl.id]) or gearControl.detentIndex
                relay.gear = gearControl.positions[detent + 1] or relay.gear
            end
            local powerTerminals = {}
            for i in ipairs(anchor.terminals) do
                if i ~= signalIndex then table.insert(powerTerminals, i) end
            end
            for _, w in ipairs(canvas.wires) do
                local fromNodeId, toNodeId = ModelGraph.wireEndIds(graph, w)
                local terminal, otherAnchorId, otherNodeId
                if w.fromElementId == anchor.id then
                    terminal, otherAnchorId, otherNodeId = w.fromTerminal, w.toElementId, toNodeId
                elseif w.toElementId == anchor.id then
                    terminal, otherAnchorId, otherNodeId = w.toTerminal, w.fromElementId, fromNodeId
                end
                if terminal == signalIndex then
                    for _, c in ipairs(canvas.controls) do
                        if c.id == otherAnchorId then
                            local detent = (detentById and detentById[c.id]) or c.detentIndex
                            relay.command = c.positions[detent + 1] or relay.command
                        end
                    end
                elseif terminal == powerTerminals[1] then
                    relay.terminalNodeIds[1] = otherNodeId
                elseif terminal == powerTerminals[2] then
                    relay.terminalNodeIds[2] = otherNodeId
                end
            end
            table.insert(relays, relay)
        end
    end
    return relays
end

-- {sourceId -> voltage} for every source on canvas (nil voltage: unassigned).
function _relays.sourceVoltages(canvas)
    local voltages = {}
    for _, e in ipairs(canvas.elements) do
        if e.componentType == "source" then voltages[e.id] = e.voltage end
    end
    for _, c in ipairs(canvas.controls) do
        if c.componentType == "source" then voltages[c.id] = c.voltage end
    end
    return voltages
end

-- Exact color equality; two nils (no color registered on either) count as equal.
function _relays.sameColor(a, b)
    if not a or not b then return a == b end
    return a[1] == b[1] and a[2] == b[2] and a[3] == b[3] and (a[4] or 1) == (b[4] or 1)
end

-- "powered"/"unpowered" for a painted relay body color — powered being the
-- medium's own powered color or any registered voltage color — else nil.
function _relays.bodyState(canvas, color)
    if not color then return nil end
    local same = _relays.sameColor
    local style = _currentMedium().style
    if same(color, style.unpowered) then return "unpowered" end
    if same(color, style.powered) then return "powered" end
    for _, voltageColor in pairs(canvas.voltageColors or {}) do
        if same(color, voltageColor) then return "powered" end
    end
    for _, entities in ipairs({ canvas.elements, canvas.controls }) do
        for _, entity in ipairs(entities) do
            if entity.poweredColor and same(color, entity.poweredColor) then return "powered" end
        end
    end
    return nil
end

-- Each relay's position as painted in one snapshot-shaped color bucket set
-- (a captured snapshot, or a capture plan about to become one): body showing
-- power -> closed, gray -> open. Used to check a capture's paint against
-- itself, never for learning (see _relays.recompute's sense check for that).
function _relays.statesFromPaint(canvas, elementColors, controlColors)
    local states = {}
    for id in pairs(_relays.idSet(canvas)) do
        local bodyState = _relays.bodyState(canvas, (elementColors or {})[id] or (controlColors or {})[id])
        if bodyState then states[id] = (bodyState == "powered") and "closed" or "open" end
    end
    return states
end

-- gateStates with every relay's position added: knownStates (e.g. what this
-- combination's own snapshot paints) where given, the learned rules
-- (_relays.rules) for the rest. Returns gateStates itself when there are no
-- relays at all.
function _relays.addStates(canvas, graph, gateStates, sourceStates, knownStates, detentById)
    local relays = _relays.list(canvas, graph, detentById)
    if #relays == 0 then return gateStates end
    return (_relays.model.resolve(graph, sourceStates, gateStates, relays, _relays.rules,
        _relays.sourceVoltages(canvas), knownStates))
end

-- Each relay's command wire and command switch belong to it: no power runs
-- through them, so there's no color to teach (noPaint), the switch gets no
-- other wires (noAddWire), and they only go away with the relay itself
-- (noDelete — see _relays.removeOrphanSwitches).
-- The switch also records its relay (relayOf). Re-derived here every time,
-- so it follows reloads.
function _relays.markLinkedParts(canvas)
    for _, w in ipairs(canvas.wires) do w.noPaint, w.noDelete = nil, nil end
    for _, c in ipairs(canvas.controls) do c.noPaint, c.noDelete, c.noAddWire = nil, nil, nil end
    for _, e in ipairs(canvas.elements) do
        local signalIndex = e.componentType == "gate" and _relays.signalTerminal(e)
        if signalIndex then
            for _, w in ipairs(canvas.wires) do
                if (w.fromElementId == e.id and w.fromTerminal == signalIndex)
                   or (w.toElementId == e.id and w.toTerminal == signalIndex) then
                    w.noPaint, w.noDelete = true, true
                end
            end
            local control = _relays.commandControl(canvas, e)
            if control then
                control.noPaint, control.noDelete, control.noAddWire, control.relayOf = true, true, true, e.id
            end
        end
    end
    _relays.syncGearControl(canvas) -- re-flags (or adds/removes) the hidden GEAR control
end

-- Deleting a relay already takes its command wire with it (the library
-- removes every wire on a deleted element); this removes its command switch
-- too. Returns true if anything was removed.
function _relays.removeOrphanSwitches(canvas)
    local relayIds = _relays.idSet(canvas)
    local orphans = {}
    for _, c in ipairs(canvas.controls) do
        if c.relayOf and not relayIds[c.relayOf] then table.insert(orphans, c.id) end
    end
    for _, id in ipairs(orphans) do gdsGui_schematic_removeControl(canvas.name, id) end
    _relays.syncGearControl(canvas)
    return #orphans > 0
end

-- GEAR: the aircraft's global gear position — DOWN = on the ground, UP =
-- airborne — set by the GEAR buttons (schematicGearBtnPressed) and kept in
-- appSettings.gearDown. A system carries it as a hidden control, GEAR, so
-- it's part of every snapshot's combination (and PREV/NEXT step through it)
-- like any switch, whenever EITHER a bus tie exists (relay logic can always
-- depend on it) OR at least one element/control's own GROUND SWITCH
-- DEPENDENT property is ON (see _groundDependentItemExists below and the
-- PROPERTIES menu's own row — main.lua's schematicElementPlacementExtraRows/
-- schematicElementPropertiesExtraRows). _relays.syncGearControl adds/removes
-- that control as either condition comes and goes; _relays.applyGlobalGear
-- copies the global position onto it.
_relays.GEAR_ID = "GEAR"
_relays.GEAR_POSITIONS = { "DOWN", "UP" }

function _relays.gearControl(canvas)
    for _, c in ipairs(canvas.controls) do
        if c.id == _relays.GEAR_ID then return c end
    end
    return nil
end

function _relays.gearText(gear)
    if gear == "DOWN" then return "ON GROUND" end
    if gear == "UP" then return "AIRBORNE" end
    return "ANY GEAR"
end

function _relays.applyGlobalGear(canvas)
    local gear = _relays.gearControl(canvas)
    if gear then gear.detentIndex = appSettings.gearDown and 0 or 1 end
end

-- Whether any element/control (the hidden GEAR control itself excluded) has
-- its own GROUND SWITCH DEPENDENT property set to "ON" — the second of the
-- two conditions _relays.syncGearControl below keeps the hidden GEAR
-- control present for (the other being "a bus tie exists at all").
function _groundDependentItemExists(canvas)
    for _, e in ipairs(canvas.elements) do
        if e.groundDependent == "ON" then return true end
    end
    for _, c in ipairs(canvas.controls) do
        if c.id ~= _relays.GEAR_ID and c.groundDependent == "ON" then return true end
    end
    return false
end

-- Hidden GEAR control present exactly when the canvas has a bus tie OR any
-- item has opted into GROUND SWITCH DEPENDENT (see this section's own
-- header comment).
function _relays.syncGearControl(canvas)
    local needsGear = next(_relays.idSet(canvas)) ~= nil or _groundDependentItemExists(canvas)
    local gear = _relays.gearControl(canvas)
    if needsGear and not gear then
        gdsGui_schematic_addControl(canvas.name, _relays.GEAR_ID, 0, 0, _relays.GEAR_POSITIONS,
            appSettings.gearDown and 0 or 1, "GEAR")
        gear = _relays.gearControl(canvas)
    elseif gear and not needsGear then
        gdsGui_schematic_removeControl(canvas.name, _relays.GEAR_ID)
        return
    end
    if gear then gear.hidden, gear.noPaint, gear.noDelete, gear.noAddWire = true, true, true, true end
end

-- All three GEAR buttons (design dock, control mode, and full-screen) show
-- the global position. schematicGearFullScreenBtn's own visibility follows
-- the full-screen page's dock toggle instead (never this function) — see
-- its own creation comment.
function _relays.refreshGearButtons(designing)
    local state = appSettings.gearDown and "pushed" or "released"
    gdsGui_button_setState("schematicGearBtn", state)
    gdsGui_button_setState("schematicGearCtlBtn", state)
    gdsGui_button_setState("schematicGearFullScreenBtn", state)
    if designing ~= nil then
        _schematicDockSetToolHidden("schematicGearBtn", not designing)
        _schematicDockSetToolHidden("schematicGearCtlBtn", designing)
    end
end

-- The control wired to relay's signal terminal (its command switch), or nil.
function _relays.commandControl(canvas, relay)
    local signalIndex = _relays.signalTerminal(relay)
    for _, w in ipairs(canvas.wires) do
        local otherId
        if w.fromElementId == relay.id and w.fromTerminal == signalIndex then otherId = w.toElementId end
        if w.toElementId == relay.id and w.toTerminal == signalIndex then otherId = w.fromElementId end
        if otherId then
            for _, c in ipairs(canvas.controls) do if c.id == otherId then return c end end
        end
    end
    return nil
end

-- Every input combination relay's logic must cover: each gear position
-- (on the ground / airborne) x each command switch position x each voltage
-- a terminal can sense ("0" plus every distinct source voltage on canvas)
-- for both terminals. Returns an array of {key, gear, command, a, b}, in
-- display order.
function _relays.requiredCombinations(canvas, relay)
    local control = _relays.commandControl(canvas, relay)
    local commands = control and control.positions or { _relays.model.NO_COMMAND }
    local gearControl = _relays.gearControl(canvas)
    local gears = gearControl and gearControl.positions or { _relays.model.NO_GEAR }
    local seen, numbers = {}, {}
    for _, v in pairs(_relays.sourceVoltages(canvas)) do
        if not seen[v] then seen[v] = true; table.insert(numbers, v) end
    end
    table.sort(numbers)
    local volts = { "0" }
    for _, v in ipairs(numbers) do table.insert(volts, tostring(v)) end
    local combos = {}
    for _, gear in ipairs(gears) do
        for _, command in ipairs(commands) do
            for _, a in ipairs(volts) do
                for _, b in ipairs(volts) do
                    table.insert(combos, { key = _relays.model.buildKey(gear, command, a, b),
                        gear = gear, command = command, a = a, b = b })
                end
            end
        end
    end
    return combos
end

-- The first relay element whose user-set logic (e.relayLogic, {key ->
-- "open"|"closed"}) doesn't cover every required combination — e.g. just
-- placed, or a source with a new voltage was added since — or nil.
function _relays.relayMissingLogic(canvas)
    for _, e in ipairs(canvas.elements) do
        if e.componentType == "gate" and _relays.signalTerminal(e) then
            for _, combo in ipairs(_relays.requiredCombinations(canvas, e)) do
                if not (e.relayLogic and e.relayLogic[combo.key]) then return e end
            end
        end
    end
    return nil
end

-- Opens the SET LOGIC grid for relay: one row per required combination,
-- pre-filled from whatever it already has. Mirror-image rows (terminals
-- swapped) are kept in agreement as the user picks — see
-- schematicRelayLogicChanged — so the logic can never contradict itself.
-- CANCEL is always offered now, even when opened because logic is missing —
-- it just leaves the relay without logic for now rather than forcing it on
-- the spot (the mandatory poll — see love.update()'s own checkLogic check —
-- will simply ask again the next time nothing else is open). fromGateRules
-- (editing from DESIGN ACTIONS > GATE RULES) only changes where SAVE/CANCEL
-- return to — see schematicRelayLogicSaved/Cancelled.
function _relays.openLogicGrid(canvas, relay, fromGateRules)
    local function volts(v) return v .. "V" end
    local rows, rowByKey = {}, {}
    for _, combo in ipairs(_relays.requiredCombinations(canvas, relay)) do
        -- A bus tie set up before gear existed has keys without it
        -- ("command|a|b"): its answer pre-fills both gear positions.
        local existing = relay.relayLogic and (relay.relayLogic[combo.key]
            or relay.relayLogic[combo.command .. "|" .. combo.a .. "|" .. combo.b])
        local row = { key = combo.key, label = _relays.gearText(combo.gear) .. "\nSW " .. combo.command
                .. "\n" .. volts(combo.a) .. " | " .. volts(combo.b),
            choice = (existing == "open" and 1) or (existing == "closed" and 2) or nil }
        table.insert(rows, row)
        rowByKey[combo.key] = row
    end
    for _, row in ipairs(rows) do row.mirror = rowByKey[_relays.model.mirrorKey(row.key)] end
    _relays.editing = { relayId = relay.id, rows = rows, fromGateRules = fromGateRules }
    gdsGui_schematic_openChoiceGrid(canvas.name,
        gdsGui_schematic_elementPropertiesTitle((relay.label or relay.id) .. (fromGateRules and ": BUS TIE LOGIC\nTap OPEN or CLOSED to change a row"
            or ": SET BUS TIE LOGIC\nPick OPEN or CLOSED for every row")),
        "GEAR / SW / T1 | T2", rows, { "OPEN", "CLOSED" }, "schematicRelayLogicChanged", "schematicRelayLogicSaved",
        "schematicRelayLogicCancelled")
end

-- Draws each relay element open or closed per gateStates.
function _relays.updateSprites(canvas, gateStates)
    for _, e in ipairs(canvas.elements) do
        if e.componentType == "gate" and _relays.signalTerminal(e) then
            local path = (gateStates[e.id] == "closed") and _relays.spritePaths.closed or _relays.spritePaths.open
            gdsGui_schematic_setElementSprite(canvas.name, e.id, path)
        end
    end
end

-- Builds the graph from the live mainCanvas, solves it, and maps the
-- result through the electrical medium's style table into a
-- snapshot-bucket-shaped {elements={id=color}, wires={id=color},
-- controls={id=color}} ready for gdsGui_schematic_applySolvedColors.
-- Returns nil if the canvas has no graph-tagged nodes at all (nothing to
-- solve — e.g. every other system besides ELECTRICAL today). No canvasName
-- parameter, same as _requestSchematicSave/_captureCurrentSystemFromCanvas
-- above — this app only ever has the one live canvas, "mainCanvas" (see
-- _findSchematicCanvas); a throwaway-canvas unit test exercises the smaller
-- pieces (_buildComponentTypeMap/_currentGateStates/_currentSourceStates,
-- which DO take an explicit canvas table) directly instead.
-- A source's own powered color (entity.poweredColor, its POWERED COLOR row —
-- see schematicElementPropertiesRowSaved), else the color registered for its
-- voltage on THIS system (canvas.voltageColors, which only systems saved
-- before colors became per-source still carry), or defaultColor if it has
-- neither. voltage == nil (the source was
-- never assigned one at all, e.g. a freshly-placed BATTERY whose VOLTAGE
-- prompt hasn't been answered yet) is a DIFFERENT case from that —
-- there's no "powered, color just not picked yet" state to show; it reads
-- as the flat unpowered gray outright, same as a source that's actually
-- off, rather than defaultColor (every production caller passes
-- _currentMedium().style.powered there, which would otherwise show an
-- unassigned source as a generic energized yellow it hasn't earned yet).
local function _colorForSource(canvas, entity, defaultColor)
    local voltage = entity and entity.voltage
    if not voltage then return _currentMedium().style.unpowered end
    local registered = entity.poweredColor or (canvas.voltageColors and canvas.voltageColors[voltage])
    return registered or defaultColor
end

-- The source id a learned/locked attribution rule (model/learner.lua's
-- findAttributionRule, see _recomputeAttributionRules) predicts actually
-- explains nodeId under the CURRENT combination (nodeStates — the same
-- "powered"/"unpowered" vocabulary _snapshotToNodeStates/solve() produce),
-- or nil when there's no rule for this node, or the rule exists but its
-- condition states were never seen in training (buildConditionKey returns
-- nil for a missing condition state, or the key just isn't in the
-- mapping) — either way, "not covered," not a guess.
local function _attributionRuleWinner(canvas, nodeId, nodeStates)
    local rule = canvas.attributionRules and canvas.attributionRules[nodeId]
    if not rule or (rule.status ~= "learned" and rule.status ~= "locked") then return nil end
    local key = ModelLearner.buildConditionKey(rule.conditionIds, nodeStates)
    return key and rule.mapping[key]
end

-- True when a node reached by 2+ contributing sources is genuinely
-- ambiguous in DISPLAY-COLOR terms — i.e. _colorForPoweredNode's
-- highest-voltage pick is an actual, unverified assumption about which
-- contributor dominates, not a foregone conclusion. False (not ambiguous
-- at all, nothing to teach or distrust) when the TOP voltage among the
-- contributors is shared by two or more of them AND they all have the same
-- color — a true parallel tie (e.g. two 28V generators feeding the same
-- bus) resolves to that one color regardless of which one "really"
-- explains it. When the top voltage belongs to exactly ONE contributor (a
-- genuine highest-vs-the-rest pick that could be wrong — see the
-- single-shared-gate-node case in _colorForPoweredNode's own comment),
-- when contributors tied at the top have DIFFERENT colors (nothing says
-- which of them to show), or some contributor's voltage is unset at all
-- (the dashed-sequence fallback, truly unknowable) this returns true.
-- Shared by _deduceAttributionWinnersForSnapshot (only
-- worth teaching a winner for a genuinely ambiguous node — trying to
-- match a tied-but-same-color case would just find the painted color
-- matching BOTH tied contributors at once and get correctly skipped as
-- inconclusive anyway, so there's nothing to learn there) and
-- _aiColorAttributionConfidence (only worth scoring unconfident for one).
local function _isGenuinelyColorAmbiguous(canvas, contributingIds)
    local count, maxVoltage, maxCount, allHaveVoltage = 0, -math.huge, 0, true
    local topColor, topColorsDiffer
    for id in pairs(contributingIds) do
        count = count + 1
        local entity = _findSourceEntity(canvas, id)
        local voltage = entity and entity.voltage
        if not voltage then
            allHaveVoltage = false
        elseif voltage > maxVoltage then
            maxVoltage, maxCount = voltage, 1
            topColor, topColorsDiffer = _colorForSource(canvas, entity), false
        elseif voltage == maxVoltage then
            maxCount = maxCount + 1
            if not _relays.sameColor(topColor, _colorForSource(canvas, entity)) then topColorsDiffer = true end
        end
    end
    if count <= 1 then return false end
    if not allHaveVoltage then return true end
    return maxCount == 1 or topColorsDiffer
end

-- True when nodeId is an active source running in parallel with others but
-- with none above its own voltage: its own body keeps its own color, since it
-- isn't in any doubt about what's feeding it. Only the paths it shares get the
-- mixed colors. Global, not local: this file sits at Lua's 200-local ceiling.
function _sourceKeepsOwnColor(canvas, nodeId, contributingIds)
    local entity = _findSourceEntity(canvas, nodeId)
    if not (entity and entity.componentType == "source" and entity.voltage and contributingIds[nodeId]) then return false end
    for id in pairs(contributingIds) do
        local other = _findSourceEntity(canvas, id)
        if not (other and other.voltage) or other.voltage > entity.voltage then return false end
    end
    return true
end

-- (The single-highest-voltage-contributor pick this same reasoning needs
-- for canvas.voltageDominanceRule lives as a nested local inside
-- _recomputeAttributionRules below — its only caller — rather than here
-- at file scope, to stay under this file's 200-local ceiling.)

-- Which color (or, when genuinely ambiguous — see below — which SEQUENCE
-- of colors) a powered node should show, given attribution[nodeId] (the
-- set of currently-active sources actually reaching it — see
-- model/solver.lua's solveSourceAttribution) and each source's own
-- optional VOLTAGE (see _openPerSourceSettingsListMenu). Color belongs to
-- each individual source (_colorForSource above), so two sources sharing a
-- voltage can each show their own.
-- nodeStates (optional, defaults to {}) is this combination's own solved
-- "powered"/"unpowered" state per node — needed only to look up an
-- attribution rule's condition match; every existing caller that doesn't
-- care about rules (e.g. a hand-built test canvas) can omit it and falls
-- straight through to the voltage heuristic below, unchanged.
--
-- A node reached by exactly one active source shows that source's own
-- color (falling back to the system-wide default powered color if it has
-- no voltage registered). A node reached by TWO OR MORE at once (an
-- un-isolated tie, e.g. a bus-tie relay left closed with both sides live,
-- or a single "gate"-role node whose two real-world terminals are fed by
-- different sources while it's open — see model/solver.lua's own comment)
-- first asks whether a learned/locked attribution rule actually covers
-- this exact combination (_attributionRuleWinner) — evidence straight
-- from a painted snapshot beats a structural assumption. Only when no
-- rule covers it does this fall back to picking the single highest-
-- voltage contributor's color outright, as long as every contributor's
-- voltage is actually known — a real higher-voltage source would
-- genuinely dominate/back-feed a lower one, though this is exactly the
-- assumption that can be WRONG for the single-shared-node case above
-- (see _aiColorAttributionConfidence, which scores this fallback as
-- unconfident for precisely that reason). Contributors tied at the top
-- voltage show their one shared color, or, when they have different colors,
-- all of those colors as a SEQUENCE. When some contributor's voltage is
-- UNSET this stays genuinely unknowable — that source's real color can't be
-- derived, so this returns every contributor's color as a SEQUENCE
-- instead of a single color — the caller threads this through
-- applySolvedColors as-is, and the draw functions render a sequence as an
-- alternating dash pattern rather than a flat fill, precisely because
-- there's no principled single answer.
local function _colorForPoweredNode(nodeId, attribution, canvas, defaultColor, nodeStates)
    nodeStates = nodeStates or {}
    local contributingIds = attribution[nodeId]
    if not contributingIds or next(contributingIds) == nil then return defaultColor end

    local sortedIds = {}
    for id in pairs(contributingIds) do table.insert(sortedIds, id) end
    table.sort(sortedIds)

    if #sortedIds == 1 then
        return _colorForSource(canvas, _findSourceEntity(canvas, sortedIds[1]), defaultColor)
    end

    local winnerId = _attributionRuleWinner(canvas, nodeId, nodeStates)
    if winnerId then
        return _colorForSource(canvas, _findSourceEntity(canvas, winnerId), defaultColor)
    end

    local colors, allHaveVoltage, maxVoltage = {}, true, -math.huge
    for _, id in ipairs(sortedIds) do
        local entity = _findSourceEntity(canvas, id)
        local voltage = entity and entity.voltage
        table.insert(colors, _colorForSource(canvas, entity, defaultColor))
        if not voltage then
            allHaveVoltage = false
        elseif voltage > maxVoltage then
            maxVoltage = voltage
        end
    end

    if allHaveVoltage then
        local topColors = {}
        for _, id in ipairs(sortedIds) do
            local entity = _findSourceEntity(canvas, id)
            if entity.voltage == maxVoltage then
                local color = _colorForSource(canvas, entity, defaultColor)
                local seen = false
                for _, c in ipairs(topColors) do
                    if _relays.sameColor(c, color) then seen = true end
                end
                if not seen then table.insert(topColors, color) end
            end
        end
        return #topColors == 1 and topColors[1] or topColors
    end

    return colors -- a sequence (length 2+) -- see this function's own comment
end

local function _solveCurrentSchematic()
    local canvas = _findSchematicCanvas()
    if not canvas then return nil end
    canvas._sourceLimits = nil
    local componentTypes = _buildComponentTypeMap(canvas)
    if next(componentTypes) == nil then return nil end
    local medium = _currentMedium()

    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))

    -- Which liquid pipes could plausibly have standing fluid in them right
    -- now -- model/fluid.lua's own wetWires (a dead stub off a wet manifold
    -- still counts, same as the live simulation's own hasFluid treats it --
    -- see that function's own comment) plus any pump/ejector route, the same
    -- ones _fluidTick's live simulation drains/pressurizes by. solve() below
    -- has no concept of "this wire only carries anything flowing downhill"
    -- (it's deliberately medium-agnostic -- see model/solver.lua's own
    -- header), so left alone it would color an uphill, unpumped, never-wet
    -- run as if fed just because it's wired up at all; the wire loop further
    -- down overrides exactly those back to unpowered gray. nil on anything
    -- but a PIPE system -- the override never applies there, see that same
    -- loop.
    local fluidReachable = nil
    if canvas.connectorNoun == "PIPE" then
        _relief.sealShut(canvas.elements, graph)
        local conducting, stores, offSources, pressures = _fluidFlowInputs(canvas, componentTypes)
        local flow = ModelFluid.computeFlow(graph, canvas.wires, conducting, offSources, pressures, stores)
        fluidReachable = {}
        for wireId in pairs(flow.wetWires) do fluidReachable[wireId] = true end
        -- A pump (or the ejector it drives) moves fluid on its own pressure,
        -- not gravity -- any pipe on one of its routes counts as reachable
        -- regardless of which way it's marked, same as the live simulation's
        -- own w.pumpedDirection override (model/fluid.lua's step()).
        for _, pump in ipairs(flow.pumps) do
            for link in pairs(pump.delivery) do fluidReachable[link.edge.id] = true end
            for link in pairs(pump.suction) do fluidReachable[link.edge.id] = true end
            for _, ejector in ipairs(pump.ejectors) do
                for link in pairs(ejector.discharge) do fluidReachable[link.edge.id] = true end
                for link in pairs(ejector.suction) do fluidReachable[link.edge.id] = true end
            end
        end
    end

    local sourceStates = _currentSourceStates(canvas, componentTypes)
    local gateStates = _currentGateStates(canvas, componentTypes)
    -- Relays (BUS TIE) join gateStates as already decided: as this
    -- combination's own snapshot paints them, else per their learned logic.
    local signature = gdsGui_schematic_computeSignature(canvas.name)
    gateStates = _relays.addStates(canvas, graph, gateStates, sourceStates, _relays.deducedBySignature[signature])
    local pressureLimits = _relief.settle(canvas.elements, graph, sourceStates, gateStates,
        _regulator.apply(canvas.elements, graph),
        function(id) local source = _findSourceEntity(canvas, id); return source and _fireBottle.psi(source) end)

    -- A "gate"-role node the user operates directly (gateStates already
    -- has an entry for it, via _currentGateStates) is ALWAYS passed to
    -- solveWithRules as a lockedGateStates entry — a user's own switch
    -- position is ground truth, never second-guessed by a learned rule,
    -- even if one happens to exist for that same id. Only a gate with NO
    -- direct user control (a relay/element-kind gate — see canvas.rules'
    -- own comment above _recomputeGateRules) is left for its rule, if any,
    -- to decide every iteration. Plain solve() is still used whenever no
    -- rule exists at all yet (canvas.rules empty) — same Phase 1 behavior,
    -- unchanged, until there's actually something for Phase 4 to feed back.
    local nodeStates
    local oscillatingIds = {}
    -- Every gate's FINAL open/closed position (direct control positions,
    -- same as gateStates, plus whatever a rule decided for a relay) — kept
    -- separately from gateStates itself since a relay's entry only exists
    -- on solveWithRules' own result, not on the plain lockedGateStates this
    -- function passes in. Used below by the wire loop's open-gate anchor
    -- check, which needs EVERY gate's real position, not just the
    -- directly-controlled ones.
    local finalGateStates = gateStates
    if canvas.rules and next(canvas.rules) ~= nil then
        local rulesByGate = {}
        for gateId, rule in pairs(canvas.rules) do
            if rule and (rule.status == "learned" or rule.status == "locked") and not gateStates[gateId] then
                rulesByGate[gateId] = rule
            end
        end
        local result = ModelSolver.solveWithRules(graph, sourceStates, gateStates, rulesByGate)
        nodeStates = result.nodeStates
        finalGateStates = result.gateStates
        if not result.converged then
            for _, id in ipairs(result.oscillating) do oscillatingIds[id] = true end
        end
    else
        nodeStates = ModelSolver.solve(graph, sourceStates, gateStates)
    end

    -- Which active source(s) actually reach each powered node — see
    -- _colorForPoweredNode's own comment. Purely a display/coloring
    -- concern layered on top of nodeStates above, never consulted by the
    -- logical powered/unpowered vocabulary itself (deduction, rule
    -- learning, solveWithRules' own feedback loop are all untouched by
    -- this — a node is still simply "powered" or "unpowered" to all of
    -- them, exactly as before per-source colors existed).
    local attribution = ModelSolver.solveSourceAttribution(graph, sourceStates, gateStates)
    -- Read back by schematicElementSensedVoltage; nil with no regulator or relief
    -- valve, when every source reaches everything at its full pressure.
    canvas._sourceLimits = pressureLimits
        and ModelSolver.solveSourceLimits(graph, sourceStates, gateStates, pressureLimits) or nil

    -- A node with no settled answer (see oscillatingIds above) is left out
    -- entirely — resolveColor falls through to that entity's own flat
    -- defaultColor tier rather than painting an arbitrary guess for a gate
    -- Phase 4 couldn't actually resolve.
    _relays.updateSprites(canvas, finalGateStates)
    local result = { elements = {}, wires = {}, controls = {} }
    -- An element's/control's own body; a wire uses _colorForPoweredNode directly,
    -- so a source's own wires still show every source sharing them.
    local function bodyColor(id)
        if attribution[id] and _sourceKeepsOwnColor(canvas, id, attribution[id]) then
            return _colorForSource(canvas, _findSourceEntity(canvas, id), medium.style.powered)
        end
        return _colorForPoweredNode(id, attribution, canvas, medium.style.powered, nodeStates)
    end
    for _, e in ipairs(canvas.elements) do
        local state = nodeStates[e.id]
        if state and not oscillatingIds[e.id] then
            -- An open relay's body reads gray, same as an open switch below.
            local isOpenGate = componentTypes[e.id] == "gate" and finalGateStates[e.id] ~= "closed"
            result.elements[e.id] = (state == ModelSolver.POWERED and not isOpenGate)
                and bodyColor(e.id)
                or medium.style.unpowered
        end
    end
    for _, c in ipairs(canvas.controls) do
        local state = nodeStates[c.id]
        if state and not oscillatingIds[c.id] then
            -- A "gate"-role control (SWITCH, ...) in its OPEN position, or a
            -- "source"-role control (GENERATOR, ...) that's switched OFF,
            -- always reads as the flat unpowered gray, even though solve()
            -- itself still marks it POWERED when its input terminal is
            -- genuinely hot (see solver.lua's own comment — that's correct
            -- physics, kept for the logical powered/unpowered vocabulary
            -- deduction/rule-learning reason over). This is purely the
            -- display override: an open switch's/off generator's own body
            -- shows its own OFF state, not whatever's live on the wire
            -- feeding it: ON/CLOSED still takes its color from the
            -- highest-voltage source reaching it, same as any other
            -- powered node, via _colorForPoweredNode below.
            local isOpenGate = componentTypes[c.id] == "gate" and not _isActivePosition(c)
            local isOffSource = componentTypes[c.id] == "source" and not sourceStates[c.id]
            -- A multi-pole switch (DPST) carries separate circuits, so no
            -- one color could describe its body — it always reads gray,
            -- powered or not; its wires show each pole's own color.
            local isMultiPole = graph.nodes[c.id] and graph.nodes[c.id].poles
            result.controls[c.id] = (state == ModelSolver.POWERED and not isOpenGate and not isOffSource and not isMultiPole)
                and bodyColor(c.id)
                or medium.style.unpowered
        end
    end
    -- A gas DUCT has no fluid-pressure model of its own (model/fluid.lua's
    -- step() only ever runs for a PIPE system -- see _pipes.hasFlow's own
    -- comment in schematic_gdsGuiLib.lua), so nothing else ever sets a DUCT
    -- wire's own pumpedDirection/leaking/leakPressure -- the flow-animation
    -- and leak-spray/puff draw passes there read those exact three fields
    -- regardless of medium, so the wire loop below sets them for a DUCT
    -- wire too, right where feedId (which end is actually feeding it) is
    -- already being worked out anyway. The dead-end/leak CRITERIA itself
    -- (ductConducting/ModelFluid.conducts/ModelFluid.pipesOnNode) is the
    -- exact same one a liquid PIPE's own leakNodes uses, not a separate
    -- lookalike -- ductConducting comes from the very same
    -- _fluidFlowInputs() a PIPE system's own computeFlow call above is fed
    -- from, so a valve/manifold reads as conducting (or not) by identical
    -- rules whether the path behind it carries liquid or gas.
    local isDuct = canvas.connectorNoun == "DUCT"
    local ductConducting, ductPipesOnNode
    if isDuct then
        ductConducting = _fluidFlowInputs(canvas, componentTypes)
        ductPipesOnNode = ModelFluid.pipesOnNode(graph)
    end
    -- The highest PRESSURE among the source(s) attribution already says
    -- reach nodeId -- same dominance tie-break _colorForPoweredNode's own
    -- comment describes, just pulling a number (entity.voltage) instead of
    -- a color, for the leak-puff draw's own intensity scaling.
    local function maxPressureReaching(nodeId)
        local ids = attribution[nodeId]
        if not ids then return nil end
        local best
        for id in pairs(ids) do
            local entity = _findSourceEntity(canvas, id)
            local psi = entity and tonumber(_fireBottle.psi(entity))
            local limits = canvas._sourceLimits and canvas._sourceLimits[nodeId]
            if psi and limits then psi = math.min(psi, limits[id] or psi) end
            if psi and (not best or psi > best) then best = psi end
        end
        return best
    end

    _actuator.updateSprites(canvas, maxPressureReaching)
    _thermalDisc.updateSprites(canvas, attribution)
    _airOutlet.updateFlow(canvas, attribution)
    _cabin.sense(canvas, maxPressureReaching)

    -- A wire is live only when one of its ends actually feeds power into
    -- it (ModelSolver.wireFeed), and takes that end's color. Being reached
    -- isn't enough: an open switch/pole or an off source is marked powered
    -- when power arrives at it but passes none on, and a diode feeds only
    -- its exit side — so a wire past an open contact, or on a diode's
    -- blocked side, reads dead unless its other end is live on its own.
    -- A relay's command wire (graph.signalWires) isn't a power edge, so it
    -- gets no predicted color and keeps its own default.
    for _, w in ipairs(canvas.wires) do
        if not oscillatingIds[w.fromElementId] and not oscillatingIds[w.toElementId] then
            local feedId = ModelSolver.wireFeed(graph, w.id, nodeStates, finalGateStates, sourceStates)
            if feedId then
                result.wires[w.id] = _colorForPoweredNode(feedId, attribution, canvas, medium.style.powered, nodeStates)
            elseif feedId == false then
                result.wires[w.id] = medium.style.unpowered
            end
            -- A liquid pipe marked with an explicit up/downhill gravityDirection
            -- that gravity (and no running pump) can't actually reach right
            -- now -- see fluidReachable above. A level run (gravityDirection nil) is
            -- untouched: it was never part of gravity's own feeding graph to
            -- begin with, so it keeps whatever solve() predicted above.
            if fluidReachable and w.gravityDirection and not fluidReachable[w.id] then
                result.wires[w.id] = medium.style.unpowered
            end
            if isDuct then
                if feedId then
                    local flowFromId = ModelSolver.wireFlowFrom(graph, w.id, nodeStates, feedId)
                    w.pumpedDirection = (flowFromId == w.fromElementId) and "forward" or "reverse"
                    -- The end fluid is heading TOWARD -- the one flowFromId
                    -- ISN'T -- is where a dead end (and so a leak) would
                    -- sit, same "whichever side it's heading toward" rule
                    -- _pipes.leakOutputPoint's own comment gives.
                    local farId = (flowFromId == w.fromElementId) and w.toElementId or w.fromElementId
                    local farConducts = graph.nodes[farId] and ModelFluid.conducts(graph.nodes[farId], ductConducting)
                    w.leaking = farConducts and ductPipesOnNode[farId] == 1
                    w.leakPressure = w.leaking and maxPressureReaching(farId) or nil
                else
                    w.pumpedDirection, w.leaking, w.leakPressure = nil, false, nil
                end
            end
        end
    end
    canvas._ventingBottles = isDuct and _fireBottle.findVenting(canvas, attribution) or nil
    return result
end

-- Re-solves and re-applies predicted colors for whatever combination
-- mainCanvas is currently on — called once after a system loads, and after
-- PREV/NEXT lands on a combination with no captured snapshot (see
-- schematicCombPrevPressed/NextPressed below). Safe to call even when
-- there's nothing to solve (_solveCurrentSchematic returns nil) or when a
-- snapshot already covers this combination — applySolvedColors only ever
-- writes the predictedColor tier, which resolveColor consults strictly
-- below an authored snapshot, so this can't override one.
local function _applySolvedColorsToCurrentCombination()
    gdsGui_schematic_applySolvedColors("mainCanvas", _solveCurrentSchematic())
end

-- Forward-declared (defined/assigned below, near _recomputeGateRules/
-- _recomputeAttributionRules) purely so schematicCanvasChanged just below
-- can call it — a plain "local function" there would textually postdate
-- this point, putting it out of lexical scope for THIS closure specifically
-- (globals don't care about definition order, but this is a local upvalue).
-- Same single-local cost either way, just split across two statements.
local _recomputeDeducedGateStates

-- Resolved by name via _G[...] from gdsGui_schematic's _notifyChanged, the
-- same string-callback pattern used for buttons/scrollbars elsewhere in this
-- app. mainCanvas.onChange is wired to this name in love.load() — fires on
-- every discrete design-mode edit (drag committed, element/wire/control
-- added/deleted/renamed, color picked, etc.), so this is the single hot-path
-- source of _schematicDirty. Defined here (rather than back where
-- _schematicDirty/_requestSchematicSave live) specifically so
-- _applySolvedColorsToCurrentCombination is already in lexical scope —
-- schematicCanvasChanged is a global (resolved by name, so WHERE it's
-- defined never matters for callers), but the identifiers inside its own
-- body still resolve lexically at parse time, same as any other function.
function schematicCanvasChanged()
    -- A deleted bus tie takes its command switch with it.
    local canvas = _findSchematicCanvas()
    if canvas then _relays.removeOrphanSwitches(canvas) end
    -- A design-mode edit (wire drawn, element/control added, componentType
    -- changed via a re-placement, etc.) can change what the graph itself
    -- looks like, not just a control's position — the per-frame poll in
    -- love.update() only re-solves on a control id/detentIndex/numDetents
    -- change (see _schematicCombControlsChanged), which misses a wire or
    -- element being added/removed with every control left untouched. This
    -- is the one hook that already fires for every such edit, so it's the
    -- right place to also keep predicted colors in sync — safe to call even
    -- when there's nothing to solve yet (see _applySolvedColorsToCurrentCombination).
    _applySolvedColorsToCurrentCombination()
    -- The AI panel's confidence score is driven by canvas.rules/
    -- attributionRules, which are only ever rebuilt by
    -- _recomputeDeducedGateStates (see its own comment) — without this
    -- call here, adding/removing an element/control/wire left every
    -- existing rule's confidence stale (still scored off evidence that,
    -- for a structural edit, was just invalidated — element/wire/control
    -- deletion also wipes canvas.snapshots outright, see e.g.
    -- gdsGui_schematic_internal_onElementEditChosen's DELETE branch).
    _recomputeDeducedGateStates()
    _relays.checkLogic = true -- a new switch position or relay may need logic set
    -- A CONTROLLER's own RATE property is edited through this exact
    -- PROPERTIES-menu SAVE path (schematicElementPropertiesSaved, wired to
    -- fire this hook same as every other design-mode edit) -- re-deriving
    -- the live shimmer pace here, rather than only at _openSystemIntoCanvas
    -- time, is what makes typing a new RATE visibly change the pacing right
    -- away instead of only on the next system re-open. A no-op off a non-
    -- PRESSURIZATION canvas -- see _refreshPressurizationFlowPace's own comment.
    _refreshPressurizationFlowPace()
    _requestSchematicSave()
end

-- True if ANY element/control on canvasName is currently showing a
-- predictedColor rather than an authored snapshot or flat default (see
-- gdsGui_schematic_isColorPredicted) — i.e. the combination readout's
-- "(predicted)" suffix (Phase 5, see the love.update() poll below) should
-- show. Only meaningful when the combination has no exact snapshot of its
-- own (resolveColor's tier 1/2 always win over tier 2.5 anyway), but cheap
-- enough to just check outright rather than duplicate that tier logic here.
local function _currentCombinationHasPredictedColor(canvasName, signature)
    local canvas = _findSchematicCanvas()
    if not canvas then return false end
    for _, e in ipairs(canvas.elements) do
        if gdsGui_schematic_isColorPredicted(canvasName, "element", e.id, signature) then return true end
    end
    for _, c in ipairs(canvas.controls) do
        if gdsGui_schematic_isColorPredicted(canvasName, "control", c.id, signature) then return true end
    end
    return false
end

-- Reverse-maps one snapshot's painted colors back into {id -> "powered"|
-- "unpowered"} for every graph node, via an exact-match lookup against the
-- CURRENT medium's own style -- the same colors _solveCurrentSchematic
-- writes forward. A color that doesn't exactly match either style entry (a
-- manual pick that isn't flat gray/yellow) simply has no entry, same as a
-- node the snapshot's buckets never mention -- model/learner.lua's
-- inferGate already treats a missing/unmatched state as no evidence
-- rather than guessing.
local function _stateForColor(color)
    if not color then return nil end
    for state, styleColor in pairs(_currentMedium().style) do
        if color[1] == styleColor[1] and color[2] == styleColor[2]
           and color[3] == styleColor[3] and color[4] == styleColor[4] then
            return state
        end
    end
    return nil
end

local function _snapshotToNodeStates(snapshot, graph)
    local nodeStates = {}
    for id in pairs(graph.nodes) do
        local color = (snapshot.elements and snapshot.elements[id]) or (snapshot.controls and snapshot.controls[id])
        local state = _stateForColor(color)
        if state then nodeStates[id] = state end
    end
    return nodeStates
end

-- Reconstructs ONE already-captured snapshot's own gateStates/sourceStates
-- straight off its signature key (gdsGui_schematic_parseSignature) rather
-- than canvas.controls' CURRENT detentIndex, which may have moved on
-- since this snapshot was taken. Unlike a relay's open/closed position
-- (which model/learner.lua's inferGate has to deduce from context because
-- nothing records it directly), every control's position at capture time
-- IS recorded, in the signature itself -- no deduction needed here, just
-- parsing. A control missing from the signature (added to the schematic
-- after this snapshot was captured) falls back to solve()'s own safe
-- default (open/off), same as a gate with no gateStates entry at all.
local function _pastGateAndSourceStates(canvas, graph, signature)
    local detentById = gdsGui_schematic_parseSignature(signature)
    local controlById = {}
    for _, c in ipairs(canvas.controls) do controlById[c.id] = c end

    local gateStates, sourceStates = {}, {}
    for id, node in pairs(graph.nodes) do
        if node.role == "gate" or node.role == "source" then
            local control = controlById[id]
            if control then
                local detentIndex = detentById[id]
                local isActive = detentIndex ~= nil
                    and _isActivePosition({ positions = control.positions, detentIndex = detentIndex, spritePaths = control.spritePaths })
                if node.role == "gate" then
                    gateStates[id] = isActive and "closed" or "open"
                else
                    sourceStates[id] = isActive or false
                end
            elseif node.role == "source" then
                sourceStates[id] = true -- element-kind source: always on when present, same as _currentSourceStates
            end
        end
    end
    return gateStates, sourceStates
end

-- _pastGateAndSourceStates plus every relay's position for that snapshot:
-- as its own paint shows it, else per the learned relay logic.
function _relays.pastStates(canvas, graph, signature)
    local gateStates, sourceStates = _pastGateAndSourceStates(canvas, graph, signature)
    gateStates = _relays.addStates(canvas, graph, gateStates, sourceStates,
        _relays.deducedBySignature[signature], gdsGui_schematic_parseSignature(signature))
    return gateStates, sourceStates
end

-- Rebuilds _relays.rules (each relay's logic as the user set it — see
-- _relays.openLogicGrid) and _relays.deducedBySignature: a relay's position
-- in each captured snapshot, from how its body is painted there
-- (model/relay.lua's deduce). That only ever decides the snapshot's own
-- combination; every other combination is predicted from the set logic.
-- While one relay is sensed, the others sit at their own painted positions.
function _relays.recompute(canvas, graph)
    _relays.deducedBySignature, _relays.rules = {}, {}
    _relays.markLinkedParts(canvas)
    for _, e in ipairs(canvas.elements) do
        if e.relayLogic and e.componentType == "gate" and _relays.signalTerminal(e) then _relays.rules[e.id] = e.relayLogic end
    end
    if #_relays.list(canvas, graph) == 0 then return end
    local voltages = _relays.sourceVoltages(canvas)
    for signature, snapshot in pairs(canvas.snapshots) do
        local gateStates, sourceStates = _pastGateAndSourceStates(canvas, graph, signature)
        for id, state in pairs(_relays.statesFromPaint(canvas, snapshot.elements, snapshot.controls)) do
            gateStates[id] = state
        end
        local deduced = {}
        for _, relay in ipairs(_relays.list(canvas, graph, gdsGui_schematic_parseSignature(signature))) do
            local senseA, senseB = _relays.model.senseInputs(graph, sourceStates, gateStates, relay, voltages)
            local painted = (snapshot.elements and snapshot.elements[relay.id]) or (snapshot.controls and snapshot.controls[relay.id])
            deduced[relay.id] = _relays.model.deduce(_relays.bodyState(canvas, painted), senseA, senseB)
        end
        _relays.deducedBySignature[signature] = deduced
    end
end

-- For one already-captured snapshot, re-solves source attribution under
-- THAT snapshot's own combination (_pastGateAndSourceStates above), then
-- for every node GENUINELY ambiguous there (_isGenuinelyColorAmbiguous —
-- a node merely tied at its top voltage isn't worth a word: the painted
-- color would match every tied contributor's identical registered color
-- at once, correctly skipped below as inconclusive, so there's nothing
-- real to learn from it), checks whether the snapshot's own painted color
-- exactly matches exactly one contributor's own color (see
-- _colorForSource). An exact, UNIQUE match is a positive "this source
-- actually explains this node" example; no match, or a match shared by
-- two or more contributors that happen to share the same registered
-- color, is inconclusive and skipped — same "never guess" discipline
-- model/learner.lua's own _tryConditionSet contradiction handling follows
-- for gate rules.
-- Returns {nodeId -> sourceId} for this one snapshot.
local function _deduceAttributionWinnersForSnapshot(canvas, graph, signature, snapshot)
    local gateStates, sourceStates = _relays.pastStates(canvas, graph, signature)
    local attribution = ModelSolver.solveSourceAttribution(graph, sourceStates, gateStates)

    local winners = {}
    for nodeId, contributingIds in pairs(attribution) do
        if _isGenuinelyColorAmbiguous(canvas, contributingIds) then
            local paintedColor = (snapshot.elements and snapshot.elements[nodeId]) or (snapshot.controls and snapshot.controls[nodeId])
            if paintedColor then
                local matchedId, matchCount = nil, 0
                for id in pairs(contributingIds) do
                    local entity = _findSourceEntity(canvas, id)
                    local color = entity and entity.voltage and _colorForSource(canvas, entity)
                    if color and color[1] == paintedColor[1] and color[2] == paintedColor[2]
                       and color[3] == paintedColor[3] and (color[4] or 1) == (paintedColor[4] or 1) then
                        matchedId, matchCount = id, matchCount + 1
                    end
                end
                if matchCount == 1 then winners[nodeId] = matchedId end
            end
        end
    end
    return winners
end

-- Deduced gate states (open/closed/unknown), per already-captured snapshot
-- signature -- keyed off each snapshot's OWN painted colors via
-- model/learner.lua's inferGate, not off whatever control the app thinks
-- drives the gate (contrast _currentGateStates above, which only knows
-- about a gate the user operates directly). This is what will eventually
-- let a relay nothing in the UI sets directly still get a learned rule
-- (Phase 3). Purely a derived, in-memory cache -- never a system-record
-- field, never persisted (recomputing from the snapshots that are already
-- saved is cheap and avoids yet another JSON-export gap, see the plan's
-- "persist deduced gate states?" open question) -- rebuilt wholesale by
-- _recomputeDeducedGateStates after every snapshot commit and after a
-- system loads.
local _deducedGateStatesBySignature = {}

-- canvas.rules[gateId] = a model/learner.lua rule table (see
-- findSimplestRule), or {status="noRule"} -- always an explicit entry for
-- every "gate"-role node, same "never omit, always say what's known"
-- convention as _deducedGateStatesBySignature above. A rule the user has
-- LOCKED (Phase 5's eventual confirm/lock action -- see _lockGateRule
-- below) is the one entry this never overwrites: relearning only ever
-- replaces a rule the learner itself produced, never one a person
-- confirmed. Unlike _deducedGateStatesBySignature, canvas.rules IS
-- persisted (sys.rules, see _captureCurrentSystemFromCanvas/
-- _openSystemIntoCanvas) -- a lock is a user decision, not something
-- cheaply re-derivable from the snapshots alone.
--
-- Builds each gate's training examples from every captured snapshot whose
-- deduced state for that gate isn't "unknown" (see
-- _deducedGateStatesBySignature), paired with that same snapshot's own
-- painted node states as the pool of candidate explanatory conditions
-- (every other graph node, sorted by id for a deterministic candidate
-- order -- sense-linked-first ordering per the plan's R4 is a seam left
-- for whenever that optional feature is actually built, not wired here).
local function _recomputeGateRules(canvas, graph)
    canvas.rules = canvas.rules or {}

    local examplesByGate = {}
    for signature, snapshot in pairs(canvas.snapshots) do
        local gateStates = _deducedGateStatesBySignature[signature]
        if gateStates then
            local nodeStates = _snapshotToNodeStates(snapshot, graph)
            for gateId, state in pairs(gateStates) do
                if state ~= ModelLearner.UNKNOWN then
                    examplesByGate[gateId] = examplesByGate[gateId] or {}
                    table.insert(examplesByGate[gateId], { nodeStates = nodeStates, result = state })
                end
            end
        end
    end

    -- A relay's logic is learned separately (_relays.recompute).
    local relayIds = _relays.idSet(canvas)
    for id in pairs(relayIds) do canvas.rules[id] = nil end
    for id, node in pairs(graph.nodes) do
        if node.role == "gate" and not relayIds[id] then
            local existing = canvas.rules[id]
            if not (existing and existing.status == "locked") then
                local candidateIds = {}
                for otherId in pairs(graph.nodes) do
                    if otherId ~= id then table.insert(candidateIds, otherId) end
                end
                table.sort(candidateIds)
                canvas.rules[id] = ModelLearner.findSimplestRule(id, examplesByGate[id] or {}, candidateIds)
            end
        end
    end
end

-- Confirms a gate's current rule as user-verified, so future relearning
-- (_recomputeGateRules above) never touches it again. No-op if the gate
-- has no learned rule yet (nothing to lock) — mirrors _recomputeGateRules'
-- own skip condition exactly, so a caller can't lock a rule that wasn't
-- actually "learned".
local function _lockGateRule(canvas, gateId)
    local rule = canvas.rules and canvas.rules[gateId]
    if rule and rule.status == "learned" then rule.status = "locked" end
end

-- Every combination in the ENTIRE combination space (captured or not)
-- where the global voltage-dominance hypothesis is even testable at all —
-- at least one node is genuinely ambiguous (_isGenuinelyColorAmbiguous)
-- AND not forced to a flat, unattributed display (an open gate's or off
-- source's own body always shows plain gray regardless of attribution —
-- see _aiColorAttributionConfidence's own short-circuits — so painting
-- one of those never actually asserts a color there is anything to learn
-- from). Brute-force enumerated, one model/solver.lua solve per
-- combination — fine for the small control counts this was written
-- against, but a REAL diagram's combination space is the product of every
-- control's own detent count, so it grows exponentially with how many
-- controls exist: a few hundred thousand combinations (a perfectly normal
-- count for a large diagram, nothing exotic) made this take upwards of
-- 30 SECONDS, synchronously, on the very thread the UI itself runs on.
-- maxCombos bails out (returns nil — same "absence means not known yet"
-- convention as everywhere else in this model layer, and every caller
-- already has an `or 1`/nil-safe fallback for exactly this) rather than
-- ever walking a space that large. Previously called unconditionally from
-- _recomputeAttributionRules (so EVERY edit — a control flipped, a wire
-- added — paid this cost even with the AI panel closed and nobody
-- looking at the number at all); now only ever called lazily from
-- _computeAiPanelStats, which is itself throttled to at most twice a
-- second AND only runs while that panel is actually open — so a normal
-- edit never pays this at all any more, and the one case that still can
-- (the panel open, mid-edit) is capped to a bounded, no-longer-exponential
-- worst case instead of an unbounded one.
-- Global, not local — this file is already at Lua's 200-top-level-local
-- ceiling (see _LEARN_SCHEMATIC_RAW's own comment on the same
-- constraint), and this function's one caller works just as well through
-- a global lookup.
function _teachableCombosTotal(canvas, graph, maxCombos)
    maxCombos = maxCombos or 5000
    local sortedIds, numDetentsById = {}, {}
    local spaceSize = 1
    for _, c in ipairs(canvas.controls) do
        table.insert(sortedIds, c.id)
        numDetentsById[c.id] = c.numDetents
        spaceSize = spaceSize * math.max(1, c.numDetents)
    end
    if spaceSize > maxCombos then return nil end

    local componentTypes = {}
    for id, node in pairs(graph.nodes) do componentTypes[id] = node.role end

    local detents = {}
    for _, id in ipairs(sortedIds) do detents[id] = 0 end
    local total = 0
    while true do
        local gateStates, sourceStates = _gateAndSourceStatesForDetents(canvas, componentTypes, detents)
        gateStates = _relays.addStates(canvas, graph, gateStates, sourceStates, nil, detents)
        local attribution = ModelSolver.solveSourceAttribution(graph, sourceStates, gateStates)
        local teachable = false
        for nodeId, contributingIds in pairs(attribution) do
            if _isGenuinelyColorAmbiguous(canvas, contributingIds) then
                local node = graph.nodes[nodeId]
                local role = node.role
                local isOpenGate = (role == "gate" and gateStates[nodeId] ~= "closed")
                    or (role == "gatePole" and gateStates[node.gateOf] ~= "closed")
                local isOffSource = role == "source" and not sourceStates[nodeId]
                if not isOpenGate and not isOffSource then
                    teachable = true
                    break
                end
            end
        end
        if teachable then total = total + 1 end

        local i = #sortedIds
        while i >= 1 do
            local id = sortedIds[i]
            detents[id] = detents[id] + 1
            if detents[id] < numDetentsById[id] then break end
            detents[id] = 0
            i = i - 1
        end
        if i == 0 then break end
    end
    return total
end

-- canvas.attributionRules[nodeId] = a model/learner.lua attribution rule
-- (see findAttributionRule), or {status="noRule"} — same "always an
-- explicit entry for every node that's ever shown up ambiguous, never
-- touch a LOCKED one" shape as canvas.rules just above, just keyed by
-- ambiguous node instead of by gate, and sourced from
-- _deduceAttributionWinnersForSnapshot instead of inferGate. Also
-- persisted (sys.attributionRules — see _captureCurrentSystemFromCanvas/
-- _openSystemIntoCanvas) for the same reason: a lock is a user decision.
--
-- Also rebuilds canvas.voltageDominanceRule alongside the per-node table
-- above — the GLOBAL counterpart (model/learner.lua's
-- findVoltageDominanceRule): not keyed by node id at all, since it's
-- testing one single system-wide hypothesis ("the highest-voltage
-- contributor always wins") rather than learning a per-node mapping. Its
-- own .teachableTotal field is NOT set here — see _teachableCombosTotal's
-- own comment for why that's left to _computeAiPanelStats instead. The
-- rest draws from the exact same per-snapshot `winners` this function
-- already computes, just pooling every node's evidence together instead
-- of splitting it out by id, paired with whether that winner was the
-- single highest-voltage
-- contributor's own pick (nil when that pick isn't well-defined — some
-- contributor has no registered voltage, or the top voltage is tied
-- across 2+ of them, same conditions _isGenuinelyColorAmbiguous's own
-- "not allHaveVoltage"/"maxCount==1" checks test — every such case has no
-- single "the heuristic's pick" to compare the winner against at all, so
-- isn't informative about the global hypothesis either way). Purely a
-- derived, in-memory value, same as _deducedGateStatesBySignature's own
-- "cheap enough to just rebuild wholesale, never persisted" reasoning,
-- and never locked — there's no per-node rule to protect from relearning
-- here, just one yes/no hypothesis that either keeps holding or doesn't.
local function _recomputeAttributionRules(canvas, graph)
    canvas.attributionRules = canvas.attributionRules or {}

    local function singleHighestVoltageContributor(contributingIds)
        local highestId, highestVoltage, maxCount, allHaveVoltage = nil, -math.huge, 0, true
        for id in pairs(contributingIds) do
            local entity = _findSourceEntity(canvas, id)
            local voltage = entity and entity.voltage
            if not voltage then
                allHaveVoltage = false
            elseif voltage > highestVoltage then
                highestId, highestVoltage, maxCount = id, voltage, 1
            elseif voltage == highestVoltage then
                maxCount = maxCount + 1
            end
        end
        if not allHaveVoltage or maxCount ~= 1 then return nil end
        return highestId
    end

    local examplesByNode = {}
    local dominanceExamples = {}
    local confirmedDominanceSignatures = {}
    for signature, snapshot in pairs(canvas.snapshots) do
        local winners = _deduceAttributionWinnersForSnapshot(canvas, graph, signature, snapshot)
        if next(winners) ~= nil then
            local nodeStates = _snapshotToNodeStates(snapshot, graph)
            local gateStates, sourceStates = _relays.pastStates(canvas, graph, signature)
            local attribution = ModelSolver.solveSourceAttribution(graph, sourceStates, gateStates)

            -- One dominance example per SNAPSHOT, not per (node, snapshot)
            -- pair — every ambiguous node this one snapshot resolves a
            -- winner for is typically the SAME single real-world event
            -- (one generator backfeeding one bus) seen from several
            -- vantage points at once (a bus, the battery it backfeeds, the
            -- switch between them...), not independent confirmations.
            -- Counting each vantage point as its own example let a single
            -- busy capture saturate _AI_CONFIDENT_EXAMPLE_COUNT outright,
            -- reporting system-wide 100% certainty off one combination —
            -- collapsing them to one boolean per snapshot (AND across its
            -- own nodes: any contradiction anywhere in it voids the whole
            -- snapshot's vote) requires that many SEPARATE combinations be
            -- captured before the global rule can saturate, same
            -- discipline examplesByNode below already applies per node id.
            local sawConfirmed, sawContradicted = false, false
            for nodeId, sourceId in pairs(winners) do
                examplesByNode[nodeId] = examplesByNode[nodeId] or {}
                table.insert(examplesByNode[nodeId], { nodeStates = nodeStates, result = sourceId })

                local highestId = singleHighestVoltageContributor(attribution[nodeId])
                if highestId then
                    if sourceId == highestId then sawConfirmed = true else sawContradicted = true end
                end
            end
            if sawContradicted then
                table.insert(dominanceExamples, false)
            elseif sawConfirmed then
                table.insert(dominanceExamples, true)
                table.insert(confirmedDominanceSignatures, signature)
            end
        end
    end

    canvas.voltageDominanceRule = ModelLearner.findVoltageDominanceRule(dominanceExamples)
    -- teachableTotal is deliberately NOT set here — see _teachableCombosTotal's
    -- own comment for why computing it is left to whoever actually needs
    -- it (the AI panel), not paid unconditionally on every edit.
    -- Which captured combinations actually backed a "learned" verdict, by
    -- signature (converted to a combination NUMBER only at display time —
    -- _combinationIndexForDetents isn't in scope yet this early in the
    -- file) — so the AI panel can name them instead of just saying
    -- "confirmed elsewhere".
    canvas.voltageDominanceRule.confirmedSignatures = confirmedDominanceSignatures

    for nodeId, examples in pairs(examplesByNode) do
        local existing = canvas.attributionRules[nodeId]
        if not (existing and existing.status == "locked") then
            local candidateIds = {}
            for otherId in pairs(graph.nodes) do
                if otherId ~= nodeId then table.insert(candidateIds, otherId) end
            end
            table.sort(candidateIds)
            canvas.attributionRules[nodeId] = ModelLearner.findAttributionRule(examples, candidateIds)
        end
    end
    -- Prune entries for a node no longer in the graph at all (its element/
    -- control was deleted) — same spirit as the library's own
    -- _pruneUnreachableSnapshots, just for this table. A node that's
    -- simply stopped being ambiguous (circuit edited, still exists) keeps
    -- its stale rule rather than being pruned — harmless dead weight,
    -- since _attributionRuleWinner is only ever consulted for a node that
    -- IS currently ambiguous.
    for nodeId in pairs(canvas.attributionRules) do
        if not graph.nodes[nodeId] then canvas.attributionRules[nodeId] = nil end
    end
end

-- Confirms an ambiguous node's current attribution rule as user-verified
-- — same shape/reasoning as _lockGateRule above.
local function _lockAttributionRule(canvas, nodeId)
    local rule = canvas.attributionRules and canvas.attributionRules[nodeId]
    if rule and rule.status == "learned" then rule.status = "locked" end
end

-- True if rule is LOCKED and its verdict disagrees with deducedState (the
-- gate's actual position per THIS snapshot's own painted colors — see
-- model/learner.lua's inferGate). A merely "learned" (not yet confirmed)
-- rule never contradicts anything here — relearning already absorbs new
-- evidence for those every time (_recomputeGateRules); only a LOCKED rule
-- is a standing claim a fresh paint can actually break.
local function _ruleContradictsDeducedState(rule, nodeStates, deducedState)
    if not rule or rule.status ~= "locked" then return false end
    if deducedState == ModelLearner.UNKNOWN then return false end
    local matches = true
    for _, conditionId in ipairs(rule.conditionIds) do
        if nodeStates[conditionId] ~= rule.conditionStates[conditionId] then matches = false; break end
    end
    local predicted = (matches and rule.resultState == "closed") and "closed" or "open"
    return predicted ~= deducedState
end

-- Checked right after a snapshot commit (see captureSchematicSnapshot/
-- schematicSnapshotConflictResolved) — this is Phase 5's "contradiction
-- flagging": a fresh paint for a combination can reveal that a gate's
-- LOCKED rule (a user-confirmed claim, never silently relearned — see
-- _recomputeGateRules) no longer actually holds. Returns the first broken
-- gate's id, or nil if nothing contradicts.
local function _findLockedRuleContradiction(canvas, graph, signature)
    local snapshot = canvas.snapshots[signature]
    local deducedStates = _deducedGateStatesBySignature[signature]
    if not snapshot or not deducedStates then return nil end
    local nodeStates = _snapshotToNodeStates(snapshot, graph)
    for gateId, rule in pairs(canvas.rules or {}) do
        if _ruleContradictsDeducedState(rule, nodeStates, deducedStates[gateId]) then return gateId end
    end
    return nil
end

-- Shared by both snapshot-commit sites below: re-finds a contradiction
-- against a LOCKED rule for whatever combination mainCanvas is now showing,
-- and surfaces it as a one-shot informational notice (never blocking the
-- commit itself — the paint already happened; this only tells the user
-- their locked rule's claim just got disproven, so they can revisit it via
-- DESIGN ACTIONS > GATE RULES).
local function _flagLockedRuleContradictionIfAny(canvasName)
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    local componentTypes = _buildComponentTypeMap(canvas)
    if next(componentTypes) == nil then return end
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))
    local signature = gdsGui_schematic_computeSignature(canvasName)
    local brokenGateId = _findLockedRuleContradiction(canvas, graph, signature)
    if brokenGateId then
        local labelsById = _labelsByIdForCanvas(canvas)
        gdsGui_schematic_openMenu(canvasName,
            "This paint contradicts the locked rule for " .. (labelsById[brokenGateId] or brokenGateId) .. ".",
            { "OK" }, "schematicRuleContradictionDismissed", nil)
    end
end

-- Plain-English description of one gate's rule, e.g. "G1 is closed when
-- BUS A is powered" — reusing each referenced node's own display label
-- (falling back to its bare id when no label is known) so this reads
-- using the same names already painted on the schematic, not internal
-- ids. Pure/testable on its own: takes plain lookup tables, never touches
-- canvas/globApp directly (see _labelsByIdForCanvas below for the
-- live-canvas adapter that builds labelsById).
local function _formatRuleText(gateId, rule, labelsById)
    labelsById = labelsById or {}
    local function labelFor(id) return labelsById[id] or id end
    if not rule or (rule.status ~= "learned" and rule.status ~= "locked") then
        return labelFor(gateId) .. ": no rule learned yet"
    end
    local clauses = {}
    for _, conditionId in ipairs(rule.conditionIds) do
        table.insert(clauses, labelFor(conditionId) .. " is " .. rule.conditionStates[conditionId])
    end
    return labelFor(gateId) .. " is " .. rule.resultState .. " when " .. table.concat(clauses, " and ")
end

-- Plain-English description of one ambiguous node's attribution rule —
-- same shape/reasoning as _formatRuleText above, except the rule's
-- vocabulary is an explicit condition-state -> winner MAPPING rather than
-- a single clause (see model/learner.lua's findAttributionRule), so every
-- entry in the mapping becomes its own clause, e.g. "BUS_1 is powered ->
-- GENR_1; BUS_1 is unpowered -> BATT_2". Each mapping key is the same
-- "state1|state2|..." format model/learner.lua's buildConditionKey
-- produces, aligned positionally with rule.conditionIds.
local function _formatAttributionRuleText(nodeId, rule, labelsById)
    labelsById = labelsById or {}
    local function labelFor(id) return labelsById[id] or id end
    if not rule or (rule.status ~= "learned" and rule.status ~= "locked") then
        return labelFor(nodeId) .. ": no rule learned yet (defaults to the highest-voltage contributor)"
    end
    local clauses = {}
    for key, winnerId in pairs(rule.mapping) do
        local parts, i = {}, 1
        for state in (key .. "|"):gmatch("([^|]*)|") do
            table.insert(parts, labelFor(rule.conditionIds[i]) .. " is " .. state)
            i = i + 1
        end
        table.insert(clauses, table.concat(parts, " and ") .. " -> " .. labelFor(winnerId))
    end
    table.sort(clauses)
    return labelFor(nodeId) .. ": " .. table.concat(clauses, "; ")
end

-- Live-canvas adapter for _formatRuleText above: every element/control's
-- own .label, keyed by id.
local function _labelsByIdForCanvas(canvas)
    local labelsById = {}
    for _, e in ipairs(canvas.elements) do labelsById[e.id] = e.label end
    for _, c in ipairs(canvas.controls) do labelsById[c.id] = c.label end
    return labelsById
end

-- Deterministic (sorted) id order for every "source"-role node, same
-- "stable row-to-id mapping without stashing the list" convention as
-- _sortedGateIds below.
local function _sortedSourceIds(canvas)
    local componentTypes = _buildComponentTypeMap(canvas)
    local sourceIds = {}
    for id, role in pairs(componentTypes) do
        if role == "source" then table.insert(sourceIds, id) end
    end
    table.sort(sourceIds)
    return sourceIds
end

function _recomputeDeducedGateStates()
    _deducedGateStatesBySignature = {}
    _relays.deducedBySignature, _relays.rules = {}, {}
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    local componentTypes = _buildComponentTypeMap(canvas)
    if next(componentTypes) == nil then return end
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))
    for signature, snapshot in pairs(canvas.snapshots) do
        local nodeStates = _snapshotToNodeStates(snapshot, graph)
        _deducedGateStatesBySignature[signature] = ModelLearner.deduceAllGates(graph, nodeStates)
    end
    _relays.recompute(canvas, graph) -- before the attribution rules, which read relay positions
    _recomputeGateRules(canvas, graph)
    _recomputeAttributionRules(canvas, graph) -- also rebuilds canvas.voltageDominanceRule, see its own comment
    -- Relay logic may have just changed what this combination predicts.
    _applySolvedColorsToCurrentCombination()
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — AI INFO PANEL: a read-only overlay (schematicAiBtn,
-- just below ANNUNCIATOR) surfacing what the inference engine currently
-- thinks about whichever system is open:
--   COMBINATION         -- which control-position combination is showing
--                          now (same counter as schematicCombLabel).
--   PREDICTION CONFIDENCE -- how much to trust the colors currently
--                          shown. 100% only when the current combination
--                          has an exact authored snapshot (ground truth,
--                          nothing inferred at all); otherwise the
--                          average, over every "thing this combination
--                          had to guess rather than read off directly",
--                          of: _aiGateConfidence (one per rule-governed
--                          gate — did we have to infer its open/closed
--                          position?) and _aiColorAttributionConfidence
--                          (one per powered element/control — did we have
--                          to pick a winner among 2+ sources reaching it
--                          at once, rather than there being exactly one
--                          unambiguous explanation?). Both matter: a
--                          system with every gate directly user-operated
--                          (nothing to infer there) can still show a
--                          wrong, low-confidence color purely from the
--                          second factor — see _aiColorAttributionConfidence's
--                          own comment for a concrete case.
--   REASON/FIX          -- only shown alongside a confidence shortfall
--                          (below 100%): REASON names the single worst
--                          factor and why (reasonTextWithEvidence below);
--                          FIX, only for the exact-snapshot-contradiction
--                          case, says exactly what repaint would resolve
--                          it. Deliberately NOT a suggested combination to
--                          go capture next — that used to be a GLOBAL,
--                          combination-space brute-force scan
--                          (scanTeachableSpace) run the instant this panel
--                          opened, which froze the app outright on a
--                          system with many controls (its own combination
--                          space grows exponentially with how many exist)
--                          — removed rather than merely capped, see git
--                          history for the capped version this replaced.
-------------------------------------------------------------------------------

-- A "learned" (not yet locked) rule's own confidence scales with how many
-- example snapshots it was learned from (model/learner.lua's
-- findSimplestRule -> rule.confidence), saturating at 100% once it has
-- this many — more agreeing examples make a coincidental fit less likely,
-- but there's no principled "correct" threshold; chosen as a reasonable,
-- reachable-in-normal-use target, not derived from anything. A gate whose
-- iterative solve never settled THIS combination (model/solver.lua's
-- solveWithRules' own "oscillating" set) has no trustworthy answer at all,
-- regardless of its rule's own history.
local _AI_CONFIDENT_EXAMPLE_COUNT = 5

local function _aiGateConfidence(rule, isOscillating)
    if isOscillating then return 0 end
    if not rule or rule.status == "noRule" then return 0 end
    if rule.status == "locked" then return 1 end
    return math.min(1, (rule.confidence or 0) / _AI_CONFIDENT_EXAMPLE_COUNT)
end

-- 1 when exactly one active source's attribution reaches nodeId (the
-- color shown there traces back to a single, unambiguous explanation, OR
-- several contributors that are tied at the top voltage anyway — see
-- _isGenuinelyColorAmbiguous, whose whole point is that a true parallel
-- tie (e.g. two 28V generators sharing a bus with a 24V battery) is NOT
-- actually at risk: the displayed color is the same regardless of which
-- tied contributor "really" explains it). For a GENUINELY ambiguous node —
-- _colorForPoweredNode's risky case, e.g. a "gate"-role node whose single
-- shared graph point blends BOTH of its real-world terminals when fed by
-- different-voltage sources (see model/solver.lua's own comment) — this
-- matches _colorForPoweredNode's OWN tier order exactly: a LOCKED
-- attribution rule that covers this combination is trusted fully (1); a
-- "learned" (not yet confirmed) one scales by its own example count, same
-- shape _aiGateConfidence uses for gate rules; no rule, or one that
-- doesn't cover this exact combination (buildConditionKey/mapping miss —
-- never seen in training), falls back to the GLOBAL voltage-dominance
-- rule (see below) and only scores a flat 0 once THAT has nothing either —
-- which is exactly the case that flagged this check's own addition: a
-- wire against an open switch's far side painted the WRONG side's
-- (higher-voltage) color with no rule yet to say otherwise. A wire's own
-- color is taken straight from its FROM node (see
-- _colorForPoweredNode's caller in _solveCurrentSchematic), so checking
-- every powered element/control node already covers every wire's
-- confidence too without a separate pass over canvas.wires.
--
-- gateStates (optional, the DIRECT per-control map from
-- _currentGateStates/_pastGateAndSourceStates — never the relay-inclusive
-- "final" one) short-circuits to 1 when nodeId is itself a currently OPEN
-- gate CONTROL: that node's own displayed color is ALWAYS the flat
-- unpowered-gray override (_solveCurrentSchematic's own isOpenGate check),
-- never actually painted from attribution at all, open or closed — so
-- however ambiguous its attribution looks on paper, there is no guess
-- being shown for it to be wrong about. Without this, an open switch fed
-- from two different-voltage sources on its two (graph-merged) terminals
-- scored 0 confidence and got flagged "ambiguous, currently showing a
-- guess" even though nothing resembling that guess was ever displayed or
-- captured — the exact false alarm a real schematic (two sources separated
-- by an open switch, never actually tied) would trip on every combination.
-- sourceStates (optional, same DIRECT per-control provenance as gateStates)
-- short-circuits to 1 the same way when nodeId is itself a currently OFF
-- source CONTROL (a generator switched off but still reached by another
-- source on the same bus — see solver.lua's own comment): that node's own
-- displayed color is ALWAYS the flat unpowered-gray isOffSource override
-- too, so it's never actually showing whatever its attribution computes to
-- either, same "no guess being shown to be wrong about" reasoning.
local function _aiColorAttributionConfidence(canvas, attribution, nodeStates, nodeId, gateStates, sourceStates)
    if gateStates and gateStates[nodeId] == "open" then return 1 end
    if sourceStates and sourceStates[nodeId] == false then return 1 end
    local contributingIds = attribution[nodeId]
    if not contributingIds or not _isGenuinelyColorAmbiguous(canvas, contributingIds) then return 1 end
    if _sourceKeepsOwnColor(canvas, nodeId, contributingIds) then return 1 end

    local rule = canvas.attributionRules and canvas.attributionRules[nodeId]
    if rule and (rule.status == "learned" or rule.status == "locked") then
        local key = ModelLearner.buildConditionKey(rule.conditionIds, nodeStates)
        if key and rule.mapping[key] then
            if rule.status == "locked" then return 1 end
            return math.min(1, (rule.confidence or 0) / _AI_CONFIDENT_EXAMPLE_COUNT)
        end
    end

    -- No per-node rule covers nodeId specifically (there may be no rule at
    -- all — e.g. nodeId has never been ambiguous in any captured snapshot,
    -- a brand new battery on a bus other captures never touched) — fall
    -- back to the GLOBAL voltage-dominance rule (canvas.voltageDominanceRule,
    -- see _recomputeAttributionRules' own comment/model/learner.lua's
    -- findVoltageDominanceRule): has "the single highest-voltage contributor
    -- wins" actually been CONFIRMED (and never contradicted) anywhere else
    -- in this system? If so, that's real evidence for THIS node too, even
    -- though nobody ever painted it specifically.
    --
    -- Scaled differently than a per-node rule though: not against the
    -- fixed _AI_CONFIDENT_EXAMPLE_COUNT constant, but as a fraction of
    -- every OTHER combination in the whole combination space that could
    -- have confirmed or refuted this same global hypothesis
    -- (dominanceRule.teachableTotal, see its own comment) — "every other
    -- possible test, not an arbitrary count" is a meaningful ceiling a
    -- fixed constant can't be: it reaches 100% exactly when every
    -- reachable alternative test has in fact been run and agreed (nothing
    -- left that COULD still contradict it), and stays appropriately low
    -- when many untested alternatives remain. teachableTotal always counts
    -- THIS node's own current combination too (reaching this line already
    -- proves nodeId itself is ambiguous and not forced-gray — the two
    -- guard clauses above would have returned 1 otherwise — so it's
    -- unconditionally one of the counted combinations), hence the -1.
    local dominanceRule = canvas.voltageDominanceRule
    if dominanceRule and dominanceRule.status == "learned" then
        local otherTeachable = math.max(1, (dominanceRule.teachableTotal or 1) - 1)
        return math.min(1, (dominanceRule.exampleCount or 0) / otherTeachable)
    end
    return 0
end

-- Mirrors gdsGui_schematic_getCombinationIndex's own mixed-radix formula
-- exactly (sorted controls by id, idx = idx*numDetents + detentIndex), but
-- for a CANDIDATE detents table rather than the canvas' CURRENT positions
-- — lets a suggestion (model/suggest.lua's own {detents=...} shape) be
-- reported as a combination NUMBER without touching the live canvas (and
-- so without disturbing whatever combination is actually showing) to find
-- out.
local function _combinationIndexForDetents(canvas, detents)
    local sorted = {}
    for _, c in ipairs(canvas.controls) do table.insert(sorted, c) end
    table.sort(sorted, function(a, b) return a.id < b.id end)
    local idx = 0
    for _, c in ipairs(sorted) do
        idx = idx * c.numDetents + (detents[c.id] or 0)
    end
    return idx + 1
end

-- {combinationIndex, combinationTotal, confidencePercent,
-- primaryReasonText, primaryReasonNodeId, fixInstructionText} for
-- whichever system mainCanvas currently has open — confidencePercent is
-- nil (rather than a misleading number) when there's genuinely nothing to
-- measure (an untyped/non-ELECTRICAL system). nil entirely if there's no
-- canvas at all.
-- primaryReasonNodeId is the element/control id primaryReasonText is
-- actually about (always set alongside it) — drawSchematicAiPanel copies
-- it onto canvas.aiCulpritId each frame so gdsGui_schematic_draw's own
-- drawAiCulpritHighlight can ring it in gold; nothing else reads it.
-- primaryReasonText is set alongside any confidencePercent < 100.
-- fixInstructionText is the ONE case primaryReasonText can be set for:
-- structuralColorMismatches below catches a captured snapshot's own paint
-- flatly contradicting a provable single-source expectation — not a data
-- gap, but an outright mistake in THIS exact snapshot, so
-- fixInstructionText just says to repaint and re-capture it (OVERWRITE).
-- Every OTHER confidence shortfall only ever gets a plain REASON, no
-- suggested combination to go capture next — that used to exist
-- (suggestedCombinationIndex, via model/suggest.lua's
-- suggestTargetedSnapshot/suggestNextSnapshot) alongside a GLOBAL
-- teaching checklist (teachCombos/snapshotImportancePercent, via a
-- full combination-space brute-force scan) but both were removed: the
-- scan ran the INSTANT this panel opened, and its cost grows
-- exponentially with how many controls exist — on a system with many
-- controls that froze the app outright rather than merely stuttering.
-- See git history for the capped-but-still-present version this
-- replaced, if that navigation/checklist feature is ever wanted back
-- (properly bounded this time, not just removed).
local function _computeAiPanelStats()
    local canvas = _findSchematicCanvas()
    if not canvas then return nil end

    local stats = { combinationIndex = _schematicCombIndex, combinationTotal = _schematicCombTotal }

    local componentTypes = _buildComponentTypeMap(canvas)
    if next(componentTypes) == nil then return stats end -- untyped/non-ELECTRICAL: nothing to infer

    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))
    local sourceStates = _currentSourceStates(canvas, componentTypes)
    local gateStates = _currentGateStates(canvas, componentTypes)
    gateStates = _relays.addStates(canvas, graph, gateStates, sourceStates,
        _relays.deducedBySignature[gdsGui_schematic_computeSignature(canvas.name)])

    -- Lazy: _recomputeAttributionRules (every edit) deliberately leaves
    -- this unset — see _teachableCombosTotal's own comment. This function
    -- is already throttled to at most twice a second AND only runs while
    -- this panel is actually open (drawSchematicAiPanel's own cache), so
    -- it's the one place this brute-force, capped-but-still-real cost is
    -- actually affordable to pay. Only computed once per fresh
    -- voltageDominanceRule table (nil check, not a time check — the table
    -- itself gets rebuilt from scratch on the next real edit regardless).
    if canvas.voltageDominanceRule and canvas.voltageDominanceRule.teachableTotal == nil then
        canvas.voltageDominanceRule.teachableTotal = _teachableCombosTotal(canvas, graph)
    end

    -- Every captured combination (by combination NUMBER, see
    -- _combinationIndexForDetents) that was actually usable as a training
    -- example for gateId's rule, PAIRED with that example's own deduced
    -- result ("open"/"closed") — the exact signature set
    -- _recomputeGateRules' own examplesByGate loop draws from, just mapped
    -- to something a user can read instead of a raw signature string.
    -- Shared by both the low-confidence REASON text and the full-
    -- confidence WHY text below — nested here (not top-level locals)
    -- purely to stay under this file's 200-local ceiling.
    local function gateExamplesByCombination(gateId)
        local examples = {}
        for signature in pairs(canvas.snapshots) do
            local deduced = _deducedGateStatesBySignature[signature]
            local s = deduced and deduced[gateId]
            if s and s ~= ModelLearner.UNKNOWN then
                table.insert(examples,
                    { index = _combinationIndexForDetents(canvas, gdsGui_schematic_parseSignature(signature)), result = s })
            end
        end
        table.sort(examples, function(a, b) return a.index < b.index end)
        return examples
    end

    -- Same as above, but for an attribution rule — every captured
    -- combination whose own painted color was usable as a winner example
    -- for nodeId (see _deduceAttributionWinnersForSnapshot), paired with
    -- that winning source's own label.
    local function attributionExamplesByCombination(nodeId, labelsById)
        local examples = {}
        for signature, snapshot in pairs(canvas.snapshots) do
            local winners = _deduceAttributionWinnersForSnapshot(canvas, graph, signature, snapshot)
            local winnerId = winners[nodeId]
            if winnerId then
                table.insert(examples, { index = _combinationIndexForDetents(canvas, gdsGui_schematic_parseSignature(signature)),
                    result = labelsById[winnerId] or winnerId })
            end
        end
        table.sort(examples, function(a, b) return a.index < b.index end)
        return examples
    end

    -- "7/8, 12/16" style list of the captured combinations that actually
    -- back the GLOBAL voltage-dominance rule (canvas.voltageDominanceRule.
    -- confirmedSignatures, see _recomputeAttributionRules' own comment) —
    -- named by number so both the REASON and WHY lines below can say
    -- WHICH combinations confirmed it instead of just "confirmed
    -- elsewhere". Empty string (never nil) when there's nothing to list.
    local function dominanceConfirmedComboList()
        local indices = {}
        for _, signature in ipairs((canvas.voltageDominanceRule or {}).confirmedSignatures or {}) do
            table.insert(indices, _combinationIndexForDetents(canvas, gdsGui_schematic_parseSignature(signature)))
        end
        table.sort(indices)
        local parts = {}
        for _, idx in ipairs(indices) do table.insert(parts, idx .. "/" .. _schematicCombTotal) end
        return table.concat(parts, ", ")
    end

    -- Plain-English reason one rule isn't fully trusted yet — deliberately
    -- short (at most 2 short sentences: the shortfall, then an optional
    -- dominance-credit sentence) rather than enumerating every backing
    -- combination by number; this line's only job is a quick, readable
    -- "why". Shared by both the gate-position and color-attribution
    -- confidence factors,
    -- since both use the same model/learner.lua {status, reason,
    -- exampleCount} shape (see findSimplestRule/findAttributionRule's own
    -- comments). The caller only reaches here once it already knows
    -- confidence < 1, so there's always something to say.
    local function reasonTextWithEvidence(entry, labelsById)
        local examples = (entry.kind == "gateRule")
            and gateExamplesByCombination(entry.id)
            or attributionExamplesByCombination(entry.id, labelsById)

        -- An "attribution" entry with nothing learned for its OWN node id
        -- can still carry partial credit from the GLOBAL voltage-dominance
        -- rule (see _aiColorAttributionConfidence's own fallback) — named
        -- here too so the reason text never undersells a confidence that
        -- isn't actually a flat zero. Independent of whatever this node's
        -- own per-node search concluded (even "no_consistent_explanation"
        -- below): a changing set of CONTRIBUTORS between captures can make
        -- one node's own literal winner differ across examples even while
        -- the highest-voltage-wins hypothesis itself held in every one of
        -- them, so the two aren't the same question.
        local function dominanceClause()
            local dominanceRule = entry.kind == "attribution" and canvas.voltageDominanceRule
            if not (dominanceRule and dominanceRule.status == "learned") then return "" end
            -- Same ratio _aiColorAttributionConfidence itself uses (every
            -- OTHER combination that could have confirmed/refuted this —
            -- see its own comment), kept in sync so this sentence's own
            -- percent always matches the number shown above it.
            local otherTeachable = math.max(1, (dominanceRule.teachableTotal or 1) - 1)
            local percent = math.floor(math.min(1, (dominanceRule.exampleCount or 0) / otherTeachable) * 100 + 0.5)
            return " \"Higher voltage wins\" confirmed at " .. dominanceConfirmedComboList()
                .. ", worth " .. percent .. "% here already."
        end

        local rule = entry.rule
        if not rule or rule.status == "noRule" then
            local reason = rule and rule.reason
            local base
            if reason == "insufficient_examples" then
                base = (#examples == 0) and "No snapshots have taught this yet."
                    or ("Only " .. #examples .. " snapshot captured so far — needs at least 2 with different outcomes.")
            elseif reason == "no_variation" then
                base = "Every captured snapshot agrees so far — needs one with a different outcome."
            elseif reason == "no_consistent_explanation" then
                base = "Captured snapshots disagree, with no consistent pattern yet."
            else
                base = "Nothing taught yet."
            end
            return base .. dominanceClause()
        elseif rule.status == "learned" then
            return "Learned from " .. #examples .. " snapshot(s), not yet confirmed."
        end
        return "Nothing taught yet." -- locked: unreachable as a primary-reason source (full confidence instead)
    end

    -- Every powered element/control/wire in signature's own captured
    -- snapshot whose painted color flatly contradicts what the model can
    -- PROVE it must be — not a guess, not a rule, just "exactly one
    -- source can possibly reach this, that source has a registered
    -- voltage color, and the snapshot's own paint is neither that color
    -- nor plain unpowered gray". Unlike every other confidence factor in
    -- this file, this needs NO ambiguity and NO learned rule to fire —
    -- it's the one thing a captured snapshot (otherwise unconditional
    -- ground truth, see the hasSnapshot branch below) can still be
    -- flatly WRONG about on its own terms, e.g. a wire left showing some
    -- stale/unrelated color that was never actually live under this
    -- combination's own true source attribution. Mirrors the SAME
    -- open-gate wire-anchor logic _solveCurrentSchematic's live wire loop
    -- uses, so this never flags a wire the live display itself wouldn't
    -- also color that way. Nested here (not a top-level local) purely to
    -- stay under this file's 200-local ceiling.
    local function structuralColorMismatches(signature, snapshot)
        local gateStatesForSig, sourceStatesForSig = _relays.pastStates(canvas, graph, signature)
        local nodeStatesForSig = ModelSolver.solve(graph, sourceStatesForSig, gateStatesForSig)
        local attributionForSig = ModelSolver.solveSourceAttribution(graph, sourceStatesForSig, gateStatesForSig)
        local labelsById = _labelsByIdForCanvas(canvas)
        local detentById = gdsGui_schematic_parseSignature(signature)

        local function colorsEqual(a, b)
            if not a or not b then return false end
            for i = 1, 3 do if math.abs((a[i] or 0) - (b[i] or 0)) > 0.02 then return false end end
            return true
        end

        -- nil when nodeId's attribution isn't provably a single source
        -- (genuinely ambiguous, or that one source has no registered
        -- voltage to compare against) — those cases are left to the
        -- ordinary confidence/attribution-rule machinery, never flagged
        -- here as a flat contradiction.
        local function expectedColorAndSource(nodeId)
            local contributingIds = attributionForSig[nodeId]
            if not contributingIds or _isGenuinelyColorAmbiguous(canvas, contributingIds) then return nil end
            local onlySourceId
            for sourceId in pairs(contributingIds) do onlySourceId = sourceId end
            if not onlySourceId then return nil end
            local entity = _findSourceEntity(canvas, onlySourceId)
            if not (entity and entity.voltage) then return nil end
            return _colorForSource(canvas, entity, _currentMedium().style.powered), onlySourceId
        end

        local mismatches = {}
        for _, e in ipairs(canvas.elements) do
            -- An open relay's body reads gray (see _solveCurrentSchematic).
            local isOpenGate = componentTypes[e.id] == "gate" and gateStatesForSig[e.id] ~= "closed"
            if nodeStatesForSig[e.id] == ModelSolver.POWERED and not isOpenGate then
                local expected, sourceId = expectedColorAndSource(e.id)
                local painted = snapshot.elements and snapshot.elements[e.id]
                if expected and painted and not colorsEqual(expected, painted) then
                    table.insert(mismatches, { id = e.id, label = labelsById[e.id] or e.id,
                        expectedSourceLabel = labelsById[sourceId] or sourceId })
                end
            end
        end
        for _, c in ipairs(canvas.controls) do
            -- An open gate's or off source's own body always displays flat
            -- unpowered gray regardless of attribution (see
            -- _solveCurrentSchematic's own isOpenGate/isOffSource override)
            -- — checking it against its source's color would be a false
            -- positive, not a real contradiction.
            local isOpenGate = componentTypes[c.id] == "gate"
                and not _isActivePosition({ positions = c.positions, detentIndex = detentById[c.id] or c.detentIndex, spritePaths = c.spritePaths })
            local isOffSource = componentTypes[c.id] == "source" and not sourceStatesForSig[c.id]
            if nodeStatesForSig[c.id] == ModelSolver.POWERED and not isOpenGate and not isOffSource then
                local expected, sourceId = expectedColorAndSource(c.id)
                local painted = snapshot.controls and snapshot.controls[c.id]
                if expected and painted and not colorsEqual(expected, painted) then
                    table.insert(mismatches, { id = c.id, label = labelsById[c.id] or c.id,
                        expectedSourceLabel = labelsById[sourceId] or sourceId })
                end
            end
        end
        for _, w in ipairs(canvas.wires) do
            -- Same feeding-end rule as _solveCurrentSchematic's live wire loop.
            local anchorId = ModelSolver.wireFeed(graph, w.id, nodeStatesForSig, gateStatesForSig, sourceStatesForSig)
            local powered = anchorId and true or false
            if powered then
                local expected, sourceId = expectedColorAndSource(anchorId)
                local painted = snapshot.wires and snapshot.wires[w.id]
                if expected and painted and not colorsEqual(expected, painted) then
                    table.insert(mismatches, { id = w.id, label = labelsById[w.id] or w.id,
                        expectedSourceLabel = labelsById[sourceId] or sourceId })
                end
            end
        end
        return mismatches
    end

    local currentSignature = gdsGui_schematic_computeSignature("mainCanvas")
    if gdsGui_schematic_hasSnapshot("mainCanvas", currentSignature) then
        -- An exact authored snapshot is normally this combination's
        -- ground truth outright — EXCEPT when its own paint flatly
        -- contradicts a provable single-source expectation (see
        -- structuralColorMismatches above); that's not "nothing was
        -- inferred", it's a captured color the model can PROVE is wrong
        -- on its own terms, so it no longer gets a free pass to 100%.
        local snapshot = canvas.snapshots[currentSignature]
        local mismatches = structuralColorMismatches(currentSignature, snapshot)
        if #mismatches == 0 then
            stats.confidencePercent = 100
        else
            stats.confidencePercent = 0
            local worst = mismatches[1]
            stats.primaryReasonNodeId = worst.id
            stats.primaryReasonText = worst.label .. ": wrong color, should be " .. worst.expectedSourceLabel .. "'s."
                .. (#mismatches > 1 and (" (+" .. (#mismatches - 1) .. " more)") or "")
            stats.fixInstructionText = "Repaint " .. worst.label .. " " .. worst.expectedSourceLabel
                .. "'s color, then re-capture (OVERWRITE)."
        end
    else
        -- Only a gate NOT directly pinned by the user's own control
        -- (gateStates already has an entry for one of those — see
        -- _currentGateStates) has its POSITION guessed at; a plain
        -- user-operated switch's position is ground truth. Its COLOR can
        -- still be guessed though (see _aiColorAttributionConfidence
        -- below), which is exactly why this no longer short-circuits to
        -- 100% just because ruleGovernedIds turns out empty.
        local ruleGovernedIds = {}
        for id, node in pairs(graph.nodes) do
            if node.role == "gate" and not gateStates[id] then table.insert(ruleGovernedIds, id) end
        end

        local rulesByGate = {}
        for gateId, rule in pairs(canvas.rules or {}) do
            if rule and (rule.status == "learned" or rule.status == "locked") and not gateStates[gateId] then
                rulesByGate[gateId] = rule
            end
        end
        local result = ModelSolver.solveWithRules(graph, sourceStates, gateStates, rulesByGate)
        local oscillating = {}
        if not result.converged then
            for _, id in ipairs(result.oscillating) do oscillating[id] = true end
        end

        -- {confidence, id, isOscillating, rule, kind} per factor, not bare
        -- numbers — kept around only long enough to both average them AND
        -- find the single WORST one to explain below. kind ("gateRule" or
        -- "attribution") tells the suggestion-building step below which of
        -- two very different remedies actually applies to whichever entry
        -- turns out worst — see that step's own comment.
        local confidenceEntries = {}
        for _, id in ipairs(ruleGovernedIds) do
            local rule = canvas.rules and canvas.rules[id]
            local isOsc = oscillating[id]
            table.insert(confidenceEntries,
                { confidence = _aiGateConfidence(rule, isOsc), id = id, isOscillating = isOsc, rule = rule, kind = "gateRule" })
        end

        local attribution = ModelSolver.solveSourceAttribution(graph, sourceStates, gateStates)
        for id, state in pairs(result.nodeStates) do
            if state == ModelSolver.POWERED and not oscillating[id] then
                local rule = canvas.attributionRules and canvas.attributionRules[id]
                table.insert(confidenceEntries,
                    { confidence = _aiColorAttributionConfidence(canvas, attribution, result.nodeStates, id, gateStates, sourceStates),
                      id = id, rule = rule, kind = "attribution" })
            end
        end

        if #confidenceEntries == 0 then
            stats.confidencePercent = 100 -- nothing powered, nothing rule-governed: genuinely nothing to guess
        else
            local total, worst = 0, nil
            for _, e in ipairs(confidenceEntries) do
                total = total + e.confidence
                if not worst or e.confidence < worst.confidence or (e.confidence == worst.confidence and e.id < worst.id) then
                    worst = e
                end
            end
            stats.confidencePercent = math.floor(total / #confidenceEntries * 100 + 0.5)

            if stats.confidencePercent < 100 then
                local labelsById = _labelsByIdForCanvas(canvas)
                local label = labelsById[worst.id] or worst.id
                local why = worst.isOscillating
                    and "Relay feedback never settled here (unstable)."
                    or reasonTextWithEvidence(worst, labelsById)
                stats.primaryReasonText = label .. ": " .. why
                stats.primaryReasonNodeId = worst.id
            end
        end
    end

    return stats
end

-- Whether the AI panel overlay is currently showing — see
-- schematicAiBtnPressed/drawSchematicAiPanel below. A plain app-layer flag
-- (not a canvas field, unlike the annunciator panel's own library-owned
-- open/close state): this is a read-only info overlay with no editing
-- semantics of its own, so it doesn't need anything the library tracks —
-- just drawn directly, same convention as drawSchematicZoomFullScreenLabel.
-- Canvas interaction under its own footprint IS inhibited though (see
-- _syncAiPanelInputBlock/gdsGui_schematic_setInputBlockRect) — unlike
-- PAINT's swatch palette or the annunciator panel, a tap meant for
-- scrolling this panel's text must never also pan/select on the canvas
-- underneath it.
local _aiPanelOpen = false
local _aiPanelFont  = nil
-- How many pixels of the panel's own text content are scrolled past the
-- top (0 = top; clamped against actual content height every draw — see
-- drawSchematicAiPanel) — fed by schematicAiPanelScrolled, the wheel/
-- drag-forwarding callback gdsGui_schematic_setInputBlockRect calls.
local _aiPanelScrollY = 0
local _AI_PANEL_WHEEL_PX_PER_NOTCH = 24
-- _computeAiPanelStats' own result, time-throttled rather than recomputed
-- every single draw frame the panel is open (see drawSchematicAiPanel) —
-- it rebuilds the whole graph and every confidence factor from scratch,
-- plus (lazily, once per fresh voltageDominanceRule table)
-- _teachableCombosTotal's own capped-but-still-real brute-force walk, so
-- paying that 60 times a second just from having this panel open,
-- independent of whether anything was even being edited, is still worth
-- avoiding even with the worse exponential scan (scanTeachableSpace) that
-- used to live here removed entirely — see this section's own header
-- comment. {stats, time} in one table
-- (mutated in place) rather than two separate locals. Global, not local
-- like its sibling AI-panel state above — this file is already at Lua's
-- 200-top-level-local ceiling (see _LEARN_SCHEMATIC_RAW's own comment on
-- the same constraint), and this table's one reader (drawSchematicAiPanel)
-- works just as well through a global.
_aiPanelStatsCache = { stats = nil, time = 0 }

-- Either GEAR button: flips the aircraft's global gear position (pressed =
-- DOWN, on the ground) and moves this system's hidden GEAR control to match;
-- love.update's combination poll then re-solves the canvas.
function schematicGearBtnPressed(newState)
    appSettings.gearDown = (newState == globApp.BUTTON_STATES.PRESSED)
    _saveAppSettings()
    _relays.refreshGearButtons()
    local canvas = _findSchematicCanvas()
    if canvas then _relays.applyGlobalGear(canvas) end
end

function schematicAiBtnPressed(newState)
    _aiPanelOpen = (newState == globApp.BUTTON_STATES.PRESSED)
    _aiPanelScrollY = 0 -- fresh scroll position each time the panel is (re)opened
end

-- The panel's own on-screen rectangle, pinned to the bottom 1/4 of the live
-- canvas — shared by drawSchematicAiPanel (what actually gets drawn) and
-- _syncAiPanelInputBlock (what gets blocked/scroll-forwarded), so the two
-- can never drift out of sync with each other. nil if there's no canvas to
-- pin to at all. Inset horizontally by _SCHEMATIC_COMB_BTN_W on each side so
-- the panel fits BETWEEN the COMBINATION PREV/NEXT buttons (now flush with
-- this same bottom edge — see their own create-call comment) instead of
-- running underneath them.
-- Deliberately NOT gdsGui_schematic_getCanvasRect: the embedded canvas's own
-- box progressively grows toward full-screen size as zoom increases past 1x
-- (see _schematicCanvasZoomedLayout above), and a panel pinned to that live
-- box would grow/shrink right along with it. The AI panel instead pins to
-- _schematicCanvasNormalLayout — the canvas's fixed, zoom-invariant embedded
-- footprint — so its own size stays constant regardless of canvas zoom.
local function _aiPanelRect()
    local l = _schematicCanvasNormalLayout
    if not l then return nil end
    local cw = l.wFrac * globApp.safeScreenArea.w
    local ch = l.hFrac * globApp.safeScreenArea.h
    local pos = gdsGui_general_relativePosition(l.anchorPoint, l.x, l.y, cw, ch,
        globApp.safeScreenArea.x, globApp.safeScreenArea.y, globApp.safeScreenArea.w, globApp.safeScreenArea.h)
    local cx, cy = pos[1], pos[2]
    local panelH = ch * 0.25
    return cx + _SCHEMATIC_COMB_BTN_W, cy + ch - panelH, cw - 2 * _SCHEMATIC_COMB_BTN_W, panelH
end

-- gdsGui_schematic_setInputBlockRect's own by-name wheel/drag callback
-- (see _syncAiPanelInputBlock below, which registers this name) — delta is
-- either a wheel notch count (isDrag false) or a raw drag pixel offset
-- (isDrag true, see that setter's own comment). Actual clamping against
-- content height happens once, at draw time (drawSchematicAiPanel), not
-- here — this just accumulates an unclamped intent.
function schematicAiPanelScrolled(delta, isDrag)
    if isDrag then
        _aiPanelScrollY = _aiPanelScrollY + delta
    else
        _aiPanelScrollY = _aiPanelScrollY - delta * _AI_PANEL_WHEEL_PX_PER_NOTCH
    end
end

-- Polled once a frame (see love.update(), right after gdsGui_update(dt) so
-- canvas.x/y/w/h already reflect this frame's pan/zoom) rather than only
-- at open/close: the panel's rectangle moves whenever the canvas itself
-- pans/zooms/resizes, and the dead zone has to track it exactly or it'd
-- either block taps on canvas content the panel no longer actually covers,
-- or (worse) leave a gap where the panel LOOKS like it's blocking input
-- but isn't.
local function _syncAiPanelInputBlock()
    if _aiPanelOpen and gdsGui_page_currentName() == "SystemSchematic" and not gdsGui_schematic_isMenuOpen("mainCanvas") then
        local px, py, pw, ph = _aiPanelRect()
        if px then
            gdsGui_schematic_setInputBlockRect("mainCanvas", { x = px, y = py, w = pw, h = ph }, "schematicAiPanelScrolled")
            return
        end
    end
    gdsGui_schematic_setInputBlockRect("mainCanvas", nil)
end

-- Drawn directly (not as an outputTxtBox widget), after gdsGui_draw() in
-- love.draw(): the library's own schematic-canvas draw pass needs to have
-- already happened so this paints on top of it, same reasoning as
-- drawSchematicZoomFullScreenLabel above. Modal to the CANVAS underneath
-- its own footprint (see _syncAiPanelInputBlock) but not to the rest of
-- the UI — the AI panel ISN'T part of _SCHEMATIC_DOCK_TOOLS' mutually-
-- exclusive set (see its own creation comment), so it CAN stay open while
-- a schematic modal menu (DESIGN ACTIONS, the color picker, ...) is also
-- open — skipped here whenever one is, so its bottom-of-canvas footprint
-- never covers up menu options a modal is relying on being tappable.
function drawSchematicAiPanel()
    -- canvas.aiCulpritId (gold-ring highlight, see
    -- gdsGui_schematic_draw's own drawAiCulpritHighlight) must never
    -- outlive the panel it was computed for — cleared on every early-exit
    -- below, same as the panel itself not drawing.
    local culpritCanvas = _findSchematicCanvas()
    local function clearCulprit() if culpritCanvas then culpritCanvas.aiCulpritId = nil end end

    if not _aiPanelOpen then clearCulprit(); return end
    if gdsGui_page_currentName() ~= "SystemSchematic" then clearCulprit(); return end
    if gdsGui_schematic_isMenuOpen("mainCanvas") then clearCulprit(); return end
    local px, py, pw, ph = _aiPanelRect()
    if not px then clearCulprit(); return end

    -- Throttled to at most twice a second — see _aiPanelStatsCache's own
    -- comment. now - cache.time is already well past the threshold on the
    -- very first call (cache.time starts at 0), so this needs no separate
    -- first-call case.
    local now = love.timer.getTime()
    if now - _aiPanelStatsCache.time > 0.5 then
        _aiPanelStatsCache.stats = _computeAiPanelStats()
        _aiPanelStatsCache.time = now
    end
    local stats = _aiPanelStatsCache.stats
    if not stats then clearCulprit(); return end
    if culpritCanvas then culpritCanvas.aiCulpritId = stats.primaryReasonNodeId end

    -- Styled like the iOS action sheet every modal menu/popup on the canvas
    -- uses (_actionSheet, schematic_gdsGuiLib.lua): same themed dark/light
    -- background and gray title, no more flat black-and-yellow box. Only the
    -- top corners round — this panel sits flush against the canvas's own
    -- bottom edge (see _aiPanelRect), so it reads as a sheet attached to
    -- that edge rather than floating free like the others.
    local palette = (globApp.themeIsDark == false) and _actionSheet.LIGHT or _actionSheet.DARK
    local hairline = gdsGui_general_hairline()
    love.graphics.setColor(palette.bg)
    _actionSheet.fill(px, py, pw, ph, true, false)

    if not _aiPanelFont then _aiPanelFont = gdsGui_general_newFont(13) end
    love.graphics.setFont(_aiPanelFont)

    local titleH = _aiPanelFont:getHeight() + 10
    love.graphics.setColor(palette.title)
    love.graphics.printf("AI PREDICTION", px, py + 6, pw, "center")
    love.graphics.setColor(palette.separator)
    love.graphics.rectangle("fill", px, gdsGui_general_pixelCenter(py + titleH) - hairline / 2, pw, hairline)

    -- REASON/FIX only ever appear alongside a confidence shortfall — see
    -- _computeAiPanelStats' own comment on why these fields are only ever
    -- set together with confidencePercent < 100 — so they're colored as the
    -- sheet's own "needs attention" red (_actionSheet.isDestructive's color)
    -- rather than plain body text, same red the annunciator/paint popups'
    -- destructive rows use.
    local lines = {
        { text = string.format("COMBINATION: %d / %d", stats.combinationIndex, stats.combinationTotal), color = palette.text },
        { text = "PREDICTION CONFIDENCE: " .. (stats.confidencePercent and (stats.confidencePercent .. "%") or "N/A"), color = palette.text },
    }
    if stats.primaryReasonText then
        table.insert(lines, { text = "REASON: " .. stats.primaryReasonText, color = palette.destructive })
    end
    if stats.fixInstructionText then
        table.insert(lines, { text = "FIX: " .. stats.fixInstructionText, color = palette.destructive })
    end

    local pad, wrapW, lineGap = 10, pw - 20, 4
    local lineH = _aiPanelFont:getHeight() + lineGap

    -- First pass: each line's own wrapped height (REASON in particular can
    -- run past one line's width) and the running total — needed to clamp
    -- scroll BEFORE drawing anything, so a stale scroll position (e.g.
    -- left over from a longer REASON line that just got shorter) never
    -- leaves a blank gap hanging at the bottom instead of snapping back.
    local lineCounts, totalH = {}, 0
    for i, line in ipairs(lines) do
        local _, wrapped = _aiPanelFont:getWrap(line.text, wrapW)
        lineCounts[i] = math.max(1, #wrapped)
        totalH = totalH + lineCounts[i] * lineH
    end
    local innerH = ph - titleH - pad * 2
    local maxScroll = math.max(0, totalH - innerH)
    _aiPanelScrollY = math.max(0, math.min(maxScroll, _aiPanelScrollY))

    love.graphics.setScissor(px, py + titleH, pw, ph - titleH)
    local y = py + titleH + pad - _aiPanelScrollY
    for i, line in ipairs(lines) do
        love.graphics.setColor(line.color)
        love.graphics.printf(line.text, px + pad, y, wrapW, "left")
        y = y + lineCounts[i] * lineH
    end
    love.graphics.setScissor()

    -- A thin scroll-position indicator along the right edge — only drawn
    -- once content actually overflows the panel (maxScroll > 0); nothing
    -- to indicate otherwise.
    if maxScroll > 0 then
        local trackX = px + pw - 6
        local trackY, trackH = py + titleH + 2, ph - titleH - 4
        love.graphics.setColor(palette.separator)
        love.graphics.rectangle("fill", trackX, trackY, 3, trackH)
        local thumbH = math.max(14, (innerH / totalH) * trackH)
        local thumbY = trackY + (_aiPanelScrollY / maxScroll) * (trackH - thumbH)
        love.graphics.setColor(palette.action)
        love.graphics.rectangle("fill", trackX, thumbY, 3, thumbH)
    end

    love.graphics.setColor(1, 1, 1, 1)
end

-- Loads one saved system's data into the live mainCanvas (replacing whatever
-- is currently there), marks it as the current system, and puts the canvas
-- into the requested mode. Assumes schematicStore.currentAircraftId is
-- already set to the system's owning aircraft.
local function _openSystemIntoCanvas(systemId, mode)
    local sys = _findSystem(systemId)
    if not sys then return end
    -- Older-version data shapes (retired elements, unported pumps, round
    -- tanks, ...) were already converted when the store was loaded — see
    -- _convertLegacySchematicSystem.
    -- A leftover undo snapshot could otherwise splice a DIFFERENT system's
    -- elements/wires/controls back in if "undo" were used right after this.
    gdsGui_schematic_clearUndo("mainCanvas")
    _clearMainCanvas()
    _applySchematicBackgrounds(_findCurrentAircraft(), sys)
    -- Every value handed to the library is deep-copied off of sys's own
    -- tables (see _deepCopyTable) so mainCanvas never ends up aliasing the
    -- stored record it was just loaded from.
    local canvas = _findSchematicCanvas()
    for _, e in ipairs(sys.elements or {}) do
        gdsGui_schematic_addElement("mainCanvas", e.id, e.shapeType, e.x, e.y, e.w, e.h, e.label,
            _deepCopyTable(e.defaultColor), _deepCopyTable(e.properties), e.rotation or 0, e.spritePath,
            e.componentType, _deepCopyTable(e.terminals))
        -- voltage (per-source display setting — see
        -- _openPerSourceSettingsMenu) isn't among addElement's own
        -- parameters, so it doesn't round-trip through it like
        -- componentType does — attached directly here instead, same as
        -- how a loaded canvas's predictedColor is never trusted from disk
        -- in the first place (always nil-safe, re-derived or re-set,
        -- never a required field).
        if canvas then
            local el = canvas.elements[#canvas.elements]
            el.voltage = e.voltage
            el.voltageType = e.voltageType
            el.groundDependent = e.groundDependent
            el.poweredColor = _deepCopyTable(e.poweredColor)
            el.shapePoints = _deepCopyTable(e.shapePoints)
            el.pipeRoutes = _deepCopyTable(e.pipeRoutes)
            el.busLoadAmps = e.busLoadAmps
            el.loads = _deepCopyTable(e.loads)
            el.tankMaxCapacity = e.tankMaxCapacity
            el.fillPercent = e.fillPercent
            el.regulatorSetPsi = e.regulatorSetPsi
            el.regulatorMaxPsi = e.regulatorMaxPsi
            el.cabinSetAlt, el.cabinSetRate, el.cabinAlt = e.cabinSetAlt, e.cabinSetRate, e.cabinAlt
            el.cabinMaxAlt, el.cabinMaxRate, el.cabinDump = e.cabinMaxAlt, e.cabinMaxRate, e.cabinDump
            el.reliefPsi = e.reliefPsi
            el.discBlown = e.discBlown
            el.linkedDetectors = _deepCopyTable(e.linkedDetectors)
            el.relayLogic = _deepCopyTable(e.relayLogic)
        end
    end
    for _, c in ipairs(sys.controls or {}) do
        gdsGui_schematic_addControl("mainCanvas", c.id, c.x, c.y, _deepCopyTable(c.positions), c.detentIndex,
            c.label, c.callbackFunc, c.radiusScale, c.spritePaths, c.rotation, c.overlaySpritePath,
            _deepCopyTable(c.defaultColor), c.colorDarkenMul, c.componentType,
            _deepCopyTable(c.terminals))
        if canvas then
            local ctrl = canvas.controls[#canvas.controls]
            ctrl.voltage = c.voltage
            ctrl.voltageType = c.voltageType
            ctrl.groundDependent = c.groundDependent
            ctrl.properties = _deepCopyTable(c.properties)
            ctrl.poweredColor = _deepCopyTable(c.poweredColor)
            ctrl.relayOf = c.relayOf
            ctrl.linkedLights = _deepCopyTable(c.linkedLights)
            ctrl.openPercent = c.openPercent
        end
    end
    for _, w in ipairs(sys.wires or {}) do
        gdsGui_schematic_addWire("mainCanvas", w.id, w.fromElementId, w.toElementId, _deepCopyTable(w.defaultColor),
            w.directionOverride, w.fromTerminal, w.toTerminal)
        -- gravityDirection (a liquid PIPE's own flow-direction chevrons —
        -- see schematic_gdsGuiLib.lua's _pipes.cycleGravityDirection) isn't
        -- among addWire's own parameters, so it doesn't round-trip through
        -- it like directionOverride does — attached directly here, same as
        -- el.voltage/ctrl.voltage just above.
        if canvas then
            canvas.wires[#canvas.wires].gravityDirection = w.gravityDirection
            canvas.wires[#canvas.wires].fluidPercent = w.fluidPercent
            canvas.wires[#canvas.wires].waypoints = _deepCopyTable(w.waypoints)
        end
    end
    for _, a in ipairs(sys.annunciators or {}) do
        gdsGui_schematic_addAnnunciator("mainCanvas", a.id, a.label, _deepCopyTable(a.color), a.active)
    end
    if canvas then
        canvas.snapshots = _deepCopyTable(sys.snapshots or {})
        canvas.rules = _deepCopyTable(sys.rules or {})
        canvas.attributionRules = _deepCopyTable(sys.attributionRules or {})
        -- Only systems saved before colors became per-source have entries
        -- here (see _colorForSource) — nothing writes new ones.
        canvas.voltageColors = _deepCopyTable(sys.voltageColors or {})
    end
    if canvas then
        _relays.syncGearControl(canvas)
        _relays.applyGlobalGear(canvas)
    end
    _applySolvedColorsToCurrentCombination()
    _recomputeDeducedGateStates()
    _relays.checkLogic = true

    schematicStore.currentSystemId = systemId
    _canvasLoadedSystemId = systemId
    schematicRefreshGlow()
    local catalogEntry = sys.systemType and _findCatalogEntryForType(sys.systemType)
    gdsGui_schematic_setPipeConnectors("mainCanvas", catalogEntry and catalogEntry.pipeConnectors,
        catalogEntry and catalogEntry.connectorName)
    gdsGui_schematic_setFlowStyle("mainCanvas", _currentMedium().flow)
    gdsGui_schematic_setWaveStyle("mainCanvas", _currentMedium().wave)
    gdsGui_schematic_setNumericPropertyKeys("mainCanvas", _currentMedium().numericPropertyKeys)
    _refreshPressurizationFlowPace()
    -- Every reshapable item this system's catalog offers (e.g. FUEL's own
    -- FUEL TANK and FUEL MANIFOLD both are) — not just the last one found,
    -- which would silently cost every earlier one its own ADD PORT/MIRROR
    -- (see gdsGui_schematic_setReshapableKind's own comment).
    local reshapableKinds = {}
    for _, item in ipairs(catalogEntry and catalogEntry.items or {}) do
        if item.reshapable then
            table.insert(reshapableKinds, {shapeType = item.shapeType, componentType = item.componentType})
        end
    end
    gdsGui_schematic_setReshapableKind("mainCanvas", reshapableKinds)
    local designing = (mode == "design")
    -- Every initial open (design or control) lands at a fixed 1.4x zoom,
    -- vertically centered (see gdsGui_schematic_resetView) rather than the
    -- old mode-dependent zoom/top-aligned view.
    gdsGui_schematic_resetView("mainCanvas", 1.4)
    appSettings.schematicEditMode = designing
    -- Changing mode fires _onSchematicModeChanged, which syncs every
    -- mode-dependent button/dock-tool — but it leaves _aiPanelOpen alone on
    -- a straight design->design or control->control (no actual mode
    -- change), so it's set explicitly here regardless, same as before.
    gdsGui_schematic_setMode("mainCanvas", designing and "design" or "control")
    _applySchematicModeButtons(designing)
    _aiPanelOpen = false -- a freshly (re)loaded system starts with the AI panel closed
    -- schematic_pageTitle is "label"-mode (see createPageHeaderFooter's own
    -- call site): sys.name's length varies per system, but the title box
    -- truncates with "…" on its own rather than needing a shrink-to-fit
    -- refit here, so a plain setText is all a system switch needs.
    gdsGui_outputTxtBox_setText("schematic_pageTitle", sys.name)
    _setSnapshotLabelText(gdsGui_schematic_countSnapshots("mainCanvas"))
    _saveSchematicStore()
end

-- One-time starter system seeded on a fresh install (no prior save and no
-- old single-design file to migrate): generator -> power line -> pump, gated
-- by a switch, with one pre-taught snapshot rule (switch ON -> wire green) so
-- the "logic recreated" behavior is visible immediately without any setup.
local function _buildDemoSystem()
    local now = os.date("%Y-%m-%d %H:%M:%S")
    return {
        id = "sys_demo", name = "Demo System", createdAt = now, modifiedAt = now,
        elements = {
            { id = "gen1", shapeType = "rect", x = 0.15, y = 0.15, w = 0.16, h = 0.10,
              label = "GEN 1", defaultColor = {0.55, 0.55, 0.55, 1} },
            { id = "pump1", shapeType = "circle", x = 0.70, y = 0.65, w = 0.14, h = 0.10,
              label = "PUMP 1", defaultColor = {0.55, 0.55, 0.55, 1} },
        },
        wires = {
            { id = "pwr1", fromElementId = "gen1", toElementId = "pump1", defaultColor = {0.55, 0.55, 0.55, 1} },
        },
        controls = {
            { id = "sw1", x = 0.15, y = 0.55, numDetents = 2, positions = {"OFF", "ON"},
              detentIndex = 0, label = "PWR SW", callbackFunc = "schematicDemoSwitchChanged" },
        },
        snapshots = {
            ["sw1=1"] = { elements = {}, wires = { pwr1 = {0, 1, 0, 1} }, timestamp = now },
        },
    }
end

-- Control callback (resolved by name via _G[...]): color handling is already
-- generic in schematic_gdsGuiLib.lua — this hook exists for future side effects.
function schematicDemoSwitchChanged(detentIndex)
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — DESIGN-MODE "ADD" CASCADING MENU
-- (SYSTEM >) FUNDAMENTALS > TYPE > POSITIONS, with TYPE's own PATH list
-- additionally branching into CONNECTOR > CONNECTOR FROM. SELECT SYSTEM,
-- TYPE, POSITIONS, and CONNECTOR FROM each append a "RETURN" row so the
-- user can step back up the cascade instead of only being able to tap
-- outside to cancel out of it entirely. FUNDAMENTALS (the menu the "+"
-- dock button actually opens for every typed system) appends "ANNUNCIATOR"
-- in that spot instead — see _openFundamentalsMenu's own comment for why
-- it no longer needs a RETURN row.
-------------------------------------------------------------------------------

local function _openDesignActionsMenu(canvasName)
    -- ADD ELEMENT/CONTROL moved out to its own dedicated "+" dock button
    -- (schematicAddBtn, top-right of the canvas — see schematicAddBtnPressed)
    -- so starting the ADD cascade below no longer needs this menu at all.
    local options = {}
    if gdsGui_schematic_canUndo(canvasName) then table.insert(options, "UNDO LAST ACTION") end
    -- GATE RULES only offered once the canvas actually has a "gate"-role
    -- node to show a rule for (see model/learner.lua's findSimplestRule,
    -- Phase 3) — nothing untyped/non-electrical schematics could ever
    -- populate.
    local canvas = _findSchematicCanvas()
    if canvas then
        local componentTypes = _buildComponentTypeMap(canvas)
        for _, role in pairs(componentTypes) do
            if role == "gate" then table.insert(options, "GATE RULES"); break end
        end
        -- ATTRIBUTION RULES only offered once some node has actually shown
        -- up ambiguous across a captured snapshot (see
        -- _recomputeAttributionRules) — nothing to show otherwise.
        if next(canvas.attributionRules or {}) ~= nil then
            table.insert(options, "ATTRIBUTION RULES")
        end
    end
    -- <MEDIUM> COLORS lets the user pick their own powered/unpowered
    -- display colors (default yellow/gray, or whatever this medium's own
    -- style says — see _currentMedium) instead of being stuck with the
    -- medium's built-in ones, plus per-source magnitude/color (PER-SOURCE
    -- SETTINGS — see _openPerSourceSettingsListMenu). Shown for any
    -- system, not just ELECTRICAL (every systemType has its own medium
    -- now — see model/media/registry.lua), gated only on componentTypes,
    -- not systemType (a system with nothing tagged yet still has a color
    -- scheme worth being able to set before placing anything).
    local sys = _findSystem(schematicStore.currentSystemId)
    if sys then table.insert(options, (_currentMedium().name or "ELECTRICAL") .. " COLORS") end
    -- Every row from here down is destructive and requires a sustained
    -- press-and-hold instead of a plain tap — the hold itself IS the
    -- confirmation (see _markConfirmMenu), so none of these pop up a
    -- separate "are you sure?" sub-menu. Each is colored by how
    -- destructive it actually is: yellow for CLEAR THIS SNAPSHOT (just the
    -- current combination), red for CLEAR ALL SNAPSHOTS/CLEAR PAGE (every
    -- snapshot, or the whole diagram). confirmRows tracks each one's
    -- actual index as it's conditionally inserted, rather than assuming a
    -- fixed position — gdsGui_schematic_openMenu's confirmIndex now
    -- accepts a list of {index, color} entries for exactly this (see its
    -- own comment).
    local confirmRows = {}
    -- CLEAR THIS SNAPSHOT only offered when the combination currently
    -- showing actually has one recorded (see gdsGui_schematic_hasSnapshot)
    -- — nothing to clear otherwise.
    if gdsGui_schematic_hasSnapshot(canvasName, gdsGui_schematic_computeSignature(canvasName)) then
        table.insert(options, "CLEAR THIS SNAPSHOT")
        table.insert(confirmRows, { index = #options, color = { 1, 1, 0, 1 } })
    end
    -- CLEAR ALL SNAPSHOTS -- unlike CLEAR THIS SNAPSHOT (just the current
    -- combination) or CLEAR PAGE just below (the whole diagram, snapshots
    -- included), this wipes every snapshot AND every learned/locked gate
    -- rule on the system while leaving the elements/wires/controls/
    -- annunciators themselves untouched -- "start teaching the engine over"
    -- without having to rebuild the diagram from scratch. Only offered when
    -- there's actually something to reset.
    if gdsGui_schematic_countSnapshots(canvasName) > 0 then
        table.insert(options, "CLEAR ALL SNAPSHOTS")
        table.insert(confirmRows, { index = #options })
    end
    table.insert(options, "CLEAR PAGE")
    table.insert(confirmRows, { index = #options })
    gdsGui_schematic_openMenu(canvasName, "DESIGN ACTIONS", options, "schematicDesignActionChosen", nil, confirmRows)
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — GATE RULES (inference-schematic-assistance plan, Phase
-- 5): lists every "gate"-role node (see model/graph.lua) with its current
-- rule status, then drills into one gate's plain-word rule text with a LOCK
-- action (see _lockGateRule) — all built from the library's generic
-- gdsGui_schematic_openMenu primitive, same as _openDesignActionsMenu above,
-- never touching the library's own element/control edit menu (componentType/
-- rules stay app-layer-opaque per CLAUDE.md's library/app boundary).
-------------------------------------------------------------------------------

-- Deterministic (sorted) gate id order, shared by the list menu below and
-- its onSelect callback (schematicGateRulesListChosen, further down the
-- file) so a row's tapped INDEX maps back to the same gate every time,
-- without having to stash the list itself in module state.
local function _sortedGateIds(canvas)
    local componentTypes = _buildComponentTypeMap(canvas)
    local gateIds = {}
    for id, role in pairs(componentTypes) do
        if role == "gate" then table.insert(gateIds, id) end
    end
    table.sort(gateIds)
    return gateIds
end

local function _openGateRulesListMenu(canvasName)
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    local gateIds = _sortedGateIds(canvas)
    local labelsById = _labelsByIdForCanvas(canvas)

    local options = {}
    for _, id in ipairs(gateIds) do
        local rule = canvas.rules and canvas.rules[id]
        local status = (_relays.rules[id] and "set") or (rule and rule.status) or "noRule"
        table.insert(options, (labelsById[id] or id) .. " (" .. status .. ")")
    end
    table.insert(options, "RETURN")
    gdsGui_schematic_openMenu(canvasName, "GATE RULES", options, "schematicGateRulesListChosen", nil, nil, 0.8)
end

local function _openGateRuleDetailMenu(canvasName, gateId)
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    local rule = canvas.rules and canvas.rules[gateId]
    local text = _formatRuleText(gateId, rule, _labelsByIdForCanvas(canvas))

    local options = {}
    -- Only a freshly-learned (not yet confirmed) rule can be locked — a
    -- rule that's already locked, or isn't learned at all yet, has nothing
    -- for this action to do (mirrors _lockGateRule's own no-op guard).
    if rule and rule.status == "learned" then table.insert(options, "LOCK THIS RULE") end
    table.insert(options, "RETURN")

    _relays.pendingRuleGateId = gateId
    gdsGui_schematic_openMenu(canvasName, gdsGui_schematic_elementPropertiesTitle(text), options, "schematicGateRuleDetailChosen", "schematicGateRuleDetailCancelled", nil, 0.8)
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — ATTRIBUTION RULES: same list/detail/LOCK shape as GATE
-- RULES just above, for a node ambiguous between 2+ simultaneously-active
-- sources (see model/learner.lua's findAttributionRule and
-- _recomputeAttributionRules) instead of a gate's own open/closed
-- position.
-------------------------------------------------------------------------------

-- Deterministic (sorted) id order over canvas.attributionRules' own keys
-- (every node that's EVER shown up ambiguous across a captured snapshot —
-- see _recomputeAttributionRules), same "stable row-to-id mapping without
-- stashing the list" convention as _sortedGateIds above.
local function _sortedAmbiguousNodeIds(canvas)
    local ids = {}
    for id in pairs(canvas.attributionRules or {}) do table.insert(ids, id) end
    table.sort(ids)
    return ids
end

local function _openAttributionRulesListMenu(canvasName)
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    local nodeIds = _sortedAmbiguousNodeIds(canvas)
    local labelsById = _labelsByIdForCanvas(canvas)

    local options = {}
    for _, id in ipairs(nodeIds) do
        local rule = canvas.attributionRules[id]
        local status = (rule and rule.status) or "noRule"
        table.insert(options, (labelsById[id] or id) .. " (" .. status .. ")")
    end
    table.insert(options, "RETURN")
    gdsGui_schematic_openMenu(canvasName, "ATTRIBUTION RULES", options, "schematicAttributionRulesListChosen", nil, nil, 0.8)
end

local function _openAttributionRuleDetailMenu(canvasName, nodeId)
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    local rule = canvas.attributionRules and canvas.attributionRules[nodeId]
    local text = _formatAttributionRuleText(nodeId, rule, _labelsByIdForCanvas(canvas))

    local options = {}
    if rule and rule.status == "learned" then table.insert(options, "LOCK THIS RULE") end
    table.insert(options, "RETURN")

    _pendingAttributionRuleNodeId = nodeId
    gdsGui_schematic_openMenu(canvasName, gdsGui_schematic_elementPropertiesTitle(text), options, "schematicAttributionRuleDetailChosen",
        "schematicAttributionRuleDetailCancelled", nil, 0.8)
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — ELECTRICAL COLORS: lets the user pick their own
-- powered/unpowered display color (default yellow/gray — see
-- ELECTRICAL_MEDIUM.style) instead of being stuck with the medium's
-- built-in ones. The SAME style table drives both forward prediction
-- (_solveCurrentSchematic) and backward deduction (_stateForColor/
-- inferGate/findSimplestRule), so picking a color here is what actually
-- "teaches" the inference model to recognize it — paint, prediction, and
-- deduction all stay in lockstep automatically, with no separate step.
--
-- One real caveat, called out in the swatch picker's own title text below
-- rather than hidden: changing this AFTER painting snapshots under the old
-- color doesn't retroactively relabel them. The snapshots still DISPLAY
-- correctly forever (an authored snapshot always wins over a prediction,
-- regardless of color scheme) — but _stateForColor's exact-match lookup
-- against the CURRENT style table means the deduction/rule-learner no
-- longer recognizes that old color as "powered", so a gate whose only
-- evidence came from pre-change snapshots reverts to unknown/noRule until
-- those combinations are re-painted in the new color.
-------------------------------------------------------------------------------

local function _openElectricalColorsMenu(canvasName)
    gdsGui_schematic_openMenu(canvasName, (_currentMedium().name or "ELECTRICAL") .. " COLORS",
        { "POWERED COLOR", "UNPOWERED COLOR", "PER-SOURCE SETTINGS", "RETURN" }, "schematicElectricalColorsChosen", nil)
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — PER-SOURCE SETTINGS: an individual source (BATTERY,
-- GENERATOR, ...) is given a nominal VOLTAGE and its own powered color (see
-- _colorForSource), so two sources sharing a voltage can read as the same
-- color or different ones. Purely a
-- display-layer setting consulted only by _solveCurrentSchematic's color
-- provenance step (see model/solver.lua's solveSourceAttribution), never
-- by the solver's own logical powered/unpowered vocabulary or the
-- deduction/rule-learning pipeline, which stay medium-wide and
-- source-blind exactly as before.
--
-- When a node is reached by more than one currently-active source at once
-- (a genuine tie, e.g. an unisolated bus-tie), _solveCurrentSchematic picks
-- the single highest-VOLTAGE contributor's color outright, as long as
-- every contributor's voltage is known (the higher-voltage source would
-- actually dominate/back-feed the lower one on a real bus). Contributors
-- tied at that voltage with different colors show an alternating dashed mix
-- of those colors, and so does every contributor when voltage is genuinely
-- unset on some of them.
-------------------------------------------------------------------------------

-- The palette name of a source's own color (see _colorForSource), or
-- "UNASSIGNED" if it has none yet (nil voltage reads as "? V" by its caller
-- instead of hitting this).
local function _sourceColorDescription(canvas, entity)
    local c = _colorForSource(canvas, entity)
    if not c then return "UNASSIGNED" end
    for i = 1, 5 do
        local paletteColor, paletteName = gdsGui_schematic_getColorPaletteEntry(i)
        if paletteColor and paletteColor[1] == c[1] and paletteColor[2] == c[2]
           and paletteColor[3] == c[3] and (paletteColor[4] or 1) == (c[4] or 1) then
            return paletteName
        end
    end
    return "CUSTOM"
end

local function _openPerSourceSettingsListMenu(canvasName)
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    local sourceIds = _sortedSourceIds(canvas)
    local labelsById = _labelsByIdForCanvas(canvas)

    local unit = _currentMedium().magnitudeUnit or "V"
    local options = {}
    for _, id in ipairs(sourceIds) do
        local entity = _findSourceEntity(canvas, id)
        local voltage = entity and entity.voltage
        local voltageDescription = voltage and (voltage .. ((entity and entity.voltageType) or unit)) or ("? " .. unit)
        local colorDescription = voltage and _sourceColorDescription(canvas, entity) or "default"
        table.insert(options, (labelsById[id] or id) .. " (" .. voltageDescription .. ", " .. colorDescription .. ")")
    end
    table.insert(options, "RETURN")
    gdsGui_schematic_openMenu(canvasName, "PER-SOURCE SETTINGS", options, "schematicPerSourceSettingsListChosen", nil, nil, 0.85)
end

local function _openPerSourceSettingDetailMenu(canvasName, sourceId)
    _pendingPerSourceTargetId = sourceId
    local canvas = _findSchematicCanvas()
    local labelsById = canvas and _labelsByIdForCanvas(canvas) or {}
    gdsGui_schematic_openMenu(canvasName, gdsGui_schematic_elementPropertiesTitle(labelsById[sourceId] or sourceId),
        { _currentMedium().magnitudeLabel or "VOLTAGE", "RETURN" },
        "schematicPerSourceSettingDetailChosen", "schematicPerSourceSettingDetailCancelled")
end

-- Full SELECT SYSTEM list — only ever shown for a system with no fixed
-- systemType (legacy data saved before systems were typed; see _openAddMenu).
-- Alphabetized (schematicCatalogSystemChosen matches by name, not row
-- index, so reordering this list needs no change there).
local function _openSystemSelectMenu(canvasName)
    local names = {}
    for _, sys in ipairs(SCHEMATIC_CATALOG) do table.insert(names, sys.system) end
    table.sort(names)
    table.insert(names, "RETURN")
    gdsGui_schematic_openMenu(canvasName, "SELECT SYSTEM", names, "schematicCatalogSystemChosen", nil)
end

-- 1st level of the ADD cascade now: one button per model/graph.lua node
-- role that at least one of sys's own catalog items actually declares, in
-- the order a user naturally thinks about a flow network: what starts it,
-- what carries it, what blocks it, where it ends. A "directionalGate"
-- (DIODE, CHECK VALVE) has no button of its own: it's a one-way gate (see
-- the Learn page's own "ONE-WAY GATE" explanation), listed under GATE
-- alongside the switches/valves — see _openTypeMenu.
-- A role with zero matching items for THIS system (ELECTRICAL/PNEUMATICS
-- have no "sink"-tagged item yet) just isn't offered — nothing to drill
-- into. OTHER covers any catalog item with no role at all (PRESSURIZATION's
-- CONTROLLER/MODE SWITCH — see those entries' own comments for why
-- they're deliberately untagged), only shown when sys actually has one.
-- ANNUNCIATOR is appended last instead of a RETURN row (RETURN's old
-- spot) — it's a catalog-wide item, not nested under any one role (see
-- gdsGui_schematic_armAnnunciatorCreation), so it shows the same
-- regardless of sys. There's still a way back up: the dedicated ACTIONS
-- button (schematicContextButtonPressed) reaches _openDesignActionsMenu
-- directly, so this level doesn't need its own RETURN row to get there.
-- Global, not local like its sibling helpers in this section — this file
-- is already at Lua's 200-top-level-local ceiling (see _LEARN_SCHEMATIC_RAW's
-- own comment on the same constraint), and this function's two callers
-- (_openAddMenu, schematicCatalogSystemChosen) call it just as well
-- through a global lookup.
function _openFundamentalsMenu(canvasName, sys)
    local roleOrder  = { "source", "path", "gate", "sink" }
    local roleLabels = { source = "SOURCE", path = "PATH", gate = "GATE", sink = "SINK" }
    local present, hasOther = {}, false
    for _, item in ipairs(sys.items) do
        local role = (item.componentType == "directionalGate") and "gate" or item.componentType
        if role then present[role] = true else hasOther = true end
    end
    -- SINK always shows regardless of present["sink"] -- unlike the other
    -- four roles, every system gets this button up front even before any
    -- sink-tagged catalog item exists for it (every system now has one --
    -- see TODO.md §4's catalog sweep, which gave PNEUMATICS its own
    -- BLEED AIR OUTLET -- but this still covers whatever future system adds
    -- its own sink-less gap). Tapping it just opens _openTypeMenu's own
    -- empty-list-plus-RETURN case until one does -- deliberately blank for
    -- now, not a bug.
    present.sink = true
    local names = {}
    for _, role in ipairs(roleOrder) do
        if present[role] then table.insert(names, roleLabels[role]) end
    end
    if hasOther then table.insert(names, "OTHER") end
    table.insert(names, "ANNUNCIATOR")
    -- Half the default menu width (0.8 of the canvas) — a short list of
    -- single-word button names doesn't need the full-width box.
    gdsGui_schematic_openMenu(canvasName, "ADD:", names, "schematicFundamentalChosen", nil, nil, 0.4)
end

-- Stable-sorts two parallel arrays (a menu's row labels and the matching
-- "row -> id" lookup built alongside them in the same loop, e.g.
-- _controlMenuIds) alphabetically by label, keeping each id matched to the
-- same label at its new position. Needed wherever a menu's onSelect
-- resolves the tapped row by INDEX into that id array rather than by
-- matching the option text itself (unlike schematicCatalogItemChosen's own
-- catalog list just below) — sorting names alone there would silently
-- point taps at the wrong item.
local function _sortParallelByLabel(names, ids)
    local order = {}
    for i = 1, #names do order[i] = i end
    table.sort(order, function(a, b) return names[a] < names[b] end)
    local sortedNames, sortedIds = {}, {}
    for i, idx in ipairs(order) do
        sortedNames[i] = names[idx]
        sortedIds[i] = ids[idx]
    end
    for i = 1, #names do names[i] = sortedNames[i]; ids[i] = sortedIds[i] end
end

-- 2nd level: every one of sys's own catalog items whose componentType
-- matches role ("OTHER" — see _openFundamentalsMenu above — matches an
-- item with none at all). PATH's own list gets one extra CONNECTOR row
-- appended, when the canvas actually has something to connect FROM (see
-- schematicCatalogItemChosen's own CONNECTOR branch below) — a plain wire
-- is itself a "path" in every sense that matters here, it just has no
-- fixed element/control shape to place and so no catalog entry of its own
-- (wires were never a catalog "kind" — see that same branch's comment).
-- RETURN steps back up to the fundamentals menu.
local function _openTypeMenu(canvasName, sys, role)
    local names = {}
    for _, item in ipairs(sys.items) do
        -- GATE also lists one-way gates (see _openFundamentalsMenu).
        local matches = (role == "OTHER" and not item.componentType) or item.componentType == role
            or (role == "gate" and item.componentType == "directionalGate")
        if matches then table.insert(names, item.label) end
    end
    -- Alphabetized — schematicCatalogItemChosen matches the tapped row by
    -- its label text against sys.items, not by row index, so reordering
    -- this list needs no change there (same reasoning for CONNECTOR/RETURN
    -- below, also matched by their own literal text).
    table.sort(names)
    if role == "path" then
        local canvas = _findSchematicCanvas()
        if canvas and (#canvas.elements + #canvas.controls) > 0 then
            table.insert(names, sys.connectorName or "CONNECTOR")
            if sys.loopName then table.insert(names, sys.loopName) end
        end
    end
    table.insert(names, "RETURN")
    -- Half the default menu width (0.8 of the canvas) — a short list of
    -- single-word item names doesn't need the full-width box.
    gdsGui_schematic_openMenu(canvasName, "ADD:", names, "schematicCatalogItemChosen", nil, nil, 0.4)
end

function schematicConnectorFromChosen(canvasName, index, optionText)
    if optionText == "RETURN" then
        if _catalogChosenSystem then _openTypeMenu(canvasName, _catalogChosenSystem, "path") end
        return
    end
    local fromId = _controlMenuIds[index]
    if not fromId then return end
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    -- Disarm any other pending placement/pick first (see
    -- gdsGui_schematic_armElementPlacement's own comment on why), then arm
    -- this one — same two-step order gdsGui_schematic_internal_
    -- onElementEditChosen's own ADD WIRE branch uses.
    gdsGui_schematic_cancelPlacement(canvasName)
    local detector = _findSourceEntity(canvas, fromId)
    if detector and _fireDetector.isDetector(detector) then
        canvas.pendingWirePortPick = fromId -- which plug first, same as from its own edit menu
    else
        canvas.pendingWireFromId = fromId
    end
end

-- The catalog entry matching the currently-open system's fixed type, or nil
-- for a legacy/untyped system (pre-dates "one system type per aircraft").
local function _currentSystemCatalogEntry()
    local sys = _findSystem(schematicStore.currentSystemId)
    return sys and sys.systemType and _findCatalogEntryForType(sys.systemType) or nil
end

-- ADD ELEMENT/CONTROL entry point: a typed system already knows which
-- catalog branch it belongs to, so it jumps straight to that FUNDAMENTALS
-- menu instead of making the user pick a system that's already decided.
-- Only a legacy/untyped system falls back to the full SELECT SYSTEM list.
local function _openAddMenu(canvasName)
    local entry = _currentSystemCatalogEntry()
    if entry then
        _catalogChosenSystem = entry
        _openFundamentalsMenu(canvasName, entry)
    else
        _openSystemSelectMenu(canvasName)
    end
end

function schematicCatalogSystemChosen(canvasName, index, optionText)
    if optionText == "RETURN" then
        _openDesignActionsMenu(canvasName)
        return
    end
    -- Matched by name, not index — _openSystemSelectMenu's own list is now
    -- alphabetized, so a row's position no longer lines up with
    -- SCHEMATIC_CATALOG's own (catalog-authoring) order.
    local sys = nil
    for _, candidate in ipairs(SCHEMATIC_CATALOG) do
        if candidate.system == optionText then sys = candidate; break end
    end
    if not sys then return end
    _catalogChosenSystem = sys
    _openFundamentalsMenu(canvasName, sys)
end

-- FUNDAMENTALS button tapped: SOURCE/PATH/GATE/SINK drill into that
-- role's own item list (_openTypeMenu); OTHER drills into the untagged
-- one; ANNUNCIATOR jumps straight to the name prompt instead (catalog-
-- wide, not nested under any role — see _openFundamentalsMenu above).
function schematicFundamentalChosen(canvasName, index, optionText)
    if optionText == "ANNUNCIATOR" then
        gdsGui_schematic_armAnnunciatorCreation(canvasName)
        return
    end
    local sys = _catalogChosenSystem
    if not sys then return end
    if optionText == "OTHER" then
        _openTypeMenu(canvasName, sys, "OTHER")
        return
    end
    local roleByLabel = { SOURCE = "source", PATH = "path", GATE = "gate", SINK = "sink" }
    local role = roleByLabel[optionText]
    if not role then return end
    _openTypeMenu(canvasName, sys, role)
end

function schematicCatalogItemChosen(canvasName, index, optionText)
    if optionText == "RETURN" then
        if _catalogChosenSystem then _openFundamentalsMenu(canvasName, _catalogChosenSystem) end
        return
    end
    local connectorName = _catalogChosenSystem and _catalogChosenSystem.connectorName or "CONNECTOR"
    local wantsLoop = _catalogChosenSystem ~= nil and _catalogChosenSystem.loopName == optionText
    if optionText == connectorName or wantsLoop then
        -- Lets the user pick ANY already-placed element or control as a
        -- wire's starting point, without first having to tap that item's
        -- own body and open its edit menu. Arms the exact same one-shot
        -- "stay armed, drag the loose end to whatever it should connect
        -- to" mechanism ADD WIRE on an element's/control's own edit menu
        -- already arms (gdsGui_schematic_internal_onElementEditChosen/
        -- onControlEditChosen's own canvas.pendingWireFromId — _findAnchor
        -- resolves either kind of id just as readily) — that existing
        -- per-item shortcut is completely untouched by this; both paths
        -- into the same wire-drawing flow now exist side by side.
        -- Reuses _controlMenuIds (see the CONTROL-MODE "SELECT CONTROL"
        -- menu further below, its other user) purely as a scratch "menu
        -- row -> id" map — the two flows are never open at once, and this
        -- rebuilds it fresh every time it opens anyway. No separate
        -- top-level local function for this — it has exactly one caller.
        local canvas = _findSchematicCanvas()
        if not canvas then return end
        _controlMenuIds = {}
        local names = {}
        for _, e in ipairs(canvas.elements) do
            if _fireDetector.isDetector(e) == wantsLoop then
                table.insert(_controlMenuIds, e.id)
                table.insert(names, e.label or e.id)
            end
        end
        if wantsLoop and #names == 0 then
            gdsGui_schematic_openMenu(canvasName, "PLACE A FIRE DETECTOR FIRST.\nA SENSING LOOP RUNS FROM ITS PLUGS.", {"OK"},
                "gdsGui_schematic_internal_onPlacementOverlapDismissed", nil)
            return
        end
        for _, c in ipairs(canvas.controls) do
            if not c.noAddWire and not wantsLoop then
                table.insert(_controlMenuIds, c.id)
                table.insert(names, c.label or c.id)
            end
        end
        _sortParallelByLabel(names, _controlMenuIds)
        table.insert(names, "RETURN")
        gdsGui_schematic_openMenu(canvasName, optionText .. " FROM:", names, "schematicConnectorFromChosen", nil)
        return
    end
    -- Matched by label, not index — _openTypeMenu's own list is filtered
    -- to one role at a time now, so a row's position in that list no
    -- longer lines up with its position in sys.items (labels are unique
    -- within one system, same assumption _currentSystemCatalogEntry's
    -- whole catalog already relies on).
    local sys = _catalogChosenSystem
    local item = nil
    if sys then
        for _, candidate in ipairs(sys.items) do
            if candidate.label == optionText then item = candidate; break end
        end
    end
    if not item then return end
    -- No "connector" kind left in SCHEMATIC_CATALOG — ADD WIRE on an
    -- element's own edit menu, or CONNECTOR above, cover that now (see
    -- gdsGui_schematic_internal_onElementEditChosen).
    if item.kind == "element" then
        gdsGui_schematic_armElementPlacement(canvasName, item.shapeType, item.abbrev or item.label, nil, item.label,
            item.defaultProperties, item.spritePath, item.gridW, item.gridH, item.componentType, item.terminals,
            item.suggestedName)
    elseif item.kind == "load" then
        -- Not a placement at all — see the catalog entry's own comment
        -- (ELECTRICAL's LIGHT/MOTOR/HEATER). Asks which bus this new load
        -- belongs to, then jumps straight into ADD LOAD for it.
        _openLoadBusPicker(canvasName, item.label)
    elseif #item.presets == 1 then
        gdsGui_schematic_armControlPlacement(canvasName, item.presets[1], item.abbrev or item.label, item.callbackFunc, item.label,
            item.spritePaths, item.overlaySpritePath, item.gridSize, item.colorDarkenMul, item.componentType, item.terminals)
    else
        _catalogChosenControlItem = item
        local names = {}
        for _, preset in ipairs(item.presets) do
            table.insert(names, #preset .. " (" .. table.concat(preset, "/") .. ")")
        end
        table.insert(names, "RETURN")
        gdsGui_schematic_openMenu(canvasName, item.label .. ": POSITIONS", names, "schematicCatalogPresetChosen", nil)
    end
end

function schematicCatalogPresetChosen(canvasName, index, optionText)
    if optionText == "RETURN" then
        if _catalogChosenSystem and _catalogChosenControlItem then
            _openTypeMenu(canvasName, _catalogChosenSystem, _catalogChosenControlItem.componentType or "OTHER")
        end
        _catalogChosenControlItem = nil
        return
    end
    local item = _catalogChosenControlItem
    if not item then return end
    local preset = item.presets[index]
    gdsGui_schematic_armControlPlacement(canvasName, preset, item.abbrev or item.label, item.callbackFunc, item.label,
        item.spritePaths, item.overlaySpritePath, item.gridSize, item.colorDarkenMul, item.componentType, item.terminals)
    _catalogChosenControlItem = nil
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — ADD LOAD: a bus's loads (entity.loads — see
-- _BUS_SPRITE_PATH's own comment further up) are plain data hanging off the
-- BUS element, never a node of their own on the canvas (same reasoning
-- ENGINE's FUEL FLOW property gives for not modeling current draw), so
-- creating or editing one never goes through armElementPlacement/
-- armControlPlacement — it's a NAME/AMPERAGE property grid of its own,
-- reached two ways: the green "+" row on a bus's own PROPERTIES menu
-- (schematicElementPropertiesExtraRows further down, bus already known), or
-- the catalog's LIGHT/MOTOR/HEATER shortcuts just above (bus picked first,
-- here). Every global below is a cross-call scratch var carrying state
-- across that grid's own open/save/cancel, same role _catalogChosenSystem/
-- _catalogChosenControlItem play for the cascade above — globals, not
-- locals (this file sits at Lua's 200-local ceiling), and global (not
-- local) functions too: _openLoadBusPicker is called from
-- schematicCatalogItemChosen above, textually before this section.
-------------------------------------------------------------------------------

-- The bus this load grid will save onto.
_pendingLoadBusId = nil
-- Which of that bus's entity.loads is being edited (1-based), or nil while
-- the grid is creating a brand new one instead.
_pendingLoadIndex = nil
-- The grid's own `rows` table, kept by reference (same "the app can read
-- back whatever the user entered after SAVE fires" convention
-- gdsGui_schematic_openPropertyGrid's own comment documents) — canvas.menu
-- itself is already gone by the time schematicLoadSaved runs.
_pendingLoadRows = nil
-- Pre-fills a freshly opened grid's own NAME row — set by
-- _openLoadBusPicker, read once by schematicLoadBusChosen, nil the rest of
-- the time (the bus's own "+" row opens straight into _openLoadPropertiesGrid
-- with no picker step, so it passes its own nil default instead of this).
_pendingLoadDefaultName = nil

-- All of canvas's BUS elements as parallel (names, ids) arrays, alphabetized
-- and matched by id rather than position — same shape CONNECTOR/SELECT
-- CONTROL above use, needed here too since two buses can share a label.
local function _busList(canvas)
    local names, ids = {}, {}
    for _, e in ipairs(canvas.elements) do
        if e.spritePath == _BUS_SPRITE_PATH then
            table.insert(names, e.label or e.id)
            table.insert(ids, e.id)
        end
    end
    _sortParallelByLabel(names, ids)
    return names, ids
end

-- Catalog LIGHT/MOTOR/HEATER entry point: which bus is this new load on? An
-- empty list (no bus placed yet) just falls back to _openTypeMenu's own
-- empty-list-plus-RETURN case, same as any other role with nothing to offer.
function _openLoadBusPicker(canvasName, defaultName)
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    local names, ids = _busList(canvas)
    _controlMenuIds = ids
    _pendingLoadDefaultName = defaultName
    table.insert(names, "RETURN")
    gdsGui_schematic_openMenu(canvasName, "ADD LOAD TO BUS:", names, "schematicLoadBusChosen", nil)
end

function schematicLoadBusChosen(canvasName, index, optionText)
    if optionText == "RETURN" then
        if _catalogChosenSystem then _openTypeMenu(canvasName, _catalogChosenSystem, "sink") end
        return
    end
    local busId = _controlMenuIds[index]
    if not busId then return end
    _openLoadPropertiesGrid(canvasName, busId, nil, _pendingLoadDefaultName)
end

-- Opens the NAME/AMPERAGE grid itself — creating a new load on busId
-- (loadIndex nil, name pre-filled from defaultName if given) or editing/
-- deleting entity.loads[loadIndex] (loadIndex set, defaultName ignored:
-- the existing load's own name wins). Row order matches
-- schematicLoadSaved's own [1]/[2] reads below.
function _openLoadPropertiesGrid(canvasName, busId, loadIndex, defaultName)
    local canvas = _findSchematicCanvas()
    local entity = canvas and _findSourceEntity(canvas, busId)
    if not entity then return end
    local existing = loadIndex and entity.loads and entity.loads[loadIndex]
    _pendingLoadBusId, _pendingLoadIndex = busId, loadIndex
    local rows = {
        { key = "name", label = "NAME", target = "field",
          value = (existing and existing.name) or defaultName or "" },
        { key = "amps", label = "AMPERAGE", target = "field", numeric = true,
          value = string.format("%g", (existing and existing.amps) or 0),
          slider = { min = 0, max = _BUS_LOAD_MAX_AMPS, unit = "A" } },
    }
    if existing then
        -- buttonColors (see schematic_gdsGuiLib.lua's own comment on it) is
        -- what makes this cell read as an action instead of a 3rd field —
        -- tapping it fires straight through to schematicLoadDeleted rather
        -- than waiting on this grid's own SAVE.
        table.insert(rows, { key = "__delete", label = "", value = "", choices = { "DELETE LOAD" },
            buttonColors = { {0.65, 0.18, 0.18, 1} },
            onChange = function() schematicLoadDeleted(canvasName) end })
    end
    _pendingLoadRows = rows
    gdsGui_schematic_openPropertyGrid(canvasName, existing and "EDIT LOAD" or "ADD LOAD",
        entity.label or entity.id, rows, true, "schematicLoadSaved", "schematicLoadCancelled")
end

function schematicLoadSaved(canvasName)
    local canvas = _findSchematicCanvas()
    local entity = canvas and _findSourceEntity(canvas, _pendingLoadBusId)
    local rows = _pendingLoadRows
    if entity and rows then
        entity.loads = entity.loads or {}
        local load = (_pendingLoadIndex and entity.loads[_pendingLoadIndex]) or {}
        load.name = rows[1].value
        load.amps = tonumber(rows[2].value) or 0
        if not _pendingLoadIndex then table.insert(entity.loads, load) end
        -- Not _resolveAndSaveSchematic() — that's a local defined further
        -- down the file (BUS PROPERTIES section), out of scope this early;
        -- these are the exact same two calls it wraps.
        _requestSchematicSave()
        _applySolvedColorsToCurrentCombination()
    end
    _pendingLoadBusId, _pendingLoadIndex, _pendingLoadRows = nil, nil, nil
end

function schematicLoadCancelled(canvasName)
    _pendingLoadBusId, _pendingLoadIndex, _pendingLoadRows = nil, nil, nil
end

-- Fired by the EDIT LOAD grid's own DELETE row (see _openLoadPropertiesGrid)
-- while that grid is still open, so — unlike SAVE/CANCEL above, which the
-- library itself closes before calling out — this closes it explicitly.
function schematicLoadDeleted(canvasName)
    local canvas = _findSchematicCanvas()
    local entity = canvas and _findSourceEntity(canvas, _pendingLoadBusId)
    if entity and entity.loads and _pendingLoadIndex then
        table.remove(entity.loads, _pendingLoadIndex)
        _requestSchematicSave()
        _applySolvedColorsToCurrentCombination()
    end
    _pendingLoadBusId, _pendingLoadIndex, _pendingLoadRows = nil, nil, nil
    gdsGui_schematic_closeMenu(canvasName)
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — CONTROL-MODE "SELECT CONTROL" -> "SELECT POSITION" MENUS
-- Same "RETURN" convention as the design-mode cascade above.
-------------------------------------------------------------------------------

local function _openControlActionsMenu(canvasName)
    local canvas = _findSchematicCanvas()
    if not canvas or #canvas.controls == 0 then return end
    gdsGui_schematic_openMenu(canvasName, "CONTROL ACTIONS", {"SELECT CONTROL"}, "schematicControlActionChosen", nil)
end

local function _openSelectControlMenu(canvasName)
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    _controlMenuIds = {}
    local names = {}
    for _, c in ipairs(canvas.controls) do
        if not c.hidden then -- e.g. GEAR: set by its own buttons
            table.insert(_controlMenuIds, c.id)
            table.insert(names, c.label or c.id)
        end
    end
    _sortParallelByLabel(names, _controlMenuIds)
    table.insert(names, "RETURN")
    gdsGui_schematic_openMenu(canvasName, "SELECT CONTROL", names, "schematicControlChosen", nil)
end

function schematicControlChosen(canvasName, index, optionText)
    if optionText == "RETURN" then
        _openControlActionsMenu(canvasName)
        return
    end
    local controlId = _controlMenuIds[index]
    if not controlId then return end
    local canvas = _findSchematicCanvas()
    local control = canvas and canvas.controls
    local found = nil
    if control then
        for _, c in ipairs(control) do
            if c.id == controlId then found = c end
        end
    end
    if not found then return end
    _controlMenuSelectedId = controlId
    local names = {}
    for _, p in ipairs(found.positions) do table.insert(names, p) end
    table.insert(names, "RETURN")
    gdsGui_schematic_openMenu(canvasName, (found.label or controlId) .. ": POSITION", names,
        "schematicControlPositionChosen", nil)
end

function schematicControlPositionChosen(canvasName, index, optionText)
    if optionText == "RETURN" then
        _openSelectControlMenu(canvasName)
        _controlMenuSelectedId = nil
        return
    end
    if not _controlMenuSelectedId then return end
    gdsGui_schematic_setControlPosition(canvasName, _controlMenuSelectedId, index - 1)
    _controlMenuSelectedId = nil
end

-- Dedicated "+" dock button (schematicAddBtn, top-right of the canvas, design
-- mode only): the sole entry point into the ADD cascade ((SYSTEM >)
-- FUNDAMENTALS > TYPE > POSITIONS, see _openAddMenu), now that it's no
-- longer one of the ACTIONS menu's options. Same reentrancy guard as
-- schematicContextButtonPressed below — opening a brand new top-level menu
-- while a cascade from either entry point is already mid-flight would
-- silently clobber it and orphan its tracking locals (see
-- gdsGui_schematic_isMenuOpen).
-- The other two dock tools stay put and stay visible while one is active —
-- its popup, which always opens just left of the dock at the canvas's top
-- edge (see _toolPopupOrigin in schematic_gdsGuiLib.lua), doesn't depend on
-- which slot the active tool's own button sits in.
local function _enterSchematicTool(tool)
    _activeSchematicTool = tool
end

-- Resets the tool that was active back to "released". A mode switch to
-- control mode ends the active tool too (setMode clears paint/panel/menu
-- state), but only in design mode does the button itself need resetting —
-- control mode already deactivates all three dock tools' sprites.
local function _exitSchematicTool()
    if not _activeSchematicTool then return end
    local name = _SCHEMATIC_DOCK_TOOLS[_activeSchematicTool]
    _activeSchematicTool = nil
    gdsGui_schematic_setMenuAnchorButton("mainCanvas", nil)
    if name and gdsGui_schematic_getMode("mainCanvas") == "design" then
        gdsGui_button_setState(name, "released")
    end
end

-- Whether the active tool still has anything open — polled every frame in
-- love.update() so a tool that ends on its own (ADD's flow finishing or
-- being cancelled, a mode switch, a system reload) restores the dock the
-- same as the user toggling the tool's own button off.
local function _schematicToolStillActive(tool)
    if tool == "paint" then
        return gdsGui_schematic_isPaintModeActive("mainCanvas")
    elseif tool == "annunciator" then
        return gdsGui_schematic_isAnnunciatorPanelOpen("mainCanvas")
    elseif tool == "add" then
        -- Any step of the ADD flow: a catalog menu, an armed tap-to-place,
        -- or the ELEMENT PROPERTIES grid that follows the tap.
        return gdsGui_schematic_isMenuOpen("mainCanvas") or gdsGui_schematic_isPlacementArmed("mainCanvas")
            or gdsGui_textPrompt_isOpen()
    elseif tool == "backGround" then
        return gdsGui_schematic_isMenuOpen("mainCanvas")
    end
    return false
end

-- Dedicated "+" dock button (schematicAddBtn, top-right of the canvas, design
-- mode only): the sole entry point into the ADD cascade ((SYSTEM >)
-- FUNDAMENTALS > TYPE > POSITIONS, see _openAddMenu). A sticky toggle like
-- PAINT/ANNUNCIATOR:
-- switching it on opens the cascade pinned beside the dock; switching it
-- off abandons whatever step of the flow is open. Same reentrancy guard as
-- schematicContextButtonPressed below — opening a brand new top-level menu
-- while another cascade is already mid-flight would silently clobber it and
-- orphan its tracking locals (see gdsGui_schematic_isMenuOpen).
function schematicAddBtnPressed(newState)
    if newState == globApp.BUTTON_STATES.PRESSED then
        if gdsGui_schematic_isMenuOpen("mainCanvas") or gdsGui_schematic_getMode("mainCanvas") ~= "design" then
            gdsGui_button_setState("schematicAddBtn", "released")
            return
        end
        _enterSchematicTool("add")
        gdsGui_schematic_setMenuAnchorButton("mainCanvas", "schematicAddBtn")
        _openAddMenu("mainCanvas")
    else
        gdsGui_schematic_closeMenu("mainCanvas")
        gdsGui_schematic_cancelPlacement("mainCanvas")
        _exitSchematicTool()
    end
end

-- Builds the BACKGROUND tool's toggle menu from the current aircraft's own
-- four layer flags (_BACKGROUND_LAYERS) — iOS-style ON/OFF switches, one per
-- layer, that flip and apply live without closing the menu (see
-- gdsGui_schematic_openMenu's own toggleStates comment). No aircraft open
-- (shouldn't happen — the dock only exists once one is) reads every switch
-- as on, matching _applySchematicBackgrounds' own nil-aircraft default.
-- POWERPLANT collapses this to a single ENGINE switch instead — see
-- _applySchematicBackgrounds' own POWERPLANT branch for why ASU/GPU/FUEL
-- TRUCK aren't offered there at all. Global, not local: see
-- _BACKGROUND_LAYERS' own comment.
function _openBackgroundMenu(canvasName)
    local aircraft = _findCurrentAircraft()
    local sys = schematicStore and _findSystem(schematicStore.currentSystemId)
    if sys and sys.systemType == POWERPLANT_SYSTEM_TYPE then
        gdsGui_schematic_openMenu(canvasName, "SHOW ON CANVAS", {"ENGINE"}, "schematicBackgroundToggled",
            nil, nil, nil, {sys.bgEngine ~= false})
        return
    end
    local labels, states = {}, {}
    for _, layer in ipairs(_BACKGROUND_LAYERS) do
        table.insert(labels, layer.label)
        table.insert(states, not aircraft or aircraft[layer.field] ~= false)
    end
    gdsGui_schematic_openMenu(canvasName, "SHOW ON CANVAS", labels, "schematicBackgroundToggled", nil, nil, nil, states)
end

-- Fired by a tap on one of _openBackgroundMenu's switches (toggleStates —
-- see gdsGui_schematic_openMenu); the menu stays open, so this just persists
-- the flipped layer onto the current aircraft and re-applies all four to
-- mainCanvas for an immediate live preview (cheap: four nil checks and at
-- most four image lookups, not worth special-casing to just the one that
-- changed). POWERPLANT's single ENGINE switch persists onto the system
-- itself (bgEngine) instead of the aircraft, same branch as
-- _applySchematicBackgrounds/_openBackgroundMenu.
function schematicBackgroundToggled(canvasName, index, optionText, newState)
    local aircraft = _findCurrentAircraft()
    local sys = schematicStore and _findSystem(schematicStore.currentSystemId)
    if sys and sys.systemType == POWERPLANT_SYSTEM_TYPE then
        sys.bgEngine = newState
        _applySchematicBackgrounds(aircraft, sys)
        _saveSchematicStore()
        return
    end
    local layer = _BACKGROUND_LAYERS[index]
    if not aircraft or not layer then return end
    aircraft[layer.field] = newState
    _applySchematicBackgrounds(aircraft, sys)
    _saveSchematicStore()
end

-- Dedicated BACKGROUND dock button (schematicBackGroundBtn, just below
-- ADD/PAINT/ANNUNCIATOR): opens _openBackgroundMenu pinned beside it, same
-- sticky-toggle + reentrancy-guard convention as schematicAddBtnPressed
-- above (its menu is a real canvas.menu too, so the same "don't clobber an
-- already-open cascade" guard applies). Switching the dock button off just
-- closes the menu — every toggle inside it already applied live via
-- schematicBackgroundToggled, so there's nothing left to commit or discard.
function schematicBackGroundBtnPressed(newState)
    if newState == globApp.BUTTON_STATES.PRESSED then
        if gdsGui_schematic_isMenuOpen("mainCanvas") or gdsGui_schematic_getMode("mainCanvas") ~= "design" then
            gdsGui_button_setState("schematicBackGroundBtn", "released")
            return
        end
        _enterSchematicTool("backGround")
        gdsGui_schematic_setMenuAnchorButton("mainCanvas", "schematicBackGroundBtn")
        _openBackgroundMenu("mainCanvas")
    else
        gdsGui_schematic_closeMenu("mainCanvas")
        _exitSchematicTool()
    end
end

-- Dedicated brush dock button (schematicPaintBtn, just below ADD): a sticky
-- toggle, so newState reflects which way it was just switched (see the
-- button's own "toggle" type comment at its gdsGui_button_create call) —
-- armed/disarmed directly rather than via gdsGui_schematic_togglePaintMode,
-- so this always matches what the button itself just displayed regardless
-- of whether the library's paintMode had already been disarmed some other
-- way (a mode switch or project reload — see love.update's poll below,
-- which corrects the button back to "released" when that happens; a drag
-- on empty canvas space while armed just pans the view instead, it's not a
-- disarm). No
-- isMenuOpen reentrancy guard needed, unlike schematicAddBtnPressed above —
-- gdsGui_schematic_pressed checks canvas.menu before ever consulting
-- canvas.paintMode, so arming it under an open menu is inert until that
-- menu closes, not a clobber.
function schematicPaintBtnPressed(newState)
    if newState == globApp.BUTTON_STATES.PRESSED then
        gdsGui_schematic_armPaintMode("mainCanvas")
        _enterSchematicTool("paint")
    else
        gdsGui_schematic_disarmPaintMode("mainCanvas")
        _exitSchematicTool()
    end
end

-- Dedicated annunciator dock button (schematicAnnunciatorBtn, just below
-- PAINT): same sticky-toggle convention as schematicPaintBtnPressed above —
-- newState reflects which way it was just switched, and love.update's poll
-- (see _prevSchematicAnnunciatorPanelOpen) corrects it back to "released" if
-- the panel ever closes some other way (mode switch, or PAINT/ADD taking
-- over via gdsGui_schematic_cancelPlacement).
function schematicAnnunciatorBtnPressed(newState)
    local open = newState == globApp.BUTTON_STATES.PRESSED
    gdsGui_schematic_setAnnunciatorPanelOpen("mainCanvas", open)
    if open then _enterSchematicTool("annunciator") else _exitSchematicTool() end
end

-- Single consolidated "ACTIONS" button: design mode offers clearing the
-- current combination's snapshot, undoing, and resetting (clearing) the
-- whole page; control mode offers operating a control. Snapshot capture is
-- its own dedicated SNAPSHOT button, and adding an element/control its own
-- dedicated "+" button above — neither is part of this menu.
function schematicContextButtonPressed()
    -- A multi-step cascade (e.g. ADD ELEMENT/CONTROL -> ELECTRICAL ->
    -- SWITCH -> POSITIONS) is itself built out of canvas.menu opens/
    -- replacements chained from that SAME menu's own onSelect callbacks —
    -- intended and left alone. This button is an unrelated entry point
    -- though: opening a brand new top-level menu here while one of those
    -- cascades is already mid-flight would silently clobber it and orphan
    -- its tracking locals (see gdsGui_schematic_isMenuOpen).
    if gdsGui_schematic_isMenuOpen("mainCanvas") then return end
    local mode = gdsGui_schematic_getMode("mainCanvas")
    if mode == "design" then
        _openDesignActionsMenu("mainCanvas")
    else
        _openControlActionsMenu("mainCanvas")
    end
end

function schematicDesignActionChosen(canvasName, index, optionText)
    if optionText == "CLEAR THIS SNAPSHOT" then
        -- Only ever reaches here via the sustained hold DESIGN ACTIONS'
        -- own confirmRows gates it behind (see _openDesignActionsMenu
        -- above) — a plain tap-release on this row is swallowed before
        -- onSelect ever fires. Deletes only the snapshot for whichever
        -- control-position combination is currently showing, not every
        -- snapshot on the system (that's CLEAR ALL SNAPSHOTS' job).
        -- Undo-able: pushed onto the undo stack first, same as CLEAR PAGE,
        -- so "UNDO LAST ACTION" brings it back.
        gdsGui_schematic_pushUndo(canvasName)
        gdsGui_schematic_removeSnapshot(canvasName, gdsGui_schematic_computeSignature(canvasName))
        -- Same reasoning as every snapshot-commit call site (capture,
        -- OVERWRITE, CAPTURE AS SHOWN/ANYWAY): removing a snapshot changes
        -- the evidence canvas.rules/attributionRules were learned from, so
        -- the AI panel's confidence score (read off those tables once this
        -- combination no longer has an exact snapshot of its own) must be
        -- rebuilt here too, not left scored off a rule that may have
        -- counted the just-deleted snapshot as one of its examples.
        _recomputeDeducedGateStates()
        _applySolvedColorsToCurrentCombination()
        _schematicDirty = true
        _saveCurrentSystem()
    elseif optionText == "CLEAR ALL SNAPSHOTS" then
        -- Only ever reaches here via the sustained hold DESIGN ACTIONS'
        -- own confirmRows gates it behind — same "the hold IS the
        -- confirmation" treatment as CLEAR PAGE below, no separate
        -- CONTINUE/CANCEL popup. Wipes every snapshot AND every learned/
        -- locked gate/attribution rule on the system while leaving the
        -- elements/wires/controls/annunciators themselves untouched —
        -- "start teaching the engine over" without rebuilding the diagram.
        -- Undo-able, same as every other destructive row here.
        local canvas = _findSchematicCanvas()
        if canvas then
            gdsGui_schematic_pushUndo(canvasName)
            canvas.snapshots = {}
            -- Cleared outright (not left to _recomputeDeducedGateStates'
            -- own _recomputeGateRules/_recomputeAttributionRules passes
            -- below) — specifically to override those passes' usual
            -- "never touch a LOCKED rule" protection — this is meant to
            -- wipe every taught rule, confirmed or not, same as
            -- _clearMainCanvas' own unconditional canvas.rules = {} on a
            -- full CLEAR PAGE.
            canvas.rules = {}
            canvas.attributionRules = {}
            _recomputeDeducedGateStates()
            _applySolvedColorsToCurrentCombination()
            _schematicDirty = true
            _saveCurrentSystem()
            _setSnapshotLabelText(0)
        end
    elseif optionText == "UNDO LAST ACTION" then
        gdsGui_schematic_undo(canvasName)
        _schematicDirty = true
        _saveCurrentSystem()
    elseif optionText == "GATE RULES" then
        _openGateRulesListMenu(canvasName)
    elseif optionText == "ATTRIBUTION RULES" then
        _openAttributionRulesListMenu(canvasName)
    elseif optionText == (_currentMedium().name or "ELECTRICAL") .. " COLORS" then
        _openElectricalColorsMenu(canvasName)
    elseif optionText == "CLEAR PAGE" then
        -- CLEAR PAGE only ever reaches here via the sustained hold the
        -- DESIGN ACTIONS menu's own confirmRows gates it behind (see
        -- _openDesignActionsMenu above) — a plain tap-release on this row is
        -- swallowed before onSelect ever fires. Safe to act immediately.
        -- Wipes every element/wire/control/snapshot from the live canvas and
        -- persists the now-blank page. Irreversible, hence the hold (and
        -- hence pushing an undo snapshot first, so "UNDO LAST ACTION" can
        -- bring it all back).
        gdsGui_schematic_pushUndo(canvasName)
        _clearMainCanvas()
        _schematicDirty = true
        _saveCurrentSystem()
        _setSnapshotLabelText(0)
    end
end

-- Control mode is pure "operate": the only menu action is picking a control
-- to cycle without having to find it on the (possibly zoomed/panned) canvas.
-- Color assignment lives in design mode's ACTIONS menu; snapshot capture is
-- the dedicated SNAPSHOT button (design-mode only).
function schematicControlActionChosen(canvasName, index, optionText)
    if optionText == "SELECT CONTROL" then
        _openSelectControlMenu(canvasName)
    end
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — SCHEMATIC HOME (NEW AIRCRAFT / MY AIRCRAFT)
-- The top landing point for the whole System Schematic flow.
-------------------------------------------------------------------------------

-- The systems gallery's header reads "<AIRCRAFT NAME> SYSTEMS" once an
-- aircraft is open, so it's clear at a glance whose systems are listed.
local function _aircraftSystemsTitle(aircraft)
    return string.upper(aircraft.name) .. " SYSTEMS"
end

-- Keeps the "MY AIRCRAFT" button in sync with whether there's anything to
-- open; called whenever SchematicHome is (re)entered and after an aircraft
-- is deleted.
local function _refreshSchematicHomeAvailability()
    gdsGui_button_setState("schematicHomeMyAircraft",
        (#schematicStore.aircraft > 0) and "released" or "deactivated")
end

-- Opens the NAME NEW AIRCRAFT prompt directly.
function schematicHomeNewPressed()
    gdsGui_textPrompt_open("NAME NEW AIRCRAFT", "Aircraft " .. schematicStore.nextAircraftNum, 24,
        "schematicNewAircraftConfirmed", nil)
end

-- Holds the just-named aircraft's name while the required thumbnail-type
-- picker (below) is open; the aircraft record itself isn't created until a
-- thumbnail is actually chosen, so "require a thumbnail" is enforced simply
-- by there being no other path to an aircraft record existing.
local _pendingNewAircraftName = nil

-- A brand-new aircraft has no systems yet, so it lands on its (all-empty-
-- placeholder) systems gallery rather than straight into the canvas — see
-- navGoToAircraftSystems. Name is confirmed first, then the user must pick
-- one of AIRCRAFT_THUMBNAILS before the record is actually created (see
-- schematicAircraftThumbnailChosen).
function schematicNewAircraftConfirmed(name)
    if name == "" then name = "Aircraft " .. schematicStore.nextAircraftNum end
    _pendingNewAircraftName = name
    local images = {}
    for _, t in ipairs(AIRCRAFT_THUMBNAILS) do
        table.insert(images, { path = t.path, label = t.label })
    end
    gdsGui_choiceMenu_openImagePicker("SELECT AIRCRAFT TYPE", images, {"CANCEL"},
        "schematicAircraftThumbnailChosen", "schematicAircraftThumbnailCancelled")
end

-- optionText is the chosen image's label (e.g. "HELICOPTER") or "CANCEL".
-- id is a GDS-format unique serial (gdsGui_saveLoad_createIdNumber, from
-- saveLoad_gdsGuiLib.lua) rather than a simple incrementing counter, so
-- aircraft records stay unambiguously identifiable even if saves are merged,
-- edited by hand, or a counter ever gets out of sync.
function schematicAircraftThumbnailChosen(optionText)
    local name = _pendingNewAircraftName
    _pendingNewAircraftName = nil
    if optionText == "CANCEL" or not name then return end
    local chosen
    for _, t in ipairs(AIRCRAFT_THUMBNAILS) do
        if t.label == optionText then chosen = t end
    end
    if not chosen then return end

    local id = gdsGui_saveLoad_createIdNumber(schematicStore.aircraft, "id", 17)
    schematicStore.nextAircraftNum = schematicStore.nextAircraftNum + 1
    local now = os.date("%Y-%m-%d %H:%M:%S")
    table.insert(schematicStore.aircraft, {
        id = id, name = name, createdAt = now, modifiedAt = now, systems = {}, thumbnail = chosen.key,
        -- BACKGROUND tool's four layers (_BACKGROUND_LAYERS) — every layer
        -- on by default, matching the look every aircraft had before this
        -- toggle existed (see _applySchematicBackgrounds).
        bgAircraft = true, bgAsu = true, bgGpu = true, bgFuel = true,
    })
    schematicStore.currentAircraftId = id
    _saveSchematicStore()
    navGoToAircraftSystems()
end

-- Tapping outside the picker (or CANCEL) aborts the whole "new aircraft"
-- flow — no record was ever created, so there's nothing to undo.
function schematicAircraftThumbnailCancelled()
    _pendingNewAircraftName = nil
end

-- Single consolidated entry point: opens the aircraft gallery that handles
-- both opening an aircraft and editing it (rename/delete), chosen per-aircraft
-- from the action menu in schematicAircraftGallerySelected below.
function schematicHomeMyAircraftPressed()
    gdsGui_schematicGallery_setItems("aircraftGallery", _aircraftGalleryItems())
    _navSyncAll("AircraftGallery")
    gdsGui_page_switch("LoadingAircraftGallery", 12, 2, false)
end

-- Tapping an aircraft opens an action menu rather than jumping straight into
-- it, so the same gallery covers opening, renaming, and deleting.
function schematicAircraftGallerySelected(galleryName, aircraftId)
    local aircraft = _findAircraft(aircraftId)
    if not aircraft then return end
    -- The DEMO AIRCRAFT has nothing to RENAME/DELETE (it ships fixed, same
    -- as every one of its systems — see _buildDemoAircraft), so its tile
    -- skips the action menu entirely and opens straight into its systems
    -- gallery instead.
    if aircraft.isDemo then
        schematicStore.currentAircraftId = aircraftId
        navGoToAircraftSystems()
        return
    end
    _manageMenuAircraftId = aircraftId
    -- DELETE (index 4) is this menu's own confirmIndex row — holding IT down
    -- for the usual hold duration is the whole confirmation, no separate
    -- "DELETE \"X\"?" popup. OPEN AIRCRAFT/RENAME/EXPORT AIRCRAFT/CANCEL stay
    -- plain-tap.
    gdsGui_schematicGallery_openMenu(galleryName, aircraft.name,
        {"OPEN AIRCRAFT", "RENAME", "EXPORT AIRCRAFT", "DELETE", "CANCEL"},
        "schematicAircraftActionChosen", nil, 4)
end

-- EXPORT AIRCRAFT counterpart to testingExportDemoAircraftPressed (Settings'
-- TESTING (DEV ONLY) row), but a real, always-available feature rather than a
-- dev-only one, reached from any non-demo aircraft's action menu above.
-- Writes the aircraft record to its own file as plain Lua source
-- (table.show, the same serializer schematicStore/appSettings already use)
-- and hands it to the native share sheet on iOS (love.system.shareFile) so
-- it can go straight to Drive/AirDrop/etc.; everywhere else (desktop, during
-- dev) there's no share sheet binding, so this just reports where the file
-- landed on disk instead. The file name folds in both the aircraft's own
-- name (sanitized to safe filename characters, for a human-readable file)
-- and its own unique id (gdsGui_saveLoad_createIdNumber, so RENAME can never
-- collide two aircraft onto it) -- name alone would let two aircraft sharing
-- a display name silently overwrite each other's export. Extension is the
-- dedicated .aeroref (not .lua, even though the content IS plain Lua source,
-- same as every other gdsGui_saveLoad file) -- love-ios.plist declares the
-- com.gds.aeroref.aircraft UTI for exactly this extension, which is what
-- lets iOS offer "Open In AeroRef"/list AeroRef in the share sheet for a
-- file like this one (see love.filedropped below).
function _exportAircraft(aircraftId)
    local aircraft = _findAircraft(aircraftId)
    if not aircraft then return end
    local safeName = aircraft.name:gsub("[^%w%-]", "_")
    local fileName = "aircraftExport_" .. safeName .. "_" .. aircraft.id .. ".aeroref"
    local ok, err = love.filesystem.write(fileName, table.show(aircraft, "aircraftExport"))
    if not ok then
        gdsGui_choiceMenu_open("Export failed: " .. tostring(err), {"OK"}, nil, nil)
        return
    end
    if love.system.shareFile then
        love.system.shareFile(love.filesystem.getSaveDirectory() .. "/" .. fileName)
    else
        gdsGui_choiceMenu_open("Exported to " .. fileName .. " in:\n" .. love.filesystem.getSaveDirectory(),
            {"OK"}, nil, nil)
    end
end

-- Fixed filename love.system.pickFile() copies the user's chosen file to
-- (see wrap_System.cpp's pickFile/pickFileResult, added to the vendored
-- engine under ~/softDev/love2d_AeroRef for exactly this) -- polled for in
-- love.update below. One fixed name is all this needs since only one pick
-- can ever be in flight at a time. Global, not local: main.lua is at Lua's
-- 200-local ceiling.
_AIRCRAFT_IMPORT_PENDING_FILE = "aircraftImportPending.aeroref"

-- Same idea as _AIRCRAFT_IMPORT_PENDING_FILE just above, but for the OTHER
-- native iOS capture (love.system.setOpenedFileDestination/
-- openedFileResult, also added to the vendored engine): a file iOS hands
-- this app via "Open In AeroRef"/the Files share sheet, cold launch or
-- already running -- see that pair's own comment in ios.mm for why this
-- exists as a separate native capture at all (SDL's own scene delegate
-- doesn't turn that hand-off into love.filedropped on iOS). Kept as its
-- own distinct fixed filename, not reusing _AIRCRAFT_IMPORT_PENDING_FILE,
-- so an in-flight pickFile pick and an incoming share-sheet file can never
-- collide on the same path.
_AIRCRAFT_OPENED_FILE_PENDING = "aircraftOpenedPending.aeroref"

-- IMPORT counterpart to _exportAircraft above, reached from SchematicHome's
-- own IMPORT tile rather than a per-aircraft menu (there's no aircraft to
-- pick it from yet -- importing is how one shows up). On iOS this pops the
-- native document picker (love.system.pickFile) so the user can browse
-- Files/Drive/AirDrop-saved files directly; the actual import happens later,
-- once love.update's poll below sees pickFileResult() come back non-nil.
-- Everywhere else (desktop, during dev) there's no picker binding, so this
-- instead lists whatever aircraftExport_*.aeroref files are already sitting
-- in this machine's own save directory (e.g. dropped there by hand, same as
-- the dev-only demo import) and lets the user choose one directly. A third
-- route entirely -- iOS's "Open In AeroRef"/share sheet handing a .aeroref
-- file straight to the app -- doesn't go through this button at all; see
-- love.filedropped below.
function schematicHomeImportPressed()
    if love.system.pickFile then
        love.system.pickFile(love.filesystem.getSaveDirectory() .. "/" .. _AIRCRAFT_IMPORT_PENDING_FILE)
        return
    end
    local candidates = {}
    for _, name in ipairs(love.filesystem.getDirectoryItems("")) do
        if name:match("^aircraftExport_.*%.aeroref$") then
            table.insert(candidates, name)
        end
    end
    if #candidates == 0 then
        gdsGui_choiceMenu_open(
            "No aircraftExport_*.aeroref found in:\n" .. love.filesystem.getSaveDirectory(),
            {"OK"}, nil, nil)
        return
    end
    table.insert(candidates, "CANCEL")
    gdsGui_choiceMenu_open("IMPORT AIRCRAFT:", candidates, "schematicImportAircraftFileChosen", nil)
end

function schematicImportAircraftFileChosen(optionText)
    if not optionText or optionText == "CANCEL" then return end
    _importAircraftFile(optionText)
end

-- Shared by both the iOS picker path (love.update's poll, below) and the
-- desktop file-choice fallback above. fileName is relative to the save
-- directory. Always assigns a fresh id (gdsGui_saveLoad_createIdNumber)
-- rather than keeping whatever the export carried -- unlike the dev-only
-- demo import's fixed "aircraft_demo" slot, a real imported aircraft has no
-- single reserved id to land on, and keeping the old one risks colliding
-- with an aircraft already created independently on this machine.
--
-- Uses gdsGui_saveLoad_loadUntrustedDataFile rather than
-- gdsGui_saveLoad_loadFileContents: this file came from outside the device
-- (AirDrop/Drive/Files/a drag-and-drop), so it's parsed as inert data, never
-- run as Lua -- a crafted "export" can't do anything beyond fail validation.
function _importAircraftFile(fileName)
    local imported, loadErr = gdsGui_saveLoad_loadUntrustedDataFile(fileName)
    if not imported or type(imported) ~= "table" or type(imported.systems) ~= "table" then
        gdsGui_choiceMenu_open("Could not import " .. fileName .. " -- not a valid aircraft export." ..
            (loadErr and ("\n(" .. tostring(loadErr) .. ")") or ""),
            {"OK"}, nil, nil)
        return
    end
    imported.isDemo = nil
    imported.id = gdsGui_saveLoad_createIdNumber(schematicStore.aircraft, "id", 17)
    imported.modifiedAt = os.date("%Y-%m-%d %H:%M:%S")
    -- See _fileImportedThisBoot's own comment -- a same-boot cold-launch
    -- import (love.filedropped, dispatched before love.update's first tick)
    -- needs this set before that tick's deferred resume check runs.
    _fileImportedThisBoot = true
    table.insert(schematicStore.aircraft, 1, imported)
    _saveSchematicStore()
    _refreshSchematicHomeAvailability()
    gdsGui_schematicGallery_setItems("aircraftGallery", _aircraftGalleryItems())
    -- Land directly on the new aircraft's systems gallery, same as tapping
    -- OPEN AIRCRAFT on an existing one (schematicAircraftActionChosen above)
    -- -- whether this import came from the IMPORT tile, the native iOS
    -- picker, or an "Open In AeroRef"/share-sheet/drag-and-drop handoff
    -- (love.filedropped), the point of opening a .aeroref file is to see
    -- the aircraft it describes, not to go find it in a gallery afterward.
    schematicStore.currentAircraftId = imported.id
    navGoToAircraftSystems()
end

-- Desktop drag-and-drop into this window exercises the exact same
-- SDL_EVENT_DROP_FILE -> love.filedropped path real SDL desktop backends
-- have always supported. iOS's "Open In AeroRef"/share-sheet route does
-- NOT go through here, despite looking like it should: confirmed on-device
-- that SDL3's own iOS scene delegate never turns that hand-off into an
-- SDL_EVENT_DROP_FILE, so this callback simply never fires for it, cold
-- launch or already running, no error anywhere -- see
-- love.system.setOpenedFileDestination/openedFileResult below (and their
-- own comment in ios.mm) for the native capture that actually covers that
-- route, independent of SDL. Filters on extension since on desktop this
-- fires for literally any dropped file, not just aircraft exports.
-- Size-capped before it's even read/written -- a real export is a few KB;
-- this just stops a hostile oversized drop from being written to the
-- sandboxed save directory at all (disk-fill DoS), independent of whatever
-- gdsGui_saveLoad_loadUntrustedDataFile's own cap catches once
-- _importAircraftFile parses it.
_AIRCRAFT_IMPORT_MAX_BYTES = 2 * 1024 * 1024

function love.filedropped(file)
    local name = file:getFilename()
    if not name or not name:lower():match("%.aeroref$") then return end
    local size = file:getSize()
    if size and size > _AIRCRAFT_IMPORT_MAX_BYTES then
        gdsGui_choiceMenu_open("Could not import dropped file -- too large.", {"OK"}, nil, nil)
        return
    end
    file:open("r")
    local contents = file:read()
    file:close()
    if not contents then return end
    if #contents > _AIRCRAFT_IMPORT_MAX_BYTES then
        gdsGui_choiceMenu_open("Could not import dropped file -- too large.", {"OK"}, nil, nil)
        return
    end
    local ok, err = love.filesystem.write(_AIRCRAFT_IMPORT_PENDING_FILE, contents)
    if not ok then
        gdsGui_choiceMenu_open("Could not import dropped file: " .. tostring(err), {"OK"}, nil, nil)
        return
    end
    _importAircraftFile(_AIRCRAFT_IMPORT_PENDING_FILE)
end

-- Deleting an aircraft cascades to every system it owns (they live only
-- inside its .systems array — nothing else references them). DELETE only
-- ever reaches here via the sustained hold the gallery menu's own
-- confirmIndex gates it behind (see schematicAircraftGallerySelected above)
-- — a plain tap-release on that row is swallowed before onSelect ever
-- fires. Safe to act immediately.
function schematicAircraftActionChosen(galleryName, index, optionText)
    if optionText == "OPEN AIRCRAFT" then
        schematicStore.currentAircraftId = _manageMenuAircraftId
        navGoToAircraftSystems()
    elseif optionText == "RENAME" then
        local aircraft = _findAircraft(_manageMenuAircraftId)
        if aircraft then
            gdsGui_textPrompt_open("RENAME AIRCRAFT", aircraft.name, 24, "schematicAircraftRenameConfirmed", nil)
        end
    elseif optionText == "EXPORT AIRCRAFT" and _manageMenuAircraftId then
        _exportAircraft(_manageMenuAircraftId)
    elseif optionText == "DELETE" and _manageMenuAircraftId then
        for i = #schematicStore.aircraft, 1, -1 do
            if schematicStore.aircraft[i].id == _manageMenuAircraftId then
                table.remove(schematicStore.aircraft, i)
            end
        end
        if schematicStore.currentAircraftId == _manageMenuAircraftId then
            schematicStore.currentAircraftId = nil
            schematicStore.currentSystemId = nil
            _clearMainCanvas()
        end
        _saveSchematicStore()
        gdsGui_schematicGallery_setItems("aircraftGallery", _aircraftGalleryItems())
        _refreshSchematicHomeAvailability()
        _manageMenuAircraftId = nil
        -- Deleted the last aircraft: AircraftGallery would otherwise just
        -- sit there empty, so step back up to SchematicHome where NEW
        -- AIRCRAFT is one tap away instead of two.
        if #schematicStore.aircraft == 0 then
            _navSyncAll("SchematicHome")
            gdsGui_page_switch("LoadingSchematicHome", 9, 2, false)
        end
    end
    -- "CANCEL" (or tapping outside), OPEN AIRCRAFT, RENAME, and EXPORT
    -- AIRCRAFT all leave _manageMenuAircraftId set — RENAME's text prompt
    -- confirms later, asynchronously, and still needs it; it's simply
    -- overwritten next time an aircraft tile is tapped.
end

function schematicAircraftRenameConfirmed(newName)
    local aircraft = _findAircraft(_manageMenuAircraftId)
    if aircraft and newName ~= "" then
        aircraft.name = newName
        _saveSchematicStore()
        gdsGui_schematicGallery_setItems("aircraftGallery", _aircraftGalleryItems())
        if schematicStore.currentAircraftId == aircraft.id then
            gdsGui_outputTxtBox_setText("schematicManage_pageTitle", _aircraftSystemsTitle(aircraft))
        end
    end
    _manageMenuAircraftId = nil
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — OPENING AN AIRCRAFT
-- Reached fresh off NEW AIRCRAFT or via the MY AIRCRAFT gallery's OPEN
-- AIRCRAFT action (see above). No separate "aircraft home" page in between
-- any more — opening an aircraft lands directly on its systems gallery,
-- which shows a tile for every SCHEMATIC_CATALOG type (not just ones
-- already created — see _systemGalleryItems) and handles both creating+
-- opening a not-yet-existing one and editing/deleting an existing one
-- (schematicSystemGallerySelected below).
-------------------------------------------------------------------------------

function navGoToAircraftSystems()
    local aircraft = _findCurrentAircraft()
    if not aircraft then navGoToSystemSchematic(); return end
    gdsGui_schematicGallery_setItems("manageGallery", _systemGalleryItems(aircraft))
    gdsGui_outputTxtBox_setText("schematicManage_pageTitle", _aircraftSystemsTitle(aircraft))
    _navSyncAll("SchematicManageGallery")
    gdsGui_page_switch("LoadingSchematicManage", 11, 2, false)
end

-- A real (already-created) system's tile opens the usual action menu. A
-- not-yet-created one (_systemGalleryItems gives it the catalog type name
-- itself as its id, since there's no real id to use yet) skips straight to
-- creating the record and opening it in design mode — no type picker, no
-- naming prompt, no action menu first: tapping an empty slot IS "create and
-- start editing." No RENAME on the real-system menu either — a system's
-- name is its catalog type (see SCHEMATIC_CATALOG/_findCatalogEntryForType),
-- not a freeform label, so there's nothing for the user to type.
--
-- Entitlement gate (TODO.md §1): checked here, not left to the tile's own
-- dimmed/locked look (_systemGalleryItems' item.locked is purely cosmetic —
-- the gallery widget fires onSelect no matter what a tile looks like), so a
-- locked tile is unreachable by this one tap-handling path no matter which
-- of the two branches below it would have taken. A system record with no
-- systemType at all (stray legacy data) is left alone, same permissive
-- treatment _systemGalleryItems itself already gives that case.
function schematicSystemGallerySelected(galleryName, systemId)
    local sys = _findSystem(systemId)
    local systemType = sys and sys.systemType or systemId
    local aircraft = _findCurrentAircraft()
    -- Requires sys (not just aircraft.isDemo) so this can only ever take the
    -- demo shortcut for a system that actually resolved to a real record on
    -- the current aircraft -- under ordinary navigation the demo aircraft
    -- always has one pre-built sys per catalog type, so this never excludes
    -- a legitimate tap; it only keeps a stale/ambient currentAircraftId (sys
    -- nil because systemId doesn't belong to it) from silently no-opping
    -- here instead of falling through to the ordinary entitlement check
    -- below, the way schematicGalleryEntitlementGateTest calls this function
    -- directly, with no prior navigation to set currentAircraftId itself.
    local isDemo = aircraft and aircraft.isDemo and sys ~= nil
    -- The DEMO AIRCRAFT's systems are all pre-built (_buildDemoAircraft) and
    -- never paywalled, but also never editable or deletable -- tapping one
    -- skips both the entitlement check and the OPEN IN.../DELETE action menu
    -- below entirely, opening straight into CONTROL mode. _devDemoEditUnlocked
    -- (TESTING (DEV ONLY) in Settings — see testingDemoEditToggled) is the
    -- one override: with it on, a demo system falls straight through to the
    -- ordinary entitled-system menu below instead, so its content can
    -- actually be built/edited before shipping.
    if isDemo and not _devDemoEditUnlocked then
        _openSystemIntoCanvas(systemId, "control")
        _navSyncAll("SystemSchematic")
        gdsGui_page_switch("LoadingSchematic", 7, 3, false)
        return
    end
    if not isDemo and systemType and not _isSystemTypeEntitled(systemType) then
        _openSchematicPaywall(systemType, systemId)
        return
    end
    if sys then
        _manageMenuSystemId = systemId
        -- DELETE (index 3) is this menu's own confirmIndex row — holding IT
        -- down for the usual hold duration is the whole confirmation, no
        -- separate "DELETE \"X\"?" popup.
        gdsGui_schematicGallery_openMenu(galleryName, sys.name,
            {"OPEN IN CONTROL MODE", "OPEN IN DESIGN MODE", "DELETE", "CANCEL"},
            "schematicSystemActionChosen", nil, 3)
        return
    end
    if not aircraft or not _findCatalogEntryForType(systemId) then return end
    local id = gdsGui_saveLoad_createIdNumber(aircraft.systems, "id", 17)
    local now = os.date("%Y-%m-%d %H:%M:%S")
    table.insert(aircraft.systems, {
        id = id, name = _titleCase(systemId) .. " System", systemType = systemId,
        createdAt = now, modifiedAt = now,
        elements = {}, wires = {}, controls = {}, annunciators = {}, snapshots = {},
        bgEngine = true,
    })
    _saveSchematicStore()
    _openSystemIntoCanvas(id, "design")
    _navSyncAll("SystemSchematic")
    gdsGui_page_switch("LoadingSchematic", 7, 3, false)
end

-- DELETE only ever reaches here via the sustained hold the gallery menu's
-- own confirmIndex gates it behind (see schematicSystemGallerySelected
-- above) — a plain tap-release on that row is swallowed before onSelect
-- ever fires. Safe to act immediately.
function schematicSystemActionChosen(galleryName, index, optionText)
    if optionText == "OPEN IN CONTROL MODE" then
        _openSystemIntoCanvas(_manageMenuSystemId, "control")
        _navSyncAll("SystemSchematic")
        gdsGui_page_switch("LoadingSchematic", 7, 3, false)
    elseif optionText == "OPEN IN DESIGN MODE" then
        _openSystemIntoCanvas(_manageMenuSystemId, "design")
        _navSyncAll("SystemSchematic")
        gdsGui_page_switch("LoadingSchematic", 7, 3, false)
    elseif optionText == "DELETE" and _manageMenuSystemId then
        local aircraft = _findCurrentAircraft()
        if aircraft then
            for i = #aircraft.systems, 1, -1 do
                if aircraft.systems[i].id == _manageMenuSystemId then
                    table.remove(aircraft.systems, i)
                end
            end
        end
        if schematicStore.currentSystemId == _manageMenuSystemId then
            schematicStore.currentSystemId = nil
            _clearMainCanvas()
        end
        _saveSchematicStore()
        gdsGui_schematicGallery_setItems("manageGallery", _systemGalleryItems(aircraft))
        _manageMenuSystemId = nil
    end
    -- "CANCEL" (or tapping outside): no-op, _manageMenuSystemId is overwritten next time.
end

-- Fired once by gdsGui_schematicGallery_setOnReorder's own "manageGallery"
-- wiring below when a hold-2-seconds-then-drag gesture releases (see
-- schematic_gdsGuiLib.lua's gallery.dragKind "rearrange" handling) —
-- orderedSystemTypes is the gallery's own tiles in their new order, already
-- live in gallery.items; this just persists that choice onto the CURRENT
-- aircraft (per-aircraft, not a global appSettings field — see
-- _systemGalleryItems' own nested orderedCatalogEntries, which reads it
-- back) so it survives the next gallery rebuild and travels with that
-- aircraft's own EXPORT AIRCRAFT / _exportAircraft file.
function schematicSystemGalleryReordered(galleryName, orderedSystemTypes)
    local aircraft = _findCurrentAircraft()
    if not aircraft then return end
    aircraft.systemGalleryOrder = orderedSystemTypes
    _saveSchematicStore()
end

-- End-to-end coverage for the hold-2-seconds-then-drag tile reorder gesture
-- added above: a plain tap still selects (no regression), a held-and-dragged
-- tile live-swaps gallery.items, and releasing persists the new order onto
-- the CURRENT aircraft's own systemGalleryOrder (per-aircraft, not a global
-- appSettings field — see schematicSystemGalleryReordered). Runs against the
-- real "manageGallery" widget/page (temporarily fed throwaway items) and the
-- first real aircraft in schematicStore.aircraft (temporarily made current),
-- same "borrow the real object, restore it after" shape
-- schematicGalleryEntitlementGateTest uses for appSettings, rather than
-- standing up dedicated test fixtures for either.
function schematicGalleryRearrangeTest()
    local gallery
    for _, g in ipairs(globApp.objects.schematicGalleries) do
        if g.name == "manageGallery" then gallery = g end
    end
    local aircraft = schematicStore.aircraft[1]
    if not gallery or not aircraft then return false, false, false, false end

    local priorItems = gallery.items
    local priorMenu = gallery.menu
    local priorOrder = {}
    for i, t in ipairs(aircraft.systemGalleryOrder) do priorOrder[i] = t end
    local priorCurrentAircraftId = schematicStore.currentAircraftId
    local priorPageIndex = globApp.currentPageIndex
    local galleryPageIndex
    for _, page in ipairs(pages) do
        if page.name == gallery.page then galleryPageIndex = page.index end
    end

    gallery.menu = nil
    schematicStore.currentAircraftId = aircraft.id
    globApp.currentPageIndex = galleryPageIndex
    gdsGui_schematicGallery_setItems("manageGallery", {
        { id = "A", systemType = "A", name = "Alpha", elements = {}, wires = {} },
        { id = "B", systemType = "B", name = "Bravo", elements = {}, wires = {} },
        { id = "C", systemType = "C", name = "Charlie", elements = {}, wires = {} },
        { id = "D", systemType = "D", name = "Delta", elements = {}, wires = {} },
    })

    -- gallery.x/y/w/h/tileW/tileH/columns are public fields on the widget;
    -- the tile-gap size isn't, but it's recoverable from the same formula
    -- _calculateGalleryGeometry used to derive tileW from it. Row 0 only
    -- (both tiles swapped below are columns 1/2 of row 0), so the row term
    -- of the real _galleryTileRect formula (which this deliberately doesn't
    -- need to know) never comes into it.
    local gap = (gallery.w - gallery.columns * gallery.tileW) / (gallery.columns + 1)
    local function tileCenter(index)
        local col = (index - 1) % gallery.columns
        local tx = gallery.x + gap + col * (gallery.tileW + gap)
        local ty = gallery.y + gap
        return tx + gallery.tileW / 2, ty + gallery.tileH / 2
    end
    local x1, y1 = tileCenter(1)
    local x2, y2 = tileCenter(2)

    -- A plain tap (no hold) still selects, same as before this feature. The
    -- real handler is swapped for a recorder: it would read "A" as a locked
    -- system type and leave for the paywall, taking the page away from the
    -- hold-and-drag below.
    local priorOnSelect = gallery.onSelect
    local tappedId
    _unitTestGallerySelected = function(_, id) tappedId = id end
    gallery.onSelect = "_unitTestGallerySelected"
    gdsGui_schematicGallery_pressed("unitTestTouch", x1, y1)
    gdsGui_schematicGallery_released("unitTestTouch", x1, y1)
    gallery.onSelect = priorOnSelect
    _unitTestGallerySelected = nil
    local plainTapDidNotRearrange = tappedId == "A"
        and (aircraft.systemGalleryOrder[1] == priorOrder[1])
        and gallery.dragKind == nil

    -- Hold tile 1 past the threshold...
    gdsGui_schematicGallery_pressed("unitTestTouch", x1, y1)
    gdsGui_schematicGallery_update(_galleryReorder.HOLD_SECONDS + 0.1)
    local enteredRearrangeMode = (gallery.dragKind == "rearrange" and gallery.rearrangeIndex == 1)

    -- ...then drag it onto tile 2's slot...
    gdsGui_schematicGallery_moved("unitTestTouch", x2, y2)
    local liveSwapped = (gallery.items[1].systemType == "B" and gallery.items[2].systemType == "A")

    -- ...and release to commit.
    gdsGui_schematicGallery_released("unitTestTouch", x2, y2)
    local persisted = (aircraft.systemGalleryOrder[1] == "B" and aircraft.systemGalleryOrder[2] == "A"
        and aircraft.systemGalleryOrder[3] == "C" and aircraft.systemGalleryOrder[4] == "D")

    gdsGui_schematicGallery_setItems("manageGallery", priorItems)
    gallery.menu = priorMenu
    aircraft.systemGalleryOrder = priorOrder
    schematicStore.currentAircraftId = priorCurrentAircraftId
    globApp.currentPageIndex = priorPageIndex
    _saveSchematicStore()

    return plainTapDidNotRearrange, enteredRearrangeMode, liveSwapped, persisted
end

local function _applyTheme(isDark)
    local t = isDark and _THEME_DARK or _THEME_LIGHT
    for i = 1, 4 do globApp.appColor[i] = t.app[i] end
    -- Read by schematic_gdsGuiLib.lua to darken palette-sourced colors
    -- (brush/swatch-picker swatches and anything drawn with one) in WHITE
    -- MODE, where they'd otherwise read as washed out against the light
    -- canvas backdrop.
    globApp.themeIsDark           = isDark
    globApp.themeTextColor        = { t.text[1],        t.text[2],        t.text[3],        t.text[4] }
    globApp.themeProgressBarColor = { t.progressBar[1], t.progressBar[2], t.progressBar[3], t.progressBar[4] }
    -- Read by schematic_gdsGuiLib.lua's canvas fill/grid draw so the System
    -- Schematic page (previously hardcoded to a fixed dark backdrop
    -- regardless of this toggle) follows DARK/WHITE MODE same as every
    -- other page.
    globApp.themeCanvasBgColor   = { t.canvasBg[1],   t.canvasBg[2],   t.canvasBg[3],   t.canvasBg[4] }
    globApp.themeCanvasGridColor = { t.canvasGrid[1], t.canvasGrid[2], t.canvasGrid[3], t.canvasGrid[4] }
    for _, cont in ipairs(globApp.objects.containers) do
        cont.bgColor     = { t.bg[1],     t.bg[2],     t.bg[3],     t.bg[4] }
        cont.headerColor = { t.header[1], t.header[2], t.header[3], t.header[4] }
        cont.borderColor = { t.border[1], t.border[2], t.border[3], t.border[4] }
    end
    for _, obj in ipairs(globApp.objects.outputTextBox) do
        if obj.name == "mainMenu_utcHeader" then
            obj.text.color = isDark and colorYellow or {0.05, 0.10, 0.40, 1}
        elseif obj.name == "schematicZoomCaption" or obj.name == "schematicSnapshotCaption"
            or obj.name == "schematicCombCaption" then
            -- A dim variant of this theme's own text color -- a caption
            -- sitting above its value (see the readouts' own "mini-table"
            -- creation comment), meant to read as secondary/subordinate to
            -- the bright full-color value right below it, in either theme.
            obj.text.color = { t.text[1], t.text[2], t.text[3], 0.55 }
        elseif obj.name == "schematicZoomLabel" or obj.name == "schematicSnapshotLabel"
            or obj.name == "schematicCombLabel" then
            -- The bright full-color value these captions sit above (see the
            -- caption branch just above) -- stays colorYellow in either
            -- theme instead of flattening to the theme's generic text color,
            -- so it still reads as the "subordinate caption / bright value"
            -- pair the mini-table readouts were designed as.
            obj.text.color = colorYellow
        else
            obj.text.color = { t.text[1], t.text[2], t.text[3], t.text[4] }
        end
        if obj.name == "compassBg" then
            obj.bgCircle = (not isDark) and {0.35, 0.35, 0.35, 1} or nil
        end
    end
    local _learnUpdates = {
        {name="timerLearnContent",    raw=_LEARN_TIMER_RAW},
        {name="windLearnContent",     raw=_LEARN_WIND_RAW},
        {name="calcLearnContent",     raw=_LEARN_CALC_RAW},
        {name="dutyLearnContent",     raw=_LEARN_DUTY_RAW},
        {name="settingsLearnContent", raw=_LEARN_SETTINGS_RAW},
        {name="schematicLearnContent", raw=_LEARN_SCHEMATIC_RAW},
    }
    for _, pair in ipairs(_learnUpdates) do
        gdsGui_outputTxtBox_setText(pair.name, _learnSegsColored(pair.raw, isDark))
    end
    -- Every settings checkbox (DISPLAY/TIMER SOUND/HAPTICS/FUEL TYPE/UNITS)
    -- re-tints navy in LIGHT MODE -- the yellow sprite reads fine against
    -- DARK MODE's near-black container background but washes out against
    -- LIGHT MODE's light-gray one.
    local _checkboxNames = {
        "displayDarkCheckbox", "displayWhiteCheckbox",
        "soundOnCheckbox", "soundOffCheckbox",
        "hapticsOnCheckbox", "hapticsOffCheckbox",
        "fuelTypeAvfuelCheckbox", "fuelTypeJetfuelCheckbox",
        "volumeUnitGallonsCheckbox", "volumeUnitLitersCheckbox",
    }
    local _checkboxPressed     = isDark and "Sprites/button_checkbox_pressed.png"     or "Sprites/button_checkbox_navy_pressed.png"
    local _checkboxReleased    = isDark and "Sprites/button_checkbox_released.png"    or "Sprites/button_checkbox_navy_released.png"
    local _checkboxDeactivated = isDark and "Sprites/button_checkbox_deactivated.png" or "Sprites/button_checkbox_navy_deactivated.png"
    for _, name in ipairs(_checkboxNames) do
        gdsGui_button_setImages(name, _checkboxPressed, _checkboxReleased, _checkboxDeactivated)
    end
end

local function _applyFontSize(fontSize)
    globApp.appFont = gdsGui_general_newFont(fontSize)
    love.graphics.setFont(globApp.appFont)
    local names = {
        -- main menu data panels
        "mainMenu_utcHeader", "timerTopRight", "crosswindData",
        "windSpeedLabel", "windGustLabel",
        "selectedAltitudeBox", "selectedTimeBox", "selectedDegreeBox",
        "requiredFPM", "requiredDistance",
        "dutyStartBox", "dutyMaxHoursBox", "lastFlightBox",
        "dutyOutBox", "departByBox",
        -- settings labels
        "displayDarkLabel", "displayWhiteLabel",
        "soundsOnLabel", "soundsOffLabel",
        "hapticsOnLabel", "hapticsOffLabel",
        "fontSizeLabel",
        -- learn page content
        "timerLearnContent", "windLearnContent", "calcLearnContent",
        "dutyLearnContent", "settingsLearnContent", "schematicLearnContent",
        -- page header titles (all pages) — schematic_pageTitle and the
        -- three schematic header readouts (zoom/snapshot/combination) are
        -- all "label"-mode (see createPageHeaderFooter's and the readouts'
        -- own create calls) -- each truncates on its own at a flat
        -- setFontSize, same as every other title/readout here, despite
        -- their text all being variable-length (a user-renameable system
        -- name; a growing snapshot/combination count; a trailing
        -- " (PREDICTED)") -- no shrink-to-fit special-casing needed for any
        -- of them any more.
        "mainMenu_pageTitle", "learn_pageTitle", "settings_pageTitle", "tc_pageTitle",
        "schematicHome_pageTitle", "schematicManage_pageTitle",
        "aircraftGallery_pageTitle", "schematic_pageTitle",
        "schematicZoomLabel", "schematicSnapshotLabel", "schematicCombLabel",
        -- terms and conditions body
        "tcText",
    }
    for _, name in ipairs(names) do
        gdsGui_outputTxtBox_setFontSize(name, fontSize)
    end
    -- Re-display each at whatever text is CURRENTLY showing rather than
    -- recomputing it — idempotent, same "re-display what's already there
    -- at the new size" shape every other re-fit here uses. Safe before any
    -- system is ever opened too: mainCanvas (and its empty snapshots table)
    -- already exists by the time love.load() first calls this (see
    -- gdsGui_schematic_create's own call site), and
    -- _prevSchematicZoomText/_prevSchematicCombText fall back to each box's
    -- own initial create-time text before the first live poll ever runs
    -- (see the per-frame polling block further down).
    _setSnapshotLabelText(gdsGui_schematic_countSnapshots("mainCanvas"))
    gdsGui_outputTxtBox_setText("schematicZoomLabel", _prevSchematicZoomText or "1.0x")
    gdsGui_outputTxtBox_setText("schematicCombLabel", _prevSchematicCombText or "1/1")
    gdsGui_outputTxtBox_setFontSize("dutyWarningBox", math.max(8, fontSize - 2))
    gdsGui_outputTxtBox_setText("fontSizeLabel", "FONT SIZE: " .. fontSize .. "pt")
    for _, sb in ipairs(globApp.objects.scrollBars) do
        if sb.id == "fontSizeScale" then
            sb.bar.position = (fontSize - 12) / 4
            gdsGui_scrollBar_updatePosition(sb, sb.bar.position)
            break
        end
    end

    -- Only relayout once containers have been finalised (not during early init).
    if not globApp.objects.pageScrollStates["MainMenu"] then return end

    -- Recompute each textbox height at the new font size, update containerFrac,
    -- and relayout so containers shrink/grow to fit — no empty space left behind.
    local font = gdsGui_general_newFont(fontSize)
    local cW   = globApp.safeScreenArea.w
    local function wS(px) return math.floor(px / 320 * cW) end
    local function mH(maxText, fw)
        local textW = (fw - 10) * 0.8
        local lines = 0
        for seg in (maxText .. "\n"):gmatch("([^\n]*)\n") do
            local _, wrapped = font:getWrap(seg == "" and " " or seg, textW)
            lines = lines + #wrapped
        end
        return lines * font:getHeight() + 8
    end

    local tx = globApp.objects.outputTextBox
    local sb = globApp.objects.scrollBars
    local rk = globApp.objects.rotaryKnobs
    local function setCF(list, name, field, value)
        for _, obj in ipairs(list) do
            if (obj.name == name or obj.id == name) then
                obj.containerFrac[field] = value; return
            end
        end
    end

    -- Timer panel
    -- mainMenu_utcHeader lives in the fixed page header; no container relayout needed
    setCF(tx, "timerTopRight", "h", mH("COUNT DOWN\nTIMER:\nM 59:59 S", wS(190)))

    -- Wind panel
    local hWindLabel = mH("WIND\nSPD", 75)
    local hCrosswind = mH(
        "WIND: 36046G61KT\nRWY: 36\nSUS XW:46L TW:46\nGST XW:61L TW:61\nGust Factor: 56",
        wS(200))
    setCF(tx, "windSpeedLabel", "h", hWindLabel)
    setCF(tx, "windGustLabel",  "h", hWindLabel)
    setCF(tx, "crosswindData",  "h", hCrosswind)
    local windSbY  = 10 + hWindLabel + 5
    local knobY    = math.max(100, 10 + hCrosswind + 20)
    local compassY = knobY + 80
    local windSbH  = knobY + 160 - windSbY
    setCF(sb, "windSpeed",   "y", windSbY)
    setCF(sb, "windSpeed",   "h", windSbH)
    setCF(sb, "windGust",    "y", windSbY)
    setCF(sb, "windGust",    "h", windSbH)
    setCF(rk, "runwayKnob",  "y", knobY)
    setCF(tx, "compassBg",   "y", compassY)

    -- Calc panel
    local hCalcSel = mH("SLCTD ALT:\n51000 FT", wS(110)) + 40
    setCF(tx, "selectedAltitudeBox", "h", hCalcSel)
    setCF(tx, "selectedTimeBox",     "h", hCalcSel)
    setCF(tx, "selectedDegreeBox",   "h", hCalcSel)
    local hCalcRes = mH("REQ DIST:\n1925 nm", wS(80)) + 40
    setCF(tx, "requiredFPM",      "h", hCalcRes)
    setCF(tx, "requiredDistance", "h", hCalcRes)
    local calcSbY   = 47 + math.ceil(hCalcSel / 2) + 2
    local calcResCY = calcSbY + math.floor(185 / 2)
    setCF(sb, "timeScale", "y", calcSbY)
    setCF(sb, "altScale",  "y", calcSbY)
    setCF(sb, "deg",       "y", calcSbY)
    setCF(tx, "requiredFPM",      "y", calcResCY)
    setCF(tx, "requiredDistance", "y", calcResCY)

    -- Duty panel (positions depend on heights above, mirroring the _d1.._d8 logic)
    local warnFont = gdsGui_general_newFont(math.max(8, fontSize - 2))
    local function mHW(maxText, fw)
        local textW = (fw - 10) * 0.8
        local lines = 0
        for seg in (maxText .. "\n"):gmatch("([^\n]*)\n") do
            local _, wrapped = warnFont:getWrap(seg == "" and " " or seg, textW)
            lines = lines + #wrapped
        end
        return lines * warnFont:getHeight() + 8
    end
    local sbH          = 30
    local hDutyStart   = mH("DUTY START: 23:59Z",                                               wS(310))
    local hDutyMax     = mH("MAX DUTY: 20 HRS",                                                  wS(310))
    local hLastFlight  = mH("LAST FLT BLOCK TIME: 18.0 HRS",                                     wS(310))
    local hDutyOut     = mH("DEPART BY\n23:59Z",                                                 wS(120))
    local hDutyWarn    = mHW("FOR REFERENCE ONLY — verify against applicable FARs and ops specs.", wS(310))
    local dGap  = 8
    local lsGap = 4
    local d2 = dGap + hDutyStart  + lsGap
    local d4 = d2 + sbH + dGap   + hDutyMax    + lsGap
    local d6 = d4 + sbH + dGap   + hLastFlight + lsGap
    local d1 = d2 - hDutyStart  - lsGap
    local d3 = d4 - hDutyMax    - lsGap
    local d5 = d6 - hLastFlight - lsGap
    local d7 = d6 + sbH + dGap
    local d8 = d7 + hDutyOut    + dGap
    setCF(tx, "dutyStartBox",    "h", hDutyStart);   setCF(tx, "dutyStartBox",    "y", d1)
    setCF(sb, "dutyStartScale",  "y", d2)
    setCF(tx, "dutyMaxHoursBox", "h", hDutyMax);     setCF(tx, "dutyMaxHoursBox", "y", d3)
    setCF(sb, "dutyHoursScale",  "y", d4)
    setCF(tx, "lastFlightBox",   "h", hLastFlight);  setCF(tx, "lastFlightBox",   "y", d5)
    setCF(sb, "lastFlightScale", "y", d6)
    setCF(tx, "dutyOutBox",      "h", hDutyOut);     setCF(tx, "dutyOutBox",      "y", d7)
    setCF(tx, "departByBox",     "h", hDutyOut);     setCF(tx, "departByBox",     "y", d7)
    setCF(tx, "dutyWarningBox",  "h", hDutyWarn);    setCF(tx, "dutyWarningBox",  "y", d8)

    gdsGui_container_relayoutPage("MainMenu")
    gdsGui_container_scrollToTop("MainMenu")

    -- Learn page: re-measure static content at the new font size
    local lTxtW  = math.floor(cW * 0.85)
    local lTextW = (lTxtW - 10) * 0.8
    local function lH(rawSegs)
        local n = 0
        for _, s in ipairs(rawSegs) do
            local _, wrapped = font:getWrap(s.text, lTextW)
            n = n + #wrapped
        end
        return n * font:getHeight()
    end
    local learnPairs = {
        {"timerLearnContent",    _LEARN_TIMER_RAW},
        {"windLearnContent",     _LEARN_WIND_RAW},
        {"calcLearnContent",     _LEARN_CALC_RAW},
        {"dutyLearnContent",     _LEARN_DUTY_RAW},
        {"settingsLearnContent", _LEARN_SETTINGS_RAW},
        {"schematicLearnContent", _LEARN_SCHEMATIC_RAW},
    }
    for _, p in ipairs(learnPairs) do
        setCF(tx, p[1], "h", lH(p[2]))
    end
    gdsGui_container_relayoutPage("Learn")
    gdsGui_container_scrollToTop("Learn")
end

-------------------------------------------------------------------------------
-- DEV-MENU HOOKS (called by the GUI library after dev actions)
-------------------------------------------------------------------------------

-- Called by the library after erasing all project data so the app can reset
-- its own persisted settings and bring the T&C screen back on next leave.
function gdsGui_dev_onDataErased()
    appSettings = {}
    love.filesystem.remove("appSettings.lua")
    love.filesystem.remove("appSettings.lua.bak")
    _tcScrolledToBottom = false
    gdsGui_button_setState("tcAgreementToggle", "deactivated")
    gdsGui_button_setState("tcContinueButton",  "deactivated")
    gdsGui_outputTxtBox_resetScrollState("tcText")
    _syncPaidLoadingScreenSkip()
end

-- Called by the library to determine which page to land on when leaving the
-- dev menu. Returns page 4 (T&C) when settings were wiped, else page 3 (MainMenu).
function gdsGui_dev_getLeaveDestPage()
    return (appSettings.tcAcceptedVersion ~= APP_VERSION) and 4 or 3
end

-- The cold-boot "resume straight back into the schematic flow" decision --
-- see _coldBootResumePending's own comment for why love.load() only flags
-- this instead of calling it directly, and love.update's own first-tick
-- check below for where it actually gets called.
-- No appSettings.schematicUnlocked check here any more (TODO.md §1):
-- OXYGEN is free, so resuming straight back into the schematic flow
-- shouldn't depend on ever having unlocked anything. Safe either way --
-- every branch below lands on a gallery page, never straight into a
-- system's live canvas, so a locked system stays behind its own gallery
-- tile's entitlement gate.
function _performColdBootSchematicResume()
    local showTC = (appSettings.tcAcceptedVersion ~= APP_VERSION)
    local lastSchematicPage = (not showTC) and appSettings.schematicLastPage

    -- A cold boot never reopens straight into a specific system's canvas
    -- (lastSchematicPage == "SystemSchematic") -- it lands on that system's
    -- OWN aircraft's systems gallery instead, same as if lastSchematicPage
    -- had been "SchematicManageGallery" to begin with. The user picks which
    -- system to reopen from there; currentSystemId itself is left untouched
    -- (still whatever system was last open, for every other "resume this
    -- system" path that isn't a cold boot, e.g. navBackToSchematicHome).
    local resumeAircraft = (lastSchematicPage == "SystemSchematic" or lastSchematicPage == "SchematicManageGallery")
        and _findCurrentAircraft()

    if resumeAircraft then
        gdsGui_schematicGallery_setItems("manageGallery", _systemGalleryItems(resumeAircraft))
        gdsGui_outputTxtBox_setText("schematicManage_pageTitle", _aircraftSystemsTitle(resumeAircraft))
        _navSyncAll("SchematicManageGallery")
        gdsGui_page_switch("LoadingSchematicManage", 11, 2, false)
    elseif lastSchematicPage == "AircraftGallery" then
        gdsGui_schematicGallery_setItems("aircraftGallery", _aircraftGalleryItems())
        _navSyncAll("AircraftGallery")
        gdsGui_page_switch("LoadingAircraftGallery", 12, 2, false)
    elseif lastSchematicPage == "SchematicHome" and _schematicJustUpdatedNoSystemOpen then
        -- Was sitting on the aircraft picker with no system ever opened, and
        -- an update was just installed over the previous build — resume
        -- into AircraftGallery instead (see _schematicJustUpdatedNoSystemOpen).
        gdsGui_schematicGallery_setItems("aircraftGallery", _aircraftGalleryItems())
        _navSyncAll("AircraftGallery")
        gdsGui_page_switch("LoadingAircraftGallery", 12, 2, false)
    elseif lastSchematicPage == "SchematicHome" then
        _refreshSchematicHomeAvailability()
        _navSyncAll("SchematicHome")
        gdsGui_page_switch("LoadingSchematicHome", 9, 2, false)
    else
        _navSyncAll("MainMenu")
        gdsGui_page_switch("IntialBooting", showTC and 4 or 3, 3, false)
    end
    -- This boot's resume decision is made exactly once, right above, no
    -- matter which branch fired -- so _schematicJustUpdatedNoSystemOpen's
    -- job is done the moment we get here. Clearing it unconditionally (not
    -- just inside the branch that actually read it) matters because the
    -- resumeAircraft/AircraftGallery branches above can each fire with the
    -- flag still true (lastSchematicPage was SchematicManageGallery/
    -- AircraftGallery, not SchematicHome, so they never check it) -- leaving
    -- it set would make the first later navBackToSchematicHome() call this
    -- session (e.g. the "<" back button) wrongly redirect to AircraftGallery
    -- again instead of actually stepping up to SchematicHome.
    _schematicJustUpdatedNoSystemOpen = false
end

-------------------------------------------------------------------------------
-- LOVE CALLBACKS
-------------------------------------------------------------------------------
function love.load()
    -- As early as possible: a cold launch via "Open In AeroRef"/the Files
    -- share sheet can hand iOS the file before Lua ever runs this far (see
    -- setOpenedFileDestination's own comment in ios.mm) -- the native side
    -- buffers it either way, but there's no reason to make it wait any
    -- longer than this to actually flush. Absent off iOS, same guard as
    -- every other love.system.* custom binding.
    if love.system.setOpenedFileDestination then
        love.system.setOpenedFileDestination(
            love.filesystem.getSaveDirectory() .. "/" .. _AIRCRAFT_OPENED_FILE_PENDING)
    end

    selectedAltitude      = 0
    selectedTime          = 0
    selectedDegree        = 0
    selectedKnobPos       = 36
    selectedWindDirection = 360
    selectedWindSpeed     = 0
    selectedWindGust      = 0

    ---------------------------------------------------------------------------
    -- LOAD SETTINGS EARLY (needed for layout variables below)
    ---------------------------------------------------------------------------
    _loadAppSettings()
    if appSettings.darkMode         == nil then appSettings.darkMode         = true  end
    if appSettings.soundEnabled     == nil then appSettings.soundEnabled     = true  end
    if appSettings.hapticsEnabled   == nil then appSettings.hapticsEnabled   = true  end
    if appSettings.fontSize         == nil then appSettings.fontSize         = 12    end
    if appSettings.fuelType         == nil then appSettings.fuelType         = "AVFUEL" end
    if appSettings.volumeUnit       == nil then appSettings.volumeUnit       = "GAL" end
    -- System Schematic is a paid feature; schematicUnlocked is a placeholder
    -- entitlement flag (no real store/IAP integration exists in this pure-Lua
    -- app yet) flipped true by the Simulate Purchase button on the paywall page.
    if appSettings.schematicUnlocked == nil then appSettings.schematicUnlocked = false end
    -- Per-systemType paid-feature entitlements (TODO.md §1), replacing
    -- schematicUnlocked's single whole-feature flag as the real source of
    -- truth going forward -- OXYGEN never gets a key here; it's always free
    -- (see _isSystemTypeEntitled). An install that already had
    -- schematicUnlocked == true from before this table existed keeps
    -- whatever paid access it already had: every paid systemType starts
    -- entitled on first load after this change, rather than silently
    -- re-locking a feature already "purchased" under the old placeholder flag.
    if appSettings.entitlements == nil then
        appSettings.entitlements = {}
        for _, systemType in ipairs(_paidSystemTypes()) do
            appSettings.entitlements[systemType] = (appSettings.schematicUnlocked == true)
        end
    end
    if appSettings.schematicEditMode == nil then appSettings.schematicEditMode = true  end
    -- Which schematic-flow page (SchematicHome/AircraftGallery/
    -- SchematicManageGallery/SystemSchematic) the app was sitting on the last
    -- time it quit or was backgrounded (see love.quit/love.focus below), or
    -- nil if it wasn't in the schematic flow at all — lets a cold boot resume
    -- straight back into that exact page (and system/mode, for the canvas)
    -- instead of always landing on MainMenu first.
    if appSettings.schematicLastPage == nil then appSettings.schematicLastPage = false end
    _devDemoEditUnlocked = appSettings.devDemoEditUnlocked == true -- TEMPORARY, see its own comment
    if appSettings.gearDown == nil then appSettings.gearDown = true end -- global gear: on the ground
    -- A user-chosen override for the ELECTRICAL medium's powered/unpowered
    -- display colors (see schematicPoweredColorChosen/
    -- schematicUnpoweredColorChosen below) — nil means "use
    -- model/media/electrical.lua's own default yellow/gray". Applied here,
    -- once, since ELECTRICAL_MEDIUM is a single shared module table
    -- (require() caches it) consulted by both forward prediction
    -- (_solveCurrentSchematic) and backward deduction (_stateForColor) —
    -- overriding it here keeps both consistent without touching either.
    if appSettings.electricalPoweredColor then ELECTRICAL_MEDIUM.style.powered = appSettings.electricalPoweredColor end
    if appSettings.electricalUnpoweredColor then ELECTRICAL_MEDIUM.style.unpowered = appSettings.electricalUnpoweredColor end
    -- A source's powered color lives on the source itself (see
    -- _colorForSource), not in appSettings.
    _syncPaidLoadingScreenSkip()

    -- Resolves real App Store product info (price/title) for every paid
    -- systemType plus the bundle, up front -- same "as early as possible"
    -- reasoning StoreKit's own guidance gives for registering the
    -- transaction observer (see ios.mm's own comment on LoveIAPAutoObserver).
    -- Classic StoreKit also can't build a payment from a bare identifier,
    -- so this must run (and its response land via _pollIAPEvents in
    -- love.update) before purchaseSchematicPressed/purchaseAllSystemsPressed
    -- can succeed for any system. Absent entirely off iOS (or before the
    -- native StoreKit bridge is linked at all), same guard every other
    -- love.system.* custom binding in this file already uses.
    if love.system.iapRequestProducts then
        local ids = { _IAP_BUNDLE_PRODUCT_ID }
        for _, systemType in ipairs(_paidSystemTypes()) do
            table.insert(ids, _iapProductIdForSystemType(systemType))
        end
        love.system.iapRequestProducts(ids)
    end

    -- Launch-time StoreKit sync (TODO.md §1) -- a reinstall/new device has
    -- no local appSettings.entitlements at all, so without this a past
    -- non-consumable purchase would silently look un-owned until the user
    -- thinks to go find the RESTORE PURCHASES row themselves. Silent same
    -- as restorePurchasesPressed's own underlying call -- only
    -- _iapRestoreIsUserInitiated being false here is what keeps this from
    -- popping a "Restore complete." dialog on every single boot (see
    -- _handleIAPTransaction).
    if love.system.iapRestorePurchases then
        _iapRestoreIsUserInitiated = false
        love.system.iapRestorePurchases()
    end

    -- Loads the aircraft/systems store (see _loadSchematicStoreSafely for the
    -- corrupt-file/backup fallback chain this now goes through); migrates a
    -- pre-existing single-design save (from before projects existed) or a
    -- flat project list (from before aircraft existed) into one aircraft's
    -- systems, or seeds a demo system on a genuinely fresh install, so Home's
    -- NEW/MY AIRCRAFT galleries are never confusingly empty on first run.
    local _schematicLoadStatus = _loadSchematicStoreSafely()
    -- Captured here, before the nil/legacy-migration branches below (or the
    -- repair save further down) can touch schematicStore.savedByAppVersion —
    -- see _schematicJustUpdatedNoSystemOpen's declaration above.
    _schematicJustUpdatedNoSystemOpen = schematicStore ~= nil
        and schematicStore.savedByAppVersion ~= nil
        and schematicStore.savedByAppVersion ~= APP_VERSION
        and schematicStore.currentSystemId == nil
    -- Same test, without the "no system open" restriction — see
    -- _schematicVersionJustUpdated's own declaration above.
    _schematicVersionJustUpdated = schematicStore ~= nil
        and schematicStore.savedByAppVersion ~= nil
        and schematicStore.savedByAppVersion ~= APP_VERSION
    if schematicStore == nil then
        local migratedSystems = {}
        gdsGui_saveLoad_loadFileContents("schematicDesign.lua")
        if schematicDesign and schematicDesign.elements and #schematicDesign.elements > 0 then
            local now = os.date("%Y-%m-%d %H:%M:%S")
            table.insert(migratedSystems, {
                id = "sys_1", name = "My System", createdAt = now, modifiedAt = now,
                elements = schematicDesign.elements, wires = schematicDesign.wires,
                controls = schematicDesign.controls or {}, snapshots = schematicDesign.snapshots or {},
            })
        else
            table.insert(migratedSystems, _buildDemoSystem())
        end
        local now = os.date("%Y-%m-%d %H:%M:%S")
        schematicStore = {
            aircraft = {{ id = "aircraft_1", name = "My Aircraft", createdAt = now, modifiedAt = now,
                systems = migratedSystems }},
            currentAircraftId = nil, currentSystemId = nil,
            nextAircraftNum = 2,
        }
        _saveSchematicStore()
    elseif schematicStore.aircraft == nil then
        -- Old flat-project-list save (pre-aircraft): wrap it all into one
        -- aircraft so existing systems aren't lost.
        local now = os.date("%Y-%m-%d %H:%M:%S")
        local legacySystems = schematicStore.projects or {}
        schematicStore = {
            aircraft = {{ id = "aircraft_1", name = "My Aircraft", createdAt = now, modifiedAt = now,
                systems = legacySystems }},
            currentAircraftId = nil, currentSystemId = nil,
            nextAircraftNum = 2,
        }
        _saveSchematicStore()
    end

    -- The shipped DEMO AIRCRAFT (see _buildDemoAircraft) must always be
    -- present -- added here, not just in the fresh-install branches above,
    -- so an existing save picks it up too on the first launch after this
    -- feature shipped. Checked by aircraft.isDemo, not by id, so a
    -- hand-edited save missing it still gets it back.
    -- One saved by a build with different demo content is rebuilt too, in its
    -- own place in the list; its gallery order is all that's the user's.
    _demoAircraftRebuilt = nil
    local _hasDemoAircraft = false
    for i, a in ipairs(schematicStore.aircraft) do
        if a.isDemo then
            _hasDemoAircraft = true
            if a.demoRevision ~= _DEMO_AIRCRAFT_REVISION then
                _demoAircraftRebuilt = _buildDemoAircraft()
                _demoAircraftRebuilt.systemGalleryOrder = a.systemGalleryOrder
                schematicStore.aircraft[i] = _demoAircraftRebuilt
            end
            break
        end
    end
    if not _hasDemoAircraft then
        _demoAircraftRebuilt = _buildDemoAircraft()
        table.insert(schematicStore.aircraft, 1, _demoAircraftRebuilt)
    end

    -- Structural + duplicate-id repair always runs (cheap, protective, not
    -- tied to app updates) — only the user-facing notice about it is gated
    -- to once per APP_VERSION, mirroring tcAcceptedVersion's own one-time-
    -- per-version pattern just above.
    local _schematicRepair = _verifyAndRepairSchematicStore(schematicStore)
    _aircraftCompatStatus = _schematicRepair.perAircraft
    if appSettings.schematicCompatCheckedVersion ~= APP_VERSION then
        _pendingSchematicCompatNotice = _buildSchematicCompatNotice(_schematicLoadStatus, _schematicRepair)
        appSettings.schematicCompatCheckedVersion = APP_VERSION
        _saveAppSettings()
    end
    if #_schematicRepair.notes > 0 or #_schematicRepair.conversions > 0 then
        _saveSchematicStore()
    end

    -- Scale pixel coordinates from the 320-pt design canvas to the actual container width
    -- (iPhone SE 2nd gen = 375 pt reference; _x/_w return floor'd pixel values).
    local _cW = globApp.safeScreenArea.w
    local function _x(px) return math.floor(px / 320 * _cW) end
    local function _w(px) return math.floor(px / 320 * _cW) end

    -- Measure each textbox height from the actual fs=16 font (worst case) so no
    -- textbox ever requires internal scrolling at any user-selectable font size.
    local _sbH    = 30   -- scrollbar height, fixed
    local _font16 = gdsGui_general_newFont(16)
    local function _measuredH(maxText, frameWidth)
        local textW = (frameWidth - 10) * 0.8
        local lines = 0
        for seg in (maxText .. "\n"):gmatch("([^\n]*)\n") do
            local _, wrapped = _font16:getWrap(seg == "" and " " or seg, textW)
            lines = lines + #wrapped
        end
        return lines * _font16:getHeight() + 8
    end

    local _hUTCHdr     = _measuredH("2359 UTC",                                          _w(96))
    local _hTimer      = _measuredH("COUNT DOWN\nTIMER:\nM 59:59 S",                     _w(190))
    local _hCrosswind  = _measuredH(
        "WIND: 36046G61KT\nRWY: 36\nSUS XW:46L TW:46\nGST XW:61L TW:61\nGust Factor: 56",
        _w(200))
    local _hWindLabel  = _measuredH("WIND\nSPD",                                          75)
    local _hCalcSel    = _measuredH("SLCTD ALT:\n51000 FT",                              _w(110)) + 40
    local _hCalcRes    = _measuredH("REQ DIST:\n1925 nm",                                _w(80))  + 40
    local _hDutyStart  = _measuredH("DUTY START: 23:59Z",                                _w(310))
    local _hDutyMax    = _measuredH("MAX DUTY: 20 HRS",                                  _w(310))
    local _hLastFlight = _measuredH("LAST FLT BLOCK TIME: 18.0 HRS",                     _w(310))
    local _hDutyOut    = _measuredH("DEPART BY\n23:59Z",                                 _w(120))
    local _hDutyWarn   = _measuredH(
        "FOR REFERENCE ONLY — verify against applicable FARs and ops specs.",             _w(310))

    local _windSbY  = 10 + _hWindLabel + 5
    local _knobY    = math.max(100, 10 + _hCrosswind + 20)
    local _compassY = _knobY + 80
    local _windSbH  = _knobY + 160 - _windSbY   -- spans from below label to knob bottom
    local _calcSbY  = 47 + math.ceil(_hCalcSel / 2) + 2
    local _calcResCY = _calcSbY + math.floor(185 / 2)  -- vertical centre of the calc scrollbars
    local _dutyGap  = 8   -- section gap: scrollbar bottom → next group top
    local _lblSbGap = 4   -- label bottom → scrollbar top (tight coupling)

    -- Scrollbar y positions anchor each group; labels are derived from them.
    local _d2 = _dutyGap + _hDutyStart  + _lblSbGap
    local _d4 = _d2 + _sbH + _dutyGap  + _hDutyMax    + _lblSbGap
    local _d6 = _d4 + _sbH + _dutyGap  + _hLastFlight + _lblSbGap

    -- Label y = scrollbar y − label height − small gap (just above the scrollbar)
    local _d1 = _d2 - _hDutyStart  - _lblSbGap
    local _d3 = _d4 - _hDutyMax    - _lblSbGap
    local _d5 = _d6 - _hLastFlight - _lblSbGap

    local _d7 = _d6 + _sbH + _dutyGap
    local _d8 = _d7 + _hDutyOut    + _dutyGap

    ---------------------------------------------------------------------------
    -- SHARED HEADER / FOOTER LAYOUT VALUES
    ---------------------------------------------------------------------------
    local pageHdrH  = math.floor(globApp.safeScreenArea.h * 0.10)
    local pageFootH = pageHdrH
    local hdrCX     = math.floor(globApp.safeScreenArea.w * 0.5)
    local hdrCY     = math.floor(pageHdrH * 0.5)
    local footBtnW  = 50
    local footBtnH  = 50
    local footBtnY  = math.floor(pageFootH * 0.50)
    local footBtnX1 = math.floor(globApp.safeScreenArea.w * (1/8))
    local footBtnX2 = math.floor(globApp.safeScreenArea.w * (3/8))
    local footBtnX3 = math.floor(globApp.safeScreenArea.w * (5/8))
    local footBtnX4 = math.floor(globApp.safeScreenArea.w * (7/8))

    -- Creates the shared header + footer for one app page. titleMode is
    -- passed straight through to gdsGui_outputTxtBox_create's own `mode`
    -- param -- nil for every fixed, known-short title (the common case,
    -- unchanged); "label" for a title whose text is variable-length (e.g.
    -- a user-renameable name) so it truncates with "…" instead of wrapping.
    local function createPageHeaderFooter(pageName, titleText, prefix, titleMode)
        -- Header
        gdsGui_pageHeader_create(prefix .. "_header", pageName, pageHdrH, {0.15, 0.15, 0.20, 1})
        gdsGui_outputTxtBox_create(prefix .. "_pageTitle", pageName, nil,
            hdrCX, hdrCY, "CC",
            math.floor(globApp.safeScreenArea.w * 0.70), math.floor(pageHdrH * 0.5),
            {1, 1, 1, 1}, titleText, 16, prefix .. "_header", "center", titleMode
        )
        -- Footer with 4 navigation buttons: mainMenu | systemSchematic | learn | settings
        gdsGui_pageFooter_create(prefix .. "_footer", pageName, pageFootH, {0.15, 0.15, 0.20, 1})
        gdsGui_button_create(prefix .. "_navMainMenu", pageName, "stickyToggle",
            "Sprites/button_calculator_pressed.png", "Sprites/button_calculator_released.png",
            "Sprites/button_calculator_deactivated.png",
            footBtnX1, footBtnY, "CC", footBtnW, footBtnH,
            "navGoToMainMenu", globApp.BUTTON_STATES.RELEASED, false, prefix .. "_footer"
        )
        gdsGui_button_create(prefix .. "_navSchematic", pageName, "stickyToggle",
            "Sprites/button_schematic_pressed.png", "Sprites/button_schematic_released.png",
            "Sprites/button_schematic_deactivated.png",
            footBtnX2, footBtnY, "CC", footBtnW, footBtnH,
            "navGoToSystemSchematic", globApp.BUTTON_STATES.RELEASED, false, prefix .. "_footer"
        )
        gdsGui_button_create(prefix .. "_navLearn", pageName, "stickyToggle",
            "Sprites/button_learn_pressed.png", "Sprites/button_learn_released.png",
            "Sprites/button_learn_deactivated.png",
            footBtnX3, footBtnY, "CC", footBtnW, footBtnH,
            "navGoToLearn", globApp.BUTTON_STATES.RELEASED, false, prefix .. "_footer"
        )
        gdsGui_button_create(prefix .. "_navSettings", pageName, "stickyToggle",
            "Sprites/button_settings_pressed.png", "Sprites/button_settings_released.png",
            "Sprites/button_settings_deactivated.png",
            footBtnX4, footBtnY, "CC", footBtnW, footBtnH,
            "navGoToSettings", globApp.BUTTON_STATES.RELEASED, false, prefix .. "_footer"
        )
    end

    createPageHeaderFooter("MainMenu", "MAIN MENU", "mainMenu")
    -- UTC time pinned to the right of the main menu header — always visible
    gdsGui_outputTxtBox_create("mainMenu_utcHeader", "MainMenu", nil,
        globApp.safeScreenArea.w - 4, hdrCY, "RC",
        math.floor(globApp.safeScreenArea.w * 0.30), _hUTCHdr,
        colorWarning, "0000 UTC", 16, "mainMenu_header"
    )
    createPageHeaderFooter("SystemSchematic", "SYSTEM SCHEMATIC", "schematic", "label")
    createPageHeaderFooter("SchematicHome",          "AIRCRAFT",          "schematicHome")
    createPageHeaderFooter("SchematicManageGallery", "SYSTEMS",           "schematicManage")
    createPageHeaderFooter("AircraftGallery",        "MY AIRCRAFT",       "aircraftGallery")

    -- "<" back button on every schematic-flow page EXCEPT Home itself. Needed
    -- because the dock's schematic icon is a stickyToggle (general_gdsGuiLib.
    -- lua / buttons_gdsGuiLib.lua): once pressed it ignores all further taps
    -- until externally reset, so it cannot be tapped again to navigate while
    -- already inside the schematic flow — these pages need their own
    -- explicit way back. The canvas is "inside" the current aircraft's
    -- systems gallery (one level back — see navBackToAircraftSystems); the
    -- systems gallery itself IS "opening an aircraft" now (no separate home
    -- page in between), so it steps back to the top aircraft picker
    -- (SchematicHome), same as the aircraft gallery one level above it.
    for _, backBtn in ipairs({
        {page = "SystemSchematic",          prefix = "schematic",       callback = "navBackToAircraftSystems"},
        {page = "SchematicManageGallery",    prefix = "schematicManage", callback = "navBackToSchematicHome"},
        {page = "AircraftGallery",           prefix = "aircraftGallery", callback = "navBackToSchematicHome"},
    }) do
        gdsGui_button_create(backBtn.prefix .. "_backBtn", backBtn.page, "pushonoff",
            "Sprites/button_schematicBack_pressed.png", "Sprites/button_schematicBack_released.png",
            "Sprites/button_schematicBack_deactivated.png",
            math.floor(globApp.safeScreenArea.w * 0.08), hdrCY, "CC", 32, 32,
            backBtn.callback, globApp.BUTTON_STATES.RELEASED, false, backBtn.prefix .. "_header"
        )
    end

    createPageHeaderFooter("Learn",    "LEARN",     "learn")
    createPageHeaderFooter("Settings", "SETTINGS",  "settings")


    ---------------------------------------------------------------------------
    -- TIMER PANEL
    -- Pixel positions are relative to the container's scroll-rect origin.
    -- Design canvas: 320 px wide, 585 px tall (portrait, 32 px header stripped).
    ---------------------------------------------------------------------------
    gdsGui_container_create("timerPanel", "MainMenu", "TIMER", 32, 0)

    -- Layout anchors: timer text sits at top; control buttons clear it by 8 px.
    local _timerY = 8
    local _btnY   = _timerY + _hTimer + 8

    -- Timer text — centred across the full container width
    local text = timer.mode .. "\nTIMER:\nM " .. format_time(timer.t) .. " S"
    gdsGui_outputTxtBox_create("timerTopRight", "MainMenu", nil,
        _x(160), _timerY, "CT",
        _w(190), _hTimer,
        colorYellow, text, 12, "timerPanel"
    )

    -- Invisible alarm-acknowledge overlay: same width as before, tall enough to
    -- cover the full container content (text + gap + control button row).
    gdsGui_button_create("acknowlegeAlarm", "MainMenu", "pushonoff",
        nil, nil, nil,
        _x(160), _timerY, "CT",
        _w(190), _hTimer + 41,
        "acknowlegeAlarm", globApp.BUTTON_STATES.DEACTIVATED, true, "timerPanel"
    )

    -- Min +/− buttons — inset from left edge, alongside timer text (countdown mode)
    gdsGui_button_create("incrsMinRHTopTimer", "MainMenu", "pushonoff",
        "Sprites/button_min_increase_pressed.png", "Sprites/button_min_increase_released.png",
        nil, _x(20), _timerY, "LT",
        33, 33,
        "incrsMinRHTopTimer", globApp.BUTTON_STATES.DEACTIVATED, true, "timerPanel"
    )
    gdsGui_button_create("dcrsMinRHTopTimer", "MainMenu", "pushonoff",
        "Sprites/button_min_decrease_pressed.png", "Sprites/button_min_decrease_released.png",
        nil, _x(20), _timerY + 36, "LT",
        33, 33,
        "dcrsMinRHTopTimer", globApp.BUTTON_STATES.DEACTIVATED, true, "timerPanel"
    )

    -- Sec +/− buttons — inset from right edge, alongside timer text (countdown mode)
    gdsGui_button_create("incrsSecRHTopTimer", "MainMenu", "pushonoff",
        "Sprites/button_sec_increase_pressed.png", "Sprites/button_sec_increase_released.png",
        nil, _x(300), _timerY, "RT",
        33, 33,
        "incrsSecRHTopTimer", globApp.BUTTON_STATES.DEACTIVATED, true, "timerPanel"
    )
    gdsGui_button_create("dcrsSecRHTopTimer", "MainMenu", "pushonoff",
        "Sprites/button_sec_decrease_pressed.png", "Sprites/button_sec_decrease_released.png",
        nil, _x(300), _timerY + 36, "RT",
        33, 33,
        "dcrsSecRHTopTimer", globApp.BUTTON_STATES.DEACTIVATED, true, "timerPanel"
    )

    -- Control buttons — evenly spaced row below timer text
    gdsGui_button_create("modeSelectRHTopTimer", "MainMenu", "toggle",
        "Sprites/button_timer_mode_pressed.png", "Sprites/button_timer_mode_released.png",
        "Sprites/button_timer_mode_deactivated.png", _x(100), _btnY, "CT",
        33, 33,
        "modeSelectRHTopTimer", globApp.BUTTON_STATES.RELEASED, true, "timerPanel"
    )
    gdsGui_button_create("pauseRHTopTimer", "MainMenu", "toggle",
        "Sprites/button_pause_play_pressed.png", "Sprites/button_pause_play_released.png",
        "Sprites/button_pause_play_deactivated.png", _x(160), _btnY, "CT",
        33, 33,
        "pauseRHTopTimer", globApp.BUTTON_STATES.RELEASED, true, "timerPanel"
    )
    gdsGui_button_create("resetRHTopTimer", "MainMenu", "pushonoff",
        "Sprites/button_reset_pressed.png", "Sprites/button_reset_released.png",
        "Sprites/button_reset_deactivated.png", _x(220), _btnY, "CT",
        33, 33,
        "resetRHTopTimer", globApp.BUTTON_STATES.RELEASED, true, "timerPanel"
    )

    ---------------------------------------------------------------------------
    -- WIND PANEL
    ---------------------------------------------------------------------------
    gdsGui_container_create("windPanel", "MainMenu", "RUNWAY / WIND", 32, 0)

    -- Compass background: inserted first so it renders under the knob
    gdsGui_outputTxtBox_create("compassBg", "MainMenu", "Sprites/bg_compass_visible.png",
        _x(160), _compassY, "CC",
        208, 208,
        {1, 1, 1, 1}, "", 1, "windPanel"
    )

    -- Rotary knob (150×150 px square)
    gdsGui_rotaryKnob_createDual(
        "runwayKnob", "MainMenu",
        _x(160) - 80, _knobY, "LT",
        160,
        36, 0,
        "Sprites/knob_runway_released.png", "Sprites/knob_runway_pressed.png",
        "mainKnobChanged",
        36, 0,
        "Sprites/knob_wind_released.png", "Sprites/knob_wind_pressed.png",
        "windKnobChanged",
        true, "windPanel"
    )

    -- Text boxes
    gdsGui_outputTxtBox_create("crosswindData", "MainMenu", nil,
        _x(160), 10, "CT",
        _w(200), _hCrosswind,
        colorYellow, "WIND: 36000KT", 12, "windPanel"
    )
    gdsGui_outputTxtBox_create("windSpeedLabel", "MainMenu", nil,
        _x(30), 10, "CT",
        75, _hWindLabel,
        colorYellow, "WIND\nSPD", 12, "windPanel"
    )
    gdsGui_outputTxtBox_create("windGustLabel", "MainMenu", nil,
        _x(290), 10, "CT",
        75, _hWindLabel,
        colorYellow, "WIND\nGST", 12, "windPanel"
    )

    -- Scrollbars: top starts just below the speed/gust labels; bottom is fixed
    gdsGui_scrollBar_create("windSpeed", "MainMenu",
        _x(30), _windSbY, 30, _windSbH, "CT", 5, 46, 1,
        "independent", "vertical", 46, "windSpeedChanged",
        true, "windPanel")
    gdsGui_scrollBar_create("windGust", "MainMenu",
        _x(290), _windSbY, 30, _windSbH, "CT", 5, 61, 1,
        "independent", "vertical", 61, "windGustChanged",
        true, "windPanel")

    ---------------------------------------------------------------------------
    -- CALCULATIONS PANEL
    ---------------------------------------------------------------------------
    gdsGui_container_create("calcPanel", "MainMenu", "ASCEND / DESCEND", 32, 0)

    -- Text boxes
    local textAltSlctd = "SLCTD ALT:\n" .. selectedAltitude .. " FT"
    gdsGui_outputTxtBox_create("selectedAltitudeBox", "MainMenu", nil,
        _x(164), 47, "CC",
        _w(110), _hCalcSel,
        colorYellow, textAltSlctd, 12, "calcPanel"
    )
    local textTimeSlctd = "SLCTD TIME:\n" .. selectedTime .. " min"
    gdsGui_outputTxtBox_create("selectedTimeBox", "MainMenu", nil,
        _x(52), 47, "CC",
        _w(110), _hCalcSel,
        colorYellow, textTimeSlctd, 12, "calcPanel"
    )
    local textDegreeSlctd = "SLCTD DEG:\n" .. string.format("%.2f", selectedDegree) .. "°"
    gdsGui_outputTxtBox_create("selectedDegreeBox", "MainMenu", nil,
        _x(267), 47, "CC",
        _w(110), _hCalcSel,
        colorYellow, textDegreeSlctd, 12, "calcPanel"
    )
    local requiredFPMtext = _formatRequiredFPM(selectedAltitude, selectedTime)
    gdsGui_outputTxtBox_create("requiredFPM", "MainMenu", nil,
        _x(110), _calcResCY, "CC",
        _w(80), _hCalcRes,
        colorYellow, requiredFPMtext, 12, "calcPanel"
    )
    local requiredDistance = 0
    if selectedDegree > 0 and selectedAltitude > 0 then
        requiredDistance = math.floor(selectedAltitude / (math.tan(math.rad(selectedDegree)) * 6076.115) + 0.5)
    end
    local requiredDistText = "REQ DIST:\n" .. requiredDistance .. " nm"
    gdsGui_outputTxtBox_create("requiredDistance", "MainMenu", nil,
        _x(211), _calcResCY, "CC",
        _w(80), _hCalcRes,
        colorYellow, requiredDistText, 12, "calcPanel"
    )

    -- Scrollbars: top starts just below the selector boxes
    gdsGui_scrollBar_create("timeScale", "MainMenu",
        _x(51), _calcSbY, 30, 185, "CT", 5, 26, 1,
        "independent", "vertical", 26, "roundSelectedTime",
        true, "calcPanel")
    gdsGui_scrollBar_create("altScale", "MainMenu",
        _x(160), _calcSbY, 30, 185, "CT", 5, 52, 1,
        "independent", "vertical", 52, "roundSelectedAltitude",
        true, "calcPanel")
    gdsGui_scrollBar_create("deg", "MainMenu",
        _x(262), _calcSbY, 30, 185, "CT", 5, 33, 1,
        "independent", "vertical", 33, "roundSelectedDegree",
        true, "calcPanel")

    ---------------------------------------------------------------------------
    -- DUTY / FLIGHT TIME PANEL
    ---------------------------------------------------------------------------
    gdsGui_container_create("dutyPanel", "MainMenu", "DUTY / FLIGHT TIME", 32, 0)

    gdsGui_outputTxtBox_create("dutyStartBox",    "MainMenu", nil,
        _x(160), _d1, "CT", _w(310), _hDutyStart,  colorYellow, "DUTY START: 00:00Z", 12, "dutyPanel")
    gdsGui_outputTxtBox_create("dutyMaxHoursBox", "MainMenu", nil,
        _x(160), _d3, "CT", _w(310), _hDutyMax,    colorYellow, "MAX DUTY: 1 HR",     12, "dutyPanel")
    gdsGui_outputTxtBox_create("lastFlightBox",   "MainMenu", nil,
        _x(160), _d5, "CT", _w(310), _hLastFlight, colorYellow, "LAST FLT BLOCK TIME: 0.0 HRS", 12, "dutyPanel")

    gdsGui_scrollBar_create("dutyStartScale", "MainMenu",
        _x(160), _d2, _w(279), _sbH, "CT", 32, 289, 0,
        "independent", "horizontal", 289, "dutyStartChanged",
        true, "dutyPanel")
    gdsGui_scrollBar_create("dutyHoursScale", "MainMenu",
        _x(160), _d4, _w(279), _sbH, "CT", 5, 20, 0,
        "independent", "horizontal", 20, "dutyHoursChanged",
        true, "dutyPanel")
    gdsGui_scrollBar_create("lastFlightScale", "MainMenu",
        _x(160), _d6, _w(279), _sbH, "CT", 20, 181, 0,
        "independent", "horizontal", 181, "lastFlightChanged",
        true, "dutyPanel")

    gdsGui_outputTxtBox_create("dutyOutBox",  "MainMenu", nil,
        _x(80),  _d7, "CT", _w(120), _hDutyOut, colorYellow, "DUTY OUT\n--:--Z",  12, "dutyPanel")
    gdsGui_outputTxtBox_create("departByBox", "MainMenu", nil,
        _x(240), _d7, "CT", _w(120), _hDutyOut, colorYellow, "DEPART BY\n--:--Z", 12, "dutyPanel")
    gdsGui_outputTxtBox_create("dutyWarningBox", "MainMenu", nil,
        _x(160), _d8, "CT", _w(310), _hDutyWarn, colorWarning,
        "FOR REFERENCE ONLY — verify against applicable FARs and ops specs.", 10, "dutyPanel")

    ---------------------------------------------------------------------------
    -- LEARN PAGE CONTAINERS
    ---------------------------------------------------------------------------
    local learnFontSize = math.floor(gdsGui_general_smartFontScaling(0.035, 0.045))
    local learnTxtW     = math.floor(globApp.safeScreenArea.w * 0.85)
    local learnTxtX     = math.floor(globApp.safeScreenArea.w * 0.5)

    -- Compute the exact pixel height needed for a set of raw segments so the
    -- textbox shows all content without any internal scroll.  Mirrors _buildLines:
    -- frame.width = learnTxtW - 10 (SB_WIDTH), text.width = frame.width * 0.8.
    -- Use fs=16 for worst-case wrapping/height since _applyFontSize can set 16pt.
    local _learnFont   = gdsGui_general_newFont(learnFontSize)
    local _learnFont16 = gdsGui_general_newFont(16)
    local _learnTxtW   = (learnTxtW - 10) * 0.8
    local _learnLineH  = _learnFont16:getHeight()
    local function learnH(rawSegs)
        local n = 0
        for _, s in ipairs(rawSegs) do
            local _, wrapped = _learnFont16:getWrap(s.text, _learnTxtW)
            n = n + #wrapped
        end
        return n * _learnLineH
    end

    gdsGui_container_create("timerLearn", "Learn", "UTC / TIMER", 32, 0)
    gdsGui_outputTxtBox_create("timerLearnContent", "Learn", nil,
        learnTxtX, 10, "CT",
        learnTxtW, learnH(_LEARN_TIMER_RAW),
        {1, 1, 1, 1}, _learnSegsColored(_LEARN_TIMER_RAW, true),
        learnFontSize, "timerLearn", "left"
    )

    gdsGui_container_create("windLearn", "Learn", "RUNWAY / WIND", 32, 0)
    gdsGui_outputTxtBox_create("windLearnContent", "Learn", nil,
        learnTxtX, 10, "CT",
        learnTxtW, learnH(_LEARN_WIND_RAW),
        {1, 1, 1, 1}, _learnSegsColored(_LEARN_WIND_RAW, true),
        learnFontSize, "windLearn", "left"
    )

    gdsGui_container_create("calcLearn", "Learn", "ASCEND / DESCEND", 32, 0)
    gdsGui_outputTxtBox_create("calcLearnContent", "Learn", nil,
        learnTxtX, 10, "CT",
        learnTxtW, learnH(_LEARN_CALC_RAW),
        {1, 1, 1, 1}, _learnSegsColored(_LEARN_CALC_RAW, true),
        learnFontSize, "calcLearn", "left"
    )

    gdsGui_container_create("dutyLearn", "Learn", "DUTY / FLIGHT TIME", 32, 0)
    gdsGui_outputTxtBox_create("dutyLearnContent", "Learn", nil,
        learnTxtX, 10, "CT",
        learnTxtW, learnH(_LEARN_DUTY_RAW),
        {1, 1, 1, 1}, _learnSegsColored(_LEARN_DUTY_RAW, true),
        learnFontSize, "dutyLearn", "left"
    )

    gdsGui_container_create("settingsLearn", "Learn", "SETTINGS", 32, 0)
    gdsGui_outputTxtBox_create("settingsLearnContent", "Learn", nil,
        learnTxtX, 10, "CT",
        learnTxtW, learnH(_LEARN_SETTINGS_RAW),
        {1, 1, 1, 1}, _learnSegsColored(_LEARN_SETTINGS_RAW, true),
        learnFontSize, "settingsLearn", "left"
    )

    gdsGui_container_create("schematicLearn", "Learn", "SYSTEM SCHEMATICS", 32, 0)
    gdsGui_outputTxtBox_create("schematicLearnContent", "Learn", nil,
        learnTxtX, 10, "CT",
        learnTxtW, learnH(_LEARN_SCHEMATIC_RAW),
        {1, 1, 1, 1}, _learnSegsColored(_LEARN_SCHEMATIC_RAW, true),
        learnFontSize, "schematicLearn", "left"
    )

    ---------------------------------------------------------------------------
    -- SETTINGS PAGE CONTAINERS
    ---------------------------------------------------------------------------
    local settingsFontSize = math.floor(gdsGui_general_smartFontScaling(0.035, 0.045))
    local settingsBtnW     = 40
    local settingsBtnH     = 40
    -- RT anchor: right edge sits ~20 px from the container's right edge
    local settingsBtnX     = _x(300)
    local settingsRowY     = 12
    local settingsLabelW   = _w(240)
    local settingsLabelH   = 40
    -- Every settings choice below (DISPLAY, SOUNDS, HAPTICS, FUEL TYPE,
    -- UNITS) uses the same vertical-checkbox-list design: one row per
    -- option, a "stickyToggle" checkbox apiece (fires only RELEASED->
    -- PRESSED, then ignores taps until the OTHER row's callback explicitly
    -- releases it via gdsGui_button_setState), mutually exclusive within
    -- the pair rather than a single two-sided switch.
    local settingsRowY2 = settingsRowY + settingsLabelH
    local settingsCheckboxSize = 28

    gdsGui_container_create("displaySettings", "Settings", "DISPLAY", 32, 0)
    gdsGui_outputTxtBox_create("displayDarkLabel", "Settings", nil,
        12, settingsRowY, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "DARK MODE", settingsFontSize, "displaySettings"
    )
    gdsGui_button_create("displayDarkCheckbox", "Settings", "stickyToggle",
        "Sprites/button_checkbox_pressed.png", "Sprites/button_checkbox_released.png",
        "Sprites/button_checkbox_deactivated.png",
        settingsBtnX, settingsRowY, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "displayDarkSelected", globApp.BUTTON_STATES.RELEASED, true, "displaySettings"
    )
    gdsGui_outputTxtBox_create("displayWhiteLabel", "Settings", nil,
        12, settingsRowY2, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "LIGHT MODE", settingsFontSize, "displaySettings"
    )
    gdsGui_button_create("displayWhiteCheckbox", "Settings", "stickyToggle",
        "Sprites/button_checkbox_pressed.png", "Sprites/button_checkbox_released.png",
        "Sprites/button_checkbox_deactivated.png",
        settingsBtnX, settingsRowY2, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "displayWhiteSelected", globApp.BUTTON_STATES.RELEASED, true, "displaySettings"
    )

    gdsGui_container_create("soundsSettings", "Settings", "TIMER SOUND", 32, 0)
    gdsGui_outputTxtBox_create("soundsOnLabel", "Settings", nil,
        12, settingsRowY, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "ON", settingsFontSize, "soundsSettings"
    )
    gdsGui_button_create("soundOnCheckbox", "Settings", "stickyToggle",
        "Sprites/button_checkbox_pressed.png", "Sprites/button_checkbox_released.png",
        "Sprites/button_checkbox_deactivated.png",
        settingsBtnX, settingsRowY, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "soundOnSelected", globApp.BUTTON_STATES.RELEASED, true, "soundsSettings"
    )
    gdsGui_outputTxtBox_create("soundsOffLabel", "Settings", nil,
        12, settingsRowY2, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "OFF", settingsFontSize, "soundsSettings"
    )
    gdsGui_button_create("soundOffCheckbox", "Settings", "stickyToggle",
        "Sprites/button_checkbox_pressed.png", "Sprites/button_checkbox_released.png",
        "Sprites/button_checkbox_deactivated.png",
        settingsBtnX, settingsRowY2, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "soundOffSelected", globApp.BUTTON_STATES.RELEASED, true, "soundsSettings"
    )

    gdsGui_container_create("hapticsSettings", "Settings", "HAPTICS", 32, 0)
    gdsGui_outputTxtBox_create("hapticsOnLabel", "Settings", nil,
        12, settingsRowY, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "ON", settingsFontSize, "hapticsSettings"
    )
    gdsGui_button_create("hapticsOnCheckbox", "Settings", "stickyToggle",
        "Sprites/button_checkbox_pressed.png", "Sprites/button_checkbox_released.png",
        "Sprites/button_checkbox_deactivated.png",
        settingsBtnX, settingsRowY, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "hapticsOnSelected", globApp.BUTTON_STATES.RELEASED, true, "hapticsSettings"
    )
    gdsGui_outputTxtBox_create("hapticsOffLabel", "Settings", nil,
        12, settingsRowY2, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "OFF", settingsFontSize, "hapticsSettings"
    )
    gdsGui_button_create("hapticsOffCheckbox", "Settings", "stickyToggle",
        "Sprites/button_checkbox_pressed.png", "Sprites/button_checkbox_released.png",
        "Sprites/button_checkbox_deactivated.png",
        settingsBtnX, settingsRowY2, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "hapticsOffSelected", globApp.BUTTON_STATES.RELEASED, true, "hapticsSettings"
    )

    gdsGui_container_create("fontSizeSettings", "Settings", "FONT SIZE", 32, 0)
    gdsGui_outputTxtBox_create("fontSizeLabel", "Settings", nil,
        12, settingsRowY, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "FONT SIZE: 12pt", settingsFontSize, "fontSizeSettings"
    )
    gdsGui_scrollBar_create("fontSizeScale", "Settings",
        _x(160), 60, _w(270), 30, "CT", 5, 5, 0,
        "independent", "horizontal", 5, "fontSizeChanged",
        true, "fontSizeSettings"
    )

    -- FUEL TYPE: which density (model/fluid.lua has no notion of this —
    -- it's purely a display-layer conversion) the control-mode tank
    -- quick-view's weight-equivalent line uses — see AVFUEL_LBS_PER_GAL/
    -- JETFUEL_LBS_PER_GAL.
    gdsGui_container_create("fuelTypeSettings", "Settings", "FUEL TYPE", 32, 0)
    gdsGui_outputTxtBox_create("fuelTypeAvfuelLabel", "Settings", nil,
        12, settingsRowY, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "AVFUEL", settingsFontSize, "fuelTypeSettings"
    )
    gdsGui_button_create("fuelTypeAvfuelCheckbox", "Settings", "stickyToggle",
        "Sprites/button_checkbox_pressed.png", "Sprites/button_checkbox_released.png",
        "Sprites/button_checkbox_deactivated.png",
        settingsBtnX, settingsRowY, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "fuelTypeAvfuelSelected", globApp.BUTTON_STATES.RELEASED, true, "fuelTypeSettings"
    )
    gdsGui_outputTxtBox_create("fuelTypeJetfuelLabel", "Settings", nil,
        12, settingsRowY2, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "JETFUEL", settingsFontSize, "fuelTypeSettings"
    )
    gdsGui_button_create("fuelTypeJetfuelCheckbox", "Settings", "stickyToggle",
        "Sprites/button_checkbox_pressed.png", "Sprites/button_checkbox_released.png",
        "Sprites/button_checkbox_deactivated.png",
        settingsBtnX, settingsRowY2, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "fuelTypeJetfuelSelected", globApp.BUTTON_STATES.RELEASED, true, "fuelTypeSettings"
    )

    -- UNITS: GALLONS or LITERS for every fuel-quantity display in the app
    -- (the design-mode tank label's own QUANTITY line and the control-mode
    -- quick-view alike — see _tankVolumeText).
    gdsGui_container_create("volumeUnitSettings", "Settings", "UNITS", 32, 0)
    gdsGui_outputTxtBox_create("volumeUnitGallonsLabel", "Settings", nil,
        12, settingsRowY, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "GALLONS", settingsFontSize, "volumeUnitSettings"
    )
    gdsGui_button_create("volumeUnitGallonsCheckbox", "Settings", "stickyToggle",
        "Sprites/button_checkbox_pressed.png", "Sprites/button_checkbox_released.png",
        "Sprites/button_checkbox_deactivated.png",
        settingsBtnX, settingsRowY, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "volumeUnitGallonsSelected", globApp.BUTTON_STATES.RELEASED, true, "volumeUnitSettings"
    )
    gdsGui_outputTxtBox_create("volumeUnitLitersLabel", "Settings", nil,
        12, settingsRowY2, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "LITERS", settingsFontSize, "volumeUnitSettings"
    )
    gdsGui_button_create("volumeUnitLitersCheckbox", "Settings", "stickyToggle",
        "Sprites/button_checkbox_pressed.png", "Sprites/button_checkbox_released.png",
        "Sprites/button_checkbox_deactivated.png",
        settingsBtnX, settingsRowY2, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "volumeUnitLitersSelected", globApp.BUTTON_STATES.RELEASED, true, "volumeUnitSettings"
    )

    -- RESTORE PURCHASES -- required by App Store review guidelines for any
    -- app selling non-consumable IAP (TODO.md §1's own unchecked item on
    -- this): lets a user who reinstalled/switched devices get back access
    -- they already paid for. Reuses the paywall's own generic "continue"
    -- icon (button_continue_*.png) -- no dedicated sprite exists for this
    -- yet, and the icon carries no baked-in text of its own to contradict.
    -- See restorePurchasesPressed (SCHEMATIC PAYWALL CALLBACKS) -- a no-op
    -- on any platform/build without a native IAP binding, so this row is
    -- harmless (if unhelpful) there too, not hidden outright.
    gdsGui_container_create("restorePurchasesSettings", "Settings", "PURCHASES", 32, 0)
    gdsGui_outputTxtBox_create("restorePurchasesLabel", "Settings", nil,
        12, settingsRowY, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "RESTORE PURCHASES", settingsFontSize, "restorePurchasesSettings"
    )
    gdsGui_button_create("restorePurchasesBtn", "Settings", "pushonoff",
        "Sprites/button_continue_pressed.png", "Sprites/button_continue_released.png",
        "Sprites/button_continue_deactivated.png",
        settingsBtnX, settingsRowY, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "restorePurchasesPressed", globApp.BUTTON_STATES.RELEASED, true, "restorePurchasesSettings"
    )

    -- TESTING (DEV ONLY) panel -- every row in it is dev/debug-only tooling
    -- (RESET APP, the demo-edit unlock, EXPORT/IMPORT DEMO AIRCRAFT), never
    -- meant to ship. Normally gated on love.filesystem.isFused() -- false
    -- when running from source (`love .`, during dev), true for a packaged
    -- build (TestFlight/App Store/an Xcode archive) -- same fused check
    -- _bakeDemoAircraftOverrides below already uses to tell the two apart.
    --
    -- TEMPORARY OVERRIDE: forced on even for fused builds, so this panel is
    -- reachable from a TestFlight install for baking the DEMO AIRCRAFT on a
    -- real device. REVERT to `if not love.filesystem.isFused() then` before
    -- any real release build -- this panel (RESET APP included) must not
    -- ship to end users.
    if true then
    -- TEMPORARY (testing only — remove before release, along with
    -- resetAppForTesting() above): one-tap dev control that wipes every
    -- aircraft and re-locks every paid system, simulating a genuine first
    -- launch, for testing the paywall/locked-tile/onboarding flow without
    -- manually deleting save files on disk.
    gdsGui_container_create("testingSettings", "Settings", "TESTING (DEV ONLY)", 32, 0)
    gdsGui_outputTxtBox_create("testingResetPurchasesLabel", "Settings", nil,
        12, settingsRowY, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "RESET APP (FRESH INSTALL)", settingsFontSize, "testingSettings"
    )
    gdsGui_button_create("testingResetPurchasesBtn", "Settings", "pushonoff",
        "Sprites/button_reset_pressed.png", "Sprites/button_reset_released.png",
        "Sprites/button_reset_deactivated.png",
        settingsBtnX, settingsRowY, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "testingResetPurchasesPressed", globApp.BUTTON_STATES.RELEASED, true, "testingSettings"
    )

    -- TEMPORARY (testing only — remove before release): backdoor into
    -- editing the shipped DEMO AIRCRAFT's own system content (see
    -- _devDemoEditUnlocked's own comment, above SCHEMATIC_CATALOG). A plain
    -- "toggle" (not stickyToggle) so its own pressed/released visual always
    -- reflects _devDemoEditUnlocked directly, as last left.
    local settingsRowY3 = settingsRowY2 + settingsLabelH
    gdsGui_outputTxtBox_create("testingDemoEditLabel", "Settings", nil,
        12, settingsRowY2, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "UNLOCK DEMO AIRCRAFT EDITING", settingsFontSize, "testingSettings"
    )
    gdsGui_button_create("testingDemoEditToggle", "Settings", "toggle",
        "Sprites/button_checkbox_pressed.png", "Sprites/button_checkbox_released.png",
        "Sprites/button_checkbox_deactivated.png",
        settingsBtnX, settingsRowY2, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "testingDemoEditToggled", _devDemoEditUnlocked and globApp.BUTTON_STATES.PRESSED or globApp.BUTTON_STATES.RELEASED,
        true, "testingSettings"
    )
    -- Writes the DEMO AIRCRAFT's current (live, possibly just-edited) record
    -- to its own standalone save-dir file as plain Lua source (table.show,
    -- same serializer appSettings/schematicStore already use) — read it from
    -- love.filesystem.getSaveDirectory() and hand-copy the systems you're
    -- happy with into _buildDemoCatalogSystem/_buildDemoAircraft's own
    -- source. Deliberately not an automatic source-file rewrite: a human
    -- reviewing and pasting the result in is the actual safety step here.
    gdsGui_outputTxtBox_create("testingExportDemoLabel", "Settings", nil,
        12, settingsRowY3, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "EXPORT DEMO AIRCRAFT", settingsFontSize, "testingSettings"
    )
    gdsGui_button_create("testingExportDemoBtn", "Settings", "pushonoff",
        "Sprites/button_export_pressed.png", "Sprites/button_export_released.png",
        "Sprites/button_export_deactivated.png",
        settingsBtnX, settingsRowY3, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "testingExportDemoAircraftPressed", globApp.BUTTON_STATES.RELEASED, true, "testingSettings"
    )
    -- Round-trip counterpart to EXPORT above: drop a demoAircraftExport.lua
    -- (exported from a phone, carried over via Drive/AirDrop/whatever) into
    -- THIS machine's own save directory (love.filesystem.getSaveDirectory()
    -- -- same file EXPORT itself writes, so exporting then importing on the
    -- same machine is a harmless no-op round-trip), then tap this to load it
    -- and replace the live aircraft_demo record with it, so it opens in
    -- MY AIRCRAFT > DEMO AIRCRAFT immediately, no relaunch needed.
    local settingsRowY4 = settingsRowY3 + settingsLabelH
    gdsGui_outputTxtBox_create("testingImportDemoLabel", "Settings", nil,
        12, settingsRowY4, "LT", settingsLabelW, settingsLabelH,
        {1, 1, 1, 1}, "IMPORT DEMO AIRCRAFT", settingsFontSize, "testingSettings"
    )
    gdsGui_button_create("testingImportDemoBtn", "Settings", "pushonoff",
        "Sprites/button_import_pressed.png", "Sprites/button_import_released.png",
        "Sprites/button_import_deactivated.png",
        settingsBtnX, settingsRowY4, "RT", settingsCheckboxSize, settingsCheckboxSize,
        "testingImportDemoAircraftPressed", globApp.BUTTON_STATES.RELEASED, true, "testingSettings"
    )
    end

    ---------------------------------------------------------------------------
    -- SYSTEM SCHEMATIC PAGE (premium feature)
    -- The canvas is NOT container-managed (container_gdsGuiLib.lua only lays
    -- out button/outputTextBox/scrollBar/rotaryKnob) — it is a standalone
    -- region sized/positioned the same way the header/footer strips are,
    -- filling the body between them. Floating control buttons below the
    -- header are created without a containerName so they draw directly on
    -- top of the canvas (gdsGui_button_draw runs after gdsGui_schematic_draw).
    ---------------------------------------------------------------------------
    local schBtnRowYFrac = (pageHdrH + 16) / globApp.safeScreenArea.h
    local schLabelYFrac  = (pageHdrH + 16 + 30 + 10) / globApp.safeScreenArea.h
    -- schLabelYFrac is now a small caption row (ZOOM/SNAP/COMBO, see the
    -- readout creation calls below) with the live value sitting just under
    -- it at schValueYFrac -- a compact two-row "mini table" read structured
    -- the way a real gdsGui_table_create widget would be, without actually
    -- adopting it (that widget forces its own title bar + column-header
    -- chrome and a 120px-per-column minimum -- both wildly oversized for a
    -- ~20px header strip; see its own doc comment).
    local schValueYFrac  = schLabelYFrac + (11 / globApp.safeScreenArea.h)
    local schCanvasYFrac = schLabelYFrac + (30 / globApp.safeScreenArea.h)
    local schCanvasHFrac = 1 - schCanvasYFrac - (pageFootH / globApp.safeScreenArea.h) - 0.01
    -- canvas.w = wFrac*safeW, canvas.h = hFrac*safeH, so canvas.w/canvas.h
    -- only equals the screen's own aspect ratio (safeW/safeH) when
    -- wFrac == hFrac. Setting wFrac to schCanvasHFrac (instead of the old
    -- fixed 1.0 = full width) makes the embedded canvas's box the same
    -- shape as the full-screen page, so going full screen (see
    -- schematicFullScreenTogglePressed) is a uniform scale-up with no
    -- stretch — centered horizontally since it's now narrower than the
    -- full safe width.
    local schCanvasWFrac = schCanvasHFrac
    local schCanvasXFrac = (1 - schCanvasWFrac) / 2

    -- 4-button row: MODE | ACTIONS (mode-sensitive: add/reset in design, select
    -- control in control) | SNAPSHOT | FULL SCREEN. No dedicated wire tool
    -- button — a wire is drawn via ADD WIRE on an element's own edit menu
    -- instead (see gdsGui_schematic_internal_onElementEditChosen).
    -- SNAPSHOT is the only place a snapshot can be captured (design mode
    -- only, same gating the old DELETE SELECTED button used) — the ACTIONS
    -- menu no longer offers CAPTURE SNAPSHOT. Per-element/wire deletion is
    -- handled by tapping the selected element/wire's own edit menu.
    -- MODE shows the icon for the action a tap performs, not the current mode:
    -- a steering wheel (tap to go operate/control) while in design, a pencil
    -- (tap to go edit/design) while in control.
    gdsGui_button_create("schematicModeToggle", "SystemSchematic", "toggle",
        "Sprites/button_schematicModeToggle_pressed.png", "Sprites/button_schematicModeToggle_released.png",
        "Sprites/button_schematicModeToggle_deactivated.png",
        0.125, schBtnRowYFrac, "CT", 30, 30,
        "schematicModeToggled", globApp.BUTTON_STATES.PRESSED, true, nil
    )
    -- ACTIONS: opens a mode-sensitive menu rather than acting directly, since
    -- it now covers everything design/control mode can do besides capturing
    -- a snapshot and deleting a single selected element
    -- (see schematicContextButtonPressed).
    gdsGui_button_create("schematicContextButton", "SystemSchematic", "pushonoff",
        "Sprites/button_menu_pressed.png", "Sprites/button_menu_released.png",
        "Sprites/button_menu_deactivated.png",
        0.375, schBtnRowYFrac, "CT", 30, 30,
        "schematicContextButtonPressed", globApp.BUTTON_STATES.RELEASED, true, nil
    )
    -- SNAPSHOT (camera): the sole entry point for capturing a snapshot of
    -- the current control combination's colors. Design-mode only, same
    -- enable/disable gating the old DELETE SELECTED button used.
    gdsGui_button_create("schematicSnapshotBtn", "SystemSchematic", "pushonoff",
        "Sprites/button_snapshot_pressed.png", "Sprites/button_snapshot_released.png", "Sprites/button_snapshot_deactivated.png",
        0.625, schBtnRowYFrac, "CT", 30, 30,
        "captureSchematicSnapshot", globApp.BUTTON_STATES.RELEASED, true, nil
    )
    -- FULL SCREEN: viewing-only convenience, so it's only enabled in control
    -- mode (deactivated in design, same gating pattern as SNAPSHOT in reverse).
    gdsGui_button_create("schematicFullScreenToggle", "SystemSchematic", "pushonoff",
        "Sprites/button_fullScreen_pressed.png",
        "Sprites/button_fullScreen_released.png",
        "Sprites/button_fullScreen_deactivated.png",
        0.875, schBtnRowYFrac, "CT", 30, 30,
        "schematicFullScreenTogglePressed", globApp.BUTTON_STATES.DEACTIVATED, true, nil
    )
    -- DOCK TOGGLE: fixed at the canvas's own top-right corner (containerName
    -- nil, same floating-chrome convention as every other button here —
    -- positioned straight off safeScreenArea, not off the canvas box, so it
    -- never moves with the canvas's own pan/zoom), ABOVE the five tool
    -- buttons below it (ADD/PAINT/ANNUNCIATOR/GEAR/AI — see
    -- _SCHEMATIC_DOCK_TOOLS/schematicDockTogglePressed). A sticky toggle:
    -- RELEASED (down chevron) means the dock is collapsed and tapping it
    -- opens, revealing the tools below; PRESSED (up chevron) means it's open
    -- and tapping it collapses them back up — standard disclosure-arrow
    -- convention, matching the tools' own vertical stacking (left/right
    -- chevrons made sense back when this mirrored the "<" BACK button; it no
    -- longer does). Design-mode only, same enable/disable gating the five
    -- tools below it use.
    gdsGui_button_create("schematicDockToggle", "SystemSchematic", "toggle",
        "Sprites/button_schematicDockToggle_pressed.png",
        "Sprites/button_schematicDockToggle_released.png",
        "Sprites/button_schematicDockToggle_deactivated.png",
        0.97, schCanvasYFrac, "RT", 36, 36,
        "schematicDockTogglePressed",
        _schematicDockOpen and globApp.BUTTON_STATES.PRESSED or globApp.BUTTON_STATES.RELEASED, true, nil
    )
    -- ADD ("+"): docked directly below the dock toggle, same floating-chrome
    -- convention. Design-mode only, same enable/disable gating SNAPSHOT uses
    -- (see schematicModeToggled/_openSystemIntoCanvas) — the sole entry
    -- point into the ADD cascade now (see schematicAddBtnPressed), replacing
    -- the old ACTIONS-menu "ADD ELEMENT/CONTROL" row.
    -- Vertical spacing for every tool below the dock toggle (ADD/PAINT/
    -- ANNUNCIATOR/GEAR/AI/BACKGROUND): tightened from a 10px gap to 2px
    -- (adding BACKGROUND as a 6th tool pushed the column's bottom edge past
    -- schCombBtnYFrac — see its own "0.75 panelH fraction" comment — so
    -- COMBINATION PREV/NEXT, which sit at a fixed fraction of the canvas
    -- for an unrelated reason, started drawing underneath/catching taps
    -- meant for the new tool at the base 375x667 window size; every button
    -- here stays the same 36x36 size, only the gap between them shrank).
    local schDockPitchFrac = (36 + 2) / globApp.safeScreenArea.h
    -- Published for the scrollable wheel (_schematicDockLayoutApply) to
    -- derive the live pixel pitch against whatever safeScreenArea.h is at
    -- the time, not just this one setup call — see its own comment.
    _schematicDockPitchFrac = schDockPitchFrac
    gdsGui_button_create("schematicAddBtn", "SystemSchematic", "toggle",
        "Sprites/button_schematicAdd_pressed.png",
        "Sprites/button_schematicAdd_released.png",
        "Sprites/button_schematicAdd_deactivated.png",
        0.97, schCanvasYFrac + schDockPitchFrac, "RT", 36, 36,
        "schematicAddBtnPressed", globApp.BUTTON_STATES.RELEASED, true, nil
    )
    -- PAINT (brush): docked directly below ADD, same floating-chrome
    -- convention. A sticky on/off toggle (unlike every other dock button
    -- here, which are momentary "pushonoff") since it represents a mode that
    -- stays active across any number of canvas taps — see
    -- schematicPaintBtnPressed/gdsGui_schematic_armPaintMode. Design-mode
    -- only, same enable/disable gating SNAPSHOT/ADD use. Replaces the old
    -- per-item edit menu's embedded color-swatch row (see
    -- gdsGui_schematic_openElementEditMenu and its wire/control siblings).
    gdsGui_button_create("schematicPaintBtn", "SystemSchematic", "toggle",
        "Sprites/button_schematicPaint_pressed.png",
        "Sprites/button_schematicPaint_released.png",
        "Sprites/button_schematicPaint_deactivated.png",
        0.97, schCanvasYFrac + 2 * schDockPitchFrac, "RT", 36, 36,
        "schematicPaintBtnPressed", globApp.BUTTON_STATES.RELEASED, true, nil
    )
    -- ANNUNCIATOR: docked directly below PAINT, same floating-chrome
    -- convention and sticky "toggle" type (stays open across any number of
    -- row taps, same as PAINT staying armed — see
    -- schematicAnnunciatorBtnPressed/gdsGui_schematic_setAnnunciatorPanelOpen).
    -- Design-mode only, same enable/disable gating SNAPSHOT/ADD/PAINT use.
    gdsGui_button_create("schematicAnnunciatorBtn", "SystemSchematic", "toggle",
        "Sprites/button_schematicAnnunciator_pressed.png",
        "Sprites/button_schematicAnnunciator_released.png",
        "Sprites/button_schematicAnnunciator_deactivated.png",
        0.97, schCanvasYFrac + 3 * schDockPitchFrac, "RT", 36, 36,
        "schematicAnnunciatorBtnPressed", globApp.BUTTON_STATES.RELEASED, true, nil
    )
    -- GEAR: docked directly below ANNUNCIATOR. The aircraft's global gear
    -- position (DOWN = on the ground, UP = airborne — see _relays.GEAR_ID);
    -- a sticky toggle, pressed = DOWN. Design mode only; control mode has
    -- its own copy, schematicGearCtlBtn, below.
    gdsGui_button_create("schematicGearBtn", "SystemSchematic", "toggle",
        "Sprites/button_schematicGear_pressed.png",
        "Sprites/button_schematicGear_released.png",
        "Sprites/button_schematicGear_deactivated.png",
        0.97, schCanvasYFrac + 4 * schDockPitchFrac, "RT", 36, 36,
        "schematicGearBtnPressed", globApp.BUTTON_STATES.RELEASED, true, nil
    )
    -- GEAR (control mode): same dock column as the design tools above
    -- (_SCHEMATIC_CONTROL_DOCK_TOOLS), top slot — it's the only control-mode
    -- tool today, so it sits right under the toggle exactly like ADD does in
    -- design mode. Used to live in its own fixed CT slot; moved into the
    -- dock so it collapses/expands with schematicDockToggle like everything
    -- else, and so future control-mode tools have somewhere to stack below it.
    gdsGui_button_create("schematicGearCtlBtn", "SystemSchematic", "toggle",
        "Sprites/button_schematicGear_pressed.png",
        "Sprites/button_schematicGear_released.png",
        "Sprites/button_schematicGear_deactivated.png",
        0.97, schCanvasYFrac + schDockPitchFrac, "RT", 36, 36,
        "schematicGearBtnPressed", globApp.BUTTON_STATES.RELEASED, true, nil
    )
    _relays.refreshGearButtons()
    -- AI: docked directly below GEAR, same floating-chrome
    -- convention and sticky "toggle" type (stays open across any number of
    -- taps, same as PAINT/ANNUNCIATOR). Deliberately NOT one of
    -- _SCHEMATIC_DOCK_TOOLS' mutually-exclusive set, unlike those three —
    -- it's a read-only info overlay (see drawSchematicAiPanel), so there's
    -- no reason it couldn't stay open alongside PAINT or an ADD placement;
    -- it just sits in its own fixed slot below them, toggled independently
    -- (schematicAiBtnPressed). Design-mode only, same enable/disable
    -- gating SNAPSHOT/ADD/PAINT/ANNUNCIATOR use.
    gdsGui_button_create("schematicAiBtn", "SystemSchematic", "toggle",
        "Sprites/button_schematicAi_pressed.png",
        "Sprites/button_schematicAi_released.png",
        "Sprites/button_schematicAi_deactivated.png",
        0.97, schCanvasYFrac + 5 * schDockPitchFrac, "RT", 36, 36,
        "schematicAiBtnPressed", globApp.BUTTON_STATES.RELEASED, true, nil
    )
    -- BACKGROUND: docked directly below AI, same floating-chrome convention.
    -- A sticky toggle like ADD (part of _SCHEMATIC_DOCK_TOOLS' mutually-
    -- exclusive set, since it opens a real canvas.menu — see
    -- schematicBackGroundBtnPressed) that opens a small switch-per-row menu
    -- (_openBackgroundMenu) for independently showing/hiding the aircraft
    -- watermark and the ASU/GPU/FUEL truck corner watermarks. Design-mode
    -- only, same enable/disable gating every other dock tool uses.
    gdsGui_button_create("schematicBackGroundBtn", "SystemSchematic", "toggle",
        "Sprites/button_schematicBackGround_pressed.png",
        "Sprites/button_schematicBackGround_released.png",
        "Sprites/button_schematicBackGround_deactivated.png",
        0.97, schCanvasYFrac + 6 * schDockPitchFrac, "RT", 36, 36,
        "schematicBackGroundBtnPressed", globApp.BUTTON_STATES.RELEASED, true, nil
    )
    -- The dock starts in whatever state _schematicDockOpen already was (true
    -- the first time love.load() runs this; otherwise whatever the user last
    -- left it, since reopening the SystemSchematic page re-runs this setup
    -- every time — see createSchematicObjects' own call site) — this just
    -- applies that state to the six tool buttons' visibility, same as
    -- schematicDockTogglePressed does when actually tapped.
    schematicDockTogglePressed(_schematicDockOpen and globApp.BUTTON_STATES.PRESSED or globApp.BUTTON_STATES.RELEASED)
    -- COMBINATION PREV/NEXT — design-mode-only, fixed at the left/right
    -- edges of the screen (containerName nil, so like every other floating
    -- schematic chrome button they're positioned straight off safeScreenArea
    -- and never move with the canvas's own pan/zoom). Anchored bottom (LB/RB)
    -- flush with the canvas's OWN bottom edge (schCanvasYFrac + schCanvasHFrac
    -- — on a tall/narrow screen the dock column's own tools (ADD/PAINT/.../
    -- BACKGROUND) can run past the old 0.75-of-canvas spot these used to sit
    -- at, so they're pinned to the true bottom instead to guarantee no
    -- overlap). _aiPanelRect insets its own width to fit between them rather
    -- than the other way around. Each press walks the control-position
    -- combination counter one step (see gdsGui_schematic_stepCombination) —
    -- deactivated whenever there's nothing to cycle (control mode, or fewer
    -- than 2 total combinations), see the per-frame poll in love.update()
    -- below.
    local schCombBtnYFrac = schCanvasYFrac + schCanvasHFrac
    gdsGui_button_create("schematicCombPrevBtn", "SystemSchematic", "pushonoff",
        "Sprites/button_schematicCombPrev_pressed.png",
        "Sprites/button_schematicCombPrev_released.png",
        "Sprites/button_schematicCombPrev_deactivated.png",
        0, schCombBtnYFrac, "LB", _SCHEMATIC_COMB_BTN_W, 64,
        "schematicCombPrevPressed", globApp.BUTTON_STATES.DEACTIVATED, true, nil
    )
    gdsGui_button_create("schematicCombNextBtn", "SystemSchematic", "pushonoff",
        "Sprites/button_schematicCombNext_pressed.png",
        "Sprites/button_schematicCombNext_released.png",
        "Sprites/button_schematicCombNext_deactivated.png",
        1, schCombBtnYFrac, "RB", _SCHEMATIC_COMB_BTN_W, 64,
        "schematicCombNextPressed", globApp.BUTTON_STATES.DEACTIVATED, true, nil
    )
    -- A compact three-column mini-table: a small dim caption ("ZOOM"/
    -- "SNAP"/"COMBO") at schLabelYFrac over its own live value in full
    -- colorYellow at schValueYFrac right below it — the same "caption over
    -- value" stat-tile reading a real table's header-row-over-data-row
    -- would give, at a fraction of the footprint. Column order/widths
    -- unchanged from before: ZOOM (shortest, fixed-ish length — "999.9x"
    -- never gets much longer) — SNAPSHOT — COMBINATION (longest and most
    -- variable, since it can grow a trailing " (PREDICTED)" — see its own
    -- creation comment below). All six boxes (3 captions + 3 values) are
    -- "label"-mode: single line, truncated with "…" rather than wrapped or
    -- shrunk, so generous width alone was never the guarantee against
    -- wrapping -- it's the mode. The value text dropped the old
    -- "SNAP: "/"[...]" prefixes/brackets (see _setSnapshotLabelText and the
    -- combText format below) now that the caption above each value carries
    -- that label instead.
    local schCaptionColor = {1, 1, 0, 0.55}  -- dim colorYellow -- a caption, not the value itself
    gdsGui_outputTxtBox_create("schematicZoomCaption", "SystemSchematic", nil,
        0.02, schLabelYFrac, "LT", _w(55), 11,
        schCaptionColor, "ZOOM", 8, nil, "center", "label"
    )
    gdsGui_outputTxtBox_create("schematicZoomLabel", "SystemSchematic", nil,
        0.02, schValueYFrac, "LT", _w(55), 16,
        colorYellow, "1.0x", 12, nil, "center", "label"
    )
    gdsGui_outputTxtBox_create("schematicSnapshotCaption", "SystemSchematic", nil,
        0.21, schLabelYFrac, "LT", _w(85), 11,
        schCaptionColor, "SNAP", 8, nil, "center", "label"
    )
    gdsGui_outputTxtBox_create("schematicSnapshotLabel", "SystemSchematic", nil,
        0.21, schValueYFrac, "LT", _w(85), 16,
        colorYellow, "0", 12, nil, "center", "label"
    )
    -- COMBINATION readout — current/total of every possible control-
    -- position combination, plus a checkmark that's green once a snapshot
    -- has been captured for whichever combination is currently showing
    -- (gray/empty otherwise), and a trailing " (PREDICTED)" (Phase 5) when
    -- the shown color is only a model guess, not an authored snapshot —
    -- by far the longest string any of these three readouts ever shows, so
    -- it gets the largest share of the row, immediately left of
    -- schematicCombCheckIcon.
    gdsGui_outputTxtBox_create("schematicCombCaption", "SystemSchematic", nil,
        0.49, schLabelYFrac, "LT", _w(140), 11,
        schCaptionColor, "COMBO", 8, nil, "center", "label"
    )
    gdsGui_outputTxtBox_create("schematicCombLabel", "SystemSchematic", nil,
        0.49, schValueYFrac, "LT", _w(140), 16,
        colorYellow, "1/1", 12, nil, "center", "label"
    )
    -- fontSize 10 (not 1) despite this box showing no text of its own: love's
    -- font is global draw state, and outputTxtBox_draw sets it per box
    -- (including text-less ones) — being the last outputTxtBox on this page,
    -- a tiny fontSize here would otherwise leak into gdsGui_schematic_draw's
    -- own element/control label text right after, shrinking it to the point
    -- of illegibility (see schematicZoomLabel/schematicCombLabel above, which
    -- this matches).
    gdsGui_outputTxtBox_create("schematicCombCheckIcon", "SystemSchematic",
        "Sprites/icon_schematicCombSnapshot_empty.png",
        0.985, schValueYFrac, "RT", _w(16), _w(16),
        {1, 1, 1, 1}, "", 12, nil
    )
    gdsGui_schematic_create("mainCanvas", "SystemSchematic", schCanvasXFrac, schCanvasYFrac, "LT", schCanvasWFrac, schCanvasHFrac)
    -- A demo aircraft built above was sized for the default window; now that
    -- the canvas exists, size it for this screen (see _demoCanvasSize).
    if _demoAircraftRebuilt then
        _demoAircraftRebuilt.systems = _buildDemoAircraft().systems
        _demoAircraftRebuilt = nil
        _saveSchematicStore()
    end
    -- Initial wheel layout at scroll 0 — matches every tool's own
    -- fraction-based position above exactly (so this is a no-op for their
    -- on-screen spot), but it's what actually populates
    -- _schematicDockScrolledOut the first time, before love.update's own
    -- per-frame call ever runs. Needs mainCanvas to already exist (just
    -- above) since it reads the canvas's own live height.
    _schematicDockLayoutApply()
    -- So the paint-mode swatch palette cascades from the PAINT dock button
    -- itself (see _paintPaletteGeometry in schematic_gdsGuiLib.lua) instead
    -- of floating at an unrelated spot on the canvas.
    gdsGui_schematic_setPaintButtonName("mainCanvas", "schematicPaintBtn")
    -- Same convention for the annunciator management panel, cascading
    -- leftward out of its own dock button — see
    -- _annunciatorPanelGeometry in schematic_gdsGuiLib.lua.
    gdsGui_schematic_setAnnunciatorButtonName("mainCanvas", "schematicAnnunciatorBtn")
    -- Keeps every mode-dependent button/dock-tool in sync even when the
    -- library changes mode on its own (the control-mode long-press's
    -- auto-promote/revert) rather than through schematicModeToggled — see
    -- _onSchematicModeChanged.
    gdsGui_schematic_setModeChangedCallback("mainCanvas", "_onSchematicModeChanged")
    -- Control-mode tap on a plain element (a fluid tank, say) with its own
    -- quick view -- see _elementControlRows.
    gdsGui_schematic_setElementControlRowsCallback("mainCanvas", "_elementControlRows")
    -- These float above the canvas rather than sitting flush in a header/
    -- footer row, so they get the same soft elevation shadow a dragged
    -- element already draws with (see _selection.beginLift in
    -- schematic_gdsGuiLib.lua) instead of looking pasted flat onto it.
    for _, name in pairs(_SCHEMATIC_DOCK_TOOLS) do gdsGui_button_setFloatingShadow(name, true) end
    gdsGui_button_setFloatingShadow("schematicDockToggle", true)
    gdsGui_button_setFloatingShadow("schematicModeToggle", true)
    gdsGui_button_setFloatingShadow("schematicFullScreenToggle", true)
    _applySchematicBackgrounds(nil)
    -- Fires on every design-mode edit (add/move/rotate/recolor/rename/
    -- delete/property change — see _notifyChanged in schematic_gdsGuiLib.lua),
    -- so in-progress work survives a quit/background without waiting for the
    -- next page-nav save point.
    _findSchematicCanvas().onChange = "schematicCanvasChanged"
    -- Fires once, right after a freshly-placed element/control is created —
    -- see schematicSourceElementPlaced below, which now only ever acts on a
    -- relay (BUS TIE): everything else a "source"-role item or a plain
    -- element's own default properties need is collected up front by the
    -- placement grid itself, via the two hooks right below instead.
    _findSchematicCanvas().onElementPlaced = "schematicSourceElementPlaced"
    -- Extra rows (SOURCE TYPE/VOLTAGE for a "source"-role item) appended
    -- right after NAME in that one unified placement grid — see
    -- schematic_gdsGuiLib.lua's _openElementPlacementGrid and main.lua's
    -- own schematicElementPlacementExtraRows.
    _findSchematicCanvas().elementPlacementExtraRows = "schematicElementPlacementExtraRows"
    -- Fires once every row from that same grid has actually been written
    -- onto the brand new element/control — see schematicElementPlacementConfigured.
    _findSchematicCanvas().elementPlacementConfigured = "schematicElementPlacementConfigured"
    -- Read-only VOLTAGE/CURRENT rows (schematicElementSensedValues below)
    -- shown above an element's own custom properties in its PROPERTIES menu
    -- — previously VOLTAGE alone was appended to the edit-menu's own TITLE
    -- (canvas.elementMenuTitleSuffix) instead.
    _findSchematicCanvas().elementSensedValues = "schematicElementSensedValues"
    -- Extra EDITABLE rows shown ahead of an element/control's own custom
    -- properties in its PROPERTIES menu — main.lua uses this for a source's
    -- own TYPE/VOLTAGE/POWERED COLOR rows (see schematicElementPropertiesExtraRows).
    _findSchematicCanvas().elementPropertiesExtraRows = "schematicElementPropertiesExtraRows"
    -- Fires once per saved row from the hook above whose target isn't the
    -- generic "field" write the library already handles — see
    -- schematicElementPropertiesRowSaved.
    _findSchematicCanvas().elementPropertiesRowSaved = "schematicElementPropertiesRowSaved"
    -- Fires once every row from the PROPERTIES grid (TYPE/VOLTAGE/POWERED
    -- COLOR and any custom properties) has actually been written back onto
    -- the entity — see schematicElementPropertiesSaved.
    _findSchematicCanvas().elementPropertiesSaved = "schematicElementPropertiesSaved"
    -- On-canvas row-2 status text under an element's own label (see
    -- schematic_gdsGuiLib.lua's canvas.elementStatusText hook / _drawElement)
    -- — the element equivalent of a control's own position readout
    -- (OPEN/CLOSED, ON/OFF, ...). Reuses the same sensed-voltage reading
    -- schematicElementSensedValues already shows in the PROPERTIES menu, so
    -- a source element (BATTERY, GENERATOR, ...) with a known voltage shows
    -- e.g. "24V"; anything else (BUS, DIODE, no voltage taught yet, ...)
    -- shows no second row at all.
    _findSchematicCanvas().elementStatusText = "schematicElementStatusText"
    _findSchematicCanvas().elementCenterText = "schematicElementCenterText"
    _findSchematicCanvas().elementScreenText = "schematicElementScreenText"
    -- Starts empty: the canvas is only ever populated by an explicit NEW
    -- SYSTEM or OPEN action from the aircraft flow (see _openSystemIntoCanvas above).
    _schematicCanvasNormalLayout = { x = schCanvasXFrac, y = schCanvasYFrac, anchorPoint = "LT", wFrac = schCanvasWFrac, hFrac = schCanvasHFrac }
    -- Once zoomed in past 1x, the embedded box progressively grows from the
    -- screen-aspect-matched box above toward the full header-to-footer
    -- rectangle (full width, same height — height has ~0 slack to grow, see
    -- schCanvasHFrac's computation above). The growth is a smooth blend over
    -- the zoom range (see gdsGui_schematic_setZoomedLayout/_calculateGeometry
    -- in the library), not a snap, and element/control scaling is kept on a
    -- fixed basis independent of this box, so widening it never distorts
    -- their aspect ratio.
    _schematicCanvasZoomedLayout = { x = 0, y = schCanvasYFrac, anchorPoint = "LT", wFrac = 1.0, hFrac = schCanvasHFrac }
    gdsGui_schematic_setZoomedLayout("mainCanvas",
        _schematicCanvasZoomedLayout.x, _schematicCanvasZoomedLayout.y, _schematicCanvasZoomedLayout.anchorPoint,
        _schematicCanvasZoomedLayout.wFrac, _schematicCanvasZoomedLayout.hFrac)

    -- FULL-SCREEN DOCK TOGGLE — collapses/expands RETURN and GEAR below it
    -- into a single floating column at this page's own top-right corner,
    -- same disclosure-arrow convention and vertical stacking as
    -- schematicDockToggle on SystemSchematic (see
    -- schematicFullScreenDockTogglePressed). Never deactivated — this page
    -- is only ever reached from control mode (see schematicFullScreenToggle's
    -- own comment), so there's no mode to gate it on.
    gdsGui_button_create("schematicFullScreenDockToggle", "SchematicFullScreen", "toggle",
        "Sprites/button_schematicDockToggle_pressed.png",
        "Sprites/button_schematicDockToggle_released.png",
        "Sprites/button_schematicDockToggle_deactivated.png",
        0.95, 0.04, "RT", 36, 36,
        "schematicFullScreenDockTogglePressed",
        _schematicFullScreenDockOpen and globApp.BUTTON_STATES.PRESSED or globApp.BUTTON_STATES.RELEASED, true, nil
    )
    -- FULL-SCREEN RETURN BUTTON — docked directly below the dock toggle,
    -- same column. Tapping it hands mainCanvas back to its normal embedded
    -- layout on SystemSchematic (see schematicFullScreenReturnPressed).
    gdsGui_button_create("schematicFullScreenReturnBtn", "SchematicFullScreen", "pushonoff",
        "Sprites/button_smallerScreen_pressed.png",
        "Sprites/button_smallerScreen_released.png",
        "Sprites/button_smallerScreen_deactivated.png",
        0.95, 0.04 + (36 + 10) / globApp.safeScreenArea.h, "RT", 36, 36,
        "schematicFullScreenReturnPressed", globApp.BUTTON_STATES.RELEASED, true, nil
    )
    -- GEAR — docked directly below RETURN, same column. This page is only
    -- ever reached from control mode (FULL SCREEN is disabled while
    -- designing — see schematicFullScreenToggle's own comment), so unlike
    -- schematicGearBtn/schematicGearCtlBtn above, this copy's own state is
    -- never deactivated by mode; it just mirrors the aircraft's global gear
    -- position same as the other two (see _relays.refreshGearButtons). Its
    -- visibility follows the dock toggle like RETURN's does, same as every
    -- other dock tool elsewhere on this page.
    gdsGui_button_create("schematicGearFullScreenBtn", "SchematicFullScreen", "toggle",
        "Sprites/button_schematicGear_pressed.png",
        "Sprites/button_schematicGear_released.png",
        "Sprites/button_schematicGear_deactivated.png",
        0.95, 0.04 + 2 * (36 + 10) / globApp.safeScreenArea.h, "RT", 36, 36,
        "schematicGearBtnPressed", globApp.BUTTON_STATES.RELEASED, true, nil
    )
    -- The dock starts in whatever state _schematicFullScreenDockOpen already
    -- was (true the first time love.load() runs this; otherwise whatever the
    -- user last left it, since reopening SystemSchematic re-runs this setup
    -- every time — see createSchematicObjects' own call site) — this just
    -- applies that state to RETURN/GEAR's visibility, same as
    -- schematicFullScreenDockTogglePressed does when actually tapped.
    schematicFullScreenDockTogglePressed(
        _schematicFullScreenDockOpen and globApp.BUTTON_STATES.PRESSED or globApp.BUTTON_STATES.RELEASED)

    ---------------------------------------------------------------------------
    -- SCHEMATIC HOME PAGE (premium feature) — NEW AIRCRAFT / MY AIRCRAFT, the
    -- landing point for the schematic dock icon once unlocked. Both buttons'
    -- sprites are native 400x200 (2:1) art; height is derived from width so
    -- the sprite is scaled uniformly instead of stretched to a mismatched box.
    -- Reused as-is (same sizing) for AIRCRAFT HOME's NEW SYSTEM / MY SYSTEMS
    -- pair below — same generic NEW/LOAD sprites, one level deeper.
    ---------------------------------------------------------------------------
    local schHomeBtnW = math.floor(_w(220) / 3)
    local schHomeBtnH = math.floor(schHomeBtnW / 2)
    gdsGui_button_create("schematicHomeNew", "SchematicHome", "pushonoff",
        "Sprites/button_schematicHomeNew_pressed.png", "Sprites/button_schematicHomeNew_released.png",
        "Sprites/button_schematicHomeNew_deactivated.png",
        0.5, 0.30, "CC", schHomeBtnW, schHomeBtnH,
        "schematicHomeNewPressed", globApp.BUTTON_STATES.RELEASED, true, nil
    )
    -- Single consolidated entry point for every saved aircraft: opening it,
    -- renaming it, and deleting it are all offered from the per-aircraft
    -- action menu on AircraftGallery (see schematicAircraftActionChosen).
    -- Disabled until at least one aircraft exists.
    gdsGui_button_create("schematicHomeMyAircraft", "SchematicHome", "pushonoff",
        "Sprites/button_schematicHomeLoad_pressed.png", "Sprites/button_schematicHomeLoad_released.png",
        "Sprites/button_schematicHomeLoad_deactivated.png",
        0.5, 0.50, "CC", schHomeBtnW, schHomeBtnH,
        "schematicHomeMyAircraftPressed",
        (#schematicStore.aircraft > 0) and globApp.BUTTON_STATES.RELEASED or globApp.BUTTON_STATES.DEACTIVATED,
        true, nil
    )
    -- IMPORT — brings in an aircraft exported from another device (or
    -- another copy of this one). Always available, unlike MY AIRCRAFT above
    -- (importing is how a first aircraft can show up at all). Third tile in
    -- the same 400x200 NEW/MY AIRCRAFT family (button_schematicHomeImport_*),
    -- generated to match their black/yellow-border/bold-text style.
    gdsGui_button_create("schematicHomeImport", "SchematicHome", "pushonoff",
        "Sprites/button_schematicHomeImport_pressed.png", "Sprites/button_schematicHomeImport_released.png",
        "Sprites/button_schematicHomeImport_deactivated.png",
        0.5, 0.70, "CC", schHomeBtnW, schHomeBtnH,
        "schematicHomeImportPressed", globApp.BUTTON_STATES.RELEASED, true, nil
    )

    ---------------------------------------------------------------------------
    -- SCHEMATIC MANAGE GALLERY PAGE — scrollable grid of mini live-rendered
    -- diagram previews, one per system on the current aircraft; handles
    -- opening AND editing.
    ---------------------------------------------------------------------------
    local schGalleryYFrac = pageHdrH / globApp.safeScreenArea.h
    local schGalleryHFrac = 1 - schGalleryYFrac - (pageFootH / globApp.safeScreenArea.h)
    gdsGui_schematicGallery_create("manageGallery", "SchematicManageGallery", 0, schGalleryYFrac, "LT",
        1.0, schGalleryHFrac, 2, "NO SYSTEMS YET")
    gdsGui_schematicGallery_setOnSelect("manageGallery", "schematicSystemGallerySelected")
    gdsGui_schematicGallery_setOnReorder("manageGallery", "schematicSystemGalleryReordered")

    ---------------------------------------------------------------------------
    -- AIRCRAFT GALLERY PAGE — scrollable grid of tiles, one per saved
    -- aircraft; handles opening AND editing. Reuses the same generic gallery
    -- widget as SCHEMATIC MANAGE GALLERY above, but an aircraft record has no
    -- .elements/.wires of its own (only its systems do), so each tile's
    -- mini-diagram preview area renders blank — just the name label shows.
    -- A thin strip is carved off its top (unlike manageGallery, which has no
    -- badges and so no legend) for drawAircraftGalleryLegend()'s key to the
    -- per-tile compatBadge dot drawn in that corner (see _aircraftCompatStatus).
    ---------------------------------------------------------------------------
    _aircraftGalleryLegendH = 22
    local aircraftGalleryYFrac = schGalleryYFrac + _aircraftGalleryLegendH / globApp.safeScreenArea.h
    local aircraftGalleryHFrac = schGalleryHFrac - _aircraftGalleryLegendH / globApp.safeScreenArea.h
    gdsGui_schematicGallery_create("aircraftGallery", "AircraftGallery", 0, aircraftGalleryYFrac, "LT",
        1.0, aircraftGalleryHFrac, 2, "NO AIRCRAFT YET")
    gdsGui_schematicGallery_setOnSelect("aircraftGallery", "schematicAircraftGallerySelected")

    ---------------------------------------------------------------------------
    -- SCHEMATIC PAYWALL PAGE (premium-feature gate)
    ---------------------------------------------------------------------------
    createSchematicPaywallObjects()

    ---------------------------------------------------------------------------
    -- TERMS AND CONDITIONS PAGE
    ---------------------------------------------------------------------------
    createTermsAndConditionsObjects()

    ---------------------------------------------------------------------------
    -- FINALISE
    ---------------------------------------------------------------------------
    gdsGui_container_finalise("MainMenu")
    gdsGui_container_finalise("Learn")
    gdsGui_container_finalise("Settings")
    gdsGui_container_finalise("SystemSchematic")
    gdsGui_container_finalise("SchematicHome")
    gdsGui_container_finalise("SchematicManageGallery")
    gdsGui_container_finalise("AircraftGallery")
    gdsGui_container_finalise("SchematicPaywall")
    gdsGui_container_finalise("TermsAndConditions")

    _applyTheme(appSettings.darkMode)
    gdsGui_button_setState("displayDarkCheckbox",  appSettings.darkMode     and "pushed" or "released")
    gdsGui_button_setState("displayWhiteCheckbox", not appSettings.darkMode and "pushed" or "released")
    gdsGui_button_setState("soundOnCheckbox",      appSettings.soundEnabled     and "pushed" or "released")
    gdsGui_button_setState("soundOffCheckbox",     not appSettings.soundEnabled and "pushed" or "released")
    gdsGui_button_setState("hapticsOnCheckbox",    appSettings.hapticsEnabled     and "pushed" or "released")
    gdsGui_button_setState("hapticsOffCheckbox",   not appSettings.hapticsEnabled and "pushed" or "released")
    gdsGui_button_setState("fuelTypeAvfuelCheckbox",  appSettings.fuelType ~= "JETFUEL" and "pushed" or "released")
    gdsGui_button_setState("fuelTypeJetfuelCheckbox", appSettings.fuelType == "JETFUEL" and "pushed" or "released")
    gdsGui_button_setState("volumeUnitGallonsCheckbox", appSettings.volumeUnit ~= "LITER" and "pushed" or "released")
    gdsGui_button_setState("volumeUnitLitersCheckbox",  appSettings.volumeUnit == "LITER" and "pushed" or "released")
    _applyFontSize(appSettings.fontSize)

    -- mainCanvas starts empty; _openSystemIntoCanvas() sets its mode and the
    -- dock button states the moment a system is actually opened, so there is
    -- nothing to initialise here — UNLESS this boot is resuming straight back
    -- into whichever schematic-flow page the user was actually looking at
    -- when the app last quit or backgrounded (appSettings.schematicLastPage —
    -- see _saveSchematicResumeState). That decision (_performColdBootSchematicResume
    -- below) is deferred to love.update's very first tick rather than made
    -- right here: a cold launch via "Open In AeroRef"/share-sheet (SDL turns
    -- that into love.filedropped -- see its own comment above
    -- _importAircraftFile) only reaches this Lua code once the engine starts
    -- pumping events, which happens AFTER love.load() returns but BEFORE
    -- love.update's first call -- so deciding synchronously here would race
    -- the import and, since both ultimately land on a schematic-flow page,
    -- sometimes lose to it. _fileImportedThisBoot (set by _importAircraftFile)
    -- is how the deferred check tells the two apart.
    _coldBootResumePending = true

    -- Initialize starting time
    timer.t = 0

    -- Load alarm and UI feedback sounds
    beepSound        = love.audio.newSource("Sounds/DoubleChime_piano.wav", "static")
    singleChimeSound = love.audio.newSource("Sounds/SingleChime_piano.wav", "static")

    -- Load ack overlay images (drawn manually on top of all other objects)
    _ackReleasedImg = gdsGui_general_loadSmoothImage("Sprites/button_ack_released.png")
    _ackPushedImg   = gdsGui_general_loadSmoothImage("Sprites/button_ack_pressed.png")

    selectedAltitude = 0
    selectedTime = 0

end

-- The gravity/pump inputs model/fluid.lua needs to reason about a PIPE
-- system right now: which valves are conducting (read literally off their
-- position LABEL, "CLOSED"/"OFF" holding fluid back, whatever
-- _isActivePosition's electrical convention says for coloring elsewhere),
-- each tank/accumulator as a store, and each pump's PSI/on-off state.
-- Shared by _fluidTick (the live drain simulation, below) and
-- _solveCurrentSchematic (the static predicted-color pass, which also needs
-- to know which pipes gravity -- or a running pump -- can actually reach
-- right now before trusting the generic, gravity-blind electrical-style
-- solve()'s own reachability for a liquid wire's color; see that function's
-- own comment).
function _fluidFlowInputs(canvas, componentTypes)
    local conducting = {}
    for _, c in ipairs(canvas.controls) do
        local label = c.positions and c.positions[c.detentIndex + 1]
        if componentTypes[c.id] == "gate" and label ~= "CLOSED" and label ~= "OFF" then conducting[c.id] = true end
    end
    local stores = {}
    for _, e in ipairs(canvas.elements) do
        if _holdsFluid(canvas, e) then
            stores[e.id] = e
            -- Lets model/fluid.lua's own _storeHasRoom treat a tank that's
            -- leaking out an unconnected port as never truly sealed full --
            -- see that function's own comment. The model has no notion of
            -- "terminals" itself, so this is computed here, the one layer
            -- that actually has canvas.elements/wires to check it against.
            e.openPortLeaking = gdsGui_schematic_elementHasOpenPort(canvas.name, e.id)
        end
    end
    local offSources, pressures = {}, {}
    for _, c in ipairs(canvas.controls) do
        if componentTypes[c.id] == "source" then
            pressures[c.id] = c.voltage
            if not _isActivePosition(c) then offSources[c.id] = true end
        end
    end
    return conducting, stores, offSources, pressures
end

-- Runs the gravity drain and pumps (model/fluid.lua) on the open liquid system, a
-- few times a second, while it's being operated rather than edited.
function _fluidTick(dt)
    local canvas = _findSchematicCanvas()
    local pageName = gdsGui_page_currentName()
    if not canvas or canvas.connectorNoun ~= "PIPE" or canvas.mode ~= "control"
       or (pageName ~= "SystemSchematic" and pageName ~= "SchematicFullScreen") then
        return
    end
    _fluidTickElapsed = (_fluidTickElapsed or 0) + dt
    if _fluidTickElapsed < 0.25 then return end
    -- At most a second's worth at once, so a suspended app doesn't lose fuel for the time it was away.
    local elapsed = math.min(_fluidTickElapsed, 1)
    _fluidTickElapsed = 0

    local componentTypes = _buildComponentTypeMap(canvas)
    local positions = _nodePositionsForGraph(canvas)
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, positions)
    local conducting, stores, offSources, pressures = _fluidFlowInputs(canvas, componentTypes)
    local pipeUnits = {}
    for _, w in ipairs(canvas.wires) do
        local a, b = positions[w.fromElementId], positions[w.toElementId]
        -- Pipes run square, so its length is the two sides; 2 world units a grid unit.
        if a and b then pipeUnits[w.id] = (math.abs(a.x - b.x) * canvas.contentW + math.abs(a.y - b.y) * canvas.contentH) / 2 end
    end
    local before = _currentSourceStates(canvas, componentTypes)
    _relief.sealShut(canvas.elements, graph)
    local flow = ModelFluid.computeFlow(graph, canvas.wires, conducting, offSources, pressures, stores)
    local changed, stillFeeding = ModelFluid.step(flow, stores, pipeUnits, elapsed)
    canvas._fluidStillFeeding = stillFeeding
    canvas.emptyPipeColor = _currentMedium().style.unpowered
    if changed then _requestSchematicSave() end
    for id, on in pairs(_currentSourceStates(canvas, componentTypes)) do
        if on ~= before[id] then
            _applySolvedColorsToCurrentCombination()
            break
        end
    end
end

-- Empties the open system's venting fire bottles, while it's being operated
-- rather than edited.
function _fireBottle.tick(dt)
    local canvas = _findSchematicCanvas()
    local pageName = gdsGui_page_currentName()
    if not canvas or not canvas._ventingBottles or canvas.mode ~= "control"
       or (pageName ~= "SystemSchematic" and pageName ~= "SchematicFullScreen") then
        return
    end
    local changed, emptied = _fireBottle.discharge(canvas.elements, canvas._ventingBottles, math.min(dt, 0.25))
    if not changed then return end
    if emptied then _applySolvedColorsToCurrentCombination() end
    if canvas.menu and _fireBottle.refreshRows then _fireBottle.refreshRows() end
    _requestSchematicSave()
end

-- Runs the open system's cabin while it's being operated rather than edited.
function _cabin.tick(dt)
    local canvas = _findSchematicCanvas()
    local pageName = gdsGui_page_currentName()
    if not canvas or (pageName ~= "SystemSchematic" and pageName ~= "SchematicFullScreen") then return end
    local shouldSave, hasMoved = _cabin.step(canvas, math.min(dt, 0.25))
    if hasMoved then _applySolvedColorsToCurrentCombination() end
    if canvas.menu and _cabin.refreshRows then _cabin.refreshRows() end
    if shouldSave or hasMoved then _requestSchematicSave() end
end

-- A controller's control-mode pop-up: at AUTO what to hold and how fast to get
-- there, at MANUAL how open the outflow valves are; then
-- what the cabin is doing now, and a button that dumps it, or stops. That one
-- leaves the sheet open, to watch it happen.
function _cabin.controlRows(canvas, entity)
    local altRow = { key = "elementControlSetAlt", label = "SET CABIN ALT", target = "derived", numeric = true,
        value = string.format("%.0f", _cabin.setAlt(entity)),
        slider = { min = 0, max = _cabin.maxAlt(entity), unit = "FT", format = "%.0f" } }
    local rateRow = { key = "elementControlSetRate", label = "RATE", target = "derived", numeric = true,
        value = string.format("%.0f", _cabin.setRate(entity)),
        slider = { min = _cabin.MIN_RATE, max = _cabin.maxRate(entity), unit = "FPM", format = "%.0f" } }
    local valveRow = { key = "elementControlValve", label = "VALVE OPEN", target = "derived", numeric = true,
        value = "0", slider = { min = 0, max = 100, unit = "%", format = "%.0f" } }
    local cabinRow = { key = "elementControlCabin", label = "CABIN NOW", target = "derived", value = "" }
    local statusRow = { key = "elementControlStatus", label = "STATUS", target = "derived", value = "" }
    local dumpRow = { key = "elementControlDump", choices = { "" } }
    local function show()
        dumpRow.choices[1] = entity.cabinDump and "STOP DUMP" or "CABIN DUMP"
        dumpRow.isDestructive = not entity.cabinDump
        valveRow.value = string.format("%.0f", _cabin.valvePercent(canvas) or 0)
        cabinRow.value = string.format("%.0f FT", _cabin.alt(entity))
        statusRow.value = _cabin.statusText(canvas, entity)
    end
    _cabin.refreshRows = show
    local function setFrom(row, field)
        row.onChange = function()
            local value = math.floor((tonumber(row.value) or 0) / _cabin.STEP + 0.5) * _cabin.STEP
            entity[field] = math.max(row.slider.min, math.min(row.slider.max, value))
            row.value = string.format("%.0f", entity[field])
            _refreshPressurizationFlowPace()
            show()
            _requestSchematicSave()
        end
    end
    setFrom(altRow, "cabinSetAlt")
    setFrom(rateRow, "cabinSetRate")
    valveRow.onChange = function()
        local percent = math.floor((tonumber(valveRow.value) or 0) / _cabin.VALVE_STEP + 0.5) * _cabin.VALVE_STEP
        local hasMoved = false
        for _, c in ipairs(entity.cabinDump and {} or canvas.controls) do -- a dump holds them open
            if _cabin.isValve(c) and _cabin.setOpenPercent(c, percent) then hasMoved = true end
        end
        if hasMoved then _applySolvedColorsToCurrentCombination() end
        show()
        _requestSchematicSave()
    end
    dumpRow.onChange = function()
        entity.cabinDump = not entity.cabinDump or nil
        show()
        _requestSchematicSave()
        return false
    end
    show()
    if _cabin.isAuto(canvas) then return { altRow, rateRow, cabinRow, statusRow, dumpRow } end
    if not _cabin.valvePercent(canvas) then return { cabinRow, statusRow, dumpRow } end
    return { valveRow, cabinRow, statusRow, dumpRow }
end

-- A bottle's control-mode pop-up: its charge, and a button to fill it again,
-- which does nothing while the agent would only run straight back out.
function _fireBottle.controlRows(canvas, entity)
    local chargeRow = { key = "elementControlCharge", label = "CHARGE", target = "derived", value = "" }
    local function show(note)
        chargeRow.value = note or string.format("%.0f%%  %s%s", entity.fillPercent or 100,
            tostring(_fireBottle.psi(entity) or 0), _currentMedium().magnitudeUnit or "PSI")
    end
    _fireBottle.refreshRows = show
    local rechargeRow = { key = "elementControlRecharge", choices = { "RECHARGE" } }
    rechargeRow.onChange = function()
        local before = entity.fillPercent
        entity.fillPercent = 100
        _applySolvedColorsToCurrentCombination() -- also finds whether it has a way out
        local isVenting = canvas._ventingBottles and canvas._ventingBottles[entity.id]
        if isVenting then
            entity.fillPercent = before
            _applySolvedColorsToCurrentCombination()
        end
        show(isVenting and (isVenting == "disc" and "REPLACE DISC" or "RE-ARM FIRST") or nil)
        _requestSchematicSave()
        return not isVenting
    end
    show()
    return { chargeRow, rechargeRow }
end

-- A thermal disc's control-mode pop-up: its state, and one button that blows it
-- while it's in place (only if there's pressure behind it) or replaces it once
-- the agent is gone.
function _thermalDisc.controlRows(entity)
    local discRow = { key = "elementControlDisc", label = "DISC", target = "derived", value = "" }
    local button = { key = "elementControlDiscButton", choices = { "" } }
    local function show(note)
        discRow.value = note or (not entity.discBlown and "IN PLACE")
            or (entity.spritePath == _thermalDisc.VENTING_BODY and "VENTING") or "BLOWN"
        button.choices[1] = entity.discBlown and "REPLACE DISC" or "OVERHEAT"
        button.isDestructive = not entity.discBlown
    end
    _fireBottle.refreshRows = show
    button.onChange = function()
        if entity.spritePath == _thermalDisc.VENTING_BODY then return false end
        if not entity.discBlown and entity.fluidHidden then
            show("NO PRESSURE")
            return false
        end
        entity.discBlown = not entity.discBlown or nil
        _applySolvedColorsToCurrentCombination()
        show()
        _requestSchematicSave()
    end
    show()
    return { discRow, button }
end

-- A fire detector's control-mode pop-up: what it senses, and one button that
-- starts or clears a fire in its zone.
function _fireDetector.controlRows(entity)
    local stateRow = { key = "elementControlDetector", label = "SENSING", target = "derived", value = "" }
    local button = { key = "elementControlDetectorButton", choices = { "" } }
    local function show()
        local isFire = entity.spritePath == _fireDetector.FIRE_BODY
        stateRow.value = isFire and "FIRE" or "NORMAL"
        button.choices[1] = isFire and "CLEAR" or "FIRE"
        button.isDestructive = not isFire
    end
    button.onChange = function()
        entity.spritePath = entity.spritePath == _fireDetector.FIRE_BODY and _fireDetector.BODY or _fireDetector.FIRE_BODY
        local canvas = _findSchematicCanvas()
        if canvas then _fireLight.update(canvas) end
        show()
        _requestSchematicSave()
    end
    show()
    return { stateRow, button }
end

function love.update(dt)
    -- IMPORT's native document picker (schematicHomeImportPressed) is
    -- asynchronous -- the user picks a file on their own schedule, in a
    -- native sheet this Lua code has no visibility into while it's open.
    -- Polling here is how the eventual result reaches the aircraft list;
    -- pickFileResult() itself clears back to empty once consumed, so this
    -- only ever fires once per completed pick. Absent entirely off iOS,
    -- same guard as every other love.system.* custom binding.
    if love.system.pickFileResult then
        local path = love.system.pickFileResult()
        if path and path ~= "" then
            _importAircraftFile(_AIRCRAFT_IMPORT_PENDING_FILE)
        end
    end

    -- iOS's "Open In AeroRef"/share-sheet route -- SDL's own scene delegate
    -- never turns that hand-off into love.filedropped on iOS (confirmed
    -- on-device), so this native capture (see ios.mm) covers it
    -- independently, same polling contract as pickFileResult just above.
    -- Absent entirely off iOS, same guard.
    if love.system.openedFileResult then
        local path = love.system.openedFileResult()
        if path and path ~= "" then
            _importAircraftFile(_AIRCRAFT_OPENED_FILE_PENDING)
        end
    end

    -- Drains the native IAP result queues (see _pollIAPEvents' own
    -- comment, below SCHEMATIC PAYWALL CALLBACKS). Absent entirely off
    -- iOS, same guard as every other love.system.* custom binding above.
    if love.system.iapPollTransaction then
        _pollIAPEvents()
    end

    -- Consumed exactly once, on the very first tick -- see
    -- _coldBootResumePending/_fileImportedThisBoot's own comments. Placed
    -- AFTER both native-import polls above (and after the engine's own
    -- event pump already ran this frame, which is how love.update gets
    -- called at all) so a same-boot import via EITHER route -- the event-
    -- pump-dispatched love.filedropped, or one of the two polls just above
    -- -- is reliably reflected in _fileImportedThisBoot before this runs.
    if _coldBootResumePending then
        _coldBootResumePending = false
        if not _fileImportedThisBoot then
            _performColdBootSchematicResume()
        end
    end
    _fluidTick(dt)
    _fireBottle.tick(dt)
    _cabin.tick(dt)
    local schematicCanvas = _findSchematicCanvas()
    if schematicCanvas then _fireLight.update(schematicCanvas) end
    -- Catches up any schematic save _requestSchematicSave() deferred (see its
    -- own comment) once the throttle window elapses, even if no further edit
    -- comes along to trigger the write itself.
    if _schematicDirty and love.timer.getTime() - _schematicLastSaveTime >= _SCHEMATIC_SAVE_THROTTLE_SECONDS then
        _saveCurrentSystem()
    end

    -- Update UTC clock header label only when the minute changes. os.date
    -- itself (a string-format parse + table allocation) is throttled to
    -- roughly once a second rather than called on every single frame --
    -- the label only ever needs minute resolution, so checking far more
    -- often than that just burns cycles for the same result.
    _utcCheckElapsed = (_utcCheckElapsed or 1) + dt
    if _utcCheckElapsed >= 1 then
        _utcCheckElapsed = 0
        utc = os.date("!*t")
        if utc.min ~= lastUtcMin then
            lastUtcMin = utc.min
            gdsGui_outputTxtBox_setText("mainMenu_utcHeader",
                string.format("%02d%02d UTC", utc.hour, utc.min))
        end
    end

    if timer.t ~= _prevTimerT or timer.mode ~= _prevTimerMode then
        gdsGui_outputTxtBox_setText("timerTopRight", timer.mode .. "\nTIMER:\nM " .. format_time(timer.t) .. " S")
        _prevTimerT, _prevTimerMode = timer.t, timer.mode
    end

    local altChanged    = selectedAltitude ~= _prevAltitude
    local timeChanged   = selectedTime     ~= _prevTime
    local degreeChanged = selectedDegree   ~= _prevDegree

    if altChanged then
        gdsGui_outputTxtBox_setText("selectedAltitudeBox", "SLCTD ALT:\n" .. selectedAltitude .. " FT")
    end

    if timeChanged then
        gdsGui_outputTxtBox_setText("selectedTimeBox", "SLCTD TIME\n" .. selectedTime .. " min")
    end

    if degreeChanged then
        gdsGui_outputTxtBox_setText("selectedDegreeBox", "SLCTD DEG:\n" .. string.format("%.2f", selectedDegree) .. "°")
    end

    if altChanged or timeChanged then
        gdsGui_outputTxtBox_setText("requiredFPM", _formatRequiredFPM(selectedAltitude, selectedTime))
    end

    if altChanged or degreeChanged then
        local requiredDistance = 0
        if selectedDegree > 0 and selectedAltitude > 0 then
            requiredDistance = math.floor(selectedAltitude / (math.tan(math.rad(selectedDegree)) * 6076.115) + 0.5)
        end
        gdsGui_outputTxtBox_setText("requiredDistance", "REQ DIST:\n" .. requiredDistance .. " nm")
    end

    _prevAltitude, _prevTime, _prevDegree = selectedAltitude, selectedTime, selectedDegree

    if selectedWindDirection ~= _prevWindDir or selectedWindSpeed ~= _prevWindSpeed or
       selectedWindGust ~= _prevWindGust or selectedKnobPos ~= _prevKnobPos then
        local rwyDeg = selectedKnobPos * 10
        local susXW, susSide, susHT, susLabel = calcWindComponents(selectedWindDirection, selectedWindSpeed, rwyDeg)
        local crosswindText
        if selectedWindGust > selectedWindSpeed then
            local gstXW, gstSide, gstHT, gstLabel = calcWindComponents(selectedWindDirection, selectedWindGust, rwyDeg)
            crosswindText = string.format(
                "WIND: %03d%02dG%02dKT\nRWY: %02d\nSUS XW:%d%s %s:%d\nGST XW:%d%s %s:%d\nGust Factor: %d",
                selectedWindDirection, selectedWindSpeed, selectedWindGust,
                selectedKnobPos,
                susXW, susSide, susLabel, susHT,
                gstXW, gstSide, gstLabel, gstHT,
                selectedWindGust - selectedWindSpeed)
        else
            crosswindText = string.format(
                "WIND: %03d%02dKT\nRWY: %02d\nSUS XW:%d%s %s:%d",
                selectedWindDirection, selectedWindSpeed,
                selectedKnobPos,
                susXW, susSide, susLabel, susHT)
        end
        gdsGui_outputTxtBox_setText("crosswindData", crosswindText)
        _prevWindDir, _prevWindSpeed, _prevWindGust, _prevKnobPos =
            selectedWindDirection, selectedWindSpeed, selectedWindGust, selectedKnobPos
    end

    if dutyMaxHours ~= _prevDutyMaxHours or dutyStartMins ~= _prevDutyStartMins or lastFlightHours ~= _prevLastFlightHours then
        local dutyHrsLabel = dutyMaxHours == 1 and "1 HR" or (dutyMaxHours .. " HRS")
        gdsGui_outputTxtBox_setText("dutyMaxHoursBox", "MAX DUTY: " .. dutyHrsLabel)
        gdsGui_outputTxtBox_setText("dutyStartBox",
            string.format("DUTY START: %02d:%02dZ", math.floor(dutyStartMins / 60), dutyStartMins % 60))
        gdsGui_outputTxtBox_setText("lastFlightBox", string.format("LAST FLT BLOCK TIME: %.1f HRS", lastFlightHours))
        local dutyEndTotalMins = dutyStartMins + dutyMaxHours * 60
        local dutyOutH = math.floor(dutyEndTotalMins / 60) % 24
        local dutyOutM = dutyEndTotalMins % 60
        gdsGui_outputTxtBox_setText("dutyOutBox", string.format("DUTY OUT\n%02d:%02dZ", dutyOutH, dutyOutM))
        local fltTotalMins = math.floor(lastFlightHours * 60 + 0.5)
        local departMins   = (dutyEndTotalMins - fltTotalMins) % (24 * 60)
        gdsGui_outputTxtBox_setText("departByBox",
            string.format("DEPART BY\n%02d:%02dZ", math.floor(departMins / 60), departMins % 60))
        _prevDutyMaxHours    = dutyMaxHours
        _prevDutyStartMins   = dutyStartMins
        _prevLastFlightHours = lastFlightHours
    end

    -- Schematic zoom readout (normal-mode header pair + full-screen corner
    -- label, drawn separately below) — zoom changes continuously via
    -- pinch/wheel/drag, not through a discrete callback, so this is polled
    -- here like the other live readouts above rather than pushed from the
    -- gesture handlers themselves.
    local schematicZoom = gdsGui_schematic_getZoom("mainCanvas")
    if schematicZoom then
        local zoomText = string.format("%.1fx", schematicZoom)
        -- Also re-fits on every resize, not just a text change — see
        -- schematicSnapshotLabel's own resize-refit comment further down,
        -- same reasoning applies to every one of these three readouts.
        if zoomText ~= _prevSchematicZoomText or globApp.resizeDetected then
            _prevSchematicZoomText = zoomText
            gdsGui_outputTxtBox_setText("schematicZoomLabel", zoomText)
        end
    end

    -- Schematic combination readout ([current/total] + snapshot checkmark,
    -- PREV/NEXT button activation) — polled for the same reason the zoom
    -- readout above is: the combination a control-mode tap/cycle lands on
    -- changes outside of any callback this app layer owns, so there's no
    -- single discrete event to push from. gdsGui_schematic_isMenuOpen also
    -- guards against polling mid-placement, where canvas.controls can be in
    -- a transient state.
    -- A dock tool that ended some way other than its own button being
    -- toggled off (ADD's flow finishing, a mode switch, a system reload)
    -- puts the dock back — see _enterSchematicTool. Outside the menu-open
    -- guard below, since an open ADD menu is exactly what keeps that tool alive.
    if _activeSchematicTool and not _schematicToolStillActive(_activeSchematicTool) then
        _exitSchematicTool()
    end

    local schematicCanvas = _findSchematicCanvas()
    -- A bus tie's logic is mandatory: once nothing else is on screen, open
    -- its SET LOGIC grid if any combination is still unset.
    if _relays.checkLogic and schematicCanvas and not gdsGui_schematic_isMenuOpen("mainCanvas")
       and not gdsGui_textPrompt_isOpen() then
        _relays.checkLogic = false
        local relay = _relays.relayMissingLogic(schematicCanvas)
        if relay then _relays.openLogicGrid(schematicCanvas, relay) end
    end
    -- PREV/NEXT step the hidden GEAR control too; the global gear follows it.
    local gearControl = schematicCanvas and _relays.gearControl(schematicCanvas)
    if gearControl and (gearControl.detentIndex == 0) ~= appSettings.gearDown then
        appSettings.gearDown = (gearControl.detentIndex == 0)
        _saveAppSettings()
        _relays.refreshGearButtons()
    end
    if schematicCanvas and not gdsGui_schematic_isMenuOpen("mainCanvas") then
        if _schematicCombControlsChanged(schematicCanvas) then
            _schematicCombIndex = gdsGui_schematic_getCombinationIndex("mainCanvas")
            _schematicCombTotal = gdsGui_schematic_getCombinationTotal("mainCanvas")
            _schematicCombSig   = gdsGui_schematic_computeSignature("mainCanvas")
            -- A control tap in control mode (gdsGui_schematic_general's touch
            -- handler cycles detentIndex directly, with no app-layer callback
            -- of its own — catalog items don't set one) lands here same as
            -- add/remove/undo/reload: _schematicCombControlsChanged already
            -- catches every way a control's detentIndex can change, so this
            -- is the one place that covers all of them, not just PREV/NEXT.
            _applySolvedColorsToCurrentCombination()
        end
        local combIndex = _schematicCombIndex
        local combTotal = _schematicCombTotal
        -- Not gated behind _schematicCombControlsChanged above — a snapshot
        -- capture/delete changes canvas.snapshots without changing any
        -- control's id/detentIndex/numDetents, so this stays a fresh,
        -- cheap (O(1) hash lookup) check every frame off of _schematicCombSig.
        local hasSnap = gdsGui_schematic_hasSnapshot("mainCanvas", _schematicCombSig)
        -- "(PREDICTED)" (Phase 5) only ever applies when there's no exact
        -- authored snapshot for this combination at all — an authored
        -- snapshot always wins outright (resolveColor's tier 1/2), so
        -- checking isColorPredicted would be redundant/never true there.
        local isPredicted = not hasSnap and _currentCombinationHasPredictedColor("mainCanvas", _schematicCombSig)
        -- Bare "current/total" -- no brackets -- now that the "COMBO"
        -- caption above this value (schematicCombCaption) carries the label.
        local combText = string.format("%d/%d", combIndex, combTotal) .. (isPredicted and " (PREDICTED)" or "")
        -- Also re-fits on every resize, not just a text change — see
        -- schematicSnapshotLabel's own resize-refit comment further down,
        -- same reasoning applies to every one of these three readouts.
        if combText ~= _prevSchematicCombText or globApp.resizeDetected then
            _prevSchematicCombText = combText
            gdsGui_outputTxtBox_setText("schematicCombLabel", combText)
        end
        if hasSnap ~= _prevSchematicCombHasSnapshot then
            _prevSchematicCombHasSnapshot = hasSnap
            gdsGui_outputTxtBox_setBgSprite("schematicCombCheckIcon",
                hasSnap and "Sprites/icon_schematicCombSnapshot_taken.png" or "Sprites/icon_schematicCombSnapshot_empty.png")
        end

        -- PREV/NEXT are design-mode-only chrome, so they're fully hidden in
        -- control mode (not just deactivated) rather than sitting around as
        -- grayed-out arrows with nothing to cycle in that mode.
        local isControlMode = gdsGui_schematic_getMode("mainCanvas") == "control"
        if isControlMode ~= _prevSchematicCombHidden then
            _prevSchematicCombHidden = isControlMode
            gdsGui_button_setHidden("schematicCombPrevBtn", isControlMode)
            gdsGui_button_setHidden("schematicCombNextBtn", isControlMode)
        end

        -- schematicPaintBtn is a sticky "toggle" button that already shows
        -- PRESSED the instant the user taps it on (schematicPaintBtnPressed
        -- arms it directly) — this poll only needs to catch the OTHER ways
        -- paint mode can turn off without a button press (a mode switch or
        -- project reload resets canvas.paintMode from inside the library),
        -- which would otherwise leave the button stuck showing PRESSED after
        -- paintMode itself has already gone nil. Computed before canCycle
        -- below since PREV/NEXT are also deactivated while painting.
        local paintActive = gdsGui_schematic_isPaintModeActive("mainCanvas")
        if not paintActive and _prevSchematicPaintActive then
            gdsGui_button_setState("schematicPaintBtn", "released")
        end
        _prevSchematicPaintActive = paintActive

        -- Same stuck-toggle correction as schematicPaintBtn just above:
        -- schematicAnnunciatorBtn shows PRESSED the instant the user taps it
        -- (schematicAnnunciatorBtnPressed arms it directly), so this only
        -- needs to catch the panel closing some OTHER way — a mode switch,
        -- or armPaintMode/an ADD placement closing it via
        -- gdsGui_schematic_cancelPlacement (see gdsGui_schematic_setAnnunciatorPanelOpen).
        local annunciatorPanelOpen = gdsGui_schematic_isAnnunciatorPanelOpen("mainCanvas")
        if not annunciatorPanelOpen and _prevSchematicAnnunciatorPanelOpen then
            gdsGui_button_setState("schematicAnnunciatorBtn", "released")
        end
        _prevSchematicAnnunciatorPanelOpen = annunciatorPanelOpen

        -- schematicAddBtn (the "+" dock button) is likewise deactivated while
        -- the brush is armed — starting the ADD cascade mid-stroke would
        -- abandon the paint. Left alone in control mode, where the button is
        -- already hidden/deactivated by the mode-switch code (see
        -- _loadSchematicSystem and schematicModeTogglePressed).
        if not isControlMode then
            local addEnabled = not paintActive
            if addEnabled ~= _prevSchematicAddBtnEnabled then
                _prevSchematicAddBtnEnabled = addEnabled
                gdsGui_button_setState("schematicAddBtn", addEnabled and "released" or "deactivated")
            end
        end

        -- Only pushed on change (not every frame) so a mid-press PRESSED
        -- sprite isn't stomped back to RELEASED by this poll before the
        -- button library gets a chance to draw it. Also deactivated while
        -- the brush is armed — cycling combinations out from under an active
        -- paint would change which snapshot a paint applies to mid-stroke.
        local canCycle = combTotal > 1 and not isControlMode and not paintActive
        if canCycle ~= _prevSchematicCombCanCycle then
            _prevSchematicCombCanCycle = canCycle
            local state = canCycle and "released" or "deactivated"
            gdsGui_button_setState("schematicCombPrevBtn", state)
            gdsGui_button_setState("schematicCombNextBtn", state)
        end

        -- Also re-fits on every resize (not just a count change): a resize
        -- narrows/widens schematicSnapshotLabel's own frame (see
        -- outputTxtBox_gdsGuiLib.lua's _recalculate_textBox), but that pass
        -- only re-wraps at whatever font is CURRENTLY set — it never re-
        -- shrinks/re-grows it, so without this the label could still wrap
        -- after the window is resized smaller than whatever width it was
        -- last fit to.
        local snapCount = gdsGui_schematic_countSnapshots("mainCanvas")
        if snapCount ~= _prevSchematicSnapshotCount or globApp.resizeDetected then
            _prevSchematicSnapshotCount = snapCount
            _setSnapshotLabelText(snapCount)
        end
    end

    -- Unlock T&C agree toggle once user has scrolled to the bottom at least once.
    if not _tcScrolledToBottom and gdsGui_outputTxtBox_hasReachedBottom("tcText") then
        _tcScrolledToBottom = true
        gdsGui_button_setState("tcAgreementToggle", "released")
    end

    -- Update GUI
    gdsGui_update(dt)
    _syncAiPanelInputBlock()
    -- Dock wheel: re-clamps/repositions every tool against the live canvas
    -- height every frame (cheap — at most 6 buttons) so a resize or a mode
    -- switch self-corrects without its own call site, same convention as
    -- _syncAiPanelInputBlock just above. _syncSchematicDockScrollRect also
    -- keeps the drag-catching rect itself in sync.
    if gdsGui_page_currentName() == "SystemSchematic" then
        _schematicDockLayoutApply()
        _syncSchematicDockScrollRect()
    end

    -- Fires the one-time-per-APP_VERSION schematic data compatibility notice
    -- (built in love.load(), see _buildSchematicCompatNotice) the first
    -- moment the user actually lands on the schematic page, covering both
    -- ways they can get there (navGoToSystemSchematic and the cold-boot
    -- resume branch in love.load()) from one spot instead of duplicating the
    -- open-menu call at both call sites.
    if _pendingSchematicCompatNotice and gdsGui_page_currentName() == "SystemSchematic"
       and not gdsGui_schematic_isMenuOpen("mainCanvas") then
        gdsGui_schematic_openMenu("mainCanvas", _pendingSchematicCompatNotice, {"OK"},
            "schematicCompatNoticeDismissed", nil)
        _pendingSchematicCompatNotice = nil
    end

    if blink.active == false then
            gdsGui_button_setState( "acknowlegeAlarm", "deactivated" )
    end

    -- Skip if timer not running
    if timer.running then
        if timer.mode == "COUNT UP" then
                timer.t = timer.t + dt
        else -- COUNT DOWN
            timer.t = math.max(0, timer.t - dt)

            if timer.t <= 3 and timer.t > 0 and not blink.navSent
               and globApp.currentPageIndex ~= 2
               and gdsGui_page_currentName() ~= "MainMenu" then
                blink.navSent          = true
                blink.navigatingToMain = true
                _navSyncAll("MainMenu")
                gdsGui_page_switch("LoadingMainMenu", 3, 3, false)
            end

            if timer.t == 0 then
                timer.running = false
                blink.active  = true
                gdsGui_button_setState("acknowlegeAlarm", "released")
                alarmButtonsDeactivation()
                if gdsGui_page_currentName() ~= "MainMenu" and globApp.currentPageIndex ~= 2 then
                    blink.navigatingToMain = true
                    _navSyncAll("MainMenu")
                    gdsGui_page_switch("LoadingMainMenu", 3, 3, false)
                end
                for _, btn in ipairs(globApp.objects.buttons) do
                    if btn.name == "pauseRHTopTimer" and btn.state == globApp.BUTTON_STATES.PRESSED then
                        btn.state = globApp.BUTTON_STATES.RELEASED
                    end
                end
        end
        end
    end

    -- Handle blinking overlay with vibration and beep
    if blink.active then
        if gdsGui_page_currentName() == "MainMenu" then
            blink.navigatingToMain = false
            blink.timer = blink.timer + dt
            if blink.timer > 0.5 then
                blink.timer = 0
                blink.state = not blink.state
                if blink.state then
                    gdsGui_haptics_feedback("warning")
                    if beepSound and appSettings.soundEnabled then
                        love.audio.play(beepSound)
                    end
                end
            end
        elseif not blink.navigatingToMain then
            -- User navigated away from MainMenu while alarm was active — dismiss it
            acknowlegeAlarm()
        end
        -- if navigatingToMain is true and page is still loading, wait for arrival
    end

    --handles play button state during countdown based on timer
    if timer.t <= 0 then 
        for _, btn in ipairs(globApp.objects.buttons) do
            if btn.name == "modeSelectRHTopTimer" and btn.state == globApp.BUTTON_STATES.PRESSED then
                gdsGui_button_setState ( "pauseRHTopTimer", "deactivated")
            end
        end
    end
end

function love.draw()
    drawPages()
    gdsGui_draw()
    drawSchematicZoomFullScreenLabel()
    drawAlarmOverlay()
    drawAircraftGalleryLegend()
    gdsGui_page_drawUnsafeAreaOverlay()
    gdsGui_container_drawFixed(gdsGui_page_currentName())
    -- Drawn last so the schematic's modal menu (catalog/control/color-picker/
    -- conflict-confirm) renders above the floating chrome buttons.
    gdsGui_schematic_drawMenuOverlay(gdsGui_page_currentName())
    -- Same reasoning as the modal menu above, but paint mode's vertical
    -- palette isn't modal — canvas items underneath stay tappable while it's
    -- showing (see gdsGui_schematic_armPaintMode).
    gdsGui_schematic_drawPaintOverlay(gdsGui_page_currentName())
    -- Same reasoning as PAINT's palette above — a non-modal slide-out panel,
    -- not a dimmed modal like the menu overlay.
    gdsGui_schematic_drawAnnunciatorPanelOverlay(gdsGui_page_currentName())
    -- Same non-modal reasoning as the two immediately above — see
    -- drawSchematicAiPanel's own comment.
    drawSchematicAiPanel()
    gdsGui_schematicGallery_drawMenuOverlay(gdsGui_page_currentName())
    -- The text-entry prompt and the option-list menu are each a single global
    -- modal (not page-scoped), drawn above everything else when open. Only
    -- one of the two is ever open at a time.
    gdsGui_textPrompt_draw()
    gdsGui_choiceMenu_draw()
end

-- Design-mode edits (dragging/adding/deleting elements, wires, controls) only
-- get written into schematicStore/disk via _saveCurrentSystem(), which until
-- now only ran on explicit navigation away from the SystemSchematic page
-- (footer nav, back buttons, snapshot capture). Quitting or backgrounding the
-- app while still on that page skipped all of those call sites, so whatever
-- was drawn since the last navigation was silently lost. love.quit() covers
-- an explicit close; love.focus(false) also covers iOS/Android backgrounding,
-- where the OS can later kill the suspended app without ever calling love.quit.
-- Full-screen view (SchematicFullScreen, toggled via
-- schematicFullScreenTogglePressed) shows/edits the same live mainCanvas as
-- SystemSchematic, just reassigned to its own page — so it needs the same
-- save-on-quit/background coverage.
-- Every page that's part of the schematic flow, i.e. reachable from the
-- footer dock icon without leaving it. SchematicFullScreen maps back onto
-- "SystemSchematic" below — it's the same live canvas on its own page, not a
-- distinct place to resume into.
local _SCHEMATIC_FLOW_PAGES = {
    SystemSchematic        = true,
    SchematicFullScreen    = true,
    SchematicHome          = true,
    AircraftGallery        = true,
    SchematicManageGallery = true,
}

local function _isOnSchematicPage()
    return _SCHEMATIC_FLOW_PAGES[gdsGui_page_currentName()] == true
end

-- Called from both love.quit() and love.focus(false) below — same "the app
-- is about to stop running right now" moment either covers. Persists exactly
-- which schematic-flow page (if any) was on screen, alongside the content
-- save, so a later cold boot (see love.load()'s own resume check) knows
-- whether to land straight back on that same page or fall through to the
-- normal MainMenu start. schematicStore.currentAircraftId/currentSystemId
-- and appSettings.schematicEditMode already track WHICH aircraft/system/mode
-- to reopen — this is only the "which screen were they actually looking at"
-- bit on top of that.
local function _saveSchematicResumeState()
    local pageName = gdsGui_page_currentName()
    local onSchematic = _isOnSchematicPage()
    if pageName == "SystemSchematic" or pageName == "SchematicFullScreen" then
        _saveCurrentSystem()
        pageName = "SystemSchematic"
    end
    local newLastPage = onSchematic and pageName or false
    if appSettings.schematicLastPage ~= newLastPage then
        appSettings.schematicLastPage = newLastPage
        _saveAppSettings()
    end
end

function love.quit()
    _saveSchematicResumeState()
end

function love.focus(focused)
    if not focused then
        _saveSchematicResumeState()
    else
        -- The powered-glow effect's cached offscreen canvases/shader (see
        -- schematic_gdsGuiLib.lua's _glow module) can be left pointing at
        -- GPU resources an iOS suspend reclaimed while backgrounded —
        -- force a fresh rebuild now rather than risk reusing them broken.
        gdsGui_schematic_glowInvalidateResources()
    end
end

-- Drawn directly (not as an outputTxtBox widget) and called after gdsGui_draw()
-- in love.draw() above: gdsGui_draw()'s own outputTxtBox pass runs BEFORE its
-- schematic-canvas pass (see gdsGui_general_draw's fixed draw order), so a
-- widget would be painted over by the full-screen canvas. Drawing it here,
-- afterward, guarantees it's always on top.
function drawSchematicZoomFullScreenLabel()
    if gdsGui_page_currentName() ~= "SchematicFullScreen" then return end
    if not _prevSchematicZoomText then return end
    local sa = globApp.safeScreenArea
    local w, h = 70, 20
    local pos = gdsGui_general_relativePosition("RB", 0.98, 0.98, w, h, sa.x, sa.y, sa.w, sa.h)
    if not _schematicZoomFullScreenFont then
        _schematicZoomFullScreenFont = gdsGui_general_newFont(10)
    end
    love.graphics.setFont(_schematicZoomFullScreenFont)
    love.graphics.setColor(1, 1, 1, 0.3)
    love.graphics.printf(_prevSchematicZoomText, pos[1], pos[2], w, "right")
end

-------------------------------------------------------------------------------
-- PAGE DRAWING
-------------------------------------------------------------------------------
function drawPages()
    gdsGui_page_drawBackground()
    -- The embedded schematic canvas is narrower than the safe area (see
    -- love.load()'s schCanvasWFrac), so its left/right margins would
    -- otherwise show the general app background instead of reading as part
    -- of the canvas. Paint just those two side strips (130,130,130 — a
    -- lighter gray than the canvas's own fill, chosen to stand apart from it
    -- rather than blend in) rather than the whole page, so nothing else on
    -- this page's backdrop changes.
    if gdsGui_page_currentName() == "SystemSchematic" then
        local canvas = _findSchematicCanvas()
        if canvas then
            local sa = globApp.safeScreenArea
            love.graphics.setColor(130 / 255, 130 / 255, 130 / 255, 1)
            love.graphics.rectangle("fill", sa.x, canvas.y, canvas.x - sa.x, canvas.h)
            love.graphics.rectangle("fill", canvas.x + canvas.w, canvas.y, (sa.x + sa.w) - (canvas.x + canvas.w), canvas.h)
        end
    end
end

-- Key for the per-tile compatBadge dot drawn in each aircraft gallery tile's
-- top-right corner (see _aircraftCompatStatus/_aircraftGalleryItems and
-- gdsGui_schematicGallery_draw's own _galleryBadge.draw call) — drawn in the
-- thin strip love.load() carved off the top of the "aircraftGallery" widget
-- for exactly this (see _aircraftGalleryLegendH). Glyphs come straight from
-- the library (gdsGui_schematicGallery_drawBadgeIcon) so they always match
-- the real badges pixel-for-pixel; only the label text is this file's call.
function drawAircraftGalleryLegend()
    if gdsGui_page_currentName() ~= "AircraftGallery" then return end
    local gallery
    for _, g in ipairs(globApp.objects.schematicGalleries) do
        if g.name == "aircraftGallery" then gallery = g break end
    end
    if not gallery then return end

    local r = 6
    local y = gallery.y - _aircraftGalleryLegendH
    local font = globApp.appFont or love.graphics.getFont()
    love.graphics.setFont(font)
    local cy = y + _aircraftGalleryLegendH / 2
    local textY = cy - font:getHeight() / 2

    local entries = { { kind = "ok", label = "OK" }, { kind = "fixed", label = "AUTO-FIXED" },
        { kind = "issues", label = "NEEDS ATTENTION" } }
    local x = gallery.x + 10
    for _, entry in ipairs(entries) do
        gdsGui_schematicGallery_drawBadgeIcon(x + r, cy, r, entry.kind)
        love.graphics.setColor(1, 1, 1, 0.85)
        love.graphics.print(entry.label, x + r * 2 + 5, textY)
        x = x + r * 2 + 5 + font:getWidth(entry.label) + 16
    end
    love.graphics.setColor(1, 1, 1, 1)
end

function drawAlarmOverlay()
    if not blink.active then return end
    for _, cont in ipairs(globApp.objects.containers) do
        if cont.name == "timerPanel" then
            local hr = cont.headerRect

            -- Flash only the header strip
            if blink.state then
                love.graphics.setColor(1, 0, 0, 0.65)
                love.graphics.rectangle("fill", hr.x, hr.y, hr.width, hr.height)
            end

            -- Draw ack button image centered within the button's actual bounds
            for _, btn in ipairs(globApp.objects.buttons) do
                if btn.name == "acknowlegeAlarm" then
                    if btn.state ~= globApp.BUTTON_STATES.DEACTIVATED then
                        local img = (btn.state == globApp.BUTTON_STATES.PRESSED)
                                    and _ackPushedImg or _ackReleasedImg
                        local iw, ih = img:getDimensions()
                        love.graphics.setColor(1, 1, 1, 1)
                        love.graphics.draw(img, btn.myx, btn.myy,
                            0, btn.mywidth / iw, btn.myheight / ih)
                    end
                    break
                end
            end

            love.graphics.setColor(1, 1, 1, 1)
            return
        end
    end
end

-------------------------------------------------------------------------------
-- TIMER CONTROL FUNCTIONS
-------------------------------------------------------------------------------

function acknowlegeAlarm()
    if blink.active then
        blink.active          = false
        blink.state           = false
        blink.navigatingToMain = false
        if beepSound then
            love.audio.stop(beepSound)
        end
    end
    alarmAcklgBtnsActiation()
end


function alarmButtonsDeactivation ()

    gdsGui_button_setState( "modeSelectRHTopTimer", "deactivated" )
    gdsGui_button_setState( "incrsMinRHTopTimer", "deactivated" )
    gdsGui_button_setState( "dcrsMinRHTopTimer", "deactivated" )
    gdsGui_button_setState( "incrsSecRHTopTimer", "deactivated" )
    gdsGui_button_setState( "dcrsSecRHTopTimer", "deactivated" )
    gdsGui_button_setState( "pauseRHTopTimer", "deactivated" )
    gdsGui_button_setState( "resetRHTopTimer", "deactivated" )

end

function alarmAcklgBtnsActiation ()

    gdsGui_button_setState( "modeSelectRHTopTimer", "pushed" )
    gdsGui_button_setState( "incrsMinRHTopTimer", "released" )
    gdsGui_button_setState( "dcrsMinRHTopTimer", "released" )
    gdsGui_button_setState( "incrsSecRHTopTimer", "released" )
    gdsGui_button_setState( "dcrsSecRHTopTimer", "released" )
    gdsGui_button_setState( "pauseRHTopTimer", "released" )
    gdsGui_button_setState( "resetRHTopTimer", "released" )

end


function resetRHTopTimer()
    timer.running = false
    if timer.mode == "COUNT DOWN" then
        timer.t = lastSavedCountDownTime
        gdsGui_button_setState ("pauseRHTopTimer", "released")
    else
        timer.t = 0
    end
    blink.active          = false
    blink.navSent         = false
    blink.navigatingToMain = false
    for _, btn in ipairs(globApp.objects.buttons) do
        if btn.name == "pauseRHTopTimer" and btn.state == globApp.BUTTON_STATES.PRESSED then
            btn.state = globApp.BUTTON_STATES.RELEASED
        end
    end
end

function pauseRHTopTimer()
    timer.running = not timer.running
    if timer.running then blink.navSent = false end
end

function incrsMinRHTopTimer()
    -- clamped to 59:59 -- the display container is sized for "M 59:59 S"
    -- and silently overflows/clips past that (see format_time's own 3599s cap).
    timer.t = math.min(3599, timer.t + 60)
    saveCountdownTime()
    acknowlegeAlarm()
    _rearmPreAlarmNavIfAboveWindow()
end

function dcrsMinRHTopTimer()
    timer.t = math.max(0, timer.t - 60)
    saveCountdownTime()
end

function incrsSecRHTopTimer()
    timer.t = math.min(3599, timer.t + 1)
    saveCountdownTime()
    acknowlegeAlarm()
    _rearmPreAlarmNavIfAboveWindow()
end

-- blink.navSent is a one-shot "already auto-navigated to MainMenu for this
-- trip through the <=3s warning window" latch (see love.update's COUNT DOWN
-- branch). Bumping the timer back above that window with +1 min/+1 sec
-- must re-arm it, or a countdown that re-enters the window a second time
-- (e.g. nudged up mid-countdown) silently never gets the early warning nav
-- again -- only the final zero-alarm, unaffected by this flag, still fires.
function _rearmPreAlarmNavIfAboveWindow()
    if timer.t > 3 then
        blink.navSent = false
    end
end

function dcrsSecRHTopTimer()
    timer.t = math.max(0, timer.t - 1)
    saveCountdownTime()
end

function modeSelectRHTopTimer()
    timer.mode = (timer.mode == "COUNT UP") and "COUNT DOWN" or "COUNT UP"
    
    if timer.mode == "COUNT DOWN" then
        gdsGui_button_setState( "incrsMinRHTopTimer", "released" )
        gdsGui_button_setState( "dcrsMinRHTopTimer", "released" )
        gdsGui_button_setState( "incrsSecRHTopTimer", "released" )
        gdsGui_button_setState( "dcrsSecRHTopTimer", "released" )
        timer.t = lastSavedCountDownTime
    else
        timer.t = 0
        gdsGui_button_setState( "incrsMinRHTopTimer", "deactivated" )
        gdsGui_button_setState( "dcrsMinRHTopTimer", "deactivated" )
        gdsGui_button_setState( "incrsSecRHTopTimer", "deactivated" )
        gdsGui_button_setState( "dcrsSecRHTopTimer", "deactivated" )
        gdsGui_button_setState( "pauseRHTopTimer", "released")
    end

    -- for _, btn in ipairs(lib_buttons) do
    --     if btn.name == "pauseRHTopTimer" and btn.state == globApp.BUTTON_STATES.PRESSED then
    --         btn.state = 1
    --     end
    -- end

    timer.running = false
end

function saveCountdownTime()
    lastSavedCountDownTime = math.max(0, timer.t)
end

function roundSelectedAltitude (pos)
    selectedAltitude = math.max(0, math.floor(51 * (1 - pos) + 0.5)) * 1000
    return selectedAltitude
end


function roundSelectedTime (pos)
    selectedTime = math.max(0, math.floor(25 * (1 - pos) + 0.5))
    return selectedTime
end

function roundSelectedDegree (pos)
    selectedDegree = math.floor(32 * (1 - pos) + 0.5) * 0.25
    return selectedDegree
end

function calcWindComponents(windDir, windSpd, rwyHeading, devMode)
    local relAngle = math.rad(windDir - rwyHeading)
    local sinA = math.sin(relAngle)
    local cosA = math.cos(relAngle)
    local xw    = math.abs(math.floor(windSpd * sinA + 0.5))
    local ht    = math.floor(windSpd * cosA + 0.5)
    local side  = (sinA >= 0) and "R" or "L"
    local label = (ht >= 0) and "HW" or "TW"
    if devMode then return {xw, side, math.abs(ht), label} end
    return xw, side, math.abs(ht), label
end

function windSpeedChanged(pos)
    selectedWindSpeed = math.floor(45 * (1 - pos) + 0.5)
    return selectedWindSpeed
end

function windGustChanged(pos)
    local range = 60 - selectedWindSpeed
    selectedWindGust = selectedWindSpeed + math.floor(range * (1 - pos) + 0.5)
    return selectedWindGust
end

-- Inner knob callback: runway selector.
-- Detent 0 (12 o'clock) = RWY 36; detents 1-35 = RWY 01-35 clockwise.
function mainKnobChanged(pos)
    local index     = math.floor(pos * 36 + 0.5) % 36
    selectedKnobPos = (index == 0) and 36 or index
    return selectedKnobPos
end

-- Outer knob callback: wind direction.
-- Same detent layout as runway but values are runway × 10 (10°–360°).
-- Detent 0 (12 o'clock) = 360°; detents 1-35 = 10°, 20°, …, 350°.
function windKnobChanged(pos)
    local index           = math.floor(pos * 36 + 0.5) % 36
    local runway          = (index == 0) and 36 or index
    selectedWindDirection = runway * 10
    return selectedWindDirection
end

function dutyHoursChanged(pos)
    dutyMaxHours = 1 + math.floor(19 * pos + 0.5)
    return dutyMaxHours
end

function dutyStartChanged(pos)
    dutyStartMins = math.floor(287 * pos + 0.5) * 5   -- 00:00 (left) … 23:55 (right)
    return dutyStartMins
end

function lastFlightChanged(pos)
    lastFlightHours = math.floor(180 * pos + 0.5) * 0.1   -- 0.0 (left) … 18.0 (right)
    return lastFlightHours
end

-------------------------------------------------------------------------------
-- SETTINGS CALLBACKS
-------------------------------------------------------------------------------

-- DISPLAY / TIMER SOUND / HAPTICS checkboxes: same mutually-exclusive
-- checkbox-pair pattern as FUEL TYPE / UNITS below -- selecting one
-- explicitly releases its sibling here, since a stickyToggle button only
-- ever un-presses itself via an outside gdsGui_button_setState call.
function displayDarkSelected()
    appSettings.darkMode = true
    gdsGui_button_setState("displayWhiteCheckbox", "released")
    _applyTheme(appSettings.darkMode)
    _saveAppSettings()
end

function displayWhiteSelected()
    appSettings.darkMode = false
    gdsGui_button_setState("displayDarkCheckbox", "released")
    _applyTheme(appSettings.darkMode)
    _saveAppSettings()
end

function soundOnSelected()
    appSettings.soundEnabled = true
    gdsGui_button_setState("soundOffCheckbox", "released")
    if singleChimeSound then love.audio.play(singleChimeSound) end
    _saveAppSettings()
end

function soundOffSelected()
    appSettings.soundEnabled = false
    gdsGui_button_setState("soundOnCheckbox", "released")
    _saveAppSettings()
end

function hapticsOnSelected()
    appSettings.hapticsEnabled = true
    gdsGui_button_setState("hapticsOffCheckbox", "released")
    gdsGui_haptics_feedback("light")
    _saveAppSettings()
end

function hapticsOffSelected()
    appSettings.hapticsEnabled = false
    gdsGui_button_setState("hapticsOnCheckbox", "released")
    _saveAppSettings()
end

-- FUEL TYPE / UNITS checkboxes: each pair is mutually exclusive (radio-
-- button behavior built from two "stickyToggle" buttons) -- selecting one
-- explicitly releases its sibling here, since a stickyToggle button only
-- ever un-presses itself via an outside gdsGui_button_setState call.
function fuelTypeAvfuelSelected()
    appSettings.fuelType = "AVFUEL"
    gdsGui_button_setState("fuelTypeJetfuelCheckbox", "released")
    gdsGui_haptics_feedback("light")
    _saveAppSettings()
end

function fuelTypeJetfuelSelected()
    appSettings.fuelType = "JETFUEL"
    gdsGui_button_setState("fuelTypeAvfuelCheckbox", "released")
    gdsGui_haptics_feedback("light")
    _saveAppSettings()
end

function volumeUnitGallonsSelected()
    appSettings.volumeUnit = "GAL"
    gdsGui_button_setState("volumeUnitLitersCheckbox", "released")
    gdsGui_haptics_feedback("light")
    _saveAppSettings()
end

function volumeUnitLitersSelected()
    appSettings.volumeUnit = "LITER"
    gdsGui_button_setState("volumeUnitGallonsCheckbox", "released")
    gdsGui_haptics_feedback("light")
    _saveAppSettings()
end

function fontSizeChanged(pos)
    local fontSize = 12 + math.floor(4 * pos + 0.5)
    appSettings.fontSize = fontSize
    _applyFontSize(fontSize)
    _saveAppSettings()
    return fontSize
end

-------------------------------------------------------------------------------
-- SCHEMATIC PAYWALL PAGE (premium-feature gate)
-------------------------------------------------------------------------------

function createSchematicPaywallObjects()
    local thisPageName = "SchematicPaywall"
    local pageHdrH  = math.floor(globApp.safeScreenArea.h * 0.10)
    local pageFootH = pageHdrH
    local hdrCX     = math.floor(globApp.safeScreenArea.w * 0.5)
    local hdrCY     = math.floor(pageHdrH * 0.5)
    local footBtnW  = 120
    local footBtnH  = 48
    local footBtnY  = math.floor(pageFootH * 0.50)
    local btnX1     = math.floor(globApp.safeScreenArea.w * (1/3))
    local btnX2     = math.floor(globApp.safeScreenArea.w * (2/3))

    gdsGui_pageHeader_create("paywall_header", thisPageName, pageHdrH, {0.15, 0.15, 0.20, 1})
    gdsGui_outputTxtBox_create("paywall_pageTitle", thisPageName, nil,
        hdrCX, hdrCY, "CC",
        math.floor(globApp.safeScreenArea.w * 0.90), math.floor(pageHdrH * 0.5),
        {1, 1, 1, 1}, "PREMIUM FEATURE", 16, "paywall_header"
    )

    gdsGui_container_create("paywallPanel", thisPageName, "", 0, 0)
    -- Reserves the space _drawSchematicPaywallPreview below actually paints
    -- into (the §2 "hero preview" animation) -- _PAYWALL_PREVIEW_TOP/HEIGHT
    -- are the one shared source both this layout and that draw call read,
    -- so the body text can never drift out of sync with where the preview
    -- really sits.
    gdsGui_outputTxtBox_create("paywallBodyText", thisPageName, nil,
        hdrCX, _PAYWALL_PREVIEW_TOP + _PAYWALL_PREVIEW_HEIGHT + 16, "CT",
        math.floor(globApp.safeScreenArea.w * 0.85), 160,
        {1, 1, 1, 1},
        "SYSTEM SCHEMATIC is a premium feature.\n\nThis build lets you simulate the purchase to unlock it for testing — no real payment is processed.",
        14, "paywallPanel", "left"
    )

    -- BUY ALL SYSTEMS upsell -- an alternative to buying just the one
    -- systemType the paywall was opened for (the Simulate Purchase footer
    -- button below): unlocks every paid systemType at once, same "simulate,
    -- no real payment" testing backdoor, for whoever would rather buy
    -- everything up front at a discount than one system at a time. Sprite is
    -- native 2:1 art like SchematicHome's own NEW/MY AIRCRAFT/IMPORT tiles --
    -- height derived from width so it scales uniformly.
    local buyAllBtnW = math.floor(globApp.safeScreenArea.w * 0.6)
    local buyAllBtnH = math.floor(buyAllBtnW / 2)
    gdsGui_button_create("paywallBuyAllSystems", thisPageName, "pushonoff",
        "Sprites/button_paywallBuyAll_pressed.png", "Sprites/button_paywallBuyAll_released.png",
        "Sprites/button_paywallBuyAll_deactivated.png",
        hdrCX, _PAYWALL_PREVIEW_TOP + _PAYWALL_PREVIEW_HEIGHT + 16 + 160 + 16, "CT",
        buyAllBtnW, buyAllBtnH,
        "purchaseAllSystemsPressed", globApp.BUTTON_STATES.RELEASED, true, "paywallPanel"
    )

    gdsGui_pageFooter_create("paywall_footer", thisPageName, pageFootH, {0.15, 0.15, 0.20, 1})
    gdsGui_button_create("paywallSimulatePurchase", thisPageName, "pushonoff",
        "Sprites/button_continue_pressed.png", "Sprites/button_continue_released.png",
        "Sprites/button_continue_deactivated.png",
        btnX1, footBtnY, "CC", footBtnW, footBtnH,
        "purchaseSchematicPressed", globApp.BUTTON_STATES.RELEASED, true, "paywall_footer"
    )
    gdsGui_button_create("paywallCancel", thisPageName, "pushonoff",
        "Sprites/button_cancel_pressed.png", "Sprites/button_cancel_released.png",
        "Sprites/button_cancel_deactivated.png",
        btnX2, footBtnY, "CC", footBtnW, footBtnH,
        "cancelSchematicPaywall", globApp.BUTTON_STATES.RELEASED, false, "paywall_footer"
    )
end

-------------------------------------------------------------------------------
-- TERMS AND CONDITIONS PAGE
-------------------------------------------------------------------------------

function createTermsAndConditionsObjects()
    local thisPageName = "TermsAndConditions"
    local tcText     = love.filesystem.read("terms.txt") or "Terms and Conditions text not found."
    tcText = tcText:gsub("{{APP_VERSION}}", APP_VERSION)
    local libSprites = "Libraries/gds_love2d_gui/librarySprites/"

    local pageHdrH = math.floor(globApp.safeScreenArea.h * 0.10)
    local pageFootH = pageHdrH
    local hdrCX    = math.floor(globApp.safeScreenArea.w * 0.5)
    local hdrCY    = math.floor(pageHdrH * 0.5)
    local bodyH    = globApp.safeScreenArea.h - pageHdrH - pageFootH
    -- tcTxtH fills the body: contentH = topGap(5) + tcTxtH + PADDING(8) = bodyH
    local tcTxtH   = bodyH - 13
    local tcTxtW   = math.floor(globApp.safeScreenArea.w * 0.90)
    local tcTxtX   = math.floor(globApp.safeScreenArea.w * 0.5)
    local footBtnW = 96
    local footBtnH = 48
    local footBtnY = math.floor(pageFootH * 0.50)
    local tcBtnX1  = math.floor(globApp.safeScreenArea.w * (1/3))
    local tcBtnX2  = math.floor(globApp.safeScreenArea.w * (2/3))

    -- Header
    gdsGui_pageHeader_create("tc_header", thisPageName, pageHdrH, {0.15, 0.15, 0.20, 1})
    gdsGui_outputTxtBox_create("tc_pageTitle", thisPageName, nil,
        hdrCX, hdrCY, "CC",
        math.floor(globApp.safeScreenArea.w * 0.90), math.floor(pageHdrH * 0.5),
        {1, 1, 1, 1}, "TERMS AND CONDITIONS", 16, "tc_header"
    )

    -- Body container housing the scrollable T&C text
    gdsGui_container_create("tcPanel", thisPageName, "", 0, 0)
    gdsGui_outputTxtBox_create("tcText", thisPageName, nil,
        tcTxtX, 5, "CT",
        tcTxtW, tcTxtH,
        {1, 1, 1, 1}, tcText,
        math.floor(gdsGui_general_smartFontScaling(0.04, 0.055)),
        "tcPanel", "left"
    )

    -- Footer: agree toggle (locked until scroll-to-bottom) + continue button
    gdsGui_pageFooter_create("tc_footer", thisPageName, pageFootH, {0.15, 0.15, 0.20, 1})
    gdsGui_button_create("tcAgreementToggle", thisPageName,
        "toggle",
        "Sprites/button_iagree_pressed.png",
        "Sprites/button_iagree_released.png",
        "Sprites/button_iagree_deactivated.png",
        tcBtnX1, footBtnY, "CC", footBtnW, footBtnH,
        "tcAgreementToggled", globApp.BUTTON_STATES.DEACTIVATED, false, "tc_footer"
    )
    gdsGui_button_create("tcContinueButton", thisPageName,
        "pushonoff",
        ("Sprites/button_continue_pressed.png"),
        ("Sprites/button_continue_released.png"),
        ("Sprites/button_continue_deactivated.png"),
        tcBtnX2, footBtnY, "CC", footBtnW, footBtnH,
        "tcContinuePressed", globApp.BUTTON_STATES.DEACTIVATED, false, "tc_footer"
    )
end

function tcAgreementToggled(newState)
    if newState == globApp.BUTTON_STATES.PRESSED then
        gdsGui_button_setState("tcContinueButton", "released")
    else
        gdsGui_button_setState("tcContinueButton", "deactivated")
    end
end

function tcContinuePressed()
    appSettings.tcAcceptedVersion = APP_VERSION
    _saveAppSettings()
    _navSyncAll("MainMenu")
    gdsGui_page_switch("LoadingMainMenu", 3, 3, false)
end

-------------------------------------------------------------------------------
-- FOOTER NAVIGATION CALLBACKS
-------------------------------------------------------------------------------

function navGoToMainMenu()
    if gdsGui_page_currentName() == "SystemSchematic" then _saveCurrentSystemIfDirty() end
    _navSyncAll("MainMenu")
    gdsGui_page_switch("LoadingMainMenu", 3, 3, false)
end

-- Always lands on the top aircraft-picker (SchematicHome), deliberately
-- never straight back into whatever was last open on the canvas — this is
-- "step back up one level", used by the back buttons on AircraftGallery/
-- SchematicManageGallery (which are already one level below Home) and by
-- navGoToSystemSchematic below as its own no-aircraft-yet fallback.
-- No whole-feature paywall check here any more (TODO.md §1): OXYGEN is
-- always free, so System Schematic itself must stay reachable with zero
-- entitlements at all -- gating now happens per systemType, at the gallery
-- tile itself (see _systemGalleryItems' item.locked) and its tap handler
-- (schematicSystemGallerySelected), not at this front door.
function navBackToSchematicHome()
    if gdsGui_page_currentName() == "SystemSchematic" then _saveCurrentSystemIfDirty() end
    -- An update was just installed over the previous build, and no system
    -- was ever opened last session — land on AircraftGallery instead of the
    -- aircraft picker, so existing aircraft are immediately visible (see
    -- _schematicJustUpdatedNoSystemOpen). Cleared immediately after use: this
    -- function is also AircraftGallery's own back-button callback, so if the
    -- flag stayed set it would just bounce the user right back to
    -- AircraftGallery instead of actually stepping up to SchematicHome.
    if _schematicJustUpdatedNoSystemOpen then
        _schematicJustUpdatedNoSystemOpen = false
        gdsGui_schematicGallery_setItems("aircraftGallery", _aircraftGalleryItems())
        _navSyncAll("AircraftGallery")
        gdsGui_page_switch("LoadingAircraftGallery", 12, 2, false)
        return
    end
    _refreshSchematicHomeAvailability()
    _navSyncAll("SchematicHome")
    gdsGui_page_switch("LoadingSchematicHome", 9, 2, false)
end

-- Footer dock icon's callback — the one global shortcut into the schematic
-- flow from anywhere else in the app (Learn, Settings, MainMenu, ...). If a
-- system is already open (schematicStore.currentSystemId, set the moment any
-- system is opened and left alone by simply navigating elsewhere — see
-- _openSystemIntoCanvas), jumps straight back into the live canvas exactly
-- as it was left (mainCanvas itself is never torn down by navigating away,
-- so its content/mode/zoom/pan/selection are all still sitting there
-- untouched) instead of dropping back to the aircraft picker every time.
-- The one exception: the first trip in after an update (see
-- _schematicVersionJustUpdated) goes to AircraftGallery instead, whether or
-- not a system is open, so the user lands straight on the compatibility
-- badges rather than a canvas that gives no sign a check even ran. A
-- first-ever visit this session with no update pending, or a deleted/missing
-- current system, falls through to navBackToSchematicHome as before.
-- No whole-feature paywall check here either, for the same reason
-- navBackToSchematicHome's own comment above gives.
--
-- But "a system is open" (schematicStore.currentSystemId) only means it's
-- still cached in mainCanvas -- it says nothing about whether the canvas was
-- actually the last schematic-flow page the user was looking at. Stepping
-- back out to that system's own catalog gallery (SchematicManageGallery) to
-- browse other systems, then leaving the flow entirely, does NOT clear
-- currentSystemId -- so without checking _lastSchematicFlowPage first, this
-- would jump straight back into the stale canvas instead of the gallery the
-- user actually left from. Only "SystemSchematic" (or nil -- never visited
-- the flow yet this session) falls through to that canvas-resume behavior;
-- every other schematic-flow page resumes itself directly.
function navGoToSystemSchematic()
    if gdsGui_page_currentName() == "SystemSchematic" then _saveCurrentSystemIfDirty() end
    if _schematicVersionJustUpdated and #schematicStore.aircraft > 0 then
        _schematicVersionJustUpdated = false
        gdsGui_schematicGallery_setItems("aircraftGallery", _aircraftGalleryItems())
        _navSyncAll("AircraftGallery")
        gdsGui_page_switch("LoadingAircraftGallery", 12, 2, false)
        return
    end
    if _lastSchematicFlowPage == "SchematicManageGallery" then
        local aircraft = _findCurrentAircraft()
        if aircraft then
            gdsGui_schematicGallery_setItems("manageGallery", _systemGalleryItems(aircraft))
            gdsGui_outputTxtBox_setText("schematicManage_pageTitle", _aircraftSystemsTitle(aircraft))
            _navSyncAll("SchematicManageGallery")
            gdsGui_page_switch("LoadingSchematicManage", 11, 2, false)
            return
        end
        _lastSchematicFlowPage = nil -- stale (aircraft gone) -- fall through below
    elseif _lastSchematicFlowPage == "AircraftGallery" then
        gdsGui_schematicGallery_setItems("aircraftGallery", _aircraftGalleryItems())
        _navSyncAll("AircraftGallery")
        gdsGui_page_switch("LoadingAircraftGallery", 12, 2, false)
        return
    elseif _lastSchematicFlowPage == "SchematicHome" then
        navBackToSchematicHome()
        return
    end
    local currentSystem = schematicStore.currentSystemId and _findSystem(schematicStore.currentSystemId)
    if currentSystem then
        local aircraft = _findCurrentAircraft()
        local isDemoSystem = aircraft and aircraft.isDemo and not _devDemoEditUnlocked
        -- Still entitlement-checked, even on this "jump straight back into
        -- the live canvas" shortcut: a system opened while entitled (or
        -- opened before entitlements existed at all) must not stay reachable
        -- by this path alone once its systemType is locked, same as a fresh
        -- tap on its gallery tile would be (schematicSystemGallerySelected).
        -- A system with no systemType (legacy data) is left alone, same
        -- permissive treatment that function gives it too. The DEMO
        -- AIRCRAFT's own systems are never paywalled either way (same
        -- isDemo bypass as that function), so this check is skipped for them.
        if not isDemoSystem and currentSystem.systemType and not _isSystemTypeEntitled(currentSystem.systemType) then
            _openSchematicPaywall(currentSystem.systemType, schematicStore.currentSystemId)
            return
        end
        if _canvasLoadedSystemId ~= schematicStore.currentSystemId then
            -- A DEMO AIRCRAFT system always opens in CONTROL mode, regardless
            -- of appSettings.schematicEditMode (a global, persisted preference
            -- that could still read true from editing a different, real
            -- aircraft's system before this one was last opened) -- it's
            -- never editable, so "resume in design mode" can never apply to it.
            local mode = isDemoSystem and "control" or (appSettings.schematicEditMode and "design" or "control")
            _openSystemIntoCanvas(schematicStore.currentSystemId, mode)
        end
        _navSyncAll("SystemSchematic")
        gdsGui_page_switch("LoadingSchematic", 7, 3, false)
        return
    end
    navBackToSchematicHome()
end

-- Steps back one level (not all the way to the top aircraft picker) from the
-- canvas to the current aircraft's systems gallery, keeping the user's
-- aircraft context instead of dropping them back to MY AIRCRAFT every time.
function navBackToAircraftSystems()
    if gdsGui_page_currentName() == "SystemSchematic" then _saveCurrentSystemIfDirty() end
    navGoToAircraftSystems()
end

function navGoToLearn()
    if gdsGui_page_currentName() == "SystemSchematic" then _saveCurrentSystemIfDirty() end
    _navSyncAll("Learn")
    gdsGui_page_switch("LoadingLearn", 5, 3, false)
end

function navGoToSettings()
    if gdsGui_page_currentName() == "SystemSchematic" then _saveCurrentSystemIfDirty() end
    _navSyncAll("Settings")
    gdsGui_page_switch("LoadingSettings", 6, 3, false)
end

-------------------------------------------------------------------------------
-- SCHEMATIC PAYWALL CALLBACKS
-------------------------------------------------------------------------------

-- Which systemType the SchematicPaywall page is currently about (set by
-- _openSchematicPaywall just below, read by simulatePurchaseSchematic) --
-- nil whenever the paywall isn't open. Global, not local: main.lua sits at
-- Lua's 200-local ceiling (see _paidSystemTypes' own comment on the same
-- constraint).
_paywallTargetSystemType = nil

-- The systemId the paywall was opened FOR -- either a real, already-created
-- system's id, or (for a not-yet-created catalog slot) the same catalog type
-- string as _paywallTargetSystemType itself. Lets simulatePurchaseSchematic
-- below land the user straight back into THIS exact system once it's
-- unlocked, instead of just bouncing to SchematicHome.
_paywallTargetSystemId = nil

-- The paywall's own looping "hero preview" animation data (TODO.md §2) --
-- {elements, wires, controls, color, motion}, or nil whenever the paywall
-- isn't open. Built once per _openSchematicPaywall call below, not every
-- frame (_buildPaywallPreview's own _buildDemoCatalogSystem call reloads
-- demoAircraftBaked.lua off disk each time it runs), and read back every
-- frame by _drawSchematicPaywallPreview. Global, not local: see
-- _paywallTargetSystemType's own comment on main.lua's 200-local ceiling.
_paywallPreview = nil

-- Real StoreKit product info (price/title), keyed by systemType --
-- populated by _pollIAPEvents from whatever iapRequestProducts() resolves
-- (requested at app load, see love.load), read by _openSchematicPaywall to
-- show a real localized price instead of a generic message. "__BUNDLE__"
-- is the one non-systemType key (see _IAP_BUNDLE_PRODUCT_ID). Empty until
-- the store actually answers -- on a platform/build with no native IAP
-- binding, stays empty forever, which is fine: _openSchematicPaywall only
-- ever consults it after already confirming iapCanMakePayments() is true.
_iapProductInfo = {}

-- True only while a restore is in flight because the user tapped Settings'
-- RESTORE PURCHASES row (restorePurchasesPressed) -- false for love.load's
-- own silent launch-time sync call. _handleIAPTransaction reads this to
-- decide whether a restorefinished/restorefailed event deserves an alert:
-- the user-tapped case should always confirm one way or the other, but the
-- launch-time sync firing a "Restore complete." dialog on every single
-- boot (most of which restore nothing at all) would be obnoxious.
_iapRestoreIsUserInitiated = false

-- Layout constants for the hero-preview rect createSchematicPaywallObjects/
-- _drawSchematicPaywallPreview both read, so the body text's own layout can
-- never drift out of sync with where the preview actually draws.
_PAYWALL_PREVIEW_TOP    = 14
_PAYWALL_PREVIEW_HEIGHT = 150
_PAYWALL_PREVIEW_MARGIN = 20

-- The looping "hero preview" shown behind the paywall's own text -- a
-- throwaway demo circuit for systemType (same one _buildDemoCatalogSystem
-- already builds for the free DEMO AIRCRAFT showcase, see that function's
-- own header comment), always rendered as if fully "powered" (this is a
-- decorative, non-interactive teaser, not a live simulation), colored and
-- paced from that systemType's own medium plug-in (model/media/*.lua).
-- motion is nil whenever that medium has no .flow table at all
-- (ELECTRICAL/FLIGHT CONTROLS) -- gdsGui_schematicHeroPreview_draw reads
-- that as "glow-pulse only, no wire motion on top", the same signature
-- TODO.md §2 already settled on for ELECTRICAL. A nil/unregistered
-- systemType (shouldn't happen -- every real redirect site always passes
-- one) falls back to the plain gray template _buildDemoCatalogSystem's own
-- "no medium" branch already produces, with no motion.
function _buildPaywallPreview(systemType)
    local medium = systemType and require("model.media.registry").get(systemType)
    local sys = _buildDemoCatalogSystem({ system = systemType })
    -- The demo is drawn to scale, a small thing in the middle of its canvas, so
    -- it's enlarged here to fill the preview, its gate included as a plain sprite.
    local canvasW, canvasH = _demoCanvasSize()
    local _, _, previewW, previewH = _paywallPreviewRect()
    previewW, previewH = previewW or 300, previewH or 150
    local items = {}
    for _, e in ipairs(sys.elements) do table.insert(items, e) end
    for _, c in ipairs(sys.controls) do
        if c.spritePaths then
            local r = c.radiusScale and c.radiusScale * 0.045 * math.min(canvasW, canvasH) or 2
            table.insert(items, { id = c.id, spritePath = c.spritePaths[#c.spritePaths], rotation = c.rotation,
                defaultColor = c.defaultColor, x = c.x - r / canvasW, y = c.y - r / canvasH,
                w = 2 * r / canvasW, h = 2 * r / canvasH })
        end
    end
    local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
    for _, e in ipairs(items) do
        x0, y0 = math.min(x0, e.x * canvasW), math.min(y0, e.y * canvasH)
        x1, y1 = math.max(x1, (e.x + e.w) * canvasW), math.max(y1, (e.y + e.h) * canvasH)
    end
    local scale = math.min(previewW * 0.8 / math.max(x1 - x0, 1), previewH * 0.7 / math.max(y1 - y0, 1))
    for _, e in ipairs(items) do
        e.x = 0.5 + (e.x * canvasW - (x0 + x1) / 2) * scale / previewW
        e.y = 0.5 + (e.y * canvasH - (y0 + y1) / 2) * scale / previewH
        e.w, e.h = e.w * canvasW * scale / previewW, e.h * canvasH * scale / previewH
    end
    return {
        elements = items, wires = sys.wires, controls = {},
        color = (medium and medium.style and medium.style.powered) or {0.55, 0.55, 0.55, 1},
        motion = medium and medium.flow,
    }
end

-- The hero-preview rect's own absolute screen position, read off
-- "paywallPanel"'s already-resolved container frame (gdsGui_container_
-- finalise's own output) rather than recomputing it from globApp.safeScreenArea
-- directly -- keeps this in step with wherever that container actually sits/
-- resizes to, the same way _schematicDockWindow reads a real button's own
-- resolved myx/myy instead of guessing. nil if the container isn't found
-- (shouldn't happen once createSchematicPaywallObjects has run once).
function _paywallPreviewRect()
    for _, cont in ipairs(globApp.objects.containers) do
        if cont.name == "paywallPanel" then
            return cont.frame.x + _PAYWALL_PREVIEW_MARGIN, cont.frame.y + _PAYWALL_PREVIEW_TOP,
                cont.frame.width - _PAYWALL_PREVIEW_MARGIN * 2, _PAYWALL_PREVIEW_HEIGHT
        end
    end
    return nil
end

-- Registered as globApp.preButtonDrawHook (see drawSchematicDockBackground's
-- own early branch below) -- paints _paywallPreview, while the paywall is
-- the active page, behind the page's own text/buttons.
function _drawSchematicPaywallPreview()
    if not _paywallPreview then return end
    local px, py, pw, ph = _paywallPreviewRect()
    if not px then return end
    gdsGui_schematicHeroPreview_draw(_paywallPreview.elements, _paywallPreview.wires,
        _paywallPreview.controls, px, py, pw, ph, _paywallPreview.color, _paywallPreview.motion)
end

-- TODO.md §2's "hero preview" bullet: locks in _buildPaywallPreview's own
-- per-medium dispatch -- HYDRAULIC (a "dash" medium) gets its own
-- marching-dash motion plus its own red-orange color; ELECTRICAL (no .flow
-- table at all -- see model/media/electrical.lua's own header comment on
-- why its breathing glow alone IS its signature) gets no motion at all, so
-- gdsGui_schematicHeroPreview_draw falls back to _glow's own pulse for it
-- instead of a wire-dash cue, plus its own yellow.
function paywallPreviewResolvesMediumTest()
    local hydraulic = require("model.media.registry").get("HYDRAULIC")
    local electrical = require("model.media.registry").get("ELECTRICAL")
    local h = _buildPaywallPreview("HYDRAULIC")
    local e = _buildPaywallPreview("ELECTRICAL")
    return h.motion ~= nil and h.motion.kind == "dash"
        and h.color[1] == hydraulic.style.powered[1] and h.color[2] == hydraulic.style.powered[2]
        and e.motion == nil
        and e.color[1] == electrical.style.powered[1] and e.color[2] == electrical.style.powered[2]
end

-- The business model is per-system (à la carte) purchases (TODO.md's
-- pricing decision), not one flat price unlocking everything -- so unlike a
-- generic "SYSTEM SCHEMATIC is a premium feature" message, the paywall has
-- to say which systemType is actually being bought. Both real redirects
-- (schematicSystemGallerySelected's gallery-tile tap, and navGoToSystemSchematic's
-- "jump back into the live canvas" shortcut) funnel through here instead of
-- calling gdsGui_page_switch directly, so the title/body text and
-- _paywallTargetSystemType always agree with whichever tile sent the user here.
function _openSchematicPaywall(systemType, systemId)
    _paywallTargetSystemType = systemType
    _paywallTargetSystemId = systemId
    _paywallPreview = _buildPaywallPreview(systemType)
    gdsGui_outputTxtBox_setText("paywall_pageTitle", "UNLOCK " .. (systemType or "SYSTEM"))

    -- A real purchase is actually possible on this device/build
    -- (purchaseSchematicPressed below takes that path too) -- the body
    -- text must say so truthfully instead of claiming "no real payment is
    -- processed" while actually charging a real card. Falls back to the
    -- existing simulate-only message on every platform/build without a
    -- working native IAP binding yet (desktop, or iOS before StoreKit is
    -- wired up) -- the ONLY case that message is still accurate.
    local bodyText
    if love.system.iapCanMakePayments and love.system.iapCanMakePayments() then
        local info = systemType and _iapProductInfo[systemType]
        local priceSuffix = (info and info.price and info.price ~= "") and (" -- " .. info.price) or ""
        bodyText = (systemType or "This system") .. " is a premium feature" .. priceSuffix .. ".\n\n" ..
            "Tap CONTINUE below to purchase."
    else
        bodyText = (systemType or "This system") .. " is a premium feature.\n\n" ..
            "This build lets you simulate the purchase to unlock it for testing — no real payment is processed."
    end
    gdsGui_outputTxtBox_setText("paywallBodyText", bodyText)

    gdsGui_page_switch("LoadingPaywall", 8, 2, false)
end

-- Sets the placeholder entitlement flag, and the ONE systemType the paywall
-- is currently about (TODO.md's pricing decision: per-system/à la carte,
-- not one flat price unlocking everything -- every other paid systemType
-- stays locked). This doubles as this build's testing backdoor into paid
-- features: the paywall page's own "Simulate Purchase" button (see
-- createSchematicPaywallObjects/simulatePurchaseSchematic below) calls this
-- with _paywallTargetSystemType, and its body text already says so outright
-- -- no real payment is ever processed. Separated from
-- simulatePurchaseSchematic() (which also navigates) so the flag-setting
-- logic itself is directly unit-testable.
-- Core entitlement-grant: flips one systemType's appSettings.entitlements
-- flag and persists, nothing else. Shared by unlockSystemTypeForTesting
-- below (the Simulate Purchase testing backdoor) AND _handleIAPTransaction
-- (a real StoreKit "purchased"/"restored" event) -- both just need this
-- same flip, the real one just reaches it asynchronously, from a poll,
-- instead of synchronously from a button press.
function _grantEntitlement(systemType)
    if not systemType then return end
    -- QoL flag only (see _syncPaidLoadingScreenSkip) -- once the user has
    -- bought ANYTHING, every page transition stops parking on the artificial
    -- loading screen. Not a per-system gate; _isSystemTypeEntitled/
    -- appSettings.entitlements is the only real gate.
    appSettings.schematicUnlocked = true
    appSettings.entitlements[systemType] = true
    _syncPaidLoadingScreenSkip()
    _saveAppSettings()
end

function unlockSystemTypeForTesting(systemType)
    if not systemType then return false end
    _grantEntitlement(systemType)
    return appSettings.entitlements[systemType]
end

-- TEMPORARY (testing only — remove before release, along with the Settings-
-- page button that calls this): a full reset back to a genuine first-launch
-- state, for testing the paywall/locked-tile flow and the whole onboarding
-- path without manually deleting save files and relaunching. Re-locks every
-- paid systemType (the inverse of unlockSystemTypeForTesting() above), AND wipes
-- every aircraft — a bare empty aircraft list, no demo aircraft/system
-- seeded (unlike love.load()'s own "schematicStore == nil" branch, which
-- seeds one via _buildDemoSystem() so a real fresh install never looks
-- empty) — this is a dev reset, not a simulated real install, so NEW
-- AIRCRAFT/MY AIRCRAFT genuinely start from zero. Persisted immediately
-- (both save files), so the reset state survives a relaunch too.
-- Confirmation gate for the Settings-page RESET APP button above — the
-- reset wipes every aircraft and re-locks every paid system with no undo,
-- so a stray tap shouldn't be able to trigger it directly.
function testingResetPurchasesPressed()
    gdsGui_choiceMenu_open("RESET APP TO FRESH INSTALL?\nThis wipes every aircraft and re-locks all paid systems.",
        {"RESET", "CANCEL"}, "testingResetPurchasesConfirmed", nil)
end

function testingResetPurchasesConfirmed(optionText)
    if optionText == "RESET" then
        resetAppForTesting()
    end
end

function resetAppForTesting()
    appSettings.schematicUnlocked = false
    for _, systemType in ipairs(_paidSystemTypes()) do
        appSettings.entitlements[systemType] = false
    end
    _syncPaidLoadingScreenSkip()
    _saveAppSettings()

    schematicStore = {
        aircraft = {},
        currentAircraftId = nil, currentSystemId = nil,
        nextAircraftNum = 1,
    }
    _aircraftCompatStatus = {}
    _manageMenuAircraftId = nil
    _manageMenuSystemId = nil
    _clearMainCanvas()
    _saveSchematicStore()
    gdsGui_schematicGallery_setItems("aircraftGallery", _aircraftGalleryItems())
    _refreshSchematicHomeAvailability()
end

-- TEMPORARY (testing only — remove before release, along with the toggle
-- above, _devDemoEditUnlocked itself and appSettings.devDemoEditUnlocked, which
-- keeps it between launches). Toggling it doesn't touch
-- anything already on screen; it only changes what the NEXT tap into a demo
-- system does.
function testingDemoEditToggled(newState)
    _devDemoEditUnlocked = (newState == globApp.BUTTON_STATES.PRESSED)
    appSettings.devDemoEditUnlocked = _devDemoEditUnlocked
    _saveAppSettings()
end

-- TEMPORARY (testing only — remove before release, along with the button
-- above): dumps the DEMO AIRCRAFT's current live record — whatever's been
-- built/edited this session with editing unlocked — to its own file in
-- love.filesystem.getSaveDirectory(), as plain Lua source (table.show, the
-- same serializer appSettings.lua/schematicStore.lua already use). Nothing
-- reads this file back automatically: open it, eyeball the result, and
-- hand-copy the systems you want into _buildDemoCatalogSystem/
-- _buildDemoAircraft's own source before shipping — see _devDemoEditUnlocked's
-- own comment for why this is a manual step, not an auto-rewrite.
-- Correction (also see project memory): love.filesystem.getSaveDirectory()
-- on iOS is actually Application Support, a SIBLING of Documents, not inside
-- it — UIFileSharingEnabled/LSSupportsOpeningDocumentsInPlace only expose
-- Documents, so the Files-app route this comment used to describe never
-- actually worked. love.system.shareFile (below) sidesteps the whole
-- question by handing the file straight to the native share sheet from
-- wherever it actually lives, instead of relying on it being exposed
-- externally at all.
function testingExportDemoAircraftPressed()
    local aircraft = _findAircraft("aircraft_demo")
    if not aircraft then
        gdsGui_choiceMenu_open("No demo aircraft found to export.", {"OK"}, nil, nil)
        return
    end
    local fileName = "demoAircraftExport.lua"
    local ok, err = love.filesystem.write(fileName, table.show(aircraft, "demoAircraftExport"))
    if not ok then
        gdsGui_choiceMenu_open("Export failed: " .. tostring(err), {"OK"}, nil, nil)
        return
    end
    if love.system.shareFile then
        -- Custom LÖVE binding, iOS-only (see src/common/ios.mm +
        -- modules/system/{System.cpp,wrap_System.cpp} in the Xcode
        -- project's vendored engine source, under ~/softDev/love2d_AeroRef)
        -- -- presents the native share sheet for this exact file so it can
        -- go straight to Drive/AirDrop/etc. That sheet is confirmation
        -- enough on its own; no extra popup on top of it.
        love.system.shareFile(love.filesystem.getSaveDirectory() .. "/" .. fileName)
    else
        -- Every other platform (Mac, during dev) has no native share sheet
        -- binding -- say where the write actually landed instead.
        gdsGui_choiceMenu_open("Exported to " .. fileName .. " in:\n" .. love.filesystem.getSaveDirectory(),
            {"OK"}, nil, nil)
    end
end

-- Round-trip counterpart to EXPORT above (see the Settings-row comment) --
-- loads demoAircraftExport.lua from THIS machine's own save directory and
-- replaces the live aircraft_demo record with it -- the file itself has to
-- get here first, e.g. copied out of wherever Drive/AirDrop/etc. synced a
-- phone's export to, into love.filesystem.getSaveDirectory(). That makes
-- its provenance exactly as external as a real IMPORT AIRCRAFT file, so
-- this uses the same gdsGui_saveLoad_loadUntrustedDataFile parser
-- (_importAircraftFile's comment has the full reasoning) rather than
-- gdsGui_saveLoad_loadFileContents's load()+pcall-run -- the file is parsed
-- as inert data, never executed, so a crafted file can't do anything beyond
-- fail the validation below. Also bakes the import into demoAircraftBaked.lua
-- (see _bakeDemoAircraftOverrides below) so it's not just this session's
-- live copy that changed -- a future fresh install (or the demo record ever
-- getting reseeded) picks up the same content too, once that file's
-- committed.
function testingImportDemoAircraftPressed()
    local imported = gdsGui_saveLoad_loadUntrustedDataFile("demoAircraftExport.lua")
    if not imported or type(imported) ~= "table" or type(imported.systems) ~= "table" then
        gdsGui_choiceMenu_open(
            "No valid demoAircraftExport.lua found in:\n" .. love.filesystem.getSaveDirectory(),
            {"OK"}, nil, nil)
        return
    end
    imported.isDemo = true -- defensive -- see this function's own comment
    imported.demoRevision = _DEMO_AIRCRAFT_REVISION -- or the next launch would rebuild over it
    -- Every hard-coded "aircraft_demo" lookup elsewhere (this file's own
    -- currentAircraftId check two lines down, _findAircraft("aircraft_demo")
    -- in testingExportDemoAircraftPressed above) assumes this exact id --
    -- force it here too, regardless of whatever id the exported file
    -- actually carried, so re-importing can't silently orphan those lookups.
    imported.id = "aircraft_demo"
    local replaced = false
    for i, a in ipairs(schematicStore.aircraft) do
        if a.isDemo or a.id == "aircraft_demo" then
            schematicStore.aircraft[i] = imported
            replaced = true
            break
        end
    end
    if not replaced then table.insert(schematicStore.aircraft, 1, imported) end
    if schematicStore.currentAircraftId == imported.id then _clearMainCanvas() end
    _saveSchematicStore()
    local bakedMsg = _bakeDemoAircraftOverrides(imported)
    gdsGui_choiceMenu_open("Demo aircraft imported — reopen MY AIRCRAFT to see it." .. bakedMsg, {"OK"}, nil, nil)
end

-- Regenerates demoAircraftBaked.lua (the actual project SOURCE directory,
-- not the save directory -- see that file's own header comment) from the
-- just-imported aircraft's systems, keyed by systemType, so
-- _buildDemoCatalogSystem picks this up for every FUTURE fresh seed (a new
-- install, or the demo record ever getting deleted/reseeded), not just this
-- session's live copy (already updated above, by the ordinary schematicStore
-- write). Plain io.open, not love.filesystem.write -- LÖVE's sandboxed
-- writes always land in the save directory, never the actual project tree
-- this app was launched from (love.filesystem.getSource()), which is what
-- "baking into source" actually means. Skipped on a packaged/fused build
-- (getSource() there points at bundled app resources, not an editable
-- checkout) -- dev-only by construction, same as the rest of this TESTING
-- (DEV ONLY) panel. id/createdAt/modifiedAt are stripped per system since
-- _buildDemoCatalogSystem always assigns those fresh at seed time anyway.
-- Returns a one-line suffix describing what happened, for the caller's own
-- confirmation popup.
function _bakeDemoAircraftOverrides(imported)
    if love.filesystem.isFused() then
        return "\n\n(Packaged build -- source not baked, only this session's live copy was updated.)"
    end
    local overrides = {}
    for _, sys in ipairs(imported.systems) do
        if sys.systemType then
            local copy = {}
            for k, v in pairs(sys) do copy[k] = v end
            copy.id, copy.createdAt, copy.modifiedAt = nil, nil, nil
            overrides[sys.systemType] = copy
        end
    end
    local source = table.show(overrides, "demoAircraftBakedOverrides")
    local path = love.filesystem.getSource() .. "/demoAircraftBaked.lua"
    local file, openErr = io.open(path, "w")
    if not file then
        return "\n\n(Could not bake into source: " .. tostring(openErr) .. ")"
    end
    file:write(source)
    file:close()
    return "\n\nBaked into demoAircraftBaked.lua -- commit it to ship this with the app."
end

-- Exercises unlockSystemTypeForTesting() without permanently flipping the
-- real paywall entitlement on this install: unlockSystemTypeForTesting()
-- itself persists appSettings.schematicUnlocked and appSettings.entitlements
-- to disk, so a bare call from a unit test (which can run any time
-- developer mode's dev panel re-runs the suite) would silently and
-- permanently unlock a paid system. This restores whatever both were before
-- the test ran, then re-persists those original values.
function unlockSystemTypeForTestingTest()
    local paidType = _paidSystemTypes()[1]
    local priorUnlocked = appSettings.schematicUnlocked
    local priorEntitlements = {}
    for systemType, unlocked in pairs(appSettings.entitlements) do priorEntitlements[systemType] = unlocked end
    local result = unlockSystemTypeForTesting(paidType)
    appSettings.schematicUnlocked = priorUnlocked
    appSettings.entitlements = priorEntitlements
    _syncPaidLoadingScreenSkip()
    _saveAppSettings()
    return result
end

-- Exercises the per-systemType entitlements table itself: OXYGEN reads as
-- entitled with no entitlements key at all; a paid systemType starts
-- un-entitled; unlockSystemTypeForTesting() (the paywall's Simulate
-- Purchase testing backdoor) grants ONLY the one systemType it's passed —
-- TODO.md's pricing decision is per-system (à la carte), not one flat price
-- unlocking everything, so a SECOND paid systemType must stay un-entitled
-- (otherSystemStaysLocked below is what actually locks that in). Restores
-- appSettings.entitlements/schematicUnlocked afterward, the same reasoning
-- unlockSystemTypeForTestingTest gives for doing so.
function entitlementsTableTest()
    local paidType, otherPaidType = _paidSystemTypes()[1], _paidSystemTypes()[2]
    local priorEntitlements = {}
    for systemType, unlocked in pairs(appSettings.entitlements) do priorEntitlements[systemType] = unlocked end
    local priorUnlocked = appSettings.schematicUnlocked

    local oxygenAlwaysEntitled = _isSystemTypeEntitled("OXYGEN")
    appSettings.entitlements[paidType] = false
    appSettings.entitlements[otherPaidType] = false
    local startsLocked = not _isSystemTypeEntitled(paidType)

    unlockSystemTypeForTesting(paidType)
    local unlockedByBackdoor = _isSystemTypeEntitled(paidType)
    local otherSystemStaysLocked = not _isSystemTypeEntitled(otherPaidType)

    appSettings.entitlements = priorEntitlements
    appSettings.schematicUnlocked = priorUnlocked
    _syncPaidLoadingScreenSkip()
    _saveAppSettings()

    return oxygenAlwaysEntitled, startsLocked, unlockedByBackdoor, otherSystemStaysLocked
end

-- The systems gallery's own per-systemType gate (TODO.md §1), on top of the
-- bare entitlement check entitlementsTableTest already covers:
-- _systemGalleryItems marks a locked tile cosmetically (item.locked), and
-- schematicSystemGallerySelected's tap handler redirects a locked tile
-- straight to the paywall instead of creating/opening it. Exercised on the
-- "not yet created" placeholder path (systemId is the catalog type name
-- itself) -- schematicSystemGallerySelected's entitlement check runs before
-- it ever looks up a real aircraft, so this needs no actual aircraft/system
-- record in schematicStore, just a throwaway {systems = {}} table for
-- _systemGalleryItems' own read. globApp.skipPageLoadingScreens is forced on
-- so the redirect lands immediately instead of behind a timed loading page
-- (see gdsGui_page_switch) -- restored via _syncPaidLoadingScreenSkip
-- afterward, same as entitlementsTableTest's own appSettings restore.
function schematicGalleryEntitlementGateTest()
    local paidType = _paidSystemTypes()[1]
    local priorEntitlements = {}
    for systemType, unlocked in pairs(appSettings.entitlements) do priorEntitlements[systemType] = unlocked end
    local priorPageIndex = globApp.currentPageIndex

    appSettings.entitlements[paidType] = false
    local oxygenItem, paidItem
    for _, item in ipairs(_systemGalleryItems({ systems = {} })) do
        if item.id == "OXYGEN" then oxygenItem = item end
        if item.id == paidType then paidItem = item end
    end
    local oxygenNeverLocked = oxygenItem ~= nil and oxygenItem.locked == nil
    local paidItemLocked = paidItem ~= nil and paidItem.locked == true

    globApp.skipPageLoadingScreens = true
    schematicSystemGallerySelected("manageGallery", paidType)
    local redirectedToPaywall = (gdsGui_page_currentName() == "SchematicPaywall")
    -- Locks in _openSchematicPaywall actually threading the TAPPED systemType
    -- through (TODO.md's per-system pricing decision), not just redirecting
    -- generically -- simulatePurchaseSchematic reads this same global to know
    -- which one system to unlock.
    local paywallTargetsTheRightSystem = (_paywallTargetSystemType == paidType)

    appSettings.entitlements = priorEntitlements
    globApp.currentPageIndex = priorPageIndex
    _paywallTargetSystemType = nil
    _paywallTargetSystemId = nil
    _paywallPreview = nil
    _syncPaidLoadingScreenSkip()

    return oxygenNeverLocked, paidItemLocked, redirectedToPaywall, paywallTargetsTheRightSystem
end

-- TODO.md §4 asked whether save/load round-trips cleanly for a schematic in
-- each system "after a purchase lapses/returns". Tracing it: _isSystemTypeEntitled
-- only ever READS appSettings.entitlements (a separate top-level save file
-- from schematicStore -- see _saveAppSettings/_saveSchematicStore, two
-- distinct love.filesystem.write targets) -- nothing in _saveSchematicStore,
-- gdsGui_saveLoad_loadFileContents, or anywhere else filters/strips a
-- system's data by its systemType's entitlement state. A locked system's
-- data is saved/loaded identically to an unlocked one; only the NAVIGATION
-- path to it is gated (schematicSystemGallerySelected/navGoToSystemSchematic).
-- This locks that in with a real save-to-disk/reload-from-disk round trip
-- (a distinct test filename, never the real "schematicProjects.lua") of a
-- throwaway schematicStore holding one locked-at-save-time HYDRAULIC system,
-- restoring the real live schematicStore afterward the same way
-- entitlementsTableTest above restores appSettings.
function schematicStoreRoundTripsLockedSystemTypeTest()
    local realStore = schematicStore
    local priorHydraulic = appSettings.entitlements.HYDRAULIC
    local testFile = "unitTestLockedSystemRoundTrip.lua"

    local ok, voltageSurvived = pcall(function()
        schematicStore = { aircraft = { { id = "ac1", systems = { {
            systemType = "HYDRAULIC",
            elements = { { id = "rsv1", componentType = "source", voltage = 3000, label = "RSVR 1" } },
            controls = {}, wires = {},
        } } } } }
        appSettings.entitlements.HYDRAULIC = false -- "purchase lapsed" at save time

        _saveSchematicStore(testFile)
        schematicStore = nil -- prove the reload below repopulates it, not a stale reference
        if not gdsGui_saveLoad_loadFileContents(testFile) then error("reload failed") end
        return schematicStore.aircraft[1].systems[1].elements[1].voltage == 3000
    end)

    love.filesystem.remove(testFile)
    love.filesystem.remove(testFile .. ".bak")
    love.filesystem.remove(testFile .. ".tmp")
    appSettings.entitlements.HYDRAULIC = priorHydraulic
    schematicStore = realStore

    return ok, voltageSurvived
end

-- Lands the user straight into the system they just unlocked, not back at
-- SchematicHome -- same "tapping an unlocked tile" outcome
-- schematicSystemGallerySelected gives a real system (open into canvas) or a
-- not-yet-created catalog slot (create the record, then open into design
-- mode), just without that function's menu/entitlement steps since both are
-- already settled here.
function simulatePurchaseSchematic()
    local systemType = _paywallTargetSystemType
    local systemId = _paywallTargetSystemId
    unlockSystemTypeForTesting(systemType)
    _landOnUnlockedSystem(systemType, systemId)
end

-- The "land straight into what you just unlocked" tail, shared by
-- simulatePurchaseSchematic above AND _handleIAPTransaction below (a real
-- StoreKit purchase finishing) -- extracted so both reach the exact same
-- outcome rather than two copies drifting apart. Clears the paywall's own
-- global state first (same order simulatePurchaseSchematic always used),
-- so callers must snapshot systemType/systemId into locals BEFORE calling
-- this if they still need them afterward -- same reason
-- simulatePurchaseSchematic itself already did that above.
function _landOnUnlockedSystem(systemType, systemId)
    _paywallTargetSystemType = nil
    _paywallTargetSystemId = nil
    _paywallPreview = nil
    _refreshSchematicHomeAvailability()

    local sys = systemId and _findSystem(systemId)
    local mode = "design"
    if sys then
        mode = appSettings.schematicEditMode and "design" or "control"
    else
        local aircraft = _findCurrentAircraft()
        if aircraft and systemType and _findCatalogEntryForType(systemType) then
            local id = gdsGui_saveLoad_createIdNumber(aircraft.systems, "id", 17)
            local now = os.date("%Y-%m-%d %H:%M:%S")
            table.insert(aircraft.systems, {
                id = id, name = _titleCase(systemType) .. " System", systemType = systemType,
                createdAt = now, modifiedAt = now,
                elements = {}, wires = {}, controls = {}, annunciators = {}, snapshots = {},
            })
            _saveSchematicStore()
            systemId = id
        end
    end

    if systemId then
        _openSystemIntoCanvas(systemId, mode)
        _navSyncAll("SystemSchematic")
        gdsGui_page_switch("LoadingSchematic", 7, 3, false)
        return
    end

    -- No aircraft/catalog entry to resolve against (shouldn't normally
    -- happen) -- fall back to the old behavior rather than strand the user.
    _navSyncAll("SchematicHome")
    gdsGui_page_switch("LoadingSchematicHome", 9, 2, false)
end

-- BUY ALL SYSTEMS -20% -- the paywall's bundle upsell (createSchematicPaywallObjects's
-- own "paywallBuyAllSystems" button), unlocking every paid systemType in one
-- tap instead of just _paywallTargetSystemType. Still the same "simulate
-- purchase, no real payment" testing backdoor unlockSystemTypeForTesting
-- always was -- see its own comment -- just looped over _paidSystemTypes()
-- rather than called once. Delegates to simulatePurchaseSchematic for the
-- actual navigation (it re-unlocks _paywallTargetSystemType, which is
-- already unlocked by the loop below -- harmless, same idempotent write
-- unlockSystemTypeForTesting always was), so this lands in the exact same
-- "straight into the system you were trying to open" place a single-system
-- purchase would.
function simulatePurchaseAllSystemsPressed()
    for _, systemType in ipairs(_paidSystemTypes()) do
        unlockSystemTypeForTesting(systemType)
    end
    simulatePurchaseSchematic()
end

function cancelSchematicPaywall()
    _paywallTargetSystemType = nil
    _paywallTargetSystemId = nil
    _paywallPreview = nil
    navGoToAircraftSystems()
end

-- Real StoreKit purchase for the system the paywall is currently open for
-- (createSchematicPaywallObjects's own "paywallSimulatePurchase" button,
-- despite its name, wires here now, not simulatePurchaseSchematic
-- directly). Only takes the real path when love.system.iapPurchase exists
-- AND the device/account can actually make payments
-- (iapCanMakePayments()) -- otherwise falls straight back to the Simulate
-- Purchase testing backdoor this button always was, covering every
-- platform/build without a working native IAP binding yet (desktop, or an
-- iOS build before StoreKit is linked). Asynchronous either way on the
-- real path: nothing is unlocked here -- _handleIAPTransaction below lands
-- the purchase once StoreKit actually reports it finished, same
-- "_landOnUnlockedSystem" outcome the synchronous simulate path reaches
-- immediately.
function purchaseSchematicPressed()
    if love.system.iapPurchase and love.system.iapCanMakePayments and love.system.iapCanMakePayments() then
        love.system.iapPurchase(_iapProductIdForSystemType(_paywallTargetSystemType))
        return
    end
    simulatePurchaseSchematic()
end

-- Real StoreKit purchase of the BUY ALL SYSTEMS -20% bundle -- see
-- purchaseSchematicPressed's own comment for the fallback/async shape,
-- identical here.
function purchaseAllSystemsPressed()
    if love.system.iapPurchase and love.system.iapCanMakePayments and love.system.iapCanMakePayments() then
        love.system.iapPurchase(_IAP_BUNDLE_PRODUCT_ID)
        return
    end
    simulatePurchaseAllSystemsPressed()
end

-- Settings page's RESTORE PURCHASES row (required by App Store review
-- guidelines for any app selling non-consumable IAP, so a reinstall/new
-- device can get back access already paid for, without a receipt sitting
-- around locally). No-op on a platform/build with no native IAP binding --
-- there's nothing to restore there anyway. Asynchronous: each restored
-- purchase, and the final restorefinished/restorefailed marker, surfaces
-- through _handleIAPTransaction below exactly like a fresh purchase would.
function restorePurchasesPressed()
    if love.system.iapRestorePurchases then
        _iapRestoreIsUserInitiated = true
        love.system.iapRestorePurchases()
    end
end

-- Drains both native IAP result queues every frame (see common/ios.h's own
-- doc comments on iapPollProductsResult/iapPollTransaction for why each is
-- a small queue, not a single slot) -- called from love.update under the
-- same "absent entirely off iOS" guard every other love.system.* custom
-- binding in this file already uses, just split into its own function
-- since there's more than a one-line poll to do here.
function _pollIAPEvents()
    while true do
        local products = love.system.iapPollProductsResult()
        if not products then break end
        for _, info in ipairs(products) do
            local systemType = _iapSystemTypeForProductId(info.id)
            if systemType then _iapProductInfo[systemType] = info end
        end
    end

    while true do
        local event = love.system.iapPollTransaction()
        if not event then break end
        _handleIAPTransaction(event)
    end
end

-- One real StoreKit transaction/purchase event -- see common/ios.h's own
-- doc comment on iapPollTransaction for the possible event.status values.
function _handleIAPTransaction(event)
    local systemType = event.productId and _iapSystemTypeForProductId(event.productId)

    if event.status == "purchased" or event.status == "restored" then
        if systemType == "__BUNDLE__" then
            for _, st in ipairs(_paidSystemTypes()) do
                _grantEntitlement(st)
            end
        elseif systemType then
            _grantEntitlement(systemType)
        end

        -- Only a freshly-finished PURCHASE of whatever the paywall is
        -- CURRENTLY open for (not a background restore replaying old
        -- purchases, e.g. right after app launch, and not some other
        -- system's purchase finishing late) lands the user straight into
        -- the canvas -- the same outcome simulatePurchaseSchematic's
        -- testing backdoor already gives, via the same
        -- _landOnUnlockedSystem tail. The bundle case lands on whichever
        -- single system the paywall tile was actually opened for, same as
        -- simulatePurchaseAllSystemsPressed's existing delegate-to-
        -- simulatePurchaseSchematic behavior.
        local targetsOpenPaywall = _paywallTargetSystemType ~= nil
            and (systemType == _paywallTargetSystemType or systemType == "__BUNDLE__")
        if event.status == "purchased" and targetsOpenPaywall then
            local landSystemType = _paywallTargetSystemType
            local landSystemId = _paywallTargetSystemId
            _landOnUnlockedSystem(landSystemType, landSystemId)
        end
    elseif event.status == "failed" then
        gdsGui_choiceMenu_open("Purchase failed" .. (event.errorMessage and (": " .. event.errorMessage) or "."),
            {"OK"}, nil, nil)
    elseif event.status == "restorefailed" then
        if _iapRestoreIsUserInitiated then
            gdsGui_choiceMenu_open("Restore failed" .. (event.errorMessage and (": " .. event.errorMessage) or "."),
                {"OK"}, nil, nil)
        end
        _iapRestoreIsUserInitiated = false
    elseif event.status == "restorefinished" then
        if _iapRestoreIsUserInitiated then
            gdsGui_choiceMenu_open("Restore complete.", {"OK"}, nil, nil)
        end
        _iapRestoreIsUserInitiated = false
    end
    -- "cancelled": the user backed out of the payment sheet themselves --
    -- deliberately silent, same as tapping CANCEL on the paywall itself.
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC PAGE CALLBACKS
-------------------------------------------------------------------------------

-- Every button/dock-tool visual that tracks design-vs-control mode, shared
-- by the EDIT MODE toggle (schematicModeToggled), a freshly (re)loaded
-- system (_openSystemIntoCanvas), and a mode change the library makes on
-- its own — the control-mode long-press's auto-promote/revert
-- (_onSchematicModeChanged) — so all three stay in sync no matter which of
-- them actually changed the mode.
function _applySchematicModeButtons(designing)
    gdsGui_button_setState("schematicModeToggle", designing and "pushed" or "released")
    gdsGui_button_setState("schematicContextButton", designing and "released" or "deactivated")
    gdsGui_button_setHidden("schematicContextButton", not designing)
    gdsGui_button_setState("schematicSnapshotBtn", designing and "released" or "deactivated")
    gdsGui_button_setHidden("schematicSnapshotBtn", not designing)
    gdsGui_button_setState("schematicDockToggle", _schematicDockOpen and "pushed" or "released")
    gdsGui_button_setState("schematicAddBtn", designing and "released" or "deactivated")
    _schematicDockSetToolHidden("schematicAddBtn", not designing)
    gdsGui_button_setState("schematicPaintBtn", designing and "released" or "deactivated")
    _schematicDockSetToolHidden("schematicPaintBtn", not designing)
    gdsGui_button_setState("schematicAnnunciatorBtn", designing and "released" or "deactivated")
    _schematicDockSetToolHidden("schematicAnnunciatorBtn", not designing)
    gdsGui_button_setState("schematicAiBtn", designing and "released" or "deactivated")
    _schematicDockSetToolHidden("schematicAiBtn", not designing)
    gdsGui_button_setState("schematicBackGroundBtn", designing and "released" or "deactivated")
    _schematicDockSetToolHidden("schematicBackGroundBtn", not designing)
    _relays.refreshGearButtons(designing)
    gdsGui_button_setState("schematicFullScreenToggle", designing and "deactivated" or "released")
end

-- Reminds the user a DEMO AIRCRAFT system (see _buildDemoAircraft) can't be
-- designed/edited without owning the real thing -- reached only from
-- schematicModeToggled's own isDemo guard just below. Two explicit choices
-- rather than a silent refusal: stay right here in CONTROL mode (also what
-- happens on cancel/tap-outside -- gdsGui_choiceMenu_open calls
-- onCancelFunc with no arguments, so optionText is nil there too, same
-- "do nothing" branch), or step back out to this aircraft's systems gallery.
function _demoEditBlockedChosen(optionText)
    if optionText == "SYSTEMS GALLERY" then
        navBackToAircraftSystems()
    end
end

function schematicModeToggled(newState)
    local designing = (newState == globApp.BUTTON_STATES.PRESSED)
    if designing then
        local aircraft = _findCurrentAircraft()
        if aircraft and aircraft.isDemo and not _devDemoEditUnlocked then
            -- The toggle button already flipped to PRESSED (buttons fire
            -- their callback right after the state change -- see
            -- gdsGui_button_pressed in buttons_gdsGuiLib.lua) -- revert that
            -- visual since the mode itself never actually changes.
            gdsGui_button_setState("schematicModeToggle", "released")
            gdsGui_choiceMenu_open(
                "This system ships with the demo aircraft and can't be edited.\n\nPurchase it on your own aircraft to design/edit it.",
                {"STAY IN CONTROL MODE", "SYSTEMS GALLERY"},
                "_demoEditBlockedChosen", "_demoEditBlockedChosen")
            return
        end
    end
    appSettings.schematicEditMode = designing
    -- Changing mode fires _onSchematicModeChanged below, which does the
    -- actual button/dock-tool/AI-panel sync — the one place that happens,
    -- so it stays identical whether this toggle or the library's own
    -- auto-promote/revert is what changed the mode.
    gdsGui_schematic_setMode("mainCanvas", designing and "design" or "control")
    _saveAppSettings()
end

-- Fired by the library itself (gdsGui_schematic_setMode) whenever
-- mainCanvas's mode changes by ANY means, including the control-mode
-- long-press's own auto-promote/revert (gdsGui_schematic_pressed/_update in
-- schematic_gdsGuiLib.lua) rather than this app's EDIT MODE toggle button —
-- keeps every mode-dependent button/dock-tool visual honest either way.
-- Deliberately doesn't touch appSettings.schematicEditMode/_saveAppSettings:
-- an auto-promoted "design" mode is a transient implementation detail of
-- one menu action, not a persisted user preference to restore on next launch.
function _onSchematicModeChanged(canvasName, mode)
    if canvasName ~= "mainCanvas" then return end
    local designing = (mode == "design")
    _applySchematicModeButtons(designing)
    if not designing then _aiPanelOpen = false end
end

-- Control-mode "full screen": re-homes the live mainCanvas object onto its
-- own dock-free page, rather than duplicating canvas data onto a second
-- object — same canvas, same elements/wires/controls, just reassigned page +
-- geometry until the user returns. Covers the full-screen page's entire
-- safe area with no margin: the embedded view's box already has the same
-- aspect ratio as the full screen (schCanvasWFrac == schCanvasHFrac in
-- love.load(), so canvas.w/canvas.h == safeW/safeH there too), so expanding
-- it to 100%/100% here is a uniform scale-up with no stretch, not a shape
-- change.
function schematicFullScreenTogglePressed()
    if _schematicFullScreen then return end
    local canvas = _findSchematicCanvas()
    if not canvas or not _schematicCanvasNormalLayout then return end
    _schematicFullScreen = true
    canvas.page = "SchematicFullScreen"

    canvas.original = { x = 0, y = 0, anchorPoint = "LT", wFrac = 1, hFrac = 1 }
    -- Already at its maximum here, so there's nothing further for zooming
    -- in to expand into — without this, zooming in while full-screen would
    -- wrongly fall back to the embedded page's (now stale) zoomed layout.
    gdsGui_schematic_clearZoomedLayout("mainCanvas")
    canvas:resize()
    -- Full screen is its own view, independent of whatever zoom the
    -- embedded page was left at — always open it fully zoomed out.
    gdsGui_schematic_resetView("mainCanvas", 1)
    globApp.currentPageIndex = 10
end

function schematicFullScreenReturnPressed()
    if not _schematicFullScreen then return end
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    _schematicFullScreen = false
    canvas.page = "SystemSchematic"
    if _schematicCanvasNormalLayout then canvas.original = _schematicCanvasNormalLayout end
    if _schematicCanvasZoomedLayout then
        gdsGui_schematic_setZoomedLayout("mainCanvas",
            _schematicCanvasZoomedLayout.x, _schematicCanvasZoomedLayout.y, _schematicCanvasZoomedLayout.anchorPoint,
            _schematicCanvasZoomedLayout.wFrac, _schematicCanvasZoomedLayout.hFrac)
    end
    canvas:resize()
    globApp.currentPageIndex = 7
end

-- Collapses/expands the full-screen page's own RETURN/GEAR column below
-- schematicFullScreenDockToggle, same disclosure-arrow convention as
-- schematicDockTogglePressed on SystemSchematic. newState is this toggle's
-- own new state (PRESSED = open, chevron up; RELEASED = closed, chevron
-- down).
function schematicFullScreenDockTogglePressed(newState)
    _schematicFullScreenDockOpen = (newState == globApp.BUTTON_STATES.PRESSED)
    gdsGui_button_setHidden("schematicFullScreenReturnBtn", not _schematicFullScreenDockOpen)
    gdsGui_button_setHidden("schematicGearFullScreenBtn", not _schematicFullScreenDockOpen)
end

-- Captures the current control-position combination's element/wire colors as
-- a snapshot rule. If a snapshot already exists for this exact combination
-- with DIFFERENT colors, that's a contradiction: prompt before overwriting.
-- Otherwise, if the about-to-be-captured colors contain a provable
-- MISMATCH — a node/wire whose color contradicts the only source that can
-- possibly reach it, same flat-contradiction check _computeAiPanelStats'
-- own structuralColorMismatches runs AFTER the fact on an already-saved
-- snapshot, just run here BEFORE commit instead — warns and requires
-- confirmation rather than silently saving a provably-wrong color. Failing
-- that, if the combination has any genuinely-ambiguous, rule-uncovered
-- color showing right now, prompts to confirm those are correct before
-- committing them — capturing one as-is bakes its current guessed color in
-- exactly as if it had been hand-painted (gdsGui_schematic_resolveColor's
-- predictedColor tier is what prepareSnapshot already reads for an
-- unpainted node — there's no separate "confirmed" flag, so "capture as
-- shown" and "paint this exact same color first" produce byte-identical
-- snapshot data), which is exactly what lets a correct guess count as real
-- evidence without forcing a redundant repaint.
function captureSchematicSnapshot()
    -- Same guard as schematicContextButtonPressed above: don't clobber an
    -- in-progress ADD ELEMENT/CONTROL cascade (or any other open canvas
    -- menu) by opening the conflict-confirm menu out from under it.
    if gdsGui_schematic_isMenuOpen("mainCanvas") then return end
    local plan = gdsGui_schematic_prepareSnapshot("mainCanvas")
    if plan.hasConflict then
        _pendingSnapshotPlan = plan
        gdsGui_schematic_openMenu("mainCanvas", "CONFLICTS WITH EXISTING SNAPSHOT",
            {"OVERWRITE", "CANCEL"}, "schematicSnapshotConflictResolved", "schematicSnapshotConflictResolved", 1)
        return
    end

    local canvas = _findSchematicCanvas()
    -- Every powered node in the LIVE current combination whose displayed
    -- color is a genuinely-ambiguous, rule-uncovered guess (the same
    -- "confidence 0" case _aiColorAttributionConfidence flags), OR a
    -- provable single-source MISMATCH against the PLAN's own
    -- about-to-be-captured color. Mirrors _solveCurrentSchematic's own
    -- canvas.rules-aware branching and open-gate wire-anchor logic so
    -- neither list ever disagrees with what's actually on screen.
    local ambiguous, mismatches = {}, {}
    if canvas then
        local componentTypes = _buildComponentTypeMap(canvas)
        if next(componentTypes) ~= nil then
            local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))
            local sourceStates = _currentSourceStates(canvas, componentTypes)
            local gateStates = _currentGateStates(canvas, componentTypes)
            -- Relays as this capture paints them, so painting one into the
            -- other position (teaching it) isn't flagged as a mismatch.
            gateStates = _relays.addStates(canvas, graph, gateStates, sourceStates,
                _relays.statesFromPaint(canvas, plan.elements, plan.controls))

            local nodeStates
            if canvas.rules and next(canvas.rules) ~= nil then
                local rulesByGate = {}
                for gateId, rule in pairs(canvas.rules) do
                    if rule and (rule.status == "learned" or rule.status == "locked") and not gateStates[gateId] then
                        rulesByGate[gateId] = rule
                    end
                end
                nodeStates = ModelSolver.solveWithRules(graph, sourceStates, gateStates, rulesByGate).nodeStates
            else
                nodeStates = ModelSolver.solve(graph, sourceStates, gateStates)
            end

            local attribution = ModelSolver.solveSourceAttribution(graph, sourceStates, gateStates)
            local labelsById = _labelsByIdForCanvas(canvas)

            for id, state in pairs(nodeStates) do
                if state == ModelSolver.POWERED and _aiColorAttributionConfidence(canvas, attribution, nodeStates, id, gateStates, sourceStates) == 0 then
                    local contributorIds = {}
                    for sourceId in pairs(attribution[id] or {}) do table.insert(contributorIds, sourceId) end
                    table.sort(contributorIds)
                    local contributorLabels = {}
                    for _, sourceId in ipairs(contributorIds) do
                        table.insert(contributorLabels, labelsById[sourceId] or sourceId)
                    end
                    table.insert(ambiguous, (labelsById[id] or id) .. " (currently showing "
                        .. table.concat(contributorLabels, "/") .. "'s guess)")
                end
            end
            table.sort(ambiguous)

            local function colorsEqual(a, b)
                if not a or not b then return false end
                for i = 1, 3 do if math.abs((a[i] or 0) - (b[i] or 0)) > 0.02 then return false end end
                return true
            end
            -- nil when contributingIds isn't provably a single source
            -- (genuinely ambiguous, or that one source has no registered
            -- voltage to compare against) — left to the AMBIGUOUS check
            -- above instead, never flagged here as a flat contradiction.
            local function expectedColorAndSource(contributingIds)
                if not contributingIds or _isGenuinelyColorAmbiguous(canvas, contributingIds) then return nil end
                local onlySourceId
                for sourceId in pairs(contributingIds) do onlySourceId = sourceId end
                if not onlySourceId then return nil end
                local entity = _findSourceEntity(canvas, onlySourceId)
                if not (entity and entity.voltage) then return nil end
                return _colorForSource(canvas, entity, _currentMedium().style.powered), onlySourceId
            end

            for _, e in ipairs(canvas.elements) do
                -- An open relay's body reads gray (see _solveCurrentSchematic).
                local isOpenGate = componentTypes[e.id] == "gate" and gateStates[e.id] ~= "closed"
                if nodeStates[e.id] == ModelSolver.POWERED and not isOpenGate then
                    local expected, sourceId = expectedColorAndSource(attribution[e.id])
                    local painted = plan.elements[e.id]
                    if expected and painted and not colorsEqual(expected, painted) then
                        table.insert(mismatches, (labelsById[e.id] or e.id)
                            .. " (expected " .. (labelsById[sourceId] or sourceId) .. "'s color)")
                    end
                end
            end
            for _, c in ipairs(canvas.controls) do
                -- An open gate's or off source's own body always displays
                -- flat unpowered gray regardless of attribution (see
                -- _solveCurrentSchematic's own isOpenGate/isOffSource
                -- override) — checking it against its source's color would
                -- be a false positive, not a real contradiction.
                local isOpenGate = componentTypes[c.id] == "gate" and not _isActivePosition(c)
                local isOffSource = componentTypes[c.id] == "source" and not sourceStates[c.id]
                if nodeStates[c.id] == ModelSolver.POWERED and not isOpenGate and not isOffSource then
                    local expected, sourceId = expectedColorAndSource(attribution[c.id])
                    local painted = plan.controls[c.id]
                    if expected and painted and not colorsEqual(expected, painted) then
                        table.insert(mismatches, (labelsById[c.id] or c.id)
                            .. " (expected " .. (labelsById[sourceId] or sourceId) .. "'s color)")
                    end
                end
            end
            for _, w in ipairs(canvas.wires) do
                -- Same feeding-end rule as _solveCurrentSchematic's live wire loop.
                local anchorId = ModelSolver.wireFeed(graph, w.id, nodeStates, gateStates, sourceStates)
                local powered = anchorId and true or false
                if powered then
                    local expected, sourceId = expectedColorAndSource(attribution[anchorId])
                    local painted = plan.wires[w.id]
                    if expected and painted and not colorsEqual(expected, painted) then
                        table.insert(mismatches, (labelsById[w.id] or w.id)
                            .. " (expected " .. (labelsById[sourceId] or sourceId) .. "'s color)")
                    end
                end
            end
            table.sort(mismatches)
        end
    end

    if #mismatches > 0 then
        _pendingSnapshotPlan = plan
        gdsGui_schematic_openMenu("mainCanvas",
            "WARNING — contradicts the only possible source: " .. table.concat(mismatches, "; ")
                .. " — capture anyway, or cancel to fix the paint first",
            {"CAPTURE ANYWAY", "CANCEL"}, "schematicAmbiguousColorConfirmed", "schematicAmbiguousColorConfirmed", nil, 0.9)
        return
    end

    if #ambiguous > 0 then
        _pendingSnapshotPlan = plan
        gdsGui_schematic_openMenu("mainCanvas",
            "Capture as shown if correct, or cancel to repaint first",
            {"CAPTURE AS SHOWN", "CANCEL"}, "schematicAmbiguousColorConfirmed", "schematicAmbiguousColorConfirmed", nil, 0.9)
        return
    end

    gdsGui_schematic_commitSnapshot("mainCanvas", plan)
    _recomputeDeducedGateStates()
    _setSnapshotLabelText(gdsGui_schematic_countSnapshots("mainCanvas"))
    _requestSchematicSave()
    gdsGui_haptics_feedback("success")
    if appSettings.soundEnabled and singleChimeSound then love.audio.play(singleChimeSound) end
    _flagLockedRuleContradictionIfAny("mainCanvas")
end

-- Shared onSelect/onCancel for the conflict-confirm menu: cancel (tap outside,
-- or the CANCEL row) calls this with no selected option, which falls through
-- without committing.
function schematicSnapshotConflictResolved(canvasName, index, optionText)
    if optionText == "OVERWRITE" and _pendingSnapshotPlan then
        gdsGui_schematic_commitSnapshot(canvasName, _pendingSnapshotPlan)
        _recomputeDeducedGateStates()
        _setSnapshotLabelText(gdsGui_schematic_countSnapshots(canvasName))
        _requestSchematicSave()
        _flagLockedRuleContradictionIfAny(canvasName)
    end
    _pendingSnapshotPlan = nil
end

-- Shared by both the AMBIGUOUS and WARNING (structural mismatch) confirm
-- menus above — CAPTURE AS SHOWN/CAPTURE ANYWAY both commit the plan
-- exactly as prepareSnapshot already resolved it (see
-- captureSchematicSnapshot's own comment on why that's enough to count a
-- correct guess as real evidence, and why a mismatch still needs an
-- explicit override rather than being silently saved). CANCEL (or tapping
-- outside) falls through without committing either way, leaving the PAINT
-- tool as the way to fix/assert a different color instead.
function schematicAmbiguousColorConfirmed(canvasName, index, optionText)
    if (optionText == "CAPTURE AS SHOWN" or optionText == "CAPTURE ANYWAY") and _pendingSnapshotPlan then
        gdsGui_schematic_commitSnapshot(canvasName, _pendingSnapshotPlan)
        _recomputeDeducedGateStates()
        _setSnapshotLabelText(gdsGui_schematic_countSnapshots(canvasName))
        _requestSchematicSave()
        _flagLockedRuleContradictionIfAny(canvasName)
    end
    _pendingSnapshotPlan = nil
end

function schematicRuleContradictionDismissed() end

-- COMBINATION PREV/NEXT — steps to the next/previous control-position
-- combination (gdsGui_schematic_stepCombination), which also resets every
-- element/wire/control to the selectable gray color. Same "don't clobber an
-- in-progress canvas menu" guard as captureSchematicSnapshot above; the
-- buttons themselves are only active in design mode with 2+ combinations to
-- begin with (see the per-frame poll in love.update() below), but a guard
-- here too costs nothing and covers a press already in flight when a menu
-- opens.
function schematicCombPrevPressed()
    if gdsGui_schematic_isMenuOpen("mainCanvas") then return end
    gdsGui_schematic_pushUndo("mainCanvas")
    gdsGui_schematic_stepCombination("mainCanvas", -1)
    _applySolvedColorsToCurrentCombination()
    _requestSchematicSave()
end

function schematicCombNextPressed()
    if gdsGui_schematic_isMenuOpen("mainCanvas") then return end
    gdsGui_schematic_pushUndo("mainCanvas")
    gdsGui_schematic_stepCombination("mainCanvas", 1)
    _applySolvedColorsToCurrentCombination()
    _requestSchematicSave()
end

-- GATE RULES list row tapped — index maps back to _sortedGateIds' own
-- deterministic order (see that function's comment), RETURN steps back up
-- to DESIGN ACTIONS.
function schematicGateRulesListChosen(canvasName, index, optionText)
    if optionText == "RETURN" then
        _openDesignActionsMenu(canvasName)
        return
    end
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    local gateId = _sortedGateIds(canvas)[index]
    -- A bus tie's logic opens straight into its editable, scrollable grid.
    local relay = gateId and _relays.idSet(canvas)[gateId] and _findSourceEntity(canvas, gateId)
    if relay then
        _relays.openLogicGrid(canvas, relay, true)
    elseif gateId then
        _openGateRuleDetailMenu(canvasName, gateId)
    end
end

-- LOCK THIS RULE / RETURN from one gate's detail view — both reopen the
-- (now possibly refreshed) list rather than dropping all the way back to
-- DESIGN ACTIONS, so locking several gates in a row doesn't require
-- re-opening the menu from scratch each time.
function schematicGateRuleDetailChosen(canvasName, index, optionText)
    local canvas = _findSchematicCanvas()
    if optionText == "LOCK THIS RULE" and canvas and _relays.pendingRuleGateId then
        _lockGateRule(canvas, _relays.pendingRuleGateId)
        _requestSchematicSave()
    end
    _relays.pendingRuleGateId = nil
    if canvas then _openGateRulesListMenu(canvasName) end
end

function schematicGateRuleDetailCancelled()
    _relays.pendingRuleGateId = nil
end

-- ATTRIBUTION RULES list row tapped — index maps back to
-- _sortedAmbiguousNodeIds' own deterministic order, RETURN steps back up
-- to DESIGN ACTIONS. Same shape as schematicGateRulesListChosen above.
function schematicAttributionRulesListChosen(canvasName, index, optionText)
    if optionText == "RETURN" then
        _openDesignActionsMenu(canvasName)
        return
    end
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    local nodeId = _sortedAmbiguousNodeIds(canvas)[index]
    if nodeId then _openAttributionRuleDetailMenu(canvasName, nodeId) end
end

-- LOCK THIS RULE / RETURN from one node's detail view — same "reopen the
-- list, not DESIGN ACTIONS" shape as schematicGateRuleDetailChosen above.
function schematicAttributionRuleDetailChosen(canvasName, index, optionText)
    local canvas = _findSchematicCanvas()
    if optionText == "LOCK THIS RULE" and canvas and _pendingAttributionRuleNodeId then
        _lockAttributionRule(canvas, _pendingAttributionRuleNodeId)
        _requestSchematicSave()
    end
    _pendingAttributionRuleNodeId = nil
    if canvas then _openAttributionRulesListMenu(canvasName) end
end

function schematicAttributionRuleDetailCancelled()
    _pendingAttributionRuleNodeId = nil
end

function schematicElectricalColorsChosen(canvasName, index, optionText)
    if optionText == "POWERED COLOR" then
        gdsGui_schematic_openGenericColorPicker(canvasName,
            "POWERED COLOR (snapshots already painted in the old color will need repainting to keep being learned from)",
            "schematicPoweredColorChosen", nil)
    elseif optionText == "UNPOWERED COLOR" then
        gdsGui_schematic_openGenericColorPicker(canvasName,
            "UNPOWERED COLOR (snapshots already painted in the old color will need repainting to keep being learned from)",
            "schematicUnpoweredColorChosen", nil)
    elseif optionText == "PER-SOURCE SETTINGS" then
        _openPerSourceSettingsListMenu(canvasName)
    elseif optionText == "RETURN" then
        _openDesignActionsMenu(canvasName)
    end
end

-- PER-SOURCE SETTINGS list row tapped — index maps back to _sortedSourceIds'
-- own deterministic order, RETURN steps back up to ELECTRICAL COLORS.
function schematicPerSourceSettingsListChosen(canvasName, index, optionText)
    if optionText == "RETURN" then
        _openElectricalColorsMenu(canvasName)
        return
    end
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    local sourceId = _sortedSourceIds(canvas)[index]
    if sourceId then _openPerSourceSettingDetailMenu(canvasName, sourceId) end
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — SOURCE COLOR REGISTRATION: each source's own powered
-- color, stored on the source itself (entity.poweredColor — see
-- _colorForSource), so picking one never changes any other source, whatever
-- voltage it shares. Both placement (schematicElementPlacementExtraRows) and editing
-- (schematicElementPropertiesExtraRows/elementPropertiesRowSaved below)
-- collect this the exact same way, as one more mandatory row in their own
-- propertyGrid — there's no separate color-picker popup anywhere anymore.
-------------------------------------------------------------------------------

local function _resolveAndSaveSchematic()
    _requestSchematicSave()
    _applySolvedColorsToCurrentCombination()
end

-- Reverse of the registration above: "24V" (or "1500PSI", ... — see
-- _currentMedium's own magnitudeUnit) when elementId's CURRENTLY DISPLAYED
-- color or dashed color sequence (gdsGui_schematic_resolveColor/
-- resolveColorSequence — the exact same tiered
-- pendingColor/snapshot/predictedColor/default lookup the live canvas
-- itself paints with, so this can never disagree with what's actually on
-- screen) matches some source's own color, else nil — an unpowered element
-- (flat gray) reads as "no one sensed a magnitude to report," same as the
-- hook simply returning nothing. A color several sources share reads as the
-- highest of their voltages, same as _colorForPoweredNode's own pick. Past a
-- pressure regulator, or on a line an open relief valve is venting, each counts
-- for no more than its set pressure, and only
-- the sources that really reach the element count.
-- Formerly shown appended to the element edit menu's own title
-- (schematic_gdsGuiLib.lua's canvas.elementMenuTitleSuffix hook); now one of
-- the read-only rows schematicElementSensedValues below hands to the
-- PROPERTIES menu instead (canvas.elementSensedValues), alongside CURRENT.
function schematicElementSensedVoltage(canvasName, elementId)
    local canvas = _findSchematicCanvas()
    if not canvas then return nil end
    local shown = gdsGui_schematic_resolveColorSequence(canvasName, "element", elementId)
    if not shown then shown = { { gdsGui_schematic_resolveColor(canvasName, "element", elementId) } } end
    local limits = canvas._sourceLimits and canvas._sourceLimits[elementId]
    local highest
    for _, entities in ipairs({ canvas.elements, canvas.controls }) do
        for _, source in ipairs(entities) do
            local color = source.componentType == "source" and source.voltage and _colorForSource(canvas, source)
            local value = _fireBottle.psi(source)
            if color and limits then value = limits[source.id] and math.min(value, limits[source.id]) end
            if color and value and (not highest or value > highest) then
                for _, c in ipairs(shown) do
                    if math.abs(color[1] - c[1]) < 0.01 and math.abs(color[2] - c[2]) < 0.01
                       and math.abs(color[3] - c[3]) < 0.01 and math.abs((color[4] or 1) - (c[4] or 1)) < 0.01 then
                        highest = value
                    end
                end
            end
        end
    end
    if not highest then return nil end
    local entity = _findSourceEntity(canvas, elementId)
    return highest .. ((entity and entity.voltageType) or _currentMedium().magnitudeUnit or "V")
end

-- Current is not modeled anywhere yet (model/solver.lua's graph is a pure
-- powered/unpowered flood-fill — see its own header comment — with no
-- resistance/current arithmetic at all), so this always reads N/A for now.
-- Kept as its own named function (rather than inlining "nil" at the call
-- site below) so a future current model has a single, already-wired-in
-- place to plug its real per-element reading into — canvasName/elementId
-- are already threaded through, nothing else would need to change.
function schematicElementSensedCurrent(canvasName, elementId)
    return nil
end

-- canvas.elementSensedValues hook (schematic_gdsGuiLib.lua's
-- _openPropertiesMenu, wired up once in love.load()): the read-only VOLTAGE/
-- CURRENT rows shown above an element's own custom properties. Order here
-- is display order.
function schematicElementSensedValues(canvasName, elementId)
    local values = {
        { label = _currentMedium().magnitudeLabel or "VOLTAGE", value = schematicElementSensedVoltage(canvasName, elementId) },
    }
    -- A bus sets its load on its own slider in this same menu instead.
    local canvas = _findSchematicCanvas()
    local entity = canvas and _findSourceEntity(canvas, elementId)
    if not (entity and entity.spritePath == _BUS_SPRITE_PATH) then
        table.insert(values, { label = "CURRENT", value = schematicElementSensedCurrent(canvasName, elementId) })
    end
    return values
end

-- Standard rule-of-thumb fuel weights, used only by the display-layer GAL/
-- LITER-to-LBS conversion below -- model/fluid.lua itself has no notion of
-- fuel type or weight, just gallons. Global, not local: this file is
-- already at Lua's 200-top-level-local ceiling.
AVFUEL_LBS_PER_GAL = 6.0   -- 100LL avgas
JETFUEL_LBS_PER_GAL = 6.7  -- Jet-A
LITERS_PER_GALLON = 3.78541

-- gallons, formatted per appSettings.volumeUnit (GAL, the default, or
-- LITER) -- shared by _tankCenterText below and the control-mode tank
-- quick-view's own quantity row (schematic_gdsGuiLib.lua's
-- gdsGui_schematic_openElementControlRows, via _elementControlRows), so
-- the setting works consistently everywhere a tank's volume is shown.
function _tankVolumeText(gallons)
    if appSettings.volumeUnit == "LITER" then
        local liters = gallons * LITERS_PER_GALLON
        return string.format(liters >= 100 and "%.0f L" or "%.1f L", liters)
    end
    return string.format(gallons >= 100 and "%.0f GAL" or "%.1f GAL", gallons)
end

-- gallons, as a pounds-weight string, using appSettings.fuelType's density.
-- Weight is always shown in LBS regardless of appSettings.volumeUnit --
-- only the volume side has a GAL/LITER choice.
function _tankWeightText(gallons)
    local lbsPerGal = appSettings.fuelType == "JETFUEL" and JETFUEL_LBS_PER_GAL or AVFUEL_LBS_PER_GAL
    local lbs = gallons * lbsPerGal
    return string.format(lbs >= 100 and "%.0f LBS" or "%.1f LBS", lbs)
end

-- What a liquid tank's center label says, one reading a line: its quantity (left
-- out with no MAX CAPACITY to work it out from, and in gallons like model/fluid.lua
-- reads capacities), its level (nil reads as full, same as the schematic's fill)
-- and pressure, the "30PSI" schematicElementSensedVoltage gives, or nil for none.
-- A small tank drops lines from the end, so this order keeps the quantity longest:
-- it shows nowhere else, while the fill shows the level and the status text pressure.
function _tankCenterText(entity, sensedPressure, unit)
    local percent = entity.fillPercent or 100
    local lines = {}
    local capacity = tonumber(entity.tankMaxCapacity)
    if capacity and capacity > 0 then
        local gallons = capacity * percent / 100
        lines[#lines + 1] = _tankVolumeText(gallons)
    end
    lines[#lines + 1] = string.format("%.0f%%", percent)
    local value, suffix = (sensedPressure or ""):match("^(%-?[%d%.]+)(.*)$")
    lines[#lines + 1] = (value or "0") .. " " .. ((value and suffix) or unit)
    return table.concat(lines, "\n")
end

-- canvas.elementCenterText hook (schematic_gdsGuiLib.lua's _drawElement): the
-- label over every tank that stores liquid (see _holdsFluid), nothing on the rest.
function schematicElementCenterText(canvasName, elementId)
    local canvas = _findSchematicCanvas()
    local entity = canvas and _findSourceEntity(canvas, elementId)
    if not entity or not _holdsFluid(canvas, entity) then return nil end
    return _tankCenterText(entity, schematicElementSensedVoltage(canvasName, elementId),
        _currentMedium().magnitudeUnit or "PSI")
end

-- canvas.elementScreenText hook (schematic_gdsGuiLib.lua's _drawElement): a
-- PRESSURE GAUGE's digits, from the same reading its PROPERTIES menu shows.
function schematicElementScreenText(canvasName, elementId)
    return _pressureGauge.reading(schematicElementSensedVoltage(canvasName, elementId))
end

-- canvas.elementStatusText hook (schematic_gdsGuiLib.lua's _drawElement):
-- the on-canvas row-2 status text under an element's own label, same
-- sensed-voltage reading schematicElementSensedValues shows in the
-- PROPERTIES menu — nil (no second row at all) for anything without a
-- taught voltage, same as that menu's own "N/A" case resolves to nothing
-- here instead (a canvas label has no room for a literal "N/A").
function schematicElementStatusText(canvasName, elementId)
    local voltage = schematicElementSensedVoltage(canvasName, elementId)
    local canvas = _findSchematicCanvas()
    local entity = canvas and _findSourceEntity(canvas, elementId)
    if entity and entity.spritePath == _BUS_SPRITE_PATH then
        return (voltage and (voltage .. "  ") or "") .. _busLoadText(entity)
    end
    if entity and entity.spritePath == _pressureGauge.BODY then return nil end -- it's on the screen
    if entity and entity.spritePath == _fireBottle.BODY and entity.fillPercent == 0 then return "EMPTY" end
    if entity and entity.spritePath == _thermalDisc.VENTING_BODY then return "VENTING" .. (voltage and ("  " .. voltage) or "") end
    if entity and entity.spritePath == _thermalDisc.BLOWN_BODY then return "BLOWN" end
    if entity and entity.spritePath == _fireDetector.FIRE_BODY then return "FIRE" end
    if entity and entity.spritePath == _regulator.BODY then
        local set = _regulator.setPsi(entity)
        return set == 0 and "CLOSED" or voltage or string.format("SET %.0fPSI", set)
    end
    if entity and entity.spritePath == _relief.OPEN_BODY then return "VENTING" .. (voltage and ("  " .. voltage) or "") end
    if entity and _cabin.isController(entity) then
        return canvas.mode == "control" and string.format("%s %.0fFT", entity.cabinDump and "DUMP" or "CABIN", _cabin.alt(entity)) or nil
    end
    return voltage
end

-- A source's own TYPE (VDC/VAC, ELECTRICAL only) + magnitude NUMBER rows,
-- shared by both the element-placement grid's own extra-rows hook
-- (schematicElementPlacementExtraRows below) and the PROPERTIES-menu edit
-- flow (schematicElementPropertiesExtraRows below) so a source's nominal
-- values are always collected the same way, in the same gdsGui_schematic_
-- openPropertyGrid-style grid, whether at creation or edited afterward.
-- entity (optional): an already-placed source to pre-fill from — nil for a
-- freshly-placed one with nothing to show yet. target = "field" on both
-- rows tells whoever applies them (_applyPlacementExtraRows in the library
-- for placement, or its generic "field" branch in gdsGui_schematic_
-- internal_onPropertiesSaved for editing) to write straight onto the
-- entity (.voltageType/.voltage) rather than into its .properties list.
function _sourceTypeVoltageRows(entity)
    local rows = {}
    if _mediumUsesVoltageType() then
        table.insert(rows, { key = "voltageType", label = "TYPE", target = "field",
            value = (entity and entity.voltageType) or "", choices = { "VDC", "VAC" } })
    end
    local label = _currentMedium().magnitudeLabel or "VOLTAGE"
    table.insert(rows, { key = "voltage", label = label, target = "field", numeric = true, numericOnly = true,
        value = (entity and entity.voltage and tostring(entity.voltage)) or "" })
    return rows
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — NEW ELEMENT/CONTROL PLACEMENT: every placement (tap-to-
-- place — see schematic_gdsGuiLib.lua's _openElementPlacementGrid) now opens
-- one grid for NAME plus whatever else this item needs: a "source" item's
-- TYPE/VOLTAGE here (canvas.elementPlacementExtraRows), or a plain
-- element's own catalog defaultPropertyKeys (handled entirely by the
-- library itself — nothing app-specific to add for those). Required, since
-- a source with no magnitude can never get an automatic powered color of
-- its own (see _colorForPoweredNode's defaultColor fallback).
-------------------------------------------------------------------------------

-- Shared by both POWERED COLOR rows below (placement and PROPERTIES-edit) —
-- a propertyGrid swatch row needs its choices (names) and swatchColors
-- (the matching actual colors, parallel array) built together, since the
-- grid itself only ever draws whatever colors it's handed (schematic_
-- gdsGuiLib.lua's own row.swatchColors comment).
function _colorPaletteNamesAndSwatches()
    local names = gdsGui_schematic_getColorPaletteNames()
    local swatches = {}
    for i, name in ipairs(names) do swatches[i] = gdsGui_schematic_colorForPaletteName(name) end
    return names, swatches
end

-- GROUND SWITCH DEPENDENT: a plain ON/OFF choice row, shared by both the
-- placement grid and the PROPERTIES-edit grid below, offered on EVERY
-- element/control (not just sources) — whether its own color/state should
-- be taught/predicted separately for each GEAR position (ON GROUND vs
-- AIRBORNE) rather than the same regardless of it. Stored straight onto
-- the entity as entity.groundDependent, the literal string "ON"/"OFF" (same
-- plain-string-field convention entity.voltageType already uses for VDC/
-- VAC) — target == "field" writes it there with no library changes needed.
-- Toggling it on/off (schematicElementPlacementConfigured/
-- ElementPropertiesSaved below, via _relays.syncGearControl) is what
-- actually adds/removes the hidden GEAR control that puts GEAR into every
-- snapshot's own combination — see that section's own header comment.
function _groundDependentRow(entity)
    return { key = "groundDependent", label = "GROUND SWITCH DEPENDENT", target = "field",
        choices = { "OFF", "ON" }, value = (entity and entity.groundDependent) or "OFF" }
end

-- Whether entity stores liquid that can run out: an element-kind source in a
-- piped liquid system (a FUEL TANK, an ACCUMULATOR). Pumps are controls.
function _holdsFluid(canvas, entity)
    return canvas.connectorNoun == "PIPE" and entity.componentType == "source" and entity.shapeType ~= nil
end

-- Tanks used to be placed with a plain QUANTITY property, which would show as a
-- second, unlinked QUANTITY box right beside the real one in _tankRows. It has no
-- capacity to be a fraction of, so its value can't carry over to the level.
function schematicDropOldTankQuantity(entity)
    for i = #(entity.properties or {}), 1, -1 do
        local prop = entity.properties[i]
        if type(prop) == "table" and type(prop.key) == "string" and prop.key:upper() == "QUANTITY" then table.remove(entity.properties, i) end
    end
end

-- A fuel tank's own rows, shown both when it's created and in its PROPERTIES
-- menu; entity is nil for a tank that doesn't exist yet. LEVEL and QUANTITY are
-- two ways to set the one stored value, entity.fillPercent (which the schematic
-- paints; see _shapePoly.levelLineY): moving the slider recalculates the
-- quantity, typing a quantity moves the slider. QUANTITY needs a MAX CAPACITY to
-- be a fraction of, so it takes no typing until there is one, and it stops at
-- full. It isn't stored itself, so its target is one the save hook ignores
-- (schematicElementPropertiesRowSaved). A tank nobody's set reads as full.
function _tankRows(entity)
    local capacityRow = { key = "tankMaxCapacity", label = "MAX CAPACITY", target = "field", numeric = true, numericOnly = true,
        value = tostring(entity and entity.tankMaxCapacity or "") }
    local levelRow = { key = "fillPercent", label = "LEVEL", target = "field", numeric = true,
        value = string.format("%.12g", entity and entity.fillPercent or 100),
        slider = { min = 0, max = 100, unit = "%", format = "%.0f" } }
    local quantityRow = { key = "tankQuantity", label = "QUANTITY", target = "derived", numericOnly = true, value = "" }
    local function quantityFromLevel()
        local capacity = tonumber(capacityRow.value)
        local quantity = capacity and math.floor(capacity * tonumber(levelRow.value) / 100 * 10 + 0.5) / 10
        quantityRow.value = quantity and string.format("%g", quantity) or ""
    end
    capacityRow.onChange = quantityFromLevel
    levelRow.onChange = quantityFromLevel
    quantityRow.onChange = function()
        local capacity = tonumber(capacityRow.value)
        if not capacity or capacity <= 0 then
            quantityRow.value = ""
            return
        end
        local quantity = tonumber(quantityRow.value)
        if not quantity then return end
        if quantity > capacity then
            quantity = capacity
            quantityRow.value = string.format("%g", capacity)
        end
        levelRow.value = string.format("%.12g", quantity / capacity * 100)
    end
    quantityFromLevel()
    return { capacityRow, levelRow, quantityRow }
end

-- gdsGui_schematic_openElementControlRows' own callback (registered once
-- in love.load() via gdsGui_schematic_setElementControlRowsCallback): a
-- fluid tank's, regulator's, fire bottle's, thermal disc's or fire detector's control-mode quick view -- nil for anything else, so
-- tapping a plain valve/manifold/check-valve in control mode still does
-- nothing, same as today. Unlike _tankRows' own LEVEL/QUANTITY rows
-- (design mode's PROPERTIES menu, only actually applied if/when SAVE is
-- tapped), this one commits the instant the slider moves and there's
-- nothing left to do on close -- same "not undoable, same as any other
-- instrument interaction" convention gdsGui_schematic_setControlPosition
-- already uses for a control's own tap in control mode.
function _elementControlRows(canvasName, elementId)
    local canvas = _findSchematicCanvas()
    if not canvas or canvas.name ~= canvasName then return nil end
    local entity = _findSourceEntity(canvas, elementId)
    if entity and entity.spritePath == _regulator.BODY then
        local setRow = { key = "regulatorSetPsi", label = "SET", target = "field", numeric = true,
            value = string.format("%.0f", _regulator.setPsi(entity)),
            slider = { min = 0, max = _regulator.maxPsi(entity), unit = "PSI", format = "%.0f" } }
        local outletRow = { key = "elementControlOutlet", label = "OUTLET", target = "derived", value = "" }
        local function showOutlet()
            outletRow.value = _regulator.setPsi(entity) == 0 and "CLOSED"
                or schematicElementSensedVoltage(canvasName, elementId) or "NO PRESSURE"
        end
        setRow.onChange = function()
            entity.regulatorSetPsi = tonumber(setRow.value) or entity.regulatorSetPsi
            _applySolvedColorsToCurrentCombination()
            showOutlet()
            _requestSchematicSave()
        end
        showOutlet()
        return { setRow, outletRow }
    end
    if entity and entity.spritePath == _fireBottle.BODY then return _fireBottle.controlRows(canvas, entity) end
    if entity and _cabin.isController(entity) then return _cabin.controlRows(canvas, entity) end
    if entity and _thermalDisc.isDisc(entity) then return _thermalDisc.controlRows(entity) end
    if entity and _fireDetector.isDetector(entity) then return _fireDetector.controlRows(entity) end
    if not entity or not _holdsFluid(canvas, entity) then return nil end
    local capacity = tonumber(entity.tankMaxCapacity)
    if not capacity or capacity <= 0 then return nil end
    local levelRow = { key = "fillPercent", label = "LEVEL", target = "field", numeric = true,
        value = string.format("%.12g", entity.fillPercent or 100),
        slider = { min = 0, max = 100, unit = "%", format = "%.0f" } }
    local quantityRow = { key = "elementControlQuantity", label = "QUANTITY", target = "derived", value = "" }
    local function applyLevel()
        entity.fillPercent = tonumber(levelRow.value) or entity.fillPercent or 100
        local gallons = capacity * entity.fillPercent / 100
        quantityRow.value = _tankVolumeText(gallons) .. " / " .. _tankWeightText(gallons)
        _requestSchematicSave()
    end
    levelRow.onChange = applyLevel
    applyLevel()
    return { levelRow, quantityRow }
end

-- canvas.elementPlacementExtraRows hook (wired up once in love.load()):
-- called right after NAME while building that one unified placement grid.
-- GROUND SWITCH DEPENDENT always shows (every item gets one); TYPE/VOLTAGE/
-- POWERED COLOR (same swatch row schematicElementPropertiesExtraRows below
-- shows when editing) only for a "source" item, right after it — mandatory
-- same as every other row here (_openElementPlacementGrid's own
-- requireAll), so a source can no longer be created without its own
-- explicit color pick, applied via _applyPlacementExtraRows/
-- elementPropertiesRowSaved below, same as editing an existing source's
-- color ever does. POWERED COLOR starts blank — unlike the edit-time row,
-- there's no live entity yet whose own color could be looked up and
-- pre-selected.
function schematicElementPlacementExtraRows(canvasName, componentType, pending)
    local rows = { _groundDependentRow(nil) }
    if componentType == "source" then
        for _, r in ipairs(_sourceTypeVoltageRows(nil)) do table.insert(rows, r) end
        local names, swatches = _colorPaletteNamesAndSwatches()
        table.insert(rows, { key = "poweredColor", label = "POWERED COLOR", target = "voltageColor",
            choices = names, swatchColors = swatches, value = "" })
    end
    local canvas = _findSchematicCanvas()
    if canvas and pending and _holdsFluid(canvas, pending) then
        for _, r in ipairs(_tankRows(nil)) do table.insert(rows, r) end
    end
    -- Same structural MANIFOLD/FUEL MANIFOLD signature
    -- schematicElementPlacementConfigured below matches to actually build
    -- the graphic from this row's own answer — see its own comment on why
    -- that's by shape/role rather than by _MANIFOLD_TERMINALS reference
    -- (pending here is still the uncommitted, uncopied table, so that
    -- reference check WOULD work at this point, but matching it the one
    -- consistent way everywhere is less to get wrong later).
    if pending and pending.componentType == "path" and pending.shapeType == "rect" and not pending.spritePath then
        table.insert(rows, _manifoldPortCountRow(nil))
    end
    if pending and pending.spritePath == _regulator.BODY then table.insert(rows, _regulator.maxRow(nil)) end
    if pending and _cabin.isController(pending) then
        for _, r in ipairs(_cabin.limitRows(nil)) do table.insert(rows, r) end
    end
    if pending and pending.spritePath == _relief.BODY then table.insert(rows, _relief.psiRow(nil)) end
    return rows
end

-- canvas.elementPlacementConfigured hook: fired once every row from the
-- placement grid above (GROUND SWITCH DEPENDENT, TYPE/VOLTAGE/POWERED COLOR
-- if this was a source, and any default properties) has actually been
-- written onto the brand new element/control — the POWERED COLOR row's own
-- value already landed in entity.poweredColor by then
-- (_applyPlacementExtraRows calls elementPropertiesRowSaved inline, in row
-- order, so VOLTAGE is on the entity before POWERED COLOR's own hook ever
-- runs). Re-syncs the hidden GEAR control in case GROUND SWITCH DEPENDENT
-- just turned itself on for the very first time on this canvas, and flags a
-- bus tie's logic as possibly needing a new row for a brand new voltage.
-- Also where a freshly placed MANIFOLD gets its actual "tube-like splits"
-- graphic (_manifoldShapeAndTerminals) built from the OUTFLOW PORTS count
-- the pilot just answered on the placement grid (_manifoldPortCountRow,
-- landed on entity.manifoldPortCount by the grid's own target = "field"
-- auto-write) — addElement itself has no shapePoints parameter (an element
-- only ever gets one by being reshaped by hand, or loaded from a save that
-- already has one — see _convertLegacySchematicSystem's own shapeRows
-- conversion), so it's set here instead, right after it lands on the
-- canvas with no shape of its own yet. Matched structurally (not by
-- comparing newEl.terminals against _MANIFOLD_TERMINALS directly —
-- armElementPlacement's own commit deep-copies whatever terminals table the
-- catalog handed it, so that table is never actually the same one) — same
-- componentType "path" + shapeType "rect" + no sprite signature
-- _convertLegacySchematicSystem's own MANIFOLD fix uses to find existing
-- ones, which only ever matches a MANIFOLD/FUEL MANIFOLD either catalog
-- offers (BUS's own "path" rect always has a spritePath; DUCT's is a BLEED
-- AIR item, unreachable from whichever system is actually open when this
-- placement just happened).
function schematicElementPlacementConfigured(canvasName, elementId)
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    local newEl = _findSourceEntity(canvas, elementId)
    if newEl and newEl.componentType == "path" and newEl.shapeType == "rect"
       and not newEl.spritePath and not newEl.shapePoints then
        local gridRows, terminals, cols, rows, pipeRoutes = _manifoldShapeAndTerminals(tonumber(newEl.manifoldPortCount))
        -- The generated shape's own grid footprint (cols x rows) replaces
        -- whatever default gridW/gridH the catalog entry placed it at —
        -- unlike every other catalog item, a MANIFOLD's real size depends
        -- on n, decided only just now. Re-centered on where it was actually
        -- placed (its OLD center, from its OLD w/h) rather than left
        -- growing only right/down from its existing top-left corner, so it
        -- doesn't visibly jump away from the tap that placed it.
        local oldCenterX, oldCenterY = newEl.x + newEl.w / 2, newEl.y + newEl.h / 2
        local newW, newH = gdsGui_schematic_gridUnitsToFrac(canvasName, cols, rows)
        newEl.w, newEl.h = newW, newH
        newEl.x, newEl.y = oldCenterX - newW / 2, oldCenterY - newH / 2
        newEl.shapePoints = _shapePoly.pointsFromRows(gridRows)
        newEl.terminals = terminals
        newEl.pipeRoutes = pipeRoutes
        newEl.shapeType = "pipeTree"
    end
    _relays.syncGearControl(canvas)
    local entity = _findSourceEntity(canvas, elementId)
    if entity and entity.voltage then _relays.checkLogic = true end
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — PROPERTIES MENU > TYPE/VOLTAGE/POWERED COLOR: a
-- source's own TYPE/VOLTAGE/POWERED COLOR, shown as the same rows — same
-- order, same pre-fill behavior — the placement grid collects when that
-- source is first created (schematicElementPlacementExtraRows above), just
-- appended here instead to whatever custom properties it already has
-- (schematic_gdsGuiLib.lua's canvas.elementPropertiesExtraRows/
-- elementPropertiesRowSaved hooks) — the element/control edit menu's own
-- PROPERTIES button is now THE one place either creating or editing a
-- source ever collects these, no second/separate grid anywhere.
-------------------------------------------------------------------------------

-- canvas.elementPropertiesExtraRows hook: GROUND SWITCH DEPENDENT always
-- shows, pre-filled from entity.groundDependent (every element/control has
-- one); TYPE/VOLTAGE/POWERED COLOR only for an actual source
-- (entity.componentType == "source") — NOT gated on whether VOLTAGE happens
-- to be set yet, since that's exactly one of the rows this returns.
-- POWERED COLOR's own value is the palette NAME matching this source's own
-- color right now (see _colorForSource; blank if it has none, OR if VOLTAGE
-- itself isn't set yet).
function schematicElementPropertiesExtraRows(canvasName, elementId)
    local canvas = _findSchematicCanvas()
    local entity = canvas and _findSourceEntity(canvas, elementId)
    if not entity then return nil end
    local rows = { _groundDependentRow(entity) }
    if entity.componentType == "source" then
        for _, r in ipairs(_sourceTypeVoltageRows(entity)) do table.insert(rows, r) end
        local currentColor = entity.voltage and _colorForSource(canvas, entity)
        local names, swatches = _colorPaletteNamesAndSwatches()
        table.insert(rows, { key = "poweredColor", label = "POWERED COLOR", target = "voltageColor",
            choices = names, swatchColors = swatches,
            value = gdsGui_schematic_colorPaletteNameForColor(currentColor) or "" })
    end
    if _holdsFluid(canvas, entity) then
        for _, r in ipairs(_tankRows(entity)) do table.insert(rows, r) end
    end
    if entity.spritePath == _regulator.BODY then table.insert(rows, _regulator.maxRow(entity)) end
    if _cabin.isController(entity) then
        for _, r in ipairs(_cabin.limitRows(entity)) do table.insert(rows, r) end
    end
    if _relief.isRelief(entity) then table.insert(rows, _relief.psiRow(entity)) end
    if _fireLight.linkKind(entity) then
        for _, r in ipairs(_fireLight.linkRows(canvas, entity)) do table.insert(rows, r) end
    end
    if entity.spritePath == _BUS_SPRITE_PATH then
        -- A CURRENT property hand-added to an older bus: the loads below
        -- replace it, and the library only strips a label it shows as sensed.
        for i = #(entity.properties or {}), 1, -1 do
            if entity.properties[i].key:upper() == "CURRENT" then table.remove(entity.properties, i) end
        end
        -- One tappable row per existing load (name as the label, its own
        -- amperage as the chip — tap either to open EDIT LOAD, same grid
        -- the catalog's LIGHT/MOTOR/HEATER shortcuts use, with DELETE
        -- available there too — see _openLoadPropertiesGrid), then a green
        -- "+" row to start a new one. Replaces the single busLoadAmps
        -- slider this menu used to show (still summed into _busLoadText
        -- for a bus saved before loads had their own list).
        for i, load in ipairs(entity.loads or {}) do
            table.insert(rows, { key = "__load" .. i, label = load.name or "", value = "",
                choices = { string.format("%gA", load.amps or 0) },
                onChange = function() _openLoadPropertiesGrid(canvasName, elementId, i) end })
        end
        table.insert(rows, { key = "__addLoad", label = "", value = "", choices = { "+ ADD LOAD" },
            buttonColors = { {0.15, 0.7, 0.3, 1} },
            onChange = function() _openLoadPropertiesGrid(canvasName, elementId) end })
    end
    return rows
end

-- canvas.elementPropertiesRowSaved hook: fired once per saved row whose
-- target the library itself doesn't know how to write (i.e. not "field"):
-- a fire warning light's or test switch's links, and the POWERED COLOR row above.
-- For that one, stores the picked color on this one source, leaving every other source
-- alone, then resolves/saves same as every other color-registration path
-- here.
function schematicElementPropertiesRowSaved(canvasName, elementId, row)
    local canvas = _findSchematicCanvas()
    local entity = canvas and _findSourceEntity(canvas, elementId)
    if row.target == "fireLink" then
        if entity and _fireLight.linkKind(entity) then _fireLight.setLink(canvas, entity, row.key, row.value == "LINKED") end
        return
    end
    if row.target ~= "voltageColor" then return end
    local color = row.value and row.value ~= "" and gdsGui_schematic_colorForPaletteName(row.value)
    if not entity or not entity.voltage or not color then return end
    entity.poweredColor = color
    _resolveAndSaveSchematic()
end

-- canvas.elementPropertiesSaved hook: fired once every row from the
-- PROPERTIES grid above (GROUND SWITCH DEPENDENT, TYPE/VOLTAGE/POWERED
-- COLOR if this was a source, plus any custom properties) has actually
-- been written back onto the entity — the editing-flow sibling of
-- schematicElementPlacementConfigured above. Re-syncs the hidden GEAR
-- control (GROUND SWITCH DEPENDENT may have just flipped on or off) and
-- re-flags a bus tie's logic as possibly needing a new row, same as
-- placement does, in case VOLTAGE itself just changed; harmless to also
-- fire for a source whose VOLTAGE didn't actually change, or for anything
-- that isn't a source at all (entity.voltage is nil either way).
function schematicElementPropertiesSaved(canvasName, elementId)
    local canvas = _findSchematicCanvas()
    if not canvas then return end
    _relays.syncGearControl(canvas)
    local entity = _findSourceEntity(canvas, elementId)
    if entity and entity.voltage then _relays.checkLogic = true end
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC — PER-SOURCE SETTINGS > VOLTAGE: editing an existing
-- source's TYPE/VOLTAGE after the fact. This now opens the exact same
-- PROPERTIES grid its own element/control edit menu's PROPERTIES button
-- does (gdsGui_schematic_openPropertiesMenu) — TYPE/VOLTAGE are just more
-- rows in that one grid now (schematicElementPropertiesExtraRows), right
-- alongside POWERED COLOR and any custom properties, rather than a second,
-- separate VOLTAGE-only grid duplicating what PROPERTIES already collects.
-------------------------------------------------------------------------------

function schematicPerSourceSettingDetailChosen(canvasName, index, optionText)
    if optionText == (_currentMedium().magnitudeLabel or "VOLTAGE") and _pendingPerSourceTargetId then
        local targetId = _pendingPerSourceTargetId
        _pendingPerSourceTargetId = nil
        gdsGui_schematic_openPropertiesMenu(canvasName, targetId)
        return
    elseif optionText == "RETURN" then
        _pendingPerSourceTargetId = nil
        _openPerSourceSettingsListMenu(canvasName)
        return
    end
    _pendingPerSourceTargetId = nil
end

function schematicPerSourceSettingDetailCancelled()
    _pendingPerSourceTargetId = nil
end

-- SET BUS TIE LOGIC grid (see _relays.openLogicGrid): a pick on one row is
-- copied to its mirror-image row, so the two can never disagree.
function schematicRelayLogicChanged(canvasName, rowIndex, choiceIndex)
    local row = _relays.editing and _relays.editing.rows[rowIndex]
    if row and row.mirror then row.mirror.choice = choiceIndex end
end

function schematicRelayLogicSaved(canvasName)
    local editing = _relays.editing
    _relays.editing = nil
    local canvas = _findSchematicCanvas()
    local relay = canvas and editing and _findSourceEntity(canvas, editing.relayId)
    if not relay then return end
    relay.relayLogic = {}
    for _, row in ipairs(editing.rows) do
        relay.relayLogic[row.key] = (row.choice == 2) and "closed" or "open"
    end
    schematicCanvasChanged()
    if editing.fromGateRules then _openGateRulesListMenu(canvasName) end
end

-- Mandatory opens (fromGateRules nil — see love.update()'s own checkLogic
-- poll) just close back to whatever was already on screen — nothing got
-- saved, so checkLogic stays false until some later event re-flags it (same
-- "ask again next time" reasoning as openLogicGrid's own comment above).
-- SAVE's own fromGateRules check (schematicRelayLogicSaved below) does the
-- same return-to-the-list-or-not split.
function schematicRelayLogicCancelled(canvasName)
    local editing = _relays.editing
    _relays.editing = nil
    if editing and editing.fromGateRules then _openGateRulesListMenu(canvasName) end
end

-- Only a freshly-placed relay (BUS TIE) needs this hook at all now — a
-- source's TYPE/VOLTAGE and any plain element's defaultProperties are
-- collected up front by the unified placement grid itself (see
-- schematicElementPlacementExtraRows/Configured above), not chased down
-- afterward the way they used to be.
function schematicSourceElementPlaced(canvasName, kind, newId, componentType)
    -- A freshly-placed relay (BUS TIE) gets its command switch: placed above
    -- it and wired from the switch's own terminal to the relay's signal
    -- terminal — only this once, at creation; afterwards it's an ordinary
    -- wire the user can delete or redraw.
    local canvas = _findSchematicCanvas()
    local relay = canvas and componentType == "gate" and _findSourceEntity(canvas, newId)
    local signalIndex = relay and _relays.signalTerminal(relay)
    if not signalIndex then return end
    local switchId = gdsGui_schematic_addLinkedControl(canvasName, newId, signalIndex, 4, "SWITCH", (relay.label or newId) .. " SW",
        { "OPEN", "CLOSED" }, { "Sprites/control_tieSwitchOpen.png", "Sprites/control_tieSwitchClosed.png" }, 2, nil,
        { { x = 0.014, y = 0.426, exitX = 0, exitY = 1 } }, 1)
    local switch = switchId and _findSourceEntity(canvas, switchId)
    if switch then switch.relayOf = newId end
    _relays.syncGearControl(canvas)
    -- The placement's own change notice fired before the switch existed;
    -- this one also flags the new relay's logic as missing, so the SET
    -- LOGIC grid opens next (see _relays.checkLogic).
    schematicCanvasChanged()
end

-- Both callbacks below: the CURRENT medium's own .style is the ONE table
-- both _solveCurrentSchematic (forward prediction) and _stateForColor
-- (backward deduction, see model/learner.lua) read — overwriting one entry
-- here keeps paint/predict/deduce all using the same color from this point
-- forward, with no separate "teach it" step. Re-solving and re-deducing
-- immediately (rather than waiting for the next snapshot/combination
-- change) means the canvas reflects the new color right away, including
-- for any gate whose rule depended on evidence that's about to stop
-- matching (see this section's own comment above _openElectricalColorsMenu).
-- Resolved via _currentMedium() rather than ELECTRICAL_MEDIUM directly —
-- today this menu only ever opens for an ELECTRICAL system (see its own
-- "ELECTRICAL COLORS" gate above _openElectricalColorsMenu), so the two
-- are the same object in practice, but a future medium's own color-override
-- menu can reuse these two callbacks unchanged.
-- Powered parts of an ELECTRICAL schematic glow (gdsGui_schematic_setGlow):
-- every color except this medium's unpowered gray. Other media stay flat.
-- Re-run whenever the system or its unpowered color changes.
--
-- Gated on the CURRENT SYSTEM's own systemType being "ELECTRICAL" directly
-- -- not on "medium == ELECTRICAL_MEDIUM", which _currentMedium() also
-- returns for a system whose systemType has no registered medium at all
-- (e.g. PRESSURIZATION, which never got its own model/media/*.lua -- see
-- that function's own fallback comment). That fallback exists so an
-- unmodeled system's solve/display calls still get SOME style table rather
-- than crashing, but it was never meant to also opt an unrelated system
-- into the powered-glow shader pass, which is real GPU work paid every
-- frame on every unmodeled system's canvas for nothing.
function schematicRefreshGlow()
    local sys = schematicStore and _findSystem(schematicStore.currentSystemId)
    local medium = _currentMedium()
    gdsGui_schematic_setGlow("mainCanvas", sys ~= nil and sys.systemType == "ELECTRICAL", { medium.style.unpowered })
end

-- The cabin-altitude rate (fpm) this canvas' CONTROLLER is set to, or nil if
-- there's none placed. Its altitude is deliberately not read here: it's a
-- setpoint, not a tempo, and the flow table only ever asks for a pace.
function _pressurizationControllerRateFPM(canvas)
    local controller = canvas and canvas.elements and _cabin.controller(canvas)
    return controller and _cabin.setRate(controller) or nil
end

-- Re-derives mainCanvas' own flowStyle.speedPxPerSec from the live RATE
-- above, for a PRESSURIZATION system only (same explicit systemType ==
-- "PRESSURIZATION" gate schematicRefreshGlow's own comment explains for
-- ELECTRICAL -- _currentMedium()'s nil-systemType fallback is irrelevant
-- either way, since a system with no medium of its own has no flow table to
-- override in the first place). A no-op for every other system, so calling
-- this from schematicCanvasChanged (below) costs nothing on an ELECTRICAL/
-- HYDRAULIC/FUEL/PNEUMATICS canvas. Only speedPxPerSec is recomputed --
-- bandPx/alpha/wiggle* all stay exactly model/media/pressurization.lua's
-- own flow table (there is no wiggle* on PRESSURIZATION's -- see its own
-- comment), so this never risks drifting that table's other fields out of
-- sync with a second copy of them here.
--
-- |RATE| up to 2000fpm (a brisk cabin climb/descent) linearly maps the
-- shimmer's base 16px/s up to 40px/s at and above that -- a system with no
-- CONTROLLER yet, or one left blank, just keeps the medium's own unmodified
-- 16px/s fallback (tonumber(nil) is nil, ends the whole expression nil,
-- `or` falls through to it) rather than reading as broken or frozen.
function _refreshPressurizationFlowPace()
    local sys = schematicStore and _findSystem(schematicStore.currentSystemId)
    if not sys or sys.systemType ~= "PRESSURIZATION" then return end
    local medium = _currentMedium()
    local canvas = _findSchematicCanvas()
    local rate = _pressurizationControllerRateFPM(canvas)
    local speed = rate and (medium.flow.speedPxPerSec + math.min(math.abs(rate), 2000) / 2000 * 24)
    gdsGui_schematic_setFlowStyle("mainCanvas", {
        kind = medium.flow.kind, bandPx = medium.flow.bandPx, alpha = medium.flow.alpha,
        speedPxPerSec = speed or medium.flow.speedPxPerSec })
end

function schematicPoweredColorChosen(canvasName, index)
    local color = gdsGui_schematic_getColorPaletteEntry(index)
    if not color then return end
    _currentMedium().style.powered = color
    appSettings.electricalPoweredColor = color
    _saveAppSettings()
    _recomputeDeducedGateStates()
    _applySolvedColorsToCurrentCombination()
end

function schematicUnpoweredColorChosen(canvasName, index)
    local color = gdsGui_schematic_getColorPaletteEntry(index)
    if not color then return end
    _currentMedium().style.unpowered = color
    appSettings.electricalUnpoweredColor = color
    _saveAppSettings()
    schematicRefreshGlow()
    _recomputeDeducedGateStates()
    _applySolvedColorsToCurrentCombination()
end

-------------------------------------------------------------------------------
-- SYSTEM SCHEMATIC TEST HELPERS
-- Each builds its own throwaway canvas so these are independent of the real
-- "mainCanvas" built in love.load(). Return values are kept to primitives
-- (numbers/strings/booleans) to match this app's existing test-harness
-- convention of comparing flattened values, not tables, by equality.
-------------------------------------------------------------------------------

function schematicGetColorPaletteEntryTest()
    local color, name = gdsGui_schematic_getColorPaletteEntry(3) -- GREEN, per _COLOR_PALETTE's own order
    return color[1], color[2], color[3], name
end

-- model/media/registry.lua round-trip, plus _currentMedium()'s own
-- fallback (see that function's comment): no system open yet
-- (schematicStore.currentSystemId unset, same as every other test here)
-- must still resolve to ELECTRICAL_MEDIUM, exactly the unconditional
-- default this app had before the registry existed. Doesn't exercise the
-- systemType-match branch itself -- that needs a real aircraft/system
-- fixture in schematicStore, left for whenever a second medium is actually
-- wired into a real system rather than faked here.
function mediaRegistryCurrentMediumTest()
    local fallbackIsElectrical = _currentMedium() == ELECTRICAL_MEDIUM

    local registry = require("model.media.registry")
    local fakeMedium = { name = "TEST_MEDIUM", style = { unpowered = { 0, 0, 0, 1 }, powered = { 1, 1, 1, 1 } } }
    registry.register("TEST_MEDIUM", fakeMedium)
    local registryRoundTrips = registry.get("TEST_MEDIUM") == fakeMedium
    local unregisteredIsNil = registry.get("NOT_A_REAL_SYSTEM_TYPE") == nil

    return fallbackIsElectrical, registryRoundTrips, unregisteredIsNil
end

-- _colorForPoweredNode tests (per-source powered colors, see that
-- function's own comment above _solveCurrentSchematic). Hand-built
-- {elements=..., controls=..., voltageColors=...} tables, not a real
-- schematic canvas -- _colorForPoweredNode/_findSourceEntity only ever
-- read .id/.voltage/.poweredColor off elements/controls, and voltageColors
-- directly.
local _TEST_RED, _TEST_YELLOW, _TEST_DEFAULT = { 1, 0, 0, 1 }, { 1, 1, 0, 1 }, { 0.9, 0.9, 0.9, 1 }

function colorForPoweredNode_singleSourceOwnColorTest()
    local canvas = { elements = { { id = "batt1", voltage = 24 } }, controls = {}, voltageColors = { [24] = _TEST_RED } }
    local color = _colorForPoweredNode("bus1", { bus1 = { batt1 = true } }, canvas, _TEST_DEFAULT)
    return color[1], color[2], color[3]
end

-- A source with no voltage set has no color of its own, so what it alone powers
-- draws in the current medium's unpowered color, not the default.
function colorForPoweredNode_singleSourceNoVoltageShowsUnpoweredTest()
    local canvas = { elements = { { id = "batt1" } }, controls = {}, voltageColors = {} } -- no voltage -> no registered color
    local color = _colorForPoweredNode("bus1", { bus1 = { batt1 = true } }, canvas, _TEST_DEFAULT)
    local unpowered = _currentMedium().style.unpowered
    return color[1] == unpowered[1] and color[2] == unpowered[2] and color[3] == unpowered[3]
end

-- TODO.md §2 flagged HYDRAULIC's red-orange "powered" color as possibly
-- unreachable ("stayed gray during testing"). Traced the actual path:
-- _colorForPoweredNode/_colorForSource above are medium-agnostic
-- (defaultColor is just a parameter, same as every other caller in this
-- file) -- the gray came from _colorForSource's own deliberate "no
-- PRESSURE entered yet" rule (its own comment, right above it), not a bug
-- in the color-resolution code itself. This locks in that HYDRAULIC's own
-- real red-orange constant (model/media/hydraulic.lua's style.powered) IS
-- reached once a source's PRESSURE (still entity.voltage internally — see
-- hydraulic.lua's own magnitudeLabel comment) is actually set. The
-- no-pressure fallback case is already covered generically by
-- colorForPoweredNode_singleSourceNoVoltageShowsUnpoweredTest above.
function colorForPoweredNode_hydraulicPressureReachesPoweredColorTest()
    local hydraulic = require("model.media.registry").get("HYDRAULIC")
    local canvas = { elements = { { id = "acc1", voltage = 3000 } }, controls = {}, voltageColors = {} }
    local color = _colorForPoweredNode("bus1", { bus1 = { acc1 = true } }, canvas, hydraulic.style.powered)
    return color[1] == hydraulic.style.powered[1]
        and color[2] == hydraulic.style.powered[2]
        and color[3] == hydraulic.style.powered[3]
end

-- TODO.md §2 asked for PRESSURIZATION's shimmer pacing to actually tie to
-- live cabin-altitude data rather than a fixed dial -- these two lock in
-- _pressurizationControllerRateFPM's own numeric-parsing half of that (the
-- live-recompute half, _refreshPressurizationFlowPace, is exercised for
-- real every time a PRESSURIZATION canvas opens/changes; it isn't re-tested
-- here since it only ever reads this same function's own return value).
function pressurizationControllerRateFPM_readsNumericRatePropertyTest()
    return _pressurizationControllerRateFPM({ elements = { { id = "ctlr1", spritePath = _CONTROLLER_SPRITE_PATH,
        cabinSetRate = 750 } } })
end

function pressurizationControllerRateFPM_blankOrMissingReturnsNilTest()
    local other = _pressurizationControllerRateFPM({ elements = { { id = "x", cabinSetRate = 750 } } })
    return other == nil and _pressurizationControllerRateFPM({ elements = {} }) == nil
end

function colorForPoweredNode_tieHigherVoltageWinsTest()
    local canvas = {
        elements = { { id = "batt1", voltage = 24 } },
        controls = { { id = "gen1", voltage = 28 } },
        voltageColors = { [24] = _TEST_RED, [28] = _TEST_YELLOW },
    }
    local color = _colorForPoweredNode("bus1", { bus1 = { batt1 = true, gen1 = true } }, canvas, _TEST_DEFAULT)
    return color[1], color[2], color[3]
end

function colorForPoweredNode_tieNoVoltageDashesTest()
    local canvas = {
        elements = { { id = "batt1" } }, -- no voltage
        controls = { { id = "gen1", voltage = 28 } },
        voltageColors = { [28] = _TEST_YELLOW },
    }
    local color = _colorForPoweredNode("bus1", { bus1 = { batt1 = true, gen1 = true } }, canvas, _TEST_DEFAULT)
    if type(color[1]) ~= "table" then return "not a sequence" end
    return #color
end

-- A source saved before colors became per-source still reads its voltage's
-- registered color, and equal voltages sharing one color stay a single flat
-- color rather than a dashed sequence.
function colorForPoweredNode_tieEqualVoltageSameColorTest()
    local canvas = {
        elements = { { id = "batt1", voltage = 24 } },
        controls = { { id = "gen1", voltage = 24 } },
        voltageColors = { [24] = _TEST_RED },
    }
    local color = _colorForPoweredNode("bus1", { bus1 = { batt1 = true, gen1 = true } }, canvas, _TEST_DEFAULT)
    if type(color[1]) == "table" then return "unexpected sequence" end
    return color[1], color[2], color[3]
end

-- A source's own color beats its voltage's registered one, so two sources
-- of one voltage can differ.
function colorForPoweredNode_sameVoltageOwnColorsTest()
    local canvas = {
        elements = { { id = "batt1", voltage = 28, poweredColor = _TEST_RED } },
        controls = { { id = "gen1", voltage = 28, poweredColor = _TEST_YELLOW } },
        voltageColors = { [28] = _TEST_DEFAULT },
    }
    local batt = _colorForPoweredNode("n1", { n1 = { batt1 = true } }, canvas, _TEST_DEFAULT)
    local gen = _colorForPoweredNode("n2", { n2 = { gen1 = true } }, canvas, _TEST_DEFAULT)
    return batt[2] .. "," .. gen[2]
end

-- Tied at the top voltage in different colors: dashes those colors only (the
-- lower-voltage contributor stays out), and is ambiguous enough to teach.
function colorForPoweredNode_tieEqualVoltageDifferentColorsTest()
    local canvas = {
        elements = { { id = "batt1", voltage = 24, poweredColor = _TEST_DEFAULT } },
        controls = { { id = "gen1", voltage = 28, poweredColor = _TEST_RED }, { id = "gen2", voltage = 28, poweredColor = _TEST_YELLOW } },
        voltageColors = {},
    }
    local contributors = { batt1 = true, gen1 = true, gen2 = true }
    local color = _colorForPoweredNode("bus1", { bus1 = contributors }, canvas, _TEST_DEFAULT)
    if type(color[1]) ~= "table" then return "not a sequence" end
    return #color .. "," .. color[1][2] .. "," .. color[2][2] .. "," .. tostring(_isGenuinelyColorAmbiguous(canvas, contributors))
end

-- Tied at the top voltage in the same color: flat, and nothing to teach.
function colorForPoweredNode_tieEqualVoltageSharedOwnColorTest()
    local canvas = {
        elements = {},
        controls = { { id = "gen1", voltage = 28, poweredColor = _TEST_RED }, { id = "gen2", voltage = 28, poweredColor = { 1, 0, 0, 1 } } },
        voltageColors = {},
    }
    local contributors = { gen1 = true, gen2 = true }
    local color = _colorForPoweredNode("bus1", { bus1 = contributors }, canvas, _TEST_DEFAULT)
    if type(color[1]) == "table" then return "unexpected sequence" end
    return color[1] .. "," .. tostring(_isGenuinelyColorAmbiguous(canvas, contributors))
end

-- Parallel sources of one voltage keep their own colors. One below the top
-- voltage, or sharing with a source whose voltage isn't set, doesn't.
function sourceKeepsOwnColorTest()
    local canvas = {
        elements = { { id = "batt1", componentType = "source", voltage = 24 }, { id = "bus1", componentType = "path" },
                     { id = "unset1", componentType = "source" } },
        controls = { { id = "gen1", componentType = "source", voltage = 28 }, { id = "gen2", componentType = "source", voltage = 28 } },
    }
    local all = { batt1 = true, gen1 = true, gen2 = true }
    return tostring(_sourceKeepsOwnColor(canvas, "gen1", all)) .. "," .. tostring(_sourceKeepsOwnColor(canvas, "batt1", all))
        .. "," .. tostring(_sourceKeepsOwnColor(canvas, "bus1", all))
        .. "," .. tostring(_sourceKeepsOwnColor(canvas, "gen1", { gen1 = true, unset1 = true }))
end

function busLoadText_setTest()
    return _busLoadText({ busLoadAmps = 42 })
end

function busLoadText_unsetTest()
    return _busLoadText({})
end

-- Full-stack integration: two real sources (BATT 1 element, GEN 1 control)
-- both wired into the same bus, GEN 1's 28V beating BATT 1's 24V end to
-- end through buildGraph -> solve -> solveSourceAttribution ->
-- _colorForPoweredNode.
function schematicVoltageTieBreakIntegrationTest()
    gdsGui_schematic_delete("unitTestCanvas24")
    gdsGui_schematic_create("unitTestCanvas24", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas24", "batt1", "rect", 0, 0, 0.1, 0.1, "BATT 1", nil, nil, nil, nil, "source")
    gdsGui_schematic_addControl("unitTestCanvas24", "gen1", 0.3, 0, {"OFF", "ON"}, 1, "GEN 1", nil,
        1, nil, nil, nil, nil, nil, "source")
    gdsGui_schematic_addElement("unitTestCanvas24", "bus1", "rect", 0.6, 0, 0.1, 0.1, "BUS 1", nil, nil, nil, nil, "path")
    gdsGui_schematic_addWire("unitTestCanvas24", "w1", "batt1", "bus1", nil)
    gdsGui_schematic_addWire("unitTestCanvas24", "w2", "gen1", "bus1", nil)

    local canvas = nil
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas24" then canvas = c end
    end
    if not canvas then return "fail: canvas not found" end

    canvas.voltageColors = { [24] = _TEST_RED, [28] = _TEST_YELLOW } -- per-system, not an appSettings global
    canvas.elements[1].voltage = 24
    canvas.controls[1].voltage = 28

    local componentTypes = _buildComponentTypeMap(canvas)
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))
    local sourceStates = _currentSourceStates(canvas, componentTypes)
    local gateStates = _currentGateStates(canvas, componentTypes)
    local nodeStates = ModelSolver.solve(graph, sourceStates, gateStates)
    if nodeStates.bus1 ~= "powered" then return "fail: bus1 not powered" end

    local attribution = ModelSolver.solveSourceAttribution(graph, sourceStates, gateStates)
    local color = _colorForPoweredNode("bus1", attribution, canvas, ELECTRICAL_MEDIUM.style.powered)
    return color[1], color[2], color[3]
end

-- TODO.md §4 asked whether ELECTRICAL's powered color actually triggers in
-- normal use, not just via the colorForPoweredNode_* tests above, which all
-- hand-inject entity.voltage straight into a bare fixture table. This drives
-- the real PROPERTIES-edit SAVE function instead
-- (gdsGui_schematic_internal_onPropertiesSaved, schematic_gdsGuiLib.lua) —
-- the same entity[row.key] = tonumber(row.value) write a typed VOLTAGE
-- actually goes through — then chains into the same full-stack
-- buildGraph -> solve -> solveSourceAttribution path
-- schematicVoltageTieBreakIntegrationTest above does, proving a typed
-- VOLTAGE genuinely reaches the solved powered color end to end, not just
-- the color-math function in isolation.
function schematicPropertiesSavedVoltageReachesPoweredColorTest()
    gdsGui_schematic_delete("unitTestCanvas29")
    gdsGui_schematic_create("unitTestCanvas29", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas29", "batt1", "rect", 0, 0, 0.1, 0.1, "BATT 1", nil, nil, nil, nil, "source")
    gdsGui_schematic_addElement("unitTestCanvas29", "bus1", "rect", 0.6, 0, 0.1, 0.1, "BUS 1", nil, nil, nil, nil, "path")
    gdsGui_schematic_addWire("unitTestCanvas29", "w1", "batt1", "bus1", nil)

    local canvas = nil
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas29" then canvas = c end
    end
    if not canvas then return "fail: canvas not found" end
    canvas.voltageColors = { [24] = _TEST_RED }

    -- Same shadow-row shape the PROPERTIES-edit grid hands SAVE (row 1 is
    -- NAME; row 2 is the real VOLTAGE row _sourceTypeVoltageRows builds).
    canvas._propertyEditTargetId = "batt1"
    canvas._pendingPropertyRows = {
        { value = "BATT 1" },
        { key = "voltage", target = "field", numeric = true, value = "24" },
    }
    gdsGui_schematic_internal_onPropertiesSaved("unitTestCanvas29")
    if canvas.elements[1].voltage ~= 24 then return "fail: voltage not written" end

    local componentTypes = _buildComponentTypeMap(canvas)
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))
    local sourceStates = _currentSourceStates(canvas, componentTypes)
    local gateStates = _currentGateStates(canvas, componentTypes)
    local nodeStates = ModelSolver.solve(graph, sourceStates, gateStates)
    if nodeStates.bus1 ~= "powered" then return "fail: bus1 not powered" end

    local attribution = ModelSolver.solveSourceAttribution(graph, sourceStates, gateStates)
    local color = _colorForPoweredNode("bus1", attribution, canvas, ELECTRICAL_MEDIUM.style.powered)
    return color[1], color[2], color[3]
end

-- A "gate"-role control's (SWITCH, ...) own display color: OPEN always
-- reads as the flat unpowered gray even though solve() itself still marks
-- the switch's own node POWERED (its input terminal genuinely is hot, fed
-- straight off BATT 1 — see solver.lua's own comment, and the wire test
-- below: w1 batt1->sw1 reads hot right up to the open contact). That's
-- purely a display-layer override (main.lua's own isOpenGate check below)
-- — logically, the node stays "powered" so a feeding wire can still show
-- correctly, and so deduction/rule-learning keep seeing real reachability
-- data. CLOSED takes its color from the highest-voltage source reaching
-- it, same as any other powered node. Mirrors _solveCurrentSchematic's
-- own controls-loop override against a throwaway canvas (same "full
-- Phase 1 adapter path, still isolated from mainCanvas" convention as
-- schematicVoltageTieBreakIntegrationTest above — _solveCurrentSchematic
-- itself only ever operates on the real mainCanvas, so can't be called
-- directly from a test).
function schematicOpenGateShowsUnpoweredColorTest()
    gdsGui_schematic_delete("unitTestCanvas25")
    gdsGui_schematic_create("unitTestCanvas25", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas25", "batt1", "rect", 0, 0, 0.1, 0.1, "BATT 1", nil, nil, nil, nil, "source")
    gdsGui_schematic_addControl("unitTestCanvas25", "sw1", 0.3, 0, {"OFF", "ON"}, 1, "SW 1", nil,
        1, nil, nil, nil, nil, nil, "gate")
    gdsGui_schematic_addElement("unitTestCanvas25", "bus1", "rect", 0.6, 0, 0.1, 0.1, "BUS 1", nil, nil, nil, nil, "path")
    gdsGui_schematic_addWire("unitTestCanvas25", "w1", "batt1", "sw1", nil)
    gdsGui_schematic_addWire("unitTestCanvas25", "w2", "sw1", "bus1", nil)

    local canvas = nil
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas25" then canvas = c end
    end
    if not canvas then return "fail: canvas not found" end

    canvas.voltageColors = { [24] = _TEST_RED } -- per-system, not an appSettings global
    canvas.elements[1].voltage = 24

    local componentTypes = _buildComponentTypeMap(canvas)
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))
    local sourceStates = _currentSourceStates(canvas, componentTypes)

    local function displayColorForSw1()
        local gateStates = _currentGateStates(canvas, componentTypes)
        local nodeStates = ModelSolver.solve(graph, sourceStates, gateStates)
        local attribution = ModelSolver.solveSourceAttribution(graph, sourceStates, gateStates)
        local isOpenGate = componentTypes.sw1 == "gate" and not _isActivePosition(canvas.controls[1])
        local color = (nodeStates.sw1 == ModelSolver.POWERED and not isOpenGate)
            and _colorForPoweredNode("sw1", attribution, canvas, ELECTRICAL_MEDIUM.style.powered)
            or ELECTRICAL_MEDIUM.style.unpowered
        return color, nodeStates.sw1
    end

    canvas.controls[1].detentIndex = 1 -- "ON" (closed)
    local closedColor = displayColorForSw1()
    canvas.controls[1].detentIndex = 0 -- "OFF" (open)
    local openColor, openNodeState = displayColorForSw1()

    local closedIsRed = closedColor[1] == 1 and closedColor[2] == 0 and closedColor[3] == 0
    local openIsGray = openColor[1] == ELECTRICAL_MEDIUM.style.unpowered[1]
        and openColor[2] == ELECTRICAL_MEDIUM.style.unpowered[2]
        and openColor[3] == ELECTRICAL_MEDIUM.style.unpowered[3]
    return closedIsRed, openIsGray, openNodeState -- openNodeState: "powered" proves the input terminal is still physically hot
end

-- Full pipeline test for learned attribution rules (model/learner.lua's
-- findAttributionRule + main.lua's _recomputeAttributionRules/
-- _attributionRuleWinner/_aiColorAttributionConfidence).
--
-- Topology: battA(24V) -- gate1(open) -- busX -- genB(28V) -- gate1's own
-- node is ambiguous (2 contributors) whenever open, same single-shared-
-- node case as a real open switch — mirrors Aircraft 15's own SWITCH_57/
-- BATT_2/GENR_1 scenario. A second, independent branch — battA -- gate2 --
-- sinkC — gives a condition whose REAL solved state (not just a label)
-- tracks gate2's own open/closed position: sinkC is only reached (and so
-- only "powered") when gate2 actually conducts. Two snapshots teach "gate2
-- open -> battA wins at gate1" and "gate2 closed -> genB wins at gate1" by
-- painting gate1 each source's own registered color and sinkC its real
-- resulting state.
--
-- Verifies: (1) a rule gets learned at all; (2) applying it to a NEW,
-- never-snapshotted combination at EACH gate2 position (via the real
-- solve()/solveSourceAttribution() path, not a snapshot lookup) picks the
-- taught winner instead of the unverified highest-voltage default (which
-- would always pick genB, 28V, regardless of gate2); (3) color-attribution
-- confidence is now > 0 at an ambiguous node once a rule covers it —
-- the exact gap flagged by the Aircraft 15 bug report.
function schematicAttributionRuleLearnedAndAppliedTest()
    gdsGui_schematic_delete("unitTestCanvas26")
    gdsGui_schematic_create("unitTestCanvas26", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas26", "battA", "rect", 0, 0, 0.1, 0.1, "BATT A", nil, nil, nil, nil, "source")
    gdsGui_schematic_addElement("unitTestCanvas26", "genB", "rect", 0.8, 0, 0.1, 0.1, "GEN B", nil, nil, nil, nil, "source")
    gdsGui_schematic_addElement("unitTestCanvas26", "busX", "rect", 0.6, 0, 0.1, 0.1, "BUS X", nil, nil, nil, nil, "path")
    gdsGui_schematic_addElement("unitTestCanvas26", "sinkC", "rect", 0.3, 0.5, 0.1, 0.1, "SINK C", nil, nil, nil, nil, "sink")
    gdsGui_schematic_addControl("unitTestCanvas26", "gate1", 0.3, 0, {"OFF", "ON"}, 0, "GATE 1", nil,
        1, nil, nil, nil, nil, nil, "gate")
    gdsGui_schematic_addControl("unitTestCanvas26", "gate2", 0.3, 0.3, {"OFF", "ON"}, 0, "GATE 2", nil,
        1, nil, nil, nil, nil, nil, "gate")
    gdsGui_schematic_addWire("unitTestCanvas26", "w1", "battA", "gate1", nil)
    gdsGui_schematic_addWire("unitTestCanvas26", "w2", "gate1", "busX", nil)
    gdsGui_schematic_addWire("unitTestCanvas26", "w3", "busX", "genB", nil)
    gdsGui_schematic_addWire("unitTestCanvas26", "w4", "battA", "gate2", nil)
    gdsGui_schematic_addWire("unitTestCanvas26", "w5", "gate2", "sinkC", nil)

    local canvas = nil
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas26" then canvas = c end
    end
    if not canvas then return "fail: canvas not found" end

    canvas.elements[1].voltage = 24 -- battA
    canvas.elements[2].voltage = 28 -- genB
    canvas.voltageColors = { [24] = _TEST_RED, [28] = _TEST_YELLOW }

    local componentTypes = _buildComponentTypeMap(canvas)
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))

    local POWERED, UNPOWERED = ELECTRICAL_MEDIUM.style.powered, ELECTRICAL_MEDIUM.style.unpowered
    local function paintAndCommit(gate2Detent, gate1Winner, sinkState)
        canvas.controls[1].detentIndex = 0 -- gate1 always OFF (open) -- its own ambiguity doesn't depend on its position
        canvas.controls[2].detentIndex = gate2Detent
        canvas.elements[1].pendingColor = _TEST_RED    -- battA: its own registered color
        canvas.elements[2].pendingColor = _TEST_YELLOW -- genB: its own registered color
        canvas.elements[3].pendingColor = POWERED      -- busX: always fed by genB
        canvas.elements[4].pendingColor = sinkState    -- sinkC: the taught condition
        canvas.controls[1].pendingColor = gate1Winner  -- gate1: the taught winner's color
        canvas.controls[2].pendingColor = POWERED      -- gate2: its own node is always reached from battA regardless of position
        gdsGui_schematic_commitSnapshot("unitTestCanvas26", gdsGui_schematic_prepareSnapshot("unitTestCanvas26"))
    end
    paintAndCommit(0, _TEST_RED, UNPOWERED)    -- gate2 OFF (open): sinkC unreached -> battA wins
    paintAndCommit(1, _TEST_YELLOW, POWERED)   -- gate2 ON (closed): sinkC reached -> genB wins

    _recomputeAttributionRules(canvas, graph)
    local rule = canvas.attributionRules["gate1"]
    if not rule or rule.status ~= "learned" then return "fail: rule not learned, status=" .. tostring(rule and rule.status) end

    -- Apply to a live (never-snapshotted-at-this-exact-signature) combination
    -- via the real solve()/solveSourceAttribution() path, exactly like
    -- _solveCurrentSchematic does, not a snapshot lookup.
    local sourceStates = _currentSourceStates(canvas, componentTypes)
    local function liveColorAndConfidence()
        local gateStates = _currentGateStates(canvas, componentTypes)
        local nodeStates = ModelSolver.solve(graph, sourceStates, gateStates)
        local attribution = ModelSolver.solveSourceAttribution(graph, sourceStates, gateStates)
        local color = _colorForPoweredNode("gate1", attribution, canvas, { 0.9, 0.9, 0.9, 1 }, nodeStates)
        local confidence = _aiColorAttributionConfidence(canvas, attribution, nodeStates, "gate1")
        return color, confidence
    end

    canvas.controls[2].detentIndex = 1 -- gate2 ON
    local colorWhenOn, confidenceWhenOn = liveColorAndConfidence()
    canvas.controls[2].detentIndex = 0 -- gate2 OFF
    local colorWhenOff, confidenceWhenOff = liveColorAndConfidence()

    local onIsGenB = colorWhenOn[1] == _TEST_YELLOW[1] and colorWhenOn[2] == _TEST_YELLOW[2] and colorWhenOn[3] == _TEST_YELLOW[3]
    local offIsBattA = colorWhenOff[1] == _TEST_RED[1] and colorWhenOff[2] == _TEST_RED[2] and colorWhenOff[3] == _TEST_RED[3]

    return onIsGenB, offIsBattA, confidenceWhenOn > 0, confidenceWhenOff > 0
end

-- Regression test for the real Aircraft 15 report: a bus fed by a 24V
-- battery (direct, no gate) plus two 28V generators (each through its own
-- closed switch) is reached by THREE sources at once, but the top voltage
-- (28V) is shared by two of them — a true parallel tie, not a genuine
-- "which one wins" guess (see _isGenuinelyColorAmbiguous's own comment).
-- Before that check existed, EVERY multi-source node scored 0 confidence
-- unconditionally, which made whole combinations read 0% even though
-- nothing about them was actually uncertain. Verifies: (1) the bus's
-- color is still deterministically the tied-top-voltage color (28V
-- green); (2) its confidence is now 1 (not 0) with NO rule involved at
-- all; (3) a snapshot painted at this exact combination produces NO
-- attribution-rule training example for the bus (nothing genuine to
-- learn from a tie — see _deduceAttributionWinnersForSnapshot's own
-- comment).
function schematicTiedVoltageAttributionConfidenceTest()
    gdsGui_schematic_delete("unitTestCanvas27")
    gdsGui_schematic_create("unitTestCanvas27", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas27", "battA", "rect", 0, 0, 0.1, 0.1, "BATT A", nil, nil, nil, nil, "source")
    gdsGui_schematic_addElement("unitTestCanvas27", "busX", "rect", 0.3, 0, 0.1, 0.1, "BUS X", nil, nil, nil, nil, "path")
    gdsGui_schematic_addControl("unitTestCanvas27", "gate1", 0.5, 0, {"OFF", "ON"}, 1, "GATE 1", nil,
        1, nil, nil, nil, nil, nil, "source")
    gdsGui_schematic_addControl("unitTestCanvas27", "gate2", 0.5, 0.3, {"OFF", "ON"}, 1, "GATE 2", nil,
        1, nil, nil, nil, nil, nil, "source")
    gdsGui_schematic_addWire("unitTestCanvas27", "w1", "battA", "busX", nil)
    gdsGui_schematic_addWire("unitTestCanvas27", "w2", "gate1", "busX", nil)
    gdsGui_schematic_addWire("unitTestCanvas27", "w3", "gate2", "busX", nil)

    local canvas = nil
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas27" then canvas = c end
    end
    if not canvas then return "fail: canvas not found" end

    canvas.elements[1].voltage = 24  -- battA
    canvas.controls[1].voltage = 28  -- gate1 (a source control, e.g. a generator)
    canvas.controls[2].voltage = 28  -- gate2 (ditto, tied with gate1)
    canvas.voltageColors = { [24] = _TEST_RED, [28] = _TEST_YELLOW }

    local componentTypes = _buildComponentTypeMap(canvas)
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))
    local sourceStates = _currentSourceStates(canvas, componentTypes) -- both controls ON (detentIndex 1)
    local gateStates = _currentGateStates(canvas, componentTypes)
    local nodeStates = ModelSolver.solve(graph, sourceStates, gateStates)
    local attribution = ModelSolver.solveSourceAttribution(graph, sourceStates, gateStates)

    local color = _colorForPoweredNode("busX", attribution, canvas, { 0.9, 0.9, 0.9, 1 }, nodeStates)
    local confidence = _aiColorAttributionConfidence(canvas, attribution, nodeStates, "busX")
    local isTiedVoltageColor = color[1] == _TEST_YELLOW[1] and color[2] == _TEST_YELLOW[2] and color[3] == _TEST_YELLOW[3]

    -- A snapshot painted at exactly this combination must not generate an
    -- attribution-rule example for busX -- there's nothing genuine to teach.
    local snapshot = { elements = { busX = _TEST_YELLOW, battA = _TEST_RED },
        controls = { gate1 = _TEST_YELLOW, gate2 = _TEST_YELLOW } }
    local signature = gdsGui_schematic_buildSignature({
        { id = "gate1", detentIndex = 1 }, { id = "gate2", detentIndex = 1 },
    })
    local winners = _deduceAttributionWinnersForSnapshot(canvas, graph, signature, snapshot)

    return isTiedVoltageColor, confidence == 1, winners.busX == nil
end

-- _teachableCombosTotal's own cap (maxCombos): a combination space at or
-- under it still gets the real brute-force count; a space over it bails
-- out to nil (model/graph.lua's own "absence means not known yet"
-- convention) instead of ever walking it — the exact behavior that keeps
-- a real diagram's control flip/wire-add path from freezing for however
-- long its own combination space takes to brute-force. Hand-built empty
-- graphs (no nodes at all) for both — nothing can ever be "ambiguous" with
-- no nodes, so the small case's own real count is always 0; this is
-- testing the CAP's own pass/fail boundary, not the ambiguity logic
-- itself (already covered by schematicVoltageDominanceGeneralizesAcrossNodesTest
-- and its own siblings above).
function teachableCombosTotalCapTest()
    local graph = { nodes = {}, edges = {} }
    local smallCanvas = { controls = { { id = "c1", numDetents = 4 } }, elements = {}, wires = {} }
    local underCap = _teachableCombosTotal(smallCanvas, graph, 10) -- space size 4, cap 10

    local bigCanvas = { controls = { { id = "c1", numDetents = 100 }, { id = "c2", numDetents = 100 } },
        elements = {}, wires = {} }
    local overCap = _teachableCombosTotal(bigCanvas, graph, 5000) -- space size 10000, cap 5000

    return underCap == 0, overCap == nil
end

-- Verifies the GLOBAL voltage-dominance rule (model/learner.lua's
-- findVoltageDominanceRule, rebuilt by main.lua's own
-- _recomputeAttributionRules alongside its per-node table — see that
-- function's own comment) actually generalizes "the single highest-
-- voltage contributor wins"
-- ACROSS different node ids, unlike a per-node canvas.attributionRules
-- entry (contrast schematicAttributionRuleLearnedAndAppliedTest above,
-- which only ever teaches ONE node id). Topology: battA(24V) and genB
-- (28V, a source control) share busX directly (no gate — genB always
-- backfeeds battA's own node too, ambiguous between the two whenever genB
-- is on); a THIRD source, battC(24V), joins the same bus only through
-- gate3. One snapshot captured with gate3 OPEN (battC not part of the
-- ambiguity at all yet) paints busX AND battA genB's own registered
-- color — confirming the highest-voltage heuristic, but only ever for
-- busX/battA's node ids, never battC's (which has never been ambiguous in
-- any capture, let alone painted).
-- Verifies: (1) the global rule gets learned from that evidence; (2)
-- canvas.attributionRules has NO entry at all for "battC" (never trained
-- per-node); (3) once gate3 closes and battC becomes ambiguous for the
-- very first time, at a combination never captured, its own color-
-- attribution confidence is already > 0 — covered by the global rule even
-- though nothing was ever taught about battC specifically, the exact
-- generalization the real Aircraft 21 report asked for.
function schematicVoltageDominanceGeneralizesAcrossNodesTest()
    gdsGui_schematic_delete("unitTestCanvas28")
    gdsGui_schematic_create("unitTestCanvas28", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas28", "battA", "rect", 0, 0, 0.1, 0.1, "BATT A", nil, nil, nil, nil, "source")
    gdsGui_schematic_addElement("unitTestCanvas28", "busX", "rect", 0.3, 0, 0.1, 0.1, "BUS X", nil, nil, nil, nil, "path")
    gdsGui_schematic_addElement("unitTestCanvas28", "battC", "rect", 0.6, 0.3, 0.1, 0.1, "BATT C", nil, nil, nil, nil, "source")
    gdsGui_schematic_addControl("unitTestCanvas28", "genB", 0.6, 0, {"OFF", "ON"}, 1, "GEN B", nil,
        1, nil, nil, nil, nil, nil, "source")
    gdsGui_schematic_addControl("unitTestCanvas28", "gate3", 0.45, 0.3, {"OFF", "ON"}, 0, "GATE 3", nil,
        1, nil, nil, nil, nil, nil, "gate")
    gdsGui_schematic_addWire("unitTestCanvas28", "w1", "battA", "busX", nil)
    gdsGui_schematic_addWire("unitTestCanvas28", "w2", "genB", "busX", nil)
    gdsGui_schematic_addWire("unitTestCanvas28", "w3", "battC", "gate3", nil)
    gdsGui_schematic_addWire("unitTestCanvas28", "w4", "gate3", "busX", nil)

    local canvas = nil
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas28" then canvas = c end
    end
    if not canvas then return "fail: canvas not found" end

    canvas.elements[1].voltage = 24 -- battA
    canvas.elements[3].voltage = 24 -- battC
    canvas.controls[1].voltage = 28 -- genB
    canvas.voltageColors = { [24] = _TEST_RED, [28] = _TEST_YELLOW }

    local componentTypes = _buildComponentTypeMap(canvas)
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))

    -- Capture ONE snapshot: gate3 OPEN (battC isolated, not part of the
    -- ambiguity at all), genB ON — busX, battA AND genB's own node are all
    -- ambiguous between {battA, genB}, painted genB's own color at every
    -- one of them (the generator backfeeding the battery's own node too,
    -- same convention the real captured data used) — confirms the
    -- heuristic at 3 different nodes AT ONCE, but since they're all the
    -- SAME underlying event, this is still only ONE dominance example
    -- (see _recomputeAttributionRules' own "one example per snapshot, not
    -- per node" comment). This topology's own combination space (2
    -- controls, 4 combos total) only has TWO combinations where the
    -- hypothesis is even testable at all — this one (gate3 open) and
    -- battC's own target combo (gate3 closed) — so teachableTotal = 2,
    -- and with that target excluded (see _aiColorAttributionConfidence's
    -- own "-1" comment) there's exactly ONE other testable combination,
    -- already confirmed: battC's confidence should come out at 100%, not
    -- merely ">0".
    canvas.controls[2].detentIndex = 0 -- gate3 OFF (open)
    canvas.elements[1].pendingColor = _TEST_YELLOW -- battA: backfed by genB
    canvas.elements[2].pendingColor = _TEST_YELLOW -- busX: backfed by genB
    canvas.elements[3].pendingColor = { 0.75, 0.75, 0.75, 1 } -- battC: isolated by open gate3, flat unpowered gray
    canvas.controls[1].pendingColor = _TEST_YELLOW -- genB: its own color
    canvas.controls[2].pendingColor = { 0.75, 0.75, 0.75, 1 } -- gate3: open, flat unpowered gray
    gdsGui_schematic_commitSnapshot("unitTestCanvas28", gdsGui_schematic_prepareSnapshot("unitTestCanvas28"))

    _recomputeAttributionRules(canvas, graph)

    if canvas.attributionRules["battC"] then
        return "fail: battC should have no per-node rule at all (never ambiguous in any capture)"
    end
    if not canvas.voltageDominanceRule or canvas.voltageDominanceRule.status ~= "learned" then
        return "fail: global voltage-dominance rule not learned, status=" ..
            tostring(canvas.voltageDominanceRule and canvas.voltageDominanceRule.status)
    end

    -- Close gate3: battC joins the bus and becomes ambiguous for the very
    -- first time, at a combination nothing was ever captured for.
    canvas.controls[2].detentIndex = 1 -- gate3 ON (closed)
    local sourceStates = _currentSourceStates(canvas, componentTypes)
    local gateStates = _currentGateStates(canvas, componentTypes)
    local nodeStates = ModelSolver.solve(graph, sourceStates, gateStates)
    local attribution = ModelSolver.solveSourceAttribution(graph, sourceStates, gateStates)
    local battCConfidence = _aiColorAttributionConfidence(canvas, attribution, nodeStates, "battC", gateStates, sourceStates)
    local battCColor = _colorForPoweredNode("battC", attribution, canvas, { 0.9, 0.9, 0.9, 1 }, nodeStates)
    local battCIsGenBColor = battCColor[1] == _TEST_YELLOW[1] and battCColor[2] == _TEST_YELLOW[2] and battCColor[3] == _TEST_YELLOW[3]

    return battCConfidence == 1, battCIsGenBColor
end

-- Changing ELECTRICAL_MEDIUM.style.powered (what
-- schematicPoweredColorChosen actually does) must make _stateForColor
-- recognize the NEW color as "powered" and stop recognizing the OLD one —
-- the exact trade-off called out in this section's own comment above
-- _openElectricalColorsMenu: paint/predict/deduce all move together, but a
-- snapshot painted under the old color needs repainting to keep being
-- learned from.
function schematicElectricalColorOverride_stateForColorTest()
    local originalPowered = ELECTRICAL_MEDIUM.style.powered
    local oldColor = { 1, 1, 0, 1 }
    local newColor = { 0, 1, 0, 1 }

    ELECTRICAL_MEDIUM.style.powered = newColor
    local recognizesNew = _stateForColor(newColor) == "powered"
    local recognizesOld = _stateForColor(oldColor) == "powered"
    ELECTRICAL_MEDIUM.style.powered = originalPowered -- restore before any other test runs

    return recognizesNew, recognizesOld
end

function schematicCascadeDeleteTest()
    gdsGui_schematic_delete("unitTestCanvas")
    gdsGui_schematic_create("unitTestCanvas", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas", "e1", "rect", 0, 0, 0.1, 0.1, "A", {1, 1, 1, 1})
    gdsGui_schematic_addElement("unitTestCanvas", "e2", "rect", 0.5, 0.5, 0.1, 0.1, "B", {1, 1, 1, 1})
    gdsGui_schematic_addWire("unitTestCanvas", "w1", "e1", "e2", {1, 1, 1, 1})
    gdsGui_schematic_removeElement("unitTestCanvas", "e1")
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas" then return #c.wires end
    end
    return -1
end

-- The management panel's edit menu's DELETE option: DELETE is that menu's
-- own confirmIndex row (see gdsGui_schematic_openAnnunciatorEditMenu), so
-- the held-to-completion hold and the plain-tap RENAME/PROPERTIES rows
-- share one onSelect dispatch — calling it directly with optionText
-- "DELETE" is exactly what a completed hold fires, no separate confirm
-- popup involved.
function schematicAnnunciatorDeleteTest()
    gdsGui_schematic_delete("unitTestCanvas11")
    gdsGui_schematic_create("unitTestCanvas11", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addAnnunciator("unitTestCanvas11", "a1", "MASTER CAUTION", {1, 1, 0, 1}, true)
    gdsGui_schematic_openAnnunciatorEditMenu("unitTestCanvas11", "a1")
    gdsGui_schematic_internal_onAnnunciatorEditChosen("unitTestCanvas11", 3, "DELETE")
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas11" then return #c.annunciators end
    end
    return -1
end

-- The edit menu's RENAME option, end to end: open the menu, choose RENAME,
-- confirm a new label through the same callback the text prompt itself uses.
function schematicAnnunciatorRenameTest()
    gdsGui_schematic_delete("unitTestCanvas12")
    gdsGui_schematic_create("unitTestCanvas12", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addAnnunciator("unitTestCanvas12", "a1", "MASTER CAUTION", {1, 1, 0, 1}, true)
    gdsGui_schematic_openAnnunciatorEditMenu("unitTestCanvas12", "a1")
    gdsGui_schematic_internal_onAnnunciatorEditChosen("unitTestCanvas12", 1, "RENAME")
    gdsGui_schematic_annunciatorRenameConfirmed("FIRE WARN")
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas12" then
            for _, a in ipairs(c.annunciators) do
                if a.id == "a1" then return a.label end
            end
        end
    end
    return "not found"
end

-- The edit menu's PROPERTIES option, end to end: open the menu, choose
-- PROPERTIES (the same propertyGrid chrome every element/control's own
-- PROPERTIES menu uses), pick the COLOR row's RED swatch (same choice-row
-- tap _propertyGrid.release itself applies straight onto row.value — see
-- that function's own "choice" branch) then SAVE, mirroring the creation-
-- time color pick (gdsGui_schematic_internal_onAnnunciatorColorChosen) but
-- mutating the existing entry's .color in place instead of building a new one.
function schematicAnnunciatorColorEditTest()
    gdsGui_schematic_delete("unitTestCanvas14")
    gdsGui_schematic_create("unitTestCanvas14", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addAnnunciator("unitTestCanvas14", "a1", "MASTER CAUTION", {1, 1, 1, 1}, true)
    gdsGui_schematic_openAnnunciatorEditMenu("unitTestCanvas14", "a1")
    gdsGui_schematic_internal_onAnnunciatorEditChosen("unitTestCanvas14", 2, "PROPERTIES")
    _pendingAnnunciatorPropertyEdit.rows[1].value = "RED"
    gdsGui_schematic_internal_onAnnunciatorPropertiesSaved("unitTestCanvas14")
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas14" then
            for _, a in ipairs(c.annunciators) do
                if a.id == "a1" then return a.color[1] end
            end
        end
    end
    return -1
end

-- A tank's PROPERTIES rows through the real grid: the slider and a typed
-- quantity each move the other, a quantity stops at full and needs a capacity,
-- and only the capacity and level get saved.
function schematicTankLevelRowsTest()
    local canvasName = "unitTestCanvasTankLevel"
    gdsGui_schematic_delete(canvasName)
    gdsGui_schematic_create(canvasName, "UnitTestPage", 0, 0, "LT", 1, 1)
    local canvas
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == canvasName then canvas = c end
    end
    gdsGui_schematic_addElement(canvasName, "tank", "rect", 0, 0, 6 / canvas.contentW, 6 / canvas.contentH, "T", nil, nil, nil, nil, "source")
    local tank = canvas.elements[1]
    testTankRowsHook = function() return _tankRows(tank) end
    canvas.elementPropertiesExtraRows = "testTankRowsHook"
    local function openProperties()
        gdsGui_schematic_openElementEditMenu(canvasName, "tank")
        gdsGui_schematic_internal_onElementEditChosen(canvasName, 2, "PROPERTIES")
        return canvas.menu.rows
    end
    local result = 1

    local rows = openProperties()
    local capacity, level, quantity = rows[2], rows[3], rows[4]
    if capacity.label ~= "MAX CAPACITY" or level.label ~= "LEVEL" or quantity.label ~= "QUANTITY" then result = -1 end
    -- No capacity yet: full, nothing to show, and typing a quantity doesn't take.
    quantity.value = "5"
    quantity.onChange()
    if level.value ~= "100" or quantity.value ~= "" then result = -2 end

    capacity.value = "500"
    capacity.onChange()
    if quantity.value ~= "500" then result = -3 end
    local g = _propertyGrid.geometry(canvas, canvas.menu)
    local bx, _, bw = _propertyGrid.valueBoxRect(g, 0)
    _propertyGrid.setSliderFromX(canvas, canvas.menu, 3, bx + bw / 2)
    if level.value ~= "50" or quantity.value ~= "250" then result = -4 end
    quantity.value = "600"
    quantity.onChange()
    if level.value ~= "100" or quantity.value ~= "500" then result = -5 end
    quantity.value = "123"
    quantity.onChange()
    if tonumber(level.value) ~= 24.6 then result = -6 end

    canvas.menu = nil
    gdsGui_schematic_internal_onPropertiesSaved(canvasName)
    if tank.fillPercent ~= 24.6 or tank.tankMaxCapacity ~= 500 then result = -7 end
    if tank.tankQuantity ~= nil or #tank.properties ~= 0 then result = -8 end

    rows = openProperties()
    if rows[2].value ~= "500" or rows[4].value ~= "123" then result = -9 end
    canvas.menu = nil
    canvas._pendingPropertyRows, canvas._propertyEditTargetId = nil, nil

    testTankRowsHook = nil
    gdsGui_schematic_delete(canvasName)
    return result
end

-- An older tank's plain QUANTITY property goes; anything else on it stays.
function schematicTankDropsOldQuantityTest()
    local tank = { properties = { { key = "NOTE", value = "L" }, { key = "QUANTITY", value = "500" }, { key = "quantity", value = "1" } } }
    schematicDropOldTankQuantity(tank)
    if #tank.properties ~= 1 or tank.properties[1].key ~= "NOTE" then return -1 end
    schematicDropOldTankQuantity({})
    return 1
end

-- Whether a store drains, through hand-built graphs: only with every pipe on the
-- way pointing downstream and somewhere for the fluid to go. elements/controls
-- are {id, role}, pipes {from, to, direction}, open the open valves' ids.
local function _fluidTankDrop(nodes, pipes, open)
    local elements, controls, componentTypes, wires, conducting = {}, {}, {}, {}, {}
    for _, n in ipairs(nodes) do
        componentTypes[n[1]] = n[2]
        table.insert(n[2] == "gate" and controls or elements, { id = n[1] })
    end
    for i, p in ipairs(pipes) do
        wires[i] = { id = "p" .. i, fromElementId = p[1], toElementId = p[2], gravityDirection = p[3] }
    end
    for _, id in ipairs(open or {}) do conducting[id] = true end
    local graph = ModelGraph.buildGraph(elements, controls, wires, componentTypes)
    local tank = { tankMaxCapacity = 100 }
    ModelFluid.step(ModelFluid.computeFlow(graph, wires, conducting), { T = tank }, {}, 10)
    return 100 - (tank.fillPercent or 100)
end

function schematicFluidPathsTest()
    local T, E = { "T", "source" }, { "E", "sink" }
    local rate = ModelFluid.DRAIN_RATE * 10 -- gallons in 10 seconds, which is that percent of 100
    local function drains(n, p, open) return math.abs(_fluidTankDrop(n, p, open) - rate) < 0.0001 end
    local function holds(n, p, open) return _fluidTankDrop(n, p, open) == 0 end

    if not drains({ T, E }, { { "T", "E", "forward" } }) then return -1 end
    if not drains({ T, E }, { { "E", "T", "reverse" } }) then return -2 end
    if not holds({ T, E }, { { "T", "E", "reverse" } }) then return -3 end
    if not holds({ T, E }, { { "T", "E", nil } }) then return -4 end
    -- Another tank at the far end blocks it, either way round -- here, because
    -- these hand-built graphs never pass a stores table into computeFlow at
    -- all, so U can never be read as having room (see schematicFluidPathsTest's
    -- own ModelFluid.computeFlow call, 3 args, no stores). With one, and actual
    -- capacity entered, it drains straight into U instead -- see
    -- schematicFluidGravityTankToTankTest.
    if not holds({ T, { "U", "source" } }, { { "T", "U", "forward" } }) then return -5 end
    if not holds({ T, { "U", "source" } }, { { "T", "U", "reverse" } }) then return -6 end
    -- A valve: closed holds, open passes along to the engine, or spills with nothing beyond it.
    local V = { "V", "gate" }
    local throughValve = { { "T", "V", "forward" }, { "V", "E", "forward" } }
    if not holds({ T, V, E }, throughValve) then return -7 end
    if not drains({ T, V, E }, throughValve, { "V" }) then return -8 end
    if not drains({ T, V }, { { "T", "V", "forward" } }, { "V" }) then return -9 end
    if not holds({ T, V }, { { "T", "V", "forward" } }) then return -10 end
    -- A manifold passes along, and -- treated as an open pipe end, same as a
    -- valve or check valve with nothing else on it -- leaks if nothing leads on.
    local M = { "M", "path" }
    if not drains({ T, M }, { { "T", "M", "forward" } }) then return -11 end
    if not drains({ T, M, E }, { { "T", "M", "forward" }, { "M", "E", "forward" } }) then return -12 end
    -- Every pipe on the way counts: level or uphill further on holds it all back.
    if not holds({ T, M, E }, { { "T", "M", "forward" }, { "M", "E", nil } }) then return -13 end
    if not holds({ T, M, E }, { { "T", "M", "forward" }, { "M", "E", "reverse" } }) then return -14 end
    -- A branch to a second tank doesn't stop the branch that's open.
    if not drains({ T, M, E, { "U", "source" } }, { { "T", "M", "forward" }, { "M", "E", "forward" }, { "M", "U", "forward" } }) then return -15 end
    return 1
end

-- A gravity pipe can drain one tank straight into another downhill of it, the
-- same flat rate as draining to a sink, but only while a stores table says the
-- receiver has room -- a full tank at the far end blocks the run exactly like
-- schematicFluidPathsTest's own "another tank blocks it" case (-5/-6 there),
-- which never passes stores into computeFlow at all and so never finds room.
function schematicFluidGravityTankToTankTest()
    local types = { A = "source", B = "source" }
    local function build(mark)
        local wires = { { id = "p", fromElementId = "A", toElementId = "B", gravityDirection = mark } }
        local graph = ModelGraph.buildGraph({ { id = "A" }, { id = "B" } }, {}, wires, types)
        return wires, graph
    end
    local function tanks(a, b)
        return { tankMaxCapacity = 100, fillPercent = a }, { tankMaxCapacity = 100, fillPercent = b }
    end
    local rate = ModelFluid.DRAIN_RATE * 10 -- gallons in 10 seconds, that percent of a 100-gallon tank
    local cases = {
        { mark = "forward", supplier = "A", receiver = "B" },
        { mark = "reverse", supplier = "B", receiver = "A" },
    }

    -- Moves the same amount off the supplier as lands on the receiver, whichever
    -- element the gravityDirection marking actually names as upstream.
    for _, case in ipairs(cases) do
        local wires, graph = build(case.mark)
        local fills = { A = 0, B = 0 }
        fills[case.supplier] = 50
        local a, b = tanks(fills.A, fills.B)
        local stores = { A = a, B = b }
        ModelFluid.step(ModelFluid.computeFlow(graph, wires, {}, nil, nil, stores), stores, {}, 10)
        if math.abs(stores[case.supplier].fillPercent - (50 - rate)) > 0.0001 then return -1 end
        if math.abs(stores[case.receiver].fillPercent - rate) > 0.0001 then return -2 end
        if not wires[1].fluidMoving then return -3 end
    end

    -- A full receiver blocks the run and holds the supplier back, either way round.
    for _, case in ipairs(cases) do
        local wires, graph = build(case.mark)
        local fills = { A = 0, B = 0 }
        fills[case.supplier], fills[case.receiver] = 50, 100
        local a, b = tanks(fills.A, fills.B)
        local stores = { A = a, B = b }
        ModelFluid.step(ModelFluid.computeFlow(graph, wires, {}, nil, nil, stores), stores, {}, 10)
        if stores[case.supplier].fillPercent ~= 50 or stores[case.receiver].fillPercent ~= 100 or wires[1].fluidMoving then
            return -4
        end
    end

    -- No stores table passed to computeFlow at all: unchanged from before this
    -- feature existed -- a tank piped to a tank still loses nothing.
    local wires, graph = build("forward")
    local a, b = tanks(50, 0)
    ModelFluid.step(ModelFluid.computeFlow(graph, wires, {}), { A = a, B = b }, {}, 10)
    if a.fillPercent ~= 50 or b.fillPercent ~= 0 then return -5 end

    -- Stops exactly at the receiver topping out, mid-transfer.
    wires, graph = build("forward")
    a, b = tanks(50, 99.95)
    local stores = { A = a, B = b }
    local flow = ModelFluid.computeFlow(graph, wires, {}, nil, nil, stores)
    ModelFluid.step(flow, stores, {}, 10)
    if b.fillPercent ~= 100 or math.abs(a.fillPercent - 49.95) > 0.0001 then return -6 end
    return 1
end

-- A pipe reads as moving only while fluid runs through it: not with a valve shut
-- or a pump off, and not once it has run dry, and never when nothing's marked.
function schematicFluidMovingTest()
    local function run(types, wires, conducting, offSources, tank)
        local elements, controls = {}, {}
        for id in pairs(types) do table.insert(elements, { id = id }) end
        local graph = ModelGraph.buildGraph(elements, controls, wires, types)
        ModelFluid.step(ModelFluid.computeFlow(graph, wires, conducting or {}, offSources), { T = tank }, { p = 10, q = 10 }, 0.25)
        return wires[1].fluidMoving
    end
    local pipe = function() return { { id = "p", fromElementId = "T", toElementId = "E", gravityDirection = "forward" } } end
    local throughValve = function() return {
        { id = "p", fromElementId = "T", toElementId = "V", gravityDirection = "forward" },
        { id = "q", fromElementId = "V", toElementId = "E", gravityDirection = "forward" },
    } end
    local types = { T = "source", E = "sink" }
    local valved = { T = "source", V = "gate", E = "sink" }
    if run(types, pipe(), nil, nil, { tankMaxCapacity = 10 }) ~= true then return -1 end
    if run(valved, throughValve(), { V = true }, nil, { tankMaxCapacity = 10 }) ~= true then return -2 end
    if run(valved, throughValve(), {}, nil, { tankMaxCapacity = 10 }) ~= false then return -3 end
    if run(types, pipe(), nil, { T = true }, nil) ~= false then return -4 end

    -- A dry tank's pipe keeps moving while it empties, then stops.
    local wires = pipe()
    wires[1].fluidPercent = 1
    if run(types, wires, nil, nil, { tankMaxCapacity = 10, fillPercent = 0 }) ~= false then return -5 end
    wires = pipe()
    wires[1].fluidPercent = 100
    if run(types, wires, nil, nil, { tankMaxCapacity = 10, fillPercent = 0 }) ~= true then return -6 end

    -- A marking taken off a pipe that was moving clears it.
    wires = pipe()
    wires[1].fluidMoving = true
    wires[1].gravityDirection = nil
    if run(types, wires, nil, nil, { tankMaxCapacity = 10 }) ~= false then return -7 end
    return 1
end

-- A tank's fluid runs out at a constant rate, its pipe empties after it, the
-- source stays on until that's done, and refilling the tank fills the pipe.
function schematicFluidEmptiesTest()
    local wires = { { id = "p", fromElementId = "T", toElementId = "E", gravityDirection = "forward" } }
    local graph = ModelGraph.buildGraph({ { id = "T" }, { id = "E" } }, {}, wires, { T = "source", E = "sink" })
    local flow = ModelFluid.computeFlow(graph, wires, {})
    local tank = { tankMaxCapacity = 1, fillPercent = 50 }
    local stores, units = { T = tank }, { p = 30 }
    local _, feeding = ModelFluid.step(flow, stores, units, 2)
    if math.abs(tank.fillPercent - 30) > 0.0001 or wires[1].fluidPercent or not feeding.T then return -1 end
    ModelFluid.step(flow, stores, units, 1)
    if math.abs(tank.fillPercent - 20) > 0.0001 or wires[1].fluidPercent then return -2 end
    -- 2 more seconds runs the tank dry, and the pipe starts emptying straight
    -- after: 30 units is 0.3 gallons, 3 seconds at 0.1 a second.
    ModelFluid.step(flow, stores, units, 2)
    if tank.fillPercent ~= 0 or math.abs(wires[1].fluidPercent - 100 / 3) > 0.0001 then return -3 end
    _, feeding = ModelFluid.step(flow, stores, units, 0.5)
    if math.abs(wires[1].fluidPercent - 100 / 6) > 0.0001 or not feeding.T then return -4 end
    _, feeding = ModelFluid.step(flow, stores, units, 1)
    if wires[1].fluidPercent ~= 0 or feeding.T then return -5 end
    tank.fillPercent = 10
    ModelFluid.step(flow, stores, units, 0.1)
    if wires[1].fluidPercent ~= nil then return -6 end
    -- No capacity entered: no percent to work with, so nothing changes.
    local unknown = {}
    ModelFluid.step(flow, { T = unknown }, units, 10)
    if unknown.fillPercent ~= nil or wires[1].fluidPercent ~= nil then return -7 end
    return 1
end

-- A running pump moves fluid from the tank on its inlet to the tank on its outlet,
-- whichever way the pipes' gravity markings point, and stops when it can't.
function schematicFluidPumpTransferTest()
    local PORTS = { { flow = "in" }, { flow = "out" } }
    local types = { A = "source", B = "source", P = "source", V = "gate" }
    local function build(wires, open, off, psi)
        local graph = ModelGraph.buildGraph({ { id = "A" }, { id = "B" } },
            { { id = "P", terminals = PORTS }, { id = "V" } }, wires, types)
        return ModelFluid.computeFlow(graph, wires, open or {}, off, { P = psi or 30 })
    end
    local function direct(aMark, bMark) return {
        { id = "p", fromElementId = "A", toElementId = "P", toTerminal = 1, gravityDirection = aMark },
        { id = "q", fromElementId = "B", toElementId = "P", toTerminal = 2, gravityDirection = bMark },
    } end
    local function tanks(a, b)
        return { tankMaxCapacity = 1000, fillPercent = a }, { tankMaxCapacity = 1000, fillPercent = b }
    end
    local gallons = 30 * ModelFluid.PUMP_RATE_PER_PSI * 3
    local percent = gallons / 1000 * 100

    -- Every combination of markings, none included: gravity doesn't enter into it.
    for _, marks in ipairs({ { nil, nil }, { "forward", "reverse" }, { "reverse", "forward" }, { "forward", "forward" } }) do
        local wires = direct(marks[1], marks[2])
        local a, b = tanks(50, 0)
        ModelFluid.step(build(wires), { A = a, B = b }, {}, 3)
        if math.abs(a.fillPercent - (50 - percent)) > 0.0001 or math.abs(b.fillPercent - percent) > 0.0001 then return -1 end
        if not wires[1].fluidMoving or not wires[2].fluidMoving then return -2 end
        -- The way the fluid goes, not the way each wire happens to be drawn.
        if wires[1].pumpedDirection ~= "forward" or wires[2].pumpedDirection ~= "reverse" then return -3 end
    end

    -- Off, or no pressure: nothing moves and nothing animates.
    for _, flowArgs in ipairs({ { nil, { P = true }, 30 }, { nil, nil, 0 } }) do
        local wires = direct("forward", "reverse")
        local a, b = tanks(50, 0)
        ModelFluid.step(build(wires, flowArgs[1], flowArgs[2], flowArgs[3]), { A = a, B = b }, {}, 3)
        if a.fillPercent ~= 50 or b.fillPercent ~= 0 then return -4 end
        if wires[1].fluidMoving or wires[1].pumpedDirection then return -5 end
    end

    -- Stops exactly at the supplier running dry, and at the receiver filling up.
    local wires = direct()
    local a, b = tanks(0.5, 0)
    local flow = build(wires)
    ModelFluid.step(flow, { A = a, B = b }, {}, 100)
    if a.fillPercent ~= 0 or math.abs(b.fillPercent - 0.5) > 0.0001 then return -6 end
    ModelFluid.step(flow, { A = a, B = b }, {}, 1)
    if wires[1].fluidMoving then return -7 end
    a, b = tanks(50, 99.5)
    ModelFluid.step(flow, { A = a, B = b }, {}, 100)
    if b.fillPercent ~= 100 or math.abs(a.fillPercent - 49.5) > 0.0001 then return -8 end
    ModelFluid.step(flow, { A = a, B = b }, {}, 1)
    if wires[1].fluidMoving then return -9 end

    -- A shut valve on the outlet side dead-heads it; open, it passes.
    local function valved() return {
        { id = "p", fromElementId = "A", toElementId = "P", toTerminal = 1 },
        { id = "q", fromElementId = "P", fromTerminal = 2, toElementId = "V" },
        { id = "r", fromElementId = "V", toElementId = "B" },
    } end
    wires = valved()
    a, b = tanks(50, 0)
    ModelFluid.step(build(wires), { A = a, B = b }, {}, 3)
    if a.fillPercent ~= 50 or wires[3].fluidMoving then return -10 end
    wires = valved()
    ModelFluid.step(build(wires, { V = true }), { A = a, B = b }, {}, 3)
    if math.abs(b.fillPercent - percent) > 0.0001 or not wires[3].fluidMoving then return -11 end

    -- Nothing on its inlet: nothing to draw, whatever's on the outlet.
    wires = { { id = "q", fromElementId = "P", fromTerminal = 2, toElementId = "B" } }
    a, b = tanks(50, 0)
    ModelFluid.step(build(wires), { A = a, B = b }, {}, 3)
    if b.fillPercent ~= 0 or wires[1].fluidMoving then return -12 end
    return 1
end

-- A driven ejector scavenges its suction tank into its discharge, even when that's
-- the tank its pump draws from. Without motive flow it pumps nothing, but gravity
-- still drains through it like an open check valve.
function schematicFluidEjectorTest()
    local item
    for _, system in ipairs(SCHEMATIC_CATALOG) do
        for _, candidate in ipairs(system.items) do
            if candidate.label == "EJECTOR" then item = candidate end
        end
    end
    if not item or not love.filesystem.getInfo(item.spritePath) then return -1 end
    local t = item.terminals
    if not (t[1].flow == "in" and not t[1].suction and t[2].flow == "in" and t[2].suction and t[3].flow == "out") then return -2 end
    -- Suction sits at the center and leaves vertically, so a pipe can reach it
    -- from above or below without turning the ejector.
    if t[2].x ~= 0 or t[2].y ~= 0 or t[2].exitX ~= 0 or t[2].exitY == 0 then return -14 end

    local types = { C = "source", W = "source", E = "sink", P = "source", V = "gate", X = "directionalGate" }
    local function build(wires, open, off)
        local graph = ModelGraph.buildGraph({ { id = "C" }, { id = "W" }, { id = "E" }, { id = "X", terminals = item.terminals } },
            { { id = "P", terminals = _FLUID_PUMP_TERMINALS }, { id = "V" } }, wires, types)
        return ModelFluid.computeFlow(graph, wires, open or {}, off, { P = 30 })
    end
    -- C -> pump -> valve -> ejector motive, wing tank on suction, discharge to `into`.
    local function layout(into) return {
        { id = "inlet", fromElementId = "C", toElementId = "P", toTerminal = 1 },
        { id = "out", fromElementId = "P", fromTerminal = 2, toElementId = "V" },
        { id = "motive", fromElementId = "V", toElementId = "X", toTerminal = 1 },
        { id = "suction", fromElementId = "W", toElementId = "X", toTerminal = 2 },
        { id = "discharge", fromElementId = "X", fromTerminal = 3, toElementId = into },
    } end
    local function tank(percent) return { tankMaxCapacity = 1000, fillPercent = percent } end
    local rate = 30 * ModelFluid.PUMP_RATE_PER_PSI * 3 * ModelFluid.EJECTOR_ENTRAINMENT
    local percent = rate / 1000 * 100
    local function close(a, b) return math.abs(a - b) < 0.0001 end

    -- Discharging back into the pump's own tank: only the wing tank's fuel moves.
    local wires = layout("C")
    local c, w = tank(50), tank(40)
    ModelFluid.step(build(wires, { V = true }), { C = c, W = w }, {}, 3)
    if not close(w.fillPercent, 40 - percent) or not close(c.fillPercent, 50 + percent) then return -3 end
    for _, wire in ipairs(wires) do
        if not wire.fluidMoving then return -4 end
    end
    if wires[4].pumpedDirection ~= "forward" or wires[5].pumpedDirection ~= "forward" then return -5 end

    -- Pump off, or the motive line shut: nothing moves.
    for _, args in ipairs({ { { V = true }, { P = true } }, { {}, nil } }) do
        wires = layout("C")
        c, w = tank(50), tank(40)
        ModelFluid.step(build(wires, args[1], args[2]), { C = c, W = w }, {}, 3)
        if c.fillPercent ~= 50 or w.fillPercent ~= 40 or wires[4].fluidMoving then return -6 end
    end

    -- An empty wing tank: motive fuel still circulates, with nothing on the suction line.
    wires = layout("C")
    c, w = tank(50), tank(0)
    ModelFluid.step(build(wires, { V = true }), { C = c, W = w }, {}, 3)
    if c.fillPercent ~= 50 or w.fillPercent ~= 0 then return -7 end
    if wires[4].fluidMoving or not wires[3].fluidMoving or not wires[5].fluidMoving then return -8 end

    -- A full collector takes no more, so the wing tank stops there.
    wires = layout("C")
    c, w = tank(100), tank(40)
    ModelFluid.step(build(wires, { V = true }), { C = c, W = w }, {}, 3)
    if w.fillPercent ~= 40 or wires[4].fluidMoving then return -9 end

    -- Discharging to an engine: the pump's own tank feeds it too.
    wires = layout("E")
    c, w = tank(50), tank(40)
    ModelFluid.step(build(wires, { V = true }), { C = c, W = w }, {}, 3)
    if not close(c.fillPercent, 50 - percent) or not close(w.fillPercent, 40 - percent) then return -10 end

    -- The pump on the suction port and the wing tank on the motive port: nothing
    -- draws that tank, and the pump's own fuel still reaches the engine.
    wires = {
        { id = "inlet", fromElementId = "C", toElementId = "P", toTerminal = 1 },
        { id = "out", fromElementId = "P", fromTerminal = 2, toElementId = "X", toTerminal = 2 },
        { id = "wing", fromElementId = "W", toElementId = "X", toTerminal = 1 },
        { id = "discharge", fromElementId = "X", fromTerminal = 3, toElementId = "E" },
    }
    c, w = tank(50), tank(40)
    ModelFluid.step(build(wires), { C = c, W = w }, {}, 3)
    if w.fillPercent ~= 40 or not close(c.fillPercent, 50 - percent) or wires[3].fluidMoving then return -11 end

    -- No pump at all: the suction line stays still.
    wires = { { id = "suction", fromElementId = "W", toElementId = "X", toTerminal = 2 },
        { id = "discharge", fromElementId = "X", fromTerminal = 3, toElementId = "C" } }
    c, w = tank(50), tank(40)
    ModelFluid.step(build(wires), { C = c, W = w }, {}, 3)
    if w.fillPercent ~= 40 or wires[1].fluidMoving then return -12 end

    -- No pump, but a gravity-marked run through the ejector to an engine: the wing
    -- tank drains at the gravity rate.
    wires = { { id = "suction", fromElementId = "W", toElementId = "X", toTerminal = 2, gravityDirection = "forward" },
        { id = "discharge", fromElementId = "X", fromTerminal = 3, toElementId = "E", gravityDirection = "forward" } }
    w = tank(40)
    ModelFluid.step(build(wires, nil, { P = true }), { W = w }, {}, 3)
    if not close(w.fillPercent, 40 - ModelFluid.DRAIN_RATE * 3 / 1000 * 100) or not wires[1].fluidMoving then return -13 end
    return 1
end

-- A tank's center label: quantity when there's a capacity, level, then pressure,
-- reading zero when nothing's pressurizing it.
function schematicTankCenterTextTest()
    if _tankCenterText({ tankMaxCapacity = 5000, fillPercent = 69 }, "30PSI", "PSI") ~= "3450 GAL\n69%\n30 PSI" then return -1 end
    if _tankCenterText({ tankMaxCapacity = 50, fillPercent = 10 }, nil, "PSI") ~= "5.0 GAL\n10%\n0 PSI" then return -2 end
    if _tankCenterText({ fillPercent = 25 }, "1500PSI", "PSI") ~= "25%\n1500 PSI" then return -3 end
    if _tankCenterText({ tankMaxCapacity = 200 }, nil, "PSI") ~= "200 GAL\n100%\n0 PSI" then return -4 end
    -- Only what stores liquid gets one: not a pump, a manifold or a dry-system source.
    local piped = { connectorNoun = "PIPE" }
    if not _holdsFluid(piped, { componentType = "source", shapeType = "rect" }) then return -5 end
    if _holdsFluid(piped, { componentType = "source" }) then return -6 end
    if _holdsFluid(piped, { componentType = "path", shapeType = "rect" }) then return -7 end
    if _holdsFluid({ connectorNoun = "WIRE" }, { componentType = "source", shapeType = "rect" }) then return -8 end
    return 1
end

-- Builds a lone reshapable 3x3 square at the top-left of a fresh test canvas,
-- so the real press/move/release handlers can drive it. Returns the canvas,
-- the element, and a function that undoes the setup.
local function _reshapeTestSetup(canvasName)
    gdsGui_schematic_delete(canvasName)
    gdsGui_schematic_create(canvasName, "UnitTestPage", 0, 0, "LT", 1, 1)
    local canvas
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == canvasName then canvas = c end
    end
    -- "UnitTestPage" isn't a real page, so it's made the active one just for
    -- this test; the handlers below skip any canvas that isn't on-screen.
    local previousPage = globApp.currentPageIndex
    local testPage = { index = -1, name = "UnitTestPage" }
    table.insert(pages, testPage)
    globApp.currentPageIndex = testPage.index
    canvas.zoom = 8
    gdsGui_schematic_setReshapableKind(canvasName, {{shapeType = "rect", componentType = "source"}})
    local w, h = 6 / canvas.contentW, 6 / canvas.contentH
    gdsGui_schematic_addElement(canvasName, "tank", "rect", 0, 0, w, h, "T", nil, nil, nil, nil, "source")
    return canvas, canvas.elements[1], function()
        gdsGui_schematic_delete(canvasName)
        globApp.currentPageIndex = previousPage
        for i = #pages, 1, -1 do
            if pages[i] == testPage then table.remove(pages, i) end
        end
    end
end

-- EDIT PATH: dragging a "+" puts a bend point where it's dropped, snapped to the
-- grid, and the route runs through it; tapping a point removes it, undo puts it
-- back, tapping away finishes, and RESET PATH goes back to the automatic route.
function schematicWirePathTest()
    local canvas, _, restore = _reshapeTestSetup("unitTestCanvasWirePath")
    local result = 1
    local zoom = canvas.zoom
    local x0, y0 = canvas.x + canvas.panX, canvas.y + canvas.panY
    local function px(wx, wy) return x0 + wx * zoom, y0 + wy * zoom end
    gdsGui_schematic_addElement(canvas.name, "other", "rect", 24 / canvas.contentW, 24 / canvas.contentH,
        6 / canvas.contentW, 6 / canvas.contentH, "O")
    gdsGui_schematic_addWire(canvas.name, "w", "tank", "other")
    local function wire() return canvas.wires[1] end
    local function choose(option)
        canvas._wireEditTargetId = "w"
        gdsGui_schematic_internal_onWireEditChosen(canvas.name, nil, option)
    end
    local function offered(option)
        gdsGui_schematic_openWireEditMenu(canvas.name, "w")
        local found = false
        for _, text in ipairs(canvas.menu.options) do found = found or text == option end
        canvas.menu = nil
        return found
    end
    local function tap(x, y)
        gdsGui_schematic_pressed("t", x, y)
        gdsGui_schematic_released("t", x, y)
    end
    local function drag(x1, y1, x2, y2)
        gdsGui_schematic_pressed("t", x1, y1)
        gdsGui_schematic_moved("t", (x1 + x2) / 2, (y1 + y2) / 2)
        gdsGui_schematic_moved("t", x2, y2)
        gdsGui_schematic_released("t", x2, y2)
    end
    local function handle(kind, index)
        for _, h in ipairs(_wirePath.handles(canvas, wire(), _wirePath.plan(canvas, wire()))) do
            if h.kind == kind and h.index == index then return h end
        end
    end
    local function passesThrough(wx, wy)
        local tx, ty = px(wx, wy)
        for _, seg in ipairs(_wirePath.plan(canvas, wire()).segments) do
            if math.abs(seg[3] - tx) < 0.01 and math.abs(seg[4] - ty) < 0.01 then return true end
        end
        return false
    end

    if not offered("EDIT PATH") or offered("RESET PATH") then result = -1 end
    choose("EDIT PATH")
    if not canvas.pathEdit or canvas.pathEdit.wireId ~= "w" then restore() return -2 end

    -- A press on a "+" that turns into a pinch adds nothing.
    local plus = handle("insert", 1)
    if not plus then restore() return -3 end
    local zoomBefore, panXBefore, panYBefore = canvas.zoom, canvas.panX, canvas.panY
    gdsGui_schematic_pressed("t", plus.x, plus.y)
    gdsGui_schematic_pressed("t2", px(2, 40))
    gdsGui_schematic_released("t2", px(2, 40))
    gdsGui_schematic_released("t", plus.x, plus.y)
    canvas.zoom, canvas.panX, canvas.panY = zoomBefore, panXBefore, panYBefore
    if wire().waypoints or not canvas.pathEdit then result = -12 end

    -- Dropped a little off the grid, it snaps to the nearest grid point.
    plus = handle("insert", 1)
    if not plus then restore() return -3 end
    local tx, ty = px(30, 4)
    drag(plus.x, plus.y, tx + 3, ty - 2)
    local points = wire().waypoints
    if not points or #points ~= 1 then
        result = -4
    elseif not passesThrough(30, 4) then
        result = -5
    end

    -- A tap on the point removes it; undo puts it back.
    local point = handle("point", 1)
    if point then tap(point.x, point.y) end
    if wire().waypoints then result = -6 end
    gdsGui_schematic_undo(canvas.name)
    if not wire().waypoints or #wire().waypoints ~= 1 then result = -7 end

    -- A second bend off the next stretch's "+", after the first.
    local plus2 = handle("insert", 2)
    if plus2 then
        local bx, by = px(40, 16)
        drag(plus2.x, plus2.y, bx, by)
    end
    points = wire().waypoints
    if not points or #points ~= 2 or not passesThrough(30, 4) or not passesThrough(40, 16) then result = -8 end

    -- Tapping away finishes; RESET PATH is offered and clears the path.
    tap(px(2, 40))
    if canvas.pathEdit then result = -9 end
    if not offered("RESET PATH") then result = -10 end
    choose("RESET PATH")
    if wire().waypoints then result = -11 end
    restore()
    return result
end

-- A center label fits what it can inside the outline: every line on a big tank,
-- only its first on a tank too short for more, and nothing on one too small to read.
function schematicCenterTextFitTest()
    local canvas, e, undo = _reshapeTestSetup("centerTextFitTest")
    local font = {
        getWidth = function(_, line) return #line * 7 end,
        getHeight = function() return 14 end,
    }
    local lines = { "1041 GAL", "21%", "0 PSI" }
    e.w, e.h = 20 / canvas.contentW, 2 / canvas.contentH
    local function fit(zoom)
        canvas.zoom = zoom
        return _shapePoly.fitCenterText(canvas, e, lines, font)
    end
    local big, bigScale, bigWidth = fit(40)
    local short, shortScale = fit(10)
    local tiny = fit(0.5)
    undo()
    if big ~= 3 or bigScale ~= 1 or bigWidth ~= 56 then return -1 end
    if short ~= 1 or shortScale ~= 1 then return -2 end
    if tiny ~= nil then return -3 end
    return 1
end

local function _reshapeTestTap(x, y)
    gdsGui_schematic_pressed("t", x, y)
    gdsGui_schematic_released("t", x, y)
end

-- Holding short of 2 seconds must not unlock anything; holding the full 2 and
-- then tapping twice lands in reshape mode, and one more tap returns to move.
function schematicReshapeGestureTest()
    local canvas, tank, restore = _reshapeTestSetup("unitTestCanvasReshape1")
    local x, y = canvas.x + canvas.panX + 24, canvas.y + canvas.panY + 24
    local result = 1
    gdsGui_schematic_pressed("t", x, y)
    gdsGui_schematic_update(1.9)
    if canvas.selectionMoveModeActive then result = -1 end
    gdsGui_schematic_update(0.2)
    gdsGui_schematic_released("t", x, y)
    if not canvas.selectionMoveModeActive or canvas.reshapeModeActive then result = -2 end
    _reshapeTestTap(x, y)
    if not canvas.rotateModeActive or canvas.reshapeModeActive then result = -3 end
    _reshapeTestTap(x, y)
    if canvas.rotateModeActive or not canvas.reshapeModeActive then result = -4 end
    _reshapeTestTap(x, y)
    if canvas.rotateModeActive or canvas.reshapeModeActive or not canvas.selectionMoveModeActive then result = -5 end
    restore()
    return result
end

-- Drags corner handles through the real handlers: only that corner moves (the
-- box growing to fit), its neighbors staying put, and undo restores the original.
function schematicReshapeCornerDragTest()
    local canvas, tank, restore = _reshapeTestSetup("unitTestCanvasReshape2")
    local cell = 16 -- 2 world units per grid unit at zoom 8
    local x0, y0 = canvas.x + canvas.panX, canvas.y + canvas.panY
    canvas.selectedElementId = "tank"
    canvas.selectionMoveModeActive, canvas.reshapeModeActive = true, true
    local result = 1

    -- Bottom-right corner, 1 right and 1 down: a 4x4 box, top-left unmoved.
    gdsGui_schematic_pressed("t", x0 + 3 * cell, y0 + 3 * cell)
    gdsGui_schematic_moved("t", x0 + 4 * cell, y0 + 4 * cell)
    gdsGui_schematic_released("t", x0 + 4 * cell, y0 + 4 * cell)
    if table.concat(tank.shapePoints or {}, ",") ~= "0,0,3,0,4,4,0,3" then result = -1 end
    if math.abs(tank.x) > 0.0001 or math.abs(tank.y) > 0.0001 then result = -2 end
    if math.abs(tank.w * canvas.contentW - 8) > 0.0001 or math.abs(tank.h * canvas.contentH - 8) > 0.0001 then result = -3 end

    -- Top-right corner pushed down: a slanted side, nothing else moving.
    gdsGui_schematic_pressed("t", x0 + 3 * cell, y0)
    gdsGui_schematic_moved("t", x0 + 3 * cell, y0 + 2 * cell)
    gdsGui_schematic_released("t", x0 + 3 * cell, y0 + 2 * cell)
    if table.concat(tank.shapePoints or {}, ",") ~= "0,0,3,2,4,4,0,3" then result = -4 end

    -- Dragged flat onto the line between its neighbors, a corner just goes away.
    gdsGui_schematic_pressed("t", x0 + 3 * cell, y0 + 2 * cell)
    gdsGui_schematic_moved("t", x0 + 2 * cell, y0 + 2 * cell)
    gdsGui_schematic_released("t", x0 + 2 * cell, y0 + 2 * cell)
    if table.concat(tank.shapePoints or {}, ",") ~= "0,0,4,4,0,3" then result = -5 end

    gdsGui_schematic_undo(canvas.name)
    gdsGui_schematic_undo(canvas.name)
    gdsGui_schematic_undo(canvas.name)
    if canvas.elements[1].shapePoints ~= nil or math.abs(canvas.elements[1].w * canvas.contentW - 6) > 0.0001 then result = -6 end
    restore()
    return result
end

-- Dragging a side, wherever along it, pulls a brand-new corner out of its exact
-- center, even on an odd-length side whose center isn't on the grid. A tap
-- creates nothing, it just leaves reshape mode like a tap on the body.
function schematicReshapeSideDragTest()
    local canvas, tank, restore = _reshapeTestSetup("unitTestCanvasReshape5")
    local cell = 16
    tank.x, tank.y = 8 / canvas.contentW, 8 / canvas.contentH
    local x0, y0 = canvas.x + canvas.panX + 4 * cell, canvas.y + canvas.panY + 4 * cell
    canvas.selectedElementId = "tank"
    canvas.selectionMoveModeActive, canvas.reshapeModeActive = true, true
    local result = 1

    -- Top side, grabbed 1 unit from its left end, pulled 2 straight up: the
    -- point rises from the center (1.5), not the grab spot, and the box's new
    -- top moves up on screen while the rest of the tank stays where it was.
    gdsGui_schematic_pressed("t", x0 + 1 * cell, y0)
    gdsGui_schematic_moved("t", x0 + 1 * cell, y0 - 2 * cell)
    if table.concat(tank.shapePoints or {}, ",") ~= "0,2,1.5,0,3,2,3,5,0,5" then result = -1 end
    if math.abs(tank.y * canvas.contentH - 4) > 0.0001 then result = -9 end
    -- Dragged back to the side, the new point is gone again, live.
    gdsGui_schematic_moved("t", x0 + 1 * cell, y0)
    if tank.shapePoints ~= nil then result = -2 end
    gdsGui_schematic_moved("t", x0 + 1 * cell, y0 + 1 * cell)
    gdsGui_schematic_released("t", x0 + 1 * cell, y0 + 1 * cell)
    if table.concat(tank.shapePoints or {}, ",") ~= "0,0,1.5,1,3,0,3,3,0,3" then result = -3 end
    local _, _, _, _, p = _shapePoly.frame(canvas, tank)
    if #p.corners ~= 5 or #p.triangles ~= 3 then result = -4 end
    -- The notch it left is outside the body now, and just below its tip isn't.
    if _shapePoly.containsPoint(canvas, tank, x0 + 1.5 * cell, y0 + 0.5 * cell) then result = -5 end
    if not _shapePoly.containsPoint(canvas, tank, x0 + 1.5 * cell, y0 + 1.5 * cell) then result = -6 end

    -- Tapped rather than dragged: same shape, and back around to move mode.
    local before = tank.shapePoints
    gdsGui_schematic_pressed("t", x0 + 3 * cell, y0 + 1.5 * cell)
    gdsGui_schematic_released("t", x0 + 3 * cell, y0 + 1.5 * cell)
    if tank.shapePoints ~= before then result = -7 end
    if canvas.reshapeModeActive or not canvas.selectionMoveModeActive then result = -8 end
    restore()
    return result
end

-- An outline that crosses or touches itself, or has no area, isn't a valid shape.
function schematicReshapeRejectsCrossingTest()
    if _shapePoly.encode({ 0, 0, 2, 2, 2, 0, 0, 2 }) then return -1 end
    if _shapePoly.encode({ 0, 0, 3, 0, 1, 0 }) then return -2 end
    if _shapePoly.encode({ 0, 0, 4, 0, 4, 4, 2, 0, 0, 4 }) then return -3 end
    return 1
end

-- Tanks saved as rows of grid squares come back as the same outline.
function schematicReshapeMigratesRowsTest()
    local function traced(rows) return table.concat(_shapePoly.pointsFromRows(rows), ",") end
    if traced({ "###", "###" }) ~= "0,0,3,0,3,2,0,2" then return -1 end
    if traced({ "#..", "#..", "###" }) ~= "0,0,1,0,1,2,3,2,3,3,0,3" then return -2 end
    if traced({ "###..", "#####", "#####", "#####" }) ~= "0,0,3,0,3,1,5,1,5,4,0,4" then return -3 end
    if traced({ ".##", "###" }) ~= "1,0,3,0,3,2,0,2,0,1,1,1" then return -4 end
    return 1
end

-- ADD WIRE on an element with two or more ports asks which one first: a tap off
-- every port cancels, a tap on one keeps it for the next drag, and a drag from
-- one runs straight from it. An ejector's suction port can be picked the same way.
function schematicWirePortPickTest()
    local canvas, tank, restore = _reshapeTestSetup("unitTestCanvasPortPick")
    local result = 1
    local cell = 16 -- 2 world units per grid unit at zoom 8
    local x0, y0 = canvas.x + canvas.panX, canvas.y + canvas.panY
    local function choose(id, option)
        canvas._elementEditTargetId = id
        gdsGui_schematic_internal_onElementEditChosen(canvas.name, nil, option)
    end
    local function tap(x, y)
        gdsGui_schematic_pressed("t", x, y)
        gdsGui_schematic_released("t", x, y)
    end
    local function drag(x1, y1, x2, y2)
        gdsGui_schematic_pressed("t", x1, y1)
        gdsGui_schematic_moved("t", x2, y2)
        gdsGui_schematic_released("t", x2, y2)
    end
    local function lastWire() return canvas.wires[#canvas.wires] end

    -- Port 1 on the tank's right side, port 2 on its top; a target off to the right.
    choose("tank", "ADD PORT")
    tap(x0 + 3 * cell + 5, y0 + 1.5 * cell)
    choose("tank", "ADD PORT")
    tap(x0 + 1.5 * cell, y0)
    if not tank.terminals or #tank.terminals ~= 2 then restore() return -1 end
    gdsGui_schematic_addElement(canvas.name, "other", "rect", 14 / canvas.contentW, 0, 6 / canvas.contentW, 6 / canvas.contentH, "O")
    local otherX, otherY = x0 + 8.5 * cell, y0 + 1.5 * cell

    -- Asks for a port rather than arming the drag outright.
    choose("tank", "ADD WIRE")
    if canvas.pendingWirePortPick ~= "tank" or canvas.pendingWireFromId then result = -2 end
    -- A tap on no port cancels.
    tap(x0 + 1.5 * cell, y0 + 12 * cell)
    if canvas.pendingWirePortPick or canvas.pendingWireFromId or #canvas.wires ~= 0 then result = -3 end

    -- A tap on the top port keeps it; a drag starting by the right port still
    -- leaves from the top one.
    choose("tank", "ADD WIRE")
    tap(x0 + 1.5 * cell, y0 + 1)
    if canvas.pendingWireFromId ~= "tank" or canvas.pendingWireFromTerminal ~= 2 or #canvas.wires ~= 0 then result = -4 end
    drag(x0 + 3 * cell + 2, y0 + 1.5 * cell, otherX, otherY)
    if #canvas.wires ~= 1 or lastWire().fromElementId ~= "tank" or lastWire().fromTerminal ~= 2 then result = -5 end
    if canvas.pendingWireFromId or canvas.pendingWireFromTerminal then result = -6 end

    -- A drag straight off the right port runs from it.
    choose("tank", "ADD WIRE")
    drag(x0 + 3 * cell, y0 + 1.5 * cell, otherX, otherY)
    if #canvas.wires ~= 2 or lastWire().fromTerminal ~= 1 then result = -7 end

    -- A drag off a port to nothing disarms, and so does a miss after a tap kept it.
    choose("tank", "ADD WIRE")
    drag(x0 + 1.5 * cell, y0 + 1, x0 + 1.5 * cell, y0 + 12 * cell)
    if canvas.pendingWirePortPick or canvas.pendingWireFromId or #canvas.wires ~= 2 then result = -12 end
    choose("tank", "ADD WIRE")
    tap(x0 + 1.5 * cell, y0 + 1)
    drag(x0 + 3 * cell + 2, y0 + 1.5 * cell, x0 + 1.5 * cell, y0 + 12 * cell)
    if canvas.pendingWirePortPick or canvas.pendingWireFromId or #canvas.wires ~= 2 then result = -13 end

    -- An ejector: its suction port, picked by tap, holds the pipe.
    local item
    for _, system in ipairs(SCHEMATIC_CATALOG) do
        for _, candidate in ipairs(system.items) do
            if candidate.label == "EJECTOR" then item = candidate end
        end
    end
    gdsGui_schematic_addElement(canvas.name, "ej", "diode", 0, 20 / canvas.contentH, 6 / canvas.contentW, 6 / canvas.contentH,
        "EJ", nil, nil, nil, nil, "directionalGate", item.terminals)
    choose("ej", "ADD WIRE")
    if canvas.pendingWirePortPick ~= "ej" then result = -8 end
    tap(x0 + 1.5 * cell, y0 + 11.5 * cell) -- the suction port, dead center
    if canvas.pendingWireFromTerminal ~= 2 then result = -9 end
    drag(x0 + 1.5 * cell, y0 + 10.5 * cell, otherX, otherY)
    if #canvas.wires ~= 3 or lastWire().fromElementId ~= "ej" or lastWire().fromTerminal ~= 2 then result = -10 end

    -- An element with a single port (or none) skips the question.
    gdsGui_schematic_addElement(canvas.name, "plain", "rect", 14 / canvas.contentW, 20 / canvas.contentH, 6 / canvas.contentW, 6 / canvas.contentH, "P")
    choose("plain", "ADD WIRE")
    if canvas.pendingWirePortPick or canvas.pendingWireFromId ~= "plain" then result = -11 end
    gdsGui_schematic_cancelPlacement(canvas.name)
    restore()
    return result
end

-- MOVE PORT: a tap on a port, then a tap on the tank's edge, moves it there with
-- its pipes still on it. A tap off every port, or onto another port, changes
-- nothing; undo puts it back; a tank with no ports isn't offered it.
function schematicTankMovePortTest()
    local canvas, tank, restore = _reshapeTestSetup("unitTestCanvasMovePort")
    local result = 1
    local cell = 16 -- 2 world units per grid unit at zoom 8
    local x0, y0 = canvas.x + canvas.panX, canvas.y + canvas.panY
    local function arm(option)
        gdsGui_schematic_openElementEditMenu(canvas.name, "tank")
        local offered = false
        for _, text in ipairs(canvas.menu.options) do offered = offered or text == option end
        canvas.menu = nil
        canvas._elementEditTargetId = "tank"
        gdsGui_schematic_internal_onElementEditChosen(canvas.name, nil, option)
        return offered
    end
    local function tap(x, y)
        gdsGui_schematic_pressed("t", x, y)
        gdsGui_schematic_released("t", x, y)
    end
    local function near(a, b) return math.abs(a - b) < 0.0001 end
    local function onRight(t) return t and near(t.x, 0.5) and near(t.y, 0) and near(t.exitX, 1) and near(t.exitY, 0) end

    if arm("MOVE PORT") then result = -1 end
    gdsGui_schematic_cancelPlacement(canvas.name)

    -- One port on the right side, with a pipe on it.
    gdsGui_schematic_addElement(canvas.name, "other", "rect", 0.5, 0.5, 6 / canvas.contentW, 6 / canvas.contentH, "O")
    gdsGui_schematic_addWire(canvas.name, "w1", "tank", "other")
    arm("ADD PORT")
    tap(x0 + 3 * cell + 5, y0 + 1.5 * cell)
    if not tank.terminals or not onRight(tank.terminals[1]) or canvas.wires[1].fromTerminal ~= 1 then
        restore()
        return -2
    end

    -- A first tap off every port cancels.
    if not arm("MOVE PORT") then result = -3 end
    tap(x0 + 18 * cell, y0 + 18 * cell)
    if canvas.pendingPort or not onRight(tank.terminals[1]) then result = -4 end

    -- The port, then the top edge: it moves there, facing up, and keeps its pipe.
    arm("MOVE PORT")
    tap(x0 + 3 * cell, y0 + 1.5 * cell)
    if not canvas.pendingPort or canvas.pendingPort.moving ~= 1 then result = -5 end
    tap(x0 + 1.5 * cell, y0)
    local t = tank.terminals[1]
    if #tank.terminals ~= 1 or not near(t.x, 0) or not near(t.y, -0.5) or not near(t.exitY, -1) then result = -6 end
    if canvas.wires[1].fromTerminal ~= 1 or canvas.pendingPort then result = -7 end

    -- Undo puts it back.
    gdsGui_schematic_undo(canvas.name)
    tank = canvas.elements[1]
    if not onRight(tank.terminals[1]) then result = -8 end

    -- Onto another port's spot: nothing moves, and it disarms.
    arm("ADD PORT")
    tap(x0 + 1.5 * cell, y0)
    arm("MOVE PORT")
    tap(x0 + 3 * cell, y0 + 1.5 * cell)
    tap(x0 + 1.5 * cell, y0)
    if #tank.terminals ~= 2 or not onRight(tank.terminals[1]) or canvas.pendingPort then result = -9 end

    gdsGui_schematic_cancelPlacement(canvas.name)
    restore()
    return result
end

-- A tank's ports: placed by tap on its outline at any rotation, they hold its pipes,
-- follow a reshape, flip with a mirror, and undo and remove cleanly.
function schematicTankPortsTest()
    local canvas, tank, restore = _reshapeTestSetup("unitTestCanvasPorts")
    local result = 1
    local cell = 16 -- 2 world units per grid unit at zoom 8
    local x0, y0 = canvas.x + canvas.panX, canvas.y + canvas.panY
    local function arm(option)
        gdsGui_schematic_openElementEditMenu(canvas.name, "tank")
        local offered = false
        for _, text in ipairs(canvas.menu.options) do offered = offered or text == option end
        canvas.menu = nil
        canvas._elementEditTargetId = "tank"
        gdsGui_schematic_internal_onElementEditChosen(canvas.name, nil, option)
        return offered
    end
    local function tap(x, y)
        gdsGui_schematic_pressed("t", x, y)
        gdsGui_schematic_released("t", x, y)
    end
    local function near(a, b) return math.abs(a - b) < 0.0001 end

    -- Nothing to remove yet; a tap just off the right side lands on it, facing out.
    if arm("REMOVE PORT") then result = -1 end
    gdsGui_schematic_cancelPlacement(canvas.name)
    gdsGui_schematic_addElement(canvas.name, "other", "rect", 0.5, 0.5, 6 / canvas.contentW, 6 / canvas.contentH, "O")
    gdsGui_schematic_addWire(canvas.name, "w1", "tank", "other")
    if not arm("ADD PORT") then result = -2 end
    tap(x0 + 3 * cell + 5, y0 + 1.5 * cell)
    local t = tank.terminals and tank.terminals[1]
    if not t or not near(t.x, 0.5) or not near(t.y, 0) or not near(t.exitX, 1) or not near(t.exitY, 0) then
        restore()
        return -3
    end
    -- A pipe already on the tank moves to the port.
    if canvas.wires[1].fromTerminal ~= 1 then result = -4 end
    if canvas.pendingPort then result = -5 end

    -- A tap well away from the tank cancels; one on the same spot adds nothing.
    arm("ADD PORT")
    tap(x0 + 18 * cell, y0 + 18 * cell)
    if #tank.terminals ~= 1 or canvas.pendingPort then result = -6 end
    arm("ADD PORT")
    tap(x0 + 3 * cell, y0 + 1.5 * cell)
    if #tank.terminals ~= 1 then result = -7 end

    -- Undo takes a port back off, and the pipe it had settled.
    arm("ADD PORT")
    tap(x0 + 1.5 * cell, y0)
    if #tank.terminals ~= 2 or not near(tank.terminals[2].y, -0.5) or not near(tank.terminals[2].exitY, -1) then result = -8 end
    gdsGui_schematic_undo(canvas.name)
    tank = canvas.elements[1]
    if #tank.terminals ~= 1 then result = -9 end

    -- At a turned angle the tap still means the point under the finger.
    tank.rotation = 90
    local cx, cy, cw, ch, p = _shapePoly.frame(canvas, tank)
    local wx, wy = _shapePoly.toWorld(cx, cy, cw, ch, p, 90, 1.5, 0)
    arm("ADD PORT")
    tap(wx, wy)
    if not tank.terminals[2] or not near(tank.terminals[2].y, -0.5) or not near(tank.terminals[2].exitY, -1) then
        restore()
        return -10
    end
    tank.rotation = 0

    -- Removing a port renumbers the pipe on the port after it, and one on the
    -- removed port goes to the one left.
    gdsGui_schematic_addWire(canvas.name, "w2", "other", "tank", nil, nil, nil, 2)
    canvas.wires[1].fromTerminal = 1
    arm("REMOVE PORT")
    tap(x0 + 3 * cell, y0 + 1.5 * cell)
    if #tank.terminals ~= 1 or canvas.wires[1].fromTerminal ~= 1 or canvas.wires[2].toTerminal ~= 1 then result = -11 end
    -- With none left, pipes go back to the tank's body and the option goes away.
    arm("REMOVE PORT")
    tap(x0 + 1.5 * cell, y0)
    if tank.terminals ~= nil or canvas.wires[1].fromTerminal ~= nil or canvas.wires[2].toTerminal ~= nil then result = -12 end
    if arm("REMOVE PORT") then result = -13 end
    gdsGui_schematic_cancelPlacement(canvas.name)

    -- A reshape pulling the corner by a port keeps it on the new, slanted side.
    arm("ADD PORT")
    tap(x0 + 3 * cell, y0 + 1.5 * cell)
    canvas.selectedElementId = "tank"
    canvas.selectionMoveModeActive, canvas.reshapeModeActive = true, true
    gdsGui_schematic_pressed("t", x0 + 3 * cell, y0 + 3 * cell)
    gdsGui_schematic_moved("t", x0 + 4 * cell, y0 + 4 * cell)
    gdsGui_schematic_released("t", x0 + 4 * cell, y0 + 4 * cell)
    canvas.selectionMoveModeActive, canvas.reshapeModeActive = false, false
    if table.concat(tank.shapePoints or {}, ",") ~= "0,0,3,0,4,4,0,3" then result = -14 end
    t = tank.terminals and tank.terminals[1]
    if t then
        -- Grid position within the 4x4 box, on the edge (3,0)-(4,4): 4 down per 1 across.
        local c, r = (t.x + 0.5) * 4, (t.y + 0.5) * 4
        if math.abs((c - 3) * 4 - r) > 0.0001 or t.exitX <= 0 then result = -15 end
    else
        result = -16
    end

    -- A mirror flips them; a tank without any stays without.
    local flipped = _shapePoly.mirroredPorts({ { x = 0.5, y = -0.25, exitX = 1, exitY = 0 } })[1]
    if not near(flipped.x, -0.5) or not near(flipped.y, -0.25) or not near(flipped.exitX, -1) then result = -17 end
    if _shapePoly.mirroredPorts(nil) ~= nil then result = -18 end

    -- Nothing in the fluid model changes: pipes on a port still drain the tank.
    local types = { tank = "source", other = "sink" }
    local wires = { { id = "w", fromElementId = "tank", fromTerminal = 1, toElementId = "other", gravityDirection = "forward" } }
    local graph = ModelGraph.buildGraph({ { id = "tank", terminals = tank.terminals }, { id = "other" } }, {}, wires, types)
    local store = { tankMaxCapacity = 100, fillPercent = 50 }
    ModelFluid.step(ModelFluid.computeFlow(graph, wires, {}), { tank = store }, {}, 10)
    if store.fillPercent >= 50 or not wires[1].fluidMoving then result = -19 end

    restore()
    return result
end

-- MIRROR sits right below RENAME, prompts through the placement grid, and makes
-- a flipped twin across the centerline; undo takes it back off.
function schematicReshapeMirrorTest()
    local canvas, tank, restore = _reshapeTestSetup("unitTestCanvasReshape6")
    local result = 1
    tank.shapePoints = { 0, 0, 1, 0, 1, 2, 3, 2, 3, 3, 0, 3 }
    tank.rotation = 90
    tank.properties = { { key = "QUANTITY", value = "500" } }
    gdsGui_schematic_openElementEditMenu(canvas.name, "tank")
    if canvas.menu.options[2] ~= "RENAME" or canvas.menu.options[3] ~= "MIRROR" then result = -1 end
    gdsGui_schematic_internal_onElementEditChosen(canvas.name, 3, "MIRROR")
    local rows = canvas.menu and canvas.menu.rows
    if not rows or rows[2].key ~= "QUANTITY" or rows[2].value ~= "" then result = -2 end
    if #canvas.elements ~= 1 then result = -3 end
    gdsGui_schematic_internal_onElementPlacementSaved(canvas.name)
    canvas.menu = nil
    local twin = canvas.elements[2]
    if not twin then
        restore()
        return -4
    end
    if table.concat(twin.shapePoints, ",") ~= "3,0,2,0,2,2,0,2,0,3,3,3" then result = -5 end
    if twin.rotation ~= 270 or twin.componentType ~= tank.componentType then result = -6 end
    local spacing = 2 / canvas.contentW
    if math.abs((twin.x + twin.w / 2) - (1 - (tank.x + tank.w / 2))) > spacing then result = -7 end
    if math.abs(twin.y - tank.y) > 0.0001 then result = -11 end
    gdsGui_schematic_undo(canvas.name)
    if #canvas.elements ~= 1 then result = -8 end

    -- A tank on the centerline is its own reflection, so its twin moves aside.
    tank = canvas.elements[1]
    tank.x = 0.5 - tank.w / 2
    tank.rotation = 0
    gdsGui_schematic_openElementEditMenu(canvas.name, "tank")
    gdsGui_schematic_internal_onElementEditChosen(canvas.name, 3, "MIRROR")
    gdsGui_schematic_internal_onElementPlacementSaved(canvas.name)
    canvas.menu = nil
    twin = canvas.elements[2]
    if not twin or twin.x == tank.x then
        result = -9
    else
        local cx, cy, cw, ch, p = _shapePoly.frame(canvas, twin)
        if _shapePoly.blockedAt(canvas, twin, p, cx, cy, cw, ch, twin.rotation) then result = -10 end
    end
    restore()
    return result
end

-- A wire reaching a shaped tank stops at its real body, not the bounding box.
-- Center row of this L is 1, whose only filled part is at the left, so a wire
-- arriving from the right runs through the notch to that part's right edge.
function schematicReshapeWireEdgeTest()
    local canvas, tank, restore = _reshapeTestSetup("unitTestCanvasReshape3")
    tank.shapePoints = { 0, 0, 1, 0, 1, 2, 3, 2, 3, 3, 0, 3 }
    local cx, cy = tank.x + tank.w / 2, tank.y + tank.h / 2
    local px = canvas.x + canvas.panX + cx * canvas.contentW * canvas.zoom
    local py = canvas.y + canvas.panY + cy * canvas.contentH * canvas.zoom
    local ex, ey = _shapePoly.edgePoint(canvas, tank, px, py, "x", 1)
    local result = (math.abs(ex - (px - 8)) < 0.001 and math.abs(ey - py) < 0.001) and 1 or -1
    restore()
    return result
end

-- The fill line sits by screen height whichever way the tank is turned.
function schematicTankLevelLineTest()
    local canvas, tank, restore = _reshapeTestSetup("unitTestCanvasTankLine")
    local result = 1
    local cy = canvas.y + canvas.panY + 24
    local function lineOffset(percent, rotation)
        tank.fillPercent, tank.rotation = percent, rotation
        return _shapePoly.levelLineY(canvas, tank) - cy
    end
    -- A 48px square, so 24px either way from center when square-on.
    if math.abs(lineOffset(100, 0) + 24) > 0.001 then result = -1 end
    if math.abs(lineOffset(0, 0) - 24) > 0.001 then result = -2 end
    if math.abs(lineOffset(50, 0)) > 0.001 then result = -3 end
    -- Upside down, 25% is still near the screen's bottom.
    if math.abs(lineOffset(25, 180) - 12) > 0.001 then result = -4 end
    -- Turned 45 degrees, its top and bottom points are half a diagonal out.
    if math.abs(lineOffset(100, 45) + 24 * math.sqrt(2)) > 0.001 then result = -5 end
    -- A shape's own extent counts, not its box: this triangle turned 90 degrees
    -- spans its full 3 units of width on screen, top to bottom.
    tank.shapePoints = { 0, 0, 3, 3, 0, 3 }
    if math.abs(lineOffset(100, 90) + 24) > 0.001 then result = -6 end
    restore()
    return result
end

-- A tank's rotate drag lands on any whole degree (settling on a cardinal when
-- within 3 of one), a tap's finger jitter doesn't turn it, and its hit-test and
-- wire endpoints follow the true angle rather than its enclosing box.
function schematicReshapeFreeRotationTest()
    local canvas, tank, restore = _reshapeTestSetup("unitTestCanvasReshape4")
    local cx, cy = canvas.x + canvas.panX + 24, canvas.y + canvas.panY + 24
    local function at(deg)
        return cx + 100 * math.cos(math.rad(deg)), cy + 100 * math.sin(math.rad(deg))
    end
    canvas.selectedElementId = "tank"
    canvas.selectionMoveModeActive = true
    local result = 1
    gdsGui_schematic_pressed("t", cx + 16, cy)
    gdsGui_schematic_moved("t", cx + 18, cy + 2)
    if tank.rotation ~= 0 then result = -1 end
    gdsGui_schematic_moved("t", at(37))
    if tank.rotation ~= 37 then result = -2 end
    gdsGui_schematic_moved("t", at(88))
    if tank.rotation ~= 90 then result = -3 end
    gdsGui_schematic_moved("t", at(45))
    gdsGui_schematic_released("t", at(45))
    if tank.rotation ~= 45 then result = -4 end
    -- At 45 degrees the enclosing box's corner is empty, and the side-on tip
    -- is half a diagonal out: 24 * sqrt(2) pixels for this 48px square.
    if _shapePoly.containsPoint(canvas, tank, cx + 23, cy + 23) then result = -5 end
    if not _shapePoly.containsPoint(canvas, tank, cx + 32, cy) then result = -6 end
    local ex, ey = _shapePoly.edgePoint(canvas, tank, cx, cy, "x", 1)
    if math.abs(ex - (cx + 24 * math.sqrt(2))) > 0.001 or math.abs(ey - cy) > 0.001 then result = -7 end
    restore()
    return result
end

-- A mouse pan moves the canvas exactly as far as the cursor and stops dead on
-- release; a touch pan still coasts.
function schematicMousePanNoCoastTest()
    local canvas, _, restore = _reshapeTestSetup("unitTestCanvasMousePan")
    local previousDt = globApp.lastDt
    globApp.lastDt = 1 / 60
    canvas.mode = "control"
    local result = 1
    local x0, y0 = canvas.x + canvas.w * 0.8, canvas.y + canvas.h * 0.8
    local function pan(id)
        canvas.panX, canvas.panY = -100, -100
        gdsGui_schematic_pressed(id, x0, y0)
        gdsGui_schematic_moved(id, x0 - 20, y0 - 10)
        gdsGui_schematic_released(id, x0 - 20, y0 - 10)
        gdsGui_schematic_update(1 / 60)
    end
    pan("mouse")
    if canvas.panX ~= -120 or canvas.panY ~= -110 then result = -1 end
    pan("t")
    if canvas.panX >= -120 or canvas.panY >= -110 then result = -2 end
    globApp.lastDt = previousDt
    restore()
    return result
end

-- Renaming to a label already in use by another annunciator (shared
-- namespace with elements/controls — see _labelInUse) must be rejected, same
-- as it would be for an element — the target keeps its original label.
function schematicAnnunciatorRenameRejectsDuplicateTest()
    gdsGui_schematic_delete("unitTestCanvas13")
    gdsGui_schematic_create("unitTestCanvas13", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addAnnunciator("unitTestCanvas13", "a1", "MASTER CAUTION", {1, 1, 0, 1}, true)
    gdsGui_schematic_addAnnunciator("unitTestCanvas13", "a2", "MASTER WARNING", {1, 0, 0, 1}, true)
    gdsGui_schematic_openAnnunciatorEditMenu("unitTestCanvas13", "a2")
    gdsGui_schematic_internal_onAnnunciatorEditChosen("unitTestCanvas13", 1, "RENAME")
    gdsGui_schematic_annunciatorRenameConfirmed("MASTER CAUTION")
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas13" then
            for _, a in ipairs(c.annunciators) do
                if a.id == "a2" then return a.label end
            end
        end
    end
    return "not found"
end

-------------------------------------------------------------------------------
-- SCHEMATIC PROJECT PERSISTENCE HARDENING TESTS
-- Exercise _loadSchematicStoreSafely/_verifyAndRepairSchematicStore/
-- _buildSchematicCompatNotice directly against throwaway filenames/tables —
-- never the real schematicProjects.lua/appSettings, so a test run can never
-- put the user's own saved aircraft at risk.
-------------------------------------------------------------------------------

-- A primary file that fails to even parse (truncated/corrupt) must fall back
-- to its .bak rather than losing the store — see _loadSchematicStoreSafely's
-- "corrupted" branch.
function schematicLoadSafely_corruptPrimary_restoresFromBackupTest()
    local testFile = "unitTestCorruptStore.lua"
    love.filesystem.write(testFile, "schematicStore = { aircraft = { broken")
    love.filesystem.write(testFile .. ".bak",
        "schematicStore = { aircraft = {{ id = \"ac1\", name = \"Backup Aircraft\", systems = {} }} }")

    local savedRealStore = schematicStore
    local status = _loadSchematicStoreSafely(testFile)
    local recoveredId = schematicStore and schematicStore.aircraft and
        schematicStore.aircraft[1] and schematicStore.aircraft[1].id or "none"
    schematicStore = savedRealStore

    love.filesystem.remove(testFile)
    love.filesystem.remove(testFile .. ".bak")
    -- _loadSchematicStoreSafely promotes the recovered backup back over the
    -- (now-archived) primary name, and the corrupt original is archived
    -- under "<testFile>.corrupt-<timestamp>" rather than deleted outright —
    -- clean up whatever that timestamp turned out to be.
    for _, item in ipairs(love.filesystem.getDirectoryItems("")) do
        if item:match("^" .. testFile:gsub("%.", "%%.") .. "%.corrupt%-%d+$") then
            love.filesystem.remove(item)
        end
    end

    if status == "restoredFromBackup" and recoveredId == "ac1" then return 1 end
    return 0
end

-- Two elements sharing an id in a loaded system must both survive with
-- distinct ids, never silently collapse into one — see _dedupeIds.
function schematicRepair_dedupesElementIdsTest()
    local store = { aircraft = {
        { id = "ac1", name = "Test Aircraft", systems = {
            { id = "sys1", name = "Electrical",
              elements = { { id = "el_1", label = "A" }, { id = "el_1", label = "B" } },
              wires = {}, controls = {}, annunciators = {} },
        } },
    } }
    local repair = _verifyAndRepairSchematicStore(store)
    local els = store.aircraft[1].systems[1].elements
    if #els == 2 and els[1].id ~= els[2].id and #repair.notes >= 1 then return 1 end
    return 0
end

-- A system saved by an older version (retired LOAD element, round tank with a
-- plain QUANTITY property, pump and battery without ports, grid-square tank
-- outline, a wire to a deleted element) comes out of the repair pass in the
-- current shape, with each kind of change reported for the compat notice —
-- and a second pass over the result changes nothing.
function schematicRepair_convertsLegacySystemTest()
    local store = { aircraft = {
        { id = "ac1", name = "Old Aircraft", systems = {
            { id = "sys1", name = "Fuel", systemType = "FUEL",
              elements = {
                  { id = "tank1", shapeType = "circle", componentType = "source",
                    properties = { { key = "QUANTITY", value = "50" }, { key = "NOTE", value = "x" } } },
                  { id = "tank2", shapeType = "rect", componentType = "source", shapeRows = { "##", "##" } },
                  { id = "load1", spritePath = "Sprites/element_load.png" },
                  { id = "batt1", spritePath = _BATTERY_SPRITE_PATH },
                  { id = "ej1", spritePath = _EJECTOR_SPRITE_PATH, terminals = { { x = 0, y = 0 } } },
              },
              wires = {
                  { id = "w1", fromElementId = "tank1", toElementId = "pump1" },
                  { id = "w2", fromElementId = "tank1", toElementId = "load1" },
                  { id = "w3", fromElementId = "tank1", toElementId = "ghost" },
              },
              controls = {
                  { id = "pump1", componentType = "source", overlaySpritePath = _GENERATOR_OVERLAY_SPRITE_PATH },
              } },
        } },
    } }
    local repair = _verifyAndRepairSchematicStore(store)
    local sys = store.aircraft[1].systems[1]
    local byId = {}
    for _, e in ipairs(sys.elements) do byId[e.id] = e end
    if byId.load1 then return -1 end
    if #sys.wires ~= 1 or sys.wires[1].id ~= "w1" then return -2 end
    if byId.tank1.shapeType ~= "rect" then return -3 end
    if #byId.tank1.properties ~= 1 or byId.tank1.properties[1].key ~= "NOTE" then return -4 end
    if byId.tank2.shapeRows or not byId.tank2.shapePoints then return -5 end
    if not (byId.batt1.terminals and #byId.batt1.terminals == #_BATTERY_TERMINALS) then return -6 end
    if #byId.ej1.terminals ~= #_EJECTOR_TERMINALS or byId.ej1.terminals[2].suction ~= true then return -7 end
    if byId.ej1.terminals == _EJECTOR_TERMINALS then return -8 end -- a copy, never the shared table
    local pump = sys.controls[1]
    if not (pump.terminals and pump.terminals[1].flow == "in" and pump.terminals[2].flow == "out") then return -9 end
    if #repair.conversions < 7 then return -10 end
    if not _buildSchematicCompatNotice("ok", repair):find("earlier version") then return -11 end
    if #_verifyAndRepairSchematicStore(store).conversions ~= 0 then return -12 end
    return 1
end

-- An OXYGEN TANK saved as a plain circle gets the cylinder art and its port;
-- the system's other circles, and circular sources elsewhere, are left alone.
function schematicRepair_convertsOxygenTankTest()
    local function convert(systemType)
        local sys = { systemType = systemType, wires = {}, controls = {}, elements = {
            { id = "src", shapeType = "circle", componentType = "source", x = 0.2, y = 0.4, w = 0.09, h = 0.03 },
            { id = "out", shapeType = "circle", componentType = "sink" },
        } }
        local count = 0
        _convertLegacySchematicSystem(sys, function() count = count + 1 end)
        local first = count
        _convertLegacySchematicSystem(sys, function() count = count + 1 end)
        return sys.elements[1], sys.elements[2], first, count - first
    end
    local src, out, first, second = convert("OXYGEN")
    if src.spritePath ~= _OXYGEN_CYLINDER_SPRITE_PATH or src.shapeType ~= "rect" then return -1 end
    if not src.terminals or #src.terminals ~= 1 or src.terminals == _OXYGEN_CYLINDER_TERMINALS then return -2 end
    if out.spritePath or out.terminals or out.shapeType ~= "circle" then return -3 end
    if first ~= 1 or second ~= 0 then return -4 end
    if convert("PNEUMATICS").spritePath then return -5 end
    if math.abs(src.h - 0.05) > 1e-9 or math.abs(src.y - 0.39) > 1e-9 or src.w ~= 0.09 then return -6 end
    -- One saved with the earlier 3 x 3 cylinder grows the same way, once.
    local old = { id = "c", shapeType = "rect", componentType = "source", x = 0.2, y = 0.001, w = 0.09, h = 0.03,
        spritePath = _OXYGEN_CYLINDER_SPRITE_PATH, terminals = { { x = 0.153, y = -0.346, exitX = 1, exitY = 0 } } }
    local sys = { systemType = "OXYGEN", wires = {}, controls = {}, elements = { old } }
    for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
    if math.abs(old.h - 0.05) > 1e-9 or old.y ~= 0 or old.terminals[1].x ~= _OXYGEN_CYLINDER_TERMINALS[1].x then return -7 end
    return 1
end

-- Every demo system is one source, one gate and one sink wired in a row
-- (OXYGEN: a manifold feeding one of each mask), dead until the gate is worked,
-- live to every sink after; and needs no repair. OXYGEN's first gauge, before
-- the gate, reads full pressure either way; past its regulator
-- everything gets the set pressure. FIRE PROTECTION has one of everything in its
-- catalog, the detector's sensing loop included. So does PRESSURIZATION, whose
-- safety valve is on the supply's side of the gate, so live either way.
function demoAircraftCircuitsTest()
    local aircraft = _buildDemoAircraft()
    if #aircraft.systems ~= #SCHEMATIC_CATALOG then return -1 end
    if #_verifyAndRepairSchematicStore({ aircraft = { aircraft } }).conversions ~= 0 then return -2 end
    for i, sys in ipairs(aircraft.systems) do
        local branches, gauge = _DEMO_CIRCUITS[sys.systemType].branches, nil
        local hasGauge = _DEMO_CIRCUITS[sys.systemType].gauge ~= nil
        local isFire = sys.systemType == "FIRE PROTECTION"
        local isCabin = sys.systemType == "PRESSURIZATION"
        local numElements = branches and 6 + #branches or isFire and 8 or isCabin and 4 or 2
        if #sys.elements ~= numElements or #sys.controls ~= ((isFire or isCabin) and 2 or 1)
           or #sys.wires ~= numElements - ((isFire or isCabin) and 1 or 0) then return -100 - i end
        for _, item in ipairs((isFire or isCabin) and SCHEMATIC_CATALOG[i].items or {}) do
            local count = 0
            for _, list in ipairs({ sys.elements, sys.controls }) do
                for _, e in ipairs(list) do if e.id == item.label .. "_1" then count = count + 1 end end
            end
            if count ~= 1 then return -400 end
        end
        local source, gate = sys.elements[1], sys.controls[1]
        local types, sinks = { [gate.id] = gate.componentType }, {}
        for _, e in ipairs(sys.elements) do
            types[e.id] = e.componentType
            if e.spritePath == _pressureGauge.BODY then gauge = gauge or e
            elseif _thermalDisc.isDisc(e) then -- on the bottle's side of the gate
            elseif e.componentType == "sink" or sys.systemType == "ELECTRICAL" and e ~= source then table.insert(sinks, e) end
        end
        if not source.voltage or not source.poweredColor or hasGauge ~= (gauge ~= nil) then return -150 - i end
        if types[source.id] ~= "source" or types[gate.id] ~= "gate" or #sinks ~= (branches and #branches + 1 or 1) then return -200 - i end
        local positions = {}
        positions[gate.id] = { x = gate.x, y = gate.y }
        for _, e in ipairs(sys.elements) do positions[e.id] = { x = e.x, y = e.y } end
        local graph = ModelGraph.buildGraph(sys.elements, sys.controls, sys.wires, types, positions)
        for detent = 0, 1 do
            gate.detentIndex = detent
            local gates = { [gate.id] = _isActivePosition(gate) and "closed" or "open" }
            local states = ModelSolver.solve(graph, { [source.id] = true }, gates)
            local limits = _regulator.apply(sys.elements, graph)
            if (limits ~= nil) ~= (branches ~= nil) then return -260 - i end
            local left = limits and ModelSolver.solveSourceLimits(graph, { [source.id] = true }, gates, limits)
            if left and left[gauge.id][source.id] ~= math.huge then return -270 - i end
            for _, sink in ipairs(left and detent == 1 and sinks or {}) do
                if left[sink.id][source.id] ~= 70 then return -280 - i end
            end
            if gauge and states[gauge.id] ~= ModelSolver.POWERED then return -250 - i end
            for _, sink in ipairs(sinks) do
                if (states[sink.id] == ModelSolver.POWERED) ~= (detent == 1 or isCabin) then return -300 - i end
            end
            for _, w in ipairs(isFire and detent == 1 and sys.wires or {}) do -- agent runs away from the bottle, past the check valve too
                local feedId = ModelSolver.wireFeed(graph, w.id, states, gates, { [source.id] = true })
                if feedId and ModelSolver.wireFlowFrom(graph, w.id, states, feedId) ~= w.fromElementId then return -410 end
            end
        end
    end
    return 1
end

-- Saved air outlets move to their own system's art and size once, a bleed air
-- one from the gasper it briefly shared too, and show air only while a source
-- reaches them.
function schematicAirOutletTest()
    local function convert(systemType, units, spritePath)
        local e = { id = "o", shapeType = spritePath and "rect" or "circle", spritePath = spritePath,
            componentType = "sink", x = 0.2, y = 0.4, w = 0.02 * units, h = 0.01 * units }
        for _ = 1, 2 do
            _convertLegacySchematicSystem({ systemType = systemType, wires = {}, controls = {}, elements = { e } }, function() end)
        end
        return e
    end
    for i, case in ipairs({
        { convert("AIR CONDITIONING", 2), _airOutlet.BODY, 3 },
        { convert("AIR CONDITIONING", 3, _airOutlet.BODY), _airOutlet.BODY, 3 },
        { convert("PNEUMATICS", 2), _airOutlet.BLEED_BODY, 4 },
        { convert("PNEUMATICS", 3, _airOutlet.BODY), _airOutlet.BLEED_BODY, 4 },
    }) do
        local e, body, width = case[1], case[2], case[3]
        if e.spritePath ~= body or e.shapeType ~= "rect" then return -i end
        if math.abs(e.w - 0.02 * width) > 1e-9 or math.abs(e.h - 0.03) > 1e-9 or e.x ~= 0.2 or e.y ~= 0.4 then return -10 - i end
        _airOutlet.updateFlow({ elements = { e } }, { o = { src = true } })
        if e.fluidHidden then return -20 - i end
        _airOutlet.updateFlow({ elements = { e } }, {})
        if not e.fluidHidden then return -30 - i end
    end
    if convert("OXYGEN", 2).spritePath then return -40 end
    return 1
end

-- An oxygen mask saved as a circle becomes its own 4 x 4 art once, about the
-- same center, and shows oxygen only while a source reaches it; the system's
-- other circular sinks are left alone.
function schematicOxygenMaskTest()
    local function circle(id)
        return { id = id, shapeType = "circle", componentType = "sink", x = 0.2, y = 0.4, w = 0.04, h = 0.02 }
    end
    for i, label in ipairs({ "CREW MASK", "PASSENGER MASK", "THERAPEUTIC MASK" }) do
        local id, body = label .. "_1", _oxygenMask.BODY[label]
        local mask, other = circle(id), circle("OXYGEN OUTLET_1")
        local sys = { systemType = "OXYGEN", wires = {}, controls = {}, elements = { mask, other } }
        for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
        if mask.spritePath ~= body or mask.shapeType ~= "rect" then return -10 * i - 1 end
        if math.abs(mask.w - 0.08) > 1e-9 or math.abs(mask.h - 0.04) > 1e-9 then return -10 * i - 2 end
        if math.abs(mask.x - 0.18) > 1e-9 or math.abs(mask.y - 0.39) > 1e-9 then return -10 * i - 3 end
        if #mask.terminals ~= 1 or mask.terminals == _oxygenMask.TERMINALS then return -10 * i - 4 end
        if other.spritePath or other.w ~= 0.04 then return -10 * i - 5 end
        _airOutlet.updateFlow({ elements = { mask, other } }, { [id] = { src = true } })
        if mask.fluidHidden ~= false or other.fluidHidden ~= nil then return -10 * i - 6 end
        _airOutlet.updateFlow({ elements = { mask } }, {})
        if not mask.fluidHidden then return -10 * i - 7 end
        for _, path in ipairs({ body, _oxygenMask.FLOW[label], _oxygenMask.CROSS }) do
            if not love.filesystem.getInfo(path) then return -10 * i - 8 end
        end
    end
    return 1
end

-- A pressure gauge saved as a circle becomes the 4 x 3 board once, keeping a
-- PSI READING typed on it, and its screen shows the sensed pressure's number.
function schematicPressureGaugeTest()
    for i, systemType in ipairs({ "OXYGEN", "FIRE PROTECTION" }) do
        local item = _demoCatalogItem(systemType, "PRESSURE GAUGE")
        if not item or item.spritePath ~= _pressureGauge.BODY or item.defaultProperties then return -10 * i - 1 end
        local e = { id = "PRESSURE GAUGE_1", shapeType = "circle", componentType = "sink",
            x = 0.2, y = 0.4, w = 0.04, h = 0.02, properties = { { key = "PSI READING", value = "900" } } }
        local sys = { systemType = systemType, wires = {}, controls = {}, elements = { e } }
        for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
        if e.spritePath ~= _pressureGauge.BODY or e.shapeType ~= "rect" or e.terminals then return -10 * i - 2 end
        if math.abs(e.w - 0.08) > 1e-9 or math.abs(e.h - 0.03) > 1e-9 then return -10 * i - 3 end
        if math.abs(e.x - 0.18) > 1e-9 or math.abs(e.y - 0.395) > 1e-9 then return -10 * i - 4 end
        if #e.properties ~= 1 then return -10 * i - 5 end
    end
    for i, case in ipairs({ { "1850PSI", "1850", true }, { "14.7PSI", "14.7", true }, { "45PSI", "45", true },
                            { "1850.6PSI", "1851", true }, { "0PSI", "0", false }, { nil, "0", false } }) do
        local text, isLit = _pressureGauge.reading(case[1])
        if text ~= case[2] or isLit ~= case[3] then return -100 - i end
    end
    for _, path in ipairs({ _pressureGauge.BODY, _pressureGauge.FLOW, _pressureGauge.SCREEN }) do
        if not love.filesystem.getInfo(path) then return -200 end
    end
    return 1
end

-- A regulator limits everything past it to its set pressure, the lowest of two
-- in a row wins, one set to 0 blocks, and one turned around passes nothing; one
-- saved as a circle converts once, at the default set pressure.
function schematicPressureRegulatorTest()
    local function reg(id, set)
        return { id = id, spritePath = _regulator.BODY, terminals = _regulator.TERMINALS, regulatorSetPsi = set,
            regulatorMaxPsi = 2000 }
    end
    local types = { T = "source", R1 = "path", R2 = "path", M = "sink" }
    -- The limit on T's pressure at M and R1, and whether M is powered.
    local function run(set1, set2, inPort)
        inPort = inPort or 1
        local elements = { { id = "T" }, reg("R1", set1), reg("R2", set2), { id = "M" } }
        local graph = ModelGraph.buildGraph(elements, {}, {
            { id = "w1", fromElementId = "T", toElementId = "R1", toTerminal = inPort },
            { id = "w2", fromElementId = "R1", fromTerminal = 3 - inPort, toElementId = "R2", toTerminal = 1 },
            { id = "w3", fromElementId = "M", toElementId = "R2", toTerminal = 2 },
        }, types)
        local limits = _regulator.apply(elements, graph)
        local left = ModelSolver.solveSourceLimits(graph, { T = true }, {}, limits)
        local states = ModelSolver.solve(graph, { T = true }, {})
        if left.T.T ~= math.huge then return "limited at the source" end
        return left.M and left.M.T, left.R1 and left.R1.T, states.M == ModelSolver.POWERED, elements[2]
    end
    local atMask, atReg, live, e = run(500, 70)
    if not live or atMask ~= 70 or atReg ~= 500 or e.fluidSpritePath then return -1 end
    atMask, atReg, live = run(70, 500)
    if not live or atMask ~= 70 or atReg ~= 70 then return -2 end
    atMask, atReg, live, e = run(0, 100)
    if live or atMask or atReg ~= 0 or e.fluidSpritePath ~= _regulator.CLOSED_FLOW then return -3 end
    atMask, atReg, live = run(50, 50, 2)
    if live or atMask or atReg then return -4 end
    if _regulator.setPsi({ regulatorSetPsi = 90, regulatorMaxPsi = "80" }) ~= 80 or _regulator.maxPsi({}) ~= 100
       or _regulator.maxPsi({ regulatorMaxPsi = 0 }) ~= 100 then return -5 end
    if _regulator.apply({ { id = "T" } }, { nodes = {} }) ~= nil then return -6 end

    local old = { id = "PRESSURE REGULATOR_1", shapeType = "circle", componentType = "path", x = 0.2, y = 0.4, w = 0.04, h = 0.02 }
    local sys = { systemType = "OXYGEN", wires = {}, controls = {}, elements = { old } }
    for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
    if old.spritePath ~= _regulator.BODY or old.shapeType ~= "rect" or #old.terminals ~= 2 then return -7 end
    if math.abs(old.w - 0.08) > 1e-9 or math.abs(old.h - 0.04) > 1e-9 or _regulator.setPsi(old) ~= 70 then return -8 end
    for _, path in ipairs({ _regulator.BODY, _regulator.FLOW, _regulator.CLOSED_FLOW }) do
        if not love.filesystem.getInfo(path) then return -9 end
    end
    return 1
end

-- A fire bottle keeps its charge until its agent reaches a nozzle or an open
-- duct end, not just a gauge or thermal disc; then it all goes in 2 seconds, its
-- pressure with it. One saved as a circle converts once.
function schematicFireBottleTest()
    local function bottle(id, percent)
        return { id = id, spritePath = _fireBottle.BODY, componentType = "source", voltage = "600", fillPercent = percent }
    end
    local a, b = bottle("A"), bottle("B")
    local canvas = { wires = { { fromElementId = "A", toElementId = "M", pumpedDirection = "forward" } }, elements = { a, b,
        { id = "G", componentType = "sink", spritePath = _pressureGauge.BODY },
        { id = "D", componentType = "sink", spritePath = _thermalDisc.BODY }, { id = "N", componentType = "sink" } } }
    local reach = { G = { A = true }, D = { A = true }, M = { A = true }, N = { B = true } }
    local venting = _fireBottle.findVenting(canvas, reach)
    if venting.A or not venting.B then return -1 end
    canvas.wires[1].leaking = true
    if not _fireBottle.findVenting(canvas, reach).A then return -2 end
    if _fireBottle.psi(b) ~= "600" then return -3 end
    local changed, emptied = _fireBottle.discharge(canvas.elements, venting, 0.5)
    if not changed or emptied or b.fillPercent ~= 75 or _fireBottle.psi(b) ~= 450 or a.fillPercent then return -4 end
    changed, emptied = _fireBottle.discharge(canvas.elements, venting, 5)
    if not changed or not emptied or b.fillPercent ~= 0 or _fireBottle.psi(b) ~= 0 then return -5 end
    if _fireBottle.discharge(canvas.elements, venting, 1) then return -6 end
    if _fireBottle.psi({ voltage = 28, fillPercent = 50 }) ~= 28 then return -7 end -- a tank keeps its pressure

    local item = _demoCatalogItem("FIRE PROTECTION", "FIRE BOTTLE")
    if not item or item.spritePath ~= _fireBottle.BODY then return -8 end
    local old = { id = "FIRE BOTTLE_1", shapeType = "circle", componentType = "source", x = 0.2, y = 0.4, w = 0.06, h = 0.03 }
    local sys = { systemType = "FIRE PROTECTION", wires = {}, controls = {}, elements = { old } }
    for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
    if old.spritePath ~= _fireBottle.BODY or old.shapeType ~= "rect" or #old.terminals ~= 1 then return -9 end
    if math.abs(old.w - 0.08) > 1e-9 or math.abs(old.h - 0.04) > 1e-9 or math.abs(old.x - 0.19) > 1e-9 then return -10 end
    for _, path in ipairs({ _fireBottle.BODY, _fireBottle.FLOW }) do
        if not love.filesystem.getInfo(path) then return -11 end
    end
    return 1
end

-- A thermal disc in place lets nothing out; blown it lets its bottle's agent
-- out whatever the valve does, then shows an empty port.
function schematicThermalDiscTest()
    local item = _demoCatalogItem("FIRE PROTECTION", "THERMAL DISCHARGE INDICATOR")
    if not item or item.spritePath ~= _thermalDisc.BODY then return -1 end
    local disc = { id = "D", componentType = "sink", spritePath = _thermalDisc.BODY }
    local canvas = { wires = {}, elements = { disc, { id = "N", componentType = "sink" } } }
    local fed = { D = { B = true }, N = { B = true, C = true } }
    _thermalDisc.updateSprites(canvas, fed)
    local venting = _fireBottle.findVenting(canvas, { D = { B = true } })
    if disc.spritePath ~= _thermalDisc.BODY or venting.B then return -2 end
    disc.discBlown = true
    _thermalDisc.updateSprites(canvas, fed)
    venting = _fireBottle.findVenting(canvas, fed)
    if disc.spritePath ~= _thermalDisc.VENTING_BODY or venting.B ~= "disc" or venting.C ~= "open" then return -3 end
    _thermalDisc.updateSprites(canvas, {})
    if disc.spritePath ~= _thermalDisc.BLOWN_BODY or next(_fireBottle.findVenting(canvas, {})) then return -4 end
    disc.discBlown = nil
    _thermalDisc.updateSprites(canvas, {})
    if disc.spritePath ~= _thermalDisc.BODY then return -5 end
    for key, path in pairs(_thermalDisc) do
        if type(path) == "string" and not love.filesystem.getInfo(path) then return -6 end
    end
    return 1
end

-- A fire detector saved as a box converts once, about the same center, keeping
-- its ZONE, and its pop-up's button starts a fire and then clears it.
function schematicFireDetectorTest()
    local item = _demoCatalogItem("FIRE PROTECTION", "FIRE DETECTOR")
    if not item or item.spritePath ~= _fireDetector.BODY then return -1 end
    local det = { id = "FIRE DETECTOR_1", shapeType = "rect", x = 0.2, y = 0.4, w = 0.06, h = 0.02,
        properties = { { key = "ZONE", value = "ENG1" } } }
    local sys = { systemType = "FIRE PROTECTION", wires = {}, controls = {}, elements = { det } }
    for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
    if det.spritePath ~= _fireDetector.BODY or #det.terminals ~= 2 or det.properties[1].value ~= "ENG1" then return -2 end
    if math.abs(det.w - 0.08) > 1e-9 or math.abs(det.h - 0.04) > 1e-9
       or math.abs(det.x - 0.19) > 1e-9 or math.abs(det.y - 0.39) > 1e-9 then return -3 end
    local requestSave = _requestSchematicSave
    _requestSchematicSave = function() end
    local rows = _fireDetector.controlRows(det)
    rows[2].onChange()
    local fireBody, fireText, fireButton = det.spritePath, rows[1].value, rows[2].choices[1]
    rows[2].onChange()
    _requestSchematicSave = requestSave
    if fireBody ~= _fireDetector.FIRE_BODY or fireText ~= "FIRE" or fireButton ~= "CLEAR" then return -4 end
    if det.spritePath ~= _fireDetector.BODY or rows[1].value ~= "NORMAL" then return -5 end
    for _, path in ipairs({ _fireDetector.BODY, _fireDetector.FIRE_BODY, _fireDetector.FIRE_RED }) do
        if not love.filesystem.getInfo(path) then return -6 end
    end
    return 1
end

-- A fire warning light saved as a control converts once, about the same center,
-- leaving its snapshots' combinations; it lights with any detector until it's
-- linked to only some, and its links survive a detector's removal.
function schematicFireWarningLightTest()
    local item = _demoCatalogItem("FIRE PROTECTION", "FIRE WARNING LIGHT")
    if not item or item.kind ~= "element" or item.spritePath ~= _fireLight.BODY then return -1 end
    local canvasW, canvasH = _demoCanvasSize()
    local id = "FIRE WARNING LIGHT_1"
    local offSnap, onSnap = { controls = { [id] = { 1, 0, 0, 1 } } }, { controls = {} }
    local sys = { systemType = "FIRE PROTECTION", wires = {}, elements = {},
        controls = { { id = id, label = "FPWL", x = 0.5, y = 0.4, detentIndex = 1, radiusScale = 2 / (0.045 * math.min(canvasW, canvasH)) } },
        snapshots = { [id .. "=0,V_1=1"] = offSnap, [id .. "=1,V_1=1"] = onSnap, [id .. "=1,V_1=0"] = onSnap } }
    for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
    local light = sys.elements[1]
    if #sys.controls ~= 0 or #sys.elements ~= 1 or light.id ~= id or light.spritePath ~= _fireLight.BODY then return -2 end
    if math.abs(light.w - 8 / canvasW) > 1e-9 or math.abs(light.x + light.w / 2 - 0.5) > 1e-9
       or math.abs(light.y + light.h / 2 - 0.4) > 1e-9 then return -3 end
    if sys.snapshots["V_1=1"] ~= offSnap or sys.snapshots["V_1=0"] ~= onSnap or offSnap.controls[id] then return -4 end

    local a, b = { id = "a", label = "A", spritePath = _fireDetector.BODY }, { id = "b", label = "B", spritePath = _fireDetector.BODY }
    local canvas = { elements = { light, a, b }, controls = {} }
    local function litBy(detector)
        detector.spritePath = _fireDetector.FIRE_BODY
        _fireLight.update(canvas)
        local isOn = light.spritePath == _fireLight.ON_BODY
        detector.spritePath = _fireDetector.BODY
        _fireLight.update(canvas)
        return isOn and light.spritePath == _fireLight.BODY
    end
    if not litBy(a) or not litBy(b) then return -5 end
    _fireLight.setLink(canvas, light, "b", false)
    local rows = _fireLight.linkRows(canvas, light)
    if #rows ~= 2 or rows[1].label ~= "A" or rows[1].value ~= "LINKED" or rows[2].value ~= "UNLINKED" then return -6 end
    if not litBy(a) or litBy(b) then return -7 end
    canvas.elements = { light, b }
    if litBy(b) then return -8 end
    _fireLight.setLink(canvas, light, "b", true)
    if light.linkedDetectors or not litBy(b) then return -9 end
    canvas.elements = { light }
    if _fireLight.linkRows(canvas, light)[1].target ~= "derived" then return -10 end
    for _, path in pairs({ _fireLight.BODY, _fireLight.ON_BODY, _fireLight.ON_RED }) do
        if not love.filesystem.getInfo(path) then return -11 end
    end
    return 1
end

-- A fire test switch saved as a plain knob converts once, and at TEST lights
-- every light until it's linked to only some, leaving the detectors alone.
function schematicFireTestSwitchTest()
    local item = _demoCatalogItem("FIRE PROTECTION", "TEST SWITCH")
    if not item or item.spritePaths ~= _fireLight.SWITCH then return -1 end
    local switch = { id = "TEST SWITCH_1", label = "FPTS", x = 0.5, y = 0.5, detentIndex = 0, radiusScale = 0.2 }
    local sys = { systemType = "FIRE PROTECTION", wires = {}, elements = {}, controls = { switch } }
    for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
    if not _fireLight.isSwitch(switch) or math.abs(switch.radiusScale - 0.4) > 1e-9 then return -2 end
    local a, b = { id = "a", label = "A", spritePath = _fireLight.BODY }, { id = "b", label = "B", spritePath = _fireLight.BODY }
    local det = { id = "d", spritePath = _fireDetector.BODY }
    local canvas = { elements = { a, b, det }, controls = { switch } }
    local function lit(detent)
        switch.detentIndex = detent
        _fireLight.update(canvas)
        return (a.spritePath == _fireLight.ON_BODY and "A" or "") .. (b.spritePath == _fireLight.ON_BODY and "B" or "")
    end
    if lit(0) ~= "" or lit(1) ~= "AB" or det.spritePath ~= _fireDetector.BODY then return -3 end
    _fireLight.setLink(canvas, switch, "a", false)
    local rows = _fireLight.linkRows(canvas, switch)
    if #rows ~= 2 or rows[1].value ~= "UNLINKED" or rows[2].value ~= "LINKED" then return -4 end
    if lit(1) ~= "B" or lit(0) ~= "" then return -5 end
    det.spritePath = _fireDetector.FIRE_BODY -- a fire still lights both
    if lit(0) ~= "AB" then return -6 end
    for _, path in ipairs({ _fireLight.SWITCH[1], _fireLight.SWITCH[2], "Sprites/control_testSwitchOnAmber.png" }) do
        if not love.filesystem.getInfo(path) then return -7 end
    end
    return 1
end

-- A mode switch saved as a plain knob converts once, and the demo has one.
function schematicModeSwitchTest()
    local item = _demoCatalogItem("PRESSURIZATION", "MODE SWITCH")
    if not item or item.spritePaths ~= _MODE_SWITCH_SPRITE_PATHS then return -1 end
    local switch = { id = "MODE SWITCH_1", label = "MSWT", x = 0.5, y = 0.5, detentIndex = 1, radiusScale = 0.2 }
    local sys = { systemType = "PRESSURIZATION", wires = {}, elements = {}, controls = { switch } }
    for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
    if not switch.spritePaths or switch.spritePaths[2] ~= _MODE_SWITCH_SPRITE_PATHS[2]
       or math.abs(switch.radiusScale - 0.4) > 1e-9 or switch.detentIndex ~= 1 then return -2 end
    local demo = _buildDemoCatalogSystem({ system = "PRESSURIZATION" }).controls[2]
    if not demo or demo.id ~= "MODE SWITCH_1" or demo.spritePaths[1] ~= _MODE_SWITCH_SPRITE_PATHS[1] then return -3 end
    for _, path in ipairs(_MODE_SWITCH_SPRITE_PATHS) do
        if not love.filesystem.getInfo(path) then return -4 end
    end
    return 1
end

-- AUTO takes the cabin to the set altitude at the set rate, working the outflow
-- valve itself; MANUAL follows the valve, at the limits; design mode stops it all.
function schematicCabinAutoTest()
    local e = { id = "c", spritePath = _CONTROLLER_SPRITE_PATH, cabinSetAlt = 1000, cabinSetRate = 500, cabinMaxAlt = 9000, cabinMaxRate = 3000 }
    local valve = { id = "OUTFLOW VALVE_1", componentType = "gate", numDetents = 2, detentIndex = 0 }
    local switch = { id = "MODE SWITCH_1", spritePaths = _MODE_SWITCH_SPRITE_PATHS, numDetents = 2, detentIndex = 0 }
    local canvas = { mode = "control", elements = { e }, controls = { valve, switch } }
    local function run(psi)
        _cabin.sense(canvas, function() return psi end)
        _cabin.step(canvas, 60) -- a minute
        return string.format("%g %d%s", _cabin.alt(e), valve.detentIndex, valve.noOperate and "L" or "")
    end
    if run(45) ~= "500 1L" or run(45) ~= "1000 1L" or run(45) ~= "1000 1L" then return -1 end -- climbs, then holds venting
    e.cabinSetAlt = 700
    if run(45) ~= "700 1L" or math.abs(valve.openPercent - (50 - 50 / 6)) > 1e-9 then return -2 end -- descends part shut
    if run(45) ~= "700 1L" or valve.openPercent ~= 50 then return -14 end
    switch.detentIndex = 1 -- handed over balanced
    if run(45) ~= "700 1" or _cabin.statusText(canvas, e) ~= "MANUAL  HOLDING" then return -15 end
    _cabin.setOpenPercent(valve, 75)
    if run(45) ~= "2200 1" or valve.statusText ~= "75% OPEN" then return -16 end -- half the rate limit
    _cabin.setOpenPercent(valve, 25)
    if run(45) ~= "700 1" then return -17 end
    _cabin.setOpenPercent(valve, 10)
    if run(nil) ~= "1000 1" then return -18 end -- no air: it can only leak out
    e.cabinAlt, switch.detentIndex = 700, 0
    if run(nil) ~= "700 0L" or _cabin.statusText(canvas, e) ~= "AUTO  NO AIR" then return -3 end
    switch.detentIndex = 1 -- handed over shut
    if run(45) ~= "0 0" or run(45) ~= "0 0" then return -4 end
    valve.detentIndex = 1
    if run(45) ~= "3000 1" or _cabin.statusText(canvas, e) ~= "MANUAL  CLIMBING" then return -5 end
    run(45) run(45)
    if run(45) ~= "9000 1" or _cabin.statusText(canvas, e) ~= "MANUAL  AT MAX" then return -6 end
    -- A dump holds the valve open in either mode, air or not, up to the limit; AUTO recovers.
    e.cabinAlt, e.cabinDump, valve.detentIndex = 0, true, 0
    if run(nil) ~= "9000 1L" or _cabin.statusText(canvas, e) ~= "DUMP  CLIMBING" then return -11 end
    switch.detentIndex = 0
    if run(45) ~= "9000 1L" or _cabin.statusText(canvas, e) ~= "DUMP  AT MAX" then return -12 end
    e.cabinDump = nil
    if run(45) ~= "8500 1L" then return -13 end
    e.cabinAlt, e.cabinDump, valve.detentIndex = 9000, true, 1
    canvas.mode = "design"
    if run(45) ~= "9000 1" then return -7 end
    e.cabinDump = nil
    canvas.mode, canvas.elements = "control", {}
    valve.detentIndex = 0
    _cabin.step(canvas, 1)
    if valve.detentIndex ~= 0 or valve.noOperate then return -8 end -- no controller, no AUTO
    -- Settings typed in as properties move over once, the limits making room.
    local old = { id = "CONTROLLER_1", shapeType = "rect", x = 0, y = 0, w = 0.1, h = 0.1, spritePath = _CONTROLLER_SPRITE_PATH,
        properties = { { key = "CABIN ALT", value = "12,000 FT" }, { key = "NOTE", value = "keep" }, { key = "RATE", value = "" } } }
    local sys = { systemType = "PRESSURIZATION", wires = {}, controls = {}, elements = { old } }
    for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
    if _cabin.setAlt(old) ~= 12000 or _cabin.maxAlt(old) ~= 12000 or _cabin.setRate(old) ~= 500 then return -9 end
    if #old.properties ~= 1 or old.properties[1].key ~= "NOTE" then return -10 end
    return 1
end

-- An element's control-mode sheet: a slider sets its row live and leaves it
-- open, a readout does nothing, and a button closes it unless it was refused.
function schematicElementControlSheetTest()
    local canvas, tank, restore = _reshapeTestSetup("unitTestCanvasControlSheet")
    local name, isRefused, taps, result = canvas.name, true, 0, 1
    local level = { label = "LEVEL", value = "50", slider = { min = 0, max = 100, unit = "%", format = "%.0f" } }
    local button = { choices = { "FIRE" }, onChange = function() taps = taps + 1 return not isRefused end }
    _elementControlSheetTestRows = function() return { { label = "SENSING", value = "NORMAL" }, level, button } end
    gdsGui_schematic_setElementControlRowsCallback(name, "_elementControlSheetTestRows")
    local function at(rowIndex, frac)
        local layout = _actionSheet.layout(canvas, canvas.menu)
        local row = layout.rows[rowIndex]
        return layout.x + layout.w * frac, row.y + row.h - 10
    end
    local function tap(x, y)
        gdsGui_schematic_pressed("t", x, y)
        gdsGui_schematic_released("t", x, y)
    end
    gdsGui_schematic_openElementControlRows(name, tank.id)
    if not canvas.menu or canvas.menu.propertyGrid or not canvas.menu.sheetRows then result = -1 end
    local x, y = at(2, 0.5)
    gdsGui_schematic_pressed("t", x, y)
    gdsGui_schematic_moved("t", (at(2, 1)), y)
    if level.value ~= "100" then result = -2 end
    gdsGui_schematic_moved("t", (at(2, 0)), y)
    gdsGui_schematic_released("t", x, y)
    if level.value ~= "0" or not canvas.menu then result = -3 end
    tap(at(1, 0.5))
    if not canvas.menu or taps ~= 0 then result = -4 end
    tap(at(3, 0.5))
    if not canvas.menu or taps ~= 1 then result = -5 end
    isRefused = false
    tap(at(3, 0.5))
    if canvas.menu or taps ~= 2 or canvas.selectedElementId then result = -6 end
    _elementControlSheetTestRows = nil
    restore()
    return result
end

-- A bleed air source saved as a circle converts once, about the same center, its
-- ducts settle onto its port, and it holds air only with a pressure set.
function schematicBleedAirSourceTest()
    for _, systemType in ipairs({ "PNEUMATICS", "PRESSURIZATION" }) do
        local item = _demoCatalogItem(systemType, "BLEED AIR SOURCE")
        if not item or item.spritePath ~= _bleedSource.BODY then return -1 end
    end
    local src = { id = "BLEED AIR SOURCE_1", shapeType = "circle", componentType = "source", x = 0.2, y = 0.4, w = 0.06, h = 0.03 }
    local sys = { systemType = "PNEUMATICS", wires = {}, controls = {}, elements = { src } }
    for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
    if src.spritePath ~= _bleedSource.BODY or src.shapeType ~= "rect" or #src.terminals ~= 1 then return -2 end
    if math.abs(src.w - 0.08) > 1e-9 or math.abs(src.h - 0.04) > 1e-9
       or math.abs(src.x - 0.19) > 1e-9 or math.abs(src.y - 0.395) > 1e-9 then return -3 end
    for voltage, isHidden in pairs({ ["45"] = false, ["0"] = true, [""] = true }) do
        src.voltage = voltage
        _airOutlet.updateFlow({ elements = { src } }, {})
        if src.fluidHidden ~= isHidden then return -4 end
    end
    local canvas, _, restore = _reshapeTestSetup("unitTestCanvasBleedSource")
    gdsGui_schematic_addElement(canvas.name, src.id, src.shapeType, src.x, src.y, src.w, src.h, "S", nil, nil, 0,
        src.spritePath, "source", src.terminals)
    gdsGui_schematic_addWire(canvas.name, "w1", src.id, "tank")
    gdsGui_schematic_addWire(canvas.name, "w2", "tank", src.id)
    local onPort = #canvas.wires == 2 and canvas.wires[1].fromTerminal == 1 and canvas.wires[2].toTerminal == 1
    restore()
    if not onPort then return -5 end
    for _, path in ipairs({ _bleedSource.BODY, _bleedSource.FLOW }) do
        if not love.filesystem.getInfo(path) then return -6 end
    end
    return 1
end

-- A sensing loop is drawn like any connector, plug to plug on one detector, with
-- a path to edit; a duct can't take a plug nor a loop a duct's element, and a
-- loop feeds nothing and glows only in a fire.
function schematicSensingLoopTest()
    local canvas, _, restore = _reshapeTestSetup("unitTestCanvasSensingLoop")
    local name, result = canvas.name, 1
    gdsGui_schematic_setPipeConnectors(name, "DUCT", "EXTINGUISHER DUCT")
    local u, v = gdsGui_schematic_gridUnitsToFrac(name, 1, 1)
    gdsGui_schematic_addElement(name, "det", "rect", 10 * u, 14 * v, 4 * u, 4 * v, "D", nil, nil, 0, _fireDetector.BODY, nil, _fireDetector.TERMINALS)
    gdsGui_schematic_addElement(name, "det2", "rect", 20 * u, 14 * v, 4 * u, 4 * v, "D2", nil, nil, 0, _fireDetector.BODY, nil, _fireDetector.TERMINALS)
    local tank, det = canvas.elements[1], canvas.elements[2]
    local function px(x, y) return canvas.x + canvas.panX + x * u * canvas.contentW * canvas.zoom, canvas.y + canvas.panY + y * v * canvas.contentH * canvas.zoom end
    local function choose(id, option)
        canvas._elementEditTargetId = id
        gdsGui_schematic_internal_onElementEditChosen(name, nil, option)
    end
    local function drag(x1, y1, x2, y2)
        local ax, ay = px(x1, y1)
        local bx, by = px(x2, y2)
        gdsGui_schematic_pressed("t", ax, ay)
        gdsGui_schematic_moved("t", bx, by)
        gdsGui_schematic_released("t", bx, by)
        canvas.menu = nil
    end
    choose("tank", "ADD EXTINGUISHER DUCT") -- a duct onto a plug: refused
    if canvas.pendingWireFromId ~= "tank" then result = -1 end
    drag(1, 1, 11, 14)
    if #canvas.wires ~= 0 then result = -2 end
    choose("det", "ADD SENSING LOOP") -- a loop onto the tank: refused
    if canvas.pendingWirePortPick ~= "det" then result = -3 end
    drag(11, 14, 1, 1)
    if #canvas.wires ~= 0 then result = -4 end
    choose("det", "ADD SENSING LOOP") -- plug A back to plug B
    drag(11, 14, 13, 14)
    local w = canvas.wires[1]
    if not w or w.fromElementId ~= "det" or w.toElementId ~= "det" or w.fromTerminal ~= 1 or w.toTerminal ~= 2
       or not w.waypoints or #w.waypoints ~= 6 then
        restore()
        return result == 1 and -5 or result
    end
    choose("det", "ADD SENSING LOOP") -- a plug that's taken: refused
    drag(11, 14, 21, 14)
    if #canvas.wires ~= 1 then result = -6 end
    w.waypoints = { { x = 0.5, y = 0.5 } }
    canvas._wireEditTargetId = w.id
    gdsGui_schematic_internal_onWireEditChosen(name, nil, "RESET PATH")
    if not w.waypoints or #w.waypoints ~= 6 then result = -7 end
    local kind, isHot = gdsGui_schematic_wireLineKind(name, w.id)
    if kind ~= "SENSING LOOP" or isHot then result = -8 end
    det.spritePath = _fireDetector.FIRE_BODY
    kind, isHot = gdsGui_schematic_wireLineKind(name, w.id)
    if kind ~= "SENSING LOOP" or not isHot then result = -9 end
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, { [tank.id] = "source" }, {})
    if #graph.edges ~= 0 then result = -10 end
    restore()
    return result
end

-- A discharge nozzle saved as a circle converts once, about the same center, and sprays only while a source reaches it.
function schematicDischargeNozzleTest()
    local item = _demoCatalogItem("FIRE PROTECTION", "DISCHARGE NOZZLE")
    if not item or item.spritePath ~= _dischargeNozzle.BODY then return -1 end
    local function circle(id)
        return { id = id, shapeType = "circle", componentType = "sink", x = 0.2, y = 0.4, w = 0.04, h = 0.02 }
    end
    local nozzle, disc = circle("DISCHARGE NOZZLE_1"), circle("THERMAL DISCHARGE INDICATOR_1")
    local sys = { systemType = "FIRE PROTECTION", wires = {}, controls = {}, elements = { nozzle, disc } }
    for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
    if nozzle.spritePath ~= _dischargeNozzle.BODY or nozzle.shapeType ~= "rect" or #nozzle.terminals ~= 1 then return -2 end
    if math.abs(nozzle.w - 0.08) > 1e-9 or math.abs(nozzle.h - 0.04) > 1e-9
       or math.abs(nozzle.x - 0.18) > 1e-9 or math.abs(nozzle.y - 0.39) > 1e-9 then return -3 end
    if disc.spritePath ~= _thermalDisc.BODY or math.abs(disc.w - 0.08) > 1e-9 then return -4 end
    _airOutlet.updateFlow({ elements = { nozzle } }, { [nozzle.id] = { B = true } })
    if nozzle.fluidHidden then return -5 end
    _airOutlet.updateFlow({ elements = { nozzle } }, {})
    if not nozzle.fluidHidden then return -6 end
    for _, path in ipairs({ _dischargeNozzle.BODY, _dischargeNozzle.FLOW }) do
        if not love.filesystem.getInfo(path) then return -7 end
    end
    return 1
end

-- A relief valve opens only above its set pressure and then holds its stretch
-- of line there: back to the regulator feeding it, not past that, nor past a
-- shut valve. The lower of two opens and keeps the higher shut. One saved as a
-- circle converts once.
function schematicReliefValveTest()
    local function run(tankPsi, regSet, reliefA, reliefB, gateState)
        local a = { id = "A", spritePath = _relief.BODY, terminals = _relief.TERMINALS, reliefPsi = reliefA }
        local b = { id = "B", spritePath = _relief.OPEN_BODY, terminals = _relief.TERMINALS, reliefPsi = reliefB }
        local elements = { { id = "T" }, { id = "G1" }, { id = "R", spritePath = _regulator.BODY,
            terminals = _regulator.TERMINALS, regulatorSetPsi = regSet, regulatorMaxPsi = 5000 }, { id = "G2" }, { id = "M" }, a, b }
        local graph = ModelGraph.buildGraph(elements, { { id = "V" } }, {
            { id = "w1", fromElementId = "T", toElementId = "G1" },
            { id = "w2", fromElementId = "G1", toElementId = "R", toTerminal = 1 },
            { id = "w3", fromElementId = "R", fromTerminal = 2, toElementId = "G2" },
            { id = "w4", fromElementId = "G2", toElementId = "V" },
            { id = "w5", fromElementId = "V", toElementId = "M" },
            { id = "w6", fromElementId = "A", fromTerminal = 1, toElementId = "G2" },
            { id = "w7", fromElementId = "B", fromTerminal = 1, toElementId = "M" },
        }, { T = "source", G1 = "sink", R = "path", G2 = "sink", V = "gate", M = "sink", A = "sink", B = "sink" })
        local gates = { V = gateState or "closed" }
        local limits = _relief.settle(elements, graph, { T = true }, gates, _regulator.apply(elements, graph),
            function() return tankPsi end)
        local left = ModelSolver.solveSourceLimits(graph, { T = true }, gates, limits)
        local function psi(id) return left[id] and left[id].T and math.min(tankPsi, left[id].T) end
        return a.spritePath == _relief.OPEN_BODY, b.spritePath == _relief.OPEN_BODY,
            table.concat({ psi("G1"), psi("R"), psi("G2"), psi("M") or "none" }, " ")
    end
    for i, case in ipairs({
        { { 1850, 70, 90, 95 },          false, false, "1850 70 70 70" },
        { { 1850, 90, 90, 95 },          false, false, "1850 90 90 90" },
        { { 1850, 100, 90, 95 },         true,  false, "1850 90 90 90" },
        { { 1850, 100, 95, 90 },         false, true,  "1850 90 90 90" },
        { { 80, 100, 90, 95 },           false, false, "80 80 80 80" },
        { { 1850, 100, 90, 50, "open" }, true,  false, "1850 90 90 none" },
        { { 1850, 100, 95, 50, "open" }, true,  false, "1850 95 95 none" },
    }) do
        local aOpen, bOpen, readings = run(unpack(case[1]))
        if aOpen ~= case[2] or bOpen ~= case[3] then return -i end
        if readings ~= case[4] then return -10 - i end
    end
    for i, systemType in ipairs({ "OXYGEN", "FUEL" }) do
        local item = _demoCatalogItem(systemType, "RELIEF VALVE")
        if not item or item.spritePath ~= _relief.BODY then return -20 - i end
        local old = { id = "RELIEF VALVE_1", shapeType = "circle", componentType = "sink", x = 0.2, y = 0.4, w = 0.04, h = 0.02 }
        local sys = { systemType = systemType, wires = {}, controls = {}, elements = { old } }
        for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
        if old.spritePath ~= _relief.BODY or old.shapeType ~= "rect" or #old.terminals ~= 1 then return -30 - i end
        if math.abs(old.w - 0.08) > 1e-9 or math.abs(old.h - 0.04) > 1e-9 or _relief.psi(old) ~= 90 then return -40 - i end
    end
    local graph = { nodes = { A = { role = "sink" }, B = { role = "sink" } } }
    _relief.sealShut({ { id = "A", spritePath = _relief.BODY }, { id = "B", spritePath = _relief.OPEN_BODY } }, graph)
    if graph.nodes.A.role ~= "gate" or graph.nodes.B.role ~= "sink" then return -50 end
    for _, path in ipairs({ _relief.BODY, _relief.FLOW, _relief.OPEN_BODY, _relief.OPEN_FLOW }) do
        if not love.filesystem.getInfo(path) then return -60 end
    end
    return 1
end

-- An actuator saved as a circle becomes the 5-wide art once, and its rod
-- follows the pressure reaching it; other elements keep their own art.
function schematicActuatorTest()
    local act = { id = "a", shapeType = "circle", componentType = "sink", x = 0.2, y = 0.4, w = 0.04, h = 0.02 }
    local sys = { systemType = "HYDRAULIC", wires = {}, controls = {}, elements = { act } }
    for _ = 1, 2 do _convertLegacySchematicSystem(sys, function() end) end
    if act.spritePath ~= _actuator.RETRACTED or act.shapeType ~= "rect" then return -1 end
    if math.abs(act.w - 0.1) > 1e-9 or act.x ~= 0.2 or act.h ~= 0.02 then return -2 end
    if #act.terminals ~= 1 or act.terminals == _actuator.TERMINALS then return -3 end
    local other = { id = "b", spritePath = _BATTERY_SPRITE_PATH }
    local canvas = { elements = { act, other } }
    for _, case in ipairs({ { 3000, _actuator.EXTENDED }, { 0, _actuator.RETRACTED }, { 50, _actuator.EXTENDED },
                            { -1, _actuator.RETRACTED } }) do
        _actuator.updateSprites(canvas, function() return case[1] end)
        if act.spritePath ~= case[2] then return -4 end
    end
    if other.spritePath ~= _BATTERY_SPRITE_PATH then return -5 end
    return 1
end

-- The compat notice is built from a load status, but whether it's actually
-- shown is gated on appSettings.schematicCompatCheckedVersion ~= APP_VERSION
-- (see love.load()) — verifies that gate flips to "already checked" after
-- being marked, the same one-time-per-version behavior tcAcceptedVersion
-- already relies on elsewhere in this file.
function schematicCompatNotice_gatesOncePerVersionTest()
    local savedCheckedVersion = appSettings.schematicCompatCheckedVersion
    appSettings.schematicCompatCheckedVersion = nil
    local firstBoot  = appSettings.schematicCompatCheckedVersion ~= APP_VERSION
    appSettings.schematicCompatCheckedVersion = APP_VERSION
    local secondBoot = appSettings.schematicCompatCheckedVersion ~= APP_VERSION
    appSettings.schematicCompatCheckedVersion = savedCheckedVersion

    local notice = _buildSchematicCompatNotice("ok", { notes = {}, aircraftCount = 2, systemCount = 3 })
    local mentionsCounts = notice:find("2 aircraft") ~= nil

    if firstBoot and not secondBoot and mentionsCounts then return 1 end
    return 0
end

-- A wire's resolved color comes from its OWN snapshot entry, independent of
-- the colors of the elements it connects.
function schematicResolveColorIndependenceTest()
    gdsGui_schematic_delete("unitTestCanvas2")
    gdsGui_schematic_create("unitTestCanvas2", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas2", "eA", "rect", 0, 0, 0.1, 0.1, "A", {1, 0, 0, 1})
    gdsGui_schematic_addElement("unitTestCanvas2", "eB", "rect", 0.5, 0.5, 0.1, 0.1, "B", {0, 0, 1, 1})
    gdsGui_schematic_addWire("unitTestCanvas2", "wAB", "eA", "eB", {0, 0, 0, 1})
    gdsGui_schematic_commitSnapshot("unitTestCanvas2", { signature = "", elements = {}, wires = { wAB = {0, 1, 0, 1} } })
    local _, g = gdsGui_schematic_resolveColor("unitTestCanvas2", "wire", "wAB")
    return g
end

function schematicPrepareSnapshotShapeTest()
    gdsGui_schematic_delete("unitTestCanvas3")
    gdsGui_schematic_create("unitTestCanvas3", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas3", "e1", "rect", 0, 0, 0.1, 0.1, "A", {0.2, 0.3, 0.4, 1})
    local plan = gdsGui_schematic_prepareSnapshot("unitTestCanvas3")
    local c = plan.elements["e1"]
    if plan.signature == "" and c and c[1] == 0.2 and c[2] == 0.3 and c[3] == 0.4 and c[4] == 1
       and plan.wires["e1"] == nil and plan.hasConflict == false then
        return "pass"
    end
    return "fail"
end

-- Re-capturing the exact same control combination's snapshot with a
-- different resolved color must surface as a conflict (plan.hasConflict),
-- so the app prompts to OVERWRITE/CANCEL instead of silently clobbering
-- what was previously recorded (see captureSchematicSnapshot).
function schematicPrepareSnapshotConflictTest()
    gdsGui_schematic_delete("unitTestCanvas8")
    gdsGui_schematic_create("unitTestCanvas8", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas8", "e1", "rect", 0, 0, 0.1, 0.1, "A", {1, 0, 0, 1})
    gdsGui_schematic_commitSnapshot("unitTestCanvas8", { signature = "", elements = { e1 = {1, 0, 0, 1} }, wires = {} })
    gdsGui_schematic_setPendingColor("unitTestCanvas8", "element", "e1", {0, 0, 1, 1})
    local plan = gdsGui_schematic_prepareSnapshot("unitTestCanvas8")
    if plan.hasConflict then return "pass" end
    return "fail"
end

-- Adding a new control after a snapshot was captured changes the live
-- signature (the new control joins it), orphaning the old snapshot key —
-- re-capturing under the same conditions for the controls that already
-- existed must replace that orphan rather than leave it behind alongside a
-- disconnected new entry (see _matchingSnapshotKeys in schematic_gdsGuiLib.lua).
function schematicSnapshotMigratesOnControlAddedTest()
    gdsGui_schematic_delete("unitTestCanvas9")
    gdsGui_schematic_create("unitTestCanvas9", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas9", "e1", "rect", 0, 0, 0.1, 0.1, "A", {0.55, 0.55, 0.55, 1})
    gdsGui_schematic_addControl("unitTestCanvas9", "c1", 0, 0, {"OFF", "ON"}, 0, "C1", nil)
    gdsGui_schematic_commitSnapshot("unitTestCanvas9", { signature = "c1=0", elements = { e1 = {1, 0, 0, 1} }, wires = {} })
    gdsGui_schematic_addControl("unitTestCanvas9", "c2", 0, 0, {"OFF", "ON"}, 0, "C2", nil)
    local plan = gdsGui_schematic_prepareSnapshot("unitTestCanvas9")
    gdsGui_schematic_commitSnapshot("unitTestCanvas9", plan)
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas9" then
            if c.snapshots["c1=0"] == nil and c.snapshots["c1=0,c2=0"] ~= nil then return "pass" end
            return "fail"
        end
    end
    return "fail"
end

-- Same migration, the other direction: removing a control shrinks the
-- signature, so the old (now-unreachable) wider-signature snapshot must be
-- replaced by the new capture under the narrower one.
function schematicSnapshotMigratesOnControlRemovedTest()
    gdsGui_schematic_delete("unitTestCanvas10")
    gdsGui_schematic_create("unitTestCanvas10", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas10", "e1", "rect", 0, 0, 0.1, 0.1, "A", {0.55, 0.55, 0.55, 1})
    gdsGui_schematic_addControl("unitTestCanvas10", "c1", 0, 0, {"OFF", "ON"}, 0, "C1", nil)
    gdsGui_schematic_addControl("unitTestCanvas10", "c2", 0, 0, {"OFF", "ON"}, 0, "C2", nil)
    gdsGui_schematic_commitSnapshot("unitTestCanvas10", { signature = "c1=0,c2=0", elements = { e1 = {1, 0, 0, 1} }, wires = {} })
    gdsGui_schematic_removeControl("unitTestCanvas10", "c2")
    local plan = gdsGui_schematic_prepareSnapshot("unitTestCanvas10")
    gdsGui_schematic_commitSnapshot("unitTestCanvas10", plan)
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas10" then
            if c.snapshots["c1=0,c2=0"] == nil and c.snapshots["c1=0"] ~= nil then return "pass" end
            return "fail"
        end
    end
    return "fail"
end

function schematicModeToggleTest()
    gdsGui_schematic_delete("unitTestCanvas4")
    gdsGui_schematic_create("unitTestCanvas4", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_setMode("unitTestCanvas4", "control")
    return gdsGui_schematic_getMode("unitTestCanvas4")
end

-- No snapshot exists yet for the current (no-control) signature, so the
-- element must fall back to its own default color.
function schematicResolveColorFallbackTest()
    gdsGui_schematic_delete("unitTestCanvas5")
    gdsGui_schematic_create("unitTestCanvas5", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas5", "e1", "rect", 0, 0, 0.1, 0.1, "A", {0.2, 0.3, 0.4, 1})
    local r = gdsGui_schematic_resolveColor("unitTestCanvas5", "element", "e1")
    return r
end

-- A snapshot captured for the control's current detent must be replayed the
-- next time that same combination is active — "the logic recreated".
function schematicResolveColorSnapshotMatchTest()
    gdsGui_schematic_delete("unitTestCanvas6")
    gdsGui_schematic_create("unitTestCanvas6", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas6", "e1", "rect", 0, 0, 0.1, 0.1, "A", {0.55, 0.55, 0.55, 1})
    gdsGui_schematic_addControl("unitTestCanvas6", "c1", 0, 0, {"OFF", "ON"}, 0, "C1", nil)
    gdsGui_schematic_commitSnapshot("unitTestCanvas6", { signature = "c1=0", elements = { e1 = {1, 0, 0, 1} }, wires = {} })
    local r = gdsGui_schematic_resolveColor("unitTestCanvas6", "element", "e1")
    return r
end

-- A live color-picker override takes priority over any matching snapshot.
function schematicPendingColorOverrideTest()
    gdsGui_schematic_delete("unitTestCanvas7")
    gdsGui_schematic_create("unitTestCanvas7", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas7", "e1", "rect", 0, 0, 0.1, 0.1, "A", {0.55, 0.55, 0.55, 1})
    gdsGui_schematic_setPendingColor("unitTestCanvas7", "element", "e1", {0, 1, 1, 1})
    local r = gdsGui_schematic_resolveColor("unitTestCanvas7", "element", "e1")
    return r
end

-------------------------------------------------------------------------------
-- INFERENCE MODEL TESTS
-- model/graph.lua + model/solver.lua are pure Lua and need no canvas at all
-- — hand-built node/edge tables exercise them directly, same "pure logic
-- tested directly" convention _toJSON-style helpers elsewhere in this file
-- use. The integration test below instead exercises the real main.lua
-- adapter helpers (_buildComponentTypeMap/_currentGateStates/
-- _currentSourceStates, which DO take an explicit canvas table) against a
-- throwaway canvas fetched the same way every other schematic test here
-- does, composed with the same model calls and
-- gdsGui_schematic_applySolvedColors/resolveColor the real
-- _solveCurrentSchematic uses — full Phase 1 adapter path, still isolated
-- from "mainCanvas".
-------------------------------------------------------------------------------

function modelSolverClosedGatePowersSinkTest()
    local elements = { {id = "s1"}, {id = "sink1"} }
    local controls = { {id = "g1"} }
    local wires = {
        { id = "w1", fromElementId = "s1", toElementId = "g1" },
        { id = "w2", fromElementId = "g1", toElementId = "sink1" },
    }
    local componentTypes = { s1 = "source", g1 = "gate", sink1 = "sink" }
    local graph = ModelGraph.buildGraph(elements, controls, wires, componentTypes)
    local states = ModelSolver.solve(graph, { s1 = true }, { g1 = "closed" })
    return states.sink1
end

function modelSolverOpenGateBlocksSinkTest()
    local elements = { {id = "s1"}, {id = "sink1"} }
    local controls = { {id = "g1"} }
    local wires = {
        { id = "w1", fromElementId = "s1", toElementId = "g1" },
        { id = "w2", fromElementId = "g1", toElementId = "sink1" },
    }
    local componentTypes = { s1 = "source", g1 = "gate", sink1 = "sink" }
    local graph = ModelGraph.buildGraph(elements, controls, wires, componentTypes)
    local states = ModelSolver.solve(graph, { s1 = true }, { g1 = "open" })
    return states.sink1
end

-- bus2 is reachable from the source two ways: through g1, and directly via
-- w4 — so it must still have an alternate path once w3 (the edge out of
-- g1) is excluded.
function modelGraphHasAltPathTest()
    local elements = { {id = "s1"}, {id = "bus1"}, {id = "bus2"} }
    local controls = { {id = "g1"} }
    local wires = {
        { id = "w1", fromElementId = "s1", toElementId = "bus1" },
        { id = "w2", fromElementId = "bus1", toElementId = "g1" },
        { id = "w3", fromElementId = "g1", toElementId = "bus2" },
        { id = "w4", fromElementId = "s1", toElementId = "bus2" },
    }
    local componentTypes = { s1 = "source", bus1 = "path", bus2 = "path", g1 = "gate" }
    local graph = ModelGraph.buildGraph(elements, controls, wires, componentTypes)
    return ModelGraph.hasAltPath(graph, "bus2", "w3")
end

-- A DPST (two poles: terminals 1+3 are pole 1, 2+4 pole 2 -- see the
-- catalog's own DPST SWITCH entry) with s1 on pole 1's top terminal and
-- busA on pole 1's bottom, busB/busC on pole 2's top/bottom. CLOSED must
-- power busA through pole 1 only -- never busB/busC across to the other
-- pole -- with the switch's own node reading powered; OPEN must leave busA
-- unpowered too.
function modelSolverDpstPolesIsolatedTest()
    local elements = { {id = "s1"}, {id = "busA"}, {id = "busB"}, {id = "busC"} }
    local controls = { {id = "dpst", terminals = { {pole = 1}, {pole = 2}, {pole = 1}, {pole = 2} }} }
    local wires = {
        { id = "w1", fromElementId = "s1", toElementId = "dpst", toTerminal = 1 },
        { id = "w2", fromElementId = "dpst", fromTerminal = 3, toElementId = "busA" },
        { id = "w3", fromElementId = "busB", toElementId = "dpst", toTerminal = 2 },
        { id = "w4", fromElementId = "dpst", fromTerminal = 4, toElementId = "busC" },
    }
    local componentTypes = { s1 = "source", busA = "path", busB = "path", busC = "path", dpst = "gate" }
    local graph = ModelGraph.buildGraph(elements, controls, wires, componentTypes)
    local closed = ModelSolver.solve(graph, { s1 = true }, { dpst = "closed" })
    local open = ModelSolver.solve(graph, { s1 = true }, { dpst = "open" })
    return closed.busA, closed.busB, closed.busC, closed.dpst, open.busA
end

-- A diode whose wires sit on its own anode ("in") / cathode ("out")
-- terminals, both deliberately drawn the wrong way round (d1 -> s1 onto
-- the anode, sink1 -> d1 onto the cathode) and with no positions at all:
-- the terminals alone must decide it, so s1 powers sink1 through d1 —
-- and reversed (s1 on the cathode), d1 must block it.
function modelGraphDiodeDirectionFromTerminalsTest()
    local elements = { {id = "s1"}, {id = "sink1"},
        {id = "d1", terminals = { {flow = "in"}, {flow = "out"} }} }
    local componentTypes = { s1 = "source", sink1 = "sink", d1 = "directionalGate" }
    local forward = ModelGraph.buildGraph(elements, {}, {
        { id = "w1", fromElementId = "d1", fromTerminal = 1, toElementId = "s1" },
        { id = "w2", fromElementId = "sink1", toElementId = "d1", toTerminal = 2 },
    }, componentTypes)
    local reversed = ModelGraph.buildGraph(elements, {}, {
        { id = "w1", fromElementId = "s1", toElementId = "d1", toTerminal = 2 },
        { id = "w2", fromElementId = "d1", fromTerminal = 1, toElementId = "sink1" },
    }, componentTypes)
    return ModelSolver.solve(forward, { s1 = true }, {}).sink1, ModelSolver.solve(reversed, { s1 = true }, {}).sink1
end

-- A pump pushes out of its outlet only: on, it reaches what's on the outlet and
-- never what's on the inlet, whose pipe it doesn't pressurize. Pressure from
-- elsewhere can't back into the outlet, and can't pass through a pump that's off.
function schematicPumpPortsTest()
    local function graphOf(wires, extra)
        local types = { P = "source", S = "source", U = "path", D = "path", P2 = "source", V = "directionalGate" }
        local controls = { { id = "P", terminals = _FLUID_PUMP_TERMINALS }, { id = "P2", terminals = _FLUID_PUMP_TERMINALS } }
        local elements = { { id = "S" }, { id = "U" }, { id = "D" }, { id = "V" } }
        return ModelGraph.buildGraph(elements, controls, wires, types, extra)
    end
    local wires = {
        { id = "in", fromElementId = "U", toElementId = "P", toTerminal = 1 },
        { id = "out", fromElementId = "P", fromTerminal = 2, toElementId = "D" },
    }
    local g = graphOf(wires)
    local on = { P = true }
    local states = ModelSolver.solve(g, on, {})
    if states.D ~= "powered" then return -1 end
    if states.U ~= "unpowered" then return -2 end
    if ModelSolver.wireFeed(g, "out", states, {}, on) ~= "P" then return -3 end
    if ModelSolver.wireFeed(g, "in", states, {}, on) ~= false then return -4 end

    -- The same pipes drawn from the other end, and wired to the opposite ports.
    local drawnBackward = graphOf({
        { id = "in", fromElementId = "P", fromTerminal = 1, toElementId = "U" },
        { id = "out", fromElementId = "D", toElementId = "P", toTerminal = 2 },
    })
    states = ModelSolver.solve(drawnBackward, on, {})
    if states.D ~= "powered" or states.U ~= "unpowered" then return -5 end
    local swapped = graphOf({
        { id = "in", fromElementId = "U", toElementId = "P", toTerminal = 2 },
        { id = "out", fromElementId = "P", fromTerminal = 1, toElementId = "D" },
    })
    states = ModelSolver.solve(swapped, on, {})
    if states.D ~= "unpowered" or states.U ~= "powered" then return -6 end

    -- An off pump: inlet pressure stops at it, outlet pressure never enters it.
    local upstreamFed = graphOf({ { id = "s", fromElementId = "S", toElementId = "U" }, wires[1], wires[2] })
    states = ModelSolver.solve(upstreamFed, { S = true }, {})
    if states.U ~= "powered" or states.D ~= "unpowered" then return -7 end
    if ModelSolver.wireFeed(upstreamFed, "in", states, {}, { S = true }) ~= "U" then return -8 end
    local downstreamFed = graphOf({ { id = "s", fromElementId = "S", toElementId = "D" }, wires[1], wires[2] })
    states = ModelSolver.solve(downstreamFed, { S = true }, {})
    if states.P ~= "unpowered" or states.U ~= "unpowered" then return -9 end

    -- Two outlets piped straight together conduct nothing either way.
    local headToHead = graphOf({ { id = "w", fromElementId = "P", fromTerminal = 2, toElementId = "P2", toTerminal = 2 } })
    states = ModelSolver.solve(headToHead, on, {})
    if states.P2 ~= "unpowered" then return -10 end
    if ModelSolver.wireFeed(headToHead, "w", states, {}, on) ~= false then return -11 end

    -- An outlet into a check valve only passes the way the valve faces.
    local function throughValve(rotation)
        local positions = { P = { x = 0, y = 0 }, V = { x = 1, y = 0, rotation = rotation }, D = { x = 2, y = 0 } }
        local graph = graphOf({
            { id = "a", fromElementId = "P", fromTerminal = 2, toElementId = "V" },
            { id = "b", fromElementId = "V", toElementId = "D" },
        }, positions)
        return ModelSolver.solve(graph, on, {}).D
    end
    if throughValve(0) ~= "powered" then return -12 end
    if throughValve(180) ~= "unpowered" then return -13 end

    -- A bus fed only through a pump's outlet still counts as fed some other way.
    if not ModelGraph.hasAltPath(g, "D", "nonexistent") then return -14 end
    return 1
end

-- Every pump in every liquid system has an inlet and an outlet; a pump saved
-- without them gets them on load, and a generator doesn't.
function schematicPumpCatalogPortsTest()
    local pumps = 0
    for _, system in ipairs(SCHEMATIC_CATALOG) do
        for _, item in ipairs(system.items) do
            if item.label:find("PUMP") then
                pumps = pumps + 1
                local t = item.terminals
                if not (t and t[1].flow == "in" and t[2].flow == "out") then return -1 end
            end
        end
    end
    if pumps == 0 then return -2 end
    local savedPump = { componentType = "source", overlaySpritePath = _GENERATOR_OVERLAY_SPRITE_PATH }
    if not _isUnportedFluidPump({ systemType = "FUEL" }, savedPump) then return -3 end
    if not _isUnportedFluidPump({ systemType = "HYDRAULIC" }, savedPump) then return -4 end
    if _isUnportedFluidPump({ systemType = "ELECTRICAL" }, savedPump) then return -5 end
    return 1
end

-- Every properties and rules window carries the one title: a new item's
-- placement grid and an existing one's properties grid and edit menus,
-- whatever kind of item it is.
function schematicElementPropertiesTitleTest()
    local name = "unitTestCanvasElementTitle"
    gdsGui_schematic_delete(name)
    gdsGui_schematic_create(name, "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement(name, "e1", "rect", 0.2, 0.2, 0.1, 0.1, "E1", {1, 1, 1, 1})
    gdsGui_schematic_addControl(name, "c1", 0.6, 0.6, {"OFF", "ON"}, 0, "C1")
    gdsGui_schematic_addAnnunciator(name, "a1", "A1", {1, 1, 1, 1}, true)
    gdsGui_schematic_addWire(name, "w1", "e1", "c1", {1, 1, 1, 1})
    local canvas
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == name then canvas = c end
    end
    local function firstLine()
        local title = canvas.menu and canvas.menu.title or ""
        canvas.menu = nil
        return (title:match("^[^\n]*"))
    end
    local expected = "ELEMENT PROPERTIES"
    gdsGui_schematic_openElementEditMenu(name, "e1")
    if firstLine() ~= expected then return -1 end
    gdsGui_schematic_openControlEditMenu(name, "c1")
    if firstLine() ~= expected then return -2 end
    gdsGui_schematic_openWireEditMenu(name, "w1")
    if firstLine() ~= expected then return -3 end
    gdsGui_schematic_openAnnunciatorEditMenu(name, "a1")
    if firstLine() ~= expected then return -4 end
    gdsGui_schematic_openPropertiesMenu(name, "e1")
    if firstLine() ~= expected then return -5 end
    gdsGui_schematic_openPropertiesMenu(name, "c1")
    if firstLine() ~= expected then return -6 end
    gdsGui_schematic_delete(name)
    return 1
end

-- s1 (on) feeds bus1 directly; s2 (off, e.g. an off generator) also sits on
-- bus1, with sink2 wired only through s2. s2's own terminal must read
-- powered (the real wire from bus1 carries voltage right up to it, same as
-- a gate's input terminal) but it must still block propagation PAST
-- itself, same as a gate blocks onward when open — so sink2, reachable
-- only through s2, must stay unpowered.
function modelSolverOffSourceReachedButBlocksPastTest()
    local elements = { {id = "bus1"}, {id = "sink2"} }
    local controls = { {id = "s1"}, {id = "s2"} }
    local wires = {
        { id = "w1", fromElementId = "s1", toElementId = "bus1" },
        { id = "w2", fromElementId = "bus1", toElementId = "s2" },
        { id = "w3", fromElementId = "s2", toElementId = "sink2" },
    }
    local componentTypes = { s1 = "source", s2 = "source", bus1 = "path", sink2 = "sink" }
    local graph = ModelGraph.buildGraph(elements, controls, wires, componentTypes)
    local states = ModelSolver.solve(graph, { s1 = true, s2 = false }, {})
    return states.s2, states.sink2
end

-- A diode (d1, rotation 0 -- its own artwork points +x, see
-- schematic_gdsGuiLib.lua's _drawDiodeSymbol) sits between "left" and
-- "right", BOTH wires deliberately drawn pointing OUT of the diode
-- (d1->left, d1->right) -- the exact "inconsistent per-wire draw order"
-- bug class reported against the old convention. With real positions
-- supplied, geometry must override that draw order entirely: current
-- should flow left->right (matching the diode's rotation), never the
-- reverse, regardless of how either wire was drawn.
function modelGraphDiodeDirectionFromRotationTest()
    local elements = { {id = "left"}, {id = "right"}, {id = "d1"} }
    local controls = {}
    local wires = {
        { id = "w1", fromElementId = "d1", toElementId = "left" },
        { id = "w2", fromElementId = "d1", toElementId = "right" },
    }
    local positions = {
        left = { x = 0.2, y = 0.5, rotation = 0 },
        d1 = { x = 0.5, y = 0.5, rotation = 0 },
        right = { x = 0.8, y = 0.5, rotation = 0 },
    }
    local forwardTypes = { left = "source", right = "sink", d1 = "directionalGate" }
    local forwardGraph = ModelGraph.buildGraph(elements, controls, wires, forwardTypes, positions)
    local rightPowered = ModelSolver.solve(forwardGraph, { left = true }, {}).right

    local reverseTypes = { left = "sink", right = "source", d1 = "directionalGate" }
    local reverseGraph = ModelGraph.buildGraph(elements, controls, wires, reverseTypes, positions)
    local leftPowered = ModelSolver.solve(reverseGraph, { right = true }, {}).left

    return rightPowered, leftPowered
end

-- The exact real-world layout that broke a plain sign-of-cosine test: a
-- source (e.g. an off generator) wired in from dead BELOW a diode (a
-- perpendicular bearing relative to the diode's own rotation-0/pointing-
-- right axis) whose wire then bends sideways to a bus up and to the
-- right. The connection is drawn correctly; only the diode's sibling
-- comparison (see _resolveDirectionalEdges) can tell that "perpendicular"
-- neighbor is still the relatively-more-behind one of the two, and so the
-- entry/anode side. Mirrors GENR_1/DIODE_7/BUS_3 from a real saved
-- schematic.
function modelGraphDiodeDirectionIgnoresPerpendicularBendTest()
    local elements = { {id = "bus1"}, {id = "d1"} }
    local controls = { {id = "gen1"} }
    local wires = {
        { id = "w1", fromElementId = "gen1", toElementId = "d1" },
        { id = "w2", fromElementId = "d1", toElementId = "bus1" },
    }
    local componentTypes = { bus1 = "path", d1 = "directionalGate", gen1 = "source" }
    local positions = {
        gen1 = { x = 0.4416, y = 0.4871, rotation = 0 },  -- straight below d1: perpendicular bearing
        d1   = { x = 0.4416, y = 0.4403, rotation = 0 },
        bus1 = { x = 0.5415, y = 0.4169, rotation = 0 },  -- up and to the right: on-axis
    }
    local graph = ModelGraph.buildGraph(elements, controls, wires, componentTypes, positions)
    local poweredFromGenerator = ModelSolver.solve(graph, { gen1 = true }, {}).bus1
    local backfeedIntoGenerator = ModelSolver.solve(graph, { gen1 = false }, {}).gen1
    return poweredFromGenerator, backfeedIntoGenerator
end

-- Two diodes wired DIRECTLY together, each rotated so its own cathode
-- faces the other (d1 rotation 180 points away from d2 sitting to its
-- right; d2 rotation 0 points away from d1 sitting to its left) -- a
-- genuine contradiction, since neither diode's own rotation agrees on
-- who feeds whom. The old code only ever consulted whichever end
-- happened to be the wire's own fromElementId (here d1), confidently
-- REVERSING the wire's drawn d1->d2 order to d2->d1 off that single,
-- arbitrarily-picked side while silently ignoring that d2's own rotation
-- disagrees just as much. The fix (_resolveDirectionalEdges' bothGates
-- branch) detects the contradiction and leaves the edge unresolved,
-- which makes buildGraph fall back to the wire's own original d1->d2
-- draw order instead of confidently asserting the reverse.
function modelGraphDiodeToDiodeContradictionFallsBackToDrawOrderTest()
    local elements = { {id = "d1"}, {id = "d2"} }
    local wires = {
        { id = "w1", fromElementId = "d1", toElementId = "d2" },
    }
    local positions = {
        d1 = { x = 0.3, y = 0.5, rotation = 180 }, -- forward points away from d2
        d2 = { x = 0.5, y = 0.5, rotation = 0 },   -- forward points away from d1
    }
    local componentTypes = { d1 = "directionalGate", d2 = "directionalGate" }
    local graph = ModelGraph.buildGraph(elements, {}, wires, componentTypes, positions)
    local w1Edge = nil
    for _, e in ipairs(graph.edges) do if e.id == "w1" then w1Edge = e end end
    return w1Edge.fromId, w1Edge.toId
end

-- Integration test for the directionalGate wire-coloring fix
-- (_solveCurrentSchematic's own wire loop, reproduced manually here since
-- that function is hardcoded to "mainCanvas" only — same reason
-- schematicComponentTypePropagationTest below reproduces its solve step
-- by hand): a diode (rotation 270, so it conducts upward) sits between an
-- OFF generator below it and a bus above it that's ALSO independently fed
-- by an always-on battery, wired straight to the bus with no gate between
-- them. The diode's own node must stay unpowered (nothing feeds its
-- anode/generator side) but the wire from the diode to the bus must still
-- read powered -- it's directly wired to an already-hot bus, and the
-- diode's single shared node can't represent its two leads (hot cathode,
-- cold anode) independently. Without the fix, requiring both wire ends
-- powered off that single node would leave this wire gray forever.
function schematicDiodeCathodeWireFollowsBusTest()
    gdsGui_schematic_delete("unitTestCanvas22")
    gdsGui_schematic_create("unitTestCanvas22", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addControl("unitTestCanvas22", "gen1", 0.3, 0.6, {"OFF", "ON"}, 0, "GEN 1", nil,
        1, nil, 0, nil, nil, nil, "source")
    gdsGui_schematic_addElement("unitTestCanvas22", "diode1", "diode", 0.28, 0.4, 0.05, 0.05, "D1", nil,
        nil, 270, nil, "directionalGate")
    gdsGui_schematic_addElement("unitTestCanvas22", "bus1", "rect", 0.3, 0.1, 0.1, 0.1, "BUS 1", nil,
        nil, 0, nil, "path")
    gdsGui_schematic_addElement("unitTestCanvas22", "batt1", "rect", 0.6, 0.1, 0.1, 0.1, "BATT 1", nil,
        nil, 0, nil, "source")
    gdsGui_schematic_addWire("unitTestCanvas22", "w1", "gen1", "diode1", nil)
    gdsGui_schematic_addWire("unitTestCanvas22", "w2", "diode1", "bus1", nil)
    gdsGui_schematic_addWire("unitTestCanvas22", "w3", "batt1", "bus1", nil)

    local canvas = nil
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas22" then canvas = c end
    end
    if not canvas then return "canvas not found" end

    local componentTypes = _buildComponentTypeMap(canvas)
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes,
        _nodePositionsForGraph(canvas))
    local sourceStates = _currentSourceStates(canvas, componentTypes)
    local gateStates = _currentGateStates(canvas, componentTypes)
    local nodeStates = ModelSolver.solve(graph, sourceStates, gateStates)

    local w2 = nil
    for _, w in ipairs(canvas.wires) do if w.id == "w2" then w2 = w end end
    local fromIsGate = componentTypes[w2.fromElementId] == "directionalGate"
    local otherId = fromIsGate and w2.toElementId or w2.fromElementId
    local wirePowered = nodeStates[otherId] == ModelSolver.POWERED

    return nodeStates.diode1, wirePowered
end

-- Full Phase 1 adapter path against a throwaway canvas: GEN 1 (source,
-- control) -> SW 1 (gate, control) -> BUS 1 (path, element), switch ON,
-- never a single snapshot painted. If propagation is wiring correctly, BUS
-- 1 resolves straight to the electrical medium's "powered" color via the
-- predictedColor tier — this is Phase 1's whole point.
function schematicComponentTypePropagationTest()
    gdsGui_schematic_delete("unitTestCanvas20")
    gdsGui_schematic_create("unitTestCanvas20", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addControl("unitTestCanvas20", "gen1", 0, 0, {"OFF", "ON"}, 1, "GEN 1", nil,
        1, nil, nil, nil, nil, nil, "source")
    gdsGui_schematic_addControl("unitTestCanvas20", "sw1", 0.3, 0, {"OFF", "ON"}, 1, "SW 1", nil,
        1, nil, nil, nil, nil, nil, "gate")
    gdsGui_schematic_addElement("unitTestCanvas20", "bus1", "rect", 0.6, 0, 0.1, 0.1, "BUS 1", nil,
        nil, nil, nil, "path")
    gdsGui_schematic_addWire("unitTestCanvas20", "w1", "gen1", "sw1", nil)
    gdsGui_schematic_addWire("unitTestCanvas20", "w2", "sw1", "bus1", nil)

    local canvas = nil
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas20" then canvas = c end
    end
    if not canvas then return "canvas not found" end

    local componentTypes = _buildComponentTypeMap(canvas)
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))
    local sourceStates = _currentSourceStates(canvas, componentTypes)
    local gateStates = _currentGateStates(canvas, componentTypes)
    local nodeStates = ModelSolver.solve(graph, sourceStates, gateStates)

    gdsGui_schematic_applySolvedColors("unitTestCanvas20",
        { elements = { bus1 = ELECTRICAL_MEDIUM.style[nodeStates.bus1] }, wires = {}, controls = {} })
    local r = gdsGui_schematic_resolveColor("unitTestCanvas20", "element", "bus1")
    return r
end

-- Same source -> gate -> sink topology as the solver tests above, but this
-- time the gate itself is reached (powered) and the sink is ALSO powered
-- with no alternate path to the source — the only way that's consistent
-- is a closed gate.
function modelLearnerInferGateClosedTest()
    local elements = { {id = "s1"}, {id = "sink1"} }
    local controls = { {id = "g1"} }
    local wires = {
        { id = "w1", fromElementId = "s1", toElementId = "g1" },
        { id = "w2", fromElementId = "g1", toElementId = "sink1" },
    }
    local componentTypes = { s1 = "source", g1 = "gate", sink1 = "sink" }
    local graph = ModelGraph.buildGraph(elements, controls, wires, componentTypes)
    local nodeStates = { s1 = "powered", g1 = "powered", sink1 = "powered" }
    return ModelLearner.inferGate("g1", nodeStates, graph)
end

-- Same topology, gate reached (powered) but the sink is unpowered — the
-- only way that's consistent is an open gate.
function modelLearnerInferGateOpenTest()
    local elements = { {id = "s1"}, {id = "sink1"} }
    local controls = { {id = "g1"} }
    local wires = {
        { id = "w1", fromElementId = "s1", toElementId = "g1" },
        { id = "w2", fromElementId = "g1", toElementId = "sink1" },
    }
    local componentTypes = { s1 = "source", g1 = "gate", sink1 = "sink" }
    local graph = ModelGraph.buildGraph(elements, controls, wires, componentTypes)
    local nodeStates = { s1 = "powered", g1 = "powered", sink1 = "unpowered" }
    return ModelLearner.inferGate("g1", nodeStates, graph)
end

-- The gate was never even reached in this snapshot (everything unpowered)
-- — there's no evidence either way, so this must stay "unknown", never a
-- guess.
function modelLearnerInferGateUnknownWhenUnreachedTest()
    local elements = { {id = "s1"}, {id = "sink1"} }
    local controls = { {id = "g1"} }
    local wires = {
        { id = "w1", fromElementId = "s1", toElementId = "g1" },
        { id = "w2", fromElementId = "g1", toElementId = "sink1" },
    }
    local componentTypes = { s1 = "source", g1 = "gate", sink1 = "sink" }
    local graph = ModelGraph.buildGraph(elements, controls, wires, componentTypes)
    local nodeStates = { s1 = "unpowered", g1 = "unpowered", sink1 = "unpowered" }
    return ModelLearner.inferGate("g1", nodeStates, graph)
end

-- Integration test against a throwaway canvas: source -> gate (a real,
-- user-toggled control here, same as Phase 1's test — inferGate doesn't
-- care HOW the gate's position was set, only what the painted colors show)
-- -> sink. Captures two real snapshots via the actual prepareSnapshot/
-- commitSnapshot path (one with the gate closed, one open), each hand-
-- painted via pendingColor exactly like the PAINT tool's _applyPaint does
-- internally, then asserts model/learner.lua deduces the right state for
-- each snapshot purely from its own colors.
function schematicDeducedGateStatesFromSnapshotsTest()
    gdsGui_schematic_delete("unitTestCanvas21")
    gdsGui_schematic_create("unitTestCanvas21", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas21", "s1", "rect", 0, 0, 0.1, 0.1, "SRC", nil, nil, nil, nil, "source")
    gdsGui_schematic_addControl("unitTestCanvas21", "g1", 0.3, 0, {"OPEN", "CLOSED"}, 0, "G1", nil,
        1, nil, nil, nil, nil, nil, "gate")
    gdsGui_schematic_addElement("unitTestCanvas21", "snk1", "rect", 0.6, 0, 0.1, 0.1, "SNK", nil, nil, nil, nil, "sink")
    gdsGui_schematic_addWire("unitTestCanvas21", "w1", "s1", "g1", nil)
    gdsGui_schematic_addWire("unitTestCanvas21", "w2", "g1", "snk1", nil)

    local canvas = nil
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas21" then canvas = c end
    end
    if not canvas then return false end

    local POWERED, UNPOWERED = ELECTRICAL_MEDIUM.style.powered, ELECTRICAL_MEDIUM.style.unpowered

    -- Snapshot 1: gate at detent 1 ("CLOSED"), everything painted powered.
    canvas.controls[1].detentIndex = 1
    canvas.elements[1].pendingColor = POWERED -- s1
    canvas.controls[1].pendingColor = POWERED -- g1
    canvas.elements[2].pendingColor = POWERED -- snk1
    gdsGui_schematic_commitSnapshot("unitTestCanvas21", gdsGui_schematic_prepareSnapshot("unitTestCanvas21"))
    local sigClosed = gdsGui_schematic_computeSignature("unitTestCanvas21")

    -- Snapshot 2: gate at detent 0 ("OPEN") — still energized at its own
    -- input, but the sink it feeds is unreached.
    canvas.controls[1].detentIndex = 0
    canvas.elements[1].pendingColor = POWERED
    canvas.controls[1].pendingColor = POWERED
    canvas.elements[2].pendingColor = UNPOWERED
    gdsGui_schematic_commitSnapshot("unitTestCanvas21", gdsGui_schematic_prepareSnapshot("unitTestCanvas21"))
    local sigOpen = gdsGui_schematic_computeSignature("unitTestCanvas21")

    local componentTypes = _buildComponentTypeMap(canvas)
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))
    local closedStates = ModelLearner.deduceAllGates(graph, _snapshotToNodeStates(canvas.snapshots[sigClosed], graph))
    local openStates = ModelLearner.deduceAllGates(graph, _snapshotToNodeStates(canvas.snapshots[sigOpen], graph))

    return closedStates.g1 == "closed" and openStates.g1 == "open"
end

-- A condition that perfectly predicts the gate's result in both examples
-- -> a learned single-condition rule naming that exact condition.
function modelLearnerFindRuleSingleConditionTest()
    local examples = {
        { nodeStates = { cond = "powered" }, result = "closed" },
        { nodeStates = { cond = "unpowered" }, result = "open" },
    }
    local rule = ModelLearner.findSimplestRule("g1", examples, { "cond" })
    if rule.status ~= "learned" then return "fail:" .. tostring(rule.status) end
    return rule.conditionIds[1], rule.resultState
end

-- The only candidate condition contradicts itself (same state, different
-- results across examples) -- never guess, report no consistent rule.
function modelLearnerFindRuleContradictionTest()
    local examples = {
        { nodeStates = { cond = "powered" }, result = "closed" },
        { nodeStates = { cond = "powered" }, result = "open" },
    }
    local rule = ModelLearner.findSimplestRule("g1", examples, { "cond" })
    return rule.status
end

-- Neither condition alone explains the gate (each contradicts itself in
-- isolation), but the PAIR together does -- single-condition search must
-- exhaust before falling through to pairs.
function modelLearnerFindRulePairConditionTest()
    local examples = {
        { nodeStates = { condA = "powered", condB = "powered" }, result = "closed" },
        { nodeStates = { condA = "powered", condB = "unpowered" }, result = "open" },
        { nodeStates = { condA = "unpowered", condB = "powered" }, result = "open" },
    }
    local rule = ModelLearner.findSimplestRule("g1", examples, { "condA", "condB" })
    if rule.status ~= "learned" then return "fail:" .. tostring(rule.status) end
    return #rule.conditionIds
end

-- Integration test: two independently-toggled gates (g1 feeding sink1,
-- swA feeding busA, no wire between the two branches at all) painted
-- across two snapshots so that g1's deduced state tracks busA's power
-- exactly, while every other node (s1, s2, swA, sink1 by itself) is
-- either constant or IS the gate's own direct effect — proving the
-- learner picks the genuinely correlated, independent busA over those,
-- purely from candidate order (busA sorts first alphabetically here).
function schematicGateRuleLearnedFromSnapshotsTest()
    gdsGui_schematic_delete("unitTestCanvas22")
    gdsGui_schematic_create("unitTestCanvas22", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas22", "s1", "rect", 0, 0, 0.1, 0.1, "S1", nil, nil, nil, nil, "source")
    gdsGui_schematic_addElement("unitTestCanvas22", "sink1", "rect", 0.6, 0, 0.1, 0.1, "SNK", nil, nil, nil, nil, "sink")
    gdsGui_schematic_addElement("unitTestCanvas22", "s2", "rect", 0, 0.3, 0.1, 0.1, "S2", nil, nil, nil, nil, "source")
    gdsGui_schematic_addElement("unitTestCanvas22", "busA", "rect", 0.6, 0.3, 0.1, 0.1, "BUSA", nil, nil, nil, nil, "path")
    gdsGui_schematic_addControl("unitTestCanvas22", "g1", 0.3, 0, {"OPEN", "CLOSED"}, 0, "G1", nil,
        1, nil, nil, nil, nil, nil, "gate")
    gdsGui_schematic_addControl("unitTestCanvas22", "swA", 0.3, 0.3, {"OPEN", "CLOSED"}, 0, "SWA", nil,
        1, nil, nil, nil, nil, nil, "gate")
    gdsGui_schematic_addWire("unitTestCanvas22", "w1", "s1", "g1", nil)
    gdsGui_schematic_addWire("unitTestCanvas22", "w2", "g1", "sink1", nil)
    gdsGui_schematic_addWire("unitTestCanvas22", "w3", "s2", "swA", nil)
    gdsGui_schematic_addWire("unitTestCanvas22", "w4", "swA", "busA", nil)

    local canvas = nil
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas22" then canvas = c end
    end
    if not canvas then return "fail: canvas not found" end

    local POWERED, UNPOWERED = ELECTRICAL_MEDIUM.style.powered, ELECTRICAL_MEDIUM.style.unpowered

    -- Snapshot 1: both gates CLOSED -- g1 closed (sink powered), busA powered.
    canvas.controls[1].detentIndex = 1 -- g1
    canvas.controls[2].detentIndex = 1 -- swA
    canvas.elements[1].pendingColor = POWERED   -- s1
    canvas.controls[1].pendingColor = POWERED   -- g1
    canvas.elements[2].pendingColor = POWERED   -- sink1
    canvas.elements[3].pendingColor = POWERED   -- s2
    canvas.controls[2].pendingColor = POWERED   -- swA
    canvas.elements[4].pendingColor = POWERED   -- busA
    gdsGui_schematic_commitSnapshot("unitTestCanvas22", gdsGui_schematic_prepareSnapshot("unitTestCanvas22"))

    -- Snapshot 2: both gates OPEN -- g1 open (sink unpowered), busA unpowered.
    canvas.controls[1].detentIndex = 0
    canvas.controls[2].detentIndex = 0
    canvas.elements[1].pendingColor = POWERED
    canvas.controls[1].pendingColor = POWERED
    canvas.elements[2].pendingColor = UNPOWERED
    canvas.elements[3].pendingColor = POWERED
    canvas.controls[2].pendingColor = POWERED
    canvas.elements[4].pendingColor = UNPOWERED
    gdsGui_schematic_commitSnapshot("unitTestCanvas22", gdsGui_schematic_prepareSnapshot("unitTestCanvas22"))

    local componentTypes = _buildComponentTypeMap(canvas)
    local graph = ModelGraph.buildGraph(canvas.elements, canvas.controls, canvas.wires, componentTypes, _nodePositionsForGraph(canvas))

    local examples = {}
    for _, snapshot in pairs(canvas.snapshots) do
        local nodeStates = _snapshotToNodeStates(snapshot, graph)
        local gateStates = ModelLearner.deduceAllGates(graph, nodeStates)
        if gateStates.g1 ~= ModelLearner.UNKNOWN then
            table.insert(examples, { nodeStates = nodeStates, result = gateStates.g1 })
        end
    end

    local candidateIds = {}
    for id in pairs(graph.nodes) do
        if id ~= "g1" then table.insert(candidateIds, id) end
    end
    table.sort(candidateIds)

    local rule = ModelLearner.findSimplestRule("g1", examples, candidateIds)
    if rule.status ~= "learned" then return "fail: " .. tostring(rule.status) end
    if rule.conditionIds[1] ~= "busA" then return "fail: conditionId=" .. tostring(rule.conditionIds[1]) end
    return rule.resultState
end

-- An independent bus (busX) is always powered regardless of g1 -- the
-- rule's verdict never changes, so the feedback loop settles immediately.
function modelSolverSolveWithRulesConvergesTest()
    local elements = { {id="s1"}, {id="sink1"}, {id="sX"}, {id="busX"} }
    local controls = { {id="g1"} }
    local wires = {
        { id="w1", fromElementId="s1", toElementId="g1" },
        { id="w2", fromElementId="g1", toElementId="sink1" },
        { id="w3", fromElementId="sX", toElementId="busX" },
    }
    local componentTypes = { s1="source", g1="gate", sink1="sink", sX="source", busX="path" }
    local graph = ModelGraph.buildGraph(elements, controls, wires, componentTypes)
    local rule = { status="learned", conditionIds={"busX"}, conditionStates={busX="powered"}, resultState="closed" }
    local result = ModelSolver.solveWithRules(graph, { s1=true, sX=true }, {}, { g1=rule })
    return result.converged, result.gateStates.g1
end

-- g1 is told to close exactly when the one bus it SOLELY feeds is
-- unpowered -- i.e. exactly when g1 itself is currently open -- so every
-- re-evaluation flips it. No fixed point exists; must report non-convergence.
function modelSolverSolveWithRulesDetectsOscillationTest()
    local elements = { {id="s1"}, {id="busA"} }
    local controls = { {id="g1"} }
    local wires = {
        { id="w1", fromElementId="s1", toElementId="g1" },
        { id="w2", fromElementId="g1", toElementId="busA" },
    }
    local componentTypes = { s1="source", g1="gate", busA="path" }
    local graph = ModelGraph.buildGraph(elements, controls, wires, componentTypes)
    local rule = { status="learned", conditionIds={"busA"}, conditionStates={busA="unpowered"}, resultState="closed" }
    local result = ModelSolver.solveWithRules(graph, { s1=true }, {}, { g1=rule })
    return result.converged
end

function formatRuleTextLearnedSingleConditionTest()
    local rule = { status="learned", conditionIds={"busA"}, conditionStates={busA="powered"}, resultState="closed" }
    return _formatRuleText("g1", rule, { g1="RELAY 1", busA="BUS A" })
end

function formatRuleTextNoRuleYetTest()
    return _formatRuleText("g1", { status="noRule" }, { g1="RELAY 1" })
end

-- _labelsByIdForCanvas (the live-canvas adapter) feeding straight into
-- _formatRuleText, against real elements/controls with their own labels.
function schematicFormatRuleTextUsesCanvasLabelsTest()
    gdsGui_schematic_delete("unitTestCanvas23")
    gdsGui_schematic_create("unitTestCanvas23", "UnitTestPage", 0, 0, "LT", 1, 1)
    gdsGui_schematic_addElement("unitTestCanvas23", "busA", "rect", 0, 0, 0.1, 0.1, "BUS A", nil, nil, nil, nil, "path")
    gdsGui_schematic_addControl("unitTestCanvas23", "g1", 0.3, 0, {"OPEN", "CLOSED"}, 0, "RELAY 1", nil,
        1, nil, nil, nil, nil, nil, "gate")

    local canvas = nil
    for _, c in ipairs(globApp.objects.schematics) do
        if c.name == "unitTestCanvas23" then canvas = c end
    end
    if not canvas then return "fail: canvas not found" end

    local rule = { status="learned", conditionIds={"busA"}, conditionStates={busA="powered"}, resultState="closed" }
    return _formatRuleText("g1", rule, _labelsByIdForCanvas(canvas))
end

-- _lockGateRule must flip a learned rule to locked (so _recomputeGateRules
-- will never relearn over it), and must leave a non-learned rule alone.
function schematicLockGateRuleTest()
    local canvasA = { rules = { g1 = { status="learned", conditionIds={}, conditionStates={}, resultState="closed" } } }
    _lockGateRule(canvasA, "g1")
    local lockedResult = canvasA.rules.g1.status

    local canvasB = { rules = { g1 = { status="noRule" } } }
    _lockGateRule(canvasB, "g1")
    local noRuleResult = canvasB.rules.g1.status

    return lockedResult, noRuleResult
end

-- GEN1 - BUS1 - [TIE] - BUS2 - GEN2, with a command switch on the tie's
-- signal terminal. Shared by the two relay tests below.
function _relays.testGraph()
    local elements = { { id = "bus1" }, { id = "bus2" }, { id = "tie", terminals = { {}, {}, { signal = true } } } }
    local controls = { { id = "gen1" }, { id = "gen2" }, { id = "sw" } }
    local wires = {
        { id = "w1", fromElementId = "gen1", toElementId = "bus1" },
        { id = "w2", fromElementId = "gen2", toElementId = "bus2" },
        { id = "w3", fromElementId = "bus1", toElementId = "tie", toTerminal = 1 },
        { id = "w4", fromElementId = "tie", toElementId = "bus2", fromTerminal = 2 },
        { id = "w5", fromElementId = "tie", toElementId = "sw", fromTerminal = 3 },
    }
    local types = { bus1 = "path", bus2 = "path", tie = "gate", gen1 = "source", gen2 = "source" }
    return ModelGraph.buildGraph(elements, controls, wires, types)
end

-- The command wire carries no power: GEN1 must not reach the switch's side
-- through it, and it's reported in signalWires.
function schematicRelaySignalWireCarriesNoPowerTest()
    local graph = _relays.testGraph()
    return graph.signalWires.w5 == true, #graph.edges
end

-- Logic set as "both buses live -> open" and "one side live -> closed"
-- (switch CLOSED): the mirror-image one-side case is covered too, nothing
-- live keeps the default open, and switch OPEN was never set so stays open.
function schematicRelayAppliesSetLogicTest()
    local Relay = _relays.model
    local graph = _relays.testGraph()
    local volts = { gen1 = 28, gen2 = 28 }
    local relay = { id = "tie", terminalNodeIds = { "bus1", "bus2" }, gear = "DOWN", command = "CLOSED" }
    local function keyFor(sourceStates)
        local a, b = Relay.senseInputs(graph, sourceStates, {}, relay, volts)
        return Relay.buildKey("DOWN", "CLOSED", a, b)
    end
    local rules = { tie = {
        [keyFor({ gen1 = true, gen2 = true })] = "open",
        [keyFor({ gen1 = true })] = "closed",
    } }
    local onlyGen2 = Relay.resolve(graph, { gen2 = true }, {}, { relay }, rules, volts).tie
    local both = Relay.resolve(graph, { gen1 = true, gen2 = true }, {}, { relay }, rules, volts).tie
    local none = Relay.resolve(graph, {}, {}, { relay }, rules, volts).tie
    relay.command = "OPEN"
    local switchOpen = Relay.resolve(graph, { gen1 = true }, {}, { relay }, rules, volts).tie
    return keyFor({ gen1 = true }), onlyGen2, both, none, switchOpen
end

function suggestNextSnapshotNoCapturesYetTest()
    local controls = { {id="a", numDetents=2}, {id="b", numDetents=2} }
    local suggestion = ModelSuggest.suggestNextSnapshot(controls, {})
    return suggestion.signature
end

function suggestNextSnapshotOneFlipFromCapturedTest()
    local controls = { {id="a", numDetents=2}, {id="b", numDetents=2} }
    local captured = { ["a=0,b=0"] = true }
    local suggestion = ModelSuggest.suggestNextSnapshot(controls, captured)
    return suggestion.signature, suggestion.flippedControlId
end

function suggestNextSnapshotNilWhenFullyCapturedTest()
    local controls = { {id="a", numDetents=2} }
    local captured = { ["a=0"] = true, ["a=1"] = true }
    local suggestion = ModelSuggest.suggestNextSnapshot(controls, captured)
    if suggestion == nil then return "nil" end
    return suggestion.signature
end

-- "a" is iterated before "b" in controls, so a=1,b=0 is the FIRST
-- untested neighbor suggestNextSnapshot's own "first one wins" shortcut
-- would return -- scoreFn instead rates the SECOND-considered a=0,b=1
-- higher, proving suggestTargetedSnapshot keeps searching and picks the
-- best-scored candidate rather than stopping at the first.
function suggestTargetedSnapshotPicksHighestScoringCandidateTest()
    local controls = { {id="a", numDetents=2}, {id="b", numDetents=2} }
    local captured = { ["a=0,b=0"] = true }
    local function scoreFn(candidate)
        if candidate.b == 1 then return 2 end
        return 1
    end
    local suggestion = ModelSuggest.suggestTargetedSnapshot(controls, captured, scoreFn)
    return suggestion.signature
end

-- A scoreFn that never returns a truthy score (every candidate is
-- genuinely useless to the caller's own goal) must yield nil, not an
-- arbitrary untested neighbor -- the caller (main.lua's AI panel) relies
-- on nil to know it should fall back to plain suggestNextSnapshot instead.
function suggestTargetedSnapshotNilWhenScoreFnNeverScoresTest()
    local controls = { {id="a", numDetents=2}, {id="b", numDetents=2} }
    local captured = { ["a=0,b=0"] = true }
    local suggestion = ModelSuggest.suggestTargetedSnapshot(controls, captured, function() return nil end)
    if suggestion == nil then return "nil" end
    return suggestion.signature
end

-- incrsMinRHTopTimer/incrsSecRHTopTimer must never push timer.t past 59:59
-- -- the timerTopRight display container is sized for exactly that (see
-- format_time's own 3599s test) and silently clips/overflows past it.
function timerIncrsMin_clampsAt5959Test()
    timer.t = 3599
    incrsMinRHTopTimer()
    local afterMin = timer.t
    timer.t = 3599
    incrsSecRHTopTimer()
    local afterSec = timer.t
    return afterMin, afterSec
end

-- Bumping the timer back above the <=3s warning window with +1 min must
-- re-arm blink.navSent, so a countdown that re-enters that window a
-- second time still gets the early warning navigation (see love.update's
-- COUNT DOWN branch and _rearmPreAlarmNavIfAboveWindow's own comment).
function timerIncrsMin_rearmsPreAlarmNavTest()
    timer.t = 2
    blink.navSent = true
    incrsMinRHTopTimer()
    return blink.navSent
end

-------------------------------------------------------------------------------
-- APP-SPECIFIC UNIT TESTS
-- Registered here (top-level, after all app functions are defined) so both
-- the "gui" and "app" suites exist when gdsGui_dev_createUnitTestObjects()
-- builds the devUnitTest table below.
-------------------------------------------------------------------------------
gdsGui_unitTests_registerSuite("app", function()
    -- Tests change settings through the app's own handlers: keep them in
    -- memory only, and put the user's settings back afterwards.
    _appSettingsSaveSuspended = true
    local settingsBeforeTests = {}
    for k, v in pairs(appSettings) do settingsBeforeTests[k] = v end
    -- Likewise the calculator's live selections, which the knob/slider
    -- handler tests set: a re-run from the dev panel mustn't leave the
    -- crosswind readout working from test values.
    local liveSelections = { "selectedWindSpeed", "selectedWindGust", "selectedKnobPos", "selectedWindDirection" }
    local selectionsBeforeTests = {}
    for _, name in ipairs(liveSelections) do selectionsBeforeTests[name] = _G[name] end

    --------------------------------------------------------------------------
    --  format_time
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="format_time_zero",
        ["funcName"]={"format_time"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"00:00"}}

    gdsGui_dev_testExecute {["id"]="format_time_90sec",
        ["funcName"]={"format_time"},
        ["funcParameters"]={90},
        ["funcExpctOutput"]={"01:30"}}

    gdsGui_dev_testExecute {["id"]="format_time_3599sec",
        ["funcName"]={"format_time"},
        ["funcParameters"]={3599},
        ["funcExpctOutput"]={"59:59"}}

    gdsGui_dev_testExecute {["id"]="format_time_negative_clamps_to_zero",
        ["funcName"]={"format_time"},
        ["funcParameters"]={-5},
        ["funcExpctOutput"]={"00:00"}}

    --------------------------------------------------------------------------
    --  _formatRequiredFPM
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="formatRequiredFPM_normal",
        ["funcName"]={"_formatRequiredFPM"},
        ["funcParameters"]={1000, 5},
        ["funcExpctOutput"]={"REQ FPM:\n200"}}

    -- time = 0 with a nonzero altitude change is undefined, not "no rate
    -- needed" -- must read "N/A", not a plain "0".
    gdsGui_dev_testExecute {["id"]="formatRequiredFPM_zeroTime_nonzeroAltitude_isNA",
        ["funcName"]={"_formatRequiredFPM"},
        ["funcParameters"]={1000, 0},
        ["funcExpctOutput"]={"REQ FPM:\nN/A"}}

    gdsGui_dev_testExecute {["id"]="formatRequiredFPM_zeroTime_zeroAltitude_isZero",
        ["funcName"]={"_formatRequiredFPM"},
        ["funcParameters"]={0, 0},
        ["funcExpctOutput"]={"REQ FPM:\n0"}}

    --------------------------------------------------------------------------
    --  timer +1 min / +1 sec (clamp + pre-alarm nav re-arm)
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="timerIncrsMin_clampsAt5959",
        ["funcName"]={"timerIncrsMin_clampsAt5959Test"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={3599, 3599}}

    gdsGui_dev_testExecute {["id"]="timerIncrsMin_rearmsPreAlarmNav",
        ["funcName"]={"timerIncrsMin_rearmsPreAlarmNavTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={false}}

    --------------------------------------------------------------------------
    --  calcWindComponents  (returns {xw, side, ht, label} in devMode)
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="calcWindComponents_direct_headwind",
        ["funcName"]={"calcWindComponents"},
        ["funcParameters"]={360, 20, 360},
        ["funcExpctOutput"]={0, "R", 20, "HW"}}

    gdsGui_dev_testExecute {["id"]="calcWindComponents_right_crosswind",
        ["funcName"]={"calcWindComponents"},
        ["funcParameters"]={90, 20, 360},
        ["funcExpctOutput"]={20, "R", 0, "HW"}}

    gdsGui_dev_testExecute {["id"]="calcWindComponents_direct_tailwind",
        ["funcName"]={"calcWindComponents"},
        ["funcParameters"]={180, 20, 360},
        ["funcExpctOutput"]={0, "L", 20, "TW"}}

    gdsGui_dev_testExecute {["id"]="calcWindComponents_left_crosswind",
        ["funcName"]={"calcWindComponents"},
        ["funcParameters"]={270, 20, 360},
        ["funcExpctOutput"]={20, "L", 0, "HW"}}

    gdsGui_dev_testExecute {["id"]="calcWindComponents_calm_wind",
        ["funcName"]={"calcWindComponents"},
        ["funcParameters"]={360, 0, 360},
        ["funcExpctOutput"]={0, "R", 0, "HW"}}

    gdsGui_dev_testExecute {["id"]="calcWindComponents_45deg_right_from_ahead",
        ["funcName"]={"calcWindComponents"},
        ["funcParameters"]={45, 20, 360},
        ["funcExpctOutput"]={14, "R", 14, "HW"}}

    gdsGui_dev_testExecute {["id"]="calcWindComponents_45deg_left_from_ahead",
        ["funcName"]={"calcWindComponents"},
        ["funcParameters"]={315, 20, 360},
        ["funcExpctOutput"]={14, "L", 14, "HW"}}

    --------------------------------------------------------------------------
    --  roundSelectedAltitude  (scrollbar top=0, bottom=1)
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="roundSelectedAltitude_top_pos_51000ft",
        ["funcName"]={"roundSelectedAltitude"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={51000}}

    gdsGui_dev_testExecute {["id"]="roundSelectedAltitude_bottom_pos_0ft",
        ["funcName"]={"roundSelectedAltitude"},
        ["funcParameters"]={1},
        ["funcExpctOutput"]={0}}

    gdsGui_dev_testExecute {["id"]="roundSelectedAltitude_mid_pos_26000ft",
        ["funcName"]={"roundSelectedAltitude"},
        ["funcParameters"]={0.5},
        ["funcExpctOutput"]={26000}}

    --------------------------------------------------------------------------
    --  roundSelectedTime  (scrollbar top=0 → 25 min, bottom=1 → 0 min)
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="roundSelectedTime_top_pos_25min",
        ["funcName"]={"roundSelectedTime"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={25}}

    gdsGui_dev_testExecute {["id"]="roundSelectedTime_bottom_pos_0min",
        ["funcName"]={"roundSelectedTime"},
        ["funcParameters"]={1},
        ["funcExpctOutput"]={0}}

    gdsGui_dev_testExecute {["id"]="roundSelectedTime_mid_pos_13min",
        ["funcName"]={"roundSelectedTime"},
        ["funcParameters"]={0.5},
        ["funcExpctOutput"]={13}}

    --------------------------------------------------------------------------
    --  roundSelectedDegree  (scrollbar top=0 → 8.0°, bottom=1 → 0°)
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="roundSelectedDegree_top_pos_8deg",
        ["funcName"]={"roundSelectedDegree"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={8.0}}

    gdsGui_dev_testExecute {["id"]="roundSelectedDegree_bottom_pos_0deg",
        ["funcName"]={"roundSelectedDegree"},
        ["funcParameters"]={1},
        ["funcExpctOutput"]={0.0}}

    gdsGui_dev_testExecute {["id"]="roundSelectedDegree_mid_pos_4deg",
        ["funcName"]={"roundSelectedDegree"},
        ["funcParameters"]={0.5},
        ["funcExpctOutput"]={4.0}}

    --------------------------------------------------------------------------
    --  windSpeedChanged  (scrollbar top=0 → 45 kt, bottom=1 → 0 kt)
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="windSpeedChanged_top_pos_45kt",
        ["funcName"]={"windSpeedChanged"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={45}}

    gdsGui_dev_testExecute {["id"]="windSpeedChanged_bottom_pos_0kt",
        ["funcName"]={"windSpeedChanged"},
        ["funcParameters"]={1},
        ["funcExpctOutput"]={0}}

    gdsGui_dev_testExecute {["id"]="windSpeedChanged_mid_pos_23kt",
        ["funcName"]={"windSpeedChanged"},
        ["funcParameters"]={0.5},
        ["funcExpctOutput"]={23}}

    --------------------------------------------------------------------------
    --  windGustChanged  (range relative to selectedWindSpeed; fixed at 0)
    --------------------------------------------------------------------------
    selectedWindSpeed = 0
    gdsGui_dev_testExecute {["id"]="windGustChanged_top_pos_60kt",
        ["funcName"]={"windGustChanged"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={60}}

    selectedWindSpeed = 0
    gdsGui_dev_testExecute {["id"]="windGustChanged_bottom_pos_0kt",
        ["funcName"]={"windGustChanged"},
        ["funcParameters"]={1},
        ["funcExpctOutput"]={0}}

    selectedWindSpeed = 0
    gdsGui_dev_testExecute {["id"]="windGustChanged_mid_pos_30kt",
        ["funcName"]={"windGustChanged"},
        ["funcParameters"]={0.5},
        ["funcExpctOutput"]={30}}

    --------------------------------------------------------------------------
    --  mainKnobChanged  (36 detents: pos=0 → RWY 36, 1/36 → RWY 01)
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="mainKnobChanged_pos0_rwy36",
        ["funcName"]={"mainKnobChanged"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={36}}

    gdsGui_dev_testExecute {["id"]="mainKnobChanged_first_detent_rwy01",
        ["funcName"]={"mainKnobChanged"},
        ["funcParameters"]={1/36},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="mainKnobChanged_mid_rwy18",
        ["funcName"]={"mainKnobChanged"},
        ["funcParameters"]={0.5},
        ["funcExpctOutput"]={18}}

    --------------------------------------------------------------------------
    --  windKnobChanged  (36 detents: pos=0 → 360°, 1/36 → 10°)
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="windKnobChanged_pos0_360deg",
        ["funcName"]={"windKnobChanged"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={360}}

    gdsGui_dev_testExecute {["id"]="windKnobChanged_first_detent_10deg",
        ["funcName"]={"windKnobChanged"},
        ["funcParameters"]={1/36},
        ["funcExpctOutput"]={10}}

    gdsGui_dev_testExecute {["id"]="windKnobChanged_mid_180deg",
        ["funcName"]={"windKnobChanged"},
        ["funcParameters"]={0.5},
        ["funcExpctOutput"]={180}}

    gdsGui_dev_testExecute {["id"]="fontSizeChanged_min",
        ["funcName"]={"fontSizeChanged"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={12}}

    gdsGui_dev_testExecute {["id"]="fontSizeChanged_mid",
        ["funcName"]={"fontSizeChanged"},
        ["funcParameters"]={0.5},
        ["funcExpctOutput"]={14}}

    gdsGui_dev_testExecute {["id"]="fontSizeChanged_max",
        ["funcName"]={"fontSizeChanged"},
        ["funcParameters"]={1},
        ["funcExpctOutput"]={16}}

    --------------------------------------------------------------------------
    --  SYSTEM SCHEMATIC (premium feature)
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="schematic_buildSignature_sortsByControlId",
        ["funcName"]={"gdsGui_schematic_buildSignature"},
        ["funcParameters"]={ {{id="b",detentIndex=1},{id="a",detentIndex=0}} },
        ["funcExpctOutput"]={"a=0,b=1"}}

    gdsGui_dev_testExecute {["id"]="schematic_buildSignature_empty",
        ["funcName"]={"gdsGui_schematic_buildSignature"},
        ["funcParameters"]={ {} },
        ["funcExpctOutput"]={""}}

    gdsGui_dev_testExecute {["id"]="schematic_colorsDiffer_sameColors_noConflict",
        ["funcName"]={"gdsGui_schematic_colorsDiffer"},
        ["funcParameters"]={ {elements={e1={1,0,0,1}}, wires={}}, {elements={e1={1,0,0,1}}, wires={}} },
        ["funcExpctOutput"]={false}}

    gdsGui_dev_testExecute {["id"]="schematic_colorsDiffer_differentColors_detectsConflict",
        ["funcName"]={"gdsGui_schematic_colorsDiffer"},
        ["funcParameters"]={ {elements={e1={1,0,0,1}}, wires={}}, {elements={e1={0,1,0,1}}, wires={}} },
        ["funcExpctOutput"]={true}}

    -- NOTE: funcParameters always carries one harmless dummy value even for
    -- zero-argument functions — gdsGui_dev_testCreate() builds its call string
    -- from #funcParameters and a bare "(,true)" is a Lua syntax error when
    -- that count is 0. Lua ignores the extra argument on the real function.
    gdsGui_dev_testExecute {["id"]="schematic_addWire_cascadeDeleteOnElementRemoval",
        ["funcName"]={"schematicCascadeDeleteTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={0}}

    gdsGui_dev_testExecute {["id"]="schematic_wireColor_independentOfEndpoints",
        ["funcName"]={"schematicResolveColorIndependenceTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematic_prepareSnapshot_shape",
        ["funcName"]={"schematicPrepareSnapshotShapeTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"pass"}}

    gdsGui_dev_testExecute {["id"]="schematic_prepareSnapshot_flagsConflictOnOverwrite",
        ["funcName"]={"schematicPrepareSnapshotConflictTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"pass"}}

    gdsGui_dev_testExecute {["id"]="schematic_snapshot_migratesOnControlAdded",
        ["funcName"]={"schematicSnapshotMigratesOnControlAddedTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"pass"}}

    gdsGui_dev_testExecute {["id"]="schematic_snapshot_migratesOnControlRemoved",
        ["funcName"]={"schematicSnapshotMigratesOnControlRemovedTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"pass"}}

    gdsGui_dev_testExecute {["id"]="schematicModeToggled_switchesLibraryMode",
        ["funcName"]={"schematicModeToggleTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"control"}}

    gdsGui_dev_testExecute {["id"]="schematic_resolveColor_fallsBackToDefaultWhenNoSnapshot",
        ["funcName"]={"schematicResolveColorFallbackTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={0.2}}

    gdsGui_dev_testExecute {["id"]="schematic_resolveColor_usesMatchingSnapshot",
        ["funcName"]={"schematicResolveColorSnapshotMatchTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematic_resolveColor_pendingOverrideWinsOverSnapshot",
        ["funcName"]={"schematicPendingColorOverrideTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={0}}

    --------------------------------------------------------------------------
    --  inference model (model/graph.lua, model/solver.lua) — Phase 1
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="modelSolver_closedGate_powersSink",
        ["funcName"]={"modelSolverClosedGatePowersSinkTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"powered"}}

    gdsGui_dev_testExecute {["id"]="modelSolver_openGate_blocksSink",
        ["funcName"]={"modelSolverOpenGateBlocksSinkTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"unpowered"}}

    gdsGui_dev_testExecute {["id"]="modelGraph_hasAltPath_findsBypassAroundGate",
        ["funcName"]={"modelGraphHasAltPathTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true}}

    gdsGui_dev_testExecute {["id"]="schematicFluid_pipeMovingOnlyWhileFluidRuns",
        ["funcName"]={"schematicFluidMovingTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicPump_portsAreDirectional",
        ["funcName"]={"schematicPumpPortsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicPump_everyPumpHasPorts",
        ["funcName"]={"schematicPumpCatalogPortsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematic_elementPropertiesTitle_everyWindow",
        ["funcName"]={"schematicElementPropertiesTitleTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="modelGraph_diodeDirection_fromTerminals",
        ["funcName"]={"modelGraphDiodeDirectionFromTerminalsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"powered", "unpowered"}}

    gdsGui_dev_testExecute {["id"]="modelSolver_dpst_polesIsolated",
        ["funcName"]={"modelSolverDpstPolesIsolatedTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"powered", "unpowered", "unpowered", "powered", "unpowered"}}

    gdsGui_dev_testExecute {["id"]="modelSolver_offSource_reachedButBlocksPast",
        ["funcName"]={"modelSolverOffSourceReachedButBlocksPastTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"powered", "unpowered"}}

    gdsGui_dev_testExecute {["id"]="modelGraph_diodeDirection_derivedFromRotationNotDrawOrder",
        ["funcName"]={"modelGraphDiodeDirectionFromRotationTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"powered", "unpowered"}}

    gdsGui_dev_testExecute {["id"]="modelGraph_diodeDirection_resolvesPerpendicularBendBySiblingRanking",
        ["funcName"]={"modelGraphDiodeDirectionIgnoresPerpendicularBendTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"powered", "unpowered"}}

    gdsGui_dev_testExecute {["id"]="modelGraph_diodeToDiode_contradictionFallsBackToDrawOrder",
        ["funcName"]={"modelGraphDiodeToDiodeContradictionFallsBackToDrawOrderTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"d1", "d2"}}

    gdsGui_dev_testExecute {["id"]="schematic_diodeCathodeWire_followsIndependentlyPoweredBus",
        ["funcName"]={"schematicDiodeCathodeWireFollowsBusTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"unpowered", true}}

    gdsGui_dev_testExecute {["id"]="schematic_componentType_propagatesWithoutPaintedSnapshot",
        ["funcName"]={"schematicComponentTypePropagationTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    --------------------------------------------------------------------------
    --  inference model (model/learner.lua) — Phase 2
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="modelLearner_inferGate_closedFromBothSidesPowered",
        ["funcName"]={"modelLearnerInferGateClosedTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"closed"}}

    gdsGui_dev_testExecute {["id"]="modelLearner_inferGate_openFromUnpoweredSink",
        ["funcName"]={"modelLearnerInferGateOpenTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"open"}}

    gdsGui_dev_testExecute {["id"]="modelLearner_inferGate_unknownWhenGateUnreached",
        ["funcName"]={"modelLearnerInferGateUnknownWhenUnreachedTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"unknown"}}

    gdsGui_dev_testExecute {["id"]="schematic_deducedGateStates_matchPaintedSnapshots",
        ["funcName"]={"schematicDeducedGateStatesFromSnapshotsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true}}

    --------------------------------------------------------------------------
    --  rule learner (model/learner.lua's findSimplestRule) — Phase 3
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="modelLearner_findSimplestRule_singleCondition",
        ["funcName"]={"modelLearnerFindRuleSingleConditionTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"cond", "closed"}}

    gdsGui_dev_testExecute {["id"]="modelLearner_findSimplestRule_contradictionYieldsNoRule",
        ["funcName"]={"modelLearnerFindRuleContradictionTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"noRule"}}

    gdsGui_dev_testExecute {["id"]="modelLearner_findSimplestRule_fallsThroughToPairCondition",
        ["funcName"]={"modelLearnerFindRulePairConditionTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={2}}

    gdsGui_dev_testExecute {["id"]="schematic_gateRule_learnedFromSnapshots",
        ["funcName"]={"schematicGateRuleLearnedFromSnapshotsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"closed"}}

    --------------------------------------------------------------------------
    --  feedback-loop solving (model/solver.lua's solveWithRules) — Phase 4
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="modelSolver_solveWithRules_convergesOnIndependentCondition",
        ["funcName"]={"modelSolverSolveWithRulesConvergesTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true, "closed"}}

    gdsGui_dev_testExecute {["id"]="modelSolver_solveWithRules_detectsSelfReferentialOscillation",
        ["funcName"]={"modelSolverSolveWithRulesDetectsOscillationTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={false}}

    --------------------------------------------------------------------------
    --  rule text / lock / suggest-next-snapshot — Phase 5 (logic layer only;
    --  no dock tool, menu entry, or badge UI wired up yet)
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="formatRuleText_learnedSingleCondition",
        ["funcName"]={"formatRuleTextLearnedSingleConditionTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"RELAY 1 is closed when BUS A is powered"}}

    gdsGui_dev_testExecute {["id"]="formatRuleText_noRuleYet",
        ["funcName"]={"formatRuleTextNoRuleYetTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"RELAY 1: no rule learned yet"}}

    gdsGui_dev_testExecute {["id"]="schematic_formatRuleText_usesCanvasLabels",
        ["funcName"]={"schematicFormatRuleTextUsesCanvasLabelsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"RELAY 1 is closed when BUS A is powered"}}

    gdsGui_dev_testExecute {["id"]="schematic_relay_signalWireCarriesNoPower",
        ["funcName"]={"schematicRelaySignalWireCarriesNoPowerTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true, 4}}

    gdsGui_dev_testExecute {["id"]="schematic_relay_appliesSetLogic",
        ["funcName"]={"schematicRelayAppliesSetLogicTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"DOWN|CLOSED|28|0", "closed", "open", "open", "open"}}

    gdsGui_dev_testExecute {["id"]="schematic_lockGateRule_locksLearnedLeavesNoRuleAlone",
        ["funcName"]={"schematicLockGateRuleTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"locked", "noRule"}}

    gdsGui_dev_testExecute {["id"]="suggestNextSnapshot_noCapturesYet_baseline",
        ["funcName"]={"suggestNextSnapshotNoCapturesYetTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"a=0,b=0"}}

    gdsGui_dev_testExecute {["id"]="suggestNextSnapshot_oneFlipFromCaptured",
        ["funcName"]={"suggestNextSnapshotOneFlipFromCapturedTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"a=1,b=0", "a"}}

    gdsGui_dev_testExecute {["id"]="suggestNextSnapshot_nilWhenFullyCaptured",
        ["funcName"]={"suggestNextSnapshotNilWhenFullyCapturedTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"nil"}}

    gdsGui_dev_testExecute {["id"]="suggestTargetedSnapshot_picksHighestScoringCandidate",
        ["funcName"]={"suggestTargetedSnapshotPicksHighestScoringCandidateTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"a=0,b=1"}}

    gdsGui_dev_testExecute {["id"]="suggestTargetedSnapshot_nilWhenScoreFnNeverScores",
        ["funcName"]={"suggestTargetedSnapshotNilWhenScoreFnNeverScoresTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"nil"}}

    --------------------------------------------------------------------------
    --  user-configurable ELECTRICAL powered/unpowered colors
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="schematic_getColorPaletteEntry_green",
        ["funcName"]={"schematicGetColorPaletteEntryTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={0, 1, 0, "GREEN"}}

    gdsGui_dev_testExecute {["id"]="schematic_electricalColorOverride_stateForColorTracksCurrentStyle",
        ["funcName"]={"schematicElectricalColorOverride_stateForColorTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true, false}}

    --------------------------------------------------------------------------
    --  systemType -> medium registry (model/media/registry.lua)
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="mediaRegistry_currentMediumFallbackAndRoundTrip",
        ["funcName"]={"mediaRegistryCurrentMediumTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true, true, true}}

    --------------------------------------------------------------------------
    --  voltage-keyed powered colors + voltage tie-break
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="colorForPoweredNode_singleSourceOwnColor",
        ["funcName"]={"colorForPoweredNode_singleSourceOwnColorTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1, 0, 0}}

    gdsGui_dev_testExecute {["id"]="colorForPoweredNode_singleSourceNoVoltageShowsUnpowered",
        ["funcName"]={"colorForPoweredNode_singleSourceNoVoltageShowsUnpoweredTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true}}

    gdsGui_dev_testExecute {["id"]="colorForPoweredNode_hydraulicPressureReachesPoweredColor",
        ["funcName"]={"colorForPoweredNode_hydraulicPressureReachesPoweredColorTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true}}

    gdsGui_dev_testExecute {["id"]="colorForPoweredNode_tieHigherVoltageWins",
        ["funcName"]={"colorForPoweredNode_tieHigherVoltageWinsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1, 1, 0}}

    --------------------------------------------------------------------------
    --  PRESSURIZATION's CONTROLLER RATE -> live shimmer pacing
    --------------------------------------------------------------------------
    gdsGui_dev_testExecute {["id"]="pressurizationControllerRateFPM_readsNumericRateProperty",
        ["funcName"]={"pressurizationControllerRateFPM_readsNumericRatePropertyTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={750}}

    gdsGui_dev_testExecute {["id"]="pressurizationControllerRateFPM_blankOrMissingReturnsNil",
        ["funcName"]={"pressurizationControllerRateFPM_blankOrMissingReturnsNilTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true}}

    gdsGui_dev_testExecute {["id"]="colorForPoweredNode_tieNoVoltageDashes",
        ["funcName"]={"colorForPoweredNode_tieNoVoltageDashesTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={2}}

    gdsGui_dev_testExecute {["id"]="colorForPoweredNode_tieEqualVoltageSameColor",
        ["funcName"]={"colorForPoweredNode_tieEqualVoltageSameColorTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1, 0, 0}}

    gdsGui_dev_testExecute {["id"]="colorForPoweredNode_sameVoltageOwnColors",
        ["funcName"]={"colorForPoweredNode_sameVoltageOwnColorsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"0,1"}}

    gdsGui_dev_testExecute {["id"]="colorForPoweredNode_tieEqualVoltageDifferentColors",
        ["funcName"]={"colorForPoweredNode_tieEqualVoltageDifferentColorsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"2,0,1,true"}}

    gdsGui_dev_testExecute {["id"]="colorForPoweredNode_tieEqualVoltageSharedOwnColor",
        ["funcName"]={"colorForPoweredNode_tieEqualVoltageSharedOwnColorTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"1,false"}}

    gdsGui_dev_testExecute {["id"]="sourceKeepsOwnColor",
        ["funcName"]={"sourceKeepsOwnColorTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"true,false,false,false"}}

    gdsGui_dev_testExecute {["id"]="busLoadText_set",
        ["funcName"]={"busLoadText_setTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"42 amps"}}

    gdsGui_dev_testExecute {["id"]="busLoadText_unset",
        ["funcName"]={"busLoadText_unsetTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"0 amps"}}

    gdsGui_dev_testExecute {["id"]="schematic_voltageTieBreak_integration",
        ["funcName"]={"schematicVoltageTieBreakIntegrationTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1, 1, 0}}

    gdsGui_dev_testExecute {["id"]="schematic_propertiesSavedVoltage_reachesPoweredColor",
        ["funcName"]={"schematicPropertiesSavedVoltageReachesPoweredColorTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1, 0, 0}}

    gdsGui_dev_testExecute {["id"]="schematic_openGate_showsUnpoweredColor",
        ["funcName"]={"schematicOpenGateShowsUnpoweredColorTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true, true, "powered"}}

    gdsGui_dev_testExecute {["id"]="schematic_attributionRule_learnedAndApplied",
        ["funcName"]={"schematicAttributionRuleLearnedAndAppliedTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true, true, true, true}}

    gdsGui_dev_testExecute {["id"]="schematic_tiedVoltage_attributionConfidence",
        ["funcName"]={"schematicTiedVoltageAttributionConfidenceTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true, true, true}}

    gdsGui_dev_testExecute {["id"]="teachableCombosTotal_cap",
        ["funcName"]={"teachableCombosTotalCapTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true, true}}

    gdsGui_dev_testExecute {["id"]="schematic_voltageDominance_generalizesAcrossNodes",
        ["funcName"]={"schematicVoltageDominanceGeneralizesAcrossNodesTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true, true}}

    gdsGui_dev_testExecute {["id"]="unlockSystemTypeForTesting_setsEntitlementFlag",
        ["funcName"]={"unlockSystemTypeForTestingTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true}}

    gdsGui_dev_testExecute {["id"]="entitlements_oxygenFreePaidGatedBackdoorUnlocksOneSystemOnly",
        ["funcName"]={"entitlementsTableTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true, true, true, true}}

    gdsGui_dev_testExecute {["id"]="schematicGallery_lockedTileGatesToPaywall",
        ["funcName"]={"schematicGalleryEntitlementGateTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true, true, true, true}}

    gdsGui_dev_testExecute {["id"]="paywallPreview_resolvesMediumColorAndMotion",
        ["funcName"]={"paywallPreviewResolvesMediumTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true}}

    gdsGui_dev_testExecute {["id"]="schematicGallery_holdThenDragRearrangesAndPersists",
        ["funcName"]={"schematicGalleryRearrangeTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true, true, true, true}}

    gdsGui_dev_testExecute {["id"]="schematicStore_roundTripsLockedSystemType",
        ["funcName"]={"schematicStoreRoundTripsLockedSystemTypeTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={true, true}}

    gdsGui_dev_testExecute {["id"]="schematic_annunciatorEditMenu_deletesViaConfirm",
        ["funcName"]={"schematicAnnunciatorDeleteTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={0}}

    gdsGui_dev_testExecute {["id"]="schematic_annunciatorEditMenu_renames",
        ["funcName"]={"schematicAnnunciatorRenameTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"FIRE WARN"}}

    gdsGui_dev_testExecute {["id"]="schematic_tank_dropsOldUnlinkedQuantity",
        ["funcName"]={"schematicTankDropsOldQuantityTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="modelFluid_drainsOnlyWithOpenGravityPath",
        ["funcName"]={"schematicFluidPathsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="modelFluid_gravityDrainsTankToTankWithRoom",
        ["funcName"]={"schematicFluidGravityTankToTankTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="modelFluid_pumpTransfersIgnoringGravity",
        ["funcName"]={"schematicFluidPumpTransferTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="modelFluid_ejectorScavengesWhenDrivenDrainsByGravity",
        ["funcName"]={"schematicFluidEjectorTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="schematic_tank_ports",
        ["funcName"]={"schematicTankPortsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="schematic_wire_userPath",
        ["funcName"]={"schematicWirePathTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="schematic_tank_movePort",
        ["funcName"]={"schematicTankMovePortTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="schematic_wire_portPick",
        ["funcName"]={"schematicWirePortPickTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="schematic_tank_centerText",
        ["funcName"]={"schematicTankCenterTextTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="schematic_centerText_fitsOutline",
        ["funcName"]={"schematicCenterTextFitTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="modelFluid_tankThenPipeEmptyAtConstantRate",
        ["funcName"]={"schematicFluidEmptiesTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematic_tank_levelAndQuantityRowsLinked",
        ["funcName"]={"schematicTankLevelRowsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="schematic_tank_fillLineFollowsScreen",
        ["funcName"]={"schematicTankLevelLineTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematic_reshape_holdThenTwoTapsEntersMode",
        ["funcName"]={"schematicReshapeGestureTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematic_reshape_cornerDragMovesOneCorner",
        ["funcName"]={"schematicReshapeCornerDragTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematic_reshape_sideDragExtrudesCenterPoint",
        ["funcName"]={"schematicReshapeSideDragTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="schematic_reshape_migratesRowsToPolygon",
        ["funcName"]={"schematicReshapeMigratesRowsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="schematic_reshape_mirrorCreatesFlippedTank",
        ["funcName"]={"schematicReshapeMirrorTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="schematic_reshape_rejectsSelfCrossingShapes",
        ["funcName"]={"schematicReshapeRejectsCrossingTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematic_reshape_wireStopsAtRealBody",
        ["funcName"]={"schematicReshapeWireEdgeTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematic_reshape_tankRotatesToAnyAngle",
        ["funcName"]={"schematicReshapeFreeRotationTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematic_pan_mouseDoesNotCoast",
        ["funcName"]={"schematicMousePanNoCoastTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematic_annunciatorEditMenu_recolors",
        ["funcName"]={"schematicAnnunciatorColorEditTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={0.95}}

    gdsGui_dev_testExecute {["id"]="schematic_annunciatorRename_rejectsDuplicateLabel",
        ["funcName"]={"schematicAnnunciatorRenameRejectsDuplicateTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={"MASTER WARNING"}}

    gdsGui_dev_testExecute {["id"]="schematicStore_loadSafely_corruptPrimaryRestoresBackup",
        ["funcName"]={"schematicLoadSafely_corruptPrimary_restoresFromBackupTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicStore_repair_dedupesElementIds",
        ["funcName"]={"schematicRepair_dedupesElementIdsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="demoAircraft_oneSourceGateSinkPerSystem",
        ["funcName"]={"demoAircraftCircuitsTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicOxygenMask_artAndFlow",
        ["funcName"]={"schematicOxygenMaskTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicFireBottle_emptiesWhenFired",
        ["funcName"]={"schematicFireBottleTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicThermalDisc_blowsOnOverheat",
        ["funcName"]={"schematicThermalDiscTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicFireDetector_sensesFire",
        ["funcName"]={"schematicFireDetectorTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicFireWarningLight_followsLinkedDetectors",
        ["funcName"]={"schematicFireWarningLightTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicModeSwitch_convertsAndShipsInDemo",
        ["funcName"]={"schematicModeSwitchTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicCabinAuto_worksOutflowValve",
        ["funcName"]={"schematicCabinAutoTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicFireTestSwitch_lightsLinkedLights",
        ["funcName"]={"schematicFireTestSwitchTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicElementControlSheet_iosRows",
        ["funcName"]={"schematicElementControlSheetTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicBleedAirSource_artAndPort",
        ["funcName"]={"schematicBleedAirSourceTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicSensingLoop_drawnBetweenPlugsOnly",
        ["funcName"]={"schematicSensingLoopTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicDischargeNozzle_spraysOnlyWhenFed",
        ["funcName"]={"schematicDischargeNozzleTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicReliefValve_opensAndHoldsLine",
        ["funcName"]={"schematicReliefValveTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicPressureRegulator_reducesPressure",
        ["funcName"]={"schematicPressureRegulatorTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicPressureGauge_artAndReading",
        ["funcName"]={"schematicPressureGaugeTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicAirOutlet_ventArtAndFlow",
        ["funcName"]={"schematicAirOutletTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicActuator_artFollowsPressure",
        ["funcName"]={"schematicActuatorTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicRepair_convertsOxygenTank",
        ["funcName"]={"schematicRepair_convertsOxygenTankTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}

    gdsGui_dev_testExecute {["id"]="schematicStore_repair_convertsLegacySystem",
        ["funcName"]={"schematicRepair_convertsLegacySystemTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}
    gdsGui_dev_testExecute {["id"]="schematicStore_compatNotice_gatesOncePerVersion",
        ["funcName"]={"schematicCompatNotice_gatesOncePerVersionTest"},
        ["funcParameters"]={0},
        ["funcExpctOutput"]={1}}


    appSettings = settingsBeforeTests
    for _, name in ipairs(liveSelections) do _G[name] = selectionsBeforeTests[name] end
    _appSettingsSaveSuspended = false
    if appSettings.fontSize then _applyFontSize(appSettings.fontSize) end
end)

-- Build the unit-test table widget now that both "gui" and "app" suites are registered.
gdsGui_dev_createUnitTestObjects()


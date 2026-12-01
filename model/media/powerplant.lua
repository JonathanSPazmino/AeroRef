-- model/media/powerplant.lua
--
-- The POWERPLANT domain's "medium" plug-in -- see model/media/hydraulic.lua's
-- own header comment for why style's keys stay the literal "unpowered"/
-- "powered" words regardless of medium, and model/media/electrical.lua's
-- for the overall shape every medium follows. Registered under the exact
-- "POWERPLANT" systemType string SCHEMATIC_CATALOG/SYSTEM_THUMBNAILS already
-- use in main.lua.
--
-- This system models the engine's own oil circuit (OIL TANK -> OIL PUMP ->
-- OIL FILTER/OIL COOLER -> OIL MANIFOLD -> ENGINE), the same liquid-PIPE
-- shape HYDRAULIC/FUEL already use, plus a handful of deliberately untagged
-- start/ignition controls layered on top (see SCHEMATIC_CATALOG's own
-- POWERPLANT entry) -- those aren't flow nodes, so they never touch this
-- medium's own color/flow/wave tables at all.
local Registry = require("model.media.registry")

local POWERPLANT = {
    name = "POWERPLANT",
    style = {
        unpowered = { 0.55, 0.55, 0.55, 1 },
        powered   = { 0.55, 0.35, 0.10, 1 }, -- flowing oil, dark amber-brown (distinct from FUEL's lighter amber)
    },
    -- See model/media/hydraulic.lua's own comment on magnitudeLabel --
    -- same per-source scalar, "PRESSURE" here (oil pump discharge pressure)
    -- in place of ELECTRICAL's "VOLTAGE".
    magnitudeLabel = "PRESSURE",
    -- See model/media/electrical.lua's own comment on magnitudeUnit.
    magnitudeUnit = "PSI",
    -- Marching-dash flow cue (schematic_gdsGuiLib.lua's _pipes.drawFlowDashes,
    -- fed via gdsGui_schematic_setFlowStyle) -- slower and longer-dashed than
    -- even FUEL's own flow table: engine oil is the most viscous liquid
    -- medium in this app, so it reads as the slowest, thickest-moving one.
    flow = { kind = "dash", speedPxPerSec = 14, dashPx = 9 },
    -- Tank wave-fill cue (schematic_gdsGuiLib.lua's _shapePoly.drawLevel, fed
    -- via gdsGui_schematic_setWaveStyle) for OIL TANK's own reshapable
    -- fill -- same reasoning FUEL's own wave table gives: a lazier, flatter,
    -- single-hump ripple than the WAVE_* defaults HYDRAULIC's RESERVOIR
    -- still uses, just flatter still than FUEL's, matching oil's own
    -- heavier viscosity.
    wave = { speed = 0.18, cycles = 1, amplitude = 0.3 },
}

Registry.register(POWERPLANT.name, POWERPLANT)

return POWERPLANT

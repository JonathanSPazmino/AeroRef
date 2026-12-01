-- model/media/iceRainProtection.lua
--
-- The ICE AND RAIN PROTECTION domain's "medium" plug-in -- see model/media/
-- hydraulic.lua's own header comment for why style's keys stay the literal
-- "unpowered"/"powered" words regardless of medium, and model/media/
-- electrical.lua's for the overall shape every medium follows. Registered
-- under the exact "ICE AND RAIN PROTECTION" systemType string SCHEMATIC_
-- CATALOG/SYSTEM_THUMBNAILS already use in main.lua.
--
-- This system models the wing/engine anti-ice bleed-air ducting (ANTI-ICE
-- VALVE/ENGINE ANTI-ICE VALVE -> DUCT -> MANIFOLD -> ANTI-ICE OUTLET), the
-- same gas-DUCT shape PNEUMATICS/PRESSURIZATION/OXYGEN/FIRE PROTECTION
-- already use, plus a handful of deliberately untagged electric-heat
-- controls layered on top (PITOT HEAT/WINDSHIELD HEAT/ICE DETECTOR/ICE
-- WARNING LIGHT below) -- those are separate electrically-heated elements,
-- not bleed-air flow nodes, so they never touch this medium's own color/
-- flow tables at all (see SCHEMATIC_CATALOG's own entry for the full
-- reasoning).
local Registry = require("model.media.registry")

local ICE_RAIN_PROTECTION = {
    name = "ICE AND RAIN PROTECTION",
    style = {
        unpowered = { 0.55, 0.55, 0.55, 1 },
        powered   = { 0.75, 0.90, 0.98, 1 }, -- anti-ice bleed air, pale icy blue-white
    },
    -- See model/media/hydraulic.lua's own comment on magnitudeLabel --
    -- same per-source scalar, "PRESSURE" here (anti-ice duct bleed
    -- pressure) in place of ELECTRICAL's "VOLTAGE".
    magnitudeLabel = "PRESSURE",
    -- See model/media/electrical.lua's own comment on magnitudeUnit.
    magnitudeUnit = "PSI",
    -- Soft traveling shimmer (schematic_gdsGuiLib.lua's _pipes.drawFlowShimmer,
    -- fed via gdsGui_schematic_setFlowStyle), same compressible-gas kind
    -- PNEUMATICS/PRESSURIZATION/OXYGEN/FIRE PROTECTION all use. A gentle
    -- heat-haze wiggle (wiggleAmp below, same reasoning PNEUMATICS' own
    -- comment gives) since this is the same hot engine/APU bleed air that
    -- system carries, just tapped off for anti-ice instead of cabin/duct
    -- distribution -- own speed/band/alpha sits between PNEUMATICS' own
    -- energetic sweep and PRESSURIZATION's slower trickle.
    flow = { kind = "shimmer", speedPxPerSec = 26, bandPx = 14, alpha = 0.3,
        wiggleAmp = 1.6, wigglePeriodPx = 34, wiggleSpeed = 3.0 },
}

Registry.register(ICE_RAIN_PROTECTION.name, ICE_RAIN_PROTECTION)

return ICE_RAIN_PROTECTION

-- model/media/airConditioning.lua
--
-- The AIR CONDITIONING domain's "medium" plug-in -- see model/media/
-- hydraulic.lua's own header comment for why style's keys stay the literal
-- "unpowered"/"powered" words regardless of medium, and model/media/
-- electrical.lua's for the overall shape every medium follows. Registered
-- under the exact "AIR CONDITIONING" systemType string SCHEMATIC_CATALOG/
-- SYSTEM_THUMBNAILS already use in main.lua.
--
-- This system models the pack/distribution side of cabin conditioning
-- (PACK VALVE -> PACK -> HEAT EXCHANGER -> WATER SEPARATOR -> MIX MANIFOLD
-- -> AIR OUTLET, with TRIM AIR VALVE/RECIRCULATION FAN feeding back into the
-- mix), the same gas-DUCT shape PNEUMATICS/PRESSURIZATION/ICE AND RAIN
-- PROTECTION already use -- it's PNEUMATICS' own bleed air downstream of
-- this, cooled/conditioned before it ever reaches the cabin, hence its own
-- distinct teal/cyan rather than any of those systems' own blues/greens.
-- Plus CABIN TEMP CONTROLLER, deliberately untagged on top (see
-- SCHEMATIC_CATALOG's own entry for the full reasoning).
local Registry = require("model.media.registry")

local AIR_CONDITIONING = {
    name = "AIR CONDITIONING",
    style = {
        unpowered = { 0.55, 0.55, 0.55, 1 },
        powered   = { 0.20, 0.75, 0.80, 1 }, -- conditioned cabin air, teal/cyan
    },
    -- See model/media/hydraulic.lua's own comment on magnitudeLabel --
    -- same per-source scalar, "PRESSURE" here (pack discharge pressure) in
    -- place of ELECTRICAL's "VOLTAGE".
    magnitudeLabel = "PRESSURE",
    -- See model/media/electrical.lua's own comment on magnitudeUnit.
    magnitudeUnit = "PSI",
    -- Soft traveling shimmer (schematic_gdsGuiLib.lua's _pipes.drawFlowShimmer,
    -- fed via gdsGui_schematic_setFlowStyle), same compressible-gas kind
    -- PNEUMATICS/PRESSURIZATION/ICE AND RAIN PROTECTION all use. Stays
    -- smooth (no wiggleAmp -- see PNEUMATICS' own comment on its heat-haze
    -- jitter): by the time air reaches distribution it's already been
    -- cooled/conditioned by PACK/HEAT EXCHANGER, same reasoning
    -- PRESSURIZATION's own cooled, already-settled cabin air never wiggles
    -- either. Speed/band/alpha sit close to PRESSURIZATION's own calm
    -- distribution pace.
    flow = { kind = "shimmer", speedPxPerSec = 22, bandPx = 15, alpha = 0.32 },
}

Registry.register(AIR_CONDITIONING.name, AIR_CONDITIONING)

return AIR_CONDITIONING

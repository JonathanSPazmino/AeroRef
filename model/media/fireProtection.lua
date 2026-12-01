-- model/media/fireProtection.lua
--
-- The FIRE PROTECTION domain's "medium" plug-in -- see model/media/electrical.lua's
-- own header comment for the overall shape every medium follows, and
-- model/media/oxygen.lua's for why style's keys stay the literal
-- "unpowered"/"powered" words regardless of medium. Registered under the
-- exact "FIRE PROTECTION" systemType string SCHEMATIC_CATALOG uses in
-- main.lua.
--
-- A gas DUCT system like PNEUMATICS/PRESSURIZATION/OXYGEN, carrying a
-- pressurized extinguishing agent instead of bleed/cabin/crew air -- its own
-- saturated red (the real-world color code for fire-protection hardware:
-- extinguisher bottles, fire handles, placards) rather than any of those
-- three's blue/pale-cyan/green, so a discharging bottle's own duct reads
-- unmistakably as "fire", not a reskin of another gas system.
local Registry = require("model.media.registry")

local FIRE_PROTECTION = {
    name = "FIRE PROTECTION",
    style = {
        unpowered = { 0.55, 0.55, 0.55, 1 },
        powered   = { 0.85, 0.15, 0.15, 1 }, -- discharging agent, saturated red
    },
    -- See model/media/hydraulic.lua's own comment on magnitudeLabel -- same
    -- per-source scalar, "PRESSURE" here (bottle charge pressure, psi), same
    -- as OXYGEN's own.
    magnitudeLabel = "PRESSURE",
    -- See model/media/electrical.lua's own comment on magnitudeUnit.
    magnitudeUnit = "PSI",
    -- Same "shimmer" kind as model/media/oxygen.lua/pneumatics.lua/
    -- pressurization.lua (a compressible gas, not discrete dashes) -- fast
    -- and bright, a one-shot discharge rather than any of those three's
    -- own continuous flow.
    flow = { kind = "shimmer", speedPxPerSec = 32, bandPx = 12, alpha = 0.4 },
}

Registry.register(FIRE_PROTECTION.name, FIRE_PROTECTION)

return FIRE_PROTECTION

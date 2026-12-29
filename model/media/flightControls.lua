-- model/media/flightControls.lua
--
-- The FLIGHT CONTROLS domain's "medium" plug-in -- see model/media/
-- electrical.lua's own header comment for the overall shape every medium
-- follows. Registered under the exact "FLIGHT CONTROLS" systemType string
-- SCHEMATIC_CATALOG/SYSTEM_THUMBNAILS already use in main.lua.
--
-- Its lines are cables, hydraulic lines or wires (main.lua's _FLIGHT_CONTROL_LINES),
-- which differ only in looks: all carry FORCE.
--
-- No pipeConnectors on this system's own SCHEMATIC_CATALOG entry -- a
-- control column/cable/servo/surface signal chain is a plain WIRE
-- network, the same shape ELECTRICAL itself uses, not a PIPE/DUCT carrying
-- a fluid/gas -- so, like ELECTRICAL, this medium has no flow/wave table at
-- all (those are schematic_gdsGuiLib.lua's _pipes.* dash/shimmer draw
-- passes, PIPE/DUCT-only).
local Registry = require("model.media.registry")

local FLIGHT_CONTROLS = {
    name = "FLIGHT CONTROLS",
    style = {
        unpowered = { 0.55, 0.55, 0.55, 1 },
        powered   = { 0.95, 0.95, 0.95, 1 }, -- engaged/in-command linkage, neutral white
    },
    -- See model/media/hydraulic.lua's own comment on magnitudeLabel --
    -- "FORCE" here (control force, same real quantity whether it comes from
    -- a pilot's own CONTROL COLUMN input or an AUTOPILOT SERVO/TRIM
    -- ACTUATOR's own output) in place of ELECTRICAL's "VOLTAGE".
    magnitudeLabel = "FORCE",
    -- See model/media/electrical.lua's own comment on magnitudeUnit.
    magnitudeUnit = "LB",
}

Registry.register(FLIGHT_CONTROLS.name, FLIGHT_CONTROLS)

return FLIGHT_CONTROLS

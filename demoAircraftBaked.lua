-- Copyright (c) 2025-2026 Gateway Dynamic Software, LLC. All rights reserved.
--[[
    Per-systemType overrides for the shipped DEMO AIRCRAFT's systems (see
    _buildDemoCatalogSystem/_buildDemoAircraft in main.lua). Regenerated
    wholesale by IMPORT DEMO AIRCRAFT (Settings' TESTING (DEV ONLY) panel,
    testingImportDemoAircraftPressed, via _bakeDemoAircraftOverrides) every
    time a demoAircraftExport.lua is imported while running from source
    (skipped entirely on a packaged/fused build) -- never hand-edited
    directly, since the next import overwrites this file completely.

    Empty (no overrides -- every systemType falls back to
    _buildDemoCatalogSystem's generic template) until the first bake. Once
    baked, keyed by systemType; each value is a system table shaped like
    _buildDemoCatalogSystem's own return value, minus id/createdAt/
    modifiedAt -- those are always assigned fresh at seed time, the same
    way the generic template already does, so a baked record can never ship
    with a stale timestamp or an id that drifts from what _findAircraft/
    _findSystem elsewhere in main.lua expect.
]]
demoAircraftBakedOverrides = {}

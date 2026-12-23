-- Copyright (c) 2025-2026 Gateway Dynamic Software, LLC. All rights reserved.
--lib_general.lua
--created by /Jonathan Pazmino
--created on 8/2/2021


	--[[GENERAL FUNCTION LOAD/CALLS]]

	math.randomseed(os.time()) --increased randomness of program


function gdsGui_general_simulateUnsafeArea (perX,perY,perW,perH)

	--parameters use percentage of screen ie. 0.5 of total screen widht

	local safeScreenArea = {}
	local totalWindowWidth = love.graphics.getWidth()
	local totalWindowHeight = love.graphics.getHeight()
		
	safeScreenArea.x = perX * totalWindowWidth
	safeScreenArea.y = perY * totalWindowHeight
	safeScreenArea.w = perW * totalWindowWidth
	safeScreenArea.h = perH * totalWindowHeight
	safeScreenArea.xw = safeScreenArea.x + safeScreenArea.w
	safeScreenArea.yh = safeScreenArea.y + safeScreenArea.h

	return safeScreenArea 

end

function gdsGui_general_convertSafeAreaToDPI (percArea, reqResult, isDevMode)

	--[[
	return a single value that represents the DPI equivalent of the desired percentage of width or height safe area
	
	INPUT:
	percWidth-------------------double----------------0 to 1 desired widht %
	percHeight------------------double----------------0 to 1 desired height %
	reqResult-------------------string---------------"width or height" result type
	isDevMode-------------------boolean---------------"true runs unit test"

	OUTPUT:
	result----------------------doble-----------------DPI widht or height

	]]

	local formatedReqResult = reqResult:upper()

	local windowSafeWidth = globApp.safeScreenArea.w

	local windowSafeHeight = globApp.safeScreenArea.h

	if isDevMode == true then
		windowSafeWidth = 1000
		windowSafeHeight = 1000
	end 

	local result = "error"

	if formatedReqResult == "WIDTH" then

		result = windowSafeWidth * percArea

	elseif formatedReqResult == "HEIGHT" then

		result = windowSafeHeight * percArea

	end

	if isDevMode == true then
		local devOutput = {}
				devOutput[1] = result
		return result
	end

	return result

end



function gdsGui_general_getScaledDimensions(originalWidthRatio, originalHeightRatio, aspectRatio)
    local newDimensions = {}

    local boxWidth = originalWidthRatio * globApp.safeScreenArea.w
    local boxHeight = originalHeightRatio * globApp.safeScreenArea.h

    if boxWidth * aspectRatio <= boxHeight then
        -- Width is the limiting dimension
        newDimensions.width = boxWidth
        newDimensions.height = boxWidth * aspectRatio
    else
        -- Height is the limiting dimension
        newDimensions.height = boxHeight
        newDimensions.width = boxHeight / aspectRatio
    end

    return newDimensions
end


function gdsGui_general_handleResize()
    -- Container-owned widgets use fraction-based sizing resolved by the container.
    -- Their standalone resize() methods reference creation-time values that are
    -- now fractions, not pixels, so skip them here; gdsGui_container_resize handles them.
    for _, obj in ipairs(globApp.objects.buttons) do
        if obj.resize and not obj.ownerContainer then obj:resize() end
    end
    for _, obj in ipairs(globApp.objects.tables) do
        if obj.resize then obj:resize() end
    end
    for _, obj in ipairs(globApp.objects.scrollBars) do
        if obj.resize and not obj.ownerContainer then obj:resize() end
    end
    for _, obj in ipairs(globApp.objects.rotaryKnobs) do
        if obj.resize and not obj.ownerContainer then obj:resize() end
    end
    for _, obj in ipairs(globApp.objects.schematics) do
        if obj.resize then obj:resize() end
    end
    for _, obj in ipairs(globApp.objects.schematicGalleries) do
        if obj.resize then obj:resize() end
    end
    -- Re-layout all pages that have containers so off-screen pages stay correct.
    local seen = {}
    for _, cont in ipairs(globApp.objects.containers) do
        if not seen[cont.page] then
            seen[cont.page] = true
            gdsGui_container_resize(cont.page)
        end
    end
end


function gdsGui_update (dt)

	globApp.lastDt = dt  -- cached so touch handlers avoid redundant love.timer.getDelta() calls

	--RESIZE TRIGGER CODE MUST GO BEFORE EVERYTHING THAT USES SAFESCREEN AREA TABLE
	globApp.resizeDetected = gdsGui_general_resizeDetect ()
	if globApp.resizeDetected == true then

		-- Add these lines to copy the safe area table
		globApp.lastSafeScreenArea = {
			x = globApp.safeScreenArea.x, y = globApp.safeScreenArea.y,
			w = globApp.safeScreenArea.w, h = globApp.safeScreenArea.h,
			xw = globApp.safeScreenArea.xw, yh = globApp.safeScreenArea.yh
		}
		
		globApp.totalWindowWidth = love.graphics.getWidth()
		globApp.totalWindowHeight = love.graphics.getHeight()
		globApp.displayOrientation = gdsGui_general_findScreenOrientation ()
		
		if globApp.isScreenSimulated == false then
			globApp.safeScreenArea = gdsGui_general_getScreenSafeArea ()
		end

		gdsGui_general_handleResize()

	end

	gdsGui_button_update(dt)
	gdsGui_outputTxtBox_update(dt)
	gdsGui_table_physicsUpdate(dt)
	gdsGui_container_physicsUpdate(dt)
	gdsGui_scrollBar_update(dt)

	globApp.txtBoxChangeDetected = gdsGui_inputTxtBox_changeTrigger ()
	if globApp.txtBoxChangeDetected == true then
		globApp.doesAnyTextBoxHaveEndingBlankSpace = gdsGui_inputTxtBox_hasEndingBlank ()
					-- print (globApp.doesAnyTextBoxHaveEndingBlankSpace)
		globApp.areCurrentPageRequiredInputTextBoxesEmpty = gdsGui_inputTxtBox_areRequiredEmpty ()
	end

	--UPDATES DEVELOPER DATA SHOWN ON EDGES OF 
	gdsGui_dev_updateDisplays (dt)

	gdsGui_saveLoad_updateProjectAvailability ()

	gdsGui_schematic_update (dt)
	gdsGui_schematicGallery_update (dt)
	gdsGui_textPrompt_update (dt)
	gdsGui_inputTxtBox_rejectFlashUpdate (dt)

	gdsGui_timeControl_updateTrigger (dt)

	gdsGui_page_loadingUpdate (dt)

end


-- Returns the subset of `list` (one of globApp.objects.buttons/
-- outputTextBox/scrollBars/rotaryKnobs) whose .page == pageName, cached per
-- (cacheTable, pageName) pair and rebuilt only when `list` has grown since
-- that cached subset was built. Every one of those lists is actually
-- populated once at app startup and never added to again afterward, so in
-- practice this scan runs exactly once per page the user ever visits, not
-- once per frame -- but keying the cache off #list (rather than just
-- assuming that staticness) keeps it correct even if a widget is ever
-- created after load, at the cost of one harmless rebuild.
-- cacheTable: a table private to the calling draw function (a module-level
-- local there, e.g. "local _buttonPageCache = {}"), so each widget type
-- keeps its own cache.
function gdsGui_general_widgetsForPage(cacheTable, list, pageName)
	local entry = cacheTable[pageName]
	if entry and entry.sourceLen == #list then
		return entry.items
	end
	local items = {}
	for _, item in ipairs(list) do
		if item.page == pageName then
			table.insert(items, item)
		end
	end
	cacheTable[pageName] = { sourceLen = #list, items = items }
	return items
end

function gdsGui_draw ()

	gdsGui_page_loadingDraw ()
	gdsGui_general_draw ()
	gdsGui_dev_drawAll()

end

function gdsGui_general_draw ()

	-- Only re-search when the page index changes; saves a linear scan every draw call.
	if globApp._cachedPageIndex ~= globApp.currentPageIndex then
		globApp._cachedPageIndex = globApp.currentPageIndex
		for _, pgs in ipairs(pages) do
			if pgs.index == globApp.currentPageIndex then
				globApp._cachedPageName = pgs.name
				break
			end
		end
	end
	local activePageName = globApp._cachedPageName or 0

	gdsGui_container_draw (activePageName)
	gdsGui_outputTxtBox_draw (activePageName)
	gdsGui_table_draw (activePageName)
	gdsGui_scrollBar_draw (activePageName)
	gdsGui_rotaryKnob_draw (activePageName)
	gdsGui_schematic_draw (activePageName)
	gdsGui_schematicGallery_draw (activePageName)
	-- Optional by-name hook (nil by default, costing nothing) -- lets
	-- app-layer code draw chrome that needs to sit ABOVE everything else on
	-- the page but still BEHIND the floating buttons drawn right after it
	-- (e.g. a backing panel mounted under a dock of buttons), without this
	-- library needing to know anything about what that chrome actually is.
	-- Same "resolve a string via _G" convention as every other by-name
	-- callback already in this library.
	if globApp.preButtonDrawHook then
		local fn = _G[globApp.preButtonDrawHook]
		if fn then fn(activePageName) end
	end
	gdsGui_button_draw (activePageName)

end


function gdsGui_general_relativePosition (anchorPoint, x, y, width, height, baseX, baseY, baseWidth, baseHeight)

	--positions sprites and other objects based on indicated anchor Point of the object and fractional position compared to base object
	
	--[[
	INPUT:

		anchorPoint: ------------string--------------LT,LC,LB,CT,CC,CB,RT,RC,RB relative
		x------------------------double--------------x coordinate obj
		y------------------------double--------------y coordinate obj
		width -------------------double--------------obj width
		height ------------------double--------------obj height
		baseX--------------------double--------------x coordinate base object
		baseY--------------------double--------------y coordinate base object
		baseWidth----------------double--------------base object widht
		baseHeight---------------double--------------base object height

	OUTPUT:

		Float number representing pixels of position (NOT PERCENTAGE OF SCREEN)
	]]


	local result = {}

	if string.upper(anchorPoint) == "LT" then

		result[1] = math.floor(baseX + (x * baseWidth))
		result[2] = math.floor(baseY + (y * baseHeight))

	elseif string.upper(anchorPoint) == "LC" then

		result[1] = math.floor(baseX + (x * baseWidth))
		result[2] = math.floor(baseY + (y * baseHeight) - height/2)

	elseif string.upper(anchorPoint) == "LB" then

		result[1] = math.floor(baseX + (x * baseWidth))
		result[2] = math.floor(baseY + (y * baseHeight) - height)

	elseif string.upper(anchorPoint) == "CT" then

		result[1] = math.floor(baseX + (x * baseWidth) - width/2)
		result[2] = math.floor(baseY + (y * baseHeight))

	elseif string.upper(anchorPoint) == "CC" then

		result[1] = math.floor(baseX + ((x * baseWidth) - width/2))
		result[2] = math.floor(baseY + ((y * baseHeight) - height/2))

	elseif string.upper(anchorPoint) == "CB" then

		result[1] = math.floor(baseX + (x * baseWidth) - width/2)
		result[2] = math.floor(baseY + (y * baseHeight) - height)

	elseif string.upper(anchorPoint) == "RT" then

		result[1] = math.floor(baseX + (x * baseWidth) - width)
		result[2] = math.floor(baseY + (y * baseHeight))

	elseif string.upper(anchorPoint) == "RC" then

		result[1] = math.floor(baseX + (x * baseWidth) - width)
		result[2] = math.floor(baseY + (y * baseHeight) - height/2)

	elseif string.upper(anchorPoint) == "RB" then

		result[1] = math.floor(baseX + (x * baseWidth) - width)
		result[2] = math.floor(baseY + (y * baseHeight) - height)

	end

	return result
	
end


function gdsGui_general_smartScaling (scalingMode, minPercentWidth, maxPercentWidth, minPercentHeight, maxPercentHeight, heightToWidthRatio,strgReturValue ) 
	--[[use percentage of total window size]]
	--[[PARAMETERS:
		scalingMode:------------string ------- inverse or normal
		minPercentWidth: -------float ---------percentage of window screen
		maxPercentWidth: -------float---------percentage of window screen
		minPercentHeight: ------float---------percentage of window screen
		maxPercentHeight: ------float---------percentage of window screen
		heightToWidthRatio------float---------height divided by width
		strgReturValue----------string--------"width","height" or "font"]]

		--[[declaring app window dimensions]]
	local currentWindowWidth = globApp.safeScreenArea.w
	local currentWindowHeight = globApp.safeScreenArea.h
	local winMinWidth = globApp.minWindowWidth
	local winMinHeight = globApp.minWindowHeight
	local winMaxWidth = globApp.maxWindowWidth
	local winMaxHeight = globApp.maxWindowHeight
	local winWidthSpan = winMaxWidth - winMinWidth --[[window width span]]
	local winHeightSpan = winMaxHeight - winMinHeight --[[window height span]]
	
	local newDimensions = {} --[[initialize result dimensions tables]]

	--[[Assign obj Min and Max pixel values based on percentage times min and max window values from above:]]
	if scalingMode == "inverse" then

			--[[devclaring object dimensions]]
		local objMinWidth = winMinWidth * maxPercentWidth
		local objMaxWidth = winMaxWidth * minPercentWidth
		local objMinHeight =  maxPercentHeight * winMinHeight
		local objMaxHeight =  minPercentHeight * winMaxHeight
		local objWidthSpan = objMaxWidth - objMinWidth
		local objHeightSpan = objMaxHeight - objMinHeight


		--[[determine object size as function of window size and mode (landscape,
		portrait)]]
		if currentWindowWidth < currentWindowHeight then --[[width is controlling if portrait]]
			
			newDimensions.newWidth = (currentWindowWidth - winMinWidth) / winWidthSpan
			
			newDimensions.newWidth = objMinWidth + (newDimensions.newWidth * objWidthSpan)

			newDimensions.newHeight = newDimensions.newWidth * heightToWidthRatio

		elseif currentWindowWidth >= currentWindowHeight then --[[height is controlling if landscape]]
			
			--[[determine the relationship between current window height to the total span of the window, result is percentage of total span]]
			newDimensions.newHeight = (currentWindowHeight - winMinHeight) / winHeightSpan

			--[[find new object heigth by multiplying previews value by object height span and adding the min objt height]]
			newDimensions.newHeight = objMinHeight + (newDimensions.newHeight * objHeightSpan)

			--[[new width = percentage new height from above times 1 divided the heightToWidthRatio parameter. fyi= we convert to widthToHeightRatio by dividing by one]]
			newDimensions.newWidth = newDimensions.newHeight * (1  / heightToWidthRatio )

		end

		if string.lower(strgReturValue) == "width" then

			return newDimensions.newWidth

		elseif string.lower(strgReturValue) == "height" then

			return newDimensions.newHeight

		end

	end

	if scalingMode == "normal" then

		--[[assing minimum and maximum values (PIXELS) to object variables
		based on parameters and window dimensions--see above]]
		
		--[[object width]]
		objMinWidth = winMinWidth * minPercentWidth
		objMaxWidth = winMaxWidth * maxPercentWidth

		--[[object height]]
		objMinHeight =  maxPercentHeight * winMaxHeight
		objMaxHeight =  minPercentHeight * winMinHeight

		--[[object widht and height span]]
		objWidthSpan = objMaxWidth - objMinWidth
		objHeightSpan = objMaxHeight - objMinHeight


		--[[determine object size as function of window size and mode (landscape,
		portrait)]]
		if currentWindowWidth < currentWindowHeight then --[[width is controlling if portrait]]
			
			newDimensions.newWidth = (currentWindowWidth - winMinWidth) / winWidthSpan
			--[[newWidth equals current window size minus minimum windowsize divided by the span]]

			newDimensions.newWidth = objMinWidth + (newDimensions.newWidth * objWidthSpan)

			newDimensions.newHeight = newDimensions.newWidth * heightToWidthRatio

		elseif currentWindowWidth >= currentWindowHeight then --[[height is controlling if landscape]]
			

			newDimensions.newHeight = (currentWindowHeight - winMinHeight) / winHeightSpan

			newDimensions.newHeight = objMinHeight + (newDimensions.newHeight * objHeightSpan)

			newDimensions.newWidth = newDimensions.newHeight * (1  / heightToWidthRatio )

		end

		if string.lower(strgReturValue) == "width" then

			return newDimensions.newWidth

		elseif string.lower(strgReturValue) == "height" then

			return newDimensions.newHeight

		end

	end

end


function gdsGui_general_resizeDetect ()
	--[[returns boolean true when it detects a change on window dimensions]]

	local resizeDetected = false

	local lastSaveWidth = globApp.totalWindowWidth
	globApp.lastWindowWidth = lastSaveWidth
	local lastSavedHeight = globApp.totalWindowHeight
	globApp.lastWindowHeight = lastSavedHeight

	local currentWidth, currentHeight = love.graphics.getDimensions()

	if lastSaveWidth ~= currentWidth or lastSavedHeight ~= currentHeight then

		resizeDetected = true
		print ("dev= resize detected!")

	end

	return resizeDetected

end



-- A UI font at the given size: light hinting (glyph shapes closer to iOS's,
-- less squeezed onto the pixel grid) and linear filtering, so text drawn at a
-- scale stays smooth instead of blocky under the library's "nearest" default.
-- Uses the TrueType file at globApp.uiFontPath when the app sets one (e.g. a
-- bundled Inter); LÖVE's built-in font otherwise.
function gdsGui_general_newFont (size)
	local font
	if globApp and globApp.uiFontPath and love.filesystem.getInfo(globApp.uiFontPath) then
		font = love.graphics.newFont(globApp.uiFontPath, size, "light")
	else
		font = love.graphics.newFont(size, "light")
	end
	font:setFilter("linear", "linear")
	return font
end

-- Loads path as a smoothly-filtered image: linear magnification plus
-- mipmapped minification, same guarded pattern
-- schematic_gdsGuiLib.lua's own gdsGui_schematic_internal_loadSmoothImage
-- already uses for element sprites and gallery thumbnails (that function
-- now just delegates here). Exists because loader_gdsGuiLib.lua's own
-- love.graphics.setDefaultFilter("nearest", "nearest") is deliberate, not
-- an oversight -- commit "Fix blurry text on PC: nearest-neighbour filter
-- and integer pixel positions" set it specifically to kill a real bilinear-
-- text-blur bug, so it stays the global default. This is the opt-IN
-- per-image override every other sprite loader (buttons, rotary knobs,
-- scrollbars, text box theme sprites, ...) should call instead of a bare
-- love.graphics.newImage when the sprite is drawn scaled (almost always --
-- this app's source art runs 200-1080px, drawn far smaller), the same way
-- gdsGui_general_newFont above is the one opt-in override for text. Falls
-- back to a plain image, still linearly filtered, where mipmaps aren't
-- supported.
-- Stencil helpers that work on both LÖVE 12 (the iOS build, primary target)
-- and LÖVE 11.x (the Windows desktop install used for development). 12 has
-- love.graphics.setStencilState and no love.graphics.stencil; 11 is the
-- reverse. On 12 these make exactly the calls the code made before.
--   gdsGui_general_stencilWrite(drawFn, value): write drawFn's shape into the
--     stencil buffer (color masked off), keeping existing stencil values.
--   gdsGui_general_stencilTest(compare, value): only draw where
--     (stencil compare value) holds, e.g. ("gequal", 1).
--   gdsGui_general_stencilClear(): turn the stencil test back off.
local _hasStencilState = love.graphics.setStencilState ~= nil

function gdsGui_general_stencilWrite (drawFn, value)
	if _hasStencilState then
		love.graphics.setStencilState("replace", "always", value)
		love.graphics.setColorMask(false, false, false, false)
		drawFn()
		love.graphics.setColorMask(true, true, true, true)
		love.graphics.setStencilState()
	else
		-- keepvalues = true: 11's stencil() otherwise clears the buffer
		-- first, unlike 12's state-based writes, which accumulate.
		love.graphics.stencil(drawFn, "replace", value, true)
	end
end

function gdsGui_general_stencilTest (compare, value)
	if _hasStencilState then
		love.graphics.setStencilState("keep", compare, value)
	else
		love.graphics.setStencilTest(compare, value)
	end
end

function gdsGui_general_stencilClear ()
	if _hasStencilState then
		love.graphics.setStencilState()
	else
		love.graphics.setStencilTest()
	end
end

function gdsGui_general_loadSmoothImage (path)
	local ok, img = pcall(love.graphics.newImage, path, { mipmaps = true })
	if not ok then img = love.graphics.newImage(path) end
	img:setFilter("linear", "linear")
	if ok then pcall(img.setMipmapFilter, img, "linear") end
	return img
end

-- Follow-up audit, after the filtering fix above shipped: checked every
-- button sprite's actual SOURCE resolution against its actual on-screen
-- draw size (width/height * love.graphics.getDPIScale(), worst case 3x on
-- an iPhone) across every distinct size tier main.lua's button_create
-- calls use -- 33/28pt buttons (min/sec +/-, mode/pause/reset,
-- export/import) on 100x100px art, 50pt nav/tool icons (bottom nav,
-- schematic dock buttons, menu/snapshot/fullscreen) on 400x400px art,
-- 120/96pt paywall/T&C buttons on 400x200px art. Every tier's source
-- resolution comfortably covers (or, at 33pt, almost exactly matches) its
-- own worst-case draw size, and none of these width/height values scale
-- with window size (they're fixed-point constants, not
-- globApp.safeScreenArea fractions), so this holds even at the app's own
-- maximum 1920px resizable window. No sprite is actually undersized for
-- where it's drawn -- NO CHANGE NEEDED beyond the filtering fix itself;
-- going further would mean re-exporting the art at higher native fidelity
-- (a design task, not a rendering one), not a resolution bump.

-- The width of one device pixel in drawing units: a true hairline on a
-- Retina screen (1/3 on most iPhones), 1 on a plain desktop display.
function gdsGui_general_hairline ()
	return 1 / love.graphics.getDPIScale()
end

-- v moved to the center of the device pixel it falls in, so a hairline drawn
-- there covers exactly one pixel row/column instead of blurring across two.
function gdsGui_general_pixelCenter (v)
	local dpi = love.graphics.getDPIScale()
	return (math.floor(v * dpi) + 0.5) / dpi
end

--------------------------------------------------------------------------------
-- ROUNDED-RECT / SHADOW SDF SHADER
--
-- conf.lua turns window MSAA off (see its own comment on a documented LÖVE
-- 12 Metal-backend crash when an offscreen canvas mixes with it), so every
-- plain love.graphics.rectangle(..., radius, radius)/circle(...) call draws
-- with a hard, aliased edge. This is an MSAA-independent alternative: a
-- signed-distance-field shader giving a rounded rect (or, with radius ==
-- half its own size, a circle) a smooth analytic edge -- and, with a wider
-- falloff instead of a hard one, the same shader doubles as a soft drop
-- shadow. No canvases, no render-target changes, nothing in the family of
-- the MSAA crash above -- just an ordinary shader on an ordinary immediate
-- draw. Lazily built and pcall-guarded like every other shader in this app;
-- gdsGui_general_drawRoundedRect falls back to a plain aliased rectangle if
-- the shader ever fails to compile on some backend, and
-- gdsGui_general_drawShadow simply skips the shadow (nothing worth faking
-- with a hard edge).
--------------------------------------------------------------------------------

local _sdf = { failed = false, shader = nil }

-- A 0..1 unit quad WITH explicit texture coordinates, drawn scaled to
-- (x, y, w, h). The SDF shaders below derive each fragment's position from
-- tc; LÖVE 12 gives love.graphics.rectangle 0..1 texcoords, but LÖVE 11
-- (the Windows desktop build) gives untextured primitives none (tc == 0
-- everywhere), which put every pixel outside the shape and drew nothing.
-- A mesh carries its own UVs identically on both versions.
local _unitQuad = nil
local function _drawUnitQuad(x, y, w, h)
	if not _unitQuad then
		_unitQuad = love.graphics.newMesh({
			{0, 0, 0, 0, 1, 1, 1, 1},
			{1, 0, 1, 0, 1, 1, 1, 1},
			{1, 1, 1, 1, 1, 1, 1, 1},
			{0, 1, 0, 1, 1, 1, 1, 1},
		}, "fan", "static")
	end
	love.graphics.draw(_unitQuad, x, y, 0, w, h)
end

function _sdf.ensureShader()
	if _sdf.failed then return false end
	if _sdf.shader then return true end
	local ok, shader = pcall(love.graphics.newShader, [[
		uniform vec2 pixelSize; // full size of the drawn quad, in pixels
		uniform vec2 halfSize;  // half the SHAPE's own size (unpadded), in pixels
		uniform float radius;   // corner radius, in pixels ( == min(halfSize) for a circle )
		uniform float softness; // 0 (or near it) = crisp edge; larger = a soft shadow falloff
		vec4 effect(vec4 color, Image tex, vec2 tc, vec2 sc) {
			vec2 p = (tc - 0.5) * pixelSize;
			vec2 q = abs(p) - halfSize + radius;
			float dist = min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - radius;
			float edge = max(softness, 0.75);
			float alpha = 1.0 - smoothstep(-edge, edge, dist);
			return vec4(color.rgb, color.a * alpha);
		}
	]])
	if not ok then _sdf.failed = true; return false end
	_sdf.shader = shader
	return true
end

-- Crisp, MSAA-independent rounded rect (radius in px; clamped to a circle
-- once it reaches half the shorter side). Falls back to an ordinary
-- love.graphics.rectangle("fill", ...) on any shader failure.
function gdsGui_general_drawRoundedRect(x, y, w, h, radius)
	radius = math.min(radius, math.min(w, h) / 2)
	if not _sdf.ensureShader() then
		love.graphics.rectangle("fill", x, y, w, h, radius, radius)
		return
	end
	local prevShader = love.graphics.getShader()
	_sdf.shader:send("pixelSize", {w, h})
	_sdf.shader:send("halfSize", {w / 2, h / 2})
	_sdf.shader:send("radius", radius)
	_sdf.shader:send("softness", 0)
	love.graphics.setShader(_sdf.shader)
	_drawUnitQuad(x, y, w, h)
	love.graphics.setShader(prevShader)
end

-- A circle of the given pixel radius, same crisp/MSAA-independent edge.
function gdsGui_general_drawCircle(cx, cy, r)
	gdsGui_general_drawRoundedRect(cx - r, cy - r, r * 2, r * 2, r)
end

-- A soft drop shadow for a rounded rect (or circle) of size w,h/radius that
-- would otherwise sit at x,y -- offset by ox,oy and padded by `blur` px of
-- soft falloff. alpha is the shadow's own peak opacity (typically
-- 0.2-0.4); the caller's own current color is restored afterward. A no-op
-- if the shader failed to compile (no cheap fallback worth a hard-edged
-- "shadow").
function gdsGui_general_drawShadow(x, y, w, h, radius, ox, oy, blur, alpha)
	if not _sdf.ensureShader() then return end
	radius = math.min(radius, math.min(w, h) / 2)
	local pad = blur
	local prevShader = love.graphics.getShader()
	local pr, pg, pb, pa = love.graphics.getColor()
	_sdf.shader:send("pixelSize", {w + pad * 2, h + pad * 2})
	_sdf.shader:send("halfSize", {w / 2, h / 2})
	_sdf.shader:send("radius", radius)
	_sdf.shader:send("softness", blur)
	love.graphics.setShader(_sdf.shader)
	love.graphics.setColor(0, 0, 0, alpha)
	_drawUnitQuad(x + ox - pad, y + oy - pad, w + pad * 2, h + pad * 2)
	love.graphics.setShader(prevShader)
	love.graphics.setColor(pr, pg, pb, pa)
end

-- Shared by every scrollbar-family widget (outputTxtBox/container/scrollBar)
-- that needs to tell a touch-first platform from a mouse-first one -- e.g. to
-- pad a thumb's hit-box toward Apple HIG's 44pt minimum, or to fade a scroll
-- indicator at rest (a UIScrollView convention; a mouse-driven scrollbar has
-- no such expectation). Was duplicated inline as `OperatingSystem == "iOS" or
-- == "Android"` in each of those files; factored out here once they all
-- needed the exact same check for the same reason.
function gdsGui_general_isTouchPlatform()
	return globApp.OperatingSystem == "iOS" or globApp.OperatingSystem == "Android"
end

--------------------------------------------------------------------------------
-- ROUNDED-RECT GRADIENT SDF SHADER
--
-- Same crisp analytic-edge rounded rect as _sdf above, but filled with a
-- vertical three-stop gradient (top -> a highlight band -> bottom) instead
-- of a single flat color -- a cheap way to read as a brushed-metal panel
-- (a bright sheen catching an overhead light, darker toward both edges)
-- without a texture asset. A separate shader/module from _sdf rather than
-- extending it, so the far more common plain-color path stays untouched.
--------------------------------------------------------------------------------

local _sdfGrad = { failed = false, shader = nil }

function _sdfGrad.ensureShader()
	if _sdfGrad.failed then return false end
	if _sdfGrad.shader then return true end
	local ok, shader = pcall(love.graphics.newShader, [[
		uniform vec2 pixelSize;     // full size of the drawn quad, in pixels
		uniform vec2 halfSize;      // half the SHAPE's own size (unpadded), in pixels
		uniform float radius;       // corner radius, in pixels
		uniform vec4 topColor;
		uniform vec4 highlightColor;
		uniform vec4 bottomColor;
		uniform float highlightPos; // 0..1 fraction down from the top where the sheen peaks
		vec4 effect(vec4 color, Image tex, vec2 tc, vec2 sc) {
			vec2 p = (tc - 0.5) * pixelSize;
			vec2 q = abs(p) - halfSize + radius;
			float dist = min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - radius;
			float edge = 0.75;
			float alpha = 1.0 - smoothstep(-edge, edge, dist);
			float t = clamp((p.y + halfSize.y) / (2.0 * halfSize.y), 0.0, 1.0);
			vec4 fillColor = t < highlightPos
				? mix(topColor, highlightColor, t / max(highlightPos, 0.0001))
				: mix(highlightColor, bottomColor, (t - highlightPos) / max(1.0 - highlightPos, 0.0001));
			return vec4(fillColor.rgb, fillColor.a * alpha) * color.a;
		}
	]])
	if not ok then _sdfGrad.failed = true; return false end
	_sdfGrad.shader = shader
	return true
end

-- Crisp, MSAA-independent rounded rect filled with a vertical top/highlight/
-- bottom gradient (each a {r,g,b[,a]} table; a defaults to 1) -- see the
-- module comment above. highlightPos (default 0.3) is how far down the
-- sheen band sits, 0 (top edge) to 1 (bottom edge). Falls back to a plain
-- flat-colored rounded rect (via gdsGui_general_drawRoundedRect, using the
-- highlight color) if the shader ever fails to compile on some backend.
function gdsGui_general_drawRoundedRectGradient(x, y, w, h, radius, topColor, highlightColor, bottomColor, highlightPos)
	if not _sdfGrad.ensureShader() then
		local pr, pg, pb, pa = love.graphics.getColor()
		love.graphics.setColor(highlightColor[1], highlightColor[2], highlightColor[3], highlightColor[4] or 1)
		gdsGui_general_drawRoundedRect(x, y, w, h, radius)
		love.graphics.setColor(pr, pg, pb, pa)
		return
	end
	radius = math.min(radius, math.min(w, h) / 2)
	local prevShader = love.graphics.getShader()
	_sdfGrad.shader:send("pixelSize", {w, h})
	_sdfGrad.shader:send("halfSize", {w / 2, h / 2})
	_sdfGrad.shader:send("radius", radius)
	_sdfGrad.shader:send("topColor", {topColor[1], topColor[2], topColor[3], topColor[4] or 1})
	_sdfGrad.shader:send("highlightColor", {highlightColor[1], highlightColor[2], highlightColor[3], highlightColor[4] or 1})
	_sdfGrad.shader:send("bottomColor", {bottomColor[1], bottomColor[2], bottomColor[3], bottomColor[4] or 1})
	_sdfGrad.shader:send("highlightPos", highlightPos or 0.3)
	love.graphics.setShader(_sdfGrad.shader)
	_drawUnitQuad(x, y, w, h)
	love.graphics.setShader(prevShader)
end

function gdsGui_general_smartFontScaling (minFontPercentSize, maxFontPercentSize)

	--[[window dimensions]]

	local currentWindowWidth = globApp.safeScreenArea.w
	local currentWindowHeight = globApp.safeScreenArea.h

	local winMinWidth = globApp.minWindowWidth
	local winMinHeight = globApp.minWindowHeight

	local winMaxWidth = globApp.maxWindowWidth
	local winMaxHeight = globApp.maxWindowHeight
	-- love.window.fromPixels(love.window.getDesktopDimensions( 1 ))

	local winWidthSpan = winMaxWidth - winMinWidth --[[window width span]]
	local winHeightSpan = winMaxHeight - winMinHeight --[[window height span]]
	
	--[[font dimensions:]]

	local newFontSize = 0  --[[initialize new font size -- return variable]]

	--[[determine font size as function of window size and mode (landscape,
		portrait)]]
	if currentWindowWidth <= currentWindowHeight then --[[smallest of window widht or height is controlling]]

		local fontMinSize =  maxFontPercentSize * winMinWidth
		local fontMaxSize =  minFontPercentSize * winMaxWidth
		local fontSizeSpan = fontMaxSize - fontMinSize
			
		newFontSize = (currentWindowWidth - winMinWidth) / winWidthSpan
		
		newFontSize = fontMinSize + (newFontSize * fontSizeSpan)

	elseif currentWindowWidth > currentWindowHeight then --[[height is controlling if landscape]]
		
		local fontMinSize =  maxFontPercentSize * winMinHeight
		local fontMaxSize =  minFontPercentSize * winMaxHeight
		local fontSizeSpan = fontMaxSize - fontMinSize

		newFontSize = (currentWindowHeight - winMinHeight) / winHeightSpan

		newFontSize = fontMinSize + (newFontSize * fontSizeSpan)

	end

	return newFontSize --[[returns value as pixels]]

end 


function gdsGui_general_smartRelocation (position_1, perOfScreen_1, position_2, perOfScreen_2, position_3, perOfScreen_3, position_4, perOfScreen_4, returnValue)
	--[[relocates objects to specified locations based on diferent screens sizes and aspect ratios, use height to width ratio ONLY]]

	--[[PARAMETERS:

		position_1 --------------------double--------------------relative percent of screen
		perOfScreen_1------------------double--------------------percentage of total span
		position_2 --------------------double--------------------relative percent of screen
		perOfScreen_2------------------double--------------------percentage of total span
		position_3 --------------------double--------------------relative percent of screen
		perOfScreen_3------------------double--------------------percentage of total span
		position_4 --------------------double--------------------relative percent of screen
		perOfScreen_4------------------double--------------------percentage of total span
		returnValue -------------------string--------------------x or y
	
	]]

	local countConstraints = 0 --[[determines how many contraints were received as parameter]]

	--[[window dimensions]]

	local winMaxWidth = globApp.maxWindowWidth
	local winMaxHeight = globApp.maxWindowHeight

	-- local winMaxWidth = globApp.safeScreenArea.w
	-- local winMaxHeight = globApp.safeScreenArea.h

	-- winMaxHeight = love.window.getDesktopDimensions( 1 ) --removed on 12/16/2021
	
	if returnValue == "x" then

		winMinWidth = globApp.minWindowWidth
		
		winWidthSpan = winMaxWidth - winMinWidth --[[window width span]]
		
		currentPercWinSize = (globApp.safeScreenArea.w - winMinWidth) / winWidthSpan

	elseif returnValue == "y" then

		winMinHeight = globApp.minWindowHeight

		winHeightSpan = winMaxHeight - winMinHeight --[[window height span]]

		currentPercWinSize = (globApp.safeScreenArea.h - winMinHeight) / winHeightSpan

	end

	--[[Creating a sorted table]]
	local positions = {}

	if position_1 ~= nil then

		local siglePositions = {}
			siglePositions.objPosition = position_1
			siglePositions.windPercSize = perOfScreen_1

		table.insert(positions, siglePositions)

	end

	if position_2 ~= nil then
		
		local siglePositions = {}
			siglePositions.objPosition = position_2
			siglePositions.windPercSize = perOfScreen_2

		table.insert(positions, siglePositions)

	end

	if position_3 ~= nil then
		
		local siglePositions = {}
			siglePositions.objPosition = position_3
			siglePositions.windPercSize = perOfScreen_3

		table.insert(positions, siglePositions)

	end

	if position_4 ~= nil then

		local siglePositions = {}
			siglePositions.objPosition = position_4
			siglePositions.windPercSize = perOfScreen_4

		table.insert(positions, siglePositions)

	end

	local sortedValuesTable = {}
			sortedValuesTable.windowPerSizes = {}
			sortedValuesTable.objPerLocation = {}


	for i,p in ipairs (positions) do

		winPerCValue = p.windPercSize

		sortedValuesTable.windowPerSizes[i]= winPerCValue --[[inserts unsorted windowPerSize values into sorting table]]

	end

	table.sort(sortedValuesTable.windowPerSizes) --[[sorts the values of the positions table]]
		
	for i,tbl1column1val in ipairs (sortedValuesTable.windowPerSizes) do--[[inserts values of corresponding unsorted table into second table created on parallel to sorted first collumn tables]]
		
		for j, tbl2val in ipairs (positions) do

			winPerCValue = tbl2val.windPercSize

			objPositionVal =  tbl2val.objPosition

			if tbl1column1val == winPerCValue then

				sortedValuesTable.objPerLocation[i] = objPositionVal

			end

		end

		countConstraints = countConstraints + 1
	
	end

	local currentHeightToWidthRatio = globApp.safeScreenArea.h / globApp.safeScreenArea.w--define the current width to height ratio of the screen

	local minScreenSizeCons = sortedValuesTable.windowPerSizes[1] --define minimum constraint value

	local maxScreenSizeCons = sortedValuesTable.windowPerSizes[#sortedValuesTable.windowPerSizes] --define the maximum contraint value

	local middlePoints = {}

	for i = 1,(#sortedValuesTable.windowPerSizes - 1), 1 do

		middlePoints[i] = sortedValuesTable.windowPerSizes[i] + ((sortedValuesTable.windowPerSizes[i + 1 ] - sortedValuesTable.windowPerSizes[i]) / 2)
	
	end

	if countConstraints == 2 then

		if currentPercWinSize <= middlePoints[1] then

			return sortedValuesTable.objPerLocation[1]

		elseif currentPercWinSize > middlePoints[1] then

			return sortedValuesTable.objPerLocation[2]

		end

	elseif countConstraints == 3 then

		if currentPercWinSize <= middlePoints[1] then

			return sortedValuesTable.objPerLocation[1]

		elseif currentPercWinSize > middlePoints[1] and currentPercWinSize < middlePoints[2] then

			return sortedValuesTable.objPerLocation[2]

		elseif currentPercWinSize >= middlePoints[2] then

			return sortedValuesTable.objPerLocation[3]

		end

	elseif countConstraints == 4 then

		if currentPercWinSize <= middlePoints[1] then

			return sortedValuesTable.objPerLocation[1]

		elseif currentPercWinSize > middlePoints[1] and currentPercWinSize <= middlePoints[2] then

			return sortedValuesTable.objPerLocation[2]

		elseif currentPercWinSize > middlePoints[2] and currentPercWinSize < middlePoints[3] then

			return sortedValuesTable.objPerLocation[3]


		elseif currentPercWinSize >= middlePoints[3] then

			return sortedValuesTable.objPerLocation[4]

		end

	end

end


function gdsGui_general_findScreenOrientation (myWidht, myHeight, devMode)

	local currentWidht = globApp.safeScreenArea.w
	local currentHeight = globApp.safeScreenArea.h
	local result = "no orientation"

	if devMode ==  true then	
		currentWidht = myWidht
		currentHeight = myHeight
	end

	local widthToHeightRatio = currentWidht / currentHeight


	if widthToHeightRatio > 1 then
		result = "landscape"
	elseif widthToHeightRatio == 1 then
		result = "square"
	elseif widthToHeightRatio < 1 then
		result = "portrait"
	end

	return result

end


function gdsGui_general_determineSafeArea (strgOrientation, strgOS, myWidht, myHeight, isDevMode)

	local safeScreenArea = {}

	local totalWidth = globApp.totalWindowWidth
	local totalHeight = globApp.totalWindowHeight
	local OS = globApp.OperatingSystem
	local screenOrientation = globApp.displayOrientation

	if isDevMode == true then
		totalWidth = myWidht
		totalHeight = myHeight
		OS = strgOS
		screenOrientation = strgOrientation

	end


	if OS ==  "Android" or  OS == "iOS" then

		if screenOrientation == "portrait" then

			safeScreenArea[1] = 0
			safeScreenArea[2] = totalHeight * 0.06
			safeScreenArea[3] = totalWidth
			safeScreenArea[4] = totalHeight * .88


		elseif screenOrientation == "landscape"  then

			safeScreenArea[1] = totalWidth * 0.06
			safeScreenArea[2] = 0
			safeScreenArea[3] = totalWidth * .88
			safeScreenArea[4] = totalHeight * .94 

		elseif screenOrientation == "square"  then

			safeScreenArea[1] = totalWidth * 0.8
			safeScreenArea[2] = totalHeight * 0.8 
			safeScreenArea[3] = totalWidth * 0.84
			safeScreenArea[4] = totalHeight * 0.84 

		end

	else 

		safeScreenArea[1] = 0
		safeScreenArea[2] = 0
		safeScreenArea[3] = totalWidth
		safeScreenArea[4] = totalHeight

	end

	safeScreenArea[5] = safeScreenArea[1] + safeScreenArea[3]
	safeScreenArea[6] = safeScreenArea[2] + safeScreenArea[4]

	return safeScreenArea 


end


function gdsGui_general_getScreenSafeArea ()

	local safeScreenArea = {}
	local x, y, w, h = love.window.getSafeArea( )
		
	safeScreenArea.x = x
	safeScreenArea.y = y
	safeScreenArea.w = w
	safeScreenArea.h = h
	safeScreenArea.xw = safeScreenArea.x + safeScreenArea.w
	safeScreenArea.yh = safeScreenArea.y + safeScreenArea.h

	return safeScreenArea 

end



------------------------------------------------------------------------------
				--TOUCHES AND CLICKS
------------------------------------------------------------------------------

function love.touchpressed( id, x, y, dx, dy, pressure )

	gdsGui_general_touchpressed (id, x, y, dx, dy, pressure)

end


function love.touchmoved( id, x, y, dx, dy, pressure )

	gdsGui_general_touchmoved (id, x, y, dx, dy, pressure)

end


function love.touchreleased( id, x, y, dx, dy, pressure )

	gdsGui_general_touchreleased (id, x, y, dx, dy, pressure)

end


function love.mousepressed (x,y,button,istouch, presses)

	gdsGui_general_mousepressed (x, y, button, istouch, presses)

end

function love.mousemoved ( x, y, button, istouch, presses )

	gdsGui_general_mousemoved (x, y, button, istouch, presses)

end


function love.mousereleased ( x, y, button, istouch, presses )

	gdsGui_general_mousereleased (x, y, button, istouch, presses)

end


function love.wheelmoved ( x, y )

	gdsGui_general_wheelmoved (x, y)

end




function gdsGui_general_isTouchInSafeArea (touchX, touchY)

	local result = false
	
	if touchX >= globApp.safeScreenArea.x and touchX <= globApp.safeScreenArea.xw and touchY >= globApp.safeScreenArea.y and touchY <= globApp.safeScreenArea.yh then

		result = true
	
	end
	
	return result
	
end

function gdsGui_general_convertButtonNumToString (buttonNum)

	local buttonName = ""

	if buttonNum == 1 then
		buttonName = "left"
	elseif buttonNum == 2 then
		buttonName = "right"
	end

	return buttonName

end


---------------MOUSE-----------------------

function gdsGui_general_mousepressed (x, y, button, istouch, presses)

	if gdsGui_textPrompt_isOpen() then
		gdsGui_textPrompt_pressed("mouse", x, y)
		return
	end

	if gdsGui_choiceMenu_isOpen() then
		gdsGui_choiceMenu_pressed("mouse", x, y)
		return
	end

	-- gdsGui_button_pressed below is the only thing that (re)sets this flag,
	-- and it's skipped entirely whenever a schematic modal is already open
	-- (see schematicModalOpen below) — so without this reset, a press on a
	-- menu row while that modal is open would still see whatever stale value
	-- was left behind by the PREVIOUS press (true, if that previous press is
	-- what opened the modal, which it always is), and gdsGui_schematic_
	-- pressed's own buttonPressConsumed guard would then wrongly swallow
	-- every press for as long as the modal stays open — the menu can be
	-- opened but never actually used. Reset here, every press, before
	-- anything reads it.
	globApp.buttonPressConsumed = false

	-- A schematic canvas menu/annunciator panel or gallery menu open on the
	-- active page is just as modal as textPrompt/choiceMenu above, but it's
	-- owned by a specific canvas/gallery object rather than a single global,
	-- so it can't take the same early-return shortcut — gdsGui_schematic_
	-- pressed/gdsGui_schematicGallery_pressed below still need this same
	-- press to resolve what the tap landed on (they already give their own
	-- menu/panel top priority internally). This flag instead keeps every
	-- OTHER control on the page from also reacting to the same tap.
	local schematicModalOpen = gdsGui_schematic_isAnyMenuOpen()
	-- Buttons use the narrower check (see gdsGui_schematic_isHardMenuOpen's
	-- own comment) — the annunciator panel's own dock button must stay
	-- pressable while that panel is the only "modal" open.
	local schematicHardMenuOpen = gdsGui_schematic_isHardMenuOpen()

	if istouch == false then

		local buttonName = gdsGui_general_convertButtonNumToString (button)

		local calledFunction = (buttonName .. " click pressed")
		globApp.userInput = calledFunction

		if not schematicHardMenuOpen then
			-- A press landing inside a registered scroll dock (see
			-- gdsGui_button_setScrollDockRect in buttons_gdsGuiLib.lua) owns
			-- this press instead -- it fires the normal gdsGui_button_pressed
			-- itself, once release reveals whether this was a tap or a drag.
			if not gdsGui_button_dockGatePressed ("mouse", x, y, button, istouch) then
				gdsGui_button_pressed (x,y,button,istouch) --runs when clicked on created buttons
			end
		end

		if not schematicModalOpen then

			gdsGui_inputTxtBox_pressed (x,y,button,istouch) --runs when clicked or touched on textboxes

			gdsGui_table_buttonsPressed (x,y,button,istouch)

			gdsGui_scrollBar_focus ("mouse", x,y,button,istouch)

			gdsGui_outputTxtBox_scrollbarPressed("mouse", x, y, button, istouch)

			gdsGui_rotaryKnob_pressed ("mouse", x, y)

		end

		gdsGui_schematic_pressed ("mouse", x, y)

		gdsGui_schematicGallery_pressed ("mouse", x, y)

		if not schematicModalOpen then

			-- Mark tables where mouse press started inside the scrollable area.
			local activePage = gdsGui_page_currentName()
			for _, tbl in ipairs(globApp.objects.tables) do
				if tbl.scroll and tbl.page == activePage then
					if x >= tbl.scrollBox.x and x <= (tbl.scrollBox.x + tbl.scrollBox.width) and
					   y >= tbl.scrollBox.y and y <= (tbl.scrollBox.y + tbl.scrollBox.height) then
						tbl.scroll.touchStartedInside = true
					end
				end
			end

			gdsGui_container_markTouchStart(x, y)

			if x >= .8 * globApp.safeScreenArea.xw and y >= .9 * globApp.safeScreenArea.yh then

				gdsGui_dev_openByEightTap (x,y,button,istouch) -- opens and closes devPage

			end

		end

	end

end


function gdsGui_general_mousereleased (x, y, button, istouch, presses)

	-- A prompt/menu already open when this release began had its matching
	-- press captured by its own _pressed handler (see mousepressed above) —
	-- this release is what actually fires its button/option, only if it
	-- lands back on that SAME one (touch-up-inside). One opened mid-handler
	-- instead (e.g. a button's release callback further down calling
	-- gdsGui_textPrompt_open) has no such press to resolve and must not let
	-- the REST of this same release event fall through to table/schematic/
	-- scrollbar/etc. handlers underneath it against pre-modal page state —
	-- handled by the second guard further down, right after what might
	-- open it.
	if gdsGui_textPrompt_isOpen() then
		gdsGui_schematic_clearTouch("mouse")
		gdsGui_textPrompt_released("mouse", x, y)
		return
	end
	if gdsGui_choiceMenu_isOpen() then
		gdsGui_schematic_clearTouch("mouse")
		gdsGui_choiceMenu_released("mouse", x, y)
		return
	end

	-- Same modal flag as gdsGui_general_mousepressed above — captured
	-- BEFORE gdsGui_schematic_released/gdsGui_schematicGallery_released run
	-- below (they're what may actually close the menu/panel via onSelect/
	-- onCancel), so every other control still sees "a modal owned this
	-- release" even once it's gone.
	local schematicModalOpen = gdsGui_schematic_isAnyMenuOpen()
	-- Same narrower check as gdsGui_general_mousepressed above — see its
	-- comment on gdsGui_schematic_isHardMenuOpen.
	local schematicHardMenuOpen = gdsGui_schematic_isHardMenuOpen()

	if istouch == false then

		local buttonName = gdsGui_general_convertButtonNumToString (button)

		if globApp.userInput == (buttonName .. " click pressed") then

			local calledFunction = (buttonName .. " click")
			globApp.userInput = calledFunction

			-- Checked first, against whatever page was active when this tap
			-- started, so a button press that itself triggers a page switch
			-- (e.g. to the loading page) can't have its same release event
			-- re-hit-tested against the new page's loading-link hit box.
			gdsGui_page_loadingTouched (x, y)

			if not schematicHardMenuOpen then
				-- Same scroll-dock gate as gdsGui_general_mousepressed above --
				-- a mouse-drag never flips globApp.userInput away from
				-- "<btn> click pressed" (only touchmoved's slide-sensitivity
				-- check does that -- see gdsGui_general_touchmoved), so this
				-- release always reaches here even after a full drag.
				if not gdsGui_button_dockGateReleased ("mouse", x, y, 1, istouch) then
					gdsGui_button_released (x, y, 1, istouch, presses)
				end
			end

			-- gdsGui_button_released above may itself have run a callback
			-- that opened a text prompt or choice menu (e.g.
			-- schematicHomeNewPressed -> gdsGui_textPrompt_open). The rest
			-- of this release must not also dispatch to table/schematic/
			-- scrollbar/etc. handlers against the pre-modal page state.
			if not (gdsGui_textPrompt_isOpen() or gdsGui_choiceMenu_isOpen() or schematicModalOpen) then

				gdsGui_table_rowSelect (x,y,button,istouch)

				gdsGui_table_buttonsReleased (x,y,button,istouch)

				gdsGui_scrollBar_unfocus ("mouse", x,y,button,istouch)

				gdsGui_rotaryKnob_released ("mouse")

			end

			gdsGui_schematic_released ("mouse", x, y)

			print(("DEBUG mousereleased x=%s y=%s"):format(tostring(x), tostring(y)))
			gdsGui_schematicGallery_released ("mouse", x, y)

			if not (gdsGui_textPrompt_isOpen() or gdsGui_choiceMenu_isOpen() or schematicModalOpen) then

				gdsGui_outputTxtBox_touchReleased ("mouse", x, y)
				gdsGui_table_touchReleasedScroll (x, y)
				gdsGui_container_touchReleased(x, y)

			end

			globApp.userInput = "none"

		end

	end

end


function gdsGui_general_mousemoved (x, y, button, istouch, presses)
	-- NOTE: in LÖVE's love.mousemoved signature, the 3rd/4th params are dx/dy.
	-- The existing code names them 'button' and 'istouch' — preserved as-is.
	-- So here: button = dx, istouch = dy, presses = actual LÖVE istouch boolean.

	-- On mobile, love.mousemoved fires for touch events (istouch=true) in addition
	-- to love.touchmoved. Skip here to avoid applying scroll deltas twice.
	if presses then return end

	-- button = dx, istouch = dy for this callback (see note above). A no-op
	-- unless "mouse" is actively captured by a registered scroll dock (see
	-- gdsGui_button_dockGatePressed above).
	gdsGui_button_dockGateMoved ("mouse", x, y, button, istouch)

	gdsGui_scrollBar_holdAndDrag ("mouse", x, y, button, istouch)

	-- button = dx, istouch = dy for this callback (see note above).
	gdsGui_rotaryKnob_moved ("mouse", x, y, button, istouch)

	gdsGui_schematic_moved ("mouse", x, y)

	gdsGui_schematicGallery_moved ("mouse", x, y)

	-- Pass mouse drag deltas into the output textbox and table scroll systems.
	-- button = dx, istouch = dy (see note above).
	gdsGui_outputTxtBox_touchScroll(nil, x, y, button, istouch, nil, nil, nil)
	gdsGui_table_touchScroll(nil, x, y, button, istouch, nil, nil, nil)
	gdsGui_container_touchScroll(nil, x, y, button, istouch)

end

-- LÖVE's love.wheelmoved(dx, dy) reports a scroll delta, not a position, so
-- the cursor location has to be read separately to know which canvas (if
-- any) is under it.
function gdsGui_general_wheelmoved (dx, dy)

	if gdsGui_textPrompt_isOpen() then return end
	if gdsGui_choiceMenu_isOpen() then return end
	if gdsGui_schematic_isAnyMenuOpen() then return end

	local mx, my = love.mouse.getPosition()
	gdsGui_schematic_wheelZoom (mx, my, dy)

end


---------------------------------------------------------------------
					--KEYBOARD AND TEXT GATHERING
---------------------------------------------------------------------

function love.textinput(t)

	if gdsGui_textPrompt_isOpen() then
		gdsGui_textPrompt_textinput (t)
		return
	end

	if gdsGui_schematic_propertyGridIsActive() then
		gdsGui_schematic_propertyGridTextInput (t)
		return
	end

	if gdsGui_choiceMenu_isOpen() then
		return
	end

	-- A canvas's annunciator panel or a non-propertyGrid menu (the
	-- propertyGrid case is already handled above) is just as modal as
	-- textPrompt/choiceMenu for keyboard input too.
	if gdsGui_schematic_isAnyMenuOpen() then
		return
	end

	gdsGui_inputTxtBox_textUpdate ("add",t, nil)

end


function love.keypressed(key, unicode)

	if gdsGui_textPrompt_isOpen() then
		gdsGui_textPrompt_keypressed (key)
		return
	end

	if gdsGui_schematic_propertyGridIsActive() then
		gdsGui_schematic_propertyGridKeypressed (key)
		return
	end

	if gdsGui_choiceMenu_isOpen() then
		return
	end

	-- Same modal guard as love.textinput above.
	if gdsGui_schematic_isAnyMenuOpen() then
		return
	end

	if gdsGui_general_isTextRemoveCommanded (key) == true then
		gdsGui_inputTxtBox_textUpdate ("remove",nil, key)
	end

	gdsGui_inputTxtBox_tabToSwitch (key)

end

function gdsGui_general_isTextRemoveCommanded (key)

	local removeKeys = {}
		removeKeys[1] = "backspace"
		removeKeys[2] = "delete"

	local isRemoveKeyValid = false

	for i, rk in ipairs (removeKeys) do

		if key == rk then 

			isRemoveKeyValid = true

		end

	end

	return isRemoveKeyValid

end


--------------------------------------------------
				--TOUCHSCREEN INTERACTION
--------------------------------------------------

function gdsGui_general_touchpressed (id, x, y, dx, dy, pressure)

	if gdsGui_textPrompt_isOpen() then
		gdsGui_textPrompt_pressed(id, x, y)
		return
	end

	if gdsGui_choiceMenu_isOpen() then
		gdsGui_choiceMenu_pressed(id, x, y)
		return
	end

	-- Same stale-flag reset as gdsGui_general_mousepressed above — see its
	-- comment. Must happen before schematicModalOpen below is used to skip
	-- gdsGui_button_pressed.
	globApp.buttonPressConsumed = false

	-- Same modal flag as gdsGui_general_mousepressed above — see its
	-- comment.
	local schematicModalOpen = gdsGui_schematic_isAnyMenuOpen()
	-- Same narrower check as gdsGui_general_mousepressed above — see its
	-- comment on gdsGui_schematic_isHardMenuOpen.
	local schematicHardMenuOpen = gdsGui_schematic_isHardMenuOpen()

	local calledFunction = "touch pressed"

	globApp.userInput = calledFunction -- insert code below this line to user glob var

	if not schematicHardMenuOpen then
		-- Same scroll-dock gate as gdsGui_general_mousepressed above.
		if not gdsGui_button_dockGatePressed (id, x, y, 1, true) then
			gdsGui_button_pressed (x,y,1,true) --runs when clicked on created buttons
		end
	end

	if not schematicModalOpen then

		gdsGui_table_buttonsPressed (x,y,1,true)

		gdsGui_scrollBar_focus (id, x,y,1,true)

		gdsGui_outputTxtBox_scrollbarPressed(id, x, y, 1, true)

		gdsGui_rotaryKnob_pressed (id, x, y)

	end

	gdsGui_schematic_pressed (id, x, y)

	gdsGui_schematicGallery_pressed (id, x, y)

	if not schematicModalOpen then

		gdsGui_table_rowSelect (x,y,1,true)

		-- Mark tables where touch started inside the scrollable area.
		local activePage = gdsGui_page_currentName()
		for _, tbl in ipairs(globApp.objects.tables) do
			if tbl.scroll and tbl.page == activePage then
				if x >= tbl.scrollBox.x and x <= (tbl.scrollBox.x + tbl.scrollBox.width) and
				   y >= tbl.scrollBox.y and y <= (tbl.scrollBox.y + tbl.scrollBox.height) then
					tbl.scroll.touchStartedInside = true
				end
			end
		end

		gdsGui_container_markTouchStart(x, y)

	end

end

function gdsGui_general_touchmoved (id, x, y, dx, dy, pressure)

	local touches = love.touch.getTouches()

	local calledFunction = "slide"
	local slideSensitivity=3
	local slideSensitivityPixelsPositive = slideSensitivity
	local slideSensitivityPixelsNegative = -(slideSensitivity)

	-- Same modal flag as gdsGui_general_touchpressed above — see its
	-- comment on gdsGui_general_mousepressed.
	local schematicModalOpen = gdsGui_schematic_isAnyMenuOpen()
	-- Same narrower check as gdsGui_general_mousepressed above — see its
	-- comment on gdsGui_schematic_isHardMenuOpen.
	local schematicHardMenuOpen = gdsGui_schematic_isHardMenuOpen()

	-- Scroll dock drag, if "id" is actively captured by one (see
	-- gdsGui_button_dockGatePressed) -- independent of the slide-sensitivity/
	-- schematicModalOpen gating below, same as gdsGui_schematic_moved just
	-- under it.
	local dockHandled = gdsGui_button_dockGateMoved (id, x, y, dx, dy)

	-- Handle scrollbar and knob drag for this specific touch independently.
	if not schematicModalOpen then
		gdsGui_scrollBar_holdAndDrag (id, x, y, 1, true)
		gdsGui_rotaryKnob_moved (id, x, y, dx, dy)
	end
	gdsGui_schematic_moved (id, x, y)
	gdsGui_schematicGallery_moved (id, x, y)

	for i, tchs in ipairs (touches) do --isolate to first touch only

		if i == 1 and tchs == id then

			if globApp.userInput == "touch pressed" and ((dx > slideSensitivityPixelsPositive or dx < slideSensitivityPixelsNegative) or (dy > slideSensitivityPixelsPositive or dy < slideSensitivityPixelsNegative )) then

				globApp.userInput = "slide"

			end

			if not schematicHardMenuOpen and not dockHandled then
				gdsGui_button_released (x, y, 1, true)
			end

			if not schematicModalOpen then

				gdsGui_table_touchScroll (id, x, y, dx, dy, pressure, nil, true)

				gdsGui_outputTxtBox_touchScroll (id, x, y, dx, dy, pressure, nil, true)
				gdsGui_container_touchScroll(id, x, y, dx, dy)

			end

		end

	end

end


function gdsGui_general_touchreleased (id, x, y, dx, dy, pressure)

	-- Same modal guard as gdsGui_general_mousereleased above — see its
	-- comment.
	if gdsGui_textPrompt_isOpen() then
		gdsGui_schematic_clearTouch(id)
		gdsGui_textPrompt_released(id, x, y)
		return
	end
	if gdsGui_choiceMenu_isOpen() then
		gdsGui_schematic_clearTouch(id)
		gdsGui_choiceMenu_released(id, x, y)
		return
	end

	-- Same modal flag as gdsGui_general_mousereleased above — see its
	-- comment.
	local schematicModalOpen = gdsGui_schematic_isAnyMenuOpen()
	-- Same narrower check as gdsGui_general_mousepressed above — see its
	-- comment on gdsGui_schematic_isHardMenuOpen.
	local schematicHardMenuOpen = gdsGui_schematic_isHardMenuOpen()

	-- Scroll dock release, if "id" was captured (see gdsGui_button_dockGatePressed)
	-- -- called unconditionally, BEFORE the globApp.userInput tap/slide check
	-- below, since a real drag always trips that check's own "slide" state
	-- (see gdsGui_general_touchmoved's slideSensitivity) and would otherwise
	-- skip this release's dock handling entirely, leaving its capture never
	-- cleared. Whether this ends up firing a replayed tap or nothing at all
	-- (a drag) is decided entirely inside the gate, independent of
	-- globApp.userInput.
	local dockHandled = gdsGui_button_dockGateReleased (id, x, y, 1, true)

	local calledFunction = "touch released"

	if globApp.userInput == "touch pressed" then

		globApp.userInput = "tap"

	end


	if 	globApp.userInput == "tap" then

		-- buttons_pressed (x,y,button,istouch) --runs when clicked on created buttons

		-- Checked first, against whatever page was active when this tap
		-- started, so a button press that itself triggers a page switch
		-- (e.g. to the loading page) can't have its same release event
		-- re-hit-tested against the new page's loading-link hit box.
		gdsGui_page_loadingTouched (x, y)

		if not schematicHardMenuOpen and not dockHandled then
			gdsGui_button_released (x, y, 1, istouch, presses)		gdsGui_inputTxtBox_pressed (x,y,button,istouch) --runs when clicked or touched on textboxes
		end

		if not schematicModalOpen then
			gdsGui_table_rowSelect (x,y,button,true)

			if x >= .8 * globApp.safeScreenArea.xw and y >= .9 * globApp.safeScreenArea.yh then
				gdsGui_dev_openByEightTap (x,y,button,istouch) -- opens and closes devPage
			end
		end

	end

	globApp.userInput = calledFunction

	-- gdsGui_button_released above (inside the "tap" branch) may itself
	-- have run a callback that opened a text prompt or choice menu — see
	-- the matching comment in gdsGui_general_mousereleased. The rest of
	-- this release must not also dispatch against the pre-modal page state.
	if not (gdsGui_textPrompt_isOpen() or gdsGui_choiceMenu_isOpen() or schematicModalOpen) then

		gdsGui_table_buttonsReleased (x,y,button,istouch)

		gdsGui_scrollBar_unfocus (id, x,y,1,true)

		gdsGui_rotaryKnob_released (id)

	end

	gdsGui_schematic_released (id, x, y)

	gdsGui_schematicGallery_released (id, x, y)

	if not (gdsGui_textPrompt_isOpen() or gdsGui_choiceMenu_isOpen() or schematicModalOpen) then

		gdsGui_outputTxtBox_touchReleased (id, x, y)
		gdsGui_table_touchReleasedScroll (x, y)
		gdsGui_container_touchReleased(x, y)

	end

	globApp.userInput = "none"

end


--------------------------------------------------------------------------------
							--FONT
--------------------------------------------------------------------------------
function gdsGui_general_returnFontInfo (thisFont, reqInfo)

	local result = {}

	result.lineHeight = thisFont:getLineHeight()
	result.baseline = thisFont:getBaseline()
	result.ascent = thisFont:getAscent()
	result.descent = thisFont:getDescent()
	result.height = thisFont:getHeight()
	result.width = thisFont:getWidth(1)


	if reqInfo == "print" then
		local printString = ""
		for i, info in pairs (result) do
			printString = (printString .. i .. "=" .. info .. " || ")
		end
		print (printString)
	else 
		for i, info in pairs (result) do
			if reqInfo == i then
				local tblResult = {}
				tblResult[1] = info
				return tblResult[1]
			end
		end
	end
	
end


-------------------------------------------------------------------------------------
							--READ ABOUT PAGE
-------------------------------------------------------------------------------------

function gdsGui_general_doesAboutPageExist (path, isUnitTest)
	local exists = false
   	local info = love.filesystem.getInfo(path)
   	if info ~= nil then
   		exists = true
   	else
   		if isUnitTest ~= true then
   			gdsGui_generateConsoleMessage ("error", "no about.txt file was found, add one")
   		end
   	end
   	return exists
end

function gdsGui_general_isAboutFileEmpty (path, isUnitTest)
	local isEmpty = true
	contents, size = love.filesystem.read( path )
	if size > 0 then
		isEmpty = false
	else
		if isUnitTest ~= true or isUnitTest == nil then
			gdsGui_generateConsoleMessage ("error", "your " .. path .. " file is empty")
		end
	end
	return isEmpty
end

function gdsGui_general_readAboutPage ()
	local aboutFileExits = gdsGui_general_doesAboutPageExist ("about.txt")
	if aboutFileExits == true then
		local isAboutFileEmpty = gdsGui_general_isAboutFileEmpty ("about.txt")
		local contents = "NO ABOUT.TXT FILE FOUND"
		if aboutFileExits == true and isAboutFileEmpty == false then
			contents = love.filesystem.read( "about.txt" )
		end
		return contents
	end
end

function gdsGui_general_readLibraryInfo ()
	local path = "Libraries/gds_love2d_gui/gds_love2d_gui_info.txt"
	local info = love.filesystem.getInfo(path)
	if info ~= nil then
		local contents, size = love.filesystem.read(path)
		if size and size > 0 then
			return contents
		end
	end
	return "Library info file not found."
end



--THE FOLLOWING TABLE VARIABLE CONTAINS ALL GUI OBJECTS
-- gui_objects = {}

--[[GLOBAL VARIABLES TABLE:]]
	globApp = {} --[[global variables table]]
		globApp.BUTTON_STATES = {
			DEACTIVATED = 0,
			RELEASED = 1,
			PRESSED = 2
		}
		globApp.objects = {}
		globApp.developerMode = false
		globApp.OperatingSystem  = love.system.getOS( ) --[["OS X", "Windows", "Linux", "Android" or "iOS"]]
		globApp.fourDevTap = false
		globApp.devTapCounter = 0
		globApp.skipPageLoadingScreens = false --[[when true, gdsGui_page_switch lands on the destination page immediately instead of parking on the loading page for its minimum-time wait]]
		globApp.minWindowWidth = 230 --[[defines minimum app width]]
		globApp.minWindowHeight = 230 --[[defines minimum app height]]
		globApp.maxWindowWidth = 1920
		globApp.maxWindowHeight = 1920
		globApp.appColor = {0.15,0.15,0.15,1} -- RGBT 0-1
		globApp.numObjectsDisplayed = 0 --[[displayed on lower status bar]]
		globApp.totalWindowWidth = love.graphics.getWidth() --[[can be called instd love func]]
		globApp.totalWindowHeight = love.graphics.getHeight() --[[can be called instd love func]]
		globApp.safeScreenArea = gdsGui_general_getScreenSafeArea () --gdsGui_general_simulateUnsafeArea (0,.1,1,.8) --
		globApp.lastSafeScreenArea = globApp.safeScreenArea -- Add this line
		globApp.isScreenSimulated = false
		globApp.displayOrientation = gdsGui_general_findScreenOrientation ()
		globApp.appScale = love.graphics.getDPIScale ()
		globApp.currentPageIndex = 1 --[[activates the first page to load when app starts]]
		globApp.pageChanged = false
		globApp.resizeDetected = false --[[Event Initialization]]
		globApp.lastWindowWidth = 0
		globApp.lastWindowHeight = 0
		globApp.txtBoxChangeDetected = false --[[Event initialization]]
		globApp.areCurrentPageRequiredInputTextBoxesEmpty = true
		globApp.doesAnyTextBoxHaveEndingBlankSpace = true
		globApp.projects = {} --[[table that contains all the saved projects data]]
		globApp.projectAvailable = false --[[true activates the main menu "Loal Projct but."]]
		globApp.projectsTblChanged = false
		globApp.selectedProject = "none"
		globApp.userInput = "none"
		globApp.mouseSensitivity = 2
		globApp.touchSensitivity = 2
		globApp.scrollbarThickness = 15
		globApp.devCompanyAcronym = "GDS"
		globApp.aboutPageContent = gdsGui_general_readAboutPage ()
		globApp.libraryInfoContent = gdsGui_general_readLibraryInfo ()

	devSpritesPath = "Libraries/gds_love2d_gui/librarySprites/"
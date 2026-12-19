-- Copyright (c) 2025-2026 Gateway Dynamic Software, LLC. All rights reserved.
--scrollBar.lua

-- Native iOS appearance for this widget's two roles (see each draw helper's
-- own comment below for which is which): a UISlider's system-blue fill/white
-- thumb for "independent" value pickers, and a UIScrollView indicator's
-- neutral gray/white capsule for "table-linked" scroll-position bars. Both
-- themes share one blue -- iOS keeps a single accent hue across light/dark;
-- only the neutral grays swap. Replaces the old sprite-skinned rendering
-- (Sprites/scrollbar_bg.png/scrollbar_thumb.png, gdsLoveGUI_*ArrowButton*)
-- entirely -- drawn procedurally now, like outputTxtBox/container's own
-- scrollbars already were.
local SLIDER_BLUE            = {0.00, 0.478, 1.00, 1}
local SLIDER_TRACK_LIGHT     = {0.62, 0.62, 0.64, 1}
local SLIDER_TRACK_DARK      = {0.38, 0.38, 0.40, 1}
local SLIDER_THUMB_DIAMETER  = 28   -- native UISlider thumb size, in px
local TOUCH_TARGET_MIN       = 44   -- Apple HIG's minimum tappable control size
local SB_FADE_HOLD_SECONDS   = 0.6  -- table-linked bars: stay visible this long after scrolling stops
local SB_FADE_SECONDS        = 0.35 -- then fade out over this long, like UIScrollView's indicator

local function _isDarkTheme()
	return not globApp.themeTextColor or globApp.themeTextColor[1] > 0.5
end

-- "independent" (UISlider) track: a full-length rounded-rect in neutral gray,
-- then a shorter rounded-rect from the track's start to the thumb's own
-- center, in system blue, drawn on top -- its far rounded edge always sits
-- right under the thumb circle, so the seam never actually shows.
local function _drawSliderTrack(x)
	local trackColor = _isDarkTheme() and SLIDER_TRACK_DARK or SLIDER_TRACK_LIGHT
	if x.orientation == "vertical" then
		local thickness = x.frame.width
		local r = thickness / 2
		love.graphics.setColor(trackColor)
		gdsGui_general_drawRoundedRect(x.frame.x, x.frame.y, thickness, x.frame.height, r)
		local filledH = (x.bar.y + x.bar.height / 2) - x.frame.y
		if filledH > 0 then
			love.graphics.setColor(SLIDER_BLUE)
			gdsGui_general_drawRoundedRect(x.frame.x, x.frame.y, thickness, filledH, r)
		end
	else
		local thickness = x.frame.height
		local r = thickness / 2
		love.graphics.setColor(trackColor)
		gdsGui_general_drawRoundedRect(x.frame.x, x.frame.y, x.frame.width, thickness, r)
		local filledW = (x.bar.x + x.bar.width / 2) - x.frame.x
		if filledW > 0 then
			love.graphics.setColor(SLIDER_BLUE)
			gdsGui_general_drawRoundedRect(x.frame.x, x.frame.y, filledW, thickness, r)
		end
	end
	love.graphics.setColor(1, 1, 1, 1)
end

-- "independent" thumb: a plain white circle with a soft drop shadow, at
-- native UISlider size (SLIDER_THUMB_DIAMETER) -- centered in the existing
-- square bar rect that gdsGui_scrollBar_focus/_holdAndDrag already use for
-- hit-testing/drag math below, which this draw-only change never touches.
local function _drawSliderThumb(x)
	local cx = x.bar.x + x.bar.width / 2
	local cy = x.bar.y + x.bar.height / 2
	local r  = SLIDER_THUMB_DIAMETER / 2
	gdsGui_general_drawShadow(cx - r, cy - r, r * 2, r * 2, r, 0, 2, 3, 0.30)
	love.graphics.setColor(1, 1, 1, 1)
	gdsGui_general_drawCircle(cx, cy, r)
end

-- "table-linked" bar's drawn length: proportional to numVisValues/
-- numTotalValues (set at creation by table_gdsGuiLib.lua but, before this
-- refactor, never actually read for sizing -- dead code that made a scrolled
-- table's indicator look like a slider's fixed thumb instead of a real
-- UIScrollView-style proportional indicator). Floored for touch so a mostly-
-- empty table (a tiny proportional sliver) still gets a usable thumb; desktop
-- keeps the original square size as its own floor.
local function _tableLinkedThumbLen(x, trackLen, squareFloor)
	local ratio = 1
	if x.numTotalValues and x.numTotalValues > 0 and x.numVisValues then
		ratio = x.numVisValues / x.numTotalValues
	end
	ratio = math.max(0, math.min(1, ratio))
	local floor = gdsGui_general_isTouchPlatform() and TOUCH_TARGET_MIN or squareFloor
	return math.min(trackLen, math.max(floor, math.floor(trackLen * ratio)))
end

-- "table-linked" bar: a thin neutral capsule, proportional length (see
-- above), faded at rest on touch platforms (see _updateTableLinkedFade) --
-- a real UIScrollView indicator, not a value slider, so no color-fill split
-- and no circular thumb. bar.width/height (the original square hit-box) is
-- untouched; only this drawn shape/length differs from it.
local function _drawTableLinkedBar(x)
	local alpha = x.alpha or 1
	if alpha <= 0.001 then return end
	local isDark = _isDarkTheme()

	if x.orientation == "vertical" then
		local thickness = x.frame.width
		love.graphics.setColor(isDark and 0.2 or 0.60, isDark and 0.2 or 0.60, isDark and 0.2 or 0.60, 0.45 * alpha)
		gdsGui_general_drawRoundedRect(x.frame.x, x.frame.y, thickness, x.frame.height, thickness / 2)

		local len = _tableLinkedThumbLen(x, x.frame.height, x.bar.height)
		local cy  = x.bar.y + x.bar.height / 2
		local c   = isDark and 0.85 or 0.20
		love.graphics.setColor(c, c, c, 0.80 * alpha)
		gdsGui_general_drawRoundedRect(x.bar.x, cy - len / 2, x.bar.width, len, x.bar.width / 2)
	else
		local thickness = x.frame.height
		love.graphics.setColor(isDark and 0.2 or 0.60, isDark and 0.2 or 0.60, isDark and 0.2 or 0.60, 0.45 * alpha)
		gdsGui_general_drawRoundedRect(x.frame.x, x.frame.y, x.frame.width, thickness, thickness / 2)

		local len = _tableLinkedThumbLen(x, x.frame.width, x.bar.width)
		local cx  = x.bar.x + x.bar.width / 2
		local c   = isDark and 0.85 or 0.20
		love.graphics.setColor(c, c, c, 0.80 * alpha)
		gdsGui_general_drawRoundedRect(cx - len / 2, x.bar.y, len, x.bar.height, x.bar.height / 2)
	end
	love.graphics.setColor(1, 1, 1, 1)
end

-- Flat chevron step buttons (desktop only -- create()/resize() below only
-- build upButton/downButton/leftButton/rightButton geometry when
-- gdsGui_general_isTouchPlatform() is false), replacing the old sprite-icon
-- rendering with the same minimal, neutral-palette technique
-- outputTxtBox_gdsGuiLib.lua's own scrollbar already uses for its arrows.
local function _drawChevron(cx, cy, dir, size, isActive, isDark)
	local c = isActive and (isDark and 1 or 0.10) or (isDark and 0.65 or 0.35)
	love.graphics.setColor(c, c, c, 1)
	local r = size * 0.28
	if dir == "up" then
		love.graphics.polygon("fill", cx, cy - r, cx - r, cy + r, cx + r, cy + r)
	elseif dir == "down" then
		love.graphics.polygon("fill", cx, cy + r, cx - r, cy - r, cx + r, cy - r)
	elseif dir == "left" then
		love.graphics.polygon("fill", cx - r, cy, cx + r, cy - r, cx + r, cy + r)
	elseif dir == "right" then
		love.graphics.polygon("fill", cx + r, cy, cx - r, cy - r, cx - r, cy + r)
	end
end

local function _drawStepButtons(x)
	local isDark = _isDarkTheme()
	if x.orientation == "vertical" then
		if x.upButton then
			_drawChevron(x.upButton.x + x.upButton.width / 2, x.upButton.y + x.upButton.height / 2,
				"up", x.upButton.width, x.upButton.isActive, isDark)
		end
		if x.downButton then
			_drawChevron(x.downButton.x + x.downButton.width / 2, x.downButton.y + x.downButton.height / 2,
				"down", x.downButton.width, x.downButton.isActive, isDark)
		end
	elseif x.orientation == "horizontal" then
		if x.leftButton then
			_drawChevron(x.leftButton.x + x.leftButton.width / 2, x.leftButton.y + x.leftButton.height / 2,
				"left", x.leftButton.height, x.leftButton.isActive, isDark)
		end
		if x.rightButton then
			_drawChevron(x.rightButton.x + x.rightButton.width / 2, x.rightButton.y + x.rightButton.height / 2,
				"right", x.rightButton.height, x.rightButton.isActive, isDark)
		end
	end
	love.graphics.setColor(1, 1, 1, 1)
end

-- Draws one scrollbar's track/thumb/step-buttons -- shared by
-- gdsGui_scrollBar_drawSingle and gdsGui_scrollBar_draw below (previously
-- near-duplicated inline in both).
local function _drawScrollBarShape(x)
	if x.type == "table-linked" then
		_drawTableLinkedBar(x)
	else
		_drawSliderTrack(x)
		_drawSliderThumb(x)
	end
	_drawStepButtons(x)
end

-- scrollbars = {}
globApp.objects.scrollBars = {}

-- Per-page cache for gdsGui_scrollBar_draw -- see
-- gdsGui_general_widgetsForPage's own comment.
local _scrollBarPageCache = {}

function gdsGui_scrollBar_create (id, strgPage, x, y, width, height, anchorPoint, visibleValues, totalValues, dataRelativePosition, sbType, sbOrientation, scrollSpeed, callback, hapticEnabled, containerName)

	local t = {}
		t.id = id
		t.type = sbType --[[independent or table-linked]]
		t.objectType = "scrollBar"
		t.orientation = sbOrientation
		t.state = 1
		t.scrollSpeedFactor = scrollSpeed
		t.page = strgPage
		t.isFocused = false
		t.numVisValues = visibleValues
		t.numTotalValues = totalValues
		t.callbackString = callback
		t.callbackFn     = callback and _G[callback] or nil  -- resolved once; avoids _G lookup per event
		t.hapticEnabled = (hapticEnabled == true)
		t._prevSnapIndex = -1
		t._hapticFiredOnFocus = false
		t.focusTouchId = nil
		-- Fade-at-rest state (see _updateTableLinkedFade) -- unused (alpha
		-- stays 1) for "independent" sliders and on desktop.
		t.alpha = 1
		t.fadeTimer = 0
		t._lastFadePosition = nil

		t.original = {
			x = x,
			y = y,
			width = width,
			height = height,
			anchorPoint = anchorPoint
		}

		t.frame = {}
		if sbOrientation == "vertical" then
			t.frame.height = height
			t.frame.width = width
		elseif sbOrientation == "horizontal" then
			t.frame.height = height
			t.frame.width = width
		end

			t.frame.positions =
					gdsGui_general_relativePosition (anchorPoint,
										x,
										y,
										t.frame.width,
										t.frame.height,
										globApp.safeScreenArea.x,
										globApp.safeScreenArea.y,
										globApp.safeScreenArea.w,
										globApp.safeScreenArea.h)
			t.frame.x = t.frame.positions[1] - globApp.safeScreenArea.x
			t.frame.y = t.frame.positions[2] - globApp.safeScreenArea.y

		if globApp.OperatingSystem == "iOS" or globApp.OperatingSystem == "Android" then
			t.frame.y = t.frame.y + globApp.safeScreenArea.y
		end

		-- Desktop-only step buttons: just their hit-box geometry (no sprite
		-- art any more -- see _drawStepButtons/_drawChevron) -- a touch
		-- platform relies on drag alone, same as a real UISlider/
		-- UIScrollView never offering step buttons.
		if not gdsGui_general_isTouchPlatform() then
			if t.orientation == "vertical" then
				t.upButton = { width = t.frame.width, height = t.frame.width,
					x = t.frame.x, y = t.frame.y, isActive = false }
				t.downButton = { width = t.frame.width, height = t.frame.width,
					x = t.frame.x, y = t.frame.y + t.frame.height - t.frame.width, isActive = false }
				t.frame.y = t.upButton.y + t.upButton.height
				t.frame.height = t.downButton.y - t.frame.y
			elseif t.orientation == "horizontal" then
				t.leftButton = { width = t.frame.height, height = t.frame.height,
					x = t.frame.x, y = t.frame.y, isActive = false }
				t.rightButton = { width = t.frame.height, height = t.frame.height,
					x = t.frame.x + t.frame.width - t.frame.height, y = t.frame.y, isActive = false }
				t.frame.x = t.leftButton.x + t.leftButton.width
				t.frame.width = t.rightButton.x - t.frame.x
			end
		end

		t.bar = {}
			t.bar.position = dataRelativePosition
		if t.orientation == "vertical" then
			t.bar.width = t.frame.width
			t.bar.height = t.frame.width  -- square hit-box: height equals scrollbar width (drawn thumb size differs -- see _drawSliderThumb/_drawTableLinkedBar)
			t.bar.x = t.frame.x
			t.bar.y = t.frame.y + (t.bar.position * (t.frame.height - t.bar.height))
		elseif t.orientation == "horizontal" then
			t.bar.width = t.frame.height  -- square hit-box: width equals scrollbar height (drawn thumb size differs)
			t.bar.height = t.frame.height
			t.bar.x = t.frame.x + (t.bar.position * (t.frame.width - t.bar.width))
			t.bar.y = t.frame.y
		end

	-- table.insert(scrollBars,t)
	
	function t:resize()
		-- Use the original, relative values for recalculation
		local original = self.original
		
		if self.orientation == "vertical" then
			self.frame.height = original.height
			self.frame.width = original.width
		elseif self.orientation == "horizontal" then
			self.frame.height = original.height
			self.frame.width = original.width
		end

		self.frame.positions =
				gdsGui_general_relativePosition (original.anchorPoint,
									original.x,
									original.y,
									self.frame.width,
									self.frame.height,
									globApp.safeScreenArea.x,
									globApp.safeScreenArea.y,
									globApp.safeScreenArea.w,
									globApp.safeScreenArea.h)
		self.frame.x = self.frame.positions[1] - globApp.safeScreenArea.x
		self.frame.y = self.frame.positions[2] - globApp.safeScreenArea.y

		if globApp.OperatingSystem == "iOS" or globApp.OperatingSystem == "Android" then
			self.frame.y = self.frame.y + globApp.safeScreenArea.y
		end

		if not gdsGui_general_isTouchPlatform() then
			if self.orientation == "vertical" then
				self.upButton.width = self.frame.width
				self.upButton.height = self.frame.width
				self.upButton.x = self.frame.x
				self.upButton.y = self.frame.y
				self.upButton.isActive = false

				self.downButton.width = self.frame.width
				self.downButton.height = self.frame.width
				self.downButton.x = self.frame.x
				self.downButton.y = self.frame.y + self.frame.height - self.downButton.height
				self.downButton.isActive = false

				self.frame.y = self.upButton.y + self.upButton.height
				self.frame.height = self.downButton.y - self.frame.y

			elseif self.orientation == "horizontal" then
				self.leftButton.width = self.frame.height
				self.leftButton.height = self.frame.height
				self.leftButton.x = self.frame.x
				self.leftButton.y = self.frame.y
				self.leftButton.isActive = false

				self.rightButton.width = self.frame.height
				self.rightButton.height = self.frame.height
				self.rightButton.x = self.frame.x + self.frame.width - self.rightButton.width
				self.rightButton.y = self.frame.y
				self.rightButton.isActive = false

				self.frame.x = self.leftButton.x + self.leftButton.width
				self.frame.width = self.rightButton.x - self.frame.x
			end
		end

		-- self.bar.position is updated externally, so we only recalculate its physical position
		if self.orientation == "vertical" then
			self.bar.width = self.frame.width
			self.bar.height = self.frame.width  -- square hit-box: height equals scrollbar width (drawn thumb size differs)
			self.bar.x = self.frame.x
			self.bar.y = self.frame.y + (self.bar.position * (self.frame.height - self.bar.height))
		elseif self.orientation == "horizontal" then
			self.bar.width = self.frame.height  -- square hit-box: width equals scrollbar height (drawn thumb size differs)
			self.bar.height = self.frame.height
			self.bar.x = self.frame.x + (self.bar.position * (self.frame.width - self.bar.width))
			self.bar.y = self.frame.y
		end
	end
	t.resize = t.resize

	table.insert(globApp.objects.scrollBars, t)
	globApp.numObjectsDisplayed = globApp.numObjectsDisplayed + 1
	if containerName then
		t.containerFrac = { x=x, y=y, w=width, h=height, anchorPoint=anchorPoint }
		gdsGui_container_addObject(containerName, "scrollBar", id)
	end

end


-- function scrollBar_delete (id, strgPage)
-- 	for i = #globApp.objects.scrollBars,1,-1 do
-- 		local scrollbar = globApp.objects.scrollBars[i]
-- 		if scrollbar.id == id and scrollbar.page == strgPage then
-- 			table.remove(globApp.objects.scrollBars,i)
-- 			globApp.numObjectsDisplayed = globApp.numObjectsDisplayed - 1
-- 		end
-- 	end
-- end


-- Draw one scrollbar object.  Called by the container system for owned scrollbars.
function gdsGui_scrollBar_drawSingle(x)
	_drawScrollBarShape(x)
end


function gdsGui_scrollBar_draw (pageName)
	for i,x in ipairs(gdsGui_general_widgetsForPage(_scrollBarPageCache, globApp.objects.scrollBars, pageName)) do --[[runs continuously]]
			if not x.ownerContainer then
				if x.bar.position ~= dataRelativePosition and dataRelativePosition ~= nil then
					if x.type == "independent" then
						gdsGui_scrollBar_updatePosition (x, x.bar.position)
					elseif x.type == "table-linked" then
						gdsGui_scrollBar_updatePosition (x, dataRelativePosition)
					end
				end
				_drawScrollBarShape(x)
			end
	    end
	end




function gdsGui_scrollBar_updatePosition (sb, dataPercPosition)
	if sb.state == 1 then
		if sb.orientation == "vertical" then
			sb.bar.y = sb.frame.y + (dataPercPosition * (sb.frame.height - sb.bar.height))
		elseif sb.orientation == "horizontal" then
			sb.bar.x = sb.frame.x + (dataPercPosition * (sb.frame.width - sb.bar.width))
		end
	end
end


function gdsGui_scrollBar_focus (id, x,y,button,istouch)

	if button == 1 or globApp.userInput == "touch pressed" then

		local activePage = gdsGui_page_currentName()
		for i, sb in ipairs (globApp.objects.scrollBars) do

			-- Only process scrollbars belonging to the active page.
			if sb.page ~= activePage then goto sb_focus_continue end

			-- Ignore touches that fall outside the scrollbar's owner container clip rect.
			if sb.ownerContainer and not gdsGui_container_isTouchInOwnerContainer(sb, x, y) then goto sb_focus_continue end

			-- Thumb focus: fire haptic once on initial tap, track which touch owns this scrollbar.
			-- Hit-test is padded out toward Apple HIG's 44x44 touch target on
			-- touch platforms (never shrinks a thumb that's already bigger),
			-- same technique as outputTxtBox_gdsGuiLib.lua's own
			-- _thumbHitRect -- desktop keeps the drawn rect as its own hit box.
			local padX, padY = 0, 0
			if gdsGui_general_isTouchPlatform() then
				padX = math.max(0, (TOUCH_TARGET_MIN - sb.bar.width) / 2)
				padY = math.max(0, (TOUCH_TARGET_MIN - sb.bar.height) / 2)
			end
			if x >= sb.bar.x - padX and x <= (sb.bar.x + sb.bar.width + padX)
			and y >= sb.bar.y - padY and y <= sb.bar.y + sb.bar.height + padY then
				if not sb.isFocused then
					sb.isFocused = true
					sb.focusTouchId = id
					if sb.hapticEnabled then gdsGui_haptics_vibrate() end
				end
			end

			local stepSize = 0
			if sb.numTotalValues and sb.numTotalValues > 1 then -- Ensure at least 2 total values to allow movement
				stepSize = 1 / (sb.numTotalValues - 1)
			end

			if sb.orientation == "vertical" then
				if sb.upButton then -- Only check if button exists
					if x >= sb.upButton.x and x <= (sb.upButton.x + sb.upButton.width) and y >= sb.upButton.y and y <= sb.upButton.y + sb.upButton.height then
						if not sb.upButton.isActive then -- Only step if not already active (first press)
							sb.upButton.isActive = true
							-- Discrete step for up arrow
							sb.bar.position = math.max(0, sb.bar.position - stepSize)
							gdsGui_scrollBar_updatePosition(sb, sb.bar.position)
							if sb.callbackFn then
								sb.callbackFn(sb.bar.position)
							end
						end
					end
				end

				if sb.downButton then -- Only check if button exists
					if x >= sb.downButton.x and x <= (sb.downButton.x + sb.downButton.width) and y >= sb.downButton.y and y <= sb.downButton.y + sb.downButton.height then
						if not sb.downButton.isActive then -- Only step if not already active (first press)
							sb.downButton.isActive = true
							-- Discrete step for down arrow
							sb.bar.position = math.min(1, sb.bar.position + stepSize)
							gdsGui_scrollBar_updatePosition(sb, sb.bar.position)
							if sb.callbackFn then
								sb.callbackFn(sb.bar.position)
							end
						end
					end
				end

			elseif sb.orientation == "horizontal" then
				if sb.leftButton then -- Only check if button exists
					if x >= sb.leftButton.x and x <= (sb.leftButton.x + sb.leftButton.width) and y >= sb.leftButton.y and y <= sb.leftButton.y + sb.leftButton.height then
						if not sb.leftButton.isActive then -- Only step if not already active (first press)
							sb.leftButton.isActive = true
							-- Discrete step for left arrow
							sb.bar.position = math.max(0, sb.bar.position - stepSize)
							gdsGui_scrollBar_updatePosition(sb, sb.bar.position)
							if sb.callbackFn then
								sb.callbackFn(sb.bar.position)
							end
						end
					end
				end

				if sb.rightButton then
					if x >= sb.rightButton.x and x <= (sb.rightButton.x + sb.rightButton.width) and y >= sb.rightButton.y and y <= sb.rightButton.y + sb.rightButton.height then
						if not sb.rightButton.isActive then -- Only step if not already active (first press)
							sb.rightButton.isActive = true
							-- Discrete step for right arrow
							sb.bar.position = math.min(1, sb.bar.position + stepSize)
							gdsGui_scrollBar_updatePosition(sb, sb.bar.position)
							if sb.callbackFn then
								sb.callbackFn(sb.bar.position)
							end
						end
					end
				end

			end

			::sb_focus_continue::
		end

	end
end


function gdsGui_scrollBar_unfocus (id, x,y,button,istouch)
	if button == 1 or globApp.userInput == "touch released" then --isolate to mouse use
		for i, sb in ipairs (globApp.objects.scrollBars) do
			-- Arrow buttons are desktop-only; always reset their active state on any release
			-- so they never stay visually stuck in the pressed state.
			if sb.orientation == "vertical" then
				if sb.upButton   then sb.upButton.isActive   = false end
				if sb.downButton then sb.downButton.isActive = false end
			elseif sb.orientation == "horizontal" then
				if sb.leftButton  then sb.leftButton.isActive  = false end
				if sb.rightButton then sb.rightButton.isActive = false end
			end
			-- Thumb focus is per-touch: only unfocus the scrollbar owned by this interaction.
			if sb.focusTouchId == id then
				sb.isFocused = false
				sb._prevSnapIndex = -1
				sb.focusTouchId = nil
			end
		end
	end
end


function gdsGui_scrollBar_holdAndDrag (id, x,y,button,istouch, devMode)
	--moves scrolling bar up or down when the bar is focused and dragged
	--runs using the love.mouseMoved callback function

	for i, sb in ipairs (globApp.objects.scrollBars) do--scroll through available scrollbars
		-- Only drag the scrollbar that was originally focused by this touch/mouse interaction.
		if sb.focusTouchId ~= id then goto continue end

		local totalPositionSpan
		if sb.orientation == "vertical" then
			totalPositionSpan = sb.frame.height - sb.bar.height
		elseif sb.orientation == "horizontal" then
			totalPositionSpan = sb.frame.width - sb.bar.width
		end

		if totalPositionSpan > 0 then -- code only runs if bar is smaller than frame
			if sb.isFocused == true then --isolates focused bars only
				if sb.orientation == "vertical" then
					if y - (sb.bar.height / 2) >= sb.frame.y and ((y - (sb.bar.height / 2)) + sb.bar.height) <= (sb.frame.y + sb.frame.height) then
						sb.bar.y = y - (sb.bar.height / 2)
					elseif y - (sb.bar.height / 2) < sb.frame.y then
						sb.bar.y = sb.frame.y
					elseif (y + sb.bar.height) > (sb.frame.y + sb.frame.height)then
						sb.bar.y = (sb.frame.y + sb.frame.height) - sb.bar.height
					end
					-- Snap to nearest increment
					if sb.numTotalValues and sb.numTotalValues > 1 then
						sb.bar.position = (sb.bar.y - sb.frame.y) / totalPositionSpan
						local snapIdx = math.floor(sb.bar.position * (sb.numTotalValues - 1) + 0.5)
						sb.bar.position = snapIdx / (sb.numTotalValues - 1)
						sb._prevSnapIndex = snapIdx
					else
						sb.bar.position = (sb.bar.y - sb.frame.y) / totalPositionSpan
					end
					gdsGui_scrollBar_updatePosition(sb, sb.bar.position) -- Update physical position after snapping
				elseif sb.orientation == "horizontal" then
					if x - (sb.bar.width / 2) >= sb.frame.x and ((x - (sb.bar.width / 2)) + sb.bar.width) <= (sb.frame.x + sb.frame.width) then
						sb.bar.x = x - (sb.bar.width / 2)
					elseif x - (sb.bar.width / 2) < sb.frame.x then
						sb.bar.x = sb.frame.x
					elseif (x + sb.bar.width) > (sb.frame.x + sb.frame.width)then
						sb.bar.x = (sb.frame.x + sb.frame.width) - sb.bar.width
					end
					sb.bar.position = (sb.bar.x - sb.frame.x) / totalPositionSpan
					-- Snap to nearest increment
					if sb.numTotalValues and sb.numTotalValues > 1 then
						local snapIdx = math.floor(sb.bar.position * (sb.numTotalValues - 1) + 0.5)
						sb.bar.position = snapIdx / (sb.numTotalValues - 1)
						sb._prevSnapIndex = snapIdx
					end
					gdsGui_scrollBar_updatePosition(sb, sb.bar.position) -- Update physical position after snapping
				end

				if sb.callbackFn then
					sb.callbackFn(sb.bar.position)
				end
			end
		end

		if devMode == true then
			local result = {}
				result.sBarPosition = sb.bar.position
			return result
		end

		::continue::
	end
end


-- Touch-only fade-at-rest for "table-linked" (scroll-indicator) bars --
-- mirrors outputTxtBox_gdsGuiLib.lua's own _updateScrollbarFade exactly
-- (same hold/fade timing), but scoped to sbType=="table-linked": an
-- "independent" value slider must stay always-visible, the same way a real
-- UISlider never fades while a UIScrollView indicator does. Activity is
-- "focused" (thumb being dragged) OR the bar's own PIXEL position having
-- moved since last frame -- watching sb.bar.position itself wouldn't catch
-- the table's real scroll path: gdsGui_scrollBar_draw's own table-linked
-- branch pushes a fresh dataRelativePosition straight into bar.x/y via
-- gdsGui_scrollBar_updatePosition every time the table's content is dragged,
-- without ever touching bar.position (that field only moves via this
-- widget's own thumb-drag/step-button code paths).
local function _updateTableLinkedFade(sb, dt)
	if sb.type ~= "table-linked" or not gdsGui_general_isTouchPlatform() then
		sb.alpha = 1
		return
	end
	local pixelPos = (sb.orientation == "vertical") and sb.bar.y or sb.bar.x
	local posChanged = sb._lastFadePosition ~= pixelPos
	sb._lastFadePosition = pixelPos
	if sb.isFocused or posChanged then
		sb.fadeTimer = 0
		sb.alpha = 1
	else
		sb.fadeTimer = sb.fadeTimer + dt
		local sinceHold = sb.fadeTimer - SB_FADE_HOLD_SECONDS
		sb.alpha = (sinceHold <= 0) and 1 or math.max(0, 1 - sinceHold / SB_FADE_SECONDS)
	end
end

-- Runs every frame (see general_gdsGuiLib.lua's gdsGui_update). Previously
-- named gdsGui_scrollBar_buttonsPressed, a dead stub ("continuous scrolling
-- ... is now handled by discrete steps in gdsGui_scrollBar_focus" -- step
-- buttons fire once per press, not continuously) -- repurposed for the one
-- thing this widget family now genuinely needs ticked every frame: the
-- table-linked fade-at-rest above.
function gdsGui_scrollBar_update (dt)
	for _, sb in ipairs(globApp.objects.scrollBars) do
		_updateTableLinkedFade(sb, dt)
	end
end



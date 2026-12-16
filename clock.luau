--!nonstrict
-- Auto-placing Cookie Clock — full-screen click-through layer.
--
-- The clock look and layout are adapted from imkruma/cookie-clock
-- (GPL-3.0-or-later). Positioning uses the per-output normalized anchor that
-- service.luau publishes, offsetting the centered clock by translateX/Y; a
-- cleared or missing anchor falls back to the center of the screen.

local UPDATE_INTERVAL_MS = 50
local POST_TRANSITION_ANIM_MS = 450
local DEFAULT_TRANSITION_MS = 1500

local updateIntervalSet = false
local lastEnabled = nil
local activeConfig = nil
local targetKey = nil
local currentX, currentY = 0, 0
local hasPosition = false
local anim = nil
local frameTickActive = false
local lastRenderKey = nil

local function nowMs()
  if type(noctalia.nowMs) == "function" then
    local ok, value = pcall(noctalia.nowMs)
    if ok and type(value) == "number" then
      return value
    end
  end
  return os.time() * 1000
end

local function easeInOutCubic(t)
  if t < 0.5 then
    return 4 * t * t * t
  end
  local u = -2 * t + 2
  return 1 - (u * u * u) / 2
end

local function easeOutCubic(t)
  local u = 1 - t
  return 1 - u * u * u
end

local function easeProgress(easing, t)
  if t <= 0 then
    return 0
  end
  if t >= 1 then
    return 1
  end
  if easing == "inOutCubic" then
    return easeInOutCubic(t)
  end
  return easeOutCubic(t)
end

local function setFrameTick(active)
  if active == frameTickActive then
    return
  end
  frameTickActive = active
  if layer ~= nil and type(layer.setNeedsFrameTick) == "function" then
    pcall(layer.setNeedsFrameTick, active)
  end
end

local function animationPosition(atMs)
  if anim == nil then
    return currentX, currentY
  end
  local progress = 0
  if anim.durationMs > 0 then
    progress = math.max(0, math.min(1, (atMs - anim.startMs) / anim.durationMs))
  else
    progress = 1
  end
  if progress >= 1 then
    return anim.toX, anim.toY
  end
  local eased = easeProgress(anim.easing, progress)
  return anim.fromX + (anim.toX - anim.fromX) * eased,
    anim.fromY + (anim.toY - anim.fromY) * eased
end

local function startAnimation(targetDx, targetDy, anchor, atMs)
  local fromX, fromY = currentX, currentY
  if anim ~= nil then
    fromX, fromY = animationPosition(atMs)
    currentX, currentY = fromX, fromY
  end
  local duration = POST_TRANSITION_ANIM_MS
  local easing = "outCubic"
  if anchor ~= nil and anchor.motion == "sync" then
    local configured = tonumber(anchor.durationMs) or DEFAULT_TRANSITION_MS
    configured = math.max(100, math.min(30000, configured))
    local at = tonumber(anchor.switchAt)
    if at ~= nil then
      duration = configured - (atMs - at)
    else
      duration = configured
    end
    duration = math.max(120, math.min(configured, duration))
    easing = "inOutCubic"
  end
  if math.abs(fromX - targetDx) < 0.01 and math.abs(fromY - targetDy) < 0.01 then
    currentX, currentY = targetDx, targetDy
    anim = nil
    setFrameTick(false)
    return
  end
  anim = {
    fromX = fromX, fromY = fromY,
    toX = targetDx, toY = targetDy,
    startMs = atMs, durationMs = duration, easing = easing,
  }
  currentX, currentY = fromX, fromY
  setFrameTick(true)
end

local function readClockConfig()
  local sides = math.floor(tonumber(noctalia.getConfig("sides")) or 9)
  return {
    enabled = noctalia.getConfig("enabled") ~= false,
    clockSize = math.max(80, math.min(800, tonumber(noctalia.getConfig("clock_size")) or 230)),
    opacity = math.max(0, math.min(1, (tonumber(noctalia.getConfig("clock_opacity")) or 100) / 100)),
    sides = math.max(3, math.min(20, sides)),
    showSeconds = noctalia.getConfig("showSeconds") ~= false,
    dialStyle = noctalia.getConfig("dialStyle") or "dots",
    hourHandStyle = noctalia.getConfig("hourHandStyle") or "classic",
    minuteHandStyle = noctalia.getConfig("minuteHandStyle") or "medium",
    secondHandStyle = noctalia.getConfig("secondHandStyle") or "line",
    dateStyle = noctalia.getConfig("dateStyle") or "bubble",
  }
end

local function outputNameOf()
  if not layer or type(layer.outputName) ~= "function" then
    return nil
  end
  local ok, value = pcall(layer.outputName)
  if ok and type(value) == "string" and value ~= "" then
    return value
  end
  return nil
end

local function listedOutputs()
  if type(noctalia.outputs) ~= "function" then
    return {}
  end
  local ok, list = pcall(noctalia.outputs)
  if ok and type(list) == "table" then
    return list
  end
  return {}
end

local function currentAnchor()
  local anchors = noctalia.state.get("clock_anchors")
  if type(anchors) ~= "table" then
    return nil
  end
  local outputName = outputNameOf()
  local anchor = nil
  if outputName ~= nil then
    anchor = anchors[outputName]
  else
    for _, value in pairs(anchors) do
      anchor = value
      break
    end
  end
  if type(anchor) == "table"
      and type(anchor.x) == "number" and type(anchor.y) == "number" then
    return anchor
  end
  return nil
end

-- UI-space size of the output this layer instance draws on. The host scales
-- ui.* dimensions by accessibility.ui_scale, so divide the output's logical
-- size by the same factor (same conversion as desktop-lyrics' overlay).
local function outputUiSize(outputName)
  local list = listedOutputs()
  local uiScale = 1
  if type(noctalia.getSetting) == "function" then
    local ok, value = pcall(noctalia.getSetting, "accessibility.ui_scale")
    local scale = ok and tonumber(value) or nil
    if scale ~= nil and scale > 0 then
      uiScale = scale
    end
  end
  local fallback = nil
  for _, output in ipairs(list) do
    local width = tonumber(output.width) or 0
    local height = tonumber(output.height) or 0
    if width > 0 and height > 0 then
      if outputName ~= nil and output.name == outputName then
        return width / uiScale, height / uiScale
      end
      if fallback == nil then
        fallback = output
      end
    end
  end
  if fallback ~= nil then
    return (tonumber(fallback.width) or 0) / uiScale, (tonumber(fallback.height) or 0) / uiScale
  end
  return 0, 0
end

local function circle(key, size, color, x, y)
  return ui.box({
    key = key,
    width = size,
    height = size,
    radius = size,
    fill = color,
    translateX = x or 0,
    translateY = y or 0,
  })
end

local function hand(key, width, length, color, degrees, offset)
  -- Place each hand's center along its own axis; its lower tip stays pinned to
  -- the dial hub after Noctalia applies the rotation transform.
  local angle = math.rad(degrees)
  return ui.box({
    key = key,
    width = width,
    height = length,
    radius = width,
    fill = color,
    rotation = degrees,
    translateX = math.sin(angle) * offset,
    translateY = -math.cos(angle) * offset,
  })
end

local function buildClockTree(config, dx, dy, now)
  local size = config.clockSize
  local opacity = config.opacity or 1
  local sides = config.sides
  local showSeconds = config.showSeconds
  local dialStyle = config.dialStyle
  local hourStyle = config.hourHandStyle
  local minuteStyle = config.minuteHandStyle
  local secondStyle = config.secondHandStyle
  local dateStyle = config.dateStyle

  local hour = tonumber(os.date("%I", now)) % 12
  local minute = tonumber(os.date("%M", now))
  local second = tonumber(os.date("%S", now))
  local ink = "on_surface_variant"
  local children = {
    ui.image({ key = "face", path = "faces/" .. tostring(sides) .. ".svg", width = size, height = size }),
  }

  for i = 0, 11 do
    local a = 2 * math.pi * i / 12 - math.pi / 2
    local x = math.cos(a) * size * 0.29
    local y = math.sin(a) * size * 0.29
    if dialStyle == "numbers" then
      table.insert(children, ui.label({
        key = "mark-" .. i,
        text = tostring(i == 0 and 12 or i),
        fontSize = size * 0.065,
        fontWeight = "bold",
        color = ink,
        width = size * 0.12,
        height = size * 0.12,
        textAlign = "center",
        baseline = "inkCentered",
        translateX = x,
        translateY = y,
      }))
    elseif dialStyle == "dots" then
      table.insert(children, circle("mark-" .. i, size * 0.035, ink, x, y))
    elseif dialStyle == "full" then
      local lineWidth = size * 0.012
      local lineHeight = size * 0.065
      local rotation = math.deg(a) + 90
      table.insert(children, ui.box({
        key = "mark-" .. i,
        width = lineWidth,
        height = lineHeight,
        radius = lineWidth,
        fill = ink,
        rotation = rotation,
        translateX = x,
        translateY = y,
      }))
    end
  end

  local hourAngle = (hour + minute / 60) * 30
  local minuteAngle = (minute + second / 60) * 6
  local secondAngle = second * 6

  if minuteStyle ~= "hide" then
    local width = size * 0.040
    if minuteStyle == "bold" then
      width = size * 0.060
    elseif minuteStyle == "thin" then
      width = size * 0.022
    end
    table.insert(children, hand("minute", width, size * 0.32, "tertiary", minuteAngle, size * 0.16 - 5))
  end
  if hourStyle ~= "hide" then
    local width = hourStyle == "classic" and size * 0.040 or size * 0.065
    table.insert(children, hand("hour", width, size * 0.24, "primary", hourAngle, size * 0.12 - 5))
  end
  if showSeconds and secondStyle ~= "hide" then
    if secondStyle == "dot" then
      table.insert(children, circle(
        "second-dot", size * 0.045, "secondary",
        math.sin(math.rad(secondAngle)) * size * 0.25,
        -math.cos(math.rad(secondAngle)) * size * 0.25
      ))
    else
      table.insert(children, hand("second", size * 0.018, size * 0.30, "secondary", secondAngle, size * 0.15 - 5))
    end
  end
  table.insert(children, circle("hub", 5, "#1c1b1f"))

  local day = string.gsub(os.date("%d", now), "^0", "")
  local month = os.date("%m", now)
  if dateStyle ~= "hide" then
    local badges = {
      {
        key = "bubble-day", text = day, color = "tertiary_container",
        ink = "on_tertiary_container", x = -size * 0.29, y = -size * 0.29,
      },
      {
        key = "bubble-month", text = month, color = "secondary_container",
        ink = "on_secondary_container", x = size * 0.29, y = size * 0.29,
      },
    }
    for _, badge in ipairs(badges) do
      local bubbleWidth, bubbleHeight = size * 0.24, size * 0.24
      if dateStyle == "rect" then
        bubbleWidth, bubbleHeight = size * 0.27, size * 0.18
        table.insert(children, ui.box({
          key = badge.key,
          width = bubbleWidth,
          height = bubbleHeight,
          radius = size * 0.035,
          fill = badge.color,
          translateX = badge.x,
          translateY = badge.y,
        }))
      else
        table.insert(children, circle(badge.key, bubbleWidth, badge.color, badge.x, badge.y))
      end
      table.insert(children, ui.label({
        key = badge.key .. "-text",
        text = badge.text,
        width = bubbleWidth,
        height = bubbleHeight,
        fontSize = size * 0.12,
        fontWeight = "heavy",
        color = badge.ink,
        textAlign = "center",
        baseline = "inkCentered",
        translateX = badge.x,
        translateY = badge.y,
      }))
    end
  end

  local layers = {}
  for i, node in ipairs(children) do
    table.insert(layers, ui.column({
      key = "layer-" .. i,
      width = size,
      height = size,
      align = "center",
      justify = "center",
    }, { node }))
  end

  local clock = ui.column({
    key = "cookie-clock",
    width = size,
    height = size,
    align = "center",
    justify = "center",
    gap = -size,
    opacity = opacity,
    translateX = dx,
    translateY = dy,
  }, layers)

  return ui.column({
    key = "root",
    flexGrow = 1,
    align = "center",
    justify = "center",
  }, { clock })
end

local function styleKeyOf(config)
  return table.concat({
    tostring(config.clockSize),
    tostring(config.sides),
    tostring(config.showSeconds),
    tostring(config.dialStyle),
    tostring(config.hourHandStyle),
    tostring(config.minuteHandStyle),
    tostring(config.secondHandStyle),
    tostring(config.dateStyle),
    tostring(config.opacity or 1),
  }, "|")
end

local function renderClock(config, dx, dy, now)
  local tick = config.showSeconds and now or math.floor(now / 60)
  local key = string.format("%d|%.2f|%.2f|%s", tick, dx, dy, styleKeyOf(config))
  if key == lastRenderKey then
    return
  end
  lastRenderKey = key
  layer.render(buildClockTree(config, dx, dy, now))
end

function update()
  if not updateIntervalSet then
    updateIntervalSet = true
    noctalia.setUpdateInterval(UPDATE_INTERVAL_MS)
  end

  local config = readClockConfig()
  activeConfig = config
  if not config.enabled then
    if lastEnabled == false then
      return
    end
    lastEnabled = false
    targetKey = nil
    hasPosition = false
    anim = nil
    setFrameTick(false)
    lastRenderKey = nil
    layer.render(ui.column({
      key = "root",
      flexGrow = 1,
      align = "center",
      justify = "center",
    }, {}))
    return
  end
  lastEnabled = true

  local anchor = currentAnchor()
  local targetX, targetY = 0, 0
  if anchor ~= nil then
    local width, height = outputUiSize(outputNameOf())
    if width > 0 and height > 0 then
      targetX = anchor.x * width - width / 2
      targetY = anchor.y * height - height / 2
    end
  end

  local newTargetKey = string.format("%.3f,%.3f", targetX, targetY)
  local atMs = nowMs()
  if newTargetKey ~= targetKey then
    targetKey = newTargetKey
    if not hasPosition then
      currentX, currentY = targetX, targetY
      hasPosition = true
      anim = nil
      setFrameTick(false)
    else
      startAnimation(targetX, targetY, anchor, atMs)
    end
  end

  if anim ~= nil then
    if atMs - anim.startMs >= anim.durationMs then
      currentX, currentY = anim.toX, anim.toY
      anim = nil
      setFrameTick(false)
    else
      currentX, currentY = animationPosition(atMs)
    end
  else
    currentX, currentY = targetX, targetY
  end

  renderClock(config, currentX, currentY, os.time())
end

function onFrameTick(deltaMs)
  if activeConfig == nil or not activeConfig.enabled then
    setFrameTick(false)
    return
  end
  if anim == nil then
    setFrameTick(false)
    return
  end
  local atMs = nowMs()
  if atMs - anim.startMs >= anim.durationMs then
    currentX, currentY = anim.toX, anim.toY
    anim = nil
    setFrameTick(false)
  else
    currentX, currentY = animationPosition(atMs)
  end
  renderClock(activeConfig, currentX, currentY, os.time())
end

function onConfigChanged()
  lastEnabled = nil
  targetKey = nil
  lastRenderKey = nil
  activeConfig = nil
end

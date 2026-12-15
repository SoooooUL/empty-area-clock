--!nonstrict
-- Auto-placing Cookie Clock — full-screen click-through layer.
--
-- The clock look and layout are adapted from imkruma/cookie-clock
-- (GPL-3.0-or-later). Positioning uses the per-output normalized anchor that
-- service.luau publishes, offsetting the centered clock by translateX/Y; a
-- cleared or missing anchor falls back to the center of the screen.

local updateIntervalSet = false
local lastEnabled = nil
local lastTick = nil
local lastAnchorKey = nil
local lastStyleKey = nil

local function readClockConfig()
  local sides = math.floor(tonumber(noctalia.getConfig("sides")) or 9)
  return {
    enabled = noctalia.getConfig("enabled") ~= false,
    clockSize = math.max(80, math.min(800, tonumber(noctalia.getConfig("clock_size")) or 230)),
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

function update()
  if not updateIntervalSet then
    updateIntervalSet = true
    noctalia.setUpdateInterval(250)
  end

  local config = readClockConfig()
  if not config.enabled then
    if lastEnabled == false then
      return
    end
    lastEnabled = false
    lastTick = nil
    lastAnchorKey = nil
    lastStyleKey = nil
    layer.render(ui.column({
      key = "root",
      flexGrow = 1,
      align = "center",
      justify = "center",
    }, {}))
    return
  end
  lastEnabled = true

  local now = os.time()
  local tick = config.showSeconds and now or math.floor(now / 60)

  local anchor = currentAnchor()
  local dx, dy = 0, 0
  local anchorKey = "center"
  if anchor ~= nil then
    local width, height = outputUiSize(outputNameOf())
    if width > 0 and height > 0 then
      dx = anchor.x * width - width / 2
      dy = anchor.y * height - height / 2
    end
    anchorKey = string.format("%.2f,%.2f", dx, dy)
  end

  local styleKey = table.concat({
    tostring(config.clockSize),
    tostring(config.sides),
    tostring(config.showSeconds),
    tostring(config.dialStyle),
    tostring(config.hourHandStyle),
    tostring(config.minuteHandStyle),
    tostring(config.secondHandStyle),
    tostring(config.dateStyle),
  }, "|")

  if tick == lastTick and anchorKey == lastAnchorKey and styleKey == lastStyleKey then
    return
  end
  lastTick = tick
  lastAnchorKey = anchorKey
  lastStyleKey = styleKey
  layer.render(buildClockTree(config, dx, dy, now))
end

function onConfigChanged()
  lastEnabled = nil
  lastTick = nil
  lastAnchorKey = nil
  lastStyleKey = nil
end

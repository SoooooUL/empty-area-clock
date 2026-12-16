--!nonstrict
-- Full-screen clock position editor, opened from the control-center shortcut
-- or `noctalia msg plugin icesheep/empty-area-clock:service all edit`.
--
-- The current wallpaper is streamed into a ui.pixelStream background so the
-- layer receives pointer drag events; the Cookie Clock preview is drawn with
-- the same declarative UI tree as clock.luau. Save writes a hash-keyed entry
-- into manual-positions.json; "Restore automatic" deletes that entry.

local TOOLBAR_TOP = 64
local UPDATE_INTERVAL_MS = 100

local outputName = nil
do
  local ok, value = pcall(function() return layer.outputName() end)
  if ok and type(value) == "string" and value ~= "" then
    outputName = value
  end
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

local function outputUiSize(name)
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
      if name ~= nil and output.name == name then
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
  return 1920, 1080
end

local function wallpaperPathFor(name)
  if type(noctalia.wallpaperPath) == "function" then
    local ok, path = pcall(noctalia.wallpaperPath, name)
    if ok and type(path) == "string" and path ~= "" then
      return path
    end
  end
  if type(noctalia.getSetting) == "function" then
    local ok, path = pcall(noctalia.getSetting, "wallpaper.monitors." .. tostring(name) .. ".path")
    if ok and type(path) == "string" and path ~= "" then
      return path
    end
  end
  return ""
end

local function sanitizeName(name)
  return string.gsub(tostring(name), "[^%w%-_]", "_")
end

local function tr(key)
  if type(noctalia.tr) == "function" then
    local ok, value = pcall(noctalia.tr, key)
    if ok and type(value) == "string" and value ~= key then
      return value
    end
  end
  return key
end

local function readClockConfig()
  local sides = math.floor(tonumber(noctalia.getConfig("sides")) or 9)
  return {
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

local outW, outH = outputUiSize(outputName)
outW = math.max(1, math.floor(outW + 0.5))
outH = math.max(1, math.floor(outH + 0.5))
local cfg = readClockConfig()
local wallpaper = wallpaperPathFor(outputName)
local pluginData = noctalia.pluginDataDir()
local pluginDir = nil
do
  local ok, value = pcall(function() return noctalia.pluginDir() end)
  if ok and type(value) == "string" then
    pluginDir = value
  end
end
local helperPath = pluginDir and (pluginDir .. "/depth_helper.py") or ""
local streamPath = pluginDir and (pluginDir .. "/editor_stream.py") or ""
local manualPath = pluginData and (pluginData .. "/manual-positions.json") or nil

local active = true
local socketPath = nil
local inputSocketPath = nil
local wallpaperHash = nil
local manualExists = false
local hashFailed = false
local hashStarted = false
local draftX, draftY = 0.5, 0.5
local userMoved = false
local dragging = false
local dragOffX, dragOffY = 0, 0
local lastRenderKey = nil

local function clamp(value, low, high)
  if high < low then
    return (low + high) / 2
  end
  return math.max(low, math.min(high, value))
end

local function clampPosition(x, y)
  local radius = cfg.clockSize * 0.5
  local marginX = radius / outW
  local marginY = radius / outH
  return clamp(x, marginX, 1 - marginX), clamp(y, marginY, 1 - marginY)
end

local function anchorsSnapshot()
  local anchors = noctalia.state.get("clock_anchors")
  if type(anchors) ~= "table" then
    return nil
  end
  local anchor = outputName and anchors[outputName] or nil
  if type(anchor) ~= "table" then
    for _, value in pairs(anchors) do
      anchor = value
      break
    end
  end
  if type(anchor) == "table" and type(anchor.x) == "number" and type(anchor.y) == "number" then
    return anchor
  end
  return nil
end
do
  local anchor = anchorsSnapshot()
  if anchor ~= nil then
    draftX, draftY = clampPosition(anchor.x, anchor.y)
  else
    draftX, draftY = clampPosition(0.5, 0.5)
  end
end

-- Manual positions file -------------------------------------------------------

local function decodeJson(raw)
  if type(raw) ~= "string" or raw == "" then
    return nil
  end
  if type(noctalia.json) ~= "table" or type(noctalia.json.decode) ~= "function" then
    return nil
  end
  local ok, value = pcall(noctalia.json.decode, raw)
  if ok and type(value) == "table" then
    return value
  end
  return nil
end

local function readManualDoc()
  if not manualPath or type(noctalia.readFile) ~= "function" then
    return nil
  end
  local ok, raw = pcall(noctalia.readFile, manualPath)
  if not ok then
    return nil
  end
  return decodeJson(raw)
end

local function readManualEntry(hash)
  if type(hash) ~= "string" or hash == "" then
    return nil
  end
  local doc = readManualDoc()
  if doc == nil or type(doc.positions) ~= "table" then
    return nil
  end
  local entry = doc.positions[hash]
  if type(entry) ~= "table" then
    entry = doc.positions[string.lower(hash)]
  end
  if type(entry) ~= "table" then
    return nil
  end
  local x, y = tonumber(entry.x), tonumber(entry.y)
  if x == nil or y == nil then
    return nil
  end
  return { x = clamp(x, 0, 1), y = clamp(y, 0, 1) }
end

local function writeManualDoc(doc)
  if not manualPath or type(noctalia.writeFile) ~= "function" then
    return false
  end
  if type(noctalia.json) ~= "table" or type(noctalia.json.encode) ~= "function" then
    return false
  end
  doc.version = 1
  if type(doc.positions) ~= "table" then
    doc.positions = {}
  end
  local okEncode, encoded = pcall(noctalia.json.encode, doc)
  if not okEncode or type(encoded) ~= "string" then
    return false
  end
  if pluginData and type(noctalia.mkdirAll) == "function" then
    pcall(noctalia.mkdirAll, pluginData)
  end
  local okWrite = pcall(noctalia.writeFile, manualPath, encoded .. "\n")
  return okWrite
end

local function saveManualEntry(hash, x, y)
  local doc = readManualDoc() or { version = 1, positions = {} }
  if type(doc.positions) ~= "table" then
    doc.positions = {}
  end
  doc.positions[hash] = {
    x = x, y = y,
    path = wallpaper or "",
    updatedAt = noctalia.nowMs and noctalia.nowMs() or (os.time() * 1000),
  }
  return writeManualDoc(doc)
end

local function removeManualEntry(hash)
  local doc = readManualDoc()
  if doc == nil or type(doc.positions) ~= "table" then
    return true
  end
  if doc.positions[hash] ~= nil or doc.positions[string.lower(hash)] ~= nil then
    doc.positions[hash] = nil
    doc.positions[string.lower(hash)] = nil
    return writeManualDoc(doc)
  end
  return true
end

local function requestHash()
  if hashStarted then
    return
  end
  hashStarted = true
  if helperPath == "" or type(noctalia.runAsync) ~= "function" or wallpaper == "" then
    hashFailed = true
    render()
    return
  end
  noctalia.runAsync({
    "python3", helperPath, "--data-dir", pluginData or "", "hash", "--file", wallpaper,
  }, function(result)
    if not active then
      return
    end
    local hash = nil
    if result ~= nil and result.exitCode == 0 and type(result.stdout) == "string" then
      local decoded = decodeJson(result.stdout)
      if decoded ~= nil and type(decoded.hash) == "string" and #decoded.hash == 64 then
        hash = string.lower(decoded.hash)
      end
    end
    if hash == nil then
      hashFailed = true
      render()
      return
    end
    wallpaperHash = hash
    local manual = readManualEntry(hash)
    manualExists = manual ~= nil
    if manual ~= nil and not userMoved then
      draftX, draftY = clampPosition(manual.x, manual.y)
    end
    render()
  end, 30000)
end

-- Cookie Clock preview tree (adapted from clock.luau / Cookie Clock) ----------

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

local function buildClockNode(config, dx, dy, now)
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
    local width = size * 0.065
    if hourStyle == "classic" then
      width = size * 0.040
    end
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

  return ui.column({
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
end

-- Pointer handling -----------------------------------------------------------

function onPointerDown(normX, normY)
  local nx, ny = tonumber(normX) or 0, tonumber(normY) or 0
  local px, py = nx * outW, ny * outH
  local cx, cy = draftX * outW, draftY * outH
  local radius = cfg.clockSize * 0.5 + 12
  if math.abs(px - cx) <= radius and math.abs(py - cy) <= radius then
    dragOffX, dragOffY = cx - px, cy - py
  else
    -- Click outside the clock starts a drag centered on the pointer, matching
    -- crop-style editors and keeping dragging possible anywhere on the screen.
    dragOffX, dragOffY = 0, 0
    draftX, draftY = clampPosition(nx, ny)
    userMoved = true
    render()
  end
  dragging = true
end

function onPointerMove(normX, normY)
  if not dragging then
    return
  end
  local nx, ny = tonumber(normX) or 0, tonumber(normY) or 0
  local px, py = nx * outW + dragOffX, ny * outH + dragOffY
  draftX, draftY = clampPosition(px / outW, py / outH)
  userMoved = true
  render()
end

function onPointerUp(_normX, _normY)
  dragging = false
end

function onPointerCancel()
  dragging = false
end

-- Toolbar callbacks ----------------------------------------------------------

function onSave()
  if not active or wallpaperHash == nil then
    return
  end
  local ok = saveManualEntry(wallpaperHash, draftX, draftY)
  if ok then
    noctalia.notify(tr("editor.saved_title"), tr("editor.saved_body"))
    active = false
    noctalia.layer.hide("editor")
  else
    noctalia.notifyError(tr("editor.error_title"), tr("editor.save_failed"))
  end
end

function onRestoreAuto()
  if not active or wallpaperHash == nil then
    return
  end
  local ok = removeManualEntry(wallpaperHash)
  if ok then
    noctalia.notify(tr("editor.restored_title"), tr("editor.restored_body"))
    active = false
    noctalia.layer.hide("editor")
  else
    noctalia.notifyError(tr("editor.error_title"), tr("editor.restore_failed"))
  end
end

function onCancel()
  if not active then
    return
  end
  active = false
  noctalia.layer.hide("editor")
end

local precomputeSeq = 0

function onPrecompute()
  if not active or type(noctalia.state) ~= "table" or type(noctalia.state.set) ~= "function" then
    return
  end
  local now = os.time()
  if type(noctalia.nowMs) == "function" then
    local ok, value = pcall(noctalia.nowMs)
    if ok and type(value) == "number" then
      now = math.floor(value)
    end
  end
  precomputeSeq = precomputeSeq + 1
  noctalia.state.set("precompute_request", { id = tostring(now) .. "-" .. tostring(precomputeSeq) })
end

-- Render ---------------------------------------------------------------------

function render()
  if not active then
    return
  end
  if outW <= 1 or outH <= 1 or wallpaper == "" or streamPath == "" then
    layer.render(ui.column({
      width = outW, height = outH, align = "center", justify = "center", gap = 12,
      fill = "surface_container",
    }, {
      ui.label({ text = tr("editor.unavailable"), color = "on_surface" }),
      ui.button({ text = tr("editor.cancel"), glyph = "close", onClick = "onCancel" }),
    }))
    return
  end
  local now = os.time()
  local clockNode = buildClockNode(cfg, draftX * outW - outW / 2, draftY * outH - outH / 2, now)
  local statusText
  if hashFailed then
    statusText = tr("editor.hash_failed")
  elseif wallpaperHash == nil then
    statusText = tr("editor.reading")
  elseif manualExists then
    statusText = tr("editor.status_manual")
  else
    statusText = tr("editor.status_auto")
  end
  local canSave = wallpaperHash ~= nil
  local canRestore = wallpaperHash ~= nil and manualExists
  local precomputeRunning = false
  if type(noctalia.state) == "table" and type(noctalia.state.get) == "function" then
    local ok, status = pcall(noctalia.state.get, "precompute_status")
    if ok and type(status) == "table" and status.running == true then
      precomputeRunning = true
    end
  end
  local toolbar = ui.row({
    key = "toolbar",
    fill = "surface_container/0.94",
    radius = 16,
    border = "outline_variant",
    borderWidth = 1,
    paddingH = 12,
    paddingV = 8,
    gap = 8,
    align = "center",
  }, {
    ui.glyph({ name = "clock-edit", size = 18, color = "on_surface" }),
    ui.label({ text = tr("editor.title"), fontSize = 14, fontWeight = "bold", color = "on_surface" }),
    ui.label({
      text = string.format("%s  x=%.3f y=%.3f", statusText, draftX, draftY),
      fontSize = 12,
      color = "on_surface_variant",
    }),
    ui.button({
      key = "save", text = tr("editor.save"), glyph = "check",
      variant = "primary", onClick = "onSave", enabled = canSave,
    }),
     ui.button({
      key = "precompute",
      text = precomputeRunning and tr("precompute.running") or tr("precompute.label"),
      glyph = "list-check",
      variant = "secondary",
      enabled = not precomputeRunning,
      onClick = "onPrecompute",
    }),
    ui.button({
      key = "restore", text = tr("editor.restore"), glyph = "refresh",
      variant = "secondary", onClick = "onRestoreAuto", enabled = canRestore,
    }),
    ui.button({
      key = "cancel", text = tr("editor.cancel"), glyph = "close",
      variant = "ghost", onClick = "onCancel",
    }),
  })

  local stage = ui.column({
    key = "stage",
    width = outW,
    height = outH,
    align = "center",
    justify = "center",
    translateY = -outH,
  }, { clockNode })

  local pointerInput = ui.pixelStream({
    key = "pointer-input",
    width = outW,
    height = outH,
    path = inputSocketPath,
    fit = "stretch",
    onPointerDown = "onPointerDown",
    onPointerMove = "onPointerMove",
    onPointerUp = "onPointerUp",
    onPointerCancel = "onPointerCancel",
    translateY = -2 * outH,
  })

  local toolbarWrap = ui.row({
    key = "toolbar-wrap",
    width = outW,
    height = 56,
    justify = "center",
    align = "center",
    translateY = -3 * outH + TOOLBAR_TOP,
  }, { toolbar })

  local background = ui.pixelStream({
    key = "wallpaper-stream",
    width = outW,
    height = outH,
    path = socketPath,
    fit = "stretch",
  })

  layer.render(ui.column({
    key = "editor-root",
    width = outW,
    height = outH,
    gap = 0,
    align = "start",
    clip = true,
  }, { background, stage, pointerInput, toolbarWrap }))
end

-- Start companion and initial hash ------------------------------------------

do
  local runtimeDir = "/tmp"
  if type(noctalia.getenv) == "function" then
    local ok, value = pcall(noctalia.getenv, "XDG_RUNTIME_DIR")
    if ok and type(value) == "string" and value ~= "" then
      runtimeDir = value
    end
  end
  local seq = (noctalia.nowMs and noctalia.nowMs() or os.time()) % 100000000
  local baseName = string.format(
    "%s/empty-area-clock-edit-%s-%d",
    runtimeDir, sanitizeName(outputName or "output"), seq
  )
  socketPath = baseName .. "-bg.sock"
  inputSocketPath = baseName .. "-input.sock"
end

function onExit()
  active = false
end

if wallpaper ~= "" and streamPath ~= "" and type(noctalia.runAsync) == "function" then
  noctalia.runAsync({
    "python3", streamPath,
    "--socket", socketPath,
    "--image", wallpaper,
    "--width", tostring(outW),
    "--height", tostring(outH),
  })
  noctalia.runAsync({
    "python3", streamPath,
    "--socket", inputSocketPath,
    "--image", wallpaper,
    "--width", tostring(outW),
    "--height", tostring(outH),
    "--transparent",
  })
end

if type(noctalia.setUpdateInterval) == "function" then
  noctalia.setUpdateInterval(UPDATE_INTERVAL_MS)
end

render()
requestHash()

function update()
  if active then
    render()
  end
end

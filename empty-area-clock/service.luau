--!nonstrict
-- Auto-placing Cookie Clock — wallpaper placement service.
--
-- For each output, the wallpaper is sampled into a small frame matching the
-- output aspect ratio (cover/center-crop by default, honoring the shell's
-- wallpaper.fill_mode for crop/fit/stretch). Luminance gradients become an
-- energy map; a 2D integral image makes every window sum O(1), and a clock-
-- sized window slides over the whole frame.
--
-- When Depth Anything V2 Small is installed (depth_helper.py), a normalized
-- monocular depth map is sampled on the same grid and added to the score as a
-- foreground penalty, so smooth skin / clothing on the subject ranks worse
-- than genuinely empty background areas. The model is downloaded once on
-- demand; while it is unavailable the placement falls back to gradients only.
--
-- Sampling runs one short-lived magick/convert/ffmpeg process plus, when
-- enabled, one short-lived depth sample per wallpaper change. Nothing runs
-- while the clock ticks.

local SAMPLE_MIN_SIDE = 12
local SAMPLE_MAX_SIDE = 192
local VIDEO_EXTENSIONS = { ".mp4", ".webm", ".mkv", ".avi", ".mov", ".m4v" }
local SETUP_POLL_DELAY_MS = 800
local SUBJECT_DEPTH_THRESHOLD = 0.5
local PLACEMENT_ALGO_VERSION = 6
local CACHE_VERSION = 2
local SERVICE_UPDATE_INTERVAL_MS = 100
local HASH_TIMEOUT_MS = 15000
local DEFAULT_TRANSITION_MS = 1500

local anchors = {}          -- connector -> { x, y, w, h, score, depth } (normalized)
local analyzedKey = {}      -- connector -> signature of attempted analysis
local desiredKey = {}       -- connector -> signature currently wanted
local jobs = {}             -- connector -> { busy = true, key = signature, stage = "rgb"|"depth"|"analyze" }
local analyzeFailures = {}  -- connector -> { key = signature, count = n }
local wallpaperStamp = {}   -- connector -> last wallpaper path|file-stamp
local switchAt = {}         -- connector -> time (ms) of pending wallpaper transition
local switchDuration = {}   -- connector -> wallpaper transition duration (ms)
local pendingAnchors = {}   -- connector -> { anchor, signature, readyAt }
local publishedSignature = ""
local layerVisible = true   -- matches the layer manifest's visible = true
local toolWarned = false
local dataDirWarned = false
local tools = nil

-- Depth model state ---------------------------------------------------------
local depthReady = false
local depthChecked = false
local depthStatusInFlight = false
local depthSetupBusy = false
local depthSetupAttempted = false
local depthSetupStartedAt = 0
local depthSetupNotifyPending = false
local depthErrorNotified = false
local depthUnavailableWarned = false
local depthOfflineWarned = false
local depthHelperPath = nil
local depthOperationPath = nil
local lastAvoidSubjects = nil
local lastAutoSetupDepth = nil
local hashCache = {}        -- path -> { stamp = fileSig, hash = sha256 }
local hashJobs = {}         -- connector -> { stamp = fileSig, path = path }
local manualCache = { stamp = "", positions = {} }
local jobSerial = 0
local precomputeRunning = false
local precomputeStartedAt = 0
local precomputePidMissingAt = nil
local precomputeLastRequest = nil
local precomputeInitDone = false
local precomputeStatusKey = nil
do
  if type(noctalia.state) == "table" and type(noctalia.state.get) == "function" then
    local ok, request = pcall(noctalia.state.get, "precompute_request")
    if ok and type(request) == "table" and request.id ~= nil then
      precomputeLastRequest = request.id
    end
  end
end
local tempSession = tostring(os.time())
do
  if type(noctalia.nowMs) == "function" then
    local ok, value = pcall(noctalia.nowMs)
    if ok and type(value) == "number" then
      tempSession = tostring(math.floor(value))
    end
  end
end

local function removeTempFile(path)
  if path ~= nil and path ~= "" and type(noctalia.removeFile) == "function" then
    pcall(noctalia.removeFile, path)
  end
end

local function readConfig()
  return {
    enabled = noctalia.getConfig("enabled") ~= false,
    clockSize = math.max(80, math.min(800, tonumber(noctalia.getConfig("clock_size")) or 230)),
    margin = math.max(0, math.min(1000, tonumber(noctalia.getConfig("placement_margin")) or 80)),
    fracW = math.max(0, math.min(100, tonumber(noctalia.getConfig("placement_window_width")) or 0)),
    fracH = math.max(0, math.min(100, tonumber(noctalia.getConfig("placement_window_height")) or 0)),
    sampleColumns = math.max(16, math.min(SAMPLE_MAX_SIDE, tonumber(noctalia.getConfig("sample_columns")) or 96)),
    avoidSubjects = noctalia.getConfig("avoid_subjects") ~= false,
    subjectWeight = math.max(0, math.min(300, tonumber(noctalia.getConfig("subject_weight")) or 200)),
    darknessWeight = math.max(0, math.min(60, tonumber(noctalia.getConfig("darkness_weight")) or 15)),
    autoSetupDepth = noctalia.getConfig("auto_setup_depth") ~= false,
  }
end

local function readUiScale()
  if type(noctalia.getSetting) ~= "function" then
    return 1
  end
  local ok, value = pcall(noctalia.getSetting, "accessibility.ui_scale")
  local scale = ok and tonumber(value) or nil
  if scale ~= nil and scale > 0 then
    return scale
  end
  return 1
end

local function readFillMode()
  if type(noctalia.getSetting) ~= "function" then
    return "crop"
  end
  local ok, value = pcall(noctalia.getSetting, "wallpaper.fill_mode")
  if ok and (value == "crop" or value == "fit" or value == "stretch") then
    return value
  end
  -- center/repeat/span are approximated with the default cover sampling.
  return "crop"
end

local function readTransitionDurationMs()
  if type(noctalia.getSetting) ~= "function" then
    return DEFAULT_TRANSITION_MS
  end
  local ok, value = pcall(noctalia.getSetting, "wallpaper.transition_duration")
  local ms = ok and tonumber(value) or nil
  if ms == nil then
    return DEFAULT_TRANSITION_MS
  end
  return math.max(100, math.min(30000, ms))
end

local function isOffline()
  if type(noctalia.getSetting) ~= "function" then
    return false
  end
  local ok, value = pcall(noctalia.getSetting, "shell.offline_mode")
  return ok and value == true
end

local function listOutputs()
  if type(noctalia.outputs) ~= "function" then
    return {}
  end
  local ok, list = pcall(noctalia.outputs)
  if ok and type(list) == "table" then
    return list
  end
  return {}
end

local function wallpaperPathFor(connector)
  if type(noctalia.wallpaperPath) == "function" then
    local ok, path = pcall(noctalia.wallpaperPath, connector)
    if ok and type(path) == "string" and path ~= "" then
      return path
    end
  end
  if type(noctalia.getSetting) == "function" then
    local ok, path = pcall(noctalia.getSetting, "wallpaper.monitors." .. connector .. ".path")
    if ok and type(path) == "string" then
      return path
    end
  end
  return ""
end

local function fileSignatureFor(path)
  if type(noctalia.fileInfo) ~= "function" then
    return ""
  end
  local ok, info = pcall(noctalia.fileInfo, path)
  if not ok or type(info) ~= "table" then
    return ""
  end
  -- Round mtime to whole milliseconds: some hosts expose floating-point
  -- seconds whose least significant digits can jitter between calls, which
  -- would otherwise change the cache key on every update.
  local size = tonumber(info.size) or 0
  local mtimeMs = math.floor((tonumber(info.mtime) or 0) * 1000 + 0.5)
  return string.format("%.0f:%.0f", size, mtimeMs)
end

local function sanitizeName(name)
  return (string.gsub(tostring(name), "[^%w%-_]", "_"))
end

local function hasCommand(name)
  if type(noctalia.commandExists) ~= "function" then
    return false
  end
  local ok, value = pcall(noctalia.commandExists, name)
  return ok and value == true
end

local function detectTools()
  if tools ~= nil then
    return tools
  end
  tools = {
    magick = hasCommand("magick"),
    convert = hasCommand("convert"),
    ffmpeg = hasCommand("ffmpeg"),
  }
  return tools
end

local function isVideoPath(path)
  local lower = string.lower(path)
  for _, ext in ipairs(VIDEO_EXTENSIONS) do
    if string.sub(lower, -#ext) == ext then
      return true
    end
  end
  return false
end

local function pickTool(path)
  local available = detectTools()
  if isVideoPath(path) and available.ffmpeg then
    return "ffmpeg"
  end
  if available.magick then
    return "magick"
  end
  if available.convert then
    return "convert"
  end
  if available.ffmpeg then
    return "ffmpeg"
  end
  return nil
end

-- Sample grid preserving the output aspect ratio, so normalized coordinates map
-- straight onto the visible wallpaper. The long side starts at sample_columns
-- and the short side follows the aspect ratio.
local function sampleDimensions(outW, outH, baseColumns)
  local cols = math.floor(math.max(16, math.min(SAMPLE_MAX_SIDE, tonumber(baseColumns) or 96)))
  local rows
  if outW > 0 and outH > 0 then
    if outW >= outH then
      rows = math.floor(cols * outH / outW + 0.5)
    else
      rows = cols
      cols = math.floor(rows * outW / outH + 0.5)
    end
  else
    rows = math.floor(cols * 9 / 16 + 0.5)
  end
  if rows < SAMPLE_MIN_SIDE then
    rows = SAMPLE_MIN_SIDE
    if outW > 0 and outH > 0 then
      cols = math.floor(rows * outW / outH + 0.5)
    end
  end
  if cols < SAMPLE_MIN_SIDE then
    cols = SAMPLE_MIN_SIDE
    if outW > 0 and outH > 0 then
      rows = math.floor(cols * outH / outW + 0.5)
    end
  end
  cols = math.max(SAMPLE_MIN_SIDE, math.min(SAMPLE_MAX_SIDE, cols))
  rows = math.max(SAMPLE_MIN_SIDE, math.min(SAMPLE_MAX_SIDE, rows))
  return cols, rows
end

local function buildCommand(tool, path, cols, rows, fillMode, target)
  local geometry = string.format("%dx%d", cols, rows)
  if tool == "ffmpeg" then
    local filter
    if fillMode == "stretch" then
      filter = string.format("scale=%d:%d", cols, rows)
    elseif fillMode == "fit" then
      filter = string.format(
        "scale=%d:%d:force_original_aspect_ratio=decrease,pad=%d:%d:(ow-iw)/2:(oh-ih)/2:black",
        cols, rows, cols, rows
      )
    else
      filter = string.format(
        "scale=%d:%d:force_original_aspect_ratio=increase,crop=%d:%d",
        cols, rows, cols, rows
      )
    end
    return {
      "ffmpeg", "-v", "error", "-y", "-i", path,
      "-vf", filter, "-frames:v", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", target,
    }
  end
  if fillMode == "stretch" then
    return { tool, path, "-resize", geometry .. "!", "-depth", "8", "rgb:" .. target }
  end
  if fillMode == "fit" then
    return {
      tool, path, "-resize", geometry, "-background", "black",
      "-alpha", "remove", "-alpha", "off", "-gravity", "center",
      "-extent", geometry .. "!", "-depth", "8", "rgb:" .. target,
    }
  end
  return {
    tool, path, "-resize", geometry .. "^", "-gravity", "center",
    "-extent", geometry .. "!", "-depth", "8", "rgb:" .. target,
  }
end

local function buildIntegral(values, cols, rows)
  local stride = cols + 1
  local prefix = {}
  for index = 0, (rows + 1) * stride - 1 do
    prefix[index] = 0
  end
  for y = 1, rows do
    local rowSum = 0
    local rowBase = y * stride
    local prevBase = (y - 1) * stride
    local eBase = (y - 1) * cols
    for x = 1, cols do
      rowSum = rowSum + values[eBase + x - 1]
      prefix[rowBase + x] = prefix[prevBase + x] + rowSum
    end
  end
  return prefix, stride
end

local function rectSum(prefix, stride, x1, y1, x2, y2)
  return prefix[y2 * stride + x2]
    - prefix[(y1 - 1) * stride + x2]
    - prefix[y2 * stride + (x1 - 1)]
    + prefix[(y1 - 1) * stride + (x1 - 1)]
end

-- Slide a clock-sized placement window over every legal cell and keep the
-- rectangle with the best combined score: normalized mean gradient energy plus
-- subject_weight * (mean normalized depth + fraction of foreground cells at
-- depth >= 0.3). Depth is 0 far background, 1 near subject; the binary term
-- mirrors the official wallpaper_depth foreground threshold. Without depth
-- values the original gradient-energy argmin is unchanged.
local function findCalmestWindow(
  energy, cols, rows, outW, outH, uiScale, clockSize, margin, fracW, fracH,
  energyScale, depthValues, subjectValues, depthWeight
)
  local winW, winH
  if fracW > 0 then
    winW = math.floor(cols * fracW / 100 + 0.5)
  elseif outW > 0 then
    winW = math.floor(cols * (clockSize * uiScale / outW) + 0.5)
  else
    winW = math.floor(cols * 0.2 + 0.5)
  end
  if fracH > 0 then
    winH = math.floor(rows * fracH / 100 + 0.5)
  elseif outH > 0 then
    winH = math.floor(rows * (clockSize * uiScale / outH) + 0.5)
  else
    winH = math.floor(rows * 0.3 + 0.5)
  end
  winW = math.max(1, math.min(cols, winW))
  winH = math.max(1, math.min(rows, winH))

  local padX = outW > 0 and math.floor(cols * math.min(0.25, margin / outW) + 0.5) or 0
  local padY = outH > 0 and math.floor(rows * math.min(0.25, margin / outH) + 0.5) or 0
  local xMin, yMin = 1 + padX, 1 + padY
  local xMax, yMax = cols - winW + 1 - padX, rows - winH + 1 - padY
  if xMin > xMax then
    xMin, xMax = 1, cols - winW + 1
  end
  if yMin > yMax then
    yMin, yMax = 1, rows - winH + 1
  end

  local prefix, stride = buildIntegral(energy, cols, rows)
  local depthPrefix = nil
  local depthStride = 0
  local subjectPrefix = nil
  local subjectStride = 0
  if depthValues ~= nil and depthWeight > 0 then
    depthPrefix, depthStride = buildIntegral(depthValues, cols, rows)
    if subjectValues ~= nil then
      subjectPrefix, subjectStride = buildIntegral(subjectValues, cols, rows)
    end
  end

  local area = winW * winH
  local bestScore = nil
  local bestEnergy = 0
  local bestDepth = 0
  local bestSubject = 0
  local bestX, bestY = xMin, yMin
  for y0 = yMin, yMax do
    local bottom = y0 + winH - 1
    for x0 = xMin, xMax do
      local energyMean = rectSum(prefix, stride, x0, y0, x0 + winW - 1, bottom) / area
      local score = energyMean / energyScale
      local depthMean = 0
      local subjectMean = 0
      if depthPrefix ~= nil then
        depthMean = rectSum(depthPrefix, depthStride, x0, y0, x0 + winW - 1, bottom) / area
        subjectMean = subjectPrefix
          and rectSum(subjectPrefix, subjectStride, x0, y0, x0 + winW - 1, bottom) / area
          or 0
        score = score + depthWeight * (depthMean + subjectMean)
      end
      if bestScore == nil or score < bestScore then
        bestScore = score
        bestEnergy = energyMean
        bestDepth = depthMean
        bestSubject = subjectMean
        bestX, bestY = x0, y0
      end
    end
  end

  return {
    x = ((bestX - 1) + winW / 2) / cols,
    y = ((bestY - 1) + winH / 2) / rows,
    w = winW / cols,
    h = winH / rows,
    score = bestScore or 0,
    energy = bestEnergy,
    depth = bestDepth,
    subject = bestSubject,
  }
end

local function computeAnchor(
  raw, cols, rows, outW, outH, uiScale, clockSize, margin, fracW, fracH,
  depthRaw, depthWeight
)
  local count = cols * rows
  local lum = {}
  for index = 0, count - 1 do
    local base = index * 3 + 1
    lum[index] = 0.2126 * string.byte(raw, base)
      + 0.7152 * string.byte(raw, base + 1)
      + 0.0722 * string.byte(raw, base + 2)
  end
  local energy = {}
  local energyTotal = 0
  for y = 0, rows - 1 do
    for x = 0, cols - 1 do
      local index = y * cols + x
      local dx = 0
      local dy = 0
      if x > 0 then
        dx = math.abs(lum[index] - lum[index - 1])
      end
      if y > 0 then
        dy = math.abs(lum[index] - lum[index - cols])
      end
      local value = dx + dy
      energy[index] = value
      energyTotal = energyTotal + value
    end
  end
  local energyScale = math.max(energyTotal / math.max(1, count), 1.0)

  local depthValues = nil
  local subjectValues = nil
  if type(depthRaw) == "string" and #depthRaw >= count and depthWeight > 0 then
    depthValues = {}
    subjectValues = {}
    for index = 0, count - 1 do
      local value = string.byte(depthRaw, index + 1) / 255
      depthValues[index] = value
      subjectValues[index] = value >= SUBJECT_DEPTH_THRESHOLD and 1 or 0
    end
  end

  return findCalmestWindow(
    energy, cols, rows, outW, outH, uiScale, clockSize, margin, fracW, fracH,
    energyScale, depthValues, subjectValues, depthWeight
  )
end

local function decorateAnchor(anchor, motion, atMs, durationMs)
  local decorated = {
    x = anchor.x, y = anchor.y, w = anchor.w, h = anchor.h,
    score = anchor.score or 0, energy = anchor.energy or 0,
    depth = anchor.depth or 0, subject = anchor.subject or 0,
    motion = motion or "after",
  }
  if motion == "sync" and atMs ~= nil and durationMs ~= nil then
    decorated.switchAt = atMs
    decorated.durationMs = durationMs
  end
  return decorated
end

local function publishAnchors()
  local names = {}
  for name in pairs(anchors) do
    table.insert(names, name)
  end
  table.sort(names)
  local snapshot = {}
  local parts = {}
  for _, name in ipairs(names) do
    local anchor = anchors[name]
    local snap = {
      x = anchor.x, y = anchor.y, w = anchor.w, h = anchor.h,
      score = anchor.score, depth = anchor.depth or 0,
      motion = anchor.motion or "after",
    }
    if anchor.switchAt ~= nil then
      snap.switchAt = anchor.switchAt
    end
    if anchor.durationMs ~= nil then
      snap.durationMs = anchor.durationMs
    end
    snapshot[name] = snap
    table.insert(parts, string.format(
      "%s:%.4f,%.4f,%.4f,%.4f:%s:%s:%s", name, anchor.x, anchor.y, anchor.w, anchor.h,
      anchor.motion or "after", tostring(anchor.switchAt or 0), tostring(anchor.durationMs or 0)
    ))
  end
  local signature = table.concat(parts, ";")
  if signature == publishedSignature then
    return
  end
  publishedSignature = signature
  noctalia.state.set("clock_anchors", snapshot)
end

local function clearAnchors()
  if next(anchors) == nil then
    return
  end
  anchors = {}
  publishAnchors()
end

local function clearAnchorFor(name)
  pendingAnchors[name] = nil
  switchAt[name] = nil
  switchDuration[name] = nil
  if anchors[name] == nil then
    return
  end
  anchors[name] = nil
  publishAnchors()
end

-- Per-wallpaper placement cache (content-hash buckets) ----------------------
-- Each wallpaper's anchor variants live in cache/placements/<sha256>.json:
-- {version=2, hash=..., path=..., updatedAt=..., variants={[variantKey]=anchor}}.
-- Wallpaper identity is the file content SHA-256, so renamed files and
-- same-named different wallpapers map correctly. precompute.py writes this
-- same format for incremental batch precomputation.

local function placementFilePath(hash)
  local base = noctalia.pluginDataDir()
  if not base then
    return nil
  end
  return base .. "/cache/placements/" .. sanitizeName(tostring(hash)) .. ".json"
end

local function readPlacementDoc(hash)
  local file = placementFilePath(hash)
  if not file or type(noctalia.readFile) ~= "function" then
    return nil
  end
  local okRead, raw = pcall(noctalia.readFile, file)
  if not okRead or type(raw) ~= "string" or raw == "" then
    return nil
  end
  if type(noctalia.json) ~= "table" or type(noctalia.json.decode) ~= "function" then
    return nil
  end
  local ok, decoded = pcall(noctalia.json.decode, raw)
  if ok and type(decoded) == "table" and tonumber(decoded.version) == CACHE_VERSION
      and type(decoded.variants) == "table" then
    return decoded
  end
  return nil
end

local function decodeAnchorEntry(entry)
  if type(entry) ~= "table" then
    return nil
  end
  local x, y, w, h = tonumber(entry.x), tonumber(entry.y), tonumber(entry.w), tonumber(entry.h)
  if not (x and y and w and h) then
    return nil
  end
  return {
    x = x, y = y, w = w, h = h,
    score = tonumber(entry.score) or 0,
    energy = tonumber(entry.energy) or 0,
    depth = tonumber(entry.depth) or 0,
    subject = tonumber(entry.subject) or 0,
  }
end

local function getCachedAnchor(hash, variantKey)
  local doc = readPlacementDoc(hash)
  if not doc then
    return nil
  end
  return decodeAnchorEntry(doc.variants[variantKey])
end

-- Manual overrides ----------------------------------------------------------
-- <data-dir>/manual-positions.json:
-- { version = 1, positions = { [sha256] = { x = 0..1, y = 0..1, ... } } }.
-- Written by set_position.py; re-read when its file stamp changes so changes
-- apply without restarting the plugin. Manual entries override auto placement
-- and do not require the saliency model or precomputed cache.
local function manualPositionsPath()
  local base = noctalia.pluginDataDir()
  if not base then
    return nil
  end
  return base .. "/manual-positions.json"
end

local function loadManualPositions()
  local file = manualPositionsPath()
  if not file then
    manualCache = { stamp = "", positions = {} }
    return manualCache.positions, manualCache.stamp
  end
  local stamp = fileSignatureFor(file)
  if manualCache.stamp == stamp then
    return manualCache.positions, stamp
  end
  local positions = {}
  if stamp ~= "" and type(noctalia.readFile) == "function"
      and type(noctalia.json) == "table" and type(noctalia.json.decode) == "function" then
    local okRead, raw = pcall(noctalia.readFile, file)
    if okRead and type(raw) == "string" and raw ~= "" then
      local ok, doc = pcall(noctalia.json.decode, raw)
      if ok and type(doc) == "table" and type(doc.positions) == "table" then
        for hash, entry in pairs(doc.positions) do
          if type(hash) == "string" and type(entry) == "table" then
            local x, y = tonumber(entry.x), tonumber(entry.y)
            if x ~= nil and y ~= nil then
              positions[string.lower(hash)] = {
                x = math.max(0, math.min(1, x)),
                y = math.max(0, math.min(1, y)),
              }
            end
          end
        end
      end
    end
  end
  manualCache = { stamp = stamp, positions = positions }
  return positions, stamp
end

local function rememberAnchor(hash, variantKey, anchor, path)
  local file = placementFilePath(hash)
  if not file or type(noctalia.writeFile) ~= "function" then
    return
  end
  if type(noctalia.json) ~= "table" or type(noctalia.json.encode) ~= "function" then
    return
  end
  local base = noctalia.pluginDataDir()
  if base and type(noctalia.mkdirAll) == "function" then
    noctalia.mkdirAll(base .. "/cache/placements")
  end
  local doc = readPlacementDoc(hash) or { version = CACHE_VERSION, hash = hash, variants = {} }
  doc.version = CACHE_VERSION
  doc.hash = hash
  doc.path = path or ""
  local now = type(noctalia.nowMs) == "function" and noctalia.nowMs() or 0
  doc.updatedAt = now
  doc.variants = type(doc.variants) == "table" and doc.variants or {}
  doc.variants[variantKey] = {
    x = anchor.x, y = anchor.y, w = anchor.w, h = anchor.h,
    score = anchor.score or 0,
    energy = anchor.energy or 0,
    depth = anchor.depth or 0,
    subject = anchor.subject or 0,
    savedAt = now,
  }
  -- Keep per-wallpaper variant growth bounded when settings change often.
  local count, oldestKey, oldestSaved = 0, nil, math.huge
  for key, value in pairs(doc.variants) do
    count = count + 1
    local saved = tonumber(value.savedAt) or 0
    if saved < oldestSaved then
      oldestSaved = saved
      oldestKey = key
    end
  end
  if count > 64 and oldestKey ~= nil then
    doc.variants[oldestKey] = nil
  end
  local okEncoded, encoded = pcall(noctalia.json.encode, doc)
  if not okEncoded or type(encoded) ~= "string" then
    return
  end
  pcall(noctalia.writeFile, file, encoded .. "\n")
end

-- Depth model helpers -------------------------------------------------------

local function depthPaths()
  if depthHelperPath == nil then
    local pluginDir = nil
    if type(noctalia.pluginDir) == "function" then
      local ok, value = pcall(noctalia.pluginDir)
      if ok and type(value) == "string" and value ~= "" then
        pluginDir = value
      end
    end
    depthHelperPath = pluginDir and (pluginDir .. "/depth_helper.py") or ""
  end
  if depthOperationPath == nil then
    local base = noctalia.pluginDataDir()
    if base then
      depthOperationPath = base .. "/setup-operation.json"
    else
      depthOperationPath = ""
    end
  end
  return depthHelperPath, depthOperationPath
end

local function parseHashOutput(result, fromSha256sum)
  if not result or result.exitCode ~= 0 or type(result.stdout) ~= "string" then
    return nil
  end
  if fromSha256sum then
    local value = string.match(result.stdout, "^(%x+)")
    if value and #value == 64 then
      return string.lower(value)
    end
    return nil
  end
  if type(noctalia.json) ~= "table" or type(noctalia.json.decode) ~= "function" then
    return nil
  end
  local ok, decoded = pcall(noctalia.json.decode, result.stdout)
  if ok and type(decoded) == "table" and type(decoded.hash) == "string"
      and #decoded.hash == 64 then
    return string.lower(decoded.hash)
  end
  return nil
end

local function startHash(name, path, stamp)
  local helper = depthPaths()
  local base = noctalia.pluginDataDir()
  local argv = nil
  local fromSha256sum = false
  if helper ~= "" and hasCommand("python3") then
    argv = { "python3", helper, "--data-dir", base or "", "hash", "--file", path }
  elseif hasCommand("sha256sum") then
    argv = { "sha256sum", path }
    fromSha256sum = true
  else
    return false
  end
  hashJobs[name] = { stamp = stamp, path = path }
  local launched = noctalia.runAsync(argv, function(result)
    local job = hashJobs[name]
    if not job or job.stamp ~= stamp then
      return
    end
    hashJobs[name] = nil
    local hash = parseHashOutput(result, fromSha256sum)
    if hash == nil then
      hash = "path-" .. sanitizeName(path) .. "-" .. sanitizeName(stamp)
      noctalia.log("empty-area-clock: wallpaper hash failed for " .. path .. "; using path-based key")
    end
    hashCache[path] = { stamp = stamp, hash = hash }
  end, HASH_TIMEOUT_MS)
  if launched == false then
    hashJobs[name] = nil
    return false
  end
  return true
end

local function tr(key, fallback, subst)
  if type(noctalia.tr) == "function" then
    local ok, value
    if subst ~= nil then
      ok, value = pcall(noctalia.tr, key, subst)
    else
      ok, value = pcall(noctalia.tr, key)
    end
    if ok and type(value) == "string" and value ~= key then
      return value
    end
  end
  return fallback or key
end

local function notify(title, body, isError)
  if isError and type(noctalia.notifyError) == "function" then
    pcall(noctalia.notifyError, title, body)
  elseif type(noctalia.notify) == "function" then
    pcall(noctalia.notify, title, body)
  end
end

local function readOperation()
  local _, operationPath = depthPaths()
  if operationPath == "" or type(noctalia.readFile) ~= "function" then
    return nil
  end
  local raw = noctalia.readFile(operationPath)
  if type(raw) ~= "string" or raw == "" then
    return nil
  end
  if type(noctalia.json) ~= "table" or type(noctalia.json.decode) ~= "function" then
    return nil
  end
  local ok, decoded = pcall(noctalia.json.decode, raw)
  if ok and type(decoded) == "table" then
    return decoded
  end
  return nil
end

local function setDepthReady(ready)
  if ready == depthReady then
    return
  end
  depthReady = ready
end

local function startDepthStatus()
  if depthStatusInFlight then
    return
  end
  local helper = depthPaths()
  local base = noctalia.pluginDataDir()
  if helper == "" or not base then
    depthChecked = true
    setDepthReady(false)
    return
  end
  if not hasCommand("python3") then
    depthChecked = true
    depthSetupAttempted = true
    setDepthReady(false)
    if not depthUnavailableWarned then
      depthUnavailableWarned = true
      noctalia.log("empty-area-clock: python3 not found; subject avoidance disabled")
    end
    return
  end
  depthStatusInFlight = true
  local launched = noctalia.runAsync({
    "python3", helper, "--data-dir", base, "status",
  }, function(result)
    depthStatusInFlight = false
    local ready = false
    if result and result.exitCode == 0 and type(result.stdout) == "string"
        and type(noctalia.json) == "table" and type(noctalia.json.decode) == "function" then
      local ok, decoded = pcall(noctalia.json.decode, result.stdout)
      if ok and type(decoded) == "table" and decoded.ready == true then
        ready = true
      end
    end
    depthChecked = true
    setDepthReady(ready)
    if ready and depthSetupNotifyPending then
      depthSetupNotifyPending = false
      noctalia.log("empty-area-clock: depth model ready; subject avoidance active")
      notify(
        "Cookie Clock",
        tr("service.depth_setup_ready", "ISNet-Anime model ready; the clock now avoids saliency subjects.")
      )
    end
  end, 15000)
  if launched == false then
    depthStatusInFlight = false
    depthChecked = true
    setDepthReady(false)
  end
end

local function startDepthSetup()
  if depthSetupBusy then
    return
  end
  local helper = depthPaths()
  local base = noctalia.pluginDataDir()
  if helper == "" or not base or not hasCommand("python3") then
    depthChecked = true
    depthSetupAttempted = true
    setDepthReady(false)
    return
  end
  depthSetupBusy = true
  depthSetupAttempted = true
  depthSetupStartedAt = noctalia.nowMs()
  depthSetupNotifyPending = true
  notify(
    "Cookie Clock",
    tr(
      "service.depth_setup_started",
      "Downloading the ~176 MB ISNet-Anime model to avoid wallpaper subjects. The clock keeps working meanwhile."
    )
  )
  -- Detached process: progress is written to setup-operation.json and polled.
  local launched = noctalia.runAsync({ "python3", helper, "--data-dir", base, "setup" })
  if launched == false then
    depthSetupBusy = false
    depthSetupNotifyPending = false
    depthChecked = true
    setDepthReady(false)
    if not depthErrorNotified then
      depthErrorNotified = true
      noctalia.log("empty-area-clock: failed to launch depth model setup")
    end
  end
end

local function pollDepthSetup()
  if not depthSetupBusy then
    return
  end
  local now = noctalia.nowMs()
  if now - depthSetupStartedAt < SETUP_POLL_DELAY_MS then
    return
  end
  local operation = readOperation()
  if operation == nil then
    if now - depthSetupStartedAt < 10000 then
      return
    end
    operation = { state = "error", message = "setup did not start" }
  elseif operation.state == "starting" or operation.state == "running" then
    return
  end
  depthSetupBusy = false
  if operation.state == "ready" then
    depthChecked = false
    if not depthStatusInFlight then
      startDepthStatus()
    end
  else
    depthSetupNotifyPending = false
    depthChecked = true
    setDepthReady(false)
    local message = type(operation.message) == "string" and operation.message or "unknown error"
    if not depthErrorNotified then
      depthErrorNotified = true
      noctalia.log("empty-area-clock: depth model setup failed: " .. message)
      notify(
        "Cookie Clock",
        tr("service.depth_setup_failed", "Saliency model setup failed: {message}", { message = message }),
        true
      )
    end
  end
end

local depthInitChecked = false

local function initDepthState()
  if depthInitChecked then
    return
  end
  depthInitChecked = true
  local operation = readOperation()
  if type(operation) == "table" and (operation.state == "starting" or operation.state == "running") then
    local startedAt = tonumber(operation.startedAt) or 0
    local nowSeconds = noctalia.nowMs() / 1000
    if startedAt == 0 or nowSeconds - startedAt < 900 then
      -- Resume polling a setup that was started before a plugin reload.
      depthSetupBusy = true
      depthSetupAttempted = true
      depthSetupStartedAt = 0
      depthSetupNotifyPending = false
    end
  end
end

local function ensureDepth(config)
  if not config.enabled or not config.avoidSubjects or config.subjectWeight <= 0 then
    return
  end
  if depthReady or depthStatusInFlight or depthSetupBusy then
    return
  end
  if not depthChecked then
    startDepthStatus()
    return
  end
  if config.autoSetupDepth and not depthSetupAttempted then
    if isOffline() then
      if not depthOfflineWarned then
        depthOfflineWarned = true
        noctalia.log("empty-area-clock: shell offline; skipping depth model setup")
      end
      return
    end
    startDepthSetup()
  end
end

-- Sampling and placement ----------------------------------------------------

local function publishAnchor(name, anchor)
  anchors[name] = anchor
  publishAnchors()
  noctalia.log(string.format(
    "empty-area-clock: %s anchor %.3f,%.3f (window %.0f%%x%.0f%%, score %.2f, depth %.2f, fg %.2f)",
    name, anchor.x, anchor.y, anchor.w * 100, anchor.h * 100, anchor.score,
    anchor.depth or 0, anchor.subject or 0
  ))
end

local function completeAnchor(name, signature, hash, variantKey, path, anchor)
  rememberAnchor(hash, variantKey, anchor, path)
  local at = switchAt[name]
  local duration = switchDuration[name] or readTransitionDurationMs()
  if at ~= nil then
    local readyAt = at + duration
    if noctalia.nowMs() < readyAt then
      pendingAnchors[name] = {
        anchor = anchor,
        signature = signature,
        readyAt = readyAt,
      }
      return
    end
    switchAt[name] = nil
    switchDuration[name] = nil
  end
  pendingAnchors[name] = nil
  publishAnchor(name, decorateAnchor(anchor, "after"))
end

local function flushPendingAnchors()
  if next(pendingAnchors) == nil then
    return
  end
  local now = noctalia.nowMs()
  for name, pending in pairs(pendingAnchors) do
    if now >= pending.readyAt then
      pendingAnchors[name] = nil
      switchAt[name] = nil
      switchDuration[name] = nil
      if desiredKey[name] == pending.signature and analyzedKey[name] == pending.signature then
        publishAnchor(name, decorateAnchor(pending.anchor, "after"))
      end
    end
  end
end

-- Legacy fallback used only when python3/depth_helper.py is unavailable.
local function finalizeAnchor(
  name, raw, depthRaw, cols, rows, outW, outH, uiScale,
  clockSize, margin, fracW, fracH, subjectWeight
)
  return computeAnchor(
    raw, cols, rows, outW, outH, uiScale, clockSize, margin, fracW, fracH,
    depthRaw, subjectWeight / 100
  )
end

local function parseAnalyzerResult(result)
  if not result or result.exitCode ~= 0 or type(result.stdout) ~= "string" then
    return nil
  end
  if type(noctalia.json) ~= "table" or type(noctalia.json.decode) ~= "function" then
    return nil
  end
  local ok, decoded = pcall(noctalia.json.decode, result.stdout)
  if not ok or type(decoded) ~= "table" or decoded.ok ~= true then
    return nil
  end
  local x, y, w, h = tonumber(decoded.x), tonumber(decoded.y), tonumber(decoded.w), tonumber(decoded.h)
  if not (x and y and w and h) then
    return nil
  end
  return {
    x = x, y = y, w = w, h = h,
    score = tonumber(decoded.score) or 0,
    energy = tonumber(decoded.energy) or 0,
    depth = tonumber(decoded.depth) or 0,
    subject = tonumber(decoded.subject) or 0,
  }
end

-- Heavy placement scoring runs in depth_helper.py ("analyze", pure stdlib) so
-- the Luau async callback only parses a tiny JSON object and stays far below
-- Noctalia's 25 ms callback CPU budget.
local function startAnalyze(
  name, signature, hash, variantKey, path, rgbTarget, depthTarget, useDepthNow,
  cols, rows, outW, outH, uiScale, clockSize, margin, fracW, fracH, subjectWeight,
  darknessWeight
)
  local helper = depthPaths()
  local base = noctalia.pluginDataDir()
  if helper == "" or not base then
    jobs[name] = nil
    return
  end
  local argv = {
    "python3", helper, "--data-dir", base, "analyze",
    "--rgb", rgbTarget,
    "--cols", tostring(cols),
    "--rows", tostring(rows),
    "--out-width", tostring(outW),
    "--out-height", tostring(outH),
    "--ui-scale", string.format("%.6f", uiScale),
    "--clock-size", tostring(clockSize),
    "--margin", tostring(margin),
    "--frac-w", tostring(fracW),
    "--frac-h", tostring(fracH),
    "--weight", string.format("%.4f", subjectWeight / 100),
    "--dark-weight", string.format("%.4f", (darknessWeight or 15) / 100),
  }
  if useDepthNow and depthTarget ~= nil then
    table.insert(argv, "--depth")
    table.insert(argv, depthTarget)
  end
  jobs[name] = { busy = true, key = signature, stage = "analyze" }
  local launched = noctalia.runAsync(argv, function(result)
    local job = jobs[name]
    if not job or job.key ~= signature then
      removeTempFile(rgbTarget)
      removeTempFile(depthTarget)
      return
    end
    jobs[name] = nil
    removeTempFile(rgbTarget)
    removeTempFile(depthTarget)
    if desiredKey[name] ~= signature then
      return
    end
    local anchor = parseAnalyzerResult(result)
    if anchor == nil then
      local failure = analyzeFailures[name]
      if failure == nil or failure.key ~= signature then
        failure = { key = signature, count = 0 }
        analyzeFailures[name] = failure
      end
      failure.count = failure.count + 1
      noctalia.log("empty-area-clock: placement analysis failed for " .. path .. " (" .. name .. ")")
      if failure.count >= 2 then
        analyzedKey[name] = signature
      end
      return
    end
    analyzeFailures[name] = nil
    analyzedKey[name] = signature
    completeAnchor(name, signature, hash, variantKey, path, anchor)
  end, 20000)
  if launched == false then
    jobs[name] = nil
    removeTempFile(rgbTarget)
    removeTempFile(depthTarget)
  end
end

local function startSampling(
  name, path, outW, outH, signature, hash, variantKey, cols, rows, fillMode,
  clockSize, margin, fracW, fracH, uiScale, useDepth, subjectWeight, darknessWeight
)
  local tool = pickTool(path)
  if tool == nil then
    analyzedKey[name] = signature
    clearAnchorFor(name)
    if not toolWarned then
      toolWarned = true
      noctalia.log("empty-area-clock: install ImageMagick (magick/convert) or ffmpeg for automatic placement")
    end
    return
  end
  local base = noctalia.pluginDataDir()
  if not base then
    analyzedKey[name] = signature
    clearAnchorFor(name)
    if not dataDirWarned then
      dataDirWarned = true
      noctalia.log("empty-area-clock: plugin data directory is unavailable")
    end
    return
  end
  noctalia.mkdirAll(base)
  jobSerial = jobSerial + 1
  local token = tempSession .. "-" .. tostring(jobSerial)
  local target = base .. "/wallpaper-" .. sanitizeName(name) .. "-" .. token .. ".rgb"
  local depthTarget = base .. "/depth-" .. sanitizeName(name) .. "-" .. token .. ".raw"
  local argv = buildCommand(tool, path, cols, rows, fillMode, target)
  local helper = depthPaths()
  local canAnalyze = helper ~= "" and hasCommand("python3")
  jobs[name] = { busy = true, key = signature, stage = "rgb" }
  local launched = noctalia.runAsync(argv, function(result)
    local job = jobs[name]
    if not job or job.key ~= signature then
      removeTempFile(target)
      return
    end
    if desiredKey[name] ~= signature then
      jobs[name] = nil
      removeTempFile(target)
      return
    end
    if not result or result.exitCode ~= 0 then
      jobs[name] = nil
      removeTempFile(target)
      analyzedKey[name] = signature
      clearAnchorFor(name)
      noctalia.log("empty-area-clock: wallpaper sampling failed for " .. path .. " (" .. name .. ")")
      return
    end

    if not canAnalyze then
      local raw = noctalia.readFile(target)
      removeTempFile(target)
      if type(raw) ~= "string" or #raw < cols * rows * 3 then
        jobs[name] = nil
        analyzedKey[name] = signature
        clearAnchorFor(name)
        noctalia.log("empty-area-clock: wallpaper sample too short for " .. path .. " (" .. name .. ")")
        return
      end
      jobs[name] = nil
      local anchor = finalizeAnchor(
        name, raw, nil, cols, rows, outW, outH, uiScale,
        clockSize, margin, fracW, fracH, subjectWeight
      )
      analyzedKey[name] = signature
      completeAnchor(name, signature, hash, variantKey, path, anchor)
      return
    end

    if not useDepth then
      startAnalyze(
        name, signature, hash, variantKey, path, target, nil, false,
        cols, rows, outW, outH, uiScale, clockSize, margin, fracW, fracH, subjectWeight,
        darknessWeight
      )
      return
    end

    job.stage = "depth"
    local depthLaunched = noctalia.runAsync({
      "python3", helper, "--data-dir", base, "sample",
      "--wallpaper", path,
      "--width", tostring(cols),
      "--height", tostring(rows),
      "--fill-mode", fillMode,
      "--output", depthTarget,
    }, function(depthResult)
      local current = jobs[name]
      if not current or current.key ~= signature then
        removeTempFile(target)
        removeTempFile(depthTarget)
        return
      end
      if desiredKey[name] ~= signature then
        jobs[name] = nil
        removeTempFile(target)
        removeTempFile(depthTarget)
        return
      end
      local depthOK = depthResult ~= nil and depthResult.exitCode == 0
      if not depthOK then
        noctalia.log("empty-area-clock: depth sampling failed for " .. path .. " (" .. name .. "); using gradient only")
      end
      startAnalyze(
        name, signature, hash, variantKey, path, target, depthTarget, depthOK,
        cols, rows, outW, outH, uiScale, clockSize, margin, fracW, fracH, subjectWeight,
        darknessWeight
      )
    end, 60000)
    if depthLaunched == false then
      startAnalyze(
        name, signature, hash, variantKey, path, target, nil, false,
        cols, rows, outW, outH, uiScale, clockSize, margin, fracW, fracH, subjectWeight,
        darknessWeight
      )
    end
  end)
  if launched == false then
    -- Host queue full and no callback will arrive; retry on a later scan.
    jobs[name] = nil
    removeTempFile(target)
  end
end

local function scanOutputs(config)
  config = config or readConfig()
  local outputs = listOutputs()
  local present = {}
  for _, output in ipairs(outputs) do
    if output.name then
      present[output.name] = true
    end
  end

  local removed = false
  for name in pairs(anchors) do
    if not present[name] then
      anchors[name] = nil
      removed = true
    end
  end
  if removed then
    publishAnchors()
  end
  for name in pairs(analyzedKey) do
    if not present[name] then
      analyzedKey[name] = nil
    end
  end
  for name in pairs(desiredKey) do
    if not present[name] then
      desiredKey[name] = nil
    end
  end
  for name in pairs(analyzeFailures) do
    if not present[name] then
      analyzeFailures[name] = nil
    end
  end
  for name in pairs(wallpaperStamp) do
    if not present[name] then
      wallpaperStamp[name] = nil
    end
  end
  for name in pairs(switchAt) do
    if not present[name] then
      switchAt[name] = nil
    end
  end
  for name in pairs(switchDuration) do
    if not present[name] then
      switchDuration[name] = nil
    end
  end
  for name in pairs(pendingAnchors) do
    if not present[name] then
      pendingAnchors[name] = nil
    end
  end
  for name in pairs(hashJobs) do
    if not present[name] then
      hashJobs[name] = nil
    end
  end

  if not config.enabled then
    for name in pairs(analyzedKey) do
      analyzedKey[name] = nil
    end
    desiredKey = {}
    wallpaperStamp = {}
    switchAt = {}
    switchDuration = {}
    pendingAnchors = {}
    hashJobs = {}
    clearAnchors()
    return
  end

  if config.avoidSubjects and config.subjectWeight > 0 and not depthReady and depthStatusInFlight then
    -- Wait for the startup/status probe so we don't publish a gradient-only
    -- anchor that would immediately be replaced by the depth-aware one.
    return
  end

  local uiScale = readUiScale()
  local fillMode = readFillMode()
  local useDepth = config.avoidSubjects and config.subjectWeight > 0 and depthReady
  local depthTag = useDepth and "d" or "g"
  local manualPositions, manualStamp = loadManualPositions()
  for _, output in ipairs(outputs) do
    local name = output.name
    if name then
      local outW = tonumber(output.width) or 0
      local outH = tonumber(output.height) or 0
      local path = wallpaperPathFor(name)
      if path == "" or outW <= 0 or outH <= 0 then
        desiredKey[name] = nil
        analyzedKey[name] = nil
        wallpaperStamp[name] = nil
        hashJobs[name] = nil
        clearAnchorFor(name)
      else
        local fileSig = fileSignatureFor(path)
        local stamp = path .. "|" .. fileSig
        local prevStamp = wallpaperStamp[name]
        if prevStamp == nil then
          switchAt[name] = nil
          switchDuration[name] = nil
        elseif prevStamp ~= stamp then
          switchAt[name] = noctalia.nowMs()
          switchDuration[name] = readTransitionDurationMs()
          pendingAnchors[name] = nil
          analyzedKey[name] = nil
          desiredKey[name] = nil
          jobs[name] = nil
          hashJobs[name] = nil
          analyzeFailures[name] = nil
        end
        wallpaperStamp[name] = stamp

        local hash = nil
        local cachedHash = hashCache[path]
        if cachedHash ~= nil and cachedHash.stamp == stamp then
          hash = cachedHash.hash
        else
          local hj = hashJobs[name]
          if hj == nil or hj.stamp ~= stamp then
            local started = startHash(name, path, stamp)
            if not started then
              hash = "path-" .. sanitizeName(path) .. "-" .. sanitizeName(stamp)
              hashCache[path] = { stamp = stamp, hash = hash }
            end
          end
        end

        if hash ~= nil then
          local manual = manualPositions[string.lower(tostring(hash))]
          if manual ~= nil then
            local signature = table.concat({
              "manual",
              tostring(hash),
              tostring(manualStamp),
              tostring(outW),
              tostring(outH),
              string.format("%.4f", uiScale),
              tostring(config.clockSize),
            }, "|")
            desiredKey[name] = signature
            if analyzedKey[name] ~= signature then
              jobs[name] = nil
              analyzeFailures[name] = nil
              analyzedKey[name] = signature
              local anchor = {
                x = manual.x,
                y = manual.y,
                w = math.max(0, math.min(1, (config.clockSize * uiScale) / math.max(1, outW))),
                h = math.max(0, math.min(1, (config.clockSize * uiScale) / math.max(1, outH))),
                score = 0, energy = 0, depth = 0, subject = 0,
              }
              local at = switchAt[name]
              if at ~= nil then
                local duration = switchDuration[name] or readTransitionDurationMs()
                switchAt[name] = nil
                switchDuration[name] = nil
                pendingAnchors[name] = nil
                publishAnchor(name, decorateAnchor(anchor, "sync", at, duration))
              else
                pendingAnchors[name] = nil
                publishAnchor(name, decorateAnchor(anchor, "after"))
              end
            end
          else
          local variantKey = table.concat({
            tostring(PLACEMENT_ALGO_VERSION),
            tostring(outW),
            tostring(outH),
            tostring(config.clockSize),
            tostring(config.margin),
            tostring(config.fracW),
            tostring(config.fracH),
            tostring(config.sampleColumns),
            string.format("%.4f", uiScale),
            fillMode,
            tostring(config.subjectWeight),
            tostring(config.darknessWeight),
            depthTag,
          }, "|")
          local signature = hash .. "|" .. variantKey
          desiredKey[name] = signature
          if analyzedKey[name] ~= signature then
            local cached = getCachedAnchor(hash, variantKey)
            if cached ~= nil then
              jobs[name] = nil
              analyzeFailures[name] = nil
              analyzedKey[name] = signature
              local at = switchAt[name]
              if at ~= nil then
                local duration = switchDuration[name] or readTransitionDurationMs()
                switchAt[name] = nil
                switchDuration[name] = nil
                pendingAnchors[name] = nil
                publishAnchor(name, decorateAnchor(cached, "sync", at, duration))
              else
                publishAnchor(name, decorateAnchor(cached, "after"))
              end
            else
              local job = jobs[name]
              if not (job and job.busy) then
                local cols, rows = sampleDimensions(outW, outH, config.sampleColumns)
                startSampling(
                  name, path, outW, outH, signature, hash, variantKey, cols, rows, fillMode,
                  config.clockSize, config.margin, config.fracW, config.fracH, uiScale,
                  useDepth, config.subjectWeight, config.darknessWeight
                )
              end
            end
          end
          end
        else
          desiredKey[name] = nil
        end
      end
    end
  end
  flushPendingAnchors()
end

local function precomputeNowMs()
  if type(noctalia.nowMs) == "function" then
    local ok, value = pcall(noctalia.nowMs)
    if ok and type(value) == "number" then
      return value
    end
  end
  return os.time() * 1000
end

local function serviceFileExists(path)
  if type(noctalia.fileExists) ~= "function" then
    return false
  end
  local ok, value = pcall(noctalia.fileExists, path)
  return ok and value == true
end

local function precomputePaths()
  local base = nil
  if type(noctalia.pluginDataDir) == "function" then
    local ok, value = pcall(noctalia.pluginDataDir)
    if ok and type(value) == "string" and value ~= "" then
      base = value
    end
  end
  if not base then
    return nil
  end
  return base, base .. "/cache/precompute.pid", base .. "/cache/precompute.status", base .. "/precompute.log"
end

local function publishPrecomputeStatus(status)
  if type(noctalia.state) ~= "table" or type(noctalia.state.set) ~= "function" then
    return
  end
  local key = string.format(
    "%s|%s|%s|%s",
    tostring(status.running), tostring(status.exitCode), tostring(status.message), tostring(status.startedAt)
  )
  if key == precomputeStatusKey then
    return
  end
  precomputeStatusKey = key
  pcall(noctalia.state.set, "precompute_status", status)
end

local function lastLogLine(path)
  if type(noctalia.readFile) ~= "function" then
    return ""
  end
  local ok, raw = pcall(noctalia.readFile, path)
  if not ok or type(raw) ~= "string" then
    return ""
  end
  local last = nil
  for line in string.gmatch(raw, "[^\r\n]+") do
    last = line
  end
  if last == nil then
    return ""
  end
  if #last > 300 then
    last = string.sub(last, -300)
  end
  return last
end

local function startPrecompute()
  if precomputeRunning then
    notify("Cookie Clock", tr("precompute.already_body", "Precompute is already running."))
    return
  end
  local base, pidPath, statusPath, logPath = precomputePaths()
  local pluginDir = nil
  if type(noctalia.pluginDir) == "function" then
    local ok, value = pcall(noctalia.pluginDir)
    if ok and type(value) == "string" and value ~= "" then
      pluginDir = value
    end
  end
  if not base or not pluginDir or not hasCommand("python3") then
    local message = tr("precompute.unavailable", "Plugin data directory or python3 is unavailable.")
    notify("Cookie Clock", message, true)
    publishPrecomputeStatus({ running = false, message = message, finishedAt = precomputeNowMs() })
    return
  end
  if type(noctalia.mkdirAll) == "function" then
    pcall(noctalia.mkdirAll, base .. "/cache")
  end
  removeTempFile(pidPath)
  removeTempFile(statusPath)
  local script = pluginDir .. "/precompute.py"
  local command = 'pid="$1"; status="$2"; log="$3"; data="$4"; script="$5"; '
    .. 'printf "%s\\n" "$$" > "$pid"; '
    .. 'python3 "$script" --data-dir "$data" > "$log" 2>&1; rc=$?; '
    .. 'rm -f "$pid"; printf "%s\\n" "$rc" > "$status"'
  local launched = noctalia.runAsync({
    "/bin/sh", "-c", command,
    "empty-area-clock-precompute", pidPath, statusPath, logPath, base, script,
  })
  if not launched then
    local message = tr("precompute.launch_failed", "Could not start precompute.py.")
    notify("Cookie Clock", message, true)
    publishPrecomputeStatus({ running = false, message = message, finishedAt = precomputeNowMs() })
    return
  end
  precomputeRunning = true
  precomputeStartedAt = precomputeNowMs()
  precomputePidMissingAt = nil
  publishPrecomputeStatus({ running = true, startedAt = precomputeStartedAt })
  notify(
    tr("precompute.started_title", "Wallpaper position precompute"),
    tr("precompute.started_body", "Calculating positions for all wallpapers in the background.")
  )
end

local function pollPrecompute()
  if type(noctalia.state) == "table" and type(noctalia.state.get) == "function" then
    local ok, request = pcall(noctalia.state.get, "precompute_request")
    if ok and type(request) == "table" and request.id ~= nil and request.id ~= precomputeLastRequest then
      precomputeLastRequest = request.id
      if precomputeRunning then
        notify("Cookie Clock", tr("precompute.already_body", "Precompute is already running."))
      else
        startPrecompute()
      end
    end
  end
  local base, pidPath, statusPath, logPath = precomputePaths()
  if not base then
    return
  end
  if not precomputeInitDone then
    precomputeInitDone = true
    precomputeRunning = serviceFileExists(pidPath)
    if precomputeRunning then
      precomputeStartedAt = precomputeNowMs()
    else
      removeTempFile(statusPath)
    end
    publishPrecomputeStatus({ running = precomputeRunning, startedAt = precomputeRunning and precomputeStartedAt or nil })
  end
  if not precomputeRunning then
    return
  end
  if serviceFileExists(statusPath) then
    local code = nil
    if type(noctalia.readFile) == "function" then
      local ok, raw = pcall(noctalia.readFile, statusPath)
      if ok and type(raw) == "string" then
        code = tonumber(string.match(raw, "%-?%d+"))
      end
    end
    local summary = lastLogLine(logPath)
    removeTempFile(statusPath)
    precomputeRunning = false
    precomputePidMissingAt = nil
    if code == 0 then
      notify(
        tr("precompute.done_title", "Wallpaper positions ready"),
        tr("precompute.done_body", "{summary}", { summary = summary })
      )
    else
      notify(
        tr("precompute.failed_title", "Wallpaper precompute failed"),
        tr("precompute.failed_body", "Exit code {code}: {summary}", {
          code = tostring(code or "?"), summary = summary,
        }),
        true
      )
    end
    publishPrecomputeStatus({
      running = false,
      exitCode = code,
      message = summary,
      finishedAt = precomputeNowMs(),
    })
    return
  end
  if serviceFileExists(pidPath) then
    precomputePidMissingAt = nil
    return
  end
  local now = precomputeNowMs()
  if now - precomputeStartedAt > 1500 then
    if precomputePidMissingAt == nil then
      precomputePidMissingAt = now
    elseif now - precomputePidMissingAt > 1500 then
      precomputeRunning = false
      precomputePidMissingAt = nil
      local message = tr("precompute.launch_failed", "Could not start precompute.py.")
      notify(tr("precompute.failed_title", "Wallpaper precompute failed"), message, true)
      publishPrecomputeStatus({ running = false, message = message, finishedAt = now })
    end
  end
end

local function syncLayerVisibility()
  local enabled = noctalia.getConfig("enabled") ~= false
  if enabled == layerVisible then
    return
  end
  layerVisible = enabled
  if type(noctalia.layer) ~= "table" then
    return
  end
  if enabled and type(noctalia.layer.show) == "function" then
    noctalia.layer.show("clock")
  elseif not enabled and type(noctalia.layer.hide) == "function" then
    noctalia.layer.hide("clock")
  end
end

local intervalSet = false

function onIpc(event, _payload)
  if type(noctalia.layer) ~= "table" then
    return
  end
  if event == "edit" or event == "adjust" then
    if type(noctalia.layer.show) == "function" then
      noctalia.layer.show("editor")
    end
  elseif event == "close" or event == "close-edit" then
    if type(noctalia.layer.hide) == "function" then
      noctalia.layer.hide("editor")
    end
  elseif event == "precompute" or event == "precompute-all" then
    startPrecompute()
  end
end

function update()
  if not intervalSet then
    intervalSet = true
    noctalia.setUpdateInterval(SERVICE_UPDATE_INTERVAL_MS)
  end
  local config = readConfig()
  if lastAvoidSubjects == nil then
    lastAvoidSubjects = config.avoidSubjects
  end
  if lastAutoSetupDepth == nil then
    lastAutoSetupDepth = config.autoSetupDepth
  end
  syncLayerVisibility()
  pollPrecompute()
  initDepthState()
  pollDepthSetup()
  ensureDepth(config)
  scanOutputs(config)
end

function onOutputsChanged()
  local config = readConfig()
  pollDepthSetup()
  ensureDepth(config)
  scanOutputs(config)
end

function onConfigChanged()
  local config = readConfig()
  local retryDepth = false
  if config.avoidSubjects ~= lastAvoidSubjects then
    lastAvoidSubjects = config.avoidSubjects
    if config.avoidSubjects and not depthReady then
      retryDepth = true
    end
  end
  if config.autoSetupDepth ~= lastAutoSetupDepth then
    lastAutoSetupDepth = config.autoSetupDepth
    if config.autoSetupDepth and config.avoidSubjects and not depthReady then
      retryDepth = true
    end
  end
  if retryDepth then
    depthChecked = false
    depthSetupAttempted = false
    depthErrorNotified = false
    depthSetupNotifyPending = false
  end
  syncLayerVisibility()
  pollPrecompute()
  initDepthState()
  pollDepthSetup()
  ensureDepth(config)
  scanOutputs(config)
end

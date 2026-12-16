--!nonstrict
-- Cookie Clock control panel opened from the status-bar widget.
-- Two actions: open the clock position editor, or precompute all wallpapers.

local panelOpen = false
local precomputeStatus = nil
local precomputeSeq = 0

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

local function requestPrecompute()
  if type(noctalia.state) ~= "table" or type(noctalia.state.set) ~= "function" then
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

local function render()
  local running = type(precomputeStatus) == "table" and precomputeStatus.running == true
  local detail = tr("panel.precompute_hint", "Computes positions incrementally for every wallpaper in the configured folder.")
  local progressRatio = nil
  if type(precomputeStatus) == "table" then
    if running then
      local done = math.max(0, math.floor(tonumber(precomputeStatus.done) or 0))
      local total = math.max(0, math.floor(tonumber(precomputeStatus.total) or 0))
      if total > 0 then
        done = math.min(done, total)
        progressRatio = math.max(0, math.min(1, done / total))
        local percent = math.floor(progressRatio * 100 + 0.5)
        detail = tr("panel.precompute_progress_detail", "Running precompute.py… {done}/{total} ({percent}%)", {
          done = tostring(done), total = tostring(total), percent = tostring(percent),
        })
        local current = type(precomputeStatus.current) == "string" and precomputeStatus.current or ""
        if current ~= "" then
          detail = detail .. " · " .. current
        end
      else
        detail = tr("panel.precompute_running_detail", "Running precompute.py in the background…")
      end
    elseif type(precomputeStatus.message) == "string" and precomputeStatus.message ~= "" then
      detail = precomputeStatus.message
    elseif precomputeStatus.exitCode ~= nil and precomputeStatus.exitCode ~= 0 then
      detail = string.format("%s %s", tr("panel.precompute_failed_detail", "Precompute failed:"), tostring(precomputeStatus.exitCode))
    end
  end

  local header = ui.row({ align = "center", gap = 8 }, {
    ui.glyph({ name = "clock-edit", size = 18, color = "primary" }),
    ui.label({
      text = tr("panel.title", "Cookie Clock"),
      fontSize = 16,
      fontWeight = "bold",
      color = "on_surface",
      flexGrow = 1,
    }),
    ui.button({ key = "close", glyph = "close", variant = "ghost", onClick = "onClosePanel" }),
  })

  local children = {
    header,
    ui.button({
      key = "adjust",
      text = tr("panel.adjust", "Adjust clock position"),
      glyph = "clock-edit",
      variant = "primary",
      onClick = "onAdjust",
    }),
    ui.button({
      key = "precompute",
      text = running and tr("precompute.running", "Precomputing positions…") or tr("precompute.label", "Precompute wallpaper positions"),
      glyph = "list-check",
      variant = "secondary",
      enabled = not running,
      onClick = "onPrecompute",
    }),
  }
  if progressRatio ~= nil then
    table.insert(children, ui.progress({
      key = "progress",
      progress = progressRatio,
      height = 6,
      radius = 3,
      fill = "primary",
      track = "on_surface/0.12",
    }))
  end
  table.insert(children, ui.label({
    text = detail,
    color = "on_surface_variant",
    fontSize = 12,
    wrap = true,
  }))
  panel.render(ui.column({ flexGrow = 1, gap = 12, align = "stretch" }, children))
end

function onOpen(_context)
  panelOpen = true
  precomputeStatus = noctalia.state.get("precompute_status")
  render()
end

function onClose()
  panelOpen = false
end

noctalia.state.watch("precompute_status", function(status)
  precomputeStatus = type(status) == "table" and status or nil
  if panelOpen then
    render()
  end
end)

function onClosePanel()
  panel.close()
end

function onAdjust()
  panel.close()
  if type(noctalia.layer) == "table" and type(noctalia.layer.show) == "function" then
    noctalia.layer.show("editor")
  end
end

function onPrecompute()
  if type(precomputeStatus) == "table" and precomputeStatus.running == true then
    return
  end
  requestPrecompute()
end

--!nonstrict
-- Status-bar widget that opens the Cookie Clock control panel.

local function tr(key, fallback)
  if type(noctalia.tr) == "function" then
    local ok, value = pcall(noctalia.tr, key)
    if ok and type(value) == "string" and value ~= key then
      return value
    end
  end
  return fallback or key
end

local running = false

local function applyStatus(status)
  running = type(status) == "table" and status.running == true
  barWidget.setGlyph(running and "loader" or "clock-edit")
  barWidget.setText(tr("widget.label", "Clock"))
  barWidget.setTooltip(tr(
    running and "precompute.running" or "widget.tooltip",
    running and "Precomputing positions…" or "Clock controls and wallpaper precompute"
  ))
end

applyStatus(noctalia.state.get("precompute_status"))
noctalia.state.watch("precompute_status", applyStatus)

function onClick()
  noctalia.togglePanel("icesheep/empty-area-clock:panel")
end

--!nonstrict
-- Control-center tile that starts the all-wallpaper precompute script.
-- The headless service owns the detached process and publishes status via
-- noctalia.state; this tile only sends a request and mirrors the status.

local function tr(key, fallback)
  if type(noctalia.tr) == "function" then
    local ok, value = pcall(noctalia.tr, key)
    if ok and type(value) == "string" and value ~= key then
      return value
    end
  end
  return fallback or key
end

local function applyStatus(status)
  local running = type(status) == "table" and status.running == true
  shortcut.setLabel(tr(
    running and "precompute.running" or "precompute.label",
    running and "Precomputing positions…" or "Precompute wallpaper positions"
  ))
  shortcut.setIcon(running and "loader" or "list-check")
  shortcut.setActive(running)
  shortcut.setEnabled(true)
end

applyStatus(noctalia.state.get("precompute_status"))
noctalia.state.watch("precompute_status", applyStatus)

local requestSeq = 0

function onClick()
  if type(noctalia.state) ~= "table" or type(noctalia.state.set) ~= "function" then
    return
  end
  requestSeq = requestSeq + 1
  local now = os.time()
  if type(noctalia.nowMs) == "function" then
    local ok, value = pcall(noctalia.nowMs)
    if ok and type(value) == "number" then
      now = math.floor(value)
    end
  end
  noctalia.state.set("precompute_request", { id = tostring(now) .. "-" .. tostring(requestSeq) })
end

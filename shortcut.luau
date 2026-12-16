--!nonstrict
-- Control-center tile that opens the full-screen clock position editor.

local function render()
  shortcut.setLabel(noctalia.tr("editor.open"))
  shortcut.setIcon("clock-edit")
end

render()

function onClick()
  noctalia.layer.show("editor")
end

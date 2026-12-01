-- Section dividers: every level-2 heading becomes a full-page divider slide with a big number.
local n = 0
function Header(h)
  if h.level == 2 then
    n = n + 1
    local title = pandoc.utils.stringify(h.content)
    local num = title:match("^(%d+)%.%s") or title:match("^(%d+)%s")
    if num then
      title = title:gsub("^%d+[%.%s]+", "")
    else
      local v, rest = title:match("^(%d+%.%d+%.%d+)%s*·%s*(.*)$")
      if v then num = v; title = rest else num = string.format("%02d", n) end
    end
    local html = string.format('<section class="divider"><div class="dnum%s">%s</div><div class="dtitle">%s</div><div class="dbar"></div></section>', (#num > 3 and " long" or ""), num, title)
    return pandoc.RawBlock('html', html)
  end
end

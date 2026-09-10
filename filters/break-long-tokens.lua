-- break-long-tokens.lua
--
-- Problem: Typst (and most PDF engines) will not break a line in the middle
-- of a single "word" -- so an article number like "AMB-2024-00123", a lot
-- number like "LOT-88213-A", or a date like "2026-03-14" is treated as one
-- unbreakable token. In a normal paragraph that's fine because there's
-- usually a neighbouring space to wrap at. Inside a narrow table column
-- there often isn't, so the token overflows the cell instead of wrapping.
--
-- Fix: inside TABLE CELLS ONLY, insert a zero-width space (U+200B) after
-- characters that are safe break points (- / _ . , : ), so the layout
-- engine has somewhere to wrap long codes/identifiers. Body text outside
-- tables is left untouched.
--
-- This runs on the parsed document tree (not raw text), so it can't
-- corrupt table syntax the way editing markdown source by hand can.

local breakable_chars = "[%-/_%.,:]"
local zws = "\226\128\139" -- UTF-8 for U+200B
-- Safety net for pathological tokens (long URLs, GUIDs, base64-ish blobs)
-- that contain NONE of the breakable characters above: force a break
-- opportunity every N characters so they can't blow out a column.
local FALLBACK_CHUNK = 12

local function insert_breaks(str)
  local out = {}
  local len = #str
  local since_break = 0
  local has_breakable = str:find(breakable_chars) ~= nil
  for i = 1, len do
    local c = str:sub(i, i)
    out[#out + 1] = c
    since_break = since_break + 1
    if c:match(breakable_chars) and i < len then
      out[#out + 1] = zws
      since_break = 0
    elseif not has_breakable and since_break >= FALLBACK_CHUNK and i < len then
      out[#out + 1] = zws
      since_break = 0
    end
  end
  return table.concat(out)
end

local function process_inlines(inlines)
  for i, el in ipairs(inlines) do
    if el.t == "Str" then
      inlines[i] = pandoc.Str(insert_breaks(el.text))
    end
  end
  return inlines
end

local in_table = 0

function Table(tbl)
  in_table = in_table + 1
  -- Walk every cell's block content and rewrite Str inlines within.
  local function walk_blocks(blocks)
    for _, blk in ipairs(blocks) do
      if blk.t == "Para" or blk.t == "Plain" then
        blk.content = process_inlines(blk.content)
      end
    end
    return blocks
  end

  local function walk_cells(cells)
    for _, cell in ipairs(cells) do
      cell.contents = walk_blocks(cell.contents)
    end
  end

  walk_cells(tbl.head.rows[1] and (function()
    for _, row in ipairs(tbl.head.rows) do walk_cells(row.cells) end
  end)() or {})

  for _, body in ipairs(tbl.bodies) do
    for _, row in ipairs(body.body) do
      walk_cells(row.cells)
    end
  end

  for _, row in ipairs(tbl.foot.rows) do
    walk_cells(row.cells)
  end

  in_table = in_table - 1
  return tbl
end

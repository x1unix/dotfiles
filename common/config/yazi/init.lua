-- To install typedefs, use:
-- ya pkg add yazi-rs/plugin:types

-- Sort keys of Entity's built-in row parts (from yazi-plugin/preset/components/entity.lua).
-- Parts are drawn left to right in ascending order.
local ORDER = {
	PADDING = 1000,
	ICON = 2000,
	PREFIX = 3000,
	NAME = 4000, -- "highlights", the file/dir name
	FOUND = 5000,
	SYMLINK = 6000,
}

-- Custom parts sit halfway between the built-in ones around them.
local BEFORE_ICON = (ORDER.PADDING + ORDER.ICON) // 2 -- 1500
local AFTER_NAME = (ORDER.NAME + ORDER.FOUND) // 2 -- 4500

-- one extra space before the name (after padding/icon, before prefix and name)
Entity:children_add(function()
	return " "
end, BEFORE_ICON)

-- one extra space right after the name (before the find counter and symlink target)
Entity:children_add(function()
	return " "
end, AFTER_NAME)

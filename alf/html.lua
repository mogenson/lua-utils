-- from https://riki.house/lua-html
local class = require("pl.class")

---@alias HtmlContent string|Html|table

---@class Html: pl.Class
---@field text? string
---@field class_of? fun(self: any, obj: any): boolean
---@operator call(string): Html
local Html = class()

local escape_subs = {
    ["&"] = "&amp;",
    ["<"] = "&lt;",
    [">"] = "&gt;",
    ['"'] = "&quot;",
    ["'"] = "&#39;",
}

---Escapes HTML special characters in a string.
---@param str string The string to escape.
---@return string The escaped string.
local function escape_html(str)
    return (str:gsub("([&<>\"'])", escape_subs))
end

---Writes multiple values into a table.
---@param t any[] The table to write to.
---@param ... any The values to insert into the table.
local function write(t, ...)
    local n = select('#', ...)
    for i = 1, n do
        table.insert(t, (select(i, ...)))
    end
end

---Creates a new Html object representing raw HTML text.
---@param text string The raw HTML text.
function Html:_init(text)
    assert(type(text) == "string", "Html expects a string")
    self.text = text
end

---Returns the string representation of the Html object.
---@return string The raw HTML text.
function Html:__tostring()
    return self.text
end

local void_elements = {
    area = true,
    base = true,
    br = true,
    col = true,
    embed = true,
    hr = true,
    img = true,
    input = true,
    link = true,
    meta = true,
    param = true,
    source = true,
    track = true,
    wbr = true,
}

---Comparator for HTML attributes to ensure stable output order.
---@param a any[] The first attribute pair {key, value}.
---@param b any[] The second attribute pair {key, value}.
---@return boolean True if a should come before b.
local function attr_cmp(a, b)
    return a[1] < b[1]
end

-- Elements whose content is raw text: the browser does not decode entities in them.
local raw_text_elements = {
    script = true,
    style = true,
}

---Recursively writes children elements into the parent element list.
---Strings and numbers are escaped, Html objects are written as they are, and
---tables are flattened. false and nil children are skipped.
---@param el any[] The parent element list (table of strings).
---@param def HtmlContent|number|boolean|nil The child definition(s).
---@param kind string The tag name of the parent element.
local function write_children(el, def, kind)
    if type(def) == "string" or type(def) == "number" then
        local text = tostring(def)
        if raw_text_elements[kind] then
            -- cannot be escaped, so it must not be able to close the element
            if text:lower():find("</" .. kind, 1, true) then
                error(("<%s> content must not contain '</%s'"):format(kind, kind), 0)
            end
            table.insert(el, text)
        else
            table.insert(el, escape_html(text))
        end
    elseif Html:class_of(def) then
        ---@cast def Html
        table.insert(el, tostring(def))
    elseif type(def) == "table" then
        ---@cast def any[]
        for _, child in ipairs(def) do
            write_children(el, child, kind)
        end
    end
end

---@class html
---@field [string] fun(def?: HtmlContent): Html
local html = {}
setmetatable(html --[[@as table]], html --[[@as metatable]])

---Creates an HTML element of a given kind with attributes and children.
---@param kind string The HTML tag name (e.g., "div", "span").
---@param def? HtmlContent The attributes and children of the element.
---@return Html The resulting Html object.
function html.Element(kind, def)
    ---@cast def table
    def = type(def) == "string" and { def } or def or {}

    -- false and nil leave the attribute out; true writes it without a value
    local attr = {} ---@type any[][]
    for k, v in pairs(def) do
        if type(k) == "string" and v ~= false then
            table.insert(attr, { (k:gsub("_", "-")), v })
        end
    end
    table.sort(attr, attr_cmp)

    -- open tag
    local el = { "<", kind }
    for _, a in ipairs(attr) do
        if a[2] == true then
            write(el, " ", a[1])
        else
            write(el, " ", a[1], '="', escape_html(tostring(a[2])), '"')
        end
    end
    table.insert(el, ">")

    if void_elements[kind] then
        return Html(table.concat(el))
    end

    -- children
    write_children(el, def, kind)

    -- close tag
    write(el, "</", kind, ">")

    return Html(table.concat(el))
end

---Wraps a string of HTML so it is written without escaping.
---@param text string Trusted HTML.
---@return Html The resulting Html object.
function html.raw(text)
    return Html(text)
end

---Creates an HTML document with a doctype.
---@param def? HtmlContent The content of the html element.
---@return Html The resulting Html object.
function html.Document(def)
    return Html("<!doctype html>" .. tostring(html.Element("html", def)))
end

---Dynamic handler for tag names accessed as properties on the html module.
---@param t html The html module table.
---@param key string The tag name.
---@return fun(def: HtmlContent): Html A function that creates the requested element.
function html.__index(t, key)
    local tag = key:gsub("_", "-")
    ---@param def HtmlContent
    ---@return Html
    local function thunk(def)
        return html.Element(tag, def)
    end
    rawset(t --[[@as table]], key, thunk)
    -- memoise for future use; __index will not be called then
    return thunk
end

return html

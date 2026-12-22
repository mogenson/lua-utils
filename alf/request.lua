local class = require("pl.class")

---@class Request: pl.Class
---@field scope Scope
---@field method string
---@field path string the request path, percent-decoded and without the query string
---@field query { [string]:string } decoded query string parameters
---@field headers { [string]:string } header names are in lower case
---@field body string
local Request = class()

---Decode a query string component
---@param str string
---@return string
local function decode(str)
    str = str:gsub("+", " ")
    return (str:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

---Parse a query string such as "a=1&b=two+words"
---@param query_string string
---@return { [string]:string }
local function parse_query(query_string)
    local query = {} ---@type { [string]:string }
    for pair in query_string:gmatch("[^&]+") do
        local key, value = pair:match("^([^=]*)=?(.*)$") ---@type string, string
        query[decode(key)] = decode(value)
    end
    return query
end

---An HTTP request
---The request object is the primary input interface for controllers.
---@param scope Scope An ASGI scope with connection information
function Request:_init(scope)
    self.scope = scope
    self.method = scope.method or ""
    self.path = scope.path
    self.query = parse_query(scope.query_string or "")
    self.headers = scope.headers or {}
    self.body = scope.body or ""
end

return Request

local class = require("pl.class")

---@class Scope: pl.Class
---@field method string
---@field version string
---@field path string the request path, percent-decoded and without the query string
---@field query_string string the part of the request target after "?", not decoded
---@field headers { [string]:string } header names are in lower case
---@field body string
---@operator call(...): Scope
local Scope = class()

---An ASGI scope
---@param method string?
---@param version string?
---@param path string?
---@param headers { [string]:string }?
---@param body string?
---@param query_string string?
function Scope:_init(method, version, path, headers, body, query_string)
    self.method = method or ""
    self.version = version or ""
    self.path = path or ""
    self.headers = headers or {}
    self.body = body or ""
    self.query_string = query_string or ""
end

return Scope

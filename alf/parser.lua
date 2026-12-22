local a = require("async")
local class = require("pl.class")
local tablex = require("pl.tablex")

local Scope = require("alf.scope")

--  request-line = method SP request-target SP HTTP-version CRLF
local REQUEST_LINE_PATTERN = "^(%u+) ([^ ]+) HTTP/([%d.]+)\r\n"

-- Currrently unsupported: CONNECT, OPTIONS, TRACE
-- PATCH is defined in RFC 5789
local SUPPORTED_METHODS = { "GET", "POST", "HEAD", "DELETE", "PUT", "PATCH" }

-- These are the versions supported by ASGI HTTP 2.3.
local SUPPORTED_VERSIONS = { "1.0", "1.1", "2" }

---@class Parser: pl.Class  An HTTP 1.1 Parser
---@field INVALID_REQUEST_LINE number
---@field METHOD_NOT_IMPLEMENTED number
---@field VERSION_NOT_SUPPORTED number
---@field CONNECTION_CLOSED number
---@field INVALID_CONTENT_LENGTH number
---@field ENCODING_NOT_IMPLEMENTED number
---@field HEADERS_TOO_LARGE number
---@field BODY_TOO_LARGE number
---@field MAX_HEADER_SIZE number
---@field MAX_BODY_SIZE number
---@operator call(...): Parser
local Parser = class()

-- Errors

-- A request line can parse to something invalid.
Parser.INVALID_REQUEST_LINE = 1
-- HTTP method is not implemented.
Parser.METHOD_NOT_IMPLEMENTED = 2
-- HTTP version is not supported.
Parser.VERSION_NOT_SUPPORTED = 3
-- The client closed the connection before sending a complete request.
Parser.CONNECTION_CLOSED = 4
-- Content-Length is not a non-negative integer.
Parser.INVALID_CONTENT_LENGTH = 5
-- The body uses a Transfer-Encoding, such as chunked, which is not implemented.
Parser.ENCODING_NOT_IMPLEMENTED = 6
-- The request line and headers are larger than MAX_HEADER_SIZE.
Parser.HEADERS_TOO_LARGE = 7
-- Content-Length is larger than MAX_BODY_SIZE.
Parser.BODY_TOO_LARGE = 8

-- Limits, in bytes. Set them on the class or on a parser instance to change them.

-- Maximum size of the request line and headers together.
Parser.MAX_HEADER_SIZE = 64 * 1024
-- Maximum size of the request body.
Parser.MAX_BODY_SIZE = 16 * 1024 * 1024

---Decode %XX escapes
---@param str string
---@return string
local function percent_decode(str)
    return (str:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

---Parse an HTTP request, including its body
---@param self Parser
---@param receive function an async function that returns data, or nil when the connection is closed
---@return Scope request metadata
---@return number|nil parsing error
Parser.parse = a.sync(function(self, receive)
    local scope = Scope()
    local data = ""

    ---Wait for more data from the client
    ---@return boolean received false if the connection is closed
    local function more()
        local chunk = a.wait(receive()) ---@type string?
        if not chunk then return false end
        data = data .. chunk
        return true
    end

    -- the request line may arrive in several pieces
    while not data:find("\r\n", 1, true) do
        if #data > self.MAX_HEADER_SIZE then return scope, self.HEADERS_TOO_LARGE end
        if not more() then return scope, self.CONNECTION_CLOSED end
    end

    ---@type number?, number?, string?, string?, string?
    local _, finish, method, target, version = data:find(REQUEST_LINE_PATTERN)
    if not (finish and method and target and version) then return scope, self.INVALID_REQUEST_LINE end

    scope.method = method
    if not tablex.find(SUPPORTED_METHODS, method) then
        return scope, self.METHOD_NOT_IMPLEMENTED
    end

    -- origin-form only: the path, then an optional query string
    local path, query = target:match("^(/[^?]*)%??(.*)$") ---@type string?, string?
    if not path or path:find("%%00") then return scope, self.INVALID_REQUEST_LINE end
    scope.path = percent_decode(path)
    scope.query_string = query or ""

    scope.version = version
    if not tablex.find(SUPPORTED_VERSIONS, version) then
        return scope, self.VERSION_NOT_SUPPORTED
    end

    -- the headers end at the first blank line, which may directly follow the request line
    local search = finish - 1
    local head_end = data:find("\r\n\r\n", search, true)
    while not head_end do
        if #data > self.MAX_HEADER_SIZE then return scope, self.HEADERS_TOO_LARGE end
        search = math.max(search, #data - 2)
        if not more() then return scope, self.CONNECTION_CLOSED end
        head_end = data:find("\r\n\r\n", search, true)
    end
    if head_end > self.MAX_HEADER_SIZE then return scope, self.HEADERS_TOO_LARGE end

    -- header names are case-insensitive, so they are stored in lower case
    for line in data:sub(finish + 1, head_end + 1):gmatch("(.-)\r\n") do
        local key, value = line:match("^([^:%s]+):%s*(.-)%s*$") ---@type string?, string?
        if key and value then
            key = key:lower() ---@type string
            local previous = scope.headers[key]
            scope.headers[key] = previous and (previous .. ", " .. value) or value
        end
    end

    if scope.headers["transfer-encoding"] then
        return scope, self.ENCODING_NOT_IMPLEMENTED
    end

    local length = 0
    local content_length = scope.headers["content-length"]
    if content_length then
        if not content_length:match("^%d+$") then return scope, self.INVALID_CONTENT_LENGTH end
        length = assert(tonumber(content_length))
        if length > self.MAX_BODY_SIZE then return scope, self.BODY_TOO_LARGE end
    end

    -- read the rest of the body; anything beyond Content-Length is not part of this request
    local chunks = { data:sub(head_end + 4) } ---@type string[]
    local received = #chunks[1]
    while received < length do
        local chunk = a.wait(receive()) ---@type string?
        if not chunk then return scope, self.CONNECTION_CLOSED end
        table.insert(chunks, chunk)
        received = received + #chunk
    end
    scope.body = table.concat(chunks):sub(1, length)

    return scope, nil
end)

return Parser

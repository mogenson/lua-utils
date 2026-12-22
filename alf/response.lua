local a = require("async")
local class = require("pl.class")

local http_status = {
    -- 1xx - https://httpwg.org/specs/rfc7231.html#status.1xx
    [100] = "100 Continue",
    [101] = "101 Switching Protocols",
    -- 2xx - https://httpwg.org/specs/rfc7231.html#status.2xx
    [200] = "200 OK",
    [201] = "201 Created",
    [202] = "202 Accepted",
    [203] = "203 Non-Authoritative Information",
    [204] = "204 No Content",
    [205] = "205 Reset Content",
    [206] = "206 Partial Content", -- RFC7233
    -- 3xx - https://httpwg.org/specs/rfc7231.html#status.3xx
    [300] = "300 Multiple Choices",
    [301] = "301 Moved Permanently",
    [302] = "302 Found",
    [303] = "303 See Other",
    [304] = "304 Not Modified", -- RFC7232
    [305] = "305 Use Proxy",
    [306] = "306 (Unused)",
    [307] = "307 Temporary Redirect",
    [308] = "308 Permanent Redirect", -- RFC7538
    -- 4xx - https://httpwg.org/specs/rfc7231.html#status.4xx
    [400] = "400 Bad Request",
    [401] = "401 Unauthorized", -- RFC7235
    [402] = "402 Payment Required",
    [403] = "403 Forbidden",
    [404] = "404 Not Found",
    [405] = "405 Method Not Allowed",
    [406] = "406 Not Acceptable",
    [407] = "407 Proxy Authentication Required", -- RFC7235
    [408] = "408 Request Timeout",
    [409] = "409 Conflict",
    [410] = "410 Gone",
    [411] = "411 Length Required",
    [412] = "412 Precondition Failed", -- RFC7232
    [413] = "413 Payload Too Large",
    [414] = "414 URI Too Long",
    [415] = "415 Unsupported Media Type",
    [416] = "416 Range Not Satisfiable", -- RFC7233
    [417] = "417 Expectation Failed",
    [422] = "422 Unprocessable Content",
    [426] = "426 Upgrade Required",
    [429] = "429 Too Many Requests",               -- RFC6585
    [431] = "431 Request Header Fields Too Large", -- RFC6585
    -- 5xx - https://httpwg.org/specs/rfc7231.html#status.5xx
    [500] = "500 Internal Server Error",
    [501] = "501 Not Implemented",
    [502] = "502 Bad Gateway",
    [503] = "503 Service Unavailable",
    [504] = "504 Gateway Timeout",
    [505] = "505 HTTP Version Not Supported",
}

---@class Response: pl.Class
---@field content string
---@field content_type string
---@field status_code number
---@field headers { [string]: string }
---@field class_of fun(self: any, obj: any): boolean
---@operator call(...): Response
local Response = class()

---An HTTP response
---@param content string|Html|nil The content to return over the wire (default: "")
---@param content_type string? The type of content data (default: "text/plain")
---@param status_code number? The status code (default: 200)
---@param headers { [string]: string }? Extra HTTP headers (default: {})
function Response:_init(content, content_type, status_code, headers)
    self.content = tostring(content or "") -- convert Html to string
    self.content_type = content_type or "text/plain"
    self.status_code = status_code or 200
    self.headers = headers or {}
end

---A plain text response whose content is the reason phrase of the status code
---@param status_code number
---@return Response
function Response.error(status_code)
    local status = http_status[status_code]
    return Response(status and status:sub(5) or "Error", "text/plain", status_code)
end

---Check that a header name or value cannot break out of its line
---@param text string
---@param what string
---@return string
local function header_text(text, what)
    if text:find("[\r\n%z]") then
        error(("response %s must not contain line breaks: %q"):format(what, text), 0)
    end
    return text
end

---Send the response data. The server closes the connection after each response,
---so every response says "Connection: close".
---@param sender function async ASGI callable
function Response:send(sender)
    local code = self.status_code
    if type(code) ~= "number" or code < 100 or code > 599 or code % 1 ~= 0 then
        error(("invalid response status code: %s"):format(tostring(code)), 0)
    end
    local status = http_status[code] or (code .. " Unknown")

    -- keyed by lower-case name, so a header given in self.headers replaces a default
    local headers = { ["content-type"] = { "Content-Type", tostring(self.content_type) } }
    for name, value in pairs(self.headers) do
        local lower = tostring(name):lower()
        if lower ~= "content-length" and lower ~= "connection" then -- set by the server
            headers[lower] = { tostring(name), tostring(value) }
        end
    end
    local names = {} ---@type string[]
    for lower in pairs(headers) do table.insert(names, lower) end
    table.sort(names)

    local data = {
        "HTTP/1.1 ", status, "\r\n",
        "Content-Length: ", #self.content, "\r\n",
        "Connection: close\r\n",
    }
    for _, lower in ipairs(names) do
        local header = headers[lower]
        table.insert(data, ("%s: %s\r\n"):format(header_text(header[1], "header name"),
            header_text(header[2], "header value")))
    end

    table.insert(data, "\r\n")
    table.insert(data, self.content)

    a.wait(sender(table.concat(data)))
end

return Response

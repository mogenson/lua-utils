local a = require("async")
local loop = require("libuv")

local class = require("pl.class")
local utils = require("pl.utils")

local Parser = require("alf.parser")
local Response = require("alf.response")

---Helper utility to load Lua module from path
---@param app string|Application path to require app or Application
---@return Application
local function load_app(app)
    local app_type = type(app)
    if app_type == "table" then
        return app
    elseif app_type == "string" then
        local app_module, app_name = utils.splitv(app, ":", false, 2)
        local module = require(app_module) ---@type table
        app = module[app_name] ---@type Application?
        if not app then
            error(("No app named '%s' found in module '%s'"):format(app_name, app_module))
        end
        return app
    else
        error(("Invalid app type: %s"):format(app_type))
    end
end

---HTTP status for each parser error
local PARSE_ERROR_STATUS = {
    [Parser.INVALID_REQUEST_LINE] = 400,
    [Parser.METHOD_NOT_IMPLEMENTED] = 501,
    [Parser.VERSION_NOT_SUPPORTED] = 505,
    [Parser.INVALID_CONTENT_LENGTH] = 400,
    [Parser.ENCODING_NOT_IMPLEMENTED] = 501,
    [Parser.HEADERS_TOO_LARGE] = 431,
    [Parser.BODY_TOO_LARGE] = 413,
}

---Handle one connection: read a request, send a response and close the client.
---Nothing a client sends, and no error raised by the application, escapes from here.
---@param client Tcp
---@param server Server
local on_connection = a.sync(function(client, server)
    local q = a.queue()
    local timed_out, responded = false, false
    local timer = loop:timer() ---@type Timer?

    local function stop_timer()
        if timer then timer:close() end
        timer = nil
    end

    -- data is nil when the client closes the connection or the read fails
    local read_err = client:read_start(function(data) q:put(data) end)
    if read_err then
        stop_timer()
        client:close()
        return
    end

    -- a client must send its whole request within the time limit
    if timer then
        timer:start(server.request_timeout_ms, function()
            timed_out = true
            q:put(nil)
        end)
    end

    local sender = a.wrap(function(data, cb)
        responded = true
        local err = client:write(data, cb)
        if err then cb(err) end -- the write never started
    end)
    local receiver = a.sync(function() return a.wait(q:get()) end)

    local ok, err = pcall(function()
        local scope, parse_err = a.wait(Parser():parse(receiver)) ---@type Scope, number?
        stop_timer()

        if parse_err == Parser.CONNECTION_CLOSED then
            if timed_out then Response.error(408):send(sender) end
        elseif parse_err then
            Response.error(PARSE_ERROR_STATUS[parse_err] or 400):send(sender)
        else
            a.wait(server.app:run(scope, receiver, sender))
        end
    end)

    if not ok then
        pcall(server.on_error, err)
        if not responded then
            pcall(function() Response.error(500):send(sender) end)
        end
    end

    stop_timer()
    client:close()
end)

---@class Server: pl.Class
---@field app Application
---@field tcp Tcp
---@field request_timeout_ms number time a client has to send a complete request
---@field on_error fun(err: any) called with errors raised while handling a request
---@operator call(...): Server
local Server = class()

---Create an HTTP web server
---@param app Application|string
function Server:_init(app)
    self.app = load_app(app)
    self.tcp = nil
    self.request_timeout_ms = 30000
    self.on_error = function(err)
        io.stderr:write("alf: error while handling a request: ", tostring(err), "\n")
    end
end

---Start the server and run the libuv loop. Raises an error if the server cannot
---listen on the host and port.
---@param host string
---@param port number
---@return boolean ok true if the loop ran until it was stopped or shut down
---@return string? error description of an error raised from the loop
function Server:serve(host, port)
    local tcp = assert(loop:tcp())
    local listen_err = tcp:bind(host, port) or tcp:listen(128, function(err)
        if err then return end
        local client = loop:tcp()
        if not client then return end
        if tcp:accept(client) then return client:close() end
        a.run(on_connection(client, self))
    end)
    if listen_err then
        tcp:close()
        error(("cannot listen on %s:%d: %s"):format(host, port, listen_err), 2)
    end
    self.tcp = tcp

    -- register SIGINT / Ctrl-C handler
    local signal = loop:signal()
    if signal then
        signal:start(2, function(signum) ---@diagnostic disable-line:unused-local
            loop:shutdown()
        end)
    end

    print(("Listening for requests on http://%s:%d"):format(host, port))

    local ok, result = pcall(loop.run, loop)
    if not ok or result then return false, result end
    return true, nil
end

return Server

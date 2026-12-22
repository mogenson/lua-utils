local a = require("async")
local loop = require("libuv")

local Application = require("webserver.application")
local Response = require("webserver.response")
local Route = require("webserver.route")
local Server = require("webserver.server")
local Html = require("webserver.html")

local stat = a.wrap(function(path, cb) return loop:fs_stat(path, cb) end)
local scandir = a.wrap(function(path, cb) return loop:fs_scandir(path, cb) end)
local open = a.wrap(function(path, cb) return loop:fs_open(path, cb) end)
local close = a.wrap(function(fd, cb) return loop:fs_close(fd, cb) end)
local read = a.wrap(function(fd, cb) return loop:fs_read(fd, cb) end)

---Percent-encode a path for use in a link, keeping the slashes
---@param path string
---@return string
local function encode_path(path)
    return (path:gsub("[^%w%-%._~/]", function(char) return ("%%%02X"):format(char:byte()) end))
end

---Return contents of directory in HTML format
---@param local_path string
---@param request_path string
---@return Response
local function list_dir(local_path, request_path)
    local entries, err = a.wait(scandir(local_path)) ---@type Entry[]?, string?
    if not entries and err then
        return Response(err, "text/plain", 404)
    end

    local items = {}
    if request_path ~= "/" then
        local parent_path = request_path:match("(.*)/[^/]+/?$")
        if parent_path == "" then parent_path = "/" end
        table.insert(items, Html.li { Html.a { href = encode_path(parent_path), ".." } })
    end

    for _, entry in ipairs(assert(entries)) do
        local link_path = encode_path(request_path .. (request_path:sub(-1) == "/" and "" or "/") .. entry.name)
        local link_name = entry.name .. (entry.type == loop.UV_DIRENT_DIR and "/" or "")
        table.insert(items, Html.li { Html.a { href = link_path, link_name } })
    end

    local title = "Index of " .. request_path

    local html = Html.Document {
        lang = "en",

        Html.head {
            Html.title { title },
            Html.meta {
                name = "viewport",
                content = "width=device-width, initial-scale=1"
            },
            Html.link {
                rel = "stylesheet",
                href = "https://cdn.jsdelivr.net/npm/@picocss/pico@2/css/pico.fluid.classless.min.css",
            }
        },

        Html.body {
            Html.header { Html.h1 { title } },
            Html.main { Html.ul { items } }
        }
    }

    return Response(html, "text/html")
end

---Return contents of file in plain text
---@param local_path string
---@return Response
local function read_file(local_path)
    local fd, err = a.wait(open(local_path)) ---@type number?, string?
    if not fd and err then
        return Response(err, "text/plain", 404)
    end

    ---@diagnostic disable-next-line: redefined-local
    local contents, err = a.wait(read(fd)) ---@type string?, string?
    local close_err = a.wait(close(fd))
    if not contents and err then
        return Response(err, "text/plain", 404)
    end

    if close_err then
        return Response(close_err, "text/plain", 404)
    end

    return Response(contents, "text/plain")
end

---Navigate local file system
---@param request Request
---@return Response
local function browser(request)
    local request_path = request.path
    -- never leave the directory being served
    for segment in request_path:gmatch("[^/]+") do
        if segment == ".." then return Response.error(403) end
    end
    local local_path = "." .. request_path
    local mode, err = a.wait(stat(local_path)) ---@type number?, string?
    if not mode and err then
        return Response(err, "text/plain", 404)
    end

    if loop.S_ISDIR(assert(mode)) then
        return list_dir(local_path, request_path)
    elseif loop.S_ISREG(assert(mode)) then
        return read_file(local_path)
    else
        return Response("Unknown file type", "text/plain", 404)
    end
end

---Return minimal valid SVG for favicon
---@return Response
local function favicon(_)
    local svg = '<svg xmlns="http://www.w3.org/2000/svg"/>'
    return Response(svg, "image/svg+xml")
end

local routes = {
    Route("/favicon.ico", favicon),
    Route("/{path:path}", browser)
}

local app = Application(routes)
local server = Server(app)
local host = "127.0.0.1"
local port = 8080

local command = jit.os == "OSX" and "open" or jit.os == "Linux" and "termux-open-url" or "echo"
os.execute(("%s http://%s:%d"):format(command, host, port))

while true do
    local ok, err = server:serve(host, port)
    if err then
        print("restarting server due to error: ", err)
        loop:shutdown()
        loop:run()
    else
        os.exit(ok and 0 or 1)
    end
end

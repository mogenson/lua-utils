local a = require("async")
local Application = require("alf.application")
local curl = require("libcurl")
local loop = require("libuv")
local Parser = require("alf.parser")
local Response = require("alf.response")
local Request = require("alf.request")
local Route = require("alf.route")
local Router = require("alf.router")
local Scope = require("alf.scope")
local Server = require("alf.server")
local Html = require("alf.html")

---Run an application for one request and return the raw response
---@param app Application
---@param scope Scope
---@return string
local function run_app(app, scope)
    local sent = nil ---@type string?
    local sender = a.wrap(function(data, cb)
        sent = data
        cb()
    end)
    a.run(app:run(scope, nil, sender))
    return assert(sent, "no response was sent")
end

---Parse a request given as a list of chunks; the connection closes after the last one
---@param chunks string[]
---@param parser Parser?
---@return Scope scope
---@return number? err
local function parse(chunks, parser)
    local read = a.sync(function() return table.remove(chunks, 1) end)
    local scope, err ---@type Scope, number?
    a.run((parser or Parser()):parse(read), function(s, e) scope, err = s, e end)
    return scope, err
end

local next_port = 18100

---Start a server, send raw chunks to it 50 ms apart and return the raw response
---and the values returned by serve()
---@param routes Route[]
---@param chunks string[]
---@param configure fun(server: Server)?
---@return string response
---@return boolean ok
---@return string? err
local function exchange(routes, chunks, configure)
    next_port = next_port + 1
    local host, port = "127.0.0.1", next_port
    local server = Server(Application(routes))
    server.on_error = function() end -- keep expected errors out of the test output
    if configure then configure(server) end

    local reply = {} ---@type string[]
    local client = assert(loop:tcp())
    local begin = assert(loop:timer())
    begin:start(10, function() -- after serve() starts listening
        client:connect(host, port, function(connect_err)
            assert(not connect_err, connect_err)
            client:read_start(function(data)
                if data then
                    table.insert(reply, data)
                else
                    loop:shutdown() -- the server closed the connection: done
                end
            end)
            local function send(i)
                if not chunks[i] then return end
                client:write(chunks[i], function()
                    local pause = assert(loop:timer())
                    pause:start(50, function() send(i + 1) end)
                end)
            end
            send(1)
        end)
    end)

    local stdout_print = print
    print = function() end ---@diagnostic disable-line: duplicate-set-field
    local ok, err = server:serve(host, port)
    print = stdout_print
    loop:shutdown()
    loop:run()
    return table.concat(reply), ok, err
end

---@param response string
---@return string? status
---@return string? body
local function status_and_body(response)
    return response:match("^HTTP/1.1 ([^\r]*)"), response:match("\r\n\r\n(.*)$")
end


describe("Router", function()
    it("should match a simple route", function()
        local route = Route("/", function() end)
        local router = Router({ route })
        local match, found_route = router:route("GET", "/")
        assert.is_true(match)
        assert.are.equal(route, found_route)
    end)

    it("should not match a different path", function()
        local route = Route("/", function() end)
        local router = Router({ route })
        local match, found_route = router:route("GET", "/other")
        assert.is_nil(match)
        assert.is_nil(found_route)
    end)

    it("should not match a different method", function()
        local route = Route("/", function() end, { "GET" })
        local router = Router({ route })
        local match, found_route = router:route("POST", "/")
        assert.is_false(match)
        assert.are.equal(route, found_route)
    end)

    it("should extract int path parameter", function()
        local user_id ---@type number?
        local function user_details(_, id)
            user_id = id
            return Response()
        end

        local route = Route("/users/{id:int}", user_details)
        local router = Router({ route })
        local match, found_route = router:route("GET", "/users/123")
        assert.is_true(match)
        assert.are.equal(route, found_route)

        assert(found_route):run(Request({ path = "/users/123" }))
        assert.are.equal(123, user_id)
    end)

    it("should extract number path parameter", function()
        local number ---@type number?
        local function controller(_, param)
            number = param
            return Response()
        end

        local route = Route("/test/{param:number}", controller)
        local router = Router({ route })
        local match, found_route = router:route("GET", "/test/-3.14")
        assert.is_true(match)
        assert.are.equal(route, found_route)

        assert(found_route):run(Request({ path = "/test/-3.14" }))
        assert.are.equal(-3.14, number)
    end)

    it("should extract string path parameter", function()
        local name ---@type string?
        local function controller(_, str)
            name = str
            return Response()
        end

        local route = Route("/test/{name:string}", controller)
        local router = Router({ route })
        local match, found_route = router:route("GET", "/test/John")
        assert.is_true(match)
        assert.are.equal(route, found_route)

        assert(found_route):run(Request({ path = "/test/John" }))
        assert.are.equal("John", name)
    end)
end)

describe("Application", function()
    it("should return 200 OK for a valid route", function()
        local app = Application({ Route("/", function() return Response("Hello") end) })
        local status, body = status_and_body(run_app(app, Scope("GET", "1.1", "/")))
        assert.are.equal("200 OK", status)
        assert.are.equal("Hello", body)
    end)

    it("should return 404 Not Found for an invalid route", function()
        local status = status_and_body(run_app(Application({}), Scope("GET", "1.1", "/invalid")))
        assert.are.equal("404 Not Found", status)
    end)

    it("should return 405 Method Not Allowed for a mismatched method", function()
        local app = Application({ Route("/", function() return Response("Hello") end, { "GET" }) })
        local status = status_and_body(run_app(app, Scope("POST", "1.1", "/")))
        assert.are.equal("405 Method Not Allowed", status)
    end)

    it("should raise when a controller does not return a Response", function()
        local app = Application({ Route("/", function() return "text" end) })
        local ok, err = pcall(run_app, app, Scope("GET", "1.1", "/"))
        assert.is_false(ok)
        assert.is_truthy(tostring(err):find("must return a Response", 1, true))
    end)

    it("should pass the query, headers and body to the controller", function()
        local seen ---@type Request
        local app = Application({ Route("/search", function(request)
            seen = request
            return Response()
        end, { "POST" }) })
        run_app(app, Scope("POST", "1.1", "/search", { ["x-test"] = "1" }, "payload", "q=two+words&page=2&flag"))
        assert.are.same({ q = "two words", page = "2", flag = "" }, seen.query)
        assert.are.equal("1", seen.headers["x-test"])
        assert.are.equal("payload", seen.body)
        assert.are.equal("POST", seen.method)
    end)
end)

describe("Route", function()
    ---@param template string
    ---@param path string
    ---@return boolean?
    local function matches(template, path)
        return Route(template, function() end):matches("GET", path)
    end

    it("should match literal text exactly", function()
        assert.is_true(matches("/my-route", "/my-route"))
        assert.is_nil(matches("/my-route", "/mroute"))
        assert.is_true(matches("/favicon.ico", "/favicon.ico"))
        assert.is_nil(matches("/favicon.ico", "/faviconXico"))
        assert.is_true(matches("/a+b(c)%", "/a+b(c)%"))
    end)

    it("should require a value for each parameter", function()
        assert.is_nil(matches("/users/{id:int}", "/users/"))
        assert.is_nil(matches("/users/{id:int}", "/users/-"))
        assert.is_nil(matches("/n/{x:number}", "/n/."))
        assert.is_nil(matches("/s/{name:string}", "/s/"))
        assert.is_true(matches("/n/{x:number}", "/n/.5"))
    end)

    it("should capture the rest of the path", function()
        local captured ---@type string?
        local route = Route("/files/{rest:path}", function(_, rest) captured = rest end)
        assert.is_true(route:matches("GET", "/files/a/b.txt"))
        route:run(Request(Scope("GET", "1.1", "/files/a/b.txt")))
        assert.are.equal("a/b.txt", captured)
        assert.is_true(route:matches("GET", "/files/"))
    end)

    it("should let a later route handle another method on the same path", function()
        local get, post = Route("/x", function() end), Route("/x", function() end, { "POST" })
        local router = Router({ get, post })
        local match, route = router:route("POST", "/x")
        assert.is_true(match)
        assert.are.equal(post, route)
        match, route = router:route("DELETE", "/x")
        assert.is_false(match)
        assert.are.equal(get, route)
    end)
end)

describe("Response", function()
    ---@param response Response
    ---@return string
    local function render(response)
        return run_app(Application({ Route("/", function() return response end) }), Scope("GET", "1.1", "/"))
    end

    it("should say the connection closes and keep header names as given", function()
        local raw = render(Response("hi", "text/html", 200, { ["X-Custom"] = "yes" }))
        assert.is_truthy(raw:find("\r\nConnection: close\r\n", 1, true))
        assert.is_truthy(raw:find("\r\nX-Custom: yes\r\n", 1, true))
        assert.is_truthy(raw:find("\r\nContent-Type: text/html\r\n", 1, true))
        assert.is_truthy(raw:find("\r\nContent-Length: 2\r\n", 1, true))
    end)

    it("should send status codes that have no known reason phrase", function()
        assert.are.equal("429 Too Many Requests", (status_and_body(render(Response("", nil, 429)))))
        assert.are.equal("599 Unknown", (status_and_body(render(Response("", nil, 599)))))
        assert.is_false(pcall(render, Response("", nil, 99)))
    end)

    it("should reject line breaks in headers", function()
        assert.is_false(pcall(render, Response("", nil, 200, { ["X-A"] = "1\r\nX-B: 2" })))
        assert.is_false(pcall(render, Response("", "text/plain\r\nX-B: 2")))
    end)
end)

describe("Html", function()
    it("should write numbers and skip false children", function()
        assert.are.equal("<p>count: 5</p>", tostring(Html.p { "count: ", 5, false }))
    end)

    it("should escape text but not raw html", function()
        assert.are.equal("<p>&lt;b&gt;<b>bold</b></p>", tostring(Html.p { "<b>", Html.raw("<b>bold</b>") }))
    end)

    it("should not escape script and style content", function()
        assert.are.equal("<script>if (a < b && c) go()</script>", tostring(Html.script { "if (a < b && c) go()" }))
        assert.is_false(pcall(Html.script, { "x = '</script>'" }))
    end)

    it("should write boolean attributes", function()
        assert.are.equal("<input disabled>", tostring(Html.input { disabled = true }))
        assert.are.equal("<input>", tostring(Html.input { disabled = false }))
        assert.are.equal('<a href="/a?b=1&amp;c=2">x</a>', tostring(Html.a { href = "/a?b=1&c=2", "x" }))
    end)
end)

describe("Parser", function()
    it("should parse a request in chunks", function()
        local scope, err = parse({
            "POST /test HTTP/1.1\r\nHost: localhost\r\n",
            "Content-Type: text/plain\r\nContent-Length: 13",
            "\r\n\r\nHello, world!",
        })

        assert.is_nil(err)
        assert.are.equal("POST", scope.method)
        assert.are.equal("/test", scope.path)
        assert.are.equal("1.1", scope.version)
        assert.are.equal("localhost", scope.headers["host"])
        assert.are.equal("text/plain", scope.headers["content-type"])
        assert.are.equal("13", scope.headers["content-length"])
        assert.are.equal("Hello, world!", scope.body)
    end)

    it("should accept a request line split across chunks", function()
        local scope, err = parse({ "GET / HT", "TP/1.1\r", "\n\r\n" })
        assert.is_nil(err)
        assert.are.equal("/", scope.path)
    end)

    it("should read header names in any case and the whole body", function()
        local scope, err = parse({ "POST / HTTP/1.1\r\ncontent-length: 10\r\n\r\nhello", "world" })
        assert.is_nil(err)
        assert.are.equal("helloworld", scope.body)
    end)

    it("should not include bytes beyond Content-Length in the body", function()
        local scope = parse({ "POST / HTTP/1.1\r\nContent-Length: 2\r\n\r\nhiGET / HTTP/1.1\r\n" })
        assert.are.equal("hi", scope.body)
    end)

    it("should split the query string from the path and decode the path", function()
        local scope, err = parse({ "GET /my%20file.txt?page=2&q=a%20b HTTP/1.1\r\n\r\n" })
        assert.is_nil(err)
        assert.are.equal("/my file.txt", scope.path)
        assert.are.equal("page=2&q=a%20b", scope.query_string)
    end)

    it("should report a connection closed before the request is complete", function()
        assert.are.equal(Parser.CONNECTION_CLOSED, select(2, parse({})))
        assert.are.equal(Parser.CONNECTION_CLOSED, select(2, parse({ "GET / HTTP/1.1\r\nHost: x\r\n" })))
        assert.are.equal(Parser.CONNECTION_CLOSED,
            select(2, parse({ "POST / HTTP/1.1\r\nContent-Length: 5\r\n\r\nhi" })))
    end)

    it("should reject invalid requests", function()
        assert.are.equal(Parser.INVALID_REQUEST_LINE, select(2, parse({ "nonsense\r\n\r\n" })))
        assert.are.equal(Parser.INVALID_REQUEST_LINE, select(2, parse({ "GET http://x/ HTTP/1.1\r\n\r\n" })))
        assert.are.equal(Parser.INVALID_CONTENT_LENGTH,
            select(2, parse({ "POST / HTTP/1.1\r\nContent-Length: abc\r\n\r\n" })))
        assert.are.equal(Parser.ENCODING_NOT_IMPLEMENTED,
            select(2, parse({ "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n" })))
    end)

    it("should enforce the size limits", function()
        local parser = Parser()
        parser.MAX_HEADER_SIZE, parser.MAX_BODY_SIZE = 64, 8
        assert.are.equal(Parser.HEADERS_TOO_LARGE,
            select(2, parse({ "GET / HTTP/1.1\r\nX-Long: " .. ("x"):rep(100) .. "\r\n\r\n" }, parser)))
        assert.are.equal(Parser.HEADERS_TOO_LARGE, select(2, parse({ ("x"):rep(100) }, parser)))
        assert.are.equal(Parser.BODY_TOO_LARGE,
            select(2, parse({ "POST / HTTP/1.1\r\nContent-Length: 9\r\n\r\n" }, parser)))
    end)
end)

describe("Server", function()
    local hello = function() return Response("hello") end

    it("should keep running when a client disconnects without a request", function()
        local host, port = "127.0.0.1", 18098
        local server = Server(Application({ Route("/", hello) }))
        local failed = false
        server.on_error = function() failed = true end

        local client = assert(loop:tcp())
        local begin = assert(loop:timer())
        begin:start(10, function()
            client:connect(host, port, function() client:close() end)
        end)
        local stop = assert(loop:timer())
        stop:start(150, function() loop:shutdown() end)

        local stdout_print = print
        print = function() end ---@diagnostic disable-line: duplicate-set-field
        local ok, err = server:serve(host, port)
        print = stdout_print
        loop:run()

        assert.is_true(ok)
        assert.is_nil(err)
        assert.is_false(failed)
    end)

    it("should time out a client that does not send a request", function()
        local response, ok, err = exchange({ Route("/", hello) }, {}, function(server)
            server.request_timeout_ms = 100
        end)
        assert.are.equal("408 Request Timeout", (status_and_body(response)))
        assert.is_true(ok)
        assert.is_nil(err)
    end)

    it("should answer 500 when a controller raises and keep running", function()
        local reported ---@type string?
        local response, ok, err = exchange({ Route("/", function() error("boom") end) },
            { "GET / HTTP/1.1\r\n\r\n" }, function(server)
                server.on_error = function(e) reported = tostring(e) end
            end)
        assert.are.equal("500 Internal Server Error", (status_and_body(response)))
        assert.is_truthy(reported and reported:find("boom", 1, true))
        assert.is_true(ok)
        assert.is_nil(err)
    end)

    it("should answer invalid requests with an error status", function()
        local routes = { Route("/", hello, { "GET", "POST" }) }
        local function status(request) return (status_and_body(exchange(routes, { request }))) end
        assert.are.equal("400 Bad Request", status("POST / HTTP/1.1\r\nContent-Length: abc\r\n\r\n"))
        assert.are.equal("400 Bad Request", status("nonsense\r\n\r\n"))
        assert.are.equal("501 Not Implemented", status("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"))
        assert.are.equal("501 Not Implemented", status("TRACE / HTTP/1.1\r\n\r\n"))
        assert.are.equal("505 HTTP Version Not Supported", status("GET / HTTP/3\r\n\r\n"))
    end)

    it("should route a path with a query string", function()
        local status, body = status_and_body(exchange({ Route("/", hello) }, { "GET /?page=2 HTTP/1.1\r\n\r\n" }))
        assert.are.equal("200 OK", status)
        assert.are.equal("hello", body)
    end)

    it("should raise when the port is already in use", function()
        local blocker = assert(loop:tcp())
        assert(not blocker:bind("127.0.0.1", 18099))
        assert(not blocker:listen(8, function() end))
        local ok, err = pcall(function() Server(Application({})):serve("127.0.0.1", 18099) end)
        loop:shutdown()
        loop:run()
        assert.is_false(ok)
        assert.is_truthy(tostring(err):find("cannot listen on 127.0.0.1:18099", 1, true))
    end)
end)

describe("E2E", function()
    it("should start a webapp and fetch content from it", function()
        local function test()
            return Response("test content")
        end

        local routes = { Route("/test", test) }
        local app = Application(routes)
        local host = "127.0.0.1"
        local port = 8000
        local server = Server(app)

        -- fetch content
        local content = {}
        curl.GET(("http://%s:%d/test"):format(host, port),
            function(data, err)
                assert(not err)
                table.insert(content, data)
                loop:shutdown()
            end
        )

        server:serve(host, port)

        assert.are.equal("test content", table.concat(content))
    end)

    it("should start a webapp and post content to it", function()
        local function echo(request)
            return Response(request.scope.body)
        end

        local routes = { Route("/echo", echo, { "POST" }) }
        local app = Application(routes)
        local host = "127.0.0.1"
        local port = 8000
        local server = Server(app)

        -- fetch content
        local request_content = "Hello, World"
        local response_content = {}
        curl.POST(("http://%s:%d/echo"):format(host, port), request_content,
            function(data, err)
                assert(not err)
                table.insert(response_content, data)
                loop:shutdown()
            end
        )

        server:serve(host, port)

        assert.are.equal(request_content, table.concat(response_content))
    end)
end)

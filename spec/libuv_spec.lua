local a    = require("async")
local loop = require("libuv")

describe("timer", function()
    it("sleep", function()
        local sleep = a.wrap(function(ms, cb)
            loop:timer():start(ms, function() cb(ms) end)
        end)

        local result = nil
        sleep(123)(function(val) result = val end)
        loop:run()
        assert.are.equal(result, 123)

        local main = a.sync(function()
            local start = loop:now()
            a.wait(sleep(1000))
            return loop:now() - start
        end)

        result = nil
        main()(function(val) result = val end)
        loop:run()
        assert(result >= 1000)
    end)

    it("recurring", function()
        local count = 0
        local t = assert(loop:timer())
        t:recurring(10, function()
            count = count + 1
            if count >= 3 then
                t:stop()
                t:close()
            end
        end)
        loop:run()
        assert.are.equal(3, count)
    end)

    it("collects dropped unclosed handles safely", function()
        local ran = false
        do
            local dropped = assert(loop:timer())
            local _ = dropped
        end
        local outer = assert(loop:timer())
        outer:start(1, function()
            collectgarbage()
            collectgarbage()
            ran = true
            outer:close()
        end)
        loop:run()
        assert.is_true(ran)

        -- drain any deferred close callbacks from GC
        collectgarbage()
        collectgarbage()
        loop:run()
    end)

    it("keeps active handles alive until callback completes", function()
        local fired = false
        do
            local t = assert(loop:timer())
            t:start(10, function()
                fired = true
            end)
        end
        collectgarbage()
        collectgarbage()
        loop:run()
        assert.is_true(fired)

        collectgarbage()
        collectgarbage()
        loop:run()
    end)

    it("propagates callback errors through loop:run", function()
        local t = assert(loop:timer())
        t:start(1, function()
            error("boom")
        end)
        local ok, err = pcall(loop.run, loop)
        assert.is_false(ok)
        assert.matches("boom", assert(err))
        t:close()
        loop:run()
    end)
end)

describe("fs", function()
    it("stat", function()
        local stat = a.wrap(function(path, cb)
            loop:fs_stat(path, cb)
        end)

        local mode = nil
        a.run(stat("libuv.lua"), function(val) mode = val end)
        loop:run()

        assert.is_number(mode)
        assert(loop.S_ISREG(assert(mode)))
        assert(not loop.S_ISDIR(assert(mode)))
    end)

    it("scandir", function()
        local scandir = a.wrap(function(path, cb)
            loop:fs_scandir(path, cb)
        end)

        local entries = nil ---@type Entry[]?
        a.run(scandir("."), function(val) entries = val end)
        loop:run()

        assert.is_table(entries)
        local found = false
        for _, entry in ipairs(assert(entries)) do
            if entry.name == "libuv.lua" then
                found = true
                break
            end
        end
        assert.is_true(found)
    end)

    it("read file", function()
        local open = a.wrap(function(path, cb) loop:fs_open(path, cb) end)
        local read = a.wrap(function(fd, cb) loop:fs_read(fd, cb) end)
        local close = a.wrap(function(fd, cb) loop:fs_close(fd, cb) end)

        local content = nil
        local main = a.sync(function()
            local fd = a.wait(open("libuv.lua"))
            content = a.wait(read(fd))
            a.wait(close(fd))
        end)

        a.run(main())
        loop:run()

        assert.is_string(content)
        assert.matches("ffi", assert(content))
    end)

    it("opens read-only files", function()
        local path = os.tmpname()
        local expected = "readonly content"
        local f = assert(io.open(path, "w"))
        f:write(expected)
        f:close()
        os.execute(string.format("chmod 444 %q", path))

        local open = a.wrap(function(p, cb) loop:fs_open(p, cb) end)
        local read = a.wrap(function(fd, cb) loop:fs_read(fd, cb) end)
        local close = a.wrap(function(fd, cb) loop:fs_close(fd, cb) end)

        ---@type string?, string?, string?, string?
        local content, open_err, read_err, close_err
        local main = a.sync(function()
            local fd, oerr = a.wait(open(path)) ---@type number?, string?
            open_err = oerr
            if fd then
                local data, rerr = a.wait(read(fd)) ---@type string?, string?
                content, read_err = data, rerr
                close_err = a.wait(close(fd))
            end
        end)

        a.run(main())
        loop:run()

        os.execute(string.format("chmod 644 %q", path))
        os.remove(path)

        assert.is_nil(open_err)
        assert.is_nil(read_err)
        assert.is_nil(close_err)
        assert.are.equal(expected, content)
    end)

    it("reads large files across GC cycles", function()
        local path = os.tmpname()
        local expected = string.rep("0123456789abcdef", 16384) -- 256 KiB
        local f = assert(io.open(path, "w"))
        f:write(expected)
        f:close()

        local fd, open_err ---@type number?, string?
        loop:fs_open(path, function(res, err)
            fd, open_err = res, err
        end)
        loop:run()
        assert.is_nil(open_err)
        assert.is_number(fd)

        local done = false
        local content, read_err ---@type string?, string?
        loop:fs_read(assert(fd), function(res, err)
            content, read_err = res, err
            done = true
        end)
        while not done do
            collectgarbage()
            loop:run(loop.UV_RUN_ONCE)
        end

        local close_err ---@type string?
        loop:fs_close(assert(fd), function(err)
            close_err = err
        end)
        loop:run()

        os.remove(path)

        assert.is_nil(read_err)
        assert.is_nil(close_err)
        assert.are.equal(expected, content)
    end)
end)

describe("misc", function()
    it("now", function()
        local t1 = loop:now()
        assert.is_number(t1)
        assert.is_true(t1 > 0)
        loop:update_time()
        local t2 = loop:now()
        assert.is_true(t2 >= t1)
    end)

    it("does not expose raw libuv clib functions on loop", function()
        assert.has_error(function()
            return (loop --[[@as table]]).uv_run
        end)
    end)

    it("handles failed poll init before GC", function()
        local poll, err = loop:poll(9999)
        assert.is_nil(poll)
        assert.is_string(err)
        collectgarbage()
        collectgarbage()
    end)

    it("starts and stops a signal handle", function()
        local sig = assert(loop:signal())
        assert.is_nil(sig:start(2, function() end))
        assert.is_nil(sig:stop())
        sig:close()
        loop:run()
    end)
end)

describe("pipe", function()
    it("echo", function()
        local name = "/tmp/test.sock"
        local count = 100

        local listen = a.wrap(function(pipe, backlog, cb)
            pipe:listen(backlog, cb)
        end)
        local connect = a.wrap(function(pipe, host, port, cb)
            pipe:connect(host, port, cb)
        end)
        local write = a.wrap(function(pipe, data, cb)
            pipe:write(data, cb)
        end)
        local read = a.wrap(function(pipe, cb)
            pipe:read_start(function(data)
                pipe:read_stop()
                return cb(data)
            end)
        end)

        local server = a.sync(function()
            local server_pipe = assert(loop:pipe())
            server_pipe:bind(name)
            a.wait(listen(server_pipe, 1))
            local echo_pipe = assert(loop:pipe())
            server_pipe:accept(echo_pipe)

            while true do
                local data = a.wait(read(echo_pipe))
                if data then
                    a.wait(write(echo_pipe, data))
                else
                    echo_pipe:close()
                    break
                end
            end
            server_pipe:close()
        end)

        local client = a.sync(function()
            local client_pipe = assert(loop:pipe())
            a.wait(connect(client_pipe, name))

            local number = 1
            a.wait(write(client_pipe, string.char(number)))

            while true do
                number = assert(string.byte(a.wait(read(client_pipe))))
                if number == count then
                    break
                else
                    number = number + 1
                end
                a.wait(write(client_pipe, string.char(number)))
            end

            client_pipe:shutdown()
            return number
        end)

        os.execute(string.format("rm -f %s", name))

        local main = a.sync(function()
            local _, number = a.wait(a.gather({ server(), client() })) ---@type nil, integer
            return number
        end)

        local result = nil
        main()(function(x) result = x end)
        loop:run()

        assert.are.equal(count, result)
    end)

    it("supports read, write, and second read without re-arming", function()
        local host = "127.0.0.1"
        local port = 8081
        local server_socket = assert(loop:tcp())
        assert.is_nil(server_socket:bind(host, port))

        local echo_socket ---@type Tcp?
        assert.is_nil(server_socket:listen(1, function(listen_err)
            assert.is_nil(listen_err)
            echo_socket = assert(loop:tcp())
            assert.is_nil(server_socket:accept(echo_socket))
            assert.is_nil(echo_socket:read_start(function(data, read_err)
                assert.is_nil(read_err)
                if data then
                    assert.is_nil(echo_socket:write(data))
                else
                    echo_socket:close()
                    server_socket:close()
                end
            end))
        end))

        local client_socket = assert(loop:tcp())
        local received = {} ---@type string[]
        local expected = { "first", "second" }
        local stage = 1
        local buf = ""

        assert.is_nil(client_socket:connect(host, port, function(conn_err)
            assert.is_nil(conn_err)
            assert.is_nil(client_socket:read_start(function(data, read_err)
                assert.is_nil(read_err)
                if not data then return end
                buf = buf .. data
                if buf == expected[stage] then
                    table.insert(received, buf)
                    buf = ""
                    stage = stage + 1
                    if expected[stage] then
                        assert.is_nil(client_socket:write(expected[stage]))
                    else
                        client_socket:close()
                    end
                end
            end))
            assert.is_nil(client_socket:write(expected[stage]))
        end))

        loop:run()
        assert.are.same(expected, received)
    end)

    it("supports back-to-back writes", function()
        local host = "127.0.0.1"
        local port = 8082
        local server_socket = assert(loop:tcp())
        assert.is_nil(server_socket:bind(host, port))

        local chunks = {} ---@type string[]
        assert.is_nil(server_socket:listen(1, function(listen_err)
            assert.is_nil(listen_err)
            local peer = assert(loop:tcp())
            assert.is_nil(server_socket:accept(peer))
            assert.is_nil(peer:read_start(function(data, read_err)
                assert.is_nil(read_err)
                if data then
                    table.insert(chunks, data)
                else
                    peer:close()
                    server_socket:close()
                end
            end))
        end))

        local client_socket = assert(loop:tcp())
        local write_count = 0
        assert.is_nil(client_socket:connect(host, port, function(conn_err)
            assert.is_nil(conn_err)
            local function on_write(write_err)
                assert.is_nil(write_err)
                write_count = write_count + 1
                if write_count == 2 then
                    client_socket:close()
                end
            end
            assert.is_nil(client_socket:write("first-", on_write))
            assert.is_nil(client_socket:write("second", on_write))
        end))

        loop:run()
        assert.are.equal(2, write_count)
        assert.are.equal("first-second", table.concat(chunks))
    end)

    it("returns ip4_addr error on connect", function()
        local client = assert(loop:tcp())
        local err = client:connect("not-an-ip", 8080, function() end)
        assert.is_string(err)
        client:close()
        loop:run()
    end)
end)

describe("socket", function()
    it("echo", function()
        local host = "127.0.0.1"
        local port = 8080
        local count = 100

        local listen = a.wrap(function(socket, backlog, cb)
            socket:listen(backlog, cb)
        end)
        local connect = a.wrap(function(socket, host, port, cb) ---@diagnostic disable-line:redefined-local
            socket:connect(host, port, cb)
        end)
        local write = a.wrap(function(socket, data, cb)
            socket:write(data, cb)
        end)
        local read = a.wrap(function(socket, cb)
            socket:read_start(function(data)
                socket:read_stop()
                return cb(data)
            end)
        end)

        local server = a.sync(function()
            local server_socket = assert(loop:tcp())
            server_socket:bind(host, port)
            a.wait(listen(server_socket, 1))
            local echo_socket = assert(loop:tcp())
            server_socket:accept(echo_socket)

            while true do
                local data = a.wait(read(echo_socket))
                if data then
                    a.wait(write(echo_socket, data))
                else
                    echo_socket:close()
                    break
                end
            end
            server_socket:close()
        end)

        local client = a.sync(function()
            local client_socket = assert(loop:tcp())
            a.wait(connect(client_socket, host, port))

            local number = 1
            a.wait(write(client_socket, string.char(number)))

            while true do
                number = assert(string.byte(a.wait(read(client_socket))))
                if number == count then
                    break
                else
                    number = number + 1
                end
                a.wait(write(client_socket, string.char(number)))
            end

            client_socket:shutdown()
            return number
        end)

        local main = a.sync(function()
            local _, number = a.wait(a.gather({ server(), client() })) ---@type nil, integer
            return number
        end)

        local result = nil
        a.run(main(), function(x) result = x end)
        loop:run()

        assert.are.equal(count, result)
    end)

    it("supports read, write, and second read without re-arming", function()
        local host = "127.0.0.1"
        local port = 8081
        local server_socket = assert(loop:tcp())
        assert.is_nil(server_socket:bind(host, port))

        local echo_socket ---@type Tcp?
        assert.is_nil(server_socket:listen(1, function(listen_err)
            assert.is_nil(listen_err)
            echo_socket = assert(loop:tcp())
            assert.is_nil(server_socket:accept(echo_socket))
            assert.is_nil(echo_socket:read_start(function(data, read_err)
                assert.is_nil(read_err)
                if data then
                    assert.is_nil(echo_socket:write(data))
                else
                    echo_socket:close()
                    server_socket:close()
                end
            end))
        end))

        local client_socket = assert(loop:tcp())
        local received = {} ---@type string[]
        local expected = { "first", "second" }
        local stage = 1
        local buf = ""

        assert.is_nil(client_socket:connect(host, port, function(conn_err)
            assert.is_nil(conn_err)
            assert.is_nil(client_socket:read_start(function(data, read_err)
                assert.is_nil(read_err)
                if not data then return end
                buf = buf .. data
                if buf == expected[stage] then
                    table.insert(received, buf)
                    buf = ""
                    stage = stage + 1
                    if expected[stage] then
                        assert.is_nil(client_socket:write(expected[stage]))
                    else
                        client_socket:close()
                    end
                end
            end))
            assert.is_nil(client_socket:write(expected[stage]))
        end))

        loop:run()
        assert.are.same(expected, received)
    end)

    it("supports back-to-back writes", function()
        local host = "127.0.0.1"
        local port = 8082
        local server_socket = assert(loop:tcp())
        assert.is_nil(server_socket:bind(host, port))

        local chunks = {} ---@type string[]
        assert.is_nil(server_socket:listen(1, function(listen_err)
            assert.is_nil(listen_err)
            local peer = assert(loop:tcp())
            assert.is_nil(server_socket:accept(peer))
            assert.is_nil(peer:read_start(function(data, read_err)
                assert.is_nil(read_err)
                if data then
                    table.insert(chunks, data)
                else
                    peer:close()
                    server_socket:close()
                end
            end))
        end))

        local client_socket = assert(loop:tcp())
        local write_count = 0
        assert.is_nil(client_socket:connect(host, port, function(conn_err)
            assert.is_nil(conn_err)
            local function on_write(write_err)
                assert.is_nil(write_err)
                write_count = write_count + 1
                if write_count == 2 then
                    client_socket:close()
                end
            end
            assert.is_nil(client_socket:write("first-", on_write))
            assert.is_nil(client_socket:write("second", on_write))
        end))

        loop:run()
        assert.are.equal(2, write_count)
        assert.are.equal("first-second", table.concat(chunks))
    end)

    it("returns ip4_addr error on connect", function()
        local client = assert(loop:tcp())
        local err = client:connect("not-an-ip", 8080, function() end)
        assert.is_string(err)
        client:close()
        loop:run()
    end)
end)

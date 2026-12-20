---@diagnostic disable:redefined-local

local a = require("async")

describe("a", function()
    it("example from the readme", function()
        local greet = a.sync(function()
            return "Hello"
        end)

        local separator = a.wrap(function(cb)
            cb(", ")
        end)

        local main = a.sync(function(name)
            local g = a.wait(greet())
            local s = a.wait(separator())
            return g .. s .. name
        end)

        local _, result = a.run(main("World")) ---@type boolean, string?
        assert.are.equal("Hello, World", result)
    end)

    it("queue", function()
        local q = a.queue()

        local putter = a.sync(function(queue)
            for i = 1, 10 do
                queue:put(i)
            end
            queue:put(nil)
            return true
        end)

        local getter = a.sync(function(queue)
            local vals, val = {}, nil
            repeat
                val = a.wait(queue:get())
                table.insert(vals, val)
            until not val
            return vals
        end)

        local main = a.sync(function()
            return a.wait(a.gather({ getter(q), putter(q) }))
        end)

        local _, getter_vals, putter_vals = a.run(main()) ---@type boolean, number[]?, boolean?
        assert.are.same({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }, getter_vals)
        assert.is_true(putter_vals)
    end)

    it("iter", function()
        local q = a.queue()

        local putter = a.sync(function(queue)
            for i = 1, 10 do
                queue:put(i)
            end
            queue:put(nil)
            return true
        end)

        local getter = a.sync(function(queue)
            local vals = {}
            ---@diagnostic disable-next-line:no-unknown
            for val in queue:iter() do
                table.insert(vals, val)
            end
            return vals
        end)

        local main = a.sync(function()
            return a.wait(a.gather({ getter(q), putter(q) }))
        end)

        local _, getter_vals, putter_vals = a.run(main()) ---@type boolean, number[]?, boolean?
        assert.are.same({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }, getter_vals)
        assert.is_true(putter_vals)
    end)


    it("channel", function()
        local tx, rx = a.channel()

        local sender = a.sync(function(tx)
            for i = 1, 10 do
                a.wait(tx:send(i))
            end
            a.wait(tx:send(nil))
            return true
        end)

        local receiver = a.sync(function(rx)
            local vals, val = {}, nil
            while true do
                val = a.wait(rx:recv())
                if val == nil then break end
                table.insert(vals, val)
            end
            return vals
        end)

        local main = a.sync(function()
            return a.wait(a.gather({ sender(tx), receiver(rx) }))
        end)

        local _, tx_vals, rx_vals = a.run(main()) ---@type boolean, boolean?, number[]?
        assert.is_true(tx_vals)
        assert.are.same({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }, rx_vals)
    end)

    it("channel-reverse", function()
        local tx, rx = a.channel()

        local sender = a.sync(function(tx)
            for i = 1, 10 do
                a.wait(tx:send(i))
            end
            a.wait(tx:send(false))
            return true
        end)

        local receiver = a.sync(function(rx)
            local vals, val = {}, nil
            repeat
                val = a.wait(rx:recv())
                table.insert(vals, val or nil)
            until not val
            return vals
        end)

        local main = a.sync(function()
            return a.wait(a.gather({ receiver(rx), sender(tx) }))
        end)

        local _, rx_vals, tx_vals = a.run(main()) ---@type boolean, number[]?, boolean?
        assert.are.same({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }, rx_vals)
        assert.is_true(tx_vals)
    end)

    it("calls the callback with the return of the function", function()
        local f = a.sync(function()
            return 42
        end)

        local _, result = a.run(f()) ---@type boolean, number?
        assert.are.equal(42, result)
    end)

    it("passes argument to the function", function()
        local f = a.sync(function(n)
            return n + 1
        end)

        local _, result = a.run(f(41)) ---@type boolean, number?

        assert.are.equal(42, result)
    end)

    it("passes nil to the function", function()
        local f = a.sync(function(a, b, c)
            assert.are.equal(a, 1)
            assert.are.equal(b, nil)
            assert.are.equal(c, 3)
        end)

        f(1, nil, 3)()
    end)

    it("returns nil from the function", function()
        local f = a.sync(function()
            return 1, nil, 3
        end)

        f()(function(a, b, c)
            assert.are.equal(a, 1)
            assert.are.equal(b, nil)
            assert.are.equal(c, 3)
        end)
    end)

    it("wrap provides callback to function", function()
        local f = a.wrap(function(n, cb)
            cb(n + 1)
        end)

        local _, result = a.run(f(41)) ---@type boolean, number?
        assert.are.equal(42, result)
    end)

    it("wrap passes nil to function", function()
        local f = a.wrap(function(a, b, c, cb)
            assert.are.equal(a, 1)
            assert.are.equal(b, nil)
            assert.are.equal(c, 3)
            cb()
        end)

        f(1, nil, 3)(function() end)
    end)

    it("await returns result of function", function()
        local foo = a.sync(function(n)
            return n + 1
        end)

        local bar = a.sync(function()
            local from_foo = a.wait(foo(41))
            return from_foo + 1
        end)

        local _, result = a.run(bar(41)) ---@type boolean, number?
        assert.are.equal(43, result)
    end)

    it("does not call immediately", function()
        local continue = nil
        local foo = a.wrap(function(cb)
            continue = cb
        end)

        local bar = a.sync(function()
            return a.wait(foo())
        end)

        local calledWith = nil
        bar()(function(n)
            calledWith = n
        end)

        assert.are.equal(nil, calledWith)

        assert(continue)(42)

        assert.are.equal(42, calledWith)
    end)

    it("joins multiple results", function()
        local continueFoo = nil
        local foo = a.wrap(function(cb)
            continueFoo = cb
        end)

        local continueBar = nil
        local bar = a.wrap(function(cb)
            continueBar = cb
        end)

        local baz = a.sync(function()
            return a.wait(a.gather({ foo(), bar() }))
        end)

        local calledWith = nil
        baz()(function(...)
            calledWith = { ... }
        end)

        assert.are.same(nil, calledWith)

        assert(continueFoo)(42)
        assert.are.same(nil, calledWith)

        assert(continueBar)(43)
        assert.are.same({ 42, 43 }, calledWith)
    end)

    it("joins multiple results in another order", function()
        local continueFoo = nil
        local foo = a.wrap(function(cb)
            continueFoo = cb
        end)

        local continueBar = nil
        local bar = a.wrap(function(cb)
            continueBar = cb
        end)

        local baz = a.sync(function()
            return a.wait(a.gather({ foo(), bar() }))
        end)

        local calledWith = nil
        baz()(function(...)
            calledWith = { ... }
        end)

        assert.are.same(nil, calledWith)

        assert(continueBar)(43)
        assert.are.same(nil, calledWith)

        assert(continueFoo)(42)
        assert.are.same({ 42, 43 }, calledWith)
    end)

    it("run propagates errors from async function", function()
        local err_task = a.sync(function()
            error("test error in run")
        end)

        assert.has_error(function()
            a.run(err_task())
        end)
    end)

    it("pcall catches a thrown exception in an async task", function()
        local err_task = a.sync(function()
            error("something went wrong")
        end)

        local ok, err = pcall(function()
            a.run(err_task())
        end)

        ---@cast err string
        assert.is_false(ok)
        assert.is_truthy(string.find(err, "something went wrong"))
    end)
    describe("queue", function()
        it("returns values in the order they were put", function()
            local q = a.queue()
            q:put(1)
            q:put(2)
            q:put(3)
            local got = { a.run(a.sync(function()
                return a.wait(q:get()), a.wait(q:get()), a.wait(q:get())
            end)()) }
            assert.are.same({ true, 1, 2, 3 }, got)
        end)

        it("passes false and nil through", function()
            local q = a.queue()
            q:put(false)
            q:put(nil)
            q:put("last")
            ---@type boolean, any, any, any
            local _, first, second, third = a.run(a.sync(function()
                return a.wait(q:get()), a.wait(q:get()), a.wait(q:get())
            end)())
            assert.are.equal(false, first)
            assert.is_nil(second)
            assert.are.equal("last", third)
        end)

        it("rejects a second task waiting in get", function()
            local q = a.queue()
            a.run(a.sync(function() a.wait(q:get()) end)())
            local ok, err = pcall(a.run, a.sync(function() a.wait(q:get()) end)())
            assert.is_false(ok)
            assert.is_truthy(tostring(err):find("single-producer, single-consumer", 1, true))
        end)
    end)

    describe("channel", function()
        it("rejects a second task waiting in send", function()
            local tx = a.channel()
            a.run(tx:send(1))
            local ok, err = pcall(a.run, a.sync(function() a.wait(tx:send(2)) end)())
            assert.is_false(ok)
            assert.is_truthy(tostring(err):find("waiting in send()", 1, true))
        end)

        it("rejects a second task waiting in recv", function()
            local _, rx = a.channel()
            a.run(rx:recv())
            local ok, err = pcall(a.run, a.sync(function() a.wait(rx:recv()) end)())
            assert.is_false(ok)
            assert.is_truthy(tostring(err):find("waiting in recv()", 1, true))
        end)
    end)

    describe("synchronous completion", function()
        it("does not grow the stack", function()
            local q = a.queue()
            local count = 100000
            for i = 1, count do q:put(i) end
            ---@type boolean, integer
            local _, sum = a.run(a.sync(function()
                local total = 0
                for _ = 1, count do total = total + a.wait(q:get()) --[[@as integer]] end
                return total
            end)())
            assert.are.equal(count * (count + 1) / 2, sum)
        end)
    end)

    describe("gather", function()
        it("keeps false and nil results in position", function()
            local value = a.wrap(function(v, cb) cb(v) end)
            local _, first, second, third = a.run(a.gather({ value(false), value(nil), value(3) })) ---@type boolean, any, any, any
            assert.are.equal(false, first)
            assert.is_nil(second)
            assert.are.equal(3, third)
        end)

        it("can run the same future twice", function()
            local value = a.wrap(function(v, cb) cb(v) end)
            local both = a.gather({ value(1), value(2) })
            assert.are.same({ true, 1, 2 }, { a.run(both) })
            assert.are.same({ true, 1, 2 }, { a.run(both) })
        end)

        it("ignores a future that calls back twice", function()
            local twice = a.wrap(function(cb) cb("a") cb("b") end)
            local continue = nil ---@type function?
            local later = a.wrap(function(cb) continue = cb end)
            local results = nil ---@type table?
            a.run(a.gather({ twice(), later() }), function(...) results = { ... } end)
            assert.is_nil(results)
            assert(continue)("c")
            assert.are.same({ "a", "c" }, results)
        end)
    end)

    describe("errors", function()
        local failing = a.sync(function() error("child failed") end)

        it("can be caught by the awaiting task", function()
            local caught, continued = nil, false ---@type string?, boolean
            a.run(a.sync(function()
                local ok, err = pcall(a.wait, failing())
                caught = not ok and err or nil
                continued = true
            end)())
            assert.is_true(continued)
            assert.is_truthy(tostring(caught):find("child failed", 1, true))
        end)

        it("are delivered through gather", function()
            local caught = nil ---@type string?
            a.run(a.sync(function()
                local ok, err = pcall(a.wait, a.gather({ failing() }))
                caught = not ok and err or nil
            end)())
            assert.is_truthy(tostring(caught):find("child failed", 1, true))
        end)

        it("raised when starting a future are delivered to the task", function()
            local broken = a.wrap(function() error("could not start") end)
            local caught = nil ---@type string?
            a.run(a.sync(function()
                local ok, err = pcall(a.wait, broken())
                caught = not ok and err or nil
            end)())
            assert.is_truthy(tostring(caught):find("could not start", 1, true))
        end)

        it("keep the task traceback without an async.lua prefix", function()
            local ok, err = pcall(a.run, failing())
            assert.is_false(ok)
            assert.is_nil(tostring(err):find("^[^\n]*async%.lua:"))
            assert.is_truthy(tostring(err):find("stack traceback", 1, true))
        end)

        it("report awaiting something that is not a future", function()
            local ok, err = pcall(a.run, a.sync(function() a.wait(42) end)()) ---@diagnostic disable-line: param-type-mismatch
            assert.is_false(ok)
            assert.is_truthy(tostring(err):find("a.wait expects a future, got number", 1, true))
        end)
    end)

    describe("run", function()
        it("returns the results of a synchronous completion", function()
            local add = a.sync(function(x, y) return x + y, "sum" end)
            local results = { a.run(add(1, 2)) }
            assert.are.same({ true, 3, "sum" }, results)
        end)

        it("keeps nil results", function()
            local value = a.wrap(function(cb) cb(nil, 2) end)
            local done, first, second = a.run(value()) ---@type boolean, any, any
            assert.is_true(done)
            assert.is_nil(first)
            assert.are.equal(2, second)
        end)

        it("returns false while the future is pending", function()
            local continue = nil ---@type function?
            local later = a.wrap(function(cb) continue = cb end)
            local result = nil ---@type any
            local done, value = a.run(later(), function(v) result = v end) ---@type boolean, any
            assert.is_false(done)
            assert.is_nil(value)
            assert(continue)("late")
            assert.are.equal("late", result) -- the callback still runs
        end)
    end)

    it("can run a task future twice", function()
        local double = a.sync(function(x) return x * 2 end)
        local future = double(21) ---@type function
        assert.are.same({ true, 42 }, { a.run(future) })
        assert.are.same({ true, 42 }, { a.run(future) })
    end)
end)

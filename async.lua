-- Lua 5.2+ compat API without patching the global table library
local pack = table.pack or function(...) return { n = select("#", ...), ... } end
local unpack = table.unpack or unpack ---@diagnostic disable-line: deprecated

-- A future is a function called as future(cb, err_cb).
--   cb(...)       receives the results when the future completes
--   err_cb(err)   optional; receives the error of a failed task. Without it the
--                 error is raised where the task fails.
-- Tasks and gather pass their own error handler to every future they await, so an
-- error travels back up the chain of awaiting tasks and is raised from a.wait.

---resumes a task with an error to raise from a.wait; never leaves this module
local FAILED = {}

---hand an error to the error handler, or raise it if there is none
---@param err_cb fun(err: any)?
---@param err any
local function fail(err_cb, err)
    if err_cb then return err_cb(err) end
    error(err, 0)
end

---Converts a function into a task. This task can await other futures
---internally. The returned task is a future that can be awaited, and can be
---run more than once.
---@param fn function A function that is not run until the task is polled
---@return function A task with a poll function that calls cb when finished
local function async(fn)
    return function(...)
        local params = pack(...)
        return function(cb, err_cb)
            local thread = coroutine.create(fn)
            local ready = nil ---@type { n: integer, [integer]: any }? results of a synchronous completion
            local stepping = false -- inside the resume loop
            local step ---@type fun(ok: boolean, first: any, ...): boolean defined below

            ---resume the task until it waits for a future that has not completed yet.
            ---Synchronous completions loop here instead of recursing, so the stack
            ---does not grow with the number of awaits.
            ---@param args { n: integer, [integer]: any }
            local function loop(args)
                stepping = true
                while step(coroutine.resume(thread, unpack(args, 1, args.n))) do
                    args = assert(ready)
                end
                stepping = false
            end

            ---completion callback passed to every future the task awaits
            local function poll(...)
                if stepping then
                    ready = pack(...) -- completed synchronously: the loop resumes with it
                elseif coroutine.status(thread) == "suspended" then
                    loop(pack(...))
                end -- a dead task ignores repeated callbacks
            end

            ---error callback passed to every future the task awaits
            local function poll_error(err)
                poll(FAILED, err)
            end

            ---handle the result of one resume
            ---@return boolean again resume again with the results in ready
            function step(ok, first, ...)
                if not ok then
                    stepping = false
                    local err = first
                    if type(err) == "string" then err = debug.traceback(thread, err) end
                    fail(err_cb, err)
                    return false
                end
                if coroutine.status(thread) == "dead" then
                    stepping = false
                    if cb then cb(first, ...) end
                    return false
                end

                -- the task called a.wait(first)
                ready = nil
                if type(first) ~= "function" then
                    ready = pack(FAILED, ("a.wait expects a future, got %s"):format(type(first)))
                else
                    local started, err = pcall(first, poll, poll_error)
                    if not started then ready = pack(FAILED, err) end
                end
                return ready ~= nil
            end

            return loop(params)
        end
    end
end

---Converts a function into a future that completes when cb is called. The
---function needs a callback as the last param and must call it to complete.
---@param fn function A function that registers a callback for a future event
---@return function A future that completes when the callback is called
local function wrap(fn)
    return function(...)
        local params = pack(...) ---@type { n: integer, [integer]: any }
        return function(cb)
            params[params.n + 1] = cb
            return fn(unpack(params, 1, params.n + 1))
        end
    end
end

---Return one future that completes when all provided futures are done.
---Each result is the single value its future completed with, or a packed table
---when it completed with more than one. If a future fails, the gather fails with
---the same error and ignores the remaining results.
---@param futures function[] A list of futures
---@return function A future that runs all provided futures to completion.
local function gather(futures)
    return function(cb, err_cb)
        local total = #futures
        if total == 0 then
            if cb then cb() end
            return
        end

        local finished, failed = 0, false
        local results, done = {}, {} ---@type any[], boolean[]

        local function on_failure(err)
            if failed or finished == total then return end
            failed = true
            return fail(err_cb, err)
        end

        for i, future in ipairs(futures) do
            future(function(...)
                if failed or done[i] then return end -- ignore repeated callbacks
                done[i] = true
                if select("#", ...) <= 1 then
                    results[i] = (...)
                else
                    results[i] = pack(...)
                end
                finished = finished + 1
                if finished == total and cb then
                    return cb(unpack(results, 1, total))
                end
            end, on_failure)
            if failed then break end -- do not start more work after a failure
        end
    end
end

---Raise an error from a failed future in the awaiting task
---@param first any
---@param ... any
---@return any ...
local function check(first, ...)
    if first == FAILED then error((...), 0) end
    return first, ...
end

---Yield to a provided future and return when it completes. Raises the error of a
---failed task, so it can be caught with pcall inside the awaiting task.
---@param future function A future
---@return any ... The results from the future completion callback
local function await(future)
    return check(coroutine.yield(future))
end

---Start the execution of a future. This function does not block. An error from
---the future is raised where it fails, since there is no task to deliver it to.
---@param future function A future to run
---@param cb function|nil An optional callback to be called on completion
---@return boolean done true if the future completed before run returned
---@return any ... the results of the future, if it completed
local function run(future, cb)
    local running, results = true, nil ---@type boolean, { n: integer, [integer]: any }?
    future(function(...)
        if running then results = pack(...) end -- only kept for a synchronous completion
        if cb then return cb(...) end
    end)
    running = false
    if results then return true, unpack(results, 1, results.n) end
    return false
end

---marker for a nil value stored in a queue
local NIL = {}

local function noop() end

---Async queue with a regular put method and an async get method that can be
---awaited. Values come out in the order they were put.
---
---Queues are single-producer, single-consumer: only one task may wait in get()
---at a time. The queue is unbounded.
---@class Queue
---@field items any[]
---@field head integer
---@field tail integer
---@field waiting function|false
---@field get fun(self: Queue): function future that completes with the next value
---@field put fun(self: Queue, value: any)
---@field iter fun(self: Queue): fun(): any
local Queue = {
    __index = {
        ---Get a value from the queue async
        ---@param self Queue
        ---@param cb function?
        get = wrap(function(self, cb)
            if self.head > self.tail then
                assert(not self.waiting,
                    "queue already has a task waiting in get() (queues are single-producer, single-consumer)")
                self.waiting = cb or noop
                return
            end
            local value = self.items[self.head]
            self.items[self.head] = nil
            self.head = self.head + 1
            if self.head > self.tail then self.head, self.tail = 1, 0 end -- empty: reuse the slots
            if value == NIL then value = nil end
            if cb then return cb(value) end
        end),

        ---Put a value into the queue sync
        ---@param self Queue
        ---@param value any
        put = function(self, value)
            local cb = self.waiting
            if cb then
                self.waiting = false
                return cb(value)
            end
            self.tail = self.tail + 1
            self.items[self.tail] = value == nil and NIL or value
        end,

        ---Iterate over values in the queue. The loop ends when it gets nil, so put(nil)
        ---closes an iteration.
        ---@param self Queue
        ---@return fun(): any
        iter = function(self)
            return function()
                return await(self:get())
            end
        end
    }
}

---Returns an async queue.
---@return Queue
local function queue()
    return setmetatable({ items = {}, head = 1, tail = 0, waiting = false }, Queue)
end

---@class Sender
---@field send fun(self: Sender, value: any): function future that completes when the value is received
---@field rx Receiver?
---@field default function?

---@class Receiver
---@field recv fun(self: Receiver): function future that completes with the received value
---@field tx Sender?
---@field default function?

---Returns a linked async channel sender and receiver.
---The channel transfers a single value at a time. The sender will await until
---the receiver reads and the receiver will await until the sender writes.
---
---Channels are single-producer, single-consumer: only one task may wait in
---send() and one in recv() at a time.
---@return Sender
---@return Receiver
local function channel()
    local tx = { ---@type Sender
        ---Send a value to the receiver async
        ---@param self Sender
        ---@param value any
        ---@param send_cb function?
        send = wrap(function(self, value, send_cb)
            assert(self.rx.recv == self.rx.default,
                "channel already has a task waiting in send() (channels are single-producer, single-consumer)")
            ---Set the receivers recv function
            ---@param self Receiver
            ---@param recv_cb function?
            ---@diagnostic disable-next-line: redefined-local
            self.rx.recv = wrap(function(self, recv_cb)
                self.recv = self.default
                if send_cb then send_cb() end
                return recv_cb and recv_cb(value)
            end)
        end)
    }
    local rx = { ---@type Receiver
        ---Receive a value from the Sender async
        ---@param self Receiver
        ---@param recv_cb function?
        recv = wrap(function(self, recv_cb)
            assert(self.tx.send == self.tx.default,
                "channel already has a task waiting in recv() (channels are single-producer, single-consumer)")
            ---Set the senders send function
            ---@param self Sender
            ---@param value any
            ---@param send_cb function?
            ---@diagnostic disable-next-line: redefined-local
            self.tx.send = wrap(function(self, value, send_cb)
                self.send = self.default
                if recv_cb then recv_cb(value) end
                return send_cb and send_cb()
            end)
        end)
    }
    tx.default, rx.default = tx.send, rx.recv
    tx.rx, rx.tx = rx, tx
    return tx, rx
end

return {
    sync = async,
    wait = await,
    wrap = wrap,

    gather = gather,
    run = run,

    queue = queue,
    channel = channel,
}

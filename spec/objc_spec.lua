local objc = require("objc")
local ffi = require("ffi")

---Call fn and return the error message it raises
---@param fn function
---@return string
local function error_of(fn)
    local ok, err = pcall(fn)
    assert(not ok, "expected an error")
    return tostring(err)
end

---Check that text contains a plain substring
---@param text string
---@param substring string
local function contains(text, substring)
    assert(text:find(substring, 1, true), ("'%s' does not contain '%s'"):format(text, substring))
end

---@param str string
---@return id
local function NSString(str)
    return objc.NSString:stringWithUTF8String(str)
end

describe("objc", function()
    local pool ---@type id

    setup(function()
        objc.loadFramework("Foundation")
        pool = objc.NSAutoreleasePool:alloc():init() ---@type id
    end)

    teardown(function()
        pool:drain()
    end)

    it("should load a framework", function()
        objc.loadFramework("Foundation")
        assert.is_not_nil(objc.NSObject)
    end)

    it("should get a class", function()
        local NSObject = objc.Class("NSObject")
        assert.is_not_nil(NSObject)
        assert.are.equal("NSObject", tostring(NSObject))
    end)

    it("should get a selector", function()
        local description = objc.SEL("description")
        assert.is_not_nil(description)
        assert.are.equal("description", tostring(description))
    end)

    it("should send a message to a class", function()
        local NSObject = objc.Class("NSObject")
        local obj = objc.msgSend(NSObject, "alloc")
        assert.is_not_nil(obj)
    end)

    it("should send a message to an instance", function()
        local obj = objc.NSObject:alloc():init() ---@type id
        local description = obj:description() ---@type id
        assert.is_not_nil(description)
        assert.is_not_nil(ffi.string(description:UTF8String()):match("^<NSObject: 0x[0-9a-f]+>$"))
    end)

    it("should create a new class and add a method", function()
        local MyClass = objc.newClass("MyClass", "NSObject")
        assert.is_not_nil(MyClass)
        assert.are.equal("MyClass", tostring(MyClass))

        local instance = MyClass:alloc():init() ---@type id
        assert.is_not_nil(instance)

        local function myMethod(self, cmd)
            assert.are.equal(instance, self)
            assert.are.equal("myMethod", tostring(cmd))
            return 42
        end
        objc.addMethod(MyClass, "myMethod", "i@:", myMethod)

        local result = instance:myMethod() ---@type number
        assert.are.equal(42, result)
    end)

    it("can swizzle class method", function()
        local MyOtherClass = objc.newClass("MyOtherClass", "NSObject")
        local instance = MyOtherClass:alloc():init() ---@type id

        local MyOtherMethod = objc.addMethod(
            MyOtherClass, "myOtherMethod", "i@:",
            function() return 6 end)
        assert.are.equal(6, instance:myOtherMethod())

        MyOtherMethod:set(function() return 7 end)
        assert.are.equal(7, instance:myOtherMethod())
    end)

    it("should convert a null pointer to nil", function()
        local null_ptr = objc.ptr(ffi.cast("void*", 0))
        assert.is_nil(null_ptr)
    end)

    it("should keep false when converting null pointers", function()
        assert.are.equal(false, objc.ptr(false))
    end)

    describe("type encodings", function()
        it("should call a oneway void method", function()
            local obj = objc.NSObject:alloc():init() ---@type id
            assert.is_nil(obj:release()) -- encoded as Vv
        end)

        it("should pass a void pointer", function()
            local bytes = ffi.new("uint8_t[3]", { 1, 2, 3 }) ---@type ffi.cdata*
            local data = objc.NSData:dataWithBytes_length(bytes, 3) ---@type id -- r^v
            local out = ffi.new("uint8_t[3]")
            data:getBytes_length(out, 3) -- ^v
            assert.are.same({ 1, 2, 3 }, { out[0], out[1], out[2] })
        end)

        it("should pass an NSError out parameter", function()
            local manager = objc.NSFileManager:defaultManager() ---@type id
            local err = ffi.new("id[1]")
            local contents = manager:contentsOfDirectoryAtPath_error(NSString("/nonexistent"), err) ---@type id? -- ^@
            assert.is_nil(contents)
            assert.is_not_nil(objc.ptr(err[0]))
            assert.is_nil(manager:contentsOfDirectoryAtPath_error(NSString("/nonexistent"), nil))
        end)

        it("should pass a struct argument", function()
            local str = NSString("hello world")
            local hello = str:substringWithRange(ffi.new("NSRange", 0, 5)) ---@type id
            assert.are.equal("hello", ffi.string(hello:UTF8String()))
        end)

        it("should return a struct", function()
            local range = NSString("hello world"):rangeOfString(NSString("world")) ---@type { location: ffi.cdata*, length: ffi.cdata* }
            assert.are.equal(6, tonumber(range.location))
            assert.are.equal(5, tonumber(range.length))
        end)

        it("should report an undeclared struct", function()
            contains(error_of(function() objc.NSValue:valueWithEdgeInsets(nil) end),
                "struct NSEdgeInsets, which is not declared")
        end)

        it("should retry a signature once the struct is declared", function()
            -- failed signatures are not cached, so declaring the struct fixes the next call
            ffi.cdef("struct NSEdgeInsets { CGFloat top; CGFloat left; CGFloat bottom; CGFloat right; };")
            local insets = ffi.new("struct NSEdgeInsets", 1, 2, 3, 4)
            local value = objc.NSValue:valueWithEdgeInsets(insets) ---@type id
            assert.are.equal(3, value:edgeInsetsValue().bottom)
        end)
    end)

    describe("properties", function()
        it("should read properties with method syntax", function()
            local obj = objc.NSObject:alloc():init() ---@type id
            assert.is_not_nil(obj:description())
            assert.are.equal(11, tonumber(NSString("hello world"):length()))
            assert.are.equal(1, tonumber(objc.NSArray:arrayWithObject(obj):count()))
        end)

        it("should use a custom getter name", function()
            local operation = objc.NSOperation:alloc():init() ---@type id
            assert.are.equal(false, operation:executing()) -- getter=isExecuting
            assert.are.equal(false, operation:isExecuting())
        end)

        it("should set a property", function()
            local operation = objc.NSOperation:alloc():init() ---@type id
            operation.name = NSString("worker")
            assert.are.equal("worker", ffi.string(operation:name():UTF8String()))
        end)
    end)

    describe("BOOL", function()
        it("should return Lua booleans", function()
            local obj = objc.NSObject:alloc():init() ---@type id
            assert.are.equal(true, obj:isEqual(obj))
            assert.are.equal(false, obj:isEqual(NSString("other")))
        end)

        it("should accept Lua booleans", function()
            assert.are.equal(true, objc.NSNumber:numberWithBool(true):boolValue())
            assert.are.equal(false, objc.NSNumber:numberWithBool(false):boolValue())
        end)
    end)

    describe("selectors", function()
        it("should send a selector containing an underscore verbatim", function()
            local Underscore = objc.newClass("UnderscoreClass")
            objc.addMethod(Underscore, "my_method", "i@:", function() return 9 end)
            assert.are.equal(9, objc.msgSend(Underscore:alloc():init(), "my_method"))
        end)
    end)

    describe("strings", function()
        it("should convert Lua strings for object parameters", function()
            assert.are.equal(true, NSString("hello"):isEqualToString("hello"))
            assert.are.equal(false, NSString("hello"):isEqualToString("world"))
        end)

        it("should keep embedded NULs", function()
            local str = objc.NSString:stringWithString("a\0b") ---@type id
            assert.are.equal(3, tonumber(str:length()))
        end)

        it("should reject invalid UTF-8", function()
            contains(error_of(function() objc.NSString:stringWithString("\255") end),
                "argument 1 of 'stringWithString:' is not valid UTF-8")
        end)

        it("should convert strings assigned to properties", function()
            local operation = objc.NSOperation:alloc():init() ---@type id
            operation.name = "converted"
            assert.are.equal("converted", ffi.string(operation:name():UTF8String()))
        end)

        it("should leave strings kept by the callee alive", function()
            local array = objc.NSMutableArray:array() ---@type id
            array:addObject("kept")
            collectgarbage()
            assert.are.equal("kept", ffi.string(array:objectAtIndex(0):UTF8String()))
        end)

        it("should convert strings returned by Lua methods", function()
            local Named = objc.newClass("NamedClass")
            objc.addMethod(Named, "name", "@@:", function() return "from lua" end)
            local name = Named:alloc():init():name() ---@type id
            assert.are.equal("from lua", ffi.string(name:UTF8String()))
        end)
    end)

    describe("super", function()
        it("should call the superclass init from an override", function()
            local Base = objc.newClass("SuperBase")
            local initialized = false
            objc.addMethod(Base, "init", "@@:", function(self)
                self = objc.super(self, Base):init() ---@type id
                initialized = true
                return self
            end)
            local instance = Base:alloc():init() ---@type id
            assert.is_true(initialized)
            assert.are.equal("SuperBase", tostring(instance))
        end)

        it("should call the superclass of the defining class, not of self", function()
            local Parent = objc.newClass("SuperParent")
            objc.addMethod(Parent, "description", "@@:", function(self)
                local description = objc.super(self, Parent):description() ---@type id
                return "parent " .. ffi.string(description:UTF8String())
            end)
            local Child = objc.newClass("SuperChild", Parent)
            objc.addMethod(Child, "description", "@@:", function(self)
                local description = objc.super(self, Child):description() ---@type id
                return "child " .. ffi.string(description:UTF8String())
            end)

            local text = ffi.string(Child:alloc():init():description():UTF8String())
            assert.is_not_nil(text:match("^child parent <SuperChild: 0x[0-9a-f]+>$"))
        end)

        it("should call superclass class methods", function()
            local Factory = objc.newClass("SuperFactory")
            local instance = objc.super(Factory, Factory):new() ---@type id -- +[NSObject new]
            assert.are.equal("SuperFactory", tostring(instance))
            instance:release()
        end)

        it("should send a verbatim selector with msgSendSuper", function()
            local Verbatim = objc.newClass("SuperVerbatim")
            local result = objc.msgSendSuper(Verbatim:alloc():init(), Verbatim, "isEqual:", nil) ---@type boolean
            assert.are.equal(false, result)
        end)

        it("should report a class without a superclass", function()
            local obj = objc.NSObject:alloc():init() ---@type id
            contains(error_of(function() objc.super(obj, "NSObject"):description() end), "NSObject has no superclass")
        end)
    end)

    describe("proxies", function()
        it("should call a selector forwarded with forwardingTargetForSelector:", function()
            local Forwarder = objc.newClass("ForwarderClass")
            local target = NSString("hello")
            objc.addMethod(Forwarder, "forwardingTargetForSelector:", "@@::", function() return target end)

            local forwarder = Forwarder:alloc():init() ---@type id
            assert.are.equal(5, tonumber(forwarder:length()))
            assert.are.equal("HELLO", ffi.string(forwarder:uppercaseString():UTF8String()))
        end)

        it("should call a selector described by methodSignatureForSelector:", function()
            ffi.cdef("id objc_getProtocol(const char *name);")
            local target = objc.NSMutableArray:array() ---@type id
            local protocol = ffi.C.objc_getProtocol("NSMutableCopying") ---@type id
            -- NSProtocolChecker is an NSProxy subclass
            local checker = objc.NSProtocolChecker:protocolCheckerWithTarget_protocol(target, protocol) ---@type id
            local copy = checker:mutableCopyWithZone(nil) ---@type id
            assert.are.equal(0, tonumber(copy:count()))
            copy:release()
        end)

        it("should still report selectors nobody responds to", function()
            local obj = objc.NSObject:alloc():init() ---@type id
            contains(error_of(function() obj:noSuchForwardedMethod() end),
                "NSObject instance does not respond to 'noSuchForwardedMethod'")
        end)
    end)

    describe("errors", function()
        it("should find a class created after a failed lookup", function()
            -- failed class lookups are not cached
            error_of(function()
                local _ = objc.LateClass ---@type Class
            end)
            objc.newClass("LateClass")
            assert.are.equal("LateClass", tostring(objc.LateClass))
        end)

        it("should name an unknown class", function()
            local err = error_of(function()
                local _ = objc.NoSuchClass ---@type Class
            end)
            contains(err, "class 'NoSuchClass' not found")
            contains(err, "objc_spec.lua") -- reported at the caller
        end)

        it("should name an unknown selector", function()
            local obj = objc.NSObject:alloc():init() ---@type id
            local err = error_of(function()
                local _ = obj:noSuchMethod() ---@type any
            end)
            contains(err, "NSObject instance does not respond to 'noSuchMethod'")
            contains(err, "objc_spec.lua")
        end)

        it("should name a duplicate class", function()
            objc.newClass("DuplicateClass")
            contains(error_of(function() objc.newClass("DuplicateClass") end), "class 'DuplicateClass' already exists")
        end)

        it("should reject variadic methods", function()
            local format = NSString("%@")
            contains(error_of(function() objc.NSString:stringWithFormat(format, format) end),
                "variadic methods are not supported")
        end)

        it("should reject nil for a non-pointer argument", function()
            contains(error_of(function() objc.NSNumber:numberWithDouble(nil) end),
                "argument 1 of 'numberWithDouble:' is nil but must be double")
        end)

        it("should require ':' to call a method", function()
            local obj = objc.NSObject:alloc():init() ---@type id
            contains(error_of(function() obj.description() end), "use ':' to call method 'description'")
        end)
    end)

    describe("addMethod", function()
        it("should accept multi-character encodings and frame offsets", function()
            local Encoded = objc.newClass("EncodedClass")
            local label = "hello"
            objc.addMethod(Encoded, "label", "r*@:", function() return label end)
            objc.addMethod(Encoded, "fill:", "v24@0:8^i16", function(_, _, p)
                local int = ffi.cast("int*", p) ---@type { [integer]: integer }
                int[0] = 42
            end)

            local instance = Encoded:alloc():init() ---@type id
            assert.are.equal("hello", ffi.string(instance:label()))
            local number = ffi.new("int[1]")
            instance:fill(number)
            assert.are.equal(42, number[0])
        end)

        it("should pass nil for NULL arguments", function()
            local Nullable = objc.newClass("NullableClass")
            local received = "unset" ---@type any
            objc.addMethod(Nullable, "take:", "v@:@", function(_, _, obj) received = obj end)
            Nullable:alloc():init():take(nil)
            assert.is_nil(received)
        end)

        it("should raise implementation errors when the call returns", function()
            local Failing = objc.newClass("FailingClass")
            local should_fail = true
            objc.addMethod(Failing, "fail", "i@:", function()
                if should_fail then error("failure in lua") end
                return 1
            end)

            local instance = Failing:alloc():init() ---@type id
            contains(error_of(function() instance:fail() end), "failure in lua")

            should_fail = false
            assert.are.equal(1, instance:fail()) -- the pending error was cleared
        end)

        it("should wait for the outermost call before raising", function()
            local Nested = objc.newClass("NestedClass")
            local continued = false
            objc.addMethod(Nested, "inner", "v@:", function() error("inner failure") end)
            objc.addMethod(Nested, "outer", "v@:", function(self)
                self:inner() -- returns normally inside the outer call
                continued = true
            end)

            local instance = Nested:alloc():init() ---@type id
            contains(error_of(function() instance:outer() end), "inner failure")
            assert.is_true(continued)
        end)

        it("should stop the run loop and raise when it returns", function()
            local Ticker = objc.newClass("TickerClass")
            objc.addMethod(Ticker, "tick:", "v@:@", function() error("failure in timer") end)
            local target = Ticker:alloc():init() ---@type id
            objc.NSTimer:scheduledTimerWithTimeInterval_target_selector_userInfo_repeats(0.01, target, "tick:", nil, false)

            local run_loop = objc.NSRunLoop:currentRunLoop() ---@type id
            local mode = "kCFRunLoopDefaultMode"
            local limit = objc.NSDate:dateWithTimeIntervalSinceNow(5.0) ---@type id
            local start = os.time()
            contains(error_of(function() run_loop:runMode_beforeDate(mode, limit) end), "failure in timer")
            assert.is_true(os.time() - start < 5) -- stopped by the error, not the limit
        end)

        it("should reject structs passed by value", function()
            local Struct = objc.newClass("StructClass")
            contains(error_of(function() objc.addMethod(Struct, "rect", "{CGRect=dddd}@:", function() end) end),
                "passes struct CGRect by value")
        end)

        it("should check the argument count against the selector", function()
            local Count = objc.newClass("CountClass")
            contains(error_of(function() objc.addMethod(Count, "take:", "v@:", function() end) end),
                "'take:' takes 3 argument(s) including self and _cmd, but 'v@:' declares 2")
        end)
    end)
end)

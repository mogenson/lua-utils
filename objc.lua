local ffi = require("ffi")
local C = ffi.C

-- arm64 only: no objc_msgSend_stret variants, and BOOL is a C bool
assert(jit.os == "OSX" and jit.arch == "arm64", "objc.lua supports arm64 macOS only")

-- Lua 5.2+ compat API without patching the global table library
local pack = table.pack or function(...) return { n = select("#", ...), ... } end
local unpack = table.unpack or unpack ---@diagnostic disable-line: deprecated

---@class Method: ffi.cdata*
---@class SEL: ffi.cdata*

---@class Class: ffi.cdata*
---@field [string] any

---@class id: ffi.cdata*
---@field [string] any

ffi.cdef([[
// types
typedef bool          BOOL;
typedef double        CGFloat;
typedef long          NSInteger;
typedef unsigned long NSUInteger;
typedef struct objc_class    *Class;
typedef struct objc_object   *id;
typedef struct objc_selector *SEL;
typedef struct objc_method   *Method;
typedef struct objc_property *objc_property_t;
typedef id                   (*IMP) (id, SEL, ...);
typedef struct CGPoint { CGFloat x; CGFloat y; } CGPoint;
typedef struct CGSize { CGFloat width; CGFloat height; } CGSize;
typedef struct CGRect { CGPoint origin; CGSize size; } CGRect;
typedef struct _NSRange { NSUInteger location; NSUInteger length; } NSRange;

// API
BOOL class_addMethod(Class cls, SEL name, IMP imp, const char *types);
Class objc_allocateClassPair(Class superclass, const char *name, size_t extraBytes);
Class objc_lookUpClass(const char *name);
Class object_getClass(id obj);
Method class_getClassMethod(Class cls, SEL name);
Method class_getInstanceMethod(Class cls, SEL name);
SEL sel_registerName(const char *str);
char * method_copyArgumentType(Method m, unsigned int index);
char * method_copyReturnType(Method m);
char * property_copyAttributeValue(objc_property_t property, const char *attributeName);
const char * class_getName(Class cls);
const char * object_getClassName(id obj);
const char * sel_getName(SEL sel);
objc_property_t class_getProperty(Class cls, const char *name);
unsigned int method_getNumberOfArguments(Method m);
void free(void *ptr);
void objc_msgSend(void);
void objc_registerClassPair(Class cls);
Class class_getSuperclass(Class cls);
struct objc_super { id receiver; Class super_class; };
void objc_msgSendSuper(void);

// run loops, used to stop the loop when a method implementation raises an error
typedef struct __CFRunLoop *CFRunLoopRef;
CFRunLoopRef CFRunLoopGetCurrent(void);
void CFRunLoopStop(CFRunLoopRef rl);
extern id NSApp;
]])

assert(ffi.load("/usr/lib/libobjc.A.dylib", true))

local id_t = ffi.typeof("id")
local class_t = ffi.typeof("Class")
local sel_t = ffi.typeof("SEL")
local imp_t = ffi.typeof("IMP")
local uintptr_t = ffi.typeof("uintptr_t")

---create a table that builds values on first use and caches them
---  t[key]       builds with build(key)
---  t(key, ...)  builds with build(key, ...) when the builder needs more than the key
---Only non-nil results are cached, so a failed (nil, error) build is retried next time.
---Keys must be strings or numbers: every cdata is a distinct Lua object.
---@param build fun(key: any, ...): any, string?
---@return table
local function memoize(build)
    local function fetch(self, key, ...)
        local value = rawget(self, key)
        if value ~= nil then return value end
        local err ---@type string?
        value, err = build(key, ...)
        if value ~= nil then rawset(self, key, value) end
        return value, err
    end
    return setmetatable({}, { __index = fetch, __call = fetch })
end

---parsed C types keyed by type definition
local ctypes = memoize(ffi.typeof)

---cast an object to C type using cached type
---@param typedef string C type definition
---@param object any object to cast
---@return ffi.cdata*
local function cast(typedef, object)
    return ffi.cast(ctypes[typedef], object)
end

---convert a NULL pointer to nil, leaving every other value (including false) unchanged
---@generic T
---@param p T
---@return T?
local function ptr(p)
    if p == nil then return nil end
    return p
end

---copy a C string allocated by the runtime into Lua and free it
---@param char_ptr ffi.cdata*
---@return string
local function copy_string(char_ptr)
    local str = ffi.string(char_ptr)
    C.free(char_ptr)
    return str
end

---check if a value is a Class or object that can receive messages
---@param value any
---@return boolean
local function is_receiver(value)
    return type(value) == "cdata" and (ffi.istype(id_t, value) or ffi.istype(class_t, value))
end

------------------------------------------------------------------------------
-- type encodings
------------------------------------------------------------------------------

local primitives = {
    ["c"] = "char",
    ["i"] = "int",
    ["s"] = "short",
    ["l"] = "int32_t", -- long is 32 bits in type encodings, 64-bit integers are q / Q
    ["q"] = "NSInteger",
    ["C"] = "unsigned char",
    ["I"] = "unsigned int",
    ["S"] = "unsigned short",
    ["L"] = "uint32_t",
    ["Q"] = "NSUInteger",
    ["f"] = "float",
    ["d"] = "double",
    ["B"] = "BOOL",
    ["v"] = "void",
    ["*"] = "const char*", -- const so Lua strings convert implicitly
    ["#"] = "Class",
    [":"] = "SEL",
}

-- const, in, inout, out, bycopy, byref, oneway, atomic
local qualifier_pattern = "^[rnNoORVA]*()"

---return the position of the bracket closing the aggregate that opens at pos
---@param enc string
---@param pos integer
---@return integer
local function closing(enc, pos)
    local depth, quoted = 0, false
    for i = pos, #enc do
        local ch = enc:sub(i, i)
        if ch == '"' then
            quoted = not quoted -- field names, as in {CGPoint="x"d"y"d}
        elseif not quoted then
            if ch == "{" or ch == "(" or ch == "[" then
                depth = depth + 1
            elseif ch == "}" or ch == ")" or ch == "]" then
                depth = depth - 1
                if depth == 0 then return i end
            end
        end
    end
    error(("unbalanced type encoding '%s'"):format(enc), 0)
end

---return the position after the type that starts at pos, without interpreting it
---@param enc string
---@param pos integer
---@return integer
local function skip_type(enc, pos)
    pos = enc:match(qualifier_pattern, pos) ---@type integer
    local first = enc:sub(pos, pos)
    if first == "" then
        error(("truncated type encoding '%s'"):format(enc), 0)
    elseif first == "^" then
        return skip_type(enc, pos + 1)
    elseif first == "{" or first == "(" or first == "[" then
        return closing(enc, pos) + 1
    elseif first == "b" then
        return enc:match("^%d*()", pos + 1) ---@type integer
    elseif first == "@" then
        local second = enc:sub(pos + 1, pos + 1)
        if second == "?" then return pos + 2 end -- block
        if second == '"' then                   -- @"ClassName"
            return assert(enc:find('"', pos + 2, true), "unterminated class name") + 1
        end
    end
    return pos + 1
end

---parse the type that starts at pos into a C type
---@param enc string type encoding, e.g. "@" or "v24@0:8^v16"
---@param pos integer
---@return string? c_type nil if the encoding is not supported
---@return integer next_pos position after the type and any frame offset
---@return string raw the encoding of this one type
local function parse_type(enc, pos)
    local qualifiers, at = enc:match("^([rnNoORVA]*)()", pos) ---@type string, integer
    local first = enc:sub(at, at)
    local next_pos = skip_type(enc, at)
    local raw = enc:sub(pos, next_pos - 1)
    local c_type = nil ---@type string?
    if primitives[first] then
        c_type = primitives[first]
    elseif first == "@" then
        c_type = "id" -- objects, @"ClassName" and blocks
    elseif first == "^" then
        c_type = qualifiers:find("r", 1, true) and "const void*" or "void*"
    elseif first == "{" or first == "(" then
        local tag = enc:match("^[{(]([%w_]+)", at) ---@type string?
        if tag then c_type = (first == "{" and "struct " or "union ") .. tag end
    end
    next_pos = enc:match("^%-?%d*()", next_pos) ---@type integer -- frame offset, as in "v24@0:8"
    return c_type, next_pos, raw
end

---check if a struct or union type has been declared with a complete definition
---@param c_type string
---@return boolean
local function is_declared(c_type)
    local ok, size = pcall(ffi.sizeof, c_type)
    return ok and size ~= nil
end

---check if a C type is a pointer that accepts nil (NULL)
---@param c_type string
---@return boolean
local function is_pointer(c_type)
    return c_type == "id" or c_type == "Class" or c_type == "SEL" or c_type:find("%*$") ~= nil
end

---check if a C type is a struct or union passed by value
---@param c_type string
---@return boolean
local function is_aggregate(c_type)
    return c_type:find("^struct ") ~= nil or c_type:find("^union ") ~= nil
end

------------------------------------------------------------------------------
-- classes and selectors
------------------------------------------------------------------------------

---classes keyed by name. Classes are never unloaded, and misses are not cached, so
---classes from frameworks loaded or created later are still found.
local classes = memoize(function(name) return ptr(C.objc_lookUpClass(name)) end)

---selectors keyed by name
local selectors = memoize(C.sel_registerName)

---return a Class from name or object
---@param name string | Class | id
---@return Class
local function cls(name)
    if type(name) == "cdata" then
        if ffi.istype(id_t, name) then return C.object_getClass(name) end
        if ffi.istype(class_t, name) then return name end
    elseif type(name) == "string" then
        local class = classes[name] ---@type Class?
        if class then return class end
        error(("class '%s' not found (is its framework loaded?)"):format(name), 2)
    end
    error(("expected a class name, Class or object, got %s"):format(type(name)), 2)
end

---return SEL from name, registered verbatim (no '_' to ':' conversion)
---@param name string | SEL
---@return SEL
local function sel(name)
    if type(name) == "cdata" and ffi.istype(sel_t, name) then return name end
    if type(name) ~= "string" then
        error(("expected a selector name or SEL, got %s"):format(type(name)), 2)
    end
    return selectors[name] -- pointer is never NULL
end

---describe a message receiver for error messages
---@param receiver Class | id
---@return string
local function describe(receiver)
    if ffi.istype(class_t, receiver) then
        return "class " .. ffi.string(C.class_getName(receiver))
    end
    return ffi.string(C.object_getClassName(receiver)) .. " instance"
end

---error message for an argument count mismatch
---@param selector string | SEL
---@param expected integer
---@param passed integer
---@return string
local function count_error(selector, expected, passed)
    local error = ("'%s' takes %d argument(s) but %d were passed"):format(tostring(selector), expected, passed)
    if passed > expected then error = error .. " (variadic methods are not supported)" end
    return error
end

---convert method_name_with_args to the selector method:name:with:args:
---@param name string
---@param num_args integer
---@return SEL? selector
---@return string? error
local function mangle(name, num_args)
    if num_args > 0 and name:sub(-1) ~= "_" then name = name .. "_" end
    local selector, count = name:gsub("_", ":")
    if count ~= num_args then return nil, count_error(selector, count, num_args) end
    return sel(selector)
end

---return the getter (G) or setter (S) name declared by a property, if any
---@param class Class
---@param name string property name
---@param attribute "G"|"S"
---@return string?
local function property_accessor(class, name, attribute)
    local property = ptr(C.class_getProperty(class, name))
    if not property then return nil end
    local value = ptr(C.property_copyAttributeValue(property, attribute))
    return value and copy_string(value) or nil
end

------------------------------------------------------------------------------
-- message sending
------------------------------------------------------------------------------

---@class Signature
---@field fn function objc_msgSend (or objc_msgSendSuper) cast to the C type of the method
---@field types string[] C type of each argument, including self and _cmd
---@field n integer number of arguments, including self and _cmd
---@field nullable boolean[] whether each argument accepts nil (NULL)

---signatures keyed by their type encodings, shared by every method with the same types
---@param encodings string[] return type, then argument types including self and _cmd
---@param selector SEL used in error messages
---@param super boolean? send through objc_msgSendSuper instead of objc_msgSend
---@return Signature? signature
---@return string? error
local signatures_by_encoding = memoize(function(_, encodings, selector, super)
    local types = {} ---@type string[]
    for _, enc in ipairs(encodings) do
        local c_type = parse_type(enc, 1)
        if not c_type then
            return nil, ("'%s' uses unsupported type encoding '%s'"):format(tostring(selector), enc)
        end
        if is_aggregate(c_type) and not is_declared(c_type) then
            return nil, ("'%s' uses %s, which is not declared (declare it with ffi.cdef)")
                :format(tostring(selector), c_type)
        end
        table.insert(types, c_type)
    end

    local return_type = table.remove(types, 1)
    if super then types[1] = "struct objc_super*" end
    local nullable = {} ---@type boolean[]
    for i, c_type in ipairs(types) do nullable[i] = is_pointer(c_type) end
    local fn_type = ("%s(*)(%s)"):format(return_type, table.concat(types, ","))
    local fn = ffi.cast(fn_type, super and C.objc_msgSendSuper or C.objc_msgSend) --[[@as function]]
    return { fn = fn, types = types, n = #types, nullable = nullable }
end)

---build, or fetch from cache, the C signature for a list of type encodings
---@param encodings string[] return type, then argument types including self and _cmd
---@param selector SEL used in error messages
---@param super boolean? send through objc_msgSendSuper instead of objc_msgSend
---@return Signature? signature
---@return string? error
local function build_signature(encodings, selector, super)
    local key = (super and "super " or "") .. table.concat(encodings, " ")
    return signatures_by_encoding(key, encodings, selector, super)
end

---signatures keyed by Method address. Keys are strings because Method pointers
---can be tagged (bit 63 set) and lose precision as Lua numbers.
---@param method Method
---@param selector SEL
---@param super boolean?
---@return Signature? signature
---@return string? error
local signatures_by_method = memoize(function(_, method, selector, super)
    local n = C.method_getNumberOfArguments(method) ---@type integer
    local encodings = { copy_string(C.method_copyReturnType(method)) }
    for i = 0, n - 1 do
        table.insert(encodings, copy_string(C.method_copyArgumentType(method, i)))
    end
    return build_signature(encodings, selector, super)
end)

---build, or fetch from cache, the C signature of a method
---@param method Method
---@param selector SEL
---@param super boolean? send through objc_msgSendSuper instead of objc_msgSend
---@return Signature? signature
---@return string? error
local function method_signature(method, selector, super)
    local key = (super and "super " or "") .. tostring(ffi.cast(uintptr_t, method))
    return signatures_by_method(key, method, selector, super)
end

local msgSend ---@type fun(self: string | Class | id, selector: string | SEL, ...?): any -- defined below

local resolve ---@type fun(receiver: Class | id, selector: SEL, num_args: integer, hops: integer?): Signature?, string? -- defined below

---find the signature of a selector an object forwards instead of implementing,
---as proxies do: first through forwardingTargetForSelector:, then through
---methodSignatureForSelector:
---@param receiver id
---@param selector SEL
---@param num_args integer
---@param hops integer forwarding targets followed so far
---@return Signature?
---@return string? error
local function forwarded_signature(receiver, selector, num_args, hops)
    local class = C.object_getClass(receiver) ---@type Class

    if ptr(C.class_getInstanceMethod(class, sel("forwardingTargetForSelector:"))) then
        local target = msgSend(receiver, "forwardingTargetForSelector:", selector) ---@type id?
        if target and target ~= receiver and hops < 8 then
            return resolve(target, selector, num_args, hops + 1)
        end
    end

    -- NSObject returns nil for unknown selectors. Note: an NSProxy subclass that does not
    -- override methodSignatureForSelector: raises an Objective-C exception here.
    if ptr(C.class_getInstanceMethod(class, sel("methodSignatureForSelector:"))) then
        local method_sig = msgSend(receiver, "methodSignatureForSelector:", selector) ---@type id?
        if method_sig then
            local n = assert(tonumber(msgSend(method_sig, "numberOfArguments")))
            local encodings = { ffi.string(msgSend(method_sig, "methodReturnType")) }
            for i = 0, n - 1 do
                table.insert(encodings, ffi.string(msgSend(method_sig, "getArgumentTypeAtIndex:", i)))
            end
            return build_signature(encodings, selector)
        end
    end
    return nil
end

---find a method and its signature, and check the argument count
---@param receiver Class | id
---@param selector SEL
---@param num_args integer number of arguments, excluding self and _cmd
---@param hops integer? forwarding targets followed so far
---@return Signature? signature
---@return string? error
function resolve(receiver, selector, num_args, hops)
    local signature, err ---@type Signature?, string?
    if ffi.istype(class_t, receiver) then
        local method = ptr(C.class_getClassMethod(receiver, selector))
        if method then signature, err = method_signature(method, selector) end
    else
        local method = ptr(C.class_getInstanceMethod(C.object_getClass(receiver), selector))
        if method then
            signature, err = method_signature(method, selector)
        else
            signature, err = forwarded_signature(receiver --[[@as id]], selector, num_args, hops or 0)
        end
    end
    if not signature then
        return nil, err or ("%s does not respond to '%s'"):format(describe(receiver), tostring(selector))
    end
    if num_args ~= signature.n - 2 then
        return nil, count_error(selector, signature.n - 2, num_args)
    end
    return signature
end

---find a method on the superclass of the class that defines the calling method
---@param receiver Class | id
---@param class Class the class that defines the calling method
---@param selector SEL
---@param num_args integer number of arguments, excluding self and _cmd
---@return Signature? signature
---@return string|Class error_or_superclass error message, or the class to start the lookup from
local function resolve_super(receiver, class, selector, num_args)
    local superclass = ptr(C.class_getSuperclass(class))
    if not superclass then return nil, ("%s has no superclass"):format(tostring(class)) end
    if ffi.istype(class_t, receiver) then
        superclass = C.object_getClass(ffi.cast(id_t, superclass)) --[[@as Class]] -- metaclass, to find class methods
    end

    local method = ptr(C.class_getInstanceMethod(superclass, selector))
    if not method then
        return nil, ("superclass %s does not respond to '%s'"):format(tostring(superclass), tostring(selector))
    end
    local signature, err = method_signature(method, selector, true)
    if not signature then return nil, assert(err) end
    if num_args ~= signature.n - 2 then
        return nil, count_error(selector, signature.n - 2, num_args)
    end
    return signature, superclass
end

---convert a Lua value to the C type of a parameter if needed
---@param value any
---@param c_type string
---@return any
local function convert(value, c_type)
    if c_type == "SEL" and type(value) == "string" then
        return sel(value)
    elseif c_type == "id" and type(value) == "cdata" and ffi.istype(class_t, value) then
        return ffi.cast(id_t, value) -- sometimes method signatures use id instead of Class
    end
    return value -- nil converts to NULL for pointers and is rejected for everything else
end

---create an NSString with a retain count of one from a Lua string, keeping embedded NULs
---@param str string
---@return id? nil if the string is not valid UTF-8
local function nsstring(str)
    local NSUTF8StringEncoding = 4
    return msgSend(msgSend("NSString", "alloc"), "initWithBytes:length:encoding:", str, #str, NSUTF8StringEncoding)
end

---first error raised by a Lua method implementation, re-raised in Lua when the
---outermost Objective-C call (usually the run loop) returns
local pending_error = nil ---@type string?

---number of Objective-C calls from Lua currently on the stack
local depth = 0

---finish a call: re-raise a pending error once back at the outermost call
---@param ok boolean
---@param ... any result of the call, or the error message
---@return any
local function finish(ok, ...)
    depth = depth - 1
    if not ok then error(..., 0) end -- argument conversion error from the FFI
    if depth == 0 and pending_error then
        local err = pending_error
        pending_error = nil
        error(err, 0)
    end
    return ...
end

---release the NSStrings created for Lua string arguments
---@param temporaries id[]?
local function release(temporaries)
    if not temporaries then return end
    for _, object in ipairs(temporaries) do msgSend(object, "release") end
end

---call objc_msgSend with a resolved signature. Lua strings passed for object
---parameters become NSStrings that are released when the call returns.
---@param signature Signature
---@param receiver Class | id | ffi.cdata* object, or struct objc_super for a super call
---@param selector SEL
---@param ... any
---@return any
local function invoke(signature, receiver, selector, ...)
    local args = pack(receiver, selector, ...) ---@type { n: integer, [integer]: any }
    local temporaries = nil ---@type id[]?
    for i = 1, args.n do
        local value, c_type = args[i], signature.types[i] ---@type any, string
        if value == nil and not signature.nullable[i] then
            release(temporaries)
            error(("argument %d of '%s' is nil but must be %s"):format(i - 2, tostring(selector), c_type), 2)
        elseif c_type == "id" and type(value) == "string" then
            local object = nsstring(value)
            if not object then
                release(temporaries)
                error(("argument %d of '%s' is not valid UTF-8"):format(i - 2, tostring(selector)), 2)
            end
            temporaries = temporaries or {}
            table.insert(temporaries, object)
            args[i] = object
        else
            args[i] = convert(value, c_type)
        end
    end
    depth = depth + 1
    local results = pack(pcall(signature.fn, unpack(args, 1, args.n))) ---@type { n: integer, [integer]: any }
    release(temporaries)
    return ptr(finish(unpack(results, 1, results.n)))
end
-- a compiled trace must not contain a C call that re-enters Lua through a callback
jit.off(invoke)

---call a method for a SEL on a Class or object
---@param self string | Class | id the class or object
---@param selector string | SEL name of method, used verbatim
---@param ...? any additional method parameters
---@return any
function msgSend(self, selector, ...)
    if type(self) == "string" then self = cls(self) end
    if not is_receiver(self) then
        error(("expected a Class or object to send '%s' to, got %s"):format(tostring(selector), type(self)), 2)
    end
    selector = sel(selector)
    local signature, err = resolve(self, selector, select("#", ...))
    if not signature then error(err, 2) end
    return invoke(signature, self, selector, ...)
end

local objc_super_t = ffi.typeof("struct objc_super")

---call the superclass implementation of a method
---@param self Class | id the class or object
---@param class string | Class the class that defines the calling method, not the class of self
---@param selector string | SEL name of method, used verbatim
---@param ...? any additional method parameters
---@return any
local function msgSendSuper(self, class, selector, ...)
    if not is_receiver(self) then
        error(("expected a Class or object to send '%s' to, got %s"):format(tostring(selector), type(self)), 2)
    end
    selector = sel(selector)
    local signature, superclass = resolve_super(self, cls(class), selector, select("#", ...))
    if not signature then error(superclass, 2) end
    return invoke(signature, objc_super_t(ffi.cast(id_t, self), superclass), selector, ...)
end

---method wrappers keyed by Lua method name, shared by every class and object
---@param name string
---@return fun(receiver: Class | id, ...?): any
local wrappers = memoize(function(name)
    return function(receiver, ...)
        if not is_receiver(receiver) then
            error(("use ':' to call method '%s'"):format(name), 2)
        end
        local num_args = select("#", ...)
        local selector, err = mangle(name, num_args)
        if not selector then error(err, 2) end

        local signature, resolve_err = resolve(receiver, selector, num_args)
        if not signature and num_args == 0 and ffi.istype(id_t, receiver) then
            -- property with a custom getter, e.g. executing -> isExecuting
            local getter = property_accessor(C.object_getClass(receiver), name, "G")
            if getter then
                local getter_selector = sel(getter)
                local getter_signature = resolve(receiver, getter_selector, 0)
                if getter_signature then
                    signature, selector = getter_signature, getter_selector
                end
            end
        end
        if not signature then error(resolve_err, 2) end
        return invoke(signature, receiver, selector, ...)
    end
end)

---@class Super
---@field [1] Class | id receiver
---@field [2] Class the class that defines the calling method
---@field [string] any superclass methods, called with ':'
local Super = {}

---super method wrappers keyed by Lua method name
---@param name string
---@return fun(proxy: Super, ...?): any
local super_wrappers = memoize(function(name)
    return function(proxy, ...)
        if getmetatable(proxy) ~= Super then
            error(("use ':' to call method '%s'"):format(name), 2)
        end
        local num_args = select("#", ...)
        local selector, err = mangle(name, num_args)
        if not selector then error(err, 2) end
        local signature, superclass = resolve_super(proxy[1], proxy[2], selector, num_args)
        if not signature then error(superclass, 2) end
        return invoke(signature, objc_super_t(ffi.cast(id_t, proxy[1]), superclass), selector, ...)
    end
end)
Super.__index = function(_, name) return super_wrappers[name] end

---return an object that calls superclass implementations: objc.super(self, MyClass):init()
---@param self Class | id the class or object
---@param class string | Class the class that defines the calling method, not the class of self
---@return Super
local function super(self, class)
    if not is_receiver(self) then
        error(("expected a Class or object, got %s"):format(type(self)), 2)
    end
    return setmetatable({ self, cls(class) }, Super)
end

------------------------------------------------------------------------------
-- frameworks and custom classes
------------------------------------------------------------------------------

---load a Framework
---@param framework string framework name without the '.framework' extension
local function loadFramework(framework)
    -- on newer versions of MacOS this is a broken symbolic link, but dlopen() still succeeds
    local _ = ffi.load(string.format("/System/Library/Frameworks/%s.framework/%s", framework, framework), true)
end

---create a new custom class from an optional base class
---@param name string name of new class
---@param super_class? string | Class parent class, or NSObject if omitted
---@return Class
local function newClass(name, super_class)
    if type(name) ~= "string" then
        error(("expected a class name, got %s"):format(type(name)), 2)
    end
    local class = ptr(C.objc_allocateClassPair(cls(super_class or "NSObject"), name, 0))
    if not class then error(("class '%s' already exists"):format(name), 2) end
    C.objc_registerClassPair(class)
    return class
end

---stop the run loop that called a failing method implementation, so the error
---can be raised when it returns
local function stop_run_loop()
    pcall(function() C.CFRunLoopStop(C.CFRunLoopGetCurrent()) end)
    pcall(function()
        local app = ptr(C.NSApp --[[@as id]]) -- only defined once AppKit is loaded
        if not app or not msgSend(app, "isRunning") then return end
        msgSend(app, "stop:", nil)
        -- stop: is only checked after an event, so post an empty application-defined event
        local event = msgSend("NSEvent",
            "otherEventWithType:location:modifierFlags:timestamp:windowNumber:context:subtype:data1:data2:",
            15, ffi.new("CGPoint"), 0, 0, 0, nil, 0, 0, 0) -- 15 = NSEventTypeApplicationDefined
        msgSend(app, "postEvent:atStart:", event, true)
    end)
end

---wrap a method implementation so it receives nil for NULL pointers and never
---raises a Lua error through Objective-C frames. The first error is kept in
---pending_error and raised when the outermost Objective-C call returns.
---A Lua string returned for an object return type becomes an autoreleased NSString.
---@param func function
---@param default any value returned to Objective-C when func raises an error
---@param return_type string C return type of the method
---@return function
local function guard(func, default, return_type)
    local function call(...)
        local result = func(...) ---@type any
        if return_type == "id" and type(result) == "string" then
            local object = nsstring(result)
            if not object then error("returned string is not valid UTF-8", 0) end
            result = msgSend(object, "autorelease")
        end
        return result
    end

    return function(...)
        local args = pack(...) ---@type { n: integer, [integer]: any }
        for i = 1, args.n do args[i] = ptr(args[i]) end
        local ok, result = xpcall(call, debug.traceback, unpack(args, 1, args.n)) ---@type boolean, any
        if ok then return result end
        if not pending_error then
            stop_run_loop() -- before recording, so its own calls cannot raise the error
            pending_error = tostring(result)
        end
        return default
    end
end

---@class Implementation
---@field callback ffi.cb* the FFI callback registered with the runtime
---@field default any value returned to Objective-C when the Lua function raises an error
---@field return_type string C return type of the method
local Implementation = {}
Implementation.__index = Implementation

---replace the Lua function behind a method implementation
---@param func function
function Implementation:set(func)
    self.callback:set(guard(func, self.default, self.return_type))
end

---add a method to a custom class
---
---The implementation runs on whichever thread the runtime calls it from. Only use
---it with delegates and targets that are called on the thread running Lua, such
---as a run loop on the main thread or a nil delegate queue.
---@param class string | Class class created with newClass()
---@param selector string | SEL name of method, used verbatim
---@param types string Objective-C type encoded return and argument types, e.g. "v@:@"
---@param func function lua callback function for method implementation
---@return Implementation
local function addMethod(class, selector, types, func)
    if type(func) ~= "function" then
        error(("expected a function for the method implementation, got %s"):format(type(func)), 2)
    end
    if type(types) ~= "string" then
        error(("expected a type encoding string, got %s"):format(type(types)), 2)
    end
    class = cls(class)
    selector = sel(selector)

    local c_types, pos = {}, 1 ---@type string[], integer
    while pos <= #types do
        local ok, c_type, next_pos, raw = pcall(parse_type, types, pos)
        if not ok then error(c_type, 2) end
        if not c_type then
            error(("unsupported type encoding '%s' in '%s'"):format(raw, types), 2)
        end
        if is_aggregate(c_type) then
            error(("'%s' passes %s by value, which Lua method implementations cannot do")
                :format(types, c_type), 2)
        end
        table.insert(c_types, c_type)
        pos = next_pos
    end

    local _, colons = tostring(selector):gsub(":", "")
    if #c_types - 1 ~= colons + 2 then
        error(("'%s' takes %d argument(s) including self and _cmd, but '%s' declares %d")
            :format(tostring(selector), colons + 2, types, #c_types - 1), 2)
    end

    local return_type = table.remove(c_types, 1)
    local default = 0 ---@type any -- numbers
    if return_type == "BOOL" then
        default = false
    elseif return_type == "void" or is_pointer(return_type) then
        default = nil -- NULL for pointers
    end

    local signature = ("%s(*)(%s)"):format(return_type, table.concat(c_types, ","))
    local callback = ffi.cast(signature, guard(func, default, return_type)) ---@cast callback ffi.cb*
    if not C.class_addMethod(class, selector, ffi.cast(imp_t, callback), types) then
        callback:free()
        error(("could not add '%s' to %s (does it already exist?)"):format(tostring(selector), tostring(class)), 2)
    end
    return setmetatable({ callback = callback, default = default, return_type = return_type }, Implementation)
end

local objc = setmetatable({
    Class = cls,
    SEL = sel,
    addMethod = addMethod,
    loadFramework = loadFramework,
    msgSend = msgSend,
    msgSendSuper = msgSendSuper,
    newClass = newClass,
    super = super,
    ptr = ptr,
    cast = cast,
}, {
    ---Lookup class by name
    ---@param name string
    ---@return Class
    __index = function(_, name) return cls(name) end
})

ffi.metatype("struct objc_selector", {
    __tostring = function(selector)
        return ffi.string(C.sel_getName(selector))
    end
})

ffi.metatype("struct objc_class", {
    __tostring = function(class)
        return ffi.string(C.class_getName(class))
    end,
    ---Call a class method: Class:method_name_with_args(...)
    ---@param name string
    ---@return fun(self: Class, ...?): any
    __index = function(_, name) return wrappers[name] end,
})

ffi.metatype("struct objc_object", {
    __tostring = function(object)
        return ffi.string(C.object_getClassName(object))
    end,
    ---Call an instance method or property getter: object:method_name_with_args(...)
    ---@param name string
    ---@return fun(self: id, ...?): any
    __index = function(_, name) return wrappers[name] end,
    ---Set an instance property: object.name = value
    ---@param object id
    ---@param name string
    ---@param value any
    __newindex = function(object, name, value)
        local setter = property_accessor(C.object_getClass(object), name, "S")
            or ("set%s%s:"):format(name:sub(1, 1):upper(), name:sub(2))
        return msgSend(object, setter, value)
    end
})

return objc

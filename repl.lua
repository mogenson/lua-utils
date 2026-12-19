---@diagnostic disable: unused-local

local objc = require("objc")
local ffi = require("ffi")
local bit = require("bit")

-- AppKit types (struct tags must match the runtime type encoding, e.g. {NSEdgeInsets=dddd})
ffi.cdef([[
typedef struct NSEdgeInsets {
    CGFloat top;
    CGFloat left;
    CGFloat bottom;
    CGFloat right;
} NSEdgeInsets;
]])

-- AppKit constants
local NSApplicationActivationPolicyRegular = ffi.new("NSInteger", 0)
local NSBackingStoreBuffered = ffi.new("NSUInteger", 2)
local NSTerminateNow = ffi.new("NSInteger", 1)

local NSWindowStyleMaskTitled = ffi.new("NSUInteger", bit.lshift(1, 0))
local NSWindowStyleMaskClosable = ffi.new("NSUInteger", bit.lshift(1, 1))
local NSWindowStyleMaskMiniaturizable = ffi.new("NSUInteger", bit.lshift(1, 2))
local NSWindowStyleMaskResizable = ffi.new("NSUInteger", bit.lshift(1, 3))

local NSStackViewGravityTop = ffi.new("NSInteger", 1)
local NSStackViewGravityLeading = ffi.new("NSInteger", 1)
local NSStackViewGravityCenter = ffi.new("NSInteger", 2) ---@diagnostic disable-line: unused-local
local NSStackViewGravityBottom = ffi.new("NSInteger", 3)
local NSStackViewGravityTrailing = ffi.new("NSInteger", 3)

local NSUserInterfaceLayoutOrientationHorizontal = ffi.new("NSInteger", 0) ---@diagnostic disable-line: unused-local
local NSUserInterfaceLayoutOrientationVertical = ffi.new("NSInteger", 1)

local button_action_selector = "buttonClicked:"

local scrollView = nil -- forward declaration

local function appendString(str)
    local textView = assert(scrollView):documentView() ---@type id
    local contents = textView:string() ---@type id
    textView.string = contents:stringByAppendingString("\n" .. str)
    textView:scrollToEndOfDocument(textView)
end

objc.loadFramework("AppKit")

local pool = objc.NSAutoreleasePool:alloc():init() ---@type id

local NSApp = objc.NSApplication:sharedApplication() ---@type id
assert(NSApp:setActivationPolicy(NSApplicationActivationPolicyRegular))

local AppDelegateClass = objc.newClass("AppDelegate")
objc.addMethod(AppDelegateClass, "applicationShouldTerminateAfterLastWindowClosed:", "B@:@",
    function(self, _cmd, sender)
        print("last window closed")
        return true
    end)

local i = 1
objc.addMethod(AppDelegateClass, button_action_selector, "v@:@",
    function(self, _cmd, sender)
        local title = ffi.string(sender:title():UTF8String())
        print(title .. " clicked")
        appendString("line " .. tostring(i))
        i = i + 1
    end)

local appDelegate = objc.AppDelegate:alloc():init() ---@type id
appDelegate:autorelease()
NSApp:setDelegate(appDelegate)

local menubar = objc.NSMenu:alloc():init() ---@type id
menubar:autorelease()
local appMenuItem = objc.NSMenuItem:alloc():init() ---@type id
appMenuItem:autorelease()
menubar:addItem(appMenuItem)
NSApp:setMainMenu(menubar)
local appMenu = objc.NSMenu:alloc():init() ---@type id
appMenu:autorelease()

---@type id
local quitMenuItem = objc.NSMenuItem:alloc():initWithTitle_action_keyEquivalent("Quit", "terminate:", "q")
quitMenuItem:autorelease()
appMenu:addItem(quitMenuItem)

---@type id
local closeMenuItem = objc.NSMenuItem:alloc():initWithTitle_action_keyEquivalent("Close", "performClose:", "w")
closeMenuItem:autorelease()
appMenu:addItem(closeMenuItem)

appMenuItem:setSubmenu(appMenu)

---@type ffi.cdata*
local rect = ffi.new("CGRect", { origin = { x = 0, y = 0 }, size = { width = 200, height = 300 } })
---@diagnostic disable: param-type-mismatch
local styleMask = bit.bor(NSWindowStyleMaskTitled, NSWindowStyleMaskClosable,
    NSWindowStyleMaskMiniaturizable, NSWindowStyleMaskResizable)
---@type id
---@diagnostic enable: param-type-mismatch
local window = objc.NSWindow:alloc():initWithContentRect_styleMask_backing_defer(rect, styleMask,
    NSBackingStoreBuffered, false)
window:autorelease()

local textField = objc.NSTextField:alloc():init() ---@type id
textField.placeholderString = "Enter Lua Code..."
local button = objc.NSButton:buttonWithTitle_target_action("Eval", appDelegate, button_action_selector) ---@type id

local hStack = objc.NSStackView:alloc():init() ---@type id
hStack:autorelease()
hStack:addView_inGravity(textField, NSStackViewGravityLeading)
hStack:addView_inGravity(button, NSStackViewGravityTrailing)

scrollView = objc.NSTextView:scrollableTextView() ---@type id
local documentView = scrollView:documentView() ---@type id
documentView.editable = false
scrollView:autorelease()

local vStack = objc.NSStackView:alloc():init() ---@type id
vStack:autorelease()
vStack.orientation = NSUserInterfaceLayoutOrientationVertical
vStack.edgeInsets = ffi.new("NSEdgeInsets", { top = 10, left = 10, bottom = 10, right = 10 }) ---@type ffi.cdata*
vStack:addView_inGravity(scrollView, NSStackViewGravityTop)
vStack:addView_inGravity(hStack, NSStackViewGravityBottom)

window.contentView = vStack

window:setTitle("LuaREPL")
window:makeKeyAndOrderFront(window)

print("starting runloop")
NSApp:run()
print("gracefully terminated")

pool:drain()

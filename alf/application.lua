local a = require("async")
local class = require("pl.class")

local Request = require("alf.request")
local Response = require("alf.response")
local Router = require("alf.router")

---@class Application: pl.Class
---@field router Router
---@operator call(...): Application
local Application = class()

---An ASGI application
---@param routes Route[]
function Application:_init(routes)
    self.router = Router(routes)
end

---An async entrypoint into the Application. The scope holds the complete request,
---including its body.
---@param self Application
---@param scope Scope
---@param receiver function async ASGI callable (unused: the parser reads the body)
---@param sender function async ASGI callable
Application.run = a.sync(function(self, scope, receiver, sender) ---@diagnostic disable-line:unused-local
    local match, route = self.router:route(scope.method, scope.path)

    local response ---@type Response
    if match == true then      -- good match
        route = assert(route)
        response = route:run(Request(scope))
        if not Response:class_of(response) then
            error(("the controller for %s must return a Response, got %s"):format(route.path, type(response)), 0)
        end
    elseif match == false then -- bad match
        response = Response.error(405)
    else                       -- no match
        response = Response.error(404)
    end

    response:send(sender)
end)

return Application

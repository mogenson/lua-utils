local class = require("pl.class")

---@class Router: pl.Class
---@field routes Route[]
---@operator call(...): Router
local Router = class()

---A collection of ordered routes
---The router is responsible for finding a route that matches a URL path.
---@param routes Route[] A list of routes to check against
function Router:_init(routes)
    self.routes = routes
end

---Find a route that maches an HTTP method and path
---@param method string An HTTP method
---@param path string An HTTP request path
---@return boolean|nil match true for a match, false if only the path matches, nil for no match
---@return Route|nil route the matching route, or the first route whose path matches
function Router:route(method, path)
    local path_only = nil ---@type Route?
    for _, route in ipairs(self.routes) do
        local match = route:matches(method, path)
        if match then return true, route end
        -- keep looking: a later route may handle this method on the same path
        if match == false and not path_only then path_only = route end
    end
    if path_only then return false, path_only end
    return nil, nil
end

return Router

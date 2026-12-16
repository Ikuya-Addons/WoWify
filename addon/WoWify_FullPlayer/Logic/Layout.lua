local _, ns = ...

-- Geometry of the full player window, in UI units. Pure arithmetic, no frames.

local Layout = {
    MIN_WIDTH = 820,
    MIN_HEIGHT = 520,
    DEFAULT_WIDTH = 1180,
    DEFAULT_HEIGHT = 720,
    TOP = 56,
    BOTTOM = 76,
    COMPACT_BELOW = 980,
    SIDEBAR = 250,
    SIDEBAR_COMPACT = 72,
    TILE_MIN = 150,
}
ns.Layout = Layout

function Layout.Compute(width, height)
    local compact = width < Layout.COMPACT_BELOW
    local sidebar = compact and Layout.SIDEBAR_COMPACT or Layout.SIDEBAR
    local pageWidth = width - sidebar
    local columns = math.max(2, math.floor(pageWidth / Layout.TILE_MIN))
    return {
        sidebar = sidebar,
        sidebarCompact = compact,
        columns = columns,
        tile = math.floor(pageWidth / columns),
        showAlbumColumn = false, -- a later version turns this on
    }
end

local function Fit(value, minimum, screen)
    if screen and value > screen then value = screen end
    if value < minimum then value = minimum end
    return value
end

function Layout.Clamp(width, height, screenW, screenH)
    return Fit(width, Layout.MIN_WIDTH, screenW), Fit(height, Layout.MIN_HEIGHT, screenH)
end

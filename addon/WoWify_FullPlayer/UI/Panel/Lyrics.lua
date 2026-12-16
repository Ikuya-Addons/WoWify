local _, ns = ...

-- UI/Panel/Lyrics.lua -- the "Lyrics" view of the full player's right-hand panel: the main
-- addon's own lyrics pane, filling the panel. The pane brings its lines, its messages (no
-- lyrics, loading, lyrics off, nothing playing), its follow timer and its theme and size
-- handling, and it stops its timer and its state subscription when it is hidden, which it is
-- whenever this view is not the active one (the panel hides the view's frame). A click on a
-- line seeks through the main addon's Player.SeekTo, the same call the bar's progress bar
-- makes, so a Listen Along lock applies. The Follow button sits inside the panel (bottom
-- right) and a right click on a line does nothing.
--
-- The view is built on the first show of the Lyrics view, never before, so the pane (and the
-- link's lyrics fetch it starts) costs nothing until then.
--
-- Verified: the wiring against fake frames in the headless specs. Not verified: any of it in
-- game or in a simulator.

local function Build(host)
    local frame = CreateFrame("Frame", nil, host)
    local pane = ns.api.Panes.Lyrics.Create(frame, { large = true, followAnchor = host, onRightClick = false })
    pane:ClearAllPoints()
    pane:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    pane:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    -- The pane paints itself (State subscription while shown, theme restyle, resize).
    return { frame = frame, Paint = function() end }
end

ns.RightPanel.Register("lyrics", Build)

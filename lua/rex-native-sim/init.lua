local M = {}

function M.setup(binary)
    binary = binary or "rex-native-sim"

    local function run(argv, timeout)
        local result, err = rex.exec(argv, { timeout = timeout })
        if not result then error(tostring(err)) end
        if result.timed_out then error("Timed out waiting for the simulator. Check its status in Xcode.") end
        if not result.ok then error(result.stderr or "rex-native-sim command failed") end
        return result.stdout or ""
    end

    rex.action {
        name = "rex_sim_pick",
        title = "Open Simulator…",
        category = "Rex Native Sim",
        description = "Choose an iPhone, iPad, or Apple Watch simulator to view and control in a Rex pane.",
        keywords = "rex-native-sim iphone ipad watch simulator device 选择 模拟器",
        run = function(ctx)
            if ctx.server then error("The simulator picker requires a local Rex session.") end
            if not (rex.ui and rex.ui.pick) then error("This Rex version does not provide a device picker.") end
            local devices = assert(rex.json.decode(run({binary, "--list"}, 20)))
            local items = {}
            for _, d in ipairs(devices) do
                items[#items + 1] = {
                    id = d.id, title = d.name, subtitle = d.runtime .. " · " .. d.id:sub(1, 8),
                    detail = d.state .. (d.lastUsed and " · Last selected" or ""),
                }
            end
            if #items == 0 then error("No available simulators. Create a device in Xcode first.") end
            local id, reason, detail = rex.ui.pick {
                title = "Select Simulator", placeholder = "Search by device name or OS version", items = items,
            }
            if not id then
                if reason == "cancelled" then return end
                error(tostring(detail or reason or "Cannot show device picker"))
            end

            if ctx.block_id and run({binary, "--route", id, ctx.block_id}, 10):match("%S") then
                return
            end
            local layout = { block = {
                flavor = "com.superlogical.terminal.shell",
                options = { command = {binary, "--selected", id} },
            } }
            if ctx.block_id then
                assert(rex.session.new_split {
                    anchor_id = ctx.block_id, direction = "horizontal", side = "after", focus = true, layout = layout,
                })
            else
                assert(rex.session.new_window {layout = layout, focus = true})
            end
        end,
    }
end

return M

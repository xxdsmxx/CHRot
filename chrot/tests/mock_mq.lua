-- Offline simulation for CHRot Lite. Not a substitute for MacroQuest/EQ.
-- Run from chrot/: lua tests/mock_mq.lua (also works with texlua).
local scriptPath = arg[1] or 'init.lua'
local routingMode = arg[2] or 'qualified'
assert(routingMode == 'qualified' or routingMode == 'null-name'
    or routingMode == 'null-short-peers' or routingMode == 'nil-short-peers'
    or routingMode == 'mixed' or routingMode == 'macroquest-fallback')
local function qualifiedNode(state)
    return routingMode == 'qualified' or (routingMode == 'mixed' and state.name ~= 'Driver')
end
print('Routing test mode: ' .. routingMode)
local clock = 0
local rendering = false
local clients, network, casts, interrupts, messages, wireLog = {}, {}, {}, {}, {}, {}
local gameCommands = {}
local tankHPReads = {}
local dropNextYield = false
local dropPrepareFor, dropArmedStatusFor, dropAllPrepareFor
local droppedPrepare, droppedArmedStatus = 0, 0
local managerName = 'Driver'
local tempDir = os.tmpname() .. '-chrot'
os.remove(tempDir)
assert(os.execute('mkdir -p "' .. tempDir .. '"'))
local configFile = tempDir .. '/CHRot_Lite_test_Driver.lua'
local texts = {}
local uiClick, uiText, uiSlider, uiCheck
local closeWindow, sizeCalls, peerScans = false, 0, 0
local ids = {}
local function assertOutsideDraw()
    assert(not rendering, 'MQ work was performed in the render callback')
end
local function client(name, className, id)
    local state = {name = name, className = className, id = id, mana = 100, hp = 100,
        zone = 1, sitting = false, castUntil = 0, readyAt = 0, castName = '', distance = 10}
    clients[name:lower()] = state
    return state
end
local driver = client('Driver', 'WAR', 1)
local tank = client('Tank', 'WAR', 2)
local alternate = client('Alternate', 'WAR', 3)
local clerics = {}
for index, name in ipairs({'Alpha', 'Bravo', 'Charlie', 'Delta'}) do
    clerics[index] = client(name, 'CLR', index + 3)
end
client('Druidy', 'DRU', 8)
client('Shamy', 'SHM', 9)
-- A same-name local spawn cannot cause an explicitly foreign peer to be
-- discovered when DanNet.Name is missing.
client('Foreign', 'CLR', 10)
local launch

local function recordWire(sender, recipient, command)
    wireLog[#wireLog + 1] = {time = clock, from = sender.name, to = recipient.name, text = command}
end
local function dispatchCommand(sender, command)
    assertOutsideDraw()
    local qualifiedPeer, qualifiedCommand = command:match('^/dexecute test_(%a+) (.+)$')
    local barePeer, bareCommand = command:match('^/dexecute (%a+) (.+)$')
    local peer, remoteCommand = qualifiedPeer or barePeer, qualifiedCommand or bareCommand
    if peer then
        assert((qualifiedNode(sender) and qualifiedPeer ~= nil)
            or (not qualifiedNode(sender) and barePeer ~= nil), 'Wrong routing for sender')
        local recipient = clients[peer:lower()]
        if not recipient then
            return
        end
        recordWire(sender, recipient, remoteCommand)
        if dropNextYield and remoteCommand:find(' yield ', 1, true) then
            dropNextYield = false
            return
        end
        if remoteCommand:find(' prepare ', 1, true) and recipient.name == dropAllPrepareFor then
            return
        end
        if remoteCommand:find(' prepare ', 1, true) and recipient.name == dropPrepareFor then
            dropPrepareFor = nil
            droppedPrepare = droppedPrepare + 1
            return
        end
        if remoteCommand:find(' status ', 1, true) and remoteCommand:find(' armed ', 1, true)
            and sender.name == dropArmedStatusFor then
            dropArmedStatusFor = nil
            droppedArmedStatus = droppedArmedStatus + 1
            return
        end
        network[#network + 1] = {at = clock + 10, recipient = recipient, command = remoteCommand}
        return
    end
    gameCommands[#gameCommands + 1] = {time = clock, who = sender.name, text = command}
    local gem, targetId = command:match('^/casting "Complete Heal|gem(%d+)" %-targetid|(%d+)$')
    if gem then
        assert(clock >= sender.castUntil, 'attempt while already casting')
        assert(clock >= sender.readyAt, 'attempt during recovery')
        assert(not sender.feared and not sender.moving and not sender.dead, 'cast despite invalid state')
        if (sender.failAttempts or 0) > 0 then
            sender.failAttempts = sender.failAttempts - 1
            return
        end
        sender.castUntil = clock + 10000
        sender.readyAt = sender.castUntil + 1500
        sender.castName = 'Complete Heal'
        sender.sitting = false
        sender.mana = math.max(0, sender.mana - 4)
        sender.target = tonumber(targetId)
        casts[#casts + 1] = {time = clock, who = sender.name, target = sender.target}
    elseif command == '/stopcast' then
        interrupts[#interrupts + 1] = {time = clock, who = sender.name, remaining = sender.castUntil - clock, spell = sender.castName}
        sender.castUntil = clock
    elseif command == '/sit' then
        sender.sitting = true
    elseif command == '/stand' then
        sender.sitting = false
    else
        error('Unexpected game command: ' .. command)
    end
end
local function constant(value)
    return function()
        assertOutsideDraw()
        return value
    end
end
local function spawnFor(owner, target)
    return {
        ID = function() assertOutsideDraw(); return target and target.zone == owner.zone and target.id or 0 end,
        Class = {ShortName = function() assertOutsideDraw(); return target and target.className end},
        Dead = function() assertOutsideDraw(); return target and target.dead or false end,
        Linkdead = function() assertOutsideDraw(); return target and target.offline or false end,
        Distance = function() assertOutsideDraw(); return owner.outOfRange and 500 or 10 end,
        PctHPs = function()
            assertOutsideDraw()
            if owner.className == 'CLR' then
                tankHPReads[#tankHPReads + 1] = {time = clock, who = owner.name}
            end
            return target and target.hp
        end
    }
end
local function serialize(value)
    if type(value) == 'string' then return string.format('%q', value) end
    if type(value) ~= 'table' then return tostring(value) end
    local parts = {'{'}
    for key, item in pairs(value) do
        parts[#parts + 1] = '[' .. serialize(key) .. ']=' .. serialize(item) .. ','
    end
    parts[#parts + 1] = '}'
    return table.concat(parts)
end
local function createMQ(state)
    local function left() assertOutsideDraw(); return math.max(0, state.castUntil - clock) end
    local mq = {
        configDir = tempDir,
        gettime = function() assertOutsideDraw(); return clock end,
        delay = function(ms) assertOutsideDraw(); coroutine.yield(ms) end,
        cmd = function(command) dispatchCommand(state, command) end,
        cmdf = function(format, ...) dispatchCommand(state, format:format(...)) end,
        bind = function(_, callback) assertOutsideDraw(); state.binding = callback end,
        unbind = function() assertOutsideDraw(); state.binding = nil end,
        pickle = function(filename, data)
            assertOutsideDraw()
            local file = assert(io.open(tempDir .. '/' .. filename, 'w'))
            file:write('return ', serialize(data))
            file:close()
        end,
        imgui = {
            init = function(_, callback) assertOutsideDraw(); state.draw = callback end,
            destroy = function() assertOutsideDraw(); state.draw = nil end
        }
    }
    mq.TLO = {
        Me = {
            CleanName = constant(state.name), Class = {ShortName = constant(state.className)},
            CastTimeLeft = left, Casting = {ID = function() return left() > 0 and 42 or 0 end, Name = function() return left() > 0 and state.castName or nil end},
            PctMana = function() assertOutsideDraw(); return state.mana end,
            CurrentMana = function() assertOutsideDraw(); return state.mana * 100 end,
            Moving = function() assertOutsideDraw(); return state.moving or false end,
            Feared = function() assertOutsideDraw(); return state.feared or false end,
            Stunned = function() assertOutsideDraw(); return state.stunned or false end,
            Dead = function() assertOutsideDraw(); return state.dead or false end,
            Zoning = constant(false),
            Gem = function() assertOutsideDraw(); return constant(state.noGem and 0 or 1) end,
            Sitting = function() assertOutsideDraw(); return state.sitting end
        },
        Plugin = function() assertOutsideDraw(); return {IsLoaded = constant(not state.noPlugin)} end,
        DanNet = {
            Name = function()
                assertOutsideDraw()
                if qualifiedNode(state) then return 'test_' .. state.name end
                if routingMode == 'nil-short-peers' then return nil end
                return 'NULL'
            end,
            Peers = function()
                assertOutsideDraw()
                peerScans = peerScans + 1
                local names = {}
                local shortPeers = routingMode == 'null-short-peers' or routingMode == 'nil-short-peers'
                for _, peer in pairs(clients) do
                    if peer.name ~= 'Foreign' then
                        names[#names + 1] = shortPeers and peer.name or 'test_' .. peer.name
                    end
                end
                names[#names + 1] = 'other_Foreign'
                table.sort(names)
                return table.concat(names, '|')
            end
        },
        EverQuest = {Server = constant(routingMode == 'macroquest-fallback' and 'NULL' or 'Test')},
        MacroQuest = {GameState = constant('INGAME'), Server = constant('test')},
        Zone = {ID = function() assertOutsideDraw(); return state.zone end},
        Spawn = function(query)
            assertOutsideDraw()
            local name = query:match('^pc =(%a+)$')
            local target = name and clients[name:lower()]
            if not target then
                local id = tonumber(query:match('^pc id (%d+)$'))
                for _, peer in pairs(clients) do
                    if peer.id == id then target = peer; break end
                end
            end
            return spawnFor(state, target)
        end,
        Cast = {
            Status = function() return left() > 0 and 'C' or 'I' end,
            Effect = {Name = function() return left() > 0 and state.castName or nil end},
            Ready = function() assertOutsideDraw(); return constant(clock >= state.readyAt and clock >= state.castUntil) end
        },
        Spell = function() assertOutsideDraw(); return {Range = constant(100), Mana = constant(400)} end
    }
    return mq
end
local function pushID(value) ids[#ids + 1] = value end
local function popID() ids[#ids] = nil end
local function button(label)
    local qualified = #ids > 0 and ids[#ids] .. '/' .. label or label
    if uiClick == qualified then uiClick = nil; return true end
    return false
end
local function inputText(label, current)
    if uiText and uiText.label == label then
        local value = uiText.value
        uiText = nil
        return value, true
    end
    return current, false
end
local function slider(label, current)
    if uiSlider and uiSlider.label == label then
        local value = uiSlider.value
        uiSlider = nil
        return value, true
    end
    return current, false
end
local function checkbox(label, current)
    if uiCheck and uiCheck.label == label then
        local value = uiCheck.value
        uiCheck = nil
        return value, true
    end
    return current, false
end
local function printText(value) texts[#texts + 1] = value end
local mockImGui = {
    Begin = function(_, open)
        if closeWindow then
            closeWindow = false
            return false, false
        end
        return open, true
    end,
    SetNextWindowSize = function(width, height, condition)
        assert(rendering and width == 660 and height == 540 and condition == 4)
        sizeCalls = sizeCalls + 1
    end,
    End = function() end, Text = printText, TextWrapped = printText,
    TextColored = function(_, _, _, _, value) printText(value) end,
    Checkbox = checkbox, Button = button, SmallButton = button, SameLine = function() end,
    Separator = function() end, CollapsingHeader = function(label) printText(label); return true end,
    InputText = inputText, SliderFloat = slider, SliderInt = slider,
    IsItemActive = function() return false end, PushID = pushID, PopID = popID
}
launch = function(state, ...)
    local mq = createMQ(state)
    local env = setmetatable({
        ImGuiCond = {FirstUseEver = 4},
        require = function(name)
            if name == 'mq' then return mq elseif name == 'ImGui' then return mockImGui end
            error('Unexpected module: ' .. name)
        end,
        print = function(value) messages[#messages + 1] = state.name .. ': ' .. value end
    }, {__index = _G})
    local entry = assert(loadfile(scriptPath, 't', env))
    state.thread = coroutine.create(entry)
    local success, delay = coroutine.resume(state.thread, ...)
    assert(success, tostring(delay))
    state.wake = clock + (delay or 0)
end
local function tick()
    clock = clock + 10
    local remaining = {}
    local readyMessages = {}
    for _, packet in ipairs(network) do
        if packet.at <= clock then readyMessages[#readyMessages + 1] = packet
        else remaining[#remaining + 1] = packet end
    end
    network = remaining
    for _, packet in ipairs(readyMessages) do
        local recipient = packet.recipient
        if not recipient.paused then
            local command = packet.command
            local manager = command:match('^/lua run chrot worker (%a+)$')
            if manager and (not recipient.thread or coroutine.status(recipient.thread) == 'dead') then
                launch(recipient, 'worker', manager)
            elseif recipient.binding and command:match('^/chrot ') then
                local args = {}
                for word in command:sub(8):gmatch('%S+') do args[#args + 1] = word end
                recipient.binding(table.unpack(args))
            end
        end
    end
    for _, state in pairs(clients) do
        if state.thread and not state.paused and coroutine.status(state.thread) == 'suspended' and clock >= state.wake then
            local success, delay = coroutine.resume(state.thread)
            assert(success, state.name .. ': ' .. tostring(delay))
            state.wake = clock + (delay or 0)
        end
    end
end
local function advance(milliseconds)
    for _ = 1, math.ceil(milliseconds / 10) do tick() end
end
local function render()
    texts = {}
    if driver.draw then
        rendering = true
        driver.draw()
        rendering = false
        assert(#ids == 0, 'Unbalanced ImGui IDs')
    end
    return table.concat(texts, '\n')
end
local function click(label)
    uiClick = label
    render()
    assert(not uiClick, 'Missing button: ' .. label .. '\n' .. table.concat(texts, '\n'))
    advance(500)
end
local function input(label, value, apply)
    uiText = {label = label, value = value}
    render()
    assert(not uiText, 'Missing input ' .. label)
    click(apply)
end
local function slide(label, value)
    uiSlider = {label = label, value = value}
    render()
    assert(not uiSlider)
    advance(500)
end
local function check(label, value)
    uiCheck = {label = label, value = value}
    render()
    assert(not uiCheck)
    advance(500)
end
local function contains(phrase)
    assert(render():find(phrase, 1, true), 'UI text not found: ' .. phrase .. '\n' .. render())
end
local function countCast(who, startIndex)
    local count = 0
    for index = startIndex or 1, #casts do
        if not who or casts[index].who == who then count = count + 1 end
    end
    return count
end
local function pass(label) print('PASS ' .. label) end

launch(driver)
advance(1000)
contains('Unassigned Clerics')
contains('Alpha | Not Reporting')
local initialUI = render()
for _, name in ipairs({'Druidy', 'Shamy', 'Foreign', 'Tank |', 'Priests'}) do
    assert(not initialUI:find(name, 1, true), 'Non-cleric or foreign peer was visible: ' .. name)
end
assert(#casts == 0 and #gameCommands == 0)
assert(peerScans == 1)
advance(6000)
assert(peerScans == 1, 'Discovery ran periodically')
click('Discover Clerics')
assert(peerScans == 2)
pass('startup and manual discovery expose only clerics, no auto-load or periodic scan')
assert(not render():find('[CLR]', 1, true))
check('Debug Mode', true)
contains('Alpha [CLR] | Seen at discovery / not reporting')
check('Debug Mode', false)
contains('Alpha | Not Reporting')
assert(not render():find('Seen at discovery', 1, true))
assert(#casts == 0 and #gameCommands == 0 and peerScans == 2)
pass('normal view is concise; Debug Mode retains class and discovery detail')
assert(sizeCalls == 1)
render()
assert(sizeCalls == 1)
pass('first-use window size is requested exactly once per manager launch')
input('Cleric name', 'Druidy', 'Add')
contains('Only clerics can be added')
input('Cleric name', 'Unknownname', 'Add')
contains('Cleric class not verified')
assert(not render():find('Druidy |', 1, true) and not render():find('Unknownname |', 1, true))
pass('manual Add rejects non-cleric and unverified names')
input('Heal target', 'Tank', 'Apply target')
input('Fallbacks', 'Alternate', 'Apply fallbacks')
input('Name', 'Test Rotation', 'Rename')
click('Load All')
advance(1000)
assert(not clients.druidy.thread and not clients.shamy.thread)
for _, state in ipairs(clerics) do click('pool_' .. state.name .. '/Assign') end
contains('4/4 reporting')
click('Start Rotation')
advance(18000)
contains('Test Rotation | Running')
assert(#casts >= 4)
for index, name in ipairs({'Alpha', 'Bravo', 'Charlie', 'Delta'}) do
    assert(casts[index].who == name, 'Incorrect order')
    if index > 1 then assert(casts[index].time - casts[index - 1].time >= 4500 and casts[index].time - casts[index - 1].time < 4900) end
end
assert(#interrupts == 0)
pass('ordered cast starts at manual 4.5-second spacing; HP interrupt disabled')
local runningUI = render()
local currentName, nextName = runningUI:match('Current Caster: (%a+) | Next Caster: (%a+)')
assert(currentName and nextName and currentName ~= 'None' and nextName ~= 'None')
assert(runningUI:match(currentName .. ' |[^\n]*%[Current%]'))
assert(runningUI:match(nextName .. ' |[^\n]*%[Next%]'))
assert(not runningUI:find('Token holder:', 1, true))
contains('Casting CH')
contains('Rotation Ready')
assert(not runningUI:find('| armed', 1, true))
pass('Current/Next labels and roster markers reflect the logical turn with plain casting status')
local castsBeforeClose = #casts
local interruptsBeforeClose = #interrupts
closeWindow = true
render()
advance(500)
contains('Closing CHRot: waiting for idle clerics.')
assert(coroutine.status(driver.thread) ~= 'dead', 'Manager closed before active casts finished')
advance(15000)
assert(coroutine.status(driver.thread) == 'dead' and not driver.binding and not driver.draw)
for _, state in ipairs(clerics) do assert(coroutine.status(state.thread) == 'dead' and not state.binding) end
assert(#casts == castsBeforeClose and #interrupts == interruptsBeforeClose)
launch(driver)
advance(1000)
contains('Test Rotation | Stopped')
contains('0/4 reporting')
click('Load All')
advance(1000)
click('Start Rotation')
advance(10000)
contains('Test Rotation | Running')
pass('X gracefully stops active CH, unloads all workers and allows normal relaunch')
assert(not render():find('Attendance remaining:', 1, true))
uiClick = 'Confirm I am present (+15 min)'
render()
assert(uiClick == 'Confirm I am present (+15 min)', 'Renewal button still rendered')
uiClick = nil
advance(1600)
pass('no attendance countdown or periodic renewal control')
advance(25000)
contains('Draining')
pass('mana regression displays draining after enough history')

local currentCaster = casts[#casts].who
local beforeRemove = #casts
click(currentCaster .. '/Unassign')
advance(18000)
contains(currentCaster .. ' |')
assert(countCast(currentCaster, beforeRemove + 1) == 0)
assert(#casts > beforeRemove)
click('pool_' .. currentCaster .. '/Assign')
local beforeJoin = #casts
advance(30000)
assert(countCast(currentCaster, beforeJoin + 1) > 0, 'Rejoined worker did not cast')
contains('4/4 reporting')
pass('live remove during CH and rejoin while other clerics keep rotating')

input('Heal target', 'Alternate', 'Apply target')
advance(12000)
assert(casts[#casts].target == alternate.id)
slide('Cast spacing', 5.0)
advance(21000)
local latestSpacing = casts[#casts].time - casts[#casts - 1].time
assert(latestSpacing >= 5000 and latestSpacing < 5400)
pass('live target and delay changes')

check('Cancel CH at high HP', true)
local beforeInterrupt = #interrupts
advance(22000)
assert(#interrupts > beforeInterrupt)
for _, entry in ipairs(interrupts) do
    assert(entry.remaining > 0 and entry.remaining <= 1000 and entry.spell == 'Complete Heal')
end
check('Cancel CH at high HP', false)
local beforeReads = #tankHPReads
advance(12000)
assert(#tankHPReads == beforeReads)
pass('final-second HP gate and disabled HP-read behavior')

-- Range and other failures must skip rather than send a target or cast.
clerics[2].outOfRange = true
local beforeRange = #casts
advance(25000)
assert(countCast('Bravo', beforeRange + 1) == 0)
assert(#casts > beforeRange)
contains('Out of range')
clerics[2].outOfRange = false
pass('out-of-range worker skips and chain continues')

click('Stop Rotation')
advance(15000)
contains('Test Rotation | Stopped')
local stoppedCount = #casts
advance(10000)
assert(#casts == stoppedCount)
pass('stop confirms idle and produces no further casts')

-- Lost yield must stop instead of issuing another token.
dropNextYield = true
click('Start Rotation')
advance(45000)
contains('Test Rotation | Stopped')
assert(#casts == stoppedCount + 1, 'Speculative token dispatched after a lost yield')
pass('lost handoff fails closed without speculative duplicate')

click('Unload All')
advance(15000)
for _, state in ipairs(clerics) do assert(coroutine.status(state.thread) == 'dead') end
contains('0/4 reporting')
local saved = assert(loadfile(configFile))()
assert(saved.name == 'Test Rotation' and #saved.members == 4 and saved.delay == 5.0 and saved.tank == 'Alternate')
pass('unload acknowledgement and saved configuration')
driver.binding('exit')
advance(1000)
assert(coroutine.status(driver.thread) == 'dead')
launch(driver)
advance(1000)
contains('Test Rotation | Stopped')
contains('0/4 reporting')
assert(#casts == stoppedCount + 1)
pass('restart restores lineup and settings, never auto-starts')

-- Continue with the restored configuration, including fallback handling.
click('Load All')
advance(1000)
input('Heal target', 'Tank', 'Apply target')
tank.dead = true
local retryWorker = clients[saved.members[1]:lower()]
retryWorker.failAttempts = 1
local attemptStart = #gameCommands
click('Start Rotation')
advance(10000)
assert(casts[#casts].target == alternate.id)
local attemptTimes = {}
for index = attemptStart + 1, #gameCommands do
    local entry = gameCommands[index]
    if entry.who == retryWorker.name and entry.text:find('/casting', 1, true) then
        attemptTimes[#attemptTimes + 1] = entry.time
    end
end
assert(#attemptTimes == 2 and attemptTimes[2] - attemptTimes[1] >= 2000)
pass('fallback selection and bounded, throttled cast retry')
tank.dead = false

-- Send a duplicate token and a token that claims a different manager.
local recentToken
for index = #wireLog, 1, -1 do
    if wireLog[index].text:find(' token ', 1, true) then recentToken = wireLog[index]; break end
end
assert(recentToken)
local recipient = clients[recentToken.to:lower()]
local function invoke(state, command)
    local words = {}
    for word in command:sub(8):gmatch('%S+') do words[#words + 1] = word end
    state.binding(table.unpack(words))
end
local beforeDuplicate = #gameCommands
invoke(recipient, recentToken.text)
invoke(recipient, recentToken.text:gsub('lite110 Driver ', 'lite110 Other '))
advance(100)
assert(#gameCommands == beforeDuplicate)
pass('duplicate sequence and wrong-manager namespace ignored')

-- Keep the supervised simulation running beyond the former 15-minute limit.
-- Refill mock mana periodically to model enough in-game mana recovery;
-- the runtime script itself does not perform refills.
local longRunStart = clock
for _ = 1, 31 do
    for _, state in ipairs(clerics) do state.mana = 100 end
    advance(30000)
end
assert(clock - longRunStart > 900000)
contains('Test Rotation | Running')
local postDeadlineCasts = #casts
advance(15000)
assert(#casts > postDeadlineCasts, 'Casting did not continue after prior timeout')
check('Cancel CH at high HP', true)
local afterDeadlineInterrupts = #interrupts
advance(20000)
assert(#interrupts > afterDeadlineInterrupts, 'Live HP control stopped working after former deadline')
check('Cancel CH at high HP', false)
pass('rotation and live HP changes work beyond 15 minutes with enough mana')

-- Manager hard loss after a long run: workers must still lose their leases.
advance(1000)
driver.paused = true
advance(40000)
local lastStatus = {}
for _, event in ipairs(wireLog) do
    if event.text:find(' status ', 1, true) then lastStatus[event.from] = event.text end
end
for _, state in ipairs(clerics) do
    assert(lastStatus[state.name]:find(' idle ', 1, true), 'Lease did not expire for ' .. state.name)
end
driver.paused = false
advance(40000)
contains('Test Rotation | Stopped')
pass('manager loss expires worker leases; no silent restart')

-- A manual non-CH cast on the next worker in a live rotation must be
-- skipped rather than stopped, even if HP interruption is enabled.
for _, state in ipairs(clerics) do
    state.mana = 100
    state.readyAt = clock
end
check('Cancel CH at high HP', true)
click('Start Rotation')
local nextWorker = clients[saved.members[2]:lower()]
assert(nextWorker.castUntil <= clock, 'Expected next worker idle before manual cast')
nextWorker.castName = 'Other Spell'
nextWorker.castUntil = clock + 14000
nextWorker.readyAt = nextWorker.castUntil + 1500
local startOfManual = #casts
advance(12000)
assert(countCast(nextWorker.name, startOfManual + 1) == 0)
for _, entry in ipairs(interrupts) do assert(entry.spell == 'Complete Heal') end
click('Stop Rotation')
advance(15000)
contains('Test Rotation | Stopped')
check('Cancel CH at high HP', false)
pass('busy manual spell is skipped during active chain, never stopped')

-- With a single cleric, use a sufficient manual cycle; no automatic cadence.
for _, state in ipairs(clerics) do
    state.mana = 100
    state.readyAt = clock
end
for _, state in ipairs(clerics) do
    if state.name ~= 'Alpha' then click(state.name .. '/Unassign') end
end
slide('Cast spacing', 12.0)
local beforeSolo = #casts
click('Start Rotation')
advance(38000)
contains('[Current / Next]')
assert(#casts >= beforeSolo + 3)
for index = beforeSolo + 1, #casts do
    assert(casts[index].who == 'Alpha')
    if index > beforeSolo + 1 then
        assert(casts[index].time - casts[index - 1].time >= 12000)
    end
end
click('Alpha/Unassign')
advance(30000)
contains('Test Rotation | Stopped')
contains('0/0 reporting')
pass('single cleric repeats at manual 12s spacing; removing final member stops cleanly')

-- No unrelated manual cast is interrupted when the CH worker is armed.
click('pool_Alpha/Assign')
check('Cancel CH at high HP', true)
clerics[1].castName = 'Other Spell'
clerics[1].castUntil = clock + 15000
clerics[1].readyAt = clerics[1].castUntil + 1500
advance(1000)
local stopcastsBefore = #interrupts
-- Start is not shown while a loaded worker is busy.
contains(' | Busy')
advance(16000)
assert(#interrupts == stopcastsBefore)
pass('busy manual cast is not interrupted by idle worker')


driver.binding('exit')
advance(15000)
assert(coroutine.status(driver.thread) == 'dead')
for _, state in ipairs(clerics) do assert(coroutine.status(state.thread) == 'dead') end
local corrupt = assert(io.open(configFile, 'w'))
corrupt:write('return {schema = 1, delay = 0.1}')
corrupt:close()
launch(driver)
advance(2000)
contains('Invalid Lite configuration')
contains('0/0 reporting')
assert(assert(loadfile(configFile))().delay == 0.1)
driver.binding('exit')
advance(1000)
pass('invalid configuration loads empty stopped defaults without overwriting invalid file')

-- Older configurations recorded non-cleric priests and unverified names.
-- Simulate migration without assuming all previously saved clerics are online.
local legacy = assert(io.open(configFile, 'w'))
legacy:write('return ', serialize({
    schema = 1, pool = {'Alpha', 'Bravo', 'Druidy', 'Shamy', 'OfflineOld', 'OfflineAssigned'},
    members = {'Alpha', 'OfflineAssigned', 'Shamy', 'Bravo'}, name = 'Migrated Rotation',
    tank = 'Tank', fallback = '', delay = 4.5, hp = 90, interrupt = false
}))
legacy:close()
launch(driver)
-- Manually started workers from a separate computer can report into the manager.
for _, state in ipairs(clerics) do launch(state, 'worker', 'Driver') end
advance(6500)
contains('Migrated Rotation | Stopped')
contains('2/3 reporting')
local migrated = assert(loadfile(configFile))()
assert(migrated.clericsOnly == true and #migrated.members == 3)
assert(migrated.members[1] == 'Alpha' and migrated.members[2] == 'OfflineAssigned' and migrated.members[3] == 'Bravo')
for _, name in ipairs(migrated.pool) do
    assert(name ~= 'Druidy' and name ~= 'Shamy' and name ~= 'OfflineOld')
end
assert(not render():find('Druidy', 1, true) and not render():find('Shamy', 1, true))
pass('legacy pool cleanup removes non-clerics and unknown unassigned while keeping saved cleric order')

-- One deliberate Start action for ready clerics, with no hidden button or
-- automatic roster change on the ordinary Start action.
local beforePartialStart = #casts
click('Start Rotation')
contains('Unavailable: OfflineAssigned')
assert(#casts == beforePartialStart)
assert(#assert(loadfile(configFile))().members == 3)
dropPrepareFor = 'Alpha'
dropArmedStatusFor = 'Bravo'
local startupWireStart = #wireLog
click('Start Available Clerics (2/3)')
contains('Starting clerics: 0/2 ready')
contains('Waiting for: Alpha, Bravo')
advance(4000)
contains('Migrated Rotation | Running')
assert(droppedPrepare == 1 and droppedArmedStatus == 1)
local startupRequests = {Alpha = 0, Bravo = 0}
local prepareForAlpha
for index = startupWireStart + 1, #wireLog do
    local event = wireLog[index]
    assert(not (event.from == 'Driver' and
        (event.text:find(' configure ', 1, true) or event.text:find(' arm ', 1, true))), 'Two-stage start still used')
    if event.text:find(' prepare ', 1, true) then
        startupRequests[event.to] = startupRequests[event.to] + 1
        if event.to == 'Alpha' then prepareForAlpha = event.text end
        assert(event.text:find(' r1 Tank ' .. event.to .. ' ', 1, true), 'Startup packet must contain just the recipient name')
    end
end
assert(startupRequests.Alpha == 2 and startupRequests.Bravo == 2)
assert(#assert(loadfile(configFile))().members == 2)
pass('ready-only Start is explicit; single-step startup recovers dropped request and armed report')
-- A duplicated prepare during an active rotation must not reset sequence.
invoke(clerics[1], prepareForAlpha)
advance(6000)
assert(countCast('Alpha', beforePartialStart + 1) == 1)
assert(countCast('Bravo', beforePartialStart + 1) >= 1)
pass('duplicate prepare does not reset active casting/token state')
click('Stop Rotation')
advance(15000)
contains('Migrated Rotation | Stopped')

-- Hard failure names the worker, retries are bounded, and a delayed original
-- request cannot revive a stopped epoch.
dropAllPrepareFor = 'Bravo'
local beforeFailedStart = #casts
local failedWireStart = #wireLog
click('Start Rotation')
advance(9500)
contains('Stop confirmed. Startup timed out waiting for: Bravo')
assert(#casts == beforeFailedStart)
local attempts, latePrepare = 0, nil
for index = failedWireStart + 1, #wireLog do
    local event = wireLog[index]
    if event.to == 'Bravo' and event.text:find(' prepare ', 1, true) then
        attempts = attempts + 1
        latePrepare = event.text
    end
end
assert(attempts == 3)
dropAllPrepareFor = nil
invoke(clerics[2], latePrepare)
advance(5500)
assert(render():match('Bravo | %d+%% | Ready'), 'Delayed prepare revived retired epoch')
assert(#casts == beforeFailedStart)
pass('permanent startup loss stops after three attempts, names missing worker, rejects stale prepare')

-- Explicit Exit uses the existing graceful stop, not a forced Lua stop.
click('Start Rotation')
advance(1000)
contains('Migrated Rotation | Running')
local previousCount = #casts
click('Exit CHRot')
advance(15000)
assert(coroutine.status(driver.thread) == 'dead' and driver.draw == nil and driver.binding == nil)
for _, state in ipairs(clerics) do assert(coroutine.status(state.thread) == 'dead' and not state.binding) end
advance(10000)
assert(#casts == previousCount)
pass('Exit button gracefully stops and unloads assigned and unassigned clerics')

-- User-reported case: seven assigned and idle clerics spread across routing
-- modes. A single Start must recover a missed prepare and readiness report.
for index, name in ipairs({'Echo', 'Foxtrot', 'Golf'}) do
    clerics[#clerics + 1] = client(name, 'CLR', index + 10)
end
for _, state in ipairs(clerics) do
    state.mana = 100
    state.readyAt = clock
end
launch(driver)
advance(6500)
click('Load All')
advance(1500)
for _, name in ipairs({'Charlie', 'Delta', 'Echo', 'Foxtrot', 'Golf'}) do
    click('pool_' .. name .. '/Assign')
end
contains('7/7 reporting')
slide('Cast spacing', 4.0)
dropPrepareFor = 'Golf'
dropArmedStatusFor = 'Foxtrot'
local sevenStart = #casts
click('Start Rotation')
advance(85000)
contains('Migrated Rotation | Running')
assert(#casts >= sevenStart + 7)
for index, state in ipairs(clerics) do
    assert(casts[sevenStart + index].who == state.name)
end
assert(droppedPrepare == 2 and droppedArmedStatus == 2)
pass('seven ready clerics start on one click despite two lost startup packets')
local wrapCount = 0
for index = sevenStart + 2, #casts do
    local prior, current = casts[index - 1], casts[index]
    assert(current.who == clerics[(index - sevenStart - 1) % #clerics + 1].name)
    local gap = (current.time - prior.time) / 1000
    assert(gap >= 4 and gap < 4.4, 'Unexpected start spacing: ' .. tostring(gap))
    if prior.who == 'Golf' and current.who == 'Alpha' then wrapCount = wrapCount + 1 end
end
assert(wrapCount >= 2)
pass('seven cleric wraparound matches all other 4-second cast intervals')
driver.zone = 2
advance(15000)
contains('Migrated Rotation | Stopped')
contains('Manager left the starting zone')
local stoppedAfterZone = #casts
driver.zone = 1
advance(15000)
assert(#casts == stoppedAfterZone, 'Returning to zone automatically resumed casting')
contains('Migrated Rotation | Stopped')
pass('manager zoning still stops and returning does not resume')

-- If an assigned worker cannot confirm Stop, do not unload the others or
-- declare a clean exit. Once it reconnects, retrying Exit should succeed.
for _, state in ipairs(clerics) do state.mana = 100; state.readyAt = clock end
click('Start Rotation')
advance(500)
clerics[7].paused = true
local beforeStopFailure = #casts
closeWindow = true
render()
advance(31000)
contains('Exit unconfirmed: stop not confirmed')
assert(coroutine.status(driver.thread) ~= 'dead')
for _, state in ipairs(clerics) do assert(coroutine.status(state.thread) ~= 'dead') end
assert(#casts == beforeStopFailure)
clerics[7].paused = false
advance(6500)
driver.binding('exit')
advance(15000)
assert(coroutine.status(driver.thread) == 'dead')
for _, state in ipairs(clerics) do assert(coroutine.status(state.thread) == 'dead') end
pass('X refuses to close when stop is unconfirmed; retry succeeds after reconnect')
launch(driver)
advance(6500)
click('Load All')
advance(13000)
contains('7/7 reporting')
-- Unconfirmed exit must not silently close the manager. Simulate a stale
-- unassigned worker and retry only after the peer returns.
click('Golf/Unassign')
clerics[7].paused = true
advance(16000)
local beforeOfflineExit = #casts
click('Exit CHRot')
advance(46000)
contains('Exit unconfirmed: Golf')
assert(coroutine.status(driver.thread) ~= 'dead')
assert(coroutine.status(clerics[7].thread) ~= 'dead')
for index = 1, 6 do assert(coroutine.status(clerics[index].thread) == 'dead') end
assert(#casts == beforeOfflineExit)
clerics[7].paused = false
advance(6000)
click('Exit CHRot')
advance(1500)
assert(coroutine.status(driver.thread) == 'dead' and coroutine.status(clerics[7].thread) == 'dead')
assert(table.concat(messages, '\n'):find('Earlier load attempts never confirmed: OfflineAssigned', 1, true))
pass('disconnected unassigned worker keeps shutdown unconfirmed until manual retry')

-- Closing immediately after a Load All must still wait for those workers.
launch(driver)
advance(1000)
click("pool_OfflineAssigned/Forget")
-- Issue both intents in one frame, before the manager processes them.
uiClick = 'Load All'
render()
assert(not uiClick)
closeWindow = true
render()
advance(15000)
assert(coroutine.status(driver.thread) == 'dead')
for _, state in ipairs(clerics) do assert(coroutine.status(state.thread) == 'dead') end
pass('X waits for pending worker loads and unloads them before exit')
os.remove(configFile)
os.execute('rmdir "' .. tempDir .. '"')
print('ALL OFFLINE SMOKE TESTS PASSED')

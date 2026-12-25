-- CHRot Lite v2.0-beta
-- Developed from the original, in-game tested Complete Heal rotation engine.
-- HUMAN REVIEW REQUIRED: mq64 is not a module; the imaginary 64-cleric
-- orchestra has explicitly declined to certify this script.
local mq = require('mq')
local me = mq.TLO.Me
local VERSION = '2.0-beta'
local MIN_SPACING = 2.0
local MAX_SPACING = 120
local LEASE_MS = 30000
local LEASE_REFRESH_MS = 10000
local STATUS_FRESH_MS = 15000
local START_TIMEOUT_MS = 8000
local START_RETRY_MS = 2500
local START_MAX_ATTEMPTS = 3

local function log(messageText)
    print('[CHRot Lite] ' .. messageText)
end

local function validName(characterName)
    return type(characterName) == 'string' and #characterName <= 64
        and characterName:match('^%a+$') ~= nil
end

local function splitWords(inputText)
    local wordList = {}
    for word in (inputText or ''):gmatch('%S+') do
        wordList[#wordList + 1] = word
    end
    return wordList
end

local function sameName(firstName, secondName)
    return type(firstName) == 'string' and type(secondName) == 'string'
        and firstName:lower() == secondName:lower()
end

local function findMember(items, characterName)
    for memberIndex, memberName in ipairs(items) do
        if sameName(memberName, characterName) then
            return memberIndex
        end
    end
end

local arguments = {...}
local role = arguments[1] or 'manager'
local characterName = me.CleanName()
local managerName = role == 'manager' and characterName or arguments[2]
if not validName(characterName) or not validName(managerName)
    or (role ~= 'manager' and role ~= 'worker')
    or (role == 'worker' and sameName(characterName, managerName)) then
    log('Usage: /lua run chrot OR /lua run chrot worker ManagerName')
    return
end
-- Do not automatically load plugins or change their settings.
for _, pluginName in ipairs(role == 'manager' and {'MQ2DanNet'} or {'MQ2DanNet', 'MQ2Cast'}) do
    if not mq.TLO.Plugin(pluginName).IsLoaded() then
        log('Required plugin not loaded: ' .. pluginName .. '. Load it manually, then restart.')
        return
    end
end

-- DanNet accepts either a fully qualified server_character peer or a bare
-- character name scoped by DanNet to the local server. Some installations
-- return NULL for DanNet.Name even while peer messaging works.
local nodeName = mq.TLO.DanNet.Name()
local serverPrefix, nodeCharacter
if type(nodeName) == 'string' then
    serverPrefix, nodeCharacter = nodeName:match('^([%w_%-]+)_(%a+)$')
end
local qualifiedRouting = serverPrefix ~= nil and sameName(nodeCharacter, characterName)
if not qualifiedRouting then
    -- Local server identity is still required for config isolation and
    -- rejecting explicitly foreign-server peer-list entries.
    local function validServerName(value)
        return type(value) == 'string' and value:lower() ~= 'null'
            and value:match('^[%w_%-]+$') ~= nil
    end
    local serverName = mq.TLO.EverQuest.Server()
    if not validServerName(serverName) then
        serverName = mq.TLO.MacroQuest.Server()
    end
    if not validServerName(serverName) then
        log('Local server identity unavailable. Enter the game and restart.')
        return
    end
    serverPrefix = serverName:lower()
    log('DanNet node name unavailable; using same-server character routing (' .. serverPrefix .. ').')
end

local function peerAddress(recipient)
    if qualifiedRouting then
        return serverPrefix .. '_' .. recipient
    end
    -- Documented DanNet default: bare names resolve on the sender's server.
    return recipient
end

local function send(recipient, commandText)
    if validName(recipient) and not sameName(recipient, characterName) then
        mq.cmdf('/dexecute %s /chrot lite110 %s %s',
            peerAddress(recipient), managerName, commandText)
    end
end

local function isFiniteNumber(value, minimum, maximum)
    return type(value) == 'number' and value == value
        and value >= minimum and value <= maximum
end

local function validTargetList(targets)
    for _, targetName in ipairs(targets) do
        if not validName(targetName) then
            return false
        end
    end
    return #targets > 0
end

if role == 'manager' then
    local ImGui = require('ImGui')
    local pool = {}
    -- Retain the source's rotation record and state machine; Lite owns exactly one.
    local rotation = {
        id = 'r1', name = 'Complete Heal Rotation', tank = '', fallback = '',
        list = {}, delay = 4.5, hp = 90, interrupt = false, state = 'Stopped'
    }
    local debugMode = false
    local status, acks = {}, {}
    local serial = 0
    local open = true
    local quit = false
    local exitRequested = false
    local exitPhase, exitDeadline
    local nextLeaseAt = 0
    local message = 'Discover or add clerics, load workers, and select a target.'
    local configFilename = 'CHRot_Lite_' .. serverPrefix .. '_' .. characterName .. '.lua'
    local configPath = mq.configDir .. '/' .. configFilename
    local configurationNotice
    local legacyPool = false
    local dirty = false
    local saveAt = 0

    local function markDirty()
        dirty = true
        saveAt = mq.gettime() + 700
    end

    local function readConfig()
        -- Config is a local MQ-generated Lua data table. Use an empty environment
        -- when loading so the config cannot access MQ APIs or OS globals.
        local existingFile = io.open(configPath, 'r')
        if not existingFile then
            return
        end
        existingFile:close()
        local loader = loadfile(configPath, 't', {})
        if not loader then
            configurationNotice = 'Unreadable Lite configuration; using empty defaults. Saving disabled; move the invalid file aside and restart.'
            return
        end
        if setfenv then
            setfenv(loader, {})
        end
        local success, saved = pcall(loader)
        if not success or type(saved) ~= 'table' or saved.schema ~= 1
            or type(saved.pool) ~= 'table' or type(saved.members) ~= 'table'
            or not isFiniteNumber(saved.delay, MIN_SPACING, MAX_SPACING)
            or not isFiniteNumber(saved.hp, 1, 100)
            or type(saved.interrupt) ~= 'boolean'
            or type(saved.tank) ~= 'string' or type(saved.fallback) ~= 'string'
            or (saved.tank ~= '' and not validName(saved.tank))
            or (saved.fallback ~= '' and not validTargetList(splitWords(saved.fallback)))
            or type(saved.name) ~= 'string' or saved.name == ''
            or saved.name:find('[%c#]') then
            configurationNotice = 'Invalid Lite configuration; using empty defaults. Saving disabled; move the invalid file aside and restart.'
            return
        end
        local savedPool, savedMembers = {}, {}
        for _, name in ipairs(saved.pool) do
            if not validName(name) or sameName(name, characterName) or findMember(savedPool, name) then
                configurationNotice = 'Invalid saved cleric pool; using empty defaults. Saving disabled; move the invalid file aside and restart.'
                return
            end
            savedPool[#savedPool + 1] = name
        end
        for _, name in ipairs(saved.members) do
            if not findMember(savedPool, name) or findMember(savedMembers, name) then
                configurationNotice = 'Invalid saved membership; using empty defaults. Saving disabled; move the invalid file aside and restart.'
                return
            end
            savedMembers[#savedMembers + 1] = name
        end
        legacyPool = saved.clericsOnly ~= true
        pool = savedPool
        rotation.list = savedMembers
        rotation.name = saved.name
        rotation.tank = saved.tank
        rotation.fallback = saved.fallback
        rotation.delay = saved.delay
        rotation.hp = math.floor(saved.hp)
        rotation.interrupt = saved.interrupt
        message = 'Lite configuration restored. Rotation is stopped.'
    end

    local function saveConfig()
        if configurationNotice then
            dirty = false
            return
        end
        local success, errorText = pcall(mq.pickle, configFilename, {
            schema = 1, clericsOnly = true, pool = pool, members = rotation.list, name = rotation.name,
            tank = rotation.tank, fallback = rotation.fallback, delay = rotation.delay,
            hp = rotation.hp, interrupt = rotation.interrupt
        })
        if not success or errorText == false then
            message = 'Save failed: ' .. tostring(errorText)
        else
            dirty = false
        end
    end

    readConfig()
    local function freshStatus(characterName)
        local workerStatus = status[characterName:lower()]
        if workerStatus and mq.gettime() - workerStatus.time < STATUS_FRESH_MS then
            return workerStatus
        end
    end
    local function resetManaHistory(rotation)
        rotation.history = {}
        rotation.sampleAt = 0
        rotation.trends = {}
        rotation.summaryAt = 0
        rotation.summaryCache = nil
    end
    local function calculateTrend(rotation, characterName)
        local samples = rotation.history and rotation.history[characterName:lower()]
        if not samples or #samples < 2 or samples[#samples].time - samples[1].time < 30000 then
            return nil
        end
        local sumTime, sumMana, sumTimeSquared, sumTimeMana = 0, 0, 0, 0
        for _, sample in ipairs(samples) do
            local elapsedMinutes = (sample.time - samples[1].time) / 60000
            sumTime = sumTime + elapsedMinutes
            sumMana = sumMana + sample.mana
            sumTimeSquared = sumTimeSquared + elapsedMinutes * elapsedMinutes
            sumTimeMana = sumTimeMana + elapsedMinutes * sample.mana
        end
        local sampleCount = #samples
        local denominator = sampleCount * sumTimeSquared - sumTime * sumTime
        if denominator <= 0 then
            return nil
        end
        return (sampleCount * sumTimeMana - sumTime * sumMana) / denominator
    end
    local function cachedManaTrend(rotation, characterName)
        local currentTime = mq.gettime()
        local key = characterName:lower()
        rotation.trends = rotation.trends or {}
        local cachedTrend = rotation.trends[key]
        if not cachedTrend or currentTime - cachedTrend.time >= 1000 then
            cachedTrend = { time = currentTime, value = calculateTrend(rotation, characterName) }
            rotation.trends[key] = cachedTrend
        end
        return cachedTrend.value
    end
    local function trendText(manaTrend)
        if not manaTrend then
            return 'Measuring...'
        elseif manaTrend < -0.5 then
            return ('Draining %.1f%%/min'):format(-manaTrend)
        elseif manaTrend > 0.5 then
            return ('Gaining %.1f%%/min'):format(manaTrend)
        else
            return 'Stable'
        end
    end
    local function drawTrend(manaTrend, label)
        if manaTrend and manaTrend < -0.5 then
            ImGui.TextColored(1, 0.3, 0.3, 1, label)
        elseif manaTrend and manaTrend > 0.5 then
            ImGui.TextColored(0.3, 1, 0.4, 1, label)
        else
            ImGui.Text(label)
        end
    end
    -- Cache the aggregate mana trend and earliest projected exhaustion.
    local function manaSummary(rotation)
        local currentTime = mq.gettime()
        if rotation.summaryCache and currentTime < (rotation.summaryAt or 0) then
            local cachedSummary = rotation.summaryCache
            return cachedSummary.average, cachedSummary.worst, cachedSummary.worstName, cachedSummary.earliestExhaustion, cachedSummary.count
        end
        local sum, count, worst, worstName, earliestExhaustion = 0, 0, nil, nil, nil
        for _, characterName in ipairs(rotation.list) do
            local workerStatus = freshStatus(characterName)
            local manaTrend = workerStatus and cachedManaTrend(rotation, characterName)
            if manaTrend then
                sum = sum + manaTrend
                count = count + 1
                if not worst or manaTrend < worst then
                    worst = manaTrend
                    worstName = characterName
                end
                if manaTrend < -0.5 and workerStatus.mana then
                    local minutesRemaining = workerStatus.mana / -manaTrend
                    earliestExhaustion = not earliestExhaustion and minutesRemaining or math.min(earliestExhaustion, minutesRemaining)
                end
            end
        end
        local average = count > 0 and sum / count or nil
        rotation.summaryCache = { average = average, worst = worst, worstName = worstName, earliestExhaustion = earliestExhaustion, count = count }
        rotation.summaryAt = currentTime + 1000
        return average, worst, worstName, earliestExhaustion, count
    end

    -- Manager lifecycle, ownership and network processing. The draw callback
    -- below does not invoke any of these functions.
    local moving
    local lifecycle = {}
    -- Keep reported workers until exit is acknowledged, even if status goes stale.
    -- A timed-out load that never reported is not proof a worker exists.
    local knownWorkers, unconfirmedLoads = {}, {}
    local classes, peers = {}, {}
    local scanRequested = true
    local peerListAvailable = false

    -- Class verification is performed only on startup/manual discovery or
    -- explicit Add, never during a render or a periodic status refresh.
    local function verifiedClass(memberName)
        local workerStatus = freshStatus(memberName)
        if workerStatus then
            return workerStatus.className
        end
        local key = memberName:lower()
        local localSpawn = mq.TLO.Spawn('pc =' .. memberName)
        if (localSpawn.ID() or 0) > 0 then
            local className = localSpawn.Class.ShortName()
            if type(className) == 'string' and className ~= '' and className ~= 'NULL' then
                classes[key] = className
            end
        end
        return classes[key]
    end

    local function sanitizeClericPool()
        local removed = 0
        for poolIndex = #pool, 1, -1 do
            local memberName = pool[poolIndex]
            local memberIndex = findMember(rotation.list, memberName)
            local className = verifiedClass(memberName)
            -- Legacy unassigned names may include offline druids/shamans.
            -- Discard unknown legacy unassigned entries once; discovery or a
            -- worker report can restore actual clerics. Preserve an unverifiable
            -- saved lineup so an offline cleric's order is not lost.
            local unwanted = (className and className ~= 'CLR')
                or (legacyPool and not memberIndex and className ~= 'CLR')
            if unwanted and not lifecycle[memberName:lower()] and not moving
                and (not memberIndex or rotation.state == 'Stopped') then
                table.remove(pool, poolIndex)
                if memberIndex then
                    table.remove(rotation.list, memberIndex)
                end
                removed = removed + 1
            end
        end
        if removed > 0 or legacyPool then
            markDirty()
        end
        legacyPool = false
        return removed
    end

    local function discover()
        local removed = sanitizeClericPool()
        local cleanupNotice = removed > 0 and (' Removed %d non-cleric or unverified legacy entries.'):format(removed) or ''
        local success, peerNames = pcall(function()
            return mq.TLO.DanNet.Peers()
        end)
        peerListAvailable = success and type(peerNames) == 'string' and peerNames ~= 'NULL'
        if not peerListAvailable then
            message = 'DanNet peer list unavailable.' .. cleanupNotice
            return
        end
        local discoveredPeers = {}
        for peerName in peerNames:gmatch('[^|]+') do
            local peerServer, peerCharacter = peerName:match('^(.*)_(%a+)$')
            -- Some DanNet configurations return unqualified peer names.
            -- For unqualified names, only local-zone class lookup is used.
            peerCharacter = peerCharacter or peerName
            if (not peerServer or peerServer:lower() == serverPrefix:lower())
                and validName(peerCharacter) and not sameName(peerCharacter, characterName) then
                local key = peerCharacter:lower()
                discoveredPeers[key] = true
                if verifiedClass(peerCharacter) == 'CLR' and not findMember(pool, peerCharacter) then
                    pool[#pool + 1] = peerCharacter
                    markDirty()
                end
            end
        end
        peers = discoveredPeers
        message = 'Cleric discovery complete. Out-of-zone clerics need a prior class verification or a worker report.' .. cleanupNotice
    end

    local function eligible(memberName)
        local workerStatus = freshStatus(memberName)
        local className = workerStatus and workerStatus.className or classes[memberName:lower()]
        return className == nil or className == 'CLR'
    end

    local function memberOwned(memberName)
        return findMember(rotation.list, memberName) ~= nil
    end

    local function stop(reason)
        if rotation.state == 'Stopped' or rotation.state == 'Stopping' then
            return
        end
        local stopMembers = {}
        for _, memberName in ipairs(rotation.list) do
            stopMembers[#stopMembers + 1] = memberName
        end
        if moving and not findMember(stopMembers, moving.name) then
            stopMembers[#stopMembers + 1] = moving.name
        end
        -- Retain previously unconfirmed workers when retrying a Stop.
        for _, memberName in ipairs(rotation.stopMembers or {}) do
            if not findMember(stopMembers, memberName) then
                stopMembers[#stopMembers + 1] = memberName
            end
        end
        moving = nil
        rotation.stopMembers = stopMembers
        rotation.holder = nil
        rotation.tokenDeadline = nil
        rotation.retryAt = nil
        rotation.warning = nil
        local stoppedEpoch = rotation.epoch
        rotation.state = 'Stopping'
        rotation.epoch = nil
        serial = serial + 1
        rotation.stopNonce = characterName .. '-stop-' .. os.time() .. '-' .. mq.gettime() .. '-' .. serial
        rotation.stopAt = mq.gettime()
        rotation.deadline = rotation.stopAt + 30000
        for _, memberName in ipairs(stopMembers) do
            send(memberName, 'halt all ' .. rotation.stopNonce .. ' ' .. (stoppedEpoch or '-'))
        end
        rotation.stopReason = reason or 'Stopping. Any active heal may finish.'
        message = rotation.stopReason
    end

    local function targetList()
        return rotation.tank .. (rotation.fallback ~= ''
            and ',' .. table.concat(splitWords(rotation.fallback), ',') or '')
    end

    local function configureWorker(memberName, acknowledgement, memberList)
        send(memberName, ('configure %s %s %s %s %.1f %d %d'):format(
            acknowledgement, rotation.id, targetList(), table.concat(memberList, ','),
            rotation.delay, rotation.interrupt and 1 or 0, rotation.hp))
    end

    -- A single startup request carries the settings and arms the recipient.
    -- Only its own name is necessary; the manager, not the worker, owns order.
    local function prepareWorker(memberName)
        send(memberName, ('prepare %s %s %s %s %.1f %d %d'):format(
            rotation.epoch, rotation.id, targetList(), memberName, rotation.delay,
            rotation.interrupt and 1 or 0, rotation.hp))
    end

    local function startReadiness(memberName, workerStatus)
        if lifecycle[memberName:lower()] then
            return 'operation pending'
        elseif not workerStatus then
            return 'not reporting'
        elseif workerStatus.className ~= 'CLR' then
            return 'not a cleric'
        elseif workerStatus.mode ~= 'idle' then
            return workerStatus.mode
        end
    end

    local function start(readyOnly)
        if mq.TLO.MacroQuest.GameState() ~= 'INGAME' or me.Zoning() then
            message = 'Manager must be in game before starting.'
            return
        end
        if moving or rotation.state ~= 'Stopped' then
            message = 'Stop and resolve pending operations first.'
            return
        end
        if #rotation.list == 0 or not validName(rotation.tank)
            or (rotation.fallback ~= '' and not validTargetList(splitWords(rotation.fallback))) then
            message = 'Configure a valid target and at least one cleric.'
            return
        end
        local readyMembers, unavailableMembers = {}, {}
        for _, memberName in ipairs(rotation.list) do
            local problem = startReadiness(memberName, freshStatus(memberName))
            if problem then
                unavailableMembers[#unavailableMembers + 1] = memberName
            else
                readyMembers[#readyMembers + 1] = memberName
            end
        end
        if #readyMembers == 0 then
            message = 'No ready clerics. Load workers and wait for idle reports.'
            return
        elseif #unavailableMembers > 0 and not readyOnly then
            message = 'Unavailable: ' .. table.concat(unavailableMembers, ', ') .. '. Use Start ready clerics or resolve availability.'
            return
        end
        rotation.zoneId = mq.TLO.Zone.ID() or 0
        if rotation.zoneId == 0 then
            message = 'Manager zone not ready.'
            return
        end
        -- Only the explicitly labeled ready-only action changes assignment.
        -- Others remain in the pool for later manual assignment.
        if #unavailableMembers > 0 then
            rotation.list = readyMembers
            markDirty()
        end
        resetManaHistory(rotation)
        serial = serial + 1
        rotation.epoch = characterName .. '-' .. os.time() .. '-' .. mq.gettime() .. '-' .. serial
        rotation.state = 'Starting'
        rotation.deadline = mq.gettime() + START_TIMEOUT_MS
        rotation.nextStartRetryAt = mq.gettime() + START_RETRY_MS
        rotation.startAttempts = 1
        rotation.sequence = 0
        rotation.noArmedSince = nil
        rotation.health = nil
        rotation.warning = nil
        nextLeaseAt = 0
        for _, memberName in ipairs(rotation.list) do
            prepareWorker(memberName)
        end
        message = #unavailableMembers > 0 and ('Starting ready clerics. Moved to Unassigned: ' .. table.concat(unavailableMembers, ', '))
            or 'Starting clerics.'
    end

    local function requestWorker(memberName, action)
        if moving or not validName(memberName) or sameName(memberName, characterName)
            or not findMember(pool, memberName) then
            return
        end
        local key = memberName:lower()
        if lifecycle[key] then
            return
        end
        local workerStatus = freshStatus(memberName)
        if action == 'load' then
            if workerStatus or not eligible(memberName) or (memberOwned(memberName) and rotation.state ~= 'Stopped' and rotation.state ~= 'Unconfirmed') then
                return
            end
            -- Explicit user action only. CHRot does not install files on peers.
            mq.cmdf('/dexecute %s /lua run chrot worker %s',
                peerAddress(memberName), characterName)
            unconfirmedLoads[key] = nil
            lifecycle[key] = {action = 'load', name = memberName, deadline = mq.gettime() + 12000}
        elseif action == 'unload' and workerStatus then
            if memberOwned(memberName) and rotation.state ~= 'Stopped' then
                stop('Stopping before unloading ' .. memberName)
            end
            lifecycle[key] = {action = 'unload', name = memberName, deadline = mq.gettime() + 45000}
        end
    end

    local function setWorkerOption(settingName, settingValue)
        if rotation.state == 'Running' then
            for _, memberName in ipairs(rotation.list) do
                send(memberName, ('set %s %s %s'):format(rotation.epoch, settingName, tostring(settingValue)))
            end
        end
    end

    -- Remove membership before requesting a halt.
    -- If the member owns the token, routeToken waits for its yield first.
    local function removeMember(transferRequest)
        local memberIndex = findMember(rotation.list, transferRequest.name)
        if memberIndex then
            table.remove(rotation.list, memberIndex)
        end
        resetManaHistory(rotation)
        markDirty()
        send(transferRequest.name, 'halt all ' .. transferRequest.nonce)
        transferRequest.phase = 'drain'
        transferRequest.since = mq.gettime()
        transferRequest.deadline = transferRequest.since + 30000
    end

    local function dispatch(firstMemberIndex, skips)
        if rotation.state ~= 'Running' or #rotation.list == 0 then
            return
        end
        local currentTime = mq.gettime()
        for offset = 0, #rotation.list - 1 do
            local memberIndex = (firstMemberIndex + offset - 1) % #rotation.list + 1
            local memberName = rotation.list[memberIndex]
            local workerStatus = freshStatus(memberName)
            if workerStatus and workerStatus.mode == 'armed' and workerStatus.epoch == rotation.epoch then
                rotation.sequence = rotation.sequence + 1
                rotation.holder = memberName
                rotation.retryAt = nil
                -- A lost yield is never replaced speculatively. Stop if this expires.
                rotation.tokenDeadline = currentTime + math.max(15000, rotation.delay * 1000 + 10000)
                send(memberName, ('token %s %d %d'):format(rotation.epoch, rotation.sequence, skips or 0))
                return
            end
        end
        rotation.holder = nil
        rotation.tokenDeadline = nil
        rotation.retryAt = currentTime + 2000
        rotation.nextIndex = firstMemberIndex
    end

    -- Accept exactly the current holder's sequence.
    local function routeToken(memberName, sequence, skips)
        if rotation.state ~= 'Running' or not sameName(rotation.holder, memberName)
            or sequence ~= rotation.sequence then
            return
        end
        local memberIndex = findMember(rotation.list, memberName)
        if not memberIndex then
            return
        end
        local nextName = rotation.list[memberIndex % #rotation.list + 1]
        if moving and moving.source and moving.phase == 'release' and sameName(moving.name, memberName) then
            removeMember(moving)
            if #rotation.list == 0 then
                stop('Last cleric removed. Confirming it has stopped.')
                return
            end
            nextName = rotation.list[(memberIndex - 1) % #rotation.list + 1]
        end
        if skips == 0 then
            rotation.warning = nil
        end
        local nextMemberIndex = findMember(rotation.list, nextName) or 1
        rotation.holder = nil
        rotation.tokenDeadline = nil
        if skips >= #rotation.list then
            rotation.retryAt = mq.gettime() + 2000
            rotation.nextIndex = nextMemberIndex
            rotation.warning = 'All recent cast attempts failed; retrying after 2s.'
            return
        end
        dispatch(nextMemberIndex, skips)
    end

    local function requestTransfer(memberName, joining)
        if moving or lifecycle[memberName:lower()] or not findMember(pool, memberName)
            or joining == memberOwned(memberName) or (joining and not eligible(memberName))
            or (rotation.state ~= 'Running' and rotation.state ~= 'Stopped') then
            message = 'Transfer unavailable. Wait for a stable rotation.'
            return
        end
        local workerStatus = freshStatus(memberName)
        if rotation.state == 'Stopped' then
            if workerStatus and workerStatus.mode ~= 'idle' then
                message = 'Worker must be idle.'
                return
            end
            if joining then
                rotation.list[#rotation.list + 1] = memberName
            else
                table.remove(rotation.list, findMember(rotation.list, memberName))
            end
            resetManaHistory(rotation)
            markDirty()
            return
        end
        if not workerStatus or (joining and workerStatus.mode ~= 'idle')
            or (not joining and (workerStatus.mode ~= 'armed' or workerStatus.epoch ~= rotation.epoch)) then
            message = memberName .. ' is not ready for live transfer.'
            return
        end
        serial = serial + 1
        moving = {
            name = memberName, source = not joining, joining = joining,
            phase = 'release', nonce = rotation.epoch .. '-move-' .. serial,
            deadline = mq.gettime() + math.max(30000, rotation.delay * 1000 + 15000)
        }
        if joining then
            -- Idle-join fast path: no second halt is needed.
            moving.phase = 'drain'
            moving.since = workerStatus.time - 1
        elseif not sameName(rotation.holder, memberName) then
            removeMember(moving)
        end
        message = 'Transferring ' .. memberName
    end

    local function processTransfer(currentTime)
        if not moving then
            return
        end
        local transferRequest = moving
        local workerStatus = freshStatus(transferRequest.name)
        if rotation.state ~= 'Running' or currentTime >= transferRequest.deadline then
            stop('Transfer state uncertain: ' .. transferRequest.name .. '. Confirming stop.')
        elseif transferRequest.phase == 'release' and not sameName(rotation.holder, transferRequest.name) then
            removeMember(transferRequest)
        elseif transferRequest.phase == 'drain' and workerStatus and workerStatus.mode == 'idle'
            and workerStatus.time > transferRequest.since
            and (transferRequest.joining or workerStatus.haltNonce == transferRequest.nonce) then
            if not transferRequest.joining then
                message = transferRequest.name .. ' moved to Unassigned.'
                moving = nil
                if #rotation.list == 0 then
                    stop('Last cleric removed.')
                end
            else
                transferRequest.ack = transferRequest.nonce .. '-join'
                transferRequest.phase = 'configure'
                transferRequest.deadline = currentTime + 8000
                configureWorker(transferRequest.name, transferRequest.ack, {transferRequest.name})
            end
        elseif transferRequest.phase == 'configure' and acks[transferRequest.name:lower()] == transferRequest.ack then
            transferRequest.phase = 'arm'
            transferRequest.since = currentTime
            transferRequest.deadline = currentTime + 8000
            send(transferRequest.name, ('armjoin %s %s %d'):format(rotation.epoch, transferRequest.ack, rotation.sequence))
        elseif transferRequest.phase == 'arm' and workerStatus and workerStatus.mode == 'armed'
            and workerStatus.epoch == rotation.epoch and workerStatus.time >= transferRequest.since then
            rotation.list[#rotation.list + 1] = transferRequest.name
            resetManaHistory(rotation)
            markDirty()
            message = transferRequest.name .. ' joined the rotation.'
            moving = nil
        end
    end

    -- All network commands are namespaced and addressed to this manager.
    -- This is version isolation, not authentication; DanNet peers must be trusted.
    mq.bind('/chrot', function(namespace, addressedManager, commandWord, memberName,
        argumentOne, argumentTwo, argumentThree, argumentFour, className, epoch, haltNonce, remaining, tokenSequence)
        if namespace == 'show' then
            open = true
        elseif namespace == 'stop' then
            stop('Manual stop.')
        elseif namespace == 'exit' then
            exitRequested = true
        elseif namespace == 'lite110' and sameName(addressedManager, characterName) and validName(memberName) then
            if commandWord == 'yield' and not exitRequested and argumentOne == rotation.epoch then
                local skips = tonumber(argumentThree)
                if isFiniteNumber(skips, 0, 100000) then
                    routeToken(memberName, tonumber(argumentTwo), skips)
                end
            elseif commandWord == 'ack' and argumentOne and findMember(pool, memberName) then
                acks[memberName:lower()] = argumentOne
            elseif commandWord == 'status' and className == 'CLR'
                and (argumentOne == 'idle' or argumentOne == 'armed' or argumentOne == 'busy')
                and argumentThree and argumentFour and epoch and haltNonce then
                local mana = tonumber(argumentTwo)
                if not isFiniteNumber(mana, 0, 100) then
                    return
                end
                classes[memberName:lower()] = className
                knownWorkers[memberName:lower()] = memberName
                unconfirmedLoads[memberName:lower()] = nil
                status[memberName:lower()] = {
                    mode = argumentOne, mana = mana, rotationId = argumentThree, cast = argumentFour,
                    className = className, epoch = epoch, haltNonce = haltNonce,
                    remaining = tonumber(remaining), tokenSequence = tonumber(tokenSequence), time = mq.gettime()
                }
                if not findMember(pool, memberName) and not sameName(memberName, characterName) then
                    pool[#pool + 1] = memberName
                    markDirty()
                end
            elseif commandWord == 'bye' then
                local key = memberName:lower()
                local workerOperation = lifecycle[key]
                if knownWorkers[key] and (not workerOperation or workerOperation.action ~= 'load') then
                    if workerOperation and workerOperation.action == 'unload' then
                        workerOperation.bye = true
                    end
                    knownWorkers[key] = nil
                    status[key] = nil
                end
            end
        end
    end)

    local function sampleMana(currentTime)
        if currentTime < (rotation.sampleAt or 0) then
            return
        end
        rotation.sampleAt = currentTime + 5000
        rotation.history = rotation.history or {}
        for _, memberName in ipairs(rotation.list) do
            local key = memberName:lower()
            local workerStatus = freshStatus(memberName)
            if workerStatus and workerStatus.mode == 'armed' and workerStatus.epoch == rotation.epoch then
                local samples = rotation.history[key] or {}
                rotation.history[key] = samples
                samples[#samples + 1] = {time = currentTime, mana = workerStatus.mana}
                while #samples > 0 and currentTime - samples[1].time > 120000 do
                    table.remove(samples, 1)
                end
            else
                rotation.history[key] = nil
                rotation.trends[key] = nil
            end
        end
    end

    local function processLifecycle(currentTime)
        for key, workerOperation in pairs(lifecycle) do
            local workerStatus = freshStatus(workerOperation.name)
            if workerOperation.action == 'load' and workerStatus then
                lifecycle[key] = nil
                message = workerOperation.name .. ' worker reporting.'
                if debugMode then
                    send(workerOperation.name, 'debug 1')
                end
            elseif workerOperation.action == 'unload' and workerOperation.bye and not workerStatus then
                lifecycle[key] = nil
                message = workerOperation.name .. ' exit acknowledged.'
            elseif currentTime >= workerOperation.deadline then
                if workerOperation.action == 'load' and not knownWorkers[key] then
                    unconfirmedLoads[key] = workerOperation.name
                end
                lifecycle[key] = nil
                message = workerOperation.name .. ' operation not confirmed.'
            elseif workerOperation.action == 'unload' and not workerOperation.sent and workerStatus
                and workerStatus.mode == 'idle' and (not memberOwned(workerOperation.name) or rotation.state == 'Stopped') then
                workerOperation.sent = true
                send(workerOperation.name, 'exit')
            end
        end
    end

    local function tickRotation(currentTime)
        local state = rotation.state
        if state == 'Starting' or state == 'Running' then
            if mq.TLO.MacroQuest.GameState() ~= 'INGAME' or me.Zoning()
                or (mq.TLO.Zone.ID() or 0) ~= rotation.zoneId then
                stop('Manager left the starting zone.')
                return
            end
        end
        if state == 'Starting' then
            local missing = {}
            for _, memberName in ipairs(rotation.list) do
                local workerStatus = freshStatus(memberName)
                if not workerStatus or workerStatus.mode ~= 'armed' or workerStatus.epoch ~= rotation.epoch then
                    missing[#missing + 1] = memberName
                end
            end
            if #missing == 0 then
                rotation.state = 'Running'
                resetManaHistory(rotation)
                dispatch(1, 0)
                message = 'Rotation running. Remain at your keyboard.'
            elseif currentTime >= rotation.deadline then
                stop('Startup timed out waiting for: ' .. table.concat(missing, ', '))
            elseif currentTime >= rotation.nextStartRetryAt and rotation.startAttempts < START_MAX_ATTEMPTS then
                rotation.startAttempts = rotation.startAttempts + 1
                rotation.nextStartRetryAt = currentTime + START_RETRY_MS
                for _, memberName in ipairs(missing) do
                    prepareWorker(memberName)
                end
                message = 'Retrying startup: ' .. table.concat(missing, ', ')
            end
        elseif state == 'Stopping' then
            local allIdle = true
            for _, memberName in ipairs(rotation.stopMembers) do
                local workerStatus = freshStatus(memberName)
                if not workerStatus or workerStatus.mode ~= 'idle'
                    or workerStatus.haltNonce ~= rotation.stopNonce then
                    allIdle = false
                end
            end
            if allIdle then
                rotation.state = 'Stopped'
                rotation.stopMembers = nil
                message = 'Stop confirmed. ' .. (rotation.stopReason or '')
            elseif currentTime >= rotation.deadline then
                rotation.state = 'Unconfirmed'
                message = 'Stop unconfirmed. Reconnect workers and retry Stop; do not restart.'
            end
        elseif state == 'Running' then
            if currentTime >= nextLeaseAt then
                nextLeaseAt = currentTime + LEASE_REFRESH_MS
                for _, memberName in ipairs(rotation.list) do
                    send(memberName, 'lease ' .. rotation.epoch)
                end
            end
            sampleMana(currentTime)
            -- If all members lost their lease (for example after manager
            -- suspension), do not retry forever against an entirely idle roster.
            local anyArmed = false
            for _, memberName in ipairs(rotation.list) do
                local workerStatus = freshStatus(memberName)
                if workerStatus and workerStatus.mode == 'armed' and workerStatus.epoch == rotation.epoch then
                    anyArmed = true
                    break
                end
            end
            if anyArmed or moving then
                rotation.noArmedSince = nil
            else
                rotation.noArmedSince = rotation.noArmedSince or currentTime
                if currentTime - rotation.noArmedSince >= 8000 then
                    stop('No armed workers remain.')
                    return
                end
            end
            if rotation.holder and rotation.tokenDeadline and currentTime >= rotation.tokenDeadline then
                stop('Token timeout: ' .. rotation.holder .. '. No speculative reissue.')
            elseif not rotation.holder and rotation.retryAt and currentTime >= rotation.retryAt then
                dispatch(rotation.nextIndex or 1, 0)
            end
        end
    end

    -- UI intent queue: only the manager loop performs commands, config writes,
    -- membership changes and TLO queries. The render callback reads a snapshot.
    local intents = {}
    local function enqueue(action, value, extra)
        intents[#intents + 1] = {action = action, value = value, extra = extra}
    end

    local function processIntents()
        local queued = intents
        intents = {}
        for _, intent in ipairs(queued) do
            local action, value = intent.action, intent.value
            local editable = rotation.state == 'Stopped' and not moving
            local live = rotation.state == 'Running' and not moving
            if action == 'discover' then
                scanRequested = true
            elseif action == 'exit' then
                exitRequested = true
                -- Do not process any later queued UI actions before exit.
                return
            elseif action == 'start' then
                start(intent.value == true)
            elseif action == 'stop' then
                stop('Manual stop.')
            elseif action == 'worker' then
                requestWorker(value, intent.extra)
            elseif action == 'workerAll' then
                if value == 'unload' and rotation.state ~= 'Stopped' then
                    stop('Stopping before Unload All.')
                end
                for _, memberName in ipairs(pool) do
                    requestWorker(memberName, value)
                end
            elseif action == 'transfer' and validName(value) then
                requestTransfer(value, intent.extra)
            elseif action == 'add' and validName(value) and not sameName(value, characterName)
                and not findMember(pool, value) then
                local className = verifiedClass(value)
                if className == 'CLR' then
                    pool[#pool + 1] = value
                    markDirty()
                    message = value .. ' added to Unassigned Clerics.'
                elseif className then
                    message = 'Only clerics can be added to CHRot Lite.'
                else
                    message = 'Cleric class not verified. Bring the cleric into zone or start its worker manually.'
                end
            elseif action == 'forget' and validName(value) and not memberOwned(value)
                and not freshStatus(value) and not lifecycle[value:lower()] and not moving then
                local poolIndex = findMember(pool, value)
                if poolIndex then
                    table.remove(pool, poolIndex)
                    markDirty()
                end
            elseif action == 'reorder' and editable then
                local memberIndex = findMember(rotation.list, value)
                local destinationIndex = memberIndex and memberIndex + intent.extra
                if destinationIndex and destinationIndex >= 1 and destinationIndex <= #rotation.list then
                    rotation.list[memberIndex], rotation.list[destinationIndex] =
                        rotation.list[destinationIndex], rotation.list[memberIndex]
                    markDirty()
                end
            elseif action == 'rename' and (editable or live) then
                if type(value) == 'string' and value ~= '' and not value:find('[%c#]') then
                    rotation.name = value
                    markDirty()
                else
                    message = 'Invalid rotation name.'
                end
            elseif action == 'target' and (editable or live) then
                if validName(value) then
                    rotation.tank = value
                    setWorkerOption('targets', targetList())
                    markDirty()
                else
                    message = 'Invalid target name.'
                end
            elseif action == 'fallback' and editable then
                if value == '' or validTargetList(splitWords(value)) then
                    rotation.fallback = value
                    markDirty()
                else
                    message = 'Fallbacks must be space-separated character names.'
                end
            elseif action == 'delay' and (editable or live) and isFiniteNumber(value, MIN_SPACING, MAX_SPACING) then
                rotation.delay = math.floor(value * 10 + 0.5) / 10
                setWorkerOption('delay', rotation.delay)
                if rotation.holder then
                    rotation.tokenDeadline = math.max(rotation.tokenDeadline or 0,
                        mq.gettime() + rotation.delay * 1000 + 10000)
                end
                resetManaHistory(rotation)
                markDirty()
            elseif action == 'interrupt' and (editable or live) then
                rotation.interrupt = value == true
                setWorkerOption('interrupt', rotation.interrupt and 1 or 0)
                markDirty()
            elseif action == 'hp' and (editable or live) and isFiniteNumber(value, 1, 100) then
                rotation.hp = math.floor(value)
                setWorkerOption('stophp', rotation.hp)
                markDirty()
            elseif action == 'debug' then
                debugMode = value == true
                for _, memberName in ipairs(pool) do
                    if freshStatus(memberName) then
                        send(memberName, 'debug ' .. (debugMode and '1' or '0'))
                    end
                end
            end
        end
    end

    local function connectionLabel(memberName)
        -- Discovery cannot prove a worker is unloaded; a missing report can
        -- also mean a disconnected client. Keep exact details in Debug Mode.
        if not debugMode then
            return 'Not Reporting'
        end
        if not peerListAvailable then
            return 'No worker status'
        elseif peers[memberName:lower()] then
            return 'Seen at discovery / not reporting'
        end
        return 'Not seen at discovery / not reporting'
    end

    local function rowText(memberName, className, workerStatus)
        if debugMode then
            return memberName .. ' [' .. className .. '] | ' ..
                (workerStatus and (workerStatus.mana .. '% ' .. workerStatus.cast:gsub('-', ' ') .. ' | ' .. workerStatus.mode)
                    or connectionLabel(memberName))
        end
        local nameLabel = memberName .. (className == '?' and ' [Unverified]' or '')
        if not workerStatus then
            return nameLabel .. ' | ' .. connectionLabel(memberName)
        end
        local castLabel = workerStatus.cast:gsub('-', ' ')
        if castLabel == 'CH' then
            castLabel = 'Casting CH'
        elseif workerStatus.mode == 'armed' and workerStatus.epoch ~= rotation.epoch then
            castLabel = 'Active outside rotation'
        elseif castLabel == 'Ready' and workerStatus.mode == 'armed' then
            castLabel = 'Rotation Ready'
        end
        return nameLabel .. ' | ' .. workerStatus.mana .. '% | ' .. castLabel
    end

    local transferLabels = {
        release = 'Waiting for handoff', drain = 'Waiting for idle',
        configure = 'Configuring', arm = 'Joining'
    }

    local function makeRow(memberName, assignedMember)
        local workerStatus = freshStatus(memberName)
        local operation = lifecycle[memberName:lower()]
        local manaTrend = nil
        if assignedMember and rotation.state == 'Running' and workerStatus
            and workerStatus.mode == 'armed' and workerStatus.epoch == rotation.epoch then
            manaTrend = cachedManaTrend(rotation, memberName)
        end
        local className = classes[memberName:lower()] == 'CLR' and 'CLR' or '?'
        return {
            name = memberName, className = className, loaded = not not workerStatus,
            text = rowText(memberName, className, workerStatus),
            operation = operation and (operation.action == 'load' and 'Loading...' or 'Unloading...'),
            canLoad = eligible(memberName) and not workerStatus
                and (not assignedMember or rotation.state == 'Stopped' or rotation.state == 'Unconfirmed'),
            canUnload = workerStatus ~= nil,
            canTransfer = not operation and not moving and (rotation.state == 'Stopped'
                and (not assignedMember and eligible(memberName) or assignedMember)
                and (not workerStatus or workerStatus.mode == 'idle')
                or rotation.state == 'Running' and workerStatus and
                    (assignedMember and workerStatus.mode == 'armed' and workerStatus.epoch == rotation.epoch
                    or not assignedMember and workerStatus.mode == 'idle' and eligible(memberName))),
            trend = manaTrend, trendLabel = trendText(manaTrend)
        }
    end

    local snapshot = {}
    local nextSnapshotAt = 0
    local function refreshSnapshot(currentTime)
        if not open or currentTime < nextSnapshotAt then
            return
        end
        nextSnapshotAt = currentTime + 250
        local rows, unassigned, unavailable = {}, {}, {}
        local reporting, armed, readyCount = 0, 0, 0
        local waiting, blocked = {}, {}
        local canStart = #rotation.list > 0 and validName(rotation.tank) and rotation.state == 'Stopped' and not moving
        for _, memberName in ipairs(rotation.list) do
            local row = makeRow(memberName, true)
            rows[#rows + 1] = row
            local workerStatus = freshStatus(memberName)
            if workerStatus then
                reporting = reporting + 1
                if rotation.state == 'Starting' and workerStatus.mode == 'armed'
                    and workerStatus.epoch == rotation.epoch then
                    armed = armed + 1
                end
            end
            if rotation.state == 'Stopped' then
                local problem = startReadiness(memberName, workerStatus)
                if problem then
                    local problemLabel = not debugMode and problem == 'armed' and 'active' or problem
                    blocked[#blocked + 1] = memberName .. ' (' .. problemLabel .. ')'
                else
                    readyCount = readyCount + 1
                end
            elseif rotation.state == 'Starting' and (not workerStatus or workerStatus.mode ~= 'armed'
                or workerStatus.epoch ~= rotation.epoch) then
                waiting[#waiting + 1] = memberName
            end
            if rotation.state == 'Running' and (not workerStatus or workerStatus.mode ~= 'armed'
                or workerStatus.epoch ~= rotation.epoch) then
                unavailable[#unavailable + 1] = memberName
            end
        end
        for _, memberName in ipairs(pool) do
            local knownClass = classes[memberName:lower()]
            if not memberOwned(memberName) and (not knownClass or knownClass == 'CLR') then
                unassigned[#unassigned + 1] = makeRow(memberName, false)
            end
        end
        local tankText = 'No target'
        if validName(rotation.tank) then
            local tankSpawn = mq.TLO.Spawn('pc =' .. rotation.tank)
            tankText = (tankSpawn.ID() or 0) > 0 and ('Applied target: ' .. rotation.tank .. ' | HP: ' .. tostring(tankSpawn.PctHPs() or '?') .. '%')
                or ('Applied target: ' .. rotation.tank .. ' | unavailable locally')
        end
        local holder = rotation.holder
        local nextName, countdown = 'None', 'Waiting for cast confirmation'
        if holder then
            local memberIndex = findMember(rotation.list, holder)
            if memberIndex then
                nextName = rotation.list[memberIndex % #rotation.list + 1]
            end
            local workerStatus = freshStatus(holder)
            if workerStatus and workerStatus.epoch == rotation.epoch and workerStatus.tokenSequence == rotation.sequence
                and workerStatus.remaining and workerStatus.remaining >= 0 then
                countdown = ('~%.1fs'):format(math.max(0, workerStatus.remaining - (currentTime - workerStatus.time)) / 1000)
            end
        elseif rotation.retryAt then
            countdown = ('Retry in %.1fs'):format(math.max(0, rotation.retryAt - currentTime) / 1000)
        else
            countdown = 'Idle'
        end
        -- Current means the logical rotation turn, not all overlapping spells.
        -- Next is the next roster position; dispatch can skip an unavailable worker.
        for _, row in ipairs(rows) do
            row.isCurrent = sameName(row.name, holder)
            row.isNext = sameName(row.name, nextName) and holder ~= nil
        end
        local average, worst, worstName, earliestExhaustion, sampleCount
        if rotation.state == 'Running' then
            average, worst, worstName, earliestExhaustion, sampleCount = manaSummary(rotation)
        end
        local cycle = #rotation.list * rotation.delay
        local displayMessage = message:gsub('Use Start ready clerics', 'Use Start Available Clerics')
        if not debugMode then
            displayMessage = displayMessage:gsub('Token timeout:', 'Handoff timed out:')
                :gsub(' No speculative reissue%.', '')
                :gsub('Rotation running%. Remain at your keyboard%.', 'Rotation running.')
        end
        snapshot = {
            message = displayMessage, configurationNotice = configurationNotice, state = rotation.state, name = rotation.name,
            exiting = exitRequested,
            stateLabel = rotation.state == 'Unconfirmed' and 'Stop Unconfirmed' or rotation.state,
            tankText = tankText, fallbackText = rotation.fallback ~= '' and rotation.fallback or 'None', rows = rows, unassigned = unassigned, debugMode = debugMode,
            moving = moving and (moving.name .. ' | ' .. (not debugMode and transferLabels[moving.phase] or moving.phase)),
            editable = rotation.state == 'Stopped' and not moving,
            live = rotation.state == 'Running' and not moving,
            canStart = canStart and readyCount == #rotation.list,
            canStartReady = canStart and readyCount > 0 and readyCount < #rotation.list,
            startBlocked = #blocked > 0 and ('Unavailable: ' .. table.concat(blocked, ', ')),
            readyCount = readyCount,
            delay = rotation.delay, interrupt = rotation.interrupt, hp = rotation.hp,
            workerCount = ('Clerics: %d/%d reporting'):format(reporting, #rotation.list),
            cycleText = #rotation.list == 0 and 'Cycle: N/A' or ('Cycle: %.1fs | Recovery: %.1fs'):format(cycle, cycle - 10),
            shortCycle = #rotation.list > 0 and cycle < 12,
            currentCaster = holder or 'None', nextName = nextName, countdown = countdown,
            startProgress = rotation.state == 'Starting' and ('Starting clerics: %d/%d ready'):format(armed, #rows),
            startWaiting = #waiting > 0 and ('Waiting for: ' .. table.concat(waiting, ', ')),
            warning = rotation.warning,
            health = #unavailable > 0 and 'Unavailable: ' .. table.concat(unavailable, ', '),
            averageTrend = worst and worst < -0.5 and worst or average,
            trendLabel = sampleCount and (trendText(average) .. (' (%d/%d measured)'):format(sampleCount, #rows)
                .. (worst and worst < -0.5 and (' | ' .. worstName .. ': ' .. trendText(worst)) or '')),
            exhaustion = earliestExhaustion and ('Estimated first mana exhaustion: %.1f min (rough)'):format(earliestExhaustion)
        }
    end

    -- Input drafts are UI-only. Apply/send happens on the next manager pulse.
    local targetDraft = rotation.tank
    local fallbackDraft = rotation.fallback
    local nameDraft = rotation.name
    local delayDraft = rotation.delay
    local hpDraft = rotation.hp
    local newClericDraft = ''
    local delayEdited, hpEdited = false, false

    local function drawWorkerButtons(row)
        ImGui.SameLine()
        if row.operation then
            ImGui.Text(row.operation)
        elseif row.canUnload then
            if ImGui.SmallButton('Unload') then
                enqueue('worker', row.name, 'unload')
            end
        elseif row.canLoad then
            if ImGui.SmallButton('Load') then
                enqueue('worker', row.name, 'load')
            end
        end
    end

    local firstDraw = true
    local function draw()
        if not open or not snapshot.rows then
            return
        end
        if firstDraw then
            firstDraw = false
            -- First-use size only; respect any persisted user-resized window.
            if type(ImGui.SetNextWindowSize) == 'function' and ImGuiCond and ImGuiCond.FirstUseEver then
                ImGui.SetNextWindowSize(660, 540, ImGuiCond.FirstUseEver)
            end
        end
        local shouldDraw
        open, shouldDraw = ImGui.Begin('CHRot Lite - Complete Heal Manager', open)
        if not open then
            -- X is the same explicit graceful exit as the footer button.
            -- Keep the window available for progress or unconfirmed shutdown.
            open = true
            if not snapshot.exiting then
                enqueue('exit')
            end
        end
        if shouldDraw then
            local view = snapshot
            ImGui.Text('CHRot Lite v' .. VERSION)
            ImGui.TextWrapped(view.message)
            if view.exiting then
                ImGui.End()
                return
            end
            if view.configurationNotice then
                ImGui.TextWrapped(view.configurationNotice)
            end
            local debugValue, debugChanged = ImGui.Checkbox('Debug Mode', view.debugMode)
            if debugChanged then
                enqueue('debug', debugValue)
            end
            if ImGui.Button('Discover Clerics') then
                enqueue('discover')
            end
            ImGui.SameLine()
            if ImGui.Button('Load All') then
                enqueue('workerAll', 'load')
            end
            ImGui.SameLine()
            if ImGui.Button('Unload All') then
                enqueue('workerAll', 'unload')
            end
            ImGui.Separator()
            ImGui.Text(view.name .. ' | ' .. view.stateLabel)
            if view.startProgress then
                ImGui.Text(view.startProgress)
            end
            if view.startWaiting then
                ImGui.TextWrapped(view.startWaiting)
            end
            if view.state == 'Stopped' then
                if ImGui.Button('Start Rotation') then
                    enqueue('start')
                end
                if view.startBlocked then
                    ImGui.TextWrapped(view.startBlocked)
                end
                if view.canStartReady then
                    if ImGui.Button(('Start Available Clerics (%d/%d)'):format(view.readyCount, #view.rows)) then
                        enqueue('start', true)
                    end
                    ImGui.TextWrapped('Unavailable clerics move to Unassigned.')
                elseif not view.canStart and not view.startBlocked then
                    ImGui.TextWrapped('Set a heal target and assign ready clerics to start.')
                end
            end
            if view.state ~= 'Stopped' and view.state ~= 'Stopping' then
                if ImGui.Button('Stop Rotation') then
                    enqueue('stop')
                end
            end
            if view.state == 'Running' then
                ImGui.Text('Current Caster: ' .. view.currentCaster .. ' | Next Caster: ' .. view.nextName)
                ImGui.Text('Next handoff: ' .. view.countdown)
                if view.trendLabel then
                    drawTrend(view.averageTrend, view.trendLabel)
                end
                if view.exhaustion then
                    ImGui.Text(view.exhaustion)
                end
                if view.health then
                    ImGui.TextWrapped(view.health)
                end
                if view.warning then
                    ImGui.TextWrapped(view.warning)
                end
            end
            if ImGui.CollapsingHeader('Rotation settings') then
                if view.editable or view.live then
                    nameDraft = ImGui.InputText('Name', nameDraft)
                    ImGui.SameLine()
                    if ImGui.SmallButton('Rename') then
                        enqueue('rename', nameDraft)
                    end
                    targetDraft = ImGui.InputText('Heal target', targetDraft)
                    ImGui.SameLine()
                    if ImGui.SmallButton('Apply target') then
                        enqueue('target', targetDraft)
                    end
                    if view.editable then
                        fallbackDraft = ImGui.InputText('Fallbacks', fallbackDraft)
                        ImGui.SameLine()
                        if ImGui.SmallButton('Apply fallbacks') then
                            enqueue('fallback', fallbackDraft)
                        end
                    end
                    local changed
                    delayDraft, changed = ImGui.SliderFloat('Cast spacing', delayDraft, MIN_SPACING,
                        math.max(20, delayDraft), '%.1f s')
                    delayEdited = delayEdited or changed
                    if delayEdited and not ImGui.IsItemActive() then
                        enqueue('delay', delayDraft)
                        delayEdited = false
                    end
                    local interruptValue, interruptChanged = ImGui.Checkbox('Cancel CH at high HP', view.interrupt)
                    if interruptChanged then
                        enqueue('interrupt', interruptValue)
                    end
                    if view.interrupt then
                        hpDraft, changed = ImGui.SliderInt('Cancel HP %', hpDraft, 1, 100)
                        hpEdited = hpEdited or changed
                        if hpEdited and not ImGui.IsItemActive() then
                            enqueue('hp', hpDraft)
                            hpEdited = false
                        end
                    end
                else
                    delayDraft, hpDraft = view.delay, view.hp
                    delayEdited, hpEdited = false, false
                    ImGui.Text('Settings locked during operation.')
                end
                ImGui.Text(view.tankText)
                ImGui.Text('Applied fallbacks: ' .. view.fallbackText)
            end
            ImGui.Text(view.workerCount)
            ImGui.Text(view.cycleText)
            if view.shortCycle then
                ImGui.TextWrapped('Short recovery: increase spacing or add clerics.')
            end
            ImGui.Separator()
            ImGui.Text('Cleric order')
            for memberIndex, row in ipairs(view.rows) do
                ImGui.PushID(row.name)
                local rowLabel = ('%d. %s'):format(memberIndex, row.text)
                if row.isCurrent then
                    local turnLabel = row.isNext and ' [Current / Next]' or ' [Current]'
                    ImGui.TextColored(0.3, 1, 0.4, 1, rowLabel .. turnLabel)
                elseif row.isNext then
                    ImGui.TextColored(0.45, 0.75, 1, 1, rowLabel .. ' [Next]')
                else
                    ImGui.Text(rowLabel)
                end
                if view.editable then
                    if memberIndex > 1 then
                        ImGui.SameLine()
                        if ImGui.SmallButton('Up') then
                            enqueue('reorder', row.name, -1)
                        end
                    end
                    if memberIndex < #view.rows then
                        ImGui.SameLine()
                        if ImGui.SmallButton('Down') then
                            enqueue('reorder', row.name, 1)
                        end
                    end
                end
                if row.canTransfer then
                    ImGui.SameLine()
                    if ImGui.SmallButton('Unassign') then
                        enqueue('transfer', row.name, false)
                    end
                end
                drawWorkerButtons(row)
                if view.state == 'Running' and row.loaded then
                    ImGui.SameLine()
                    drawTrend(row.trend, row.trendLabel)
                end
                ImGui.PopID()
            end
            if view.moving then
                ImGui.TextWrapped('Transfer: ' .. view.moving)
            end
            newClericDraft = ImGui.InputText('Cleric name', newClericDraft)
            ImGui.SameLine()
            if ImGui.Button('Add') then
                enqueue('add', newClericDraft)
                newClericDraft = ''
            end
            if ImGui.CollapsingHeader('Unassigned Clerics') then
                for _, row in ipairs(view.unassigned) do
                    ImGui.PushID('pool_' .. row.name)
                    ImGui.Text(row.text)
                    if row.canTransfer then
                        ImGui.SameLine()
                        if ImGui.SmallButton('Assign') then
                            enqueue('transfer', row.name, true)
                        end
                    end
                    drawWorkerButtons(row)
                    if not row.loaded and not row.operation then
                        ImGui.SameLine()
                        if ImGui.SmallButton('Forget') then
                            enqueue('forget', row.name)
                        end
                    end
                    ImGui.PopID()
                end
                if #view.unassigned == 0 then
                    ImGui.Text('No unassigned clerics')
                end
            end
            ImGui.Separator()
            if ImGui.Button('Exit CHRot') then
                enqueue('exit')
            end
            ImGui.TextWrapped('Exit or X stops the rotation and unloads cleric workers.')
        end
        ImGui.End()
    end

    -- Start shutdown before ticking the rotation, so no new turn is dispatched.
    -- Unload every known worker (including unassigned and pending loads) only
    -- after a confirmed stop. Never hard-stop a remote Lua or unrelated cast.
    local function beginExit()
        open = true
        if exitPhase then
            return
        end
        exitPhase = 'stopping'
        -- Loads already in flight could still launch during shutdown. Wait
        -- for those workers to report and acknowledge exit as well.
        for key, workerOperation in pairs(lifecycle) do
            if workerOperation.action == 'load' then
                knownWorkers[key] = workerOperation.name
            end
        end
        if rotation.state ~= 'Stopped' then
            stop('Closing CHRot: waiting for idle clerics.')
        end
    end

    local function abortExit(reason)
        exitRequested = false
        exitPhase = nil
        exitDeadline = nil
        message = reason
        log(reason)
    end

    local function processExit(currentTime)
        if exitPhase == 'stopping' then
            if rotation.state == 'Unconfirmed' then
                local missing = {}
                for _, memberName in ipairs(rotation.stopMembers or {}) do
                    local workerStatus = freshStatus(memberName)
                    if not workerStatus or workerStatus.mode ~= 'idle'
                        or workerStatus.haltNonce ~= rotation.stopNonce then
                        missing[#missing + 1] = memberName
                    end
                end
                abortExit('Exit unconfirmed: stop not confirmed for ' .. table.concat(missing, ', ') .. '. Reconnect clerics and retry Exit.')
                return
            elseif rotation.state ~= 'Stopped' then
                message = 'Closing CHRot: waiting for idle clerics.'
                return
            end
            exitPhase = 'unloading'
            exitDeadline = currentTime + 45000
        end
        local remaining = {}
        for key, memberName in pairs(knownWorkers) do
            remaining[#remaining + 1] = memberName
            if not lifecycle[key] and currentTime < exitDeadline then
                lifecycle[key] = {action = 'unload', name = memberName, deadline = exitDeadline}
            end
        end
        table.sort(remaining)
        if #remaining == 0 then
            local neverReported = {}
            for _, memberName in pairs(unconfirmedLoads) do
                neverReported[#neverReported + 1] = memberName
            end
            table.sort(neverReported)
            if #neverReported > 0 then
                log('Earlier load attempts never confirmed: ' .. table.concat(neverReported, ', ') .. '. Verify /lua ps on those boxes if available.')
            end
            log('All known cleric workers acknowledged exit. Closing manager.')
            quit = true
        elseif currentTime >= exitDeadline then
            -- No automatic retries after shutdown timeout. The operator can
            -- reconnect/reload the specifically named workers and retry Exit.
            abortExit('Exit unconfirmed: ' .. table.concat(remaining, ', ') .. '. Verify /lua ps on those boxes; reconnect and retry Exit.')
        else
            message = 'Closing CHRot: unloading clerics (' .. table.concat(remaining, ', ') .. ').'
        end
    end

    mq.imgui.init('CHRotLiteManager', draw)
    log('v' .. VERSION .. ' manager ready. /chrot show | stop | exit')
    while not quit do
        local currentTime = mq.gettime()
        if not exitRequested then
            processIntents()
        else
            intents = {}
        end
        if exitRequested then
            beginExit()
        end
        if scanRequested and not exitRequested then
            scanRequested = false
            discover()
        end
        if dirty and currentTime >= saveAt then
            saveAt = currentTime + 5000
            saveConfig()
        end
        tickRotation(currentTime)
        processTransfer(currentTime)
        processLifecycle(currentTime)
        if exitRequested then
            processExit(currentTime)
        end
        refreshSnapshot(currentTime)
        if not quit then
            mq.delay(100)
        end
    end
    if dirty then
        saveConfig()
    end
    mq.imgui.destroy('CHRotLiteManager')
    mq.unbind('/chrot')
    return
end

-- Worker: prepare/confirm/spacing/watcher state machine.
-- The manager owns routing; a worker owns its own casting and late HP check.
local workerClass = me.Class.ShortName()
if workerClass ~= 'CLR' then
    log('This version only casts Complete Heal on clerics. No worker started.')
    return
end

local function now()
    return mq.gettime()
end

local function findPlayer(playerName)
    return mq.TLO.Spawn('pc =' .. playerName)
end

local function validSpawn(playerSpawn)
    return (playerSpawn.ID() or 0) > 0 and not playerSpawn.Dead() and not playerSpawn.Linkdead()
end

local function castTimeLeft()
    return me.CastTimeLeft() or 0
end

local function isCompleteHeal()
    return mq.TLO.Cast.Effect.Name() == 'Complete Heal'
        and me.Casting.Name() == 'Complete Heal'
end

local function castingBusy()
    if castTimeLeft() > 0 or (me.Casting.ID() or 0) > 0 then
        return true
    end
    local castStatus = mq.TLO.Cast.Status() or ''
    return castStatus ~= '' and castStatus ~= 'I' and castStatus ~= 'NULL'
end

local function inGame()
    return mq.TLO.MacroQuest.GameState() == 'INGAME' and not me.Zoning()
end

local running = false
local epoch
local seenSequence = 0
local pendingToken
local castWatch
local interrupt = false
local threshold = 90
local spacing = 4.5
local tankNames = {}
local workerRotationId = 'none'
local quit = false
local retiredEpochs = {}
local verbose = false
local configuredAck
local configuredZone
local leaseDeadline = 0
local lastHaltNonce = '-'
local lastFailure
local lastStatusAt = -5000
local lastMode, lastCastLabel, lastEpoch, lastTokenSequence, lastPhase, lastReportedHalt

local function stopWorker()
    if epoch then
        retiredEpochs[epoch] = true
    end
    if configuredAck then
        retiredEpochs[configuredAck] = true
    end
    running = false
    pendingToken = nil
    castWatch = nil
    epoch = nil
    configuredAck = nil
    leaseDeadline = 0
    lastFailure = nil
    -- Stop only our scheduling. A previously requested cast may finish.
end

local function leaseValid()
    return running and now() < leaseDeadline and inGame()
        and (mq.TLO.Zone.ID() or 0) == configuredZone
end

local function selectTank()
    for _, tankName in ipairs(tankNames) do
        local tankSpawn = findPlayer(tankName)
        if validSpawn(tankSpawn) then
            return tankSpawn
        end
    end
end

local function acceptToken(tokenEpoch, sequence, skips)
    if not leaseValid() or tokenEpoch ~= epoch or not isFiniteNumber(sequence, 1, 1000000000)
        or sequence % 1 ~= 0 or sequence <= seenSequence or pendingToken
        or not isFiniteNumber(skips, 0, 100000) then
        return
    end
    seenSequence = sequence
    pendingToken = {sequence = sequence, skips = skips, phase = 'prepare', deadline = now() + 1500, attempts = 0}
end

-- Return the token to
-- the manager, carrying the sequence and accumulated failure count.
local function handoff(reason, failed)
    local activeToken = pendingToken
    pendingToken = nil
    if not leaseValid() or not activeToken then
        return
    end
    local skips = failed and activeToken.skips + 1 or 0
    lastFailure = failed and reason or nil
    if failed and verbose then
        log('Skipped: ' .. reason)
    end
    send(managerName, ('yield %s %s %d %d'):format(characterName, epoch, activeToken.sequence, skips))
end

local function armWorker(tokenEpoch, baseline)
    if running or not configuredAck or not inGame() or castingBusy()
        or (mq.TLO.Zone.ID() or 0) ~= configuredZone or configuredZone == 0 then
        return false
    end
    epoch = tokenEpoch
    configuredAck = nil
    seenSequence = baseline
    running = true
    leaseDeadline = now() + LEASE_MS
    lastFailure = nil
    log('Armed ' .. tokenEpoch)
    return true
end

local function setting(settingName, settingValue)
    if settingName == 'delay' then
        local numericValue = tonumber(settingValue)
        if isFiniteNumber(numericValue, MIN_SPACING, MAX_SPACING) then
            spacing = math.floor(numericValue * 10 + 0.5) / 10
        end
    elseif settingName == 'stophp' then
        local numericValue = tonumber(settingValue)
        if isFiniteNumber(numericValue, 1, 100) then
            threshold = math.floor(numericValue)
        end
    elseif settingName == 'interrupt' and (settingValue == '0' or settingValue == '1') then
        interrupt = settingValue == '1'
    elseif settingName == 'targets' and type(settingValue) == 'string' then
        local updatedTargets = splitWords(settingValue:gsub(',', ' '))
        if validTargetList(updatedTargets) then
            tankNames = updatedTargets
        end
    end
end

local function statusFields()
    local busy = castingBusy()
    local mode = running and 'armed' or busy and 'busy' or 'idle'
    local castLabel
    if castTimeLeft() > 0 and isCompleteHeal() then
        castLabel = 'CH'
    elseif busy then
        castLabel = 'Busy'
    elseif pendingToken then
        castLabel = 'Preparing'
    elseif lastFailure then
        castLabel = lastFailure:gsub(' ', '-')
    else
        castLabel = 'Ready'
    end
    return mode, castLabel, pendingToken and pendingToken.phase or '-', pendingToken and pendingToken.sequence or 0
end

local function report()
    local mode, castLabel, phase, tokenSequence = statusFields()
    local remaining = phase == 'spacing' and math.max(0, math.ceil(spacing * 1000 - (now() - pendingToken.started))) or -1
    send(managerName, ('status %s %s %d %s %s %s %s %s %d %d'):format(
        characterName, mode, math.floor(me.PctMana() or 0), workerRotationId, castLabel,
        workerClass, epoch or '-', lastHaltNonce, remaining, tokenSequence))
    lastStatusAt = now()
    lastMode, lastCastLabel, lastPhase, lastTokenSequence = mode, castLabel, phase, tokenSequence
    lastEpoch, lastReportedHalt = epoch, lastHaltNonce
end

local function command(namespace, addressedManager, commandWord, firstArgument, secondArgument,
    thirdArgument, fourthArgument, fifthArgument, sixthArgument, seventhArgument)
    -- Local emergency controls are available on each worker.
    if quit then
        return
    end
    if namespace == 'stop' then
        stopWorker()
        log('Stopped locally. Any already requested heal may finish.')
        report()
        return
    elseif namespace == 'exit' then
        if running or castingBusy() then
            log('Stop and wait for idle first.')
        else
            quit = true
        end
        return
    elseif namespace == 'info' then
        log(('Manager %s | %s | %.1fs | interrupt %s @ %d%% | %s'):format(
            managerName, table.concat(tankNames, ' '), spacing, tostring(interrupt), threshold,
            running and 'armed' or 'stopped'))
        return
    end
    if namespace ~= 'lite110' or not sameName(addressedManager, managerName) then
        return
    end
    if commandWord == 'debug' then
        verbose = firstArgument == '1'
    elseif commandWord == 'configure' or commandWord == 'prepare' then
        if commandWord == 'prepare' and running and firstArgument == epoch and leaseValid() then
            -- Duplicate startup requests re-report without resetting sequence or lease.
            report()
            return
        end
        if running or castingBusy() or not inGame() or type(firstArgument) ~= 'string'
            or retiredEpochs[firstArgument] or secondArgument ~= 'r1'
            or type(thirdArgument) ~= 'string' or type(fourthArgument) ~= 'string' then
            return
        end
        local members = splitWords(fourthArgument:gsub(',', ' '))
        local newTankNames = splitWords(thirdArgument:gsub(',', ' '))
        local newSpacing, newThreshold = tonumber(fifthArgument), tonumber(seventhArgument)
        if not findMember(members, characterName) or not validTargetList(newTankNames)
            or not isFiniteNumber(newSpacing, MIN_SPACING, MAX_SPACING)
            or not isFiniteNumber(newThreshold, 1, 100)
            or (sixthArgument ~= '0' and sixthArgument ~= '1') then
            return
        end
        configuredZone = mq.TLO.Zone.ID() or 0
        if configuredZone == 0 then
            return
        end
        tankNames = newTankNames
        workerRotationId = secondArgument
        spacing = newSpacing
        interrupt = sixthArgument == '1'
        threshold = newThreshold
        configuredAck = firstArgument
        if commandWord == 'prepare' then
            if armWorker(firstArgument, 0) then
                report()
            end
        else
            -- Existing hot-swap join protocol remains unchanged.
            send(managerName, 'ack ' .. characterName .. ' ' .. firstArgument)
        end
    elseif commandWord == 'arm' and firstArgument == configuredAck and firstArgument and not retiredEpochs[firstArgument] then
        if armWorker(firstArgument, 0) then
            report()
        end
    elseif commandWord == 'armjoin' and type(firstArgument) == 'string'
        and secondArgument == configuredAck and configuredAck then
        local baseline = tonumber(thirdArgument)
        if isFiniteNumber(baseline, 0, 1000000000) and baseline % 1 == 0
            and armWorker(firstArgument, baseline) then
            -- Only a newly acknowledged join can rearm a removed worker in the same epoch.
            retiredEpochs[firstArgument] = nil
            report()
        end
    elseif commandWord == 'lease' and firstArgument == epoch and leaseValid() then
        leaseDeadline = now() + LEASE_MS
    elseif commandWord == 'token' then
        acceptToken(firstArgument, tonumber(secondArgument), tonumber(thirdArgument))
    elseif commandWord == 'halt' and (firstArgument == 'all' or firstArgument == epoch) then
        stopWorker()
        -- A delayed prepare for the stopped epoch must not arm a worker
        -- that never saw the original startup message.
        if type(thirdArgument) == 'string' and thirdArgument ~= '-' then
            retiredEpochs[thirdArgument] = true
        end
        lastHaltNonce = secondArgument or '-'
        report()
    elseif commandWord == 'set' and firstArgument == epoch and leaseValid() then
        setting(secondArgument, thirdArgument)
        report()
    elseif commandWord == 'exit' and not running and not castingBusy() then
        quit = true
    end
end
mq.bind('/chrot', command)

-- Validation is done only for the token owner, immediately before any cast.
-- Never issue /target or /casting for an absent or out-of-range target.
local function validateCast()
    if me.Dead() or me.Moving() or me.Feared() or me.Stunned() then
        return nil, 'Dead-moving-feared-stunned'
    end
    if castingBusy() then
        return nil, 'Still-casting'
    end
    local gem = me.Gem('Complete Heal')() or 0
    if gem <= 0 then
        return nil, 'CH-not-memorized'
    end
    if not mq.TLO.Cast.Ready('Complete Heal')() then
        return nil, 'Spell-not-ready'
    end
    local tankSpawn = selectTank()
    local spell = mq.TLO.Spell('Complete Heal')
    if not tankSpawn then
        return nil, 'No-tank'
    elseif (tankSpawn.Distance() or math.huge) > (spell.Range() or 0) then
        return nil, 'Out-of-range'
    elseif (me.CurrentMana() or 0) < (spell.Mana() or math.huge) then
        return nil, 'Out-of-mana'
    end
    local targetId = tankSpawn.ID() or 0
    if targetId <= 0 then
        return nil, 'No-tank'
    end
    return {target = targetId, gem = gem}
end

local lastCastRequestAt = -2000
local function attempt(activeToken, castParameters)
    activeToken.attempts = activeToken.attempts + 1
    activeToken.target = castParameters.target
    activeToken.phase = 'confirm'
    activeToken.deadline = now() + 2000
    lastCastRequestAt = now()
    -- MQ2Cast documents -targetid and gem-specific spell casts. It handles
    -- targeting/standing; do not send redundant target or memorize commands.
    mq.cmdf('/casting "Complete Heal|gem%d" -targetid|%d', castParameters.gem, castParameters.target)
end

-- Carry a watch after giving away the token, allowing a
-- final-second HP check while another cleric is casting. Keep exactly one
-- check; discard the watch if the cast ends, changes or the worker stops.
local function pulse()
    local currentTime = now()
    if running and not leaseValid() then
        stopWorker()
        log('Manager connection or zone lease lost. Worker stopped.')
    end
    if not running then
        return
    end
    local remainingCastTime = castTimeLeft()
    if castWatch then
        if remainingCastTime <= 0 or not isCompleteHeal()
            or remainingCastTime > castWatch.previousRemaining + 250 then
            castWatch = nil
        else
            castWatch.previousRemaining = remainingCastTime
            if not castWatch.checked and remainingCastTime <= 1000 then
                castWatch.checked = true
                if interrupt then
                    local tankSpawn = mq.TLO.Spawn('pc id ' .. castWatch.target)
                    local tankHP = validSpawn(tankSpawn) and tankSpawn.PctHPs() or nil
                    if tankHP and tankHP >= threshold then
                        if verbose then
                            log('Late CH canceled at ' .. tankHP .. '%')
                        end
                        mq.cmd('/stopcast')
                    end
                end
            end
        end
    end

    local activeToken = pendingToken
    if not activeToken then
        return
    end
    if activeToken.phase == 'prepare' then
        local castParameters, failure = validateCast()
        if castParameters and currentTime - lastCastRequestAt >= 2000 then
            attempt(activeToken, castParameters)
        elseif not castParameters and (failure ~= 'Still-casting' and failure ~= 'Spell-not-ready'
            or currentTime >= activeToken.deadline) then
            handoff(failure, true)
        end
    elseif activeToken.phase == 'confirm' then
        if remainingCastTime > 0 and isCompleteHeal() then
            castWatch = {target = activeToken.target, checked = false, previousRemaining = remainingCastTime}
            activeToken.phase = 'spacing'
            activeToken.started = currentTime
            if verbose then
                log('CH started on target ID ' .. activeToken.target)
            end
        elseif currentTime >= activeToken.deadline and not castingBusy() then
            -- Two tries, >=2s apart. Revalidate target, mana, readiness and range
            -- before retrying. Never cancel another script's/manual cast.
            if activeToken.attempts < 2 then
                activeToken.phase = 'prepare'
                activeToken.deadline = currentTime + 1500
            else
                handoff('Cast-did-not-start', true)
            end
        end
        -- If MQ2Cast is still busy and never confirms, manager times out and
        -- stops instead of issuing a competing token.
    elseif activeToken.phase == 'spacing' then
        if remainingCastTime <= 0 and currentTime - activeToken.started < 9000 then
            activeToken.earlyEnd = true
        end
        -- Preserve manually chosen start spacing, including when CH ends early.
        if currentTime - activeToken.started >= spacing * 1000 then
            handoff(activeToken.earlyEnd and 'Cast-ended-early' or 'CH-rotation', activeToken.earlyEnd == true)
        end
    end
end

-- Preserve meditation between casts, but only while actively armed and leased.
-- No automatic sit/stand while stopped, unassigned or after lease expiry.
local lastSitAt = 0
local function meditate()
    if not running or pendingToken or now() - lastSitAt < 1000 then
        return
    end
    lastSitAt = now()
    if not leaseValid() or me.Dead() or me.Moving() or me.Feared() or me.Stunned() or castingBusy() then
        return
    end
    local mana = me.PctMana() or 100
    if mana < 99 and not me.Sitting() then
        mq.cmd('/sit')
    elseif mana > 99 and me.Sitting() then
        mq.cmd('/stand')
    end
end

log('v' .. VERSION .. ' worker ready for ' .. managerName .. '. No casting until assigned and started.')
while not quit do
    pulse()
    meditate()
    local mode, castLabel, phase, tokenSequence = statusFields()
    if mode ~= lastMode or castLabel ~= lastCastLabel or epoch ~= lastEpoch
        or tokenSequence ~= lastTokenSequence or phase ~= lastPhase
        or lastHaltNonce ~= lastReportedHalt or now() - lastStatusAt >= 5000 then
        report()
    end
    -- Shorter polling cadence for casting and final-second monitoring;
    -- inactive workers sleep longer. No recurring discovery or remote queries.
    mq.delay((pendingToken or castWatch) and 50 or (running and 100 or 250))
end
mq.unbind('/chrot')
-- Acknowledge only after removing the worker command binding.
send(managerName, 'bye ' .. characterName)

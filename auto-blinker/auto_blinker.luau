-- Auto Blinker: signals the turns on your GPS route for you.
-- Version 1.0.1. Made for GTA VI 1.0.2.1, tested with VISE 1.2.0 on PengVIn.
--
-- Reads the route line the game itself draws, finds the next real turn on it, and switches the
-- car's own left or right indicator on until you are through it. No route, no signal.

------------------------------------------------------------------ settings
-- Signal this many seconds before the turn, but never closer or further than these metres.
local LEAD_SECONDS = 4.0
local MIN_LEAD = 35.0
local MAX_LEAD = 120.0
-- How sharply the route must bend to be a turn, in degrees.
local TURN_DEGREES = 35.0
-- true = only signal where the game's road data marks a junction. That skips sharp bends in the
-- road, but the data misses many real turns too.
local JUNCTIONS_ONLY = false
-- Further than this from the route line (metres) counts as being off the route.
local OFF_ROUTE = 30.0
-- Log every signal, whether the light came on, and every bend that was skipped.
local LOG_TURNS = false

------------------------------------------------------------------ game data (1.0.2.1 only)
-- Pointer to the GPS object; its route slots start at the pointer at +0x30.
local GPS_RVA = 0x7BC7E88
local GPS_SLOTS = 0x30
local SLOT_COUNT = 4 -- 0 is the map waypoint, the others are missions and blips
local SLOT_SIZE = 0x2FB90
local ROUTE_POINTS = 0xA0 -- 16 bytes each: x, y, z, unused
local POINT_SIZE = 16
local MAX_POINTS = 5900
local READ_POINTS = 256 -- the most one memory read can return

local LEFT = 0xE91D4563
local RIGHT = 0xF9C8D7FC
local HAZARDS = 0x45497C0D
local NODE_IS_JUNCTION = 128
local DRIVER = -1

local UPDATE_SECONDS = 0.15
-- The route's direction is compared over this many metres before and after each spot.
local CHORD = 18.0
local MIN_CHORD = 6.0
local STEP = 3.0
-- A turn is reached inside the first distance and finished outside the second.
local REACHED = 15.0
local FINISHED = 18.0

local call = vise.native.call

type Path = { x: { number }, y: { number }, z: { number }, s: { number }, car: number, off: number }
type Turn = { x: number, y: number, left: boolean, degrees: number, away: number }

------------------------------------------------------------------ state
local image_base: number? = nil
local wait = 0.0
local last_index: { [number]: number } = {} -- where the car was on each slot's route
local turn: Turn? = nil -- the turn being signalled
local reached = false
local lit_vehicle: string? = nil -- the vehicle whose indicator this script switched on
local lit_left = false
local lit_seconds = 0.0
local lit_checked = false
local junctions: { [string]: boolean } = {} -- answers already looked up, by position
local junction_count = 0
local skipped_x, skipped_y = math.huge, math.huge

local function log(text: string)
    vise.log("auto_blinker: " .. text)
end

------------------------------------------------------------------ reading the route
local function read_pointer(address: number): number?
    local bytes = vise.memory.read(address, 8)
    if bytes == nil then
        return nil
    end
    local value = buffer.readu32(bytes, 4) * 4294967296 + buffer.readu32(bytes, 0)
    return if value ~= 0 then value else nil
end

local function route_slots(): number?
    if image_base == nil then
        local base = tonumber(call("VISE::_GAME_IMAGE_BASE", "->u64"))
        if base == nil or base == 0 then
            return nil
        end
        image_base = base
    end
    local gps = read_pointer((image_base :: number) + GPS_RVA)
    return if gps ~= nil then read_pointer(gps + GPS_SLOTS) else nil
end

-- Reads points first..last (0-based) into flat x, y, z lists.
local function read_points(base: number, first: number, last: number): ({ number }?, { number }, { number })
    local xs: { number }, ys: { number }, zs: { number } = {}, {}, {}
    local index = first
    while index <= last do
        local count = math.min(READ_POINTS, last - index + 1)
        local bytes = vise.memory.read(base + index * POINT_SIZE, count * POINT_SIZE)
        if bytes == nil then
            return nil, ys, zs
        end
        for i = 0, count - 1 do
            local x = buffer.readf32(bytes, i * POINT_SIZE)
            local y = buffer.readf32(bytes, i * POINT_SIZE + 4)
            local z = buffer.readf32(bytes, i * POINT_SIZE + 8)
            -- NaN, or far outside the map: this is not a route.
            if not (math.abs(x) < 50000 and math.abs(y) < 50000 and math.abs(z) < 50000) then
                return nil, ys, zs
            end
            table.insert(xs, x)
            table.insert(ys, y)
            table.insert(zs, z)
        end
        index += count
    end
    return xs, ys, zs
end

-- The nearest spot on the line: which segment, how far along it (0..1), and how far away.
local function nearest(xs: { number }, ys: { number }, zs: { number }, x: number, y: number, z: number): (number, number, number)
    local best, best_part, best_distance = 1, 0.0, math.huge
    for i = 1, #xs - 1 do
        local ax, ay, az = xs[i], ys[i], zs[i]
        local dx, dy, dz = xs[i + 1] - ax, ys[i + 1] - ay, zs[i + 1] - az
        local length = dx * dx + dy * dy + dz * dz
        local part = 0.0
        if length > 0 then
            part = math.clamp(((x - ax) * dx + (y - ay) * dy + (z - az) * dz) / length, 0, 1)
        end
        local ox, oy, oz = ax + dx * part - x, ay + dy * part - y, az + dz * part - z
        local distance = ox * ox + oy * oy + oz * oz
        if distance < best_distance then
            best, best_part, best_distance = i, part, distance
        end
    end
    return best, best_part, math.sqrt(best_distance)
end

-- The part of one slot's route around the car, or nil if there is none near it.
local function path_in_slot(slots: number, slot: number, x: number, y: number, z: number): Path?
    local count: number = call("PATH::_GET_POINTS_COUNT_OF_ROUTE_IN_GPS_SLOT", "i32->i32", slot)
    if count < 2 or count > MAX_POINTS then
        last_index[slot] = nil
        return nil
    end
    local base = slots + slot * SLOT_SIZE + ROUTE_POINTS

    -- Look near the last known place first, and through the whole route only when that fails.
    local found: number? = nil
    local part, off = 0.0, math.huge
    local known = last_index[slot]
    if known ~= nil and known < count then
        local first = math.max(0, known - 40)
        local xs, ys, zs = read_points(base, first, math.min(count - 1, first + READ_POINTS - 1))
        if xs ~= nil and #xs >= 2 then
            local i, p, d = nearest(xs, ys, zs, x, y, z)
            if d <= OFF_ROUTE then
                found, part, off = first + i - 1, p, d
            end
        end
    end
    if found == nil then
        local xs, ys, zs = read_points(base, 0, count - 1)
        if xs == nil then
            return nil
        end
        local i, p, d = nearest(xs, ys, zs, x, y, z)
        if d > OFF_ROUTE then
            last_index[slot] = nil
            return nil
        end
        found, part, off = i - 1, p, d
    end
    local index = found :: number
    last_index[slot] = index

    -- Points can be close together, so read enough of them on both sides of the car.
    local first = math.max(0, index - 60)
    local xs, ys, zs = read_points(base, first, math.min(count - 1, first + 2 * READ_POINTS - 1))
    if xs == nil then
        return nil
    end
    local path: Path = { x = {}, y = {}, z = {}, s = {}, car = 0.0, off = off }
    local s = 0.0
    for i = 1, #xs do
        local length = 0.0
        if i > 1 then
            length = math.sqrt((xs[i] - xs[i - 1]) ^ 2 + (ys[i] - ys[i - 1]) ^ 2)
        end
        if first + i - 1 == index + 1 then
            path.car = s + length * part
        end
        s += length
        -- Repeated points would break the interpolation below.
        if i == 1 or length > 0.01 then
            table.insert(path.x, xs[i])
            table.insert(path.y, ys[i])
            table.insert(path.z, zs[i])
            table.insert(path.s, s)
        end
        if first + i - 1 > index and s > path.car + MAX_LEAD + 60 then
            break
        end
    end
    return if #path.x >= 2 then path else nil
end

local function current_path(x: number, y: number, z: number): Path?
    local slots = route_slots()
    if slots == nil then
        return nil
    end
    local best: Path? = nil
    for slot = 0, SLOT_COUNT - 1 do
        local path = path_in_slot(slots, slot, x, y, z)
        -- Two routes along the same road: the map waypoint's wins.
        if path ~= nil and (best == nil or path.off < best.off - 5) then
            best = path
        end
    end
    return best
end

------------------------------------------------------------------ finding the turn
local function point_at(path: Path, s: number): (number, number, number)
    local list = path.s
    local low, high = 1, #list
    if s <= list[1] then
        return path.x[1], path.y[1], path.z[1]
    elseif s >= list[high] then
        return path.x[high], path.y[high], path.z[high]
    end
    while high - low > 1 do
        local middle = (low + high) // 2
        if list[middle] <= s then
            low = middle
        else
            high = middle
        end
    end
    local part = (s - list[low]) / (list[high] - list[low])
    return path.x[low] + (path.x[high] - path.x[low]) * part,
        path.y[low] + (path.y[high] - path.y[low]) * part,
        path.z[low] + (path.z[high] - path.z[low]) * part
end

-- How much the route changes direction around s, in degrees. Positive is left.
local function bend_at(path: Path, s: number): number
    local before = math.min(CHORD, s - path.s[1])
    local after = math.min(CHORD, path.s[#path.s] - s)
    if before < MIN_CHORD or after < MIN_CHORD then
        return 0
    end
    local ax, ay = point_at(path, s - before)
    local bx, by = point_at(path, s)
    local cx, cy = point_at(path, s + after)
    local ux, uy, vx, vy = bx - ax, by - ay, cx - bx, cy - by
    return math.deg(math.atan2(ux * vy - uy * vx, ux * vx + uy * vy))
end

-- nil when the game has no road data there.
local function junction_at(x: number, y: number, z: number): boolean?
    local key = string.format("%d,%d,%d", x // 4, y // 4, z // 8)
    if junctions[key] ~= nil then
        return junctions[key]
    end
    local density, flags = buffer.create(4), buffer.create(4)
    if not call("PATH::GET_VEHICLE_NODE_PROPERTIES", "v3,buf,buf->b", x, y, z, density, flags) then
        return nil
    end
    if junction_count >= 500 then
        junctions, junction_count = {}, 0
    end
    local answer = bit32.btest(buffer.readu32(flags, 0), NODE_IS_JUNCTION)
    junctions[key] = answer
    junction_count += 1
    return answer
end

local function roads_meet(path: Path, s: number): boolean
    local known = false
    for _, offset in { 0, -8, 8, -16, 16 } do
        local x, y, z = point_at(path, s + offset)
        local answer = junction_at(x, y, z)
        if answer then
            return true
        end
        known = known or answer ~= nil
    end
    -- Without road data, trust the shape of the route.
    return not known
end

local function next_turn(path: Path, lead: number): Turn?
    local s = path.car
    local last = math.min(path.car + lead, path.s[#path.s])
    while s <= last do
        local bend = bend_at(path, s)
        if math.abs(bend) >= TURN_DEGREES then
            -- Follow this bend to its sharpest spot.
            local left = bend > 0
            local peak, peak_s = math.abs(bend), s
            while true do
                s += STEP
                local more = bend_at(path, s)
                if math.abs(more) < TURN_DEGREES or (more > 0) ~= left then
                    break
                end
                if math.abs(more) > peak then
                    peak, peak_s = math.abs(more), s
                end
            end
            local x, y = point_at(path, peak_s)
            if not JUNCTIONS_ONLY or roads_meet(path, peak_s) then
                return { x = x, y = y, left = left, degrees = peak, away = peak_s - path.car }
            end
            if LOG_TURNS and math.abs(x - skipped_x) + math.abs(y - skipped_y) > 20 then
                skipped_x, skipped_y = x, y
                log(string.format("skipped a %.0f degree bend at %.0f, %.0f: no junction there", peak, x, y))
            end
        else
            s += STEP
        end
    end
    return nil
end

------------------------------------------------------------------ the indicators
-- The game sets both indicators itself while you drive, which undoes a plain
-- SET_VEHICLE_INDICATOR_LIGHTS. These hold a light against that, and give it back.
local function hold_light(vehicle: string, light: number, on: boolean)
    call("VEHICLE::_SET_LIGHTS_STATE", "h,u32,b,i32,i32->", vehicle, light, on, 0, 0)
end

local function release_light(vehicle: string, light: number)
    call("VEHICLE::_SET_LIGHTS_TO_CONTROL_INPUT_STATE", "h,u32,b,i32,i32->", vehicle, light, false, 0, 0)
end

local function light_is_on(vehicle: string, light: number): boolean
    return call("VEHICLE::_GET_LIGHTS_STATE", "h,u32->b", vehicle, light)
end

local function lights_off()
    if lit_vehicle ~= nil then
        if call("ENTITY::DOES_ENTITY_EXIST", "h->b", lit_vehicle) then
            local light = if lit_left then LEFT else RIGHT
            hold_light(lit_vehicle, light, false)
            release_light(lit_vehicle, light)
        end
        lit_vehicle = nil
    end
end

local function stop()
    lights_off()
    turn = nil
    reached = false
end

local function driven_vehicle(): string?
    local ped = call("PLAYER::PLAYER_PED_ID", "->h")
    if not vise.native.handle_valid(ped) then
        return nil
    end
    local vehicle = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", ped, false)
    if not vise.native.handle_valid(vehicle) then
        return nil
    end
    local driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", vehicle, DRIVER)
    if driver == ped or (vise.native.handle_valid(driver) and call("PED::IS_PED_A_PLAYER", "h->b", driver)) then
        return vehicle
    end
    return nil
end

local function update(vehicle: string)
    local x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", vehicle, true)

    local current = turn
    if current ~= nil then
        local distance = math.sqrt((current.x - x) ^ 2 + (current.y - y) ^ 2)
        if distance < REACHED then
            reached = true
        elseif reached and distance > FINISHED then
            stop()
        end
        -- Mid-turn the car is between two roads, so hold the signal until it is through.
        if turn ~= nil and reached then
            return
        end
    end

    local path = current_path(x, y, z)
    if path == nil then
        stop()
        return
    end
    local speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", vehicle)
    -- Once signalling, slowing down for the turn must not cancel it.
    local lead = if turn ~= nil then MAX_LEAD + 10 else math.clamp(speed * LEAD_SECONDS, MIN_LEAD, MAX_LEAD)
    local found = next_turn(path, lead)
    if found == nil then
        stop()
        return
    end
    local before = turn
    if LOG_TURNS and (before == nil or before.left ~= found.left) then
        log(string.format("signalling %s: %.0f degree turn in %.0f m at %.0f, %.0f",
            if found.left then "LEFT" else "RIGHT", found.degrees, found.away, found.x, found.y))
    end
    turn = found
end

vise.on_tick(function(dt: number)
    if not vise.native.available() then
        return
    end
    local vehicle = driven_vehicle()
    if vehicle == nil then
        stop()
        return
    end
    if lit_vehicle ~= nil and lit_vehicle ~= vehicle then
        stop()
    end

    wait -= dt
    if wait <= 0 then
        wait = UPDATE_SECONDS
        update(vehicle)
    end

    local current = turn
    if current == nil then
        return
    end
    -- Hazard lights stay as they are.
    if light_is_on(vehicle, HAZARDS) then
        lights_off()
        return
    end
    if lit_vehicle ~= nil and lit_left ~= current.left then
        lights_off()
    end
    local light = if current.left then LEFT else RIGHT
    if lit_vehicle == nil then
        lit_vehicle = vehicle
        lit_left = current.left
        lit_seconds = 0.0
        lit_checked = false
    elseif LOG_TURNS and not lit_checked then
        -- Checked before the light is set again, so this shows whether the hold works.
        lit_seconds += dt
        if lit_seconds >= 0.5 then
            lit_checked = true
            log(if light_is_on(vehicle, light) then "the light is on" else "THE LIGHT DID NOT STAY ON")
        end
    end
    -- Repeating this does not restart the blinking: the game ignores it when already on.
    hold_light(vehicle, light, true)
end)

vise.on_unload(function(reason)
    -- Natives cannot be called at shutdown.
    if reason ~= "shutdown" then
        lights_off()
    end
end)

log("ready")

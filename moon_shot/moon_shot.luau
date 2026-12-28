-- Moon Shot: hit the moon through a sniper scope and it grows.
-- Version 1.0.0. Made for GTA VI 1.0.2.1, tested with VISE 0.9.10 on PengVIn.
--
-- The moon's size is the game's own timecycle variable "sky_moon_disc_size", so this resizes
-- the real moon. Its direction is read from the value the game computes each frame.

------------------------------------------------------------------ settings
-- Moon size after each hit, as a multiple of normal. One more hit after the last goes back to 1.
local SIZES = { 1.75, 3.0, 5.0, 8.0 }
-- How close to the moon's centre a shot must be, in degrees, at normal size. Grows with the moon.
local HIT_DEGREES = 3.0
local MAX_HIT_DEGREES = 20.0
-- Seconds the moon takes to change size.
local GROW_SECONDS = 0.7
-- A camera field of view below this (degrees) also counts as looking down a scope.
local SCOPE_FOV = 25.0
-- Log every sniper shot and why it did or did not count.
local LOG_SHOTS = false

------------------------------------------------------------------ game data
local MOON_SIZE = vise.joaat("sky_moon_disc_size")
-- Unit vector pointing at the moon: three floats, 1.0.2.1 only.
local MOON_DIRECTION_RVA = 0xAB4A360

local call = vise.native.call

------------------------------------------------------------------ state
local level = 0 -- index into SIZES; 0 = normal
local scale = 1.0 -- shown now
local from_scale = 1.0
local target_scale = 1.0
local progress = 1.0
local base_size: number? = nil -- the game's own size, while an override is on
local moon_address: number? = nil
local was_shooting = false
local last_aim: { number }? = nil

local function log(text: string)
    vise.log("moon_shot: " .. text)
end

local function moon_direction(): (number?, number?, number?)
    if moon_address == nil then
        local base = tonumber(call("VISE::_GAME_IMAGE_BASE", "->u64"))
        if base == nil or base == 0 then
            return nil
        end
        moon_address = base + MOON_DIRECTION_RVA
    end
    local bytes = vise.memory.read(moon_address :: number, 12)
    if bytes == nil then
        return nil
    end
    local x, y, z = buffer.readf32(bytes, 0), buffer.readf32(bytes, 4), buffer.readf32(bytes, 8)
    local length = math.sqrt(x * x + y * y + z * z)
    -- Anything but a unit vector (NaN included) means this is not the moon's direction.
    if not (length > 0.9 and length < 1.1) then
        return nil
    end
    return x / length, y / length, z / length
end

local function aim_direction(): { number }
    -- Radians; order 2 (ZYX).
    local pitch, _, yaw = call("CAMERA::GET_FINAL_RENDERED_CAM_ROT", "i32->v3", 2)
    local flat = math.cos(pitch)
    return { -math.sin(yaw) * flat, math.cos(yaw) * flat, math.sin(pitch) }
end

local function degrees_between(aim: { number }, x: number, y: number, z: number): number
    return math.deg(math.acos(math.clamp(aim[1] * x + aim[2] * y + aim[3] * z, -1, 1)))
end

local function holding_sniper(ped: string): boolean
    local weapon = buffer.create(4)
    if not call("WEAPON::GET_CURRENT_PED_WEAPON", "h,buf,i32,b->b", ped, weapon, 0, false) then
        return false
    end
    return call("WEAPON::_IS_WEAPON_SNIPER", "u32->b", buffer.readu32(weapon, 0))
end

local function scoped(): boolean
    return call("CAMERA::IS_FIRST_PERSON_AIM_CAM_ACTIVE", "->b")
        or call("CAMERA::GET_FINAL_RENDERED_CAM_FOV", "->f32") < SCOPE_FOV
end

local function grow()
    level = if level >= #SIZES then 0 else level + 1
    from_scale = scale
    target_scale = if level == 0 then 1.0 else SIZES[level]
    progress = 0.0
end

local function on_shot(aim: { number })
    local x, y, z = moon_direction()
    if x == nil or y == nil or z == nil then
        log("shot ignored: could not read where the moon is")
        return
    end
    if z <= 0 then
        if LOG_SHOTS then
            log("shot ignored: the moon is below the horizon")
        end
        return
    end
    -- Recoil may already have moved the camera, so last tick's aim counts too.
    local off = degrees_between(aim, x, y, z)
    if last_aim ~= nil then
        off = math.min(off, degrees_between(last_aim, x, y, z))
    end
    local allowed = math.min(HIT_DEGREES * scale, MAX_HIT_DEGREES)
    local hit = off <= allowed
    if hit then
        grow()
    end
    if LOG_SHOTS then
        log(string.format("%s: %.1f degrees from the moon (needs %.1f), size x%.2f",
            if hit then "HIT" else "miss", off, allowed, target_scale))
    end
end

local function resize(dt: number)
    if progress >= 1.0 then
        return
    end
    if base_size == nil then
        -- No override is on yet, so this is the game's own value.
        local size = call("VISE::_GET_TIMECYCLE_VAR", "u32->f32", MOON_SIZE)
        base_size = if size > 0 then size else 2.5
    end
    progress = math.min(1.0, progress + dt / GROW_SECONDS)
    local eased = 1 - (1 - progress) ^ 3
    scale = from_scale + (target_scale - from_scale) * eased

    if progress >= 1.0 and level == 0 then
        call("VISE::_CLEAR_TIMECYCLE_VAR_OVERRIDE", "u32->b", MOON_SIZE)
        base_size = nil
    elseif not call("VISE::_SET_TIMECYCLE_VAR_OVERRIDE", "u32,f32->b", MOON_SIZE, (base_size :: number) * scale) then
        log("VISE refused to change the moon's size")
        progress = 1.0
    end
end

vise.on_tick(function(dt: number)
    if not vise.native.available() then
        return
    end
    resize(dt)

    local ped = call("PLAYER::PLAYER_PED_ID", "->h")
    if not vise.native.handle_valid(ped) then
        was_shooting = false
        last_aim = nil
        return
    end

    local aim = aim_direction()
    local shooting = call("PED::IS_PED_SHOOTING", "h->b", ped)
    if shooting and not was_shooting and holding_sniper(ped) then
        if scoped() then
            on_shot(aim)
        elseif LOG_SHOTS then
            log("shot ignored: not looking down the scope")
        end
    end
    was_shooting = shooting
    last_aim = aim
end)

vise.on_unload(function(reason)
    -- Natives cannot be called at shutdown, and the override goes with the game anyway.
    if reason ~= "shutdown" and base_size ~= nil then
        call("VISE::_CLEAR_TIMECYCLE_VAR_OVERRIDE", "u32->b", MOON_SIZE)
    end
end)

log("ready")

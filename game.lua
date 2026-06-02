local Game = {}

local TILE = 16
local GRID_W = 80
local GRID_H = 45

local AIR = 0
local SOLID = 1
local WATER = 2
local LAVA = 3
local TRAPDOOR = 4

local GRAVITY = 180
local MOB_W = 12
local SKELETON_H = TILE * 2
local SPIDER_H = 7
local SPAWN_TICK_INTERVAL = 0.1
local SKELETON_SPAWN_CHANCE = 0.15
local SKELETONS_PER_SPAWN_TICK = 1
local MAX_MOBS = 200
local DROP_SAFE_VY = 112
local WATER_RANGE = 8
local LAVA_RANGE = 4
local WATER_PUSH = 54
local WATER_JUMP = 62
local MOB_WALK_SPEED = 8
local MOB_REPEL_FORCE = 18
local MOB_DEATH_TIME = 0.45
local ITEM_MAGNET_RADIUS = 128
local ITEM_MAGNET_ACCEL = 2000
local ITEM_PICKUP_RADIUS = 10
local PICKUP_SFX_COOLDOWN = 0.06
local WATER_STEP_INTERVAL = 0.5
local LAVA_STEP_INTERVAL = 1.0
local FLUID_NODES_PER_STEP = 18
local CAMERA_SPEED = 220

local COLOR = {
  BG = gfx.COLOR_BLACK,
  BLOCK = gfx.COLOR_LIGHT_GRAY,
  BLOCK_DARK = gfx.COLOR_DARK_GRAY,
  WATER = gfx.COLOR_BLUE,
  LAVA = gfx.COLOR_ORANGE,
  LAVA_HOT = gfx.COLOR_RED,
  TRAPDOOR = gfx.COLOR_YELLOW,
  TEXT = gfx.COLOR_WHITE,
  DIM = gfx.COLOR_INDIGO,
  BONE = gfx.COLOR_WHITE,
  EYE = gfx.COLOR_PINK,
  SKEL = gfx.COLOR_LIGHT_GRAY,
  SPIDER = gfx.COLOR_DARK_PURPLE,
}

local function new_grid()
  local grid = {}
  for y = 1, GRID_H do
    grid[y] = {}
    for x = 1, GRID_W do
      grid[y][x] = AIR
    end
  end
  return grid
end

local function new_flow_grid()
  local grid = {}
  for y = 1, GRID_H do
    grid[y] = {}
  end
  return grid
end

local function new_light_grid()
  local grid = {}
  for y = 1, GRID_H do
    grid[y] = {}
    for x = 1, GRID_W do
      grid[y][x] = 0
    end
  end
  return grid
end

local function in_bounds(tx, ty)
  return tx >= 1 and tx <= GRID_W and ty >= 1 and ty <= GRID_H
end

local function set_tile(world, tx, ty, kind)
  if in_bounds(tx, ty) then
    world.tiles[ty][tx] = kind
  end
end

local function get_tile(world, tx, ty)
  if not in_bounds(tx, ty) then
    return SOLID
  end
  return world.tiles[ty][tx]
end

local function get_fluid(world, tx, ty)
  if not in_bounds(tx, ty) or not world.flows then
    return nil
  end
  return world.flows[ty][tx]
end

local function tile_at_px(world, x, y)
  local tx = math.floor(x / TILE) + 1
  local ty = math.floor(y / TILE) + 1
  local fluid = get_fluid(world, tx, ty)
  if fluid then
    return fluid.kind
  end
  return get_tile(world, tx, ty)
end

local function is_solid_tile(kind)
  return kind == SOLID
end

local function blocks_sunlight(kind)
  return kind == SOLID or kind == TRAPDOOR
end

local function recompute_light(world)
  world.light = new_light_grid()

  local queue = {}
  local index = 1
  local function push_light(tx, ty, level)
    if not in_bounds(tx, ty) or level < 0 then
      return
    end
    if blocks_sunlight(get_tile(world, tx, ty)) then
      return
    end
    if level <= world.light[ty][tx] then
      return
    end
    world.light[ty][tx] = level
    table.insert(queue, { tx = tx, ty = ty, level = level })
  end

  -- Sunlight starts at 15 and shines straight down until a roof/block stops it.
  for tx = 1, GRID_W do
    for ty = 1, GRID_H do
      if blocks_sunlight(get_tile(world, tx, ty)) then
        break
      end
      push_light(tx, ty, 15)
    end
  end

  -- Light then spreads around corners, losing one level per tile travelled.
  -- Fully roofed and walled spaces have no path from sunlight, so they stay 0.
  while index <= #queue do
    local node = queue[index]
    index = index + 1
    local next_level = node.level - 1
    push_light(node.tx + 1, node.ty, next_level)
    push_light(node.tx - 1, node.ty, next_level)
    push_light(node.tx, node.ty + 1, next_level)
    push_light(node.tx, node.ty - 1, next_level)
  end
end

local function get_light(world, tx, ty)
  if not in_bounds(tx, ty) or not world.light then
    return 15
  end
  return world.light[ty][tx] or 0
end

local function mob_height(kind)
  if kind == "skeleton" then
    return SKELETON_H
  end
  return SPIDER_H
end

local function is_ai_floor(kind)
  return is_solid_tile(kind) or kind == TRAPDOOR
end

local function rect_hits_solid(world, x, y, w, h)
  local left = math.floor(x / TILE) + 1
  local right = math.floor((x + w - 1) / TILE) + 1
  local top = math.floor(y / TILE) + 1
  local bottom = math.floor((y + h - 1) / TILE) + 1
  for ty = top, bottom do
    for tx = left, right do
      if is_solid_tile(get_tile(world, tx, ty)) then
        return true
      end
    end
  end
  return false
end

local function add_rect(world, tx, ty, tw, th, kind)
  for y = ty, ty + th - 1 do
    for x = tx, tx + tw - 1 do
      set_tile(world, x, y, kind)
    end
  end
end

local function flow_range(kind)
  if kind == WATER then
    return WATER_RANGE
  end
  if kind == LAVA then
    return LAVA_RANGE
  end
  return 0
end

local function can_flow_through(kind)
  return kind == AIR or kind == TRAPDOOR or kind == WATER or kind == LAVA
end

local function set_flow(world, tx, ty, kind, level, dir)
  if not in_bounds(tx, ty) then
    return false
  end
  local existing = world.flows[ty][tx]
  if not existing or level > existing.level then
    world.flows[ty][tx] = {
      kind = kind,
      level = level,
      max = flow_range(kind),
      dir = dir,
    }
    return true
  end
  return false
end

local function enqueue_fluid(world, tx, ty, kind, level, dir, falling)
  table.insert(world.fluid_queues[kind], {
    tx = tx,
    ty = ty,
    kind = kind,
    level = level,
    dir = dir,
    falling = falling,
  })
end

local function begin_fluid_rebuild(world)
  world.flows = new_flow_grid()
  world.fluid_queues = { [WATER] = {}, [LAVA] = {} }
  world.fluid_queue_indexes = { [WATER] = 1, [LAVA] = 1 }
  world.water_step_timer = WATER_STEP_INTERVAL
  world.lava_step_timer = LAVA_STEP_INTERVAL

  for ty = 1, GRID_H do
    for tx = 1, GRID_W do
      local kind = get_tile(world, tx, ty)
      local range = flow_range(kind)
      if range > 0 and set_flow(world, tx, ty, kind, range, 0) then
        enqueue_fluid(world, tx, ty, kind, range, 0, false)
      end
    end
  end
end

local function step_fluids(world, kind, budget)
  if not world.fluid_queues then
    begin_fluid_rebuild(world)
  end

  local queue = world.fluid_queues[kind]
  local processed = 0
  while world.fluid_queue_indexes[kind] <= #queue and processed < budget do
    local node = queue[world.fluid_queue_indexes[kind]]
    world.fluid_queue_indexes[kind] = world.fluid_queue_indexes[kind] + 1
    processed = processed + 1

    local range = flow_range(node.kind)
    local below_ty = node.ty + 1
    if in_bounds(node.tx, below_ty) and can_flow_through(get_tile(world, node.tx, below_ty)) then
      -- Gravity first. Downward flow keeps strength and is marked as falling.
      if set_flow(world, node.tx, below_ty, node.kind, node.level, 0) then
        enqueue_fluid(world, node.tx, below_ty, node.kind, node.level, 0, true)
      end
    else
      -- Once falling liquid finds ground, it becomes a temporary full-strength
      -- spread point. These fake sources are rebuilt from real source tiles, so
      -- removing the original source removes the fake bottom spread too.
      local spread_level = node.falling and range or node.level
      if spread_level > 1 then
        for _, dir in ipairs({ -1, 1 }) do
          local next_tx = node.tx + dir
          if in_bounds(next_tx, node.ty) and can_flow_through(get_tile(world, next_tx, node.ty)) then
            local next_level = spread_level - 1
            if set_flow(world, next_tx, node.ty, node.kind, next_level, dir) then
              enqueue_fluid(world, next_tx, node.ty, node.kind, next_level, dir, false)
            end
          end
        end
      end
    end
  end
end

local function update_fluids(world, dt)
  world.water_step_timer = (world.water_step_timer or 0) - dt
  if world.water_step_timer <= 0 then
    world.water_step_timer = WATER_STEP_INTERVAL
    step_fluids(world, WATER, FLUID_NODES_PER_STEP)
  end

  world.lava_step_timer = (world.lava_step_timer or 0) - dt
  if world.lava_step_timer <= 0 then
    world.lava_step_timer = LAVA_STEP_INTERVAL
    step_fluids(world, LAVA, FLUID_NODES_PER_STEP)
  end
end

local function add_water(world, tx, ty, _dir)
  set_tile(world, tx, ty, WATER)
  begin_fluid_rebuild(world)
end

local function build_demo_world()
  local world = {
    tiles = new_grid(),
    flows = new_flow_grid(),
    light = new_light_grid(),
  }

  -- Start blank. Players build the whole farm from the brush tools.
  recompute_light(world)
  begin_fluid_rebuild(world)

  return world
end

local function if_spawnable(world, tx, floor_ty)
  -- A skeleton spawn is valid when there is a real block floor, a two-tile-tall
  -- clear body space, clear surrounding air, no fluid above the floor, and low
  -- light. Building a roof blocks top-down sunlight and drops light to 0.
  if get_tile(world, tx, floor_ty) ~= SOLID then
    return false
  end
  if floor_ty - 3 < 1 then
    return false
  end
  if get_light(world, tx, floor_ty - 1) > 6 then
    return false
  end

  for y = floor_ty - 3, floor_ty - 1 do
    for x = tx - 1, tx + 1 do
      if get_tile(world, x, y) ~= AIR or get_fluid(world, x, y) then
        return false
      end
    end
  end

  return true
end

local function collect_spawnable_tiles(world)
  local points = {}
  for ty = 3, GRID_H do
    for tx = 1, GRID_W do
      if if_spawnable(world, tx, ty) then
        table.insert(points, {
          x = (tx - 1) * TILE + 1,
          y = (ty - 1) * TILE - SKELETON_H,
          kind = "skeleton",
        })
      end
    end
  end
  return points
end

local function spawn_mob(state, point)
  local drop = point.kind == "spider" and "spider_eye" or "bones"
  table.insert(state.mobs, {
    x = point.x,
    y = point.y,
    vx = math.random(0, 1) == 0 and -MOB_WALK_SPEED or MOB_WALK_SPEED,
    vy = 0,
    kind = point.kind,
    w = MOB_W,
    h = mob_height(point.kind),
    drop = drop,
    alive = true,
    grounded = false,
    max_vy = 0,
    water_carried = false,
  })
end

local function move_axis(world, mob, dx, dy)
  if dx ~= 0 then
    mob.x = mob.x + dx
    if rect_hits_solid(world, mob.x, mob.y, mob.w, mob.h) then
      if dx > 0 then
        mob.x = math.floor((mob.x + mob.w - 1) / TILE) * TILE - mob.w
      else
        mob.x = (math.floor(mob.x / TILE) + 1) * TILE
      end
      mob.vx = 0
    end
  end

  mob.grounded = false
  if dy ~= 0 then
    mob.y = mob.y + dy
    if rect_hits_solid(world, mob.x, mob.y, mob.w, mob.h) then
      if dy > 0 then
        mob.y = math.floor((mob.y + mob.h - 1) / TILE) * TILE - mob.h
        mob.grounded = true
        local mid_x = mob.x + mob.w / 2
        local mid_y = mob.y + mob.h / 2
        local landing_tx = math.floor(mid_x / TILE) + 1
        local landing_ty = math.floor(mid_y / TILE) + 1
        local landing_fluid = get_fluid(world, landing_tx, landing_ty)
        local landed_in_water = landing_fluid and landing_fluid.kind == WATER
        if mob.max_vy > DROP_SAFE_VY and not landed_in_water then
          mob.alive = false
          mob.death_reason = "fall"
        end
        if mob.water_carried then
          mob.vx = math.random(0, 1) == 0 and -MOB_WALK_SPEED or MOB_WALK_SPEED
          mob.water_carried = false
        end
      else
        mob.y = (math.floor(mob.y / TILE) + 1) * TILE
      end
      mob.vy = 0
      mob.max_vy = 0
    end
  end
end

local drop_item

local function play_mob_death_sfx(mob)
  if mob.kind == "skeleton" then
    sfx.play_ex("skeleton_death", 1.0, 0.95 + math.random() * 0.1, 0)
  end
end

local function spawn_death_particles(state, mob)
  for _ = 1, 8 do
    table.insert(state.particles, {
      x = mob.x + math.random() * mob.w,
      y = mob.y + math.random() * mob.h,
      vx = math.random(-45, 45),
      vy = math.random(-70, -20),
      life = 0.35 + math.random() * 0.25,
      color = gfx.COLOR_RED,
    })
  end
end

local function start_mob_death(state, mob)
  if mob.dying then
    return
  end
  mob.alive = true
  mob.dying = true
  mob.death_time = MOB_DEATH_TIME
  mob.death_vx = (math.random(0, 1) == 0 and -1 or 1) * 28
  mob.vx = 0
  mob.vy = 0
  play_mob_death_sfx(mob)
  drop_item(state, mob)
end

local function finish_mob_death(state, mob)
  spawn_death_particles(state, mob)
end

function drop_item(state, mob)
  table.insert(state.items, {
    x = mob.x + mob.w / 2,
    y = mob.y + mob.h / 2,
    vx = math.random(-10, 10),
    vy = -24,
    kind = mob.drop,
    alive = true,
    pickup_delay = 1.0,
  })
end

local function update_mob(state, mob, dt)
  if mob.dying then
    mob.death_time = mob.death_time - dt
    mob.x = mob.x + mob.death_vx * dt
    mob.y = mob.y + math.sin((MOB_DEATH_TIME - mob.death_time) * 30) * 0.6
    if mob.death_time <= 0 then
      mob.remove = true
    end
    return
  end

  local world = state.world
  local mid_x = mob.x + mob.w / 2
  local mid_y = mob.y + mob.h / 2
  local tx = math.floor(mid_x / TILE) + 1
  local ty = math.floor(mid_y / TILE) + 1
  local fluid = get_fluid(world, tx, ty)
  local tile = fluid and fluid.kind or get_tile(world, tx, ty)

  if tile == LAVA then
    mob.alive = false
    mob.death_reason = "lava"
    return
  end

  if tile == WATER then
    local dir = fluid and fluid.dir or 0
    if dir ~= 0 then
      mob.vx = dir * WATER_PUSH
      mob.water_carried = true
    end
    if mob.vy > -WATER_JUMP then
      mob.vy = -WATER_JUMP
    end
  elseif mob.grounded then
    mob.vx = mob.vx + math.random(-1, 1) * 8 * dt
    if math.abs(mob.vx) < 4 then
      mob.vx = math.random(0, 1) == 0 and -MOB_WALK_SPEED or MOB_WALK_SPEED
    end

    -- Skeletons avoid obvious open edges. Trapdoors are the exception: the AI
    -- treats them as floor, but physics does not, so they fall through.
    if mob.kind == "skeleton" then
      local dir = mob.vx >= 0 and 1 or -1
      local probe_x = mob.x + mob.w / 2 + dir * (mob.w / 2 + 2)
      local foot_y = mob.y + mob.h + 1
      local floor = tile_at_px(world, probe_x, foot_y)
      if not is_ai_floor(floor) then
        mob.vx = -mob.vx
      end
    end
  end

  mob.vy = mob.vy + GRAVITY * dt
  if mob.vy > 360 then
    mob.vy = 360
  end
  if mob.vy > mob.max_vy then
    mob.max_vy = mob.vy
  end

  move_axis(world, mob, mob.vx * dt, 0)
  move_axis(world, mob, 0, mob.vy * dt)
end

local function mob_overlap(a, b)
  return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h
end

local function try_push_mob_x(world, mob, dx)
  if dx == 0 then
    return false
  end

  local next_x = mob.x + dx
  if rect_hits_solid(world, next_x, mob.y, mob.w, mob.h) then
    -- Walls win over mob repulsion. Do not let another mob shove this mob into
    -- a solid tile, and clear any momentum trying to continue into that wall.
    if (dx < 0 and mob.vx < 0) or (dx > 0 and mob.vx > 0) then
      mob.vx = 0
    end
    return false
  end

  mob.x = next_x
  return true
end

local function update_mob_collisions(state, dt)
  local world = state.world
  for i = 1, #state.mobs - 1 do
    local a = state.mobs[i]
    if a.alive and not a.dying then
      for j = i + 1, #state.mobs do
        local b = state.mobs[j]
        if b.alive and not b.dying and mob_overlap(a, b) then
          local ax = a.x + a.w / 2
          local bx = b.x + b.w / 2
          local overlap_x = math.min(a.x + a.w - b.x, b.x + b.w - a.x)
          local overlap_y = math.min(a.y + a.h - b.y, b.y + b.h - a.y)

          -- No vertical mob collision: mobs may overlap/stack vertically. Only
          -- resolve collisions that are primarily side-to-side.
          if overlap_x < overlap_y then
            local dir = ax <= bx and -1 or 1
            local push = math.max(0.25, overlap_x / 2)

            local moved_a = try_push_mob_x(world, a, dir * push)
            local moved_b = try_push_mob_x(world, b, -dir * push)

            -- If one mob is pinned against a wall, move only the other mob the
            -- remaining distance. This prevents the wall-side mob from clipping.
            if not moved_a and moved_b then
              try_push_mob_x(world, b, -dir * push)
            elseif moved_a and not moved_b then
              try_push_mob_x(world, a, dir * push)
            end

            if moved_a then
              a.vx = a.vx + dir * MOB_REPEL_FORCE * dt
            end
            if moved_b then
              b.vx = b.vx - dir * MOB_REPEL_FORCE * dt
            end
          end
        end
      end
    end
  end
end

local function enforce_mob_tile_cap(state)
  local groups = {}
  for i, mob in ipairs(state.mobs) do
    if mob.alive and not mob.dying then
      local tx = math.floor((mob.x + mob.w / 2) / TILE) + 1
      local ty = math.floor((mob.y + mob.h / 2) / TILE) + 1
      local key = tx .. ":" .. ty
      groups[key] = groups[key] or {}
      table.insert(groups[key], i)
    end
  end

  for _, group in pairs(groups) do
    while #group > 20 do
      local group_index = math.random(1, #group)
      local mob_index = group[group_index]
      if state.mobs[mob_index] and state.mobs[mob_index].alive then
        state.mobs[mob_index].alive = false
        state.mobs[mob_index].death_reason = "crowding"
      end
      table.remove(group, group_index)
    end
  end
end

local function update_item(state, item, dt)
  local world = state.world
  local tx = math.floor(item.x / TILE) + 1
  local ty = math.floor(item.y / TILE) + 1
  local fluid = get_fluid(world, tx, ty)
  if fluid and fluid.kind == WATER and fluid.dir ~= 0 then
    item.vx = fluid.dir * WATER_PUSH * 0.75
  end

  local mx, my = input.mouse()
  local cursor_x = mx + state.camera.x
  local cursor_y = my + state.camera.y
  local dx = cursor_x - item.x
  local dy = cursor_y - item.y
  local dist_sq = dx * dx + dy * dy
  item.pickup_delay = math.max(0, (item.pickup_delay or 0) - dt)
  if dist_sq <= ITEM_PICKUP_RADIUS * ITEM_PICKUP_RADIUS and item.pickup_delay <= 0 then
    item.alive = false
    state.counts[item.kind] = state.counts[item.kind] + 1
    state.float_text = "+1 " .. item.kind
    state.float_time = 0.8
    if state.pickup_sfx_cooldown <= 0 then
      sfx.play_ex("pickup", 1.0, 0.9 + math.random() * 0.25, 0)
      state.pickup_sfx_cooldown = PICKUP_SFX_COOLDOWN
    end
    return
  elseif dist_sq <= ITEM_MAGNET_RADIUS * ITEM_MAGNET_RADIUS then
    local dist = math.sqrt(dist_sq)
    if dist > 0 then
      local pull = 1 - dist / ITEM_MAGNET_RADIUS
      item.vx = item.vx + dx / dist * ITEM_MAGNET_ACCEL * pull * dt
      item.vy = item.vy + dy / dist * ITEM_MAGNET_ACCEL * pull * dt
    end
  end

  item.vy = item.vy + GRAVITY * dt
  if item.vy > 120 then
    item.vy = 120
  end

  local steps = math.max(1, math.ceil(math.max(math.abs(item.vx * dt), math.abs(item.vy * dt)) / (TILE / 4)))
  local step_dt = dt / steps
  for _ = 1, steps do
    local dx_step = item.vx * step_dt
    item.x = item.x + dx_step
    if rect_hits_solid(world, item.x - 2, item.y - 2, 4, 4) then
      item.x = item.x - dx_step
      item.vx = 0
    end

    local dy_step = item.vy * step_dt
    item.y = item.y + dy_step
    if rect_hits_solid(world, item.x - 2, item.y - 2, 4, 4) then
      item.y = item.y - dy_step
      item.vy = 0
      item.vx = item.vx * 0.85
    end
  end

  if item.y > GRID_H * TILE + TILE then
    item.alive = false
  end
end

local function spawn_point_clear(state, point)
  local h = mob_height(point.kind)
  for _, mob in ipairs(state.mobs) do
    if mob.alive
      and not mob.dying
      and point.x < mob.x + mob.w
      and mob.x < point.x + MOB_W
      and point.y < mob.y + mob.h
      and mob.y < point.y + h then
      return false
    end
  end
  return true
end

local function update_spawning(state, dt)
  state.spawn_tick_timer = state.spawn_tick_timer - dt
  if state.spawn_tick_timer > 0 then
    return
  end
  state.spawn_tick_timer = SPAWN_TICK_INTERVAL

  if #state.mobs >= MAX_MOBS or math.random() > SKELETON_SPAWN_CHANCE then
    return
  end

  local candidates = collect_spawnable_tiles(state.world)
  local available = {}
  for _, point in ipairs(candidates) do
    if spawn_point_clear(state, point) then
      table.insert(available, point)
    end
  end
  if #available == 0 then
    return
  end

  local spawns = math.min(SKELETONS_PER_SPAWN_TICK, MAX_MOBS - #state.mobs, #available)
  for _ = 1, spawns do
    local index = math.random(1, #available)
    local point = available[index]
    spawn_mob(state, point)
    table.remove(available, index)
  end
end

local function clear_flow_tail(world, tx, ty, kind)
  if not in_bounds(tx, ty) then
    return
  end
  local fluid = get_fluid(world, tx, ty)
  if not fluid or fluid.kind ~= kind then
    return
  end

  world.flows[ty][tx] = nil
  clear_flow_tail(world, tx, ty + 1, kind)
  clear_flow_tail(world, tx - 1, ty, kind)
  clear_flow_tail(world, tx + 1, ty, kind)
end

local function enqueue_neighbor_flows(world, tx, ty)
  if not world.fluid_queues then
    begin_fluid_rebuild(world)
    return
  end

  local dirs = {
    { x = 0, y = -1 },
    { x = 0, y = 1 },
    { x = -1, y = 0 },
    { x = 1, y = 0 },
  }
  for _, dir in ipairs(dirs) do
    local ftx = tx + dir.x
    local fty = ty + dir.y
    local fluid = get_fluid(world, ftx, fty)
    if fluid then
      enqueue_fluid(world, ftx, fty, fluid.kind, fluid.level, fluid.dir, false)
    end
  end
end

local function update_fluid_after_tile_change(world, tx, ty, old_kind, new_kind, old_fluid)
  -- Source changes need a rebuild so temporary waterfall sources disappear when
  -- the real source is removed. Ordinary far-away block edits leave flows alone.
  if flow_range(old_kind) > 0 or flow_range(new_kind) > 0 then
    begin_fluid_rebuild(world)
    return
  end

  if old_fluid then
    clear_flow_tail(world, tx, ty, old_fluid.kind)
    enqueue_neighbor_flows(world, tx, ty)
    return
  end

  enqueue_neighbor_flows(world, tx, ty)
end

local function update_camera(state, dt)
  local dx = 0
  local dy = 0
  if input.key_held(input.KEY_A) then dx = dx - 1 end
  if input.key_held(input.KEY_D) then dx = dx + 1 end
  if input.key_held(input.KEY_W) then dy = dy - 1 end
  if input.key_held(input.KEY_S) then dy = dy + 1 end

  if dx ~= 0 or dy ~= 0 then
    local len = math.sqrt(dx * dx + dy * dy)
    state.camera.x = math.max(0, math.min(GRID_W * TILE - usagi.GAME_W, state.camera.x + dx / len * CAMERA_SPEED * dt))
    state.camera.y = math.max(0, math.min(GRID_H * TILE - usagi.GAME_H, state.camera.y + dy / len * CAMERA_SPEED * dt))
  end
end

local function update_editing(state)
  if input.key_pressed(input.KEY_1) then state.brush = SOLID end
  if input.key_pressed(input.KEY_2) then state.brush = WATER end
  if input.key_pressed(input.KEY_3) then state.brush = LAVA end
  if input.key_pressed(input.KEY_4) then state.brush = TRAPDOOR end
  if input.key_pressed(input.KEY_5) then state.brush = TRAPDOOR end
  if input.key_pressed(input.KEY_0) then state.brush = AIR end
  if input.key_pressed(input.KEY_F1) then
    state.show_light = not state.show_light
  end
  if input.key_pressed(input.KEY_F2) then
    state.show_spawns = not state.show_spawns
  end
  if input.key_pressed(input.KEY_F3) then
    state.show_tile_mobs = not state.show_tile_mobs
  end
  if input.key_pressed(input.KEY_R) then
    local fresh = Game.init()
    for k, v in pairs(fresh) do state[k] = v end
    return
  end

  local mx, my = input.mouse()
  local tx = math.floor((mx + state.camera.x) / TILE) + 1
  local ty = math.floor((my + state.camera.y) / TILE) + 1
  if in_bounds(tx, ty) and input.mouse_held(input.MOUSE_LEFT) then
    local old_kind = get_tile(state.world, tx, ty)
    if old_kind ~= state.brush then
      local old_fluid = get_fluid(state.world, tx, ty)
      set_tile(state.world, tx, ty, state.brush)
      recompute_light(state.world)
      update_fluid_after_tile_change(state.world, tx, ty, old_kind, state.brush, old_fluid)
    end
  end
end

function Game.init()
  math.randomseed(os.time())
  return {
    world = build_demo_world(),
    mobs = {},
    items = {},
    particles = {},
    counts = { bones = 0, spider_eye = 0 },
    spawn_tick_timer = SPAWN_TICK_INTERVAL,
    brush = SOLID,
    show_light = false,
    show_spawns = false,
    show_tile_mobs = false,
    camera = { x = 0, y = 0 },
    float_text = nil,
    float_time = 0,
    pickup_sfx_cooldown = 0,
  }
end

function Game.update(state, dt)
  state.particles = state.particles or {}
  update_camera(state, dt)
  update_editing(state)
  update_fluids(state.world, dt)
  update_spawning(state, dt)

  for i = #state.mobs, 1, -1 do
    local mob = state.mobs[i]
    update_mob(state, mob, dt)
    if mob.remove then
      finish_mob_death(state, mob)
      table.remove(state.mobs, i)
    elseif not mob.alive then
      start_mob_death(state, mob)
    end
  end

  update_mob_collisions(state, dt)
  enforce_mob_tile_cap(state)
  for i = #state.mobs, 1, -1 do
    local mob = state.mobs[i]
    if mob.remove then
      finish_mob_death(state, mob)
      table.remove(state.mobs, i)
    elseif not mob.alive then
      start_mob_death(state, mob)
    end
  end

  for i = #state.particles, 1, -1 do
    local particle = state.particles[i]
    particle.life = particle.life - dt
    particle.vy = particle.vy + GRAVITY * 0.4 * dt
    particle.x = particle.x + particle.vx * dt
    particle.y = particle.y + particle.vy * dt
    if particle.life <= 0 then
      table.remove(state.particles, i)
    end
  end

  for i = #state.items, 1, -1 do
    local item = state.items[i]
    update_item(state, item, dt)
    if not item.alive then
      table.remove(state.items, i)
    end
  end

  if state.float_time > 0 then
    state.float_time = state.float_time - dt
  end
  if state.pickup_sfx_cooldown > 0 then
    state.pickup_sfx_cooldown = state.pickup_sfx_cooldown - dt
  end
end

local function draw_tile(kind, x, y)
  if kind == SOLID then
    gfx.rect_fill(x, y, TILE, TILE, COLOR.BLOCK_DARK)
    gfx.rect(x, y, TILE, TILE, COLOR.BLOCK)
  elseif kind == WATER then
    gfx.rect_fill(x, y + 2, TILE, TILE - 2, COLOR.WATER)
    gfx.line(x, y + 1, x + TILE - 1, y + 1, gfx.COLOR_INDIGO)
  elseif kind == LAVA then
    gfx.rect_fill(x, y, TILE, TILE, COLOR.LAVA)
    gfx.line(x, y + 2, x + TILE - 1, y + 5, COLOR.LAVA_HOT)
  elseif kind == TRAPDOOR then
    gfx.line(x, y + 1, x + TILE - 1, y + 1, COLOR.TRAPDOOR)
    gfx.line(x, y + 5, x + TILE - 1, y + 5, COLOR.TRAPDOOR)
    gfx.line(x + 1, y + 1, x + 1, y + 5, COLOR.TRAPDOOR)
    gfx.line(x + TILE - 2, y + 1, x + TILE - 2, y + 5, COLOR.TRAPDOOR)
  end
end

local function draw_flow(fluid, x, y)
  local h = math.max(1, math.ceil(TILE * fluid.level / fluid.max))
  local color = fluid.kind == WATER and COLOR.WATER or COLOR.LAVA
  gfx.rect_fill(x, y + TILE - h, TILE, h, color)
  if fluid.kind == LAVA then
    gfx.line(x, y + TILE - h, x + TILE - 1, y + TILE - 1, COLOR.LAVA_HOT)
  end
end

local function ambient_light_color(level)
  if level <= 0 then return gfx.COLOR_BLACK end
  if level <= 3 then return gfx.COLOR_DARK_BLUE end
  if level <= 6 then return gfx.COLOR_DARK_PURPLE end
  if level <= 10 then return gfx.COLOR_DARK_GRAY end
  if level <= 14 then return gfx.COLOR_INDIGO end
  return gfx.COLOR_BLUE
end

local function draw_light_backdrop(world, camera)
  local start_tx = math.max(1, math.floor(camera.x / TILE) + 1)
  local end_tx = math.min(GRID_W, math.floor((camera.x + usagi.GAME_W) / TILE) + 2)
  local start_ty = math.max(1, math.floor(camera.y / TILE) + 1)
  local end_ty = math.min(GRID_H, math.floor((camera.y + usagi.GAME_H) / TILE) + 2)

  for ty = start_ty, end_ty do
    for tx = start_tx, end_tx do
      local x = (tx - 1) * TILE - camera.x
      local y = (ty - 1) * TILE - camera.y
      local level = get_light(world, tx, ty)
      gfx.rect_fill(x, y, TILE, TILE, ambient_light_color(level))
      if level <= 6 then
        gfx.rect(x, y, TILE, TILE, gfx.COLOR_DARK_GRAY)
      end
    end
  end
end

local function draw_world(world, camera)
  local start_tx = math.max(1, math.floor(camera.x / TILE) + 1)
  local end_tx = math.min(GRID_W, math.floor((camera.x + usagi.GAME_W) / TILE) + 2)
  local start_ty = math.max(1, math.floor(camera.y / TILE) + 1)
  local end_ty = math.min(GRID_H, math.floor((camera.y + usagi.GAME_H) / TILE) + 2)

  for ty = start_ty, end_ty do
    for tx = start_tx, end_tx do
      local kind = world.tiles[ty][tx]
      if kind ~= AIR and kind ~= WATER and kind ~= LAVA then
        draw_tile(kind, (tx - 1) * TILE - camera.x, (ty - 1) * TILE - camera.y)
      end
    end
  end

  for ty = start_ty, end_ty do
    for tx = start_tx, end_tx do
      local fluid = get_fluid(world, tx, ty)
      if fluid then
        draw_flow(fluid, (tx - 1) * TILE - camera.x, (ty - 1) * TILE - camera.y)
      end
    end
  end
end

local function draw_mob(mob, camera)
  local x = mob.x - camera.x
  local y = mob.y - camera.y
  local color = mob.kind == "spider" and COLOR.SPIDER or COLOR.SKEL
  if mob.dying then
    local progress = 1 - mob.death_time / MOB_DEATH_TIME
    local angle = progress * math.pi / 2
    local dir = mob.death_vx >= 0 and 1 or -1
    local foot_x = x + mob.w / 2
    local foot_y = y + mob.h
    local head_x = foot_x + math.sin(angle) * mob.h * dir
    local head_y = foot_y - math.cos(angle) * mob.h
    gfx.line_ex(foot_x, foot_y, head_x, head_y, mob.w, gfx.COLOR_RED)
    return
  end
  gfx.rect_fill(x, y, mob.w, mob.h, color)
  if mob.kind == "spider" then
    gfx.line(x - 2, y + 2, x, y + 3, color)
    gfx.line(x + mob.w, y + 3, x + mob.w + 2, y + 2, color)
  else
    gfx.px(x + 1, y + 3, gfx.COLOR_BLACK)
    gfx.px(x + 4, y + 3, gfx.COLOR_BLACK)
    gfx.line(x + 1, y + 8, x + mob.w - 2, y + 8, gfx.COLOR_DARK_GRAY)
  end
end

local function draw_item(item, camera)
  local color = item.kind == "bones" and COLOR.BONE or COLOR.EYE
  gfx.circ_fill(item.x - camera.x, item.y - camera.y, 2, color)
end

local function draw_particle(particle, camera)
  gfx.rect_fill(particle.x - camera.x, particle.y - camera.y, 2, 2, particle.color)
end

local function brush_name(kind)
  if kind == SOLID then return "block" end
  if kind == WATER then return "water" end
  if kind == LAVA then return "lava" end
  if kind == TRAPDOOR then return "trapdoor" end
  return "erase"
end

local function light_color(level)
  if level <= 0 then return gfx.COLOR_DARK_GRAY end
  if level <= 3 then return gfx.COLOR_DARK_BLUE end
  if level <= 6 then return gfx.COLOR_DARK_PURPLE end
  if level <= 10 then return gfx.COLOR_RED end
  if level <= 14 then return gfx.COLOR_ORANGE end
  return gfx.COLOR_YELLOW
end

local function draw_light_overlay(world, camera)
  local start_tx = math.max(1, math.floor(camera.x / TILE) + 1)
  local end_tx = math.min(GRID_W, math.floor((camera.x + usagi.GAME_W) / TILE) + 2)
  local start_ty = math.max(1, math.floor(camera.y / TILE) + 1)
  local end_ty = math.min(GRID_H, math.floor((camera.y + usagi.GAME_H) / TILE) + 2)

  for ty = start_ty, end_ty do
    for tx = start_tx, end_tx do
      local level = get_light(world, tx, ty)
      local x = (tx - 1) * TILE - camera.x
      local y = (ty - 1) * TILE - camera.y
      gfx.rect(x, y, TILE, TILE, light_color(level))
      gfx.text(tostring(level), x + 1, y + 1, light_color(level))
    end
  end
end

local function count_mobs_in_tile(mobs, tx, ty)
  local count = 0
  for _, mob in ipairs(mobs) do
    if mob.alive then
      local mob_tx = math.floor((mob.x + mob.w / 2) / TILE) + 1
      local mob_ty = math.floor((mob.y + mob.h / 2) / TILE) + 1
      if mob_tx == tx and mob_ty == ty then
        count = count + 1
      end
    end
  end
  return count
end

local function draw_tile_mob_hover(state)
  local mx, my = input.mouse()
  local tx = math.floor((mx + state.camera.x) / TILE) + 1
  local ty = math.floor((my + state.camera.y) / TILE) + 1
  if not in_bounds(tx, ty) then
    return
  end

  local x = (tx - 1) * TILE - state.camera.x
  local y = (ty - 1) * TILE - state.camera.y
  local count = count_mobs_in_tile(state.mobs, tx, ty)
  gfx.rect_ex(x, y, TILE, TILE, 2, gfx.COLOR_GREEN)
  gfx.text("mobs: " .. count, mx + 8, my + 8, gfx.COLOR_GREEN)
end

local function draw_spawn_overlay(world, camera)
  local start_tx = math.max(1, math.floor(camera.x / TILE) + 1)
  local end_tx = math.min(GRID_W, math.floor((camera.x + usagi.GAME_W) / TILE) + 2)
  local start_ty = math.max(3, math.floor(camera.y / TILE) + 1)
  local end_ty = math.min(GRID_H, math.floor((camera.y + usagi.GAME_H) / TILE) + 3)

  for floor_ty = start_ty, end_ty do
    for tx = start_tx, end_tx do
      if if_spawnable(world, tx, floor_ty) then
        local x = (tx - 1) * TILE - camera.x
        local y = (floor_ty - 3) * TILE - camera.y
        gfx.rect_ex(x, y, TILE, TILE * 2, 2, gfx.COLOR_GREEN)
        gfx.text("S", x + 5, y + 5, gfx.COLOR_GREEN)
      end
    end
  end
end

function Game.draw(state, _dt)
  gfx.clear(COLOR.BG)
  draw_light_backdrop(state.world, state.camera)
  draw_world(state.world, state.camera)

  for _, particle in ipairs(state.particles) do
    draw_particle(particle, state.camera)
  end
  for _, item in ipairs(state.items) do
    draw_item(item, state.camera)
  end
  for _, mob in ipairs(state.mobs) do
    draw_mob(mob, state.camera)
  end

  if state.show_light then
    draw_light_overlay(state.world, state.camera)
  end
  if state.show_spawns then
    draw_spawn_overlay(state.world, state.camera)
  end
  if state.show_tile_mobs then
    draw_tile_mob_hover(state)
  end

  gfx.text("Bones " .. state.counts.bones .. "/5000", 210, 344, COLOR.TEXT)
  gfx.text("Mobs " .. #state.mobs .. "/" .. MAX_MOBS, 548, 5, COLOR.TEXT)

  if state.float_time > 0 and state.float_text then
    gfx.text(state.float_text, 142, 154 - state.float_time * 8, gfx.COLOR_GREEN)
  end

  gfx.text("1 block 2 water 3 lava 4 trapdoor 0 erase | F1 light F2 spawns F3 tile mobs | R reset", 4, 4, COLOR.DIM)
  gfx.text("brush: " .. brush_name(state.brush) .. " cam " .. math.floor(state.camera.x) .. "," .. math.floor(state.camera.y), 4, 16, COLOR.DIM)
end

return Game

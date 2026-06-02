local Game = {}

local TILE = 16
local GRID_W = 40
local GRID_H = 22

local AIR = 0
local SOLID = 1
local WATER = 2
local LAVA = 3
local CHEST = 4
local TRAPDOOR = 5

local GRAVITY = 180
local MOB_W = 12
local SKELETON_H = TILE * 2
local SPIDER_H = 7
local GAME_TICK_INTERVAL = 0.5
local SKELETONS_PER_TICK = 3
local MAX_MOBS = 18
local DROP_SAFE_VY = 112
local CHEST_RANGE = 16
local WATER_RANGE = 8
local LAVA_RANGE = 4
local WATER_PUSH = 54
local WATER_JUMP = 62
local WATER_STEP_INTERVAL = 0.5
local LAVA_STEP_INTERVAL = 1.0
local FLUID_NODES_PER_STEP = 18

local COLOR = {
  BG = gfx.COLOR_BLACK,
  BLOCK = gfx.COLOR_LIGHT_GRAY,
  BLOCK_DARK = gfx.COLOR_DARK_GRAY,
  WATER = gfx.COLOR_BLUE,
  LAVA = gfx.COLOR_ORANGE,
  LAVA_HOT = gfx.COLOR_RED,
  CHEST = gfx.COLOR_BROWN,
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
  return kind == SOLID or kind == CHEST
end

local function blocks_sunlight(kind)
  return kind == SOLID or kind == CHEST or kind == TRAPDOOR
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

local function add_chest(world, tx, ty, item)
  set_tile(world, tx, ty, CHEST)
  table.insert(world.chests, {
    x = (tx - 1) * TILE,
    y = (ty - 1) * TILE,
    item = item,
    label = "dropped_item",
  })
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
    chests = {},
  }

  -- Start blank. The only placed tile is the collection chest for bones.
  add_chest(world, 15, 22, "bones")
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
    vx = math.random(0, 1) == 0 and -8 or 8,
    vy = 0,
    kind = point.kind,
    w = MOB_W,
    h = mob_height(point.kind),
    drop = drop,
    alive = true,
    grounded = false,
    max_vy = 0,
    fall_safe = false,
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
        if mob.max_vy > DROP_SAFE_VY and not mob.fall_safe then
          mob.alive = false
          mob.death_reason = "fall"
        end
        mob.fall_safe = false
      else
        mob.y = (math.floor(mob.y / TILE) + 1) * TILE
      end
      mob.vy = 0
      mob.max_vy = 0
    end
  end
end

local function drop_item(state, mob)
  table.insert(state.items, {
    x = mob.x + mob.w / 2,
    y = mob.y + mob.h / 2,
    vx = math.random(-10, 10),
    vy = -24,
    kind = mob.drop,
    alive = true,
  })
end

local function update_mob(state, mob, dt)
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
    mob.fall_safe = true
    mob.max_vy = 0
    if dir ~= 0 then
      mob.vx = dir * WATER_PUSH
    end
    if mob.vy > -WATER_JUMP then
      mob.vy = -WATER_JUMP
    end
  elseif mob.grounded then
    mob.vx = mob.vx + math.random(-1, 1) * 8 * dt
    if math.abs(mob.vx) < 4 then
      mob.vx = math.random(0, 1) == 0 and -8 or 8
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
  if mob.vy > 190 then
    mob.vy = 190
  end
  if mob.vy > mob.max_vy then
    mob.max_vy = mob.vy
  end

  move_axis(world, mob, mob.vx * dt, 0)
  move_axis(world, mob, 0, mob.vy * dt)
end

local function update_item(state, item, dt)
  local world = state.world
  local tx = math.floor(item.x / TILE) + 1
  local ty = math.floor(item.y / TILE) + 1
  local fluid = get_fluid(world, tx, ty)
  if fluid and fluid.kind == WATER and fluid.dir ~= 0 then
    item.vx = fluid.dir * WATER_PUSH * 0.75
  end

  item.vy = item.vy + GRAVITY * dt
  if item.vy > 120 then
    item.vy = 120
  end

  item.x = item.x + item.vx * dt
  if rect_hits_solid(world, item.x - 2, item.y - 2, 4, 4) then
    item.x = item.x - item.vx * dt
    item.vx = -item.vx * 0.25
  end

  item.y = item.y + item.vy * dt
  if rect_hits_solid(world, item.x - 2, item.y - 2, 4, 4) then
    item.y = item.y - item.vy * dt
    item.vy = -item.vy * 0.15
    item.vx = item.vx * 0.85
  end

  for _, chest in ipairs(world.chests) do
    if chest.label == "dropped_item" then
      local cx = chest.x + TILE / 2
      local cy = chest.y + TILE / 2
      local dx = item.x - cx
      local dy = item.y - cy
      if dx * dx + dy * dy <= CHEST_RANGE * CHEST_RANGE then
        item.alive = false
        state.counts[item.kind] = state.counts[item.kind] + 1
        state.float_text = "+1 " .. item.kind
        state.float_time = 0.8
        return
      end
    end
  end
end

local function update_spawning(state, dt)
  state.tick_timer = state.tick_timer - dt
  if state.tick_timer > 0 then
    return
  end
  state.tick_timer = GAME_TICK_INTERVAL

  if #state.mobs >= MAX_MOBS then
    return
  end

  local candidates = collect_spawnable_tiles(state.world)
  if #candidates == 0 then
    return
  end

  local remaining = math.min(SKELETONS_PER_TICK, MAX_MOBS - #state.mobs)
  for _ = 1, remaining do
    local point = candidates[math.random(1, #candidates)]
    spawn_mob(state, point)
  end
end

local function update_editing(state)
  if input.key_pressed(input.KEY_1) then state.brush = SOLID end
  if input.key_pressed(input.KEY_2) then state.brush = WATER end
  if input.key_pressed(input.KEY_3) then state.brush = LAVA end
  if input.key_pressed(input.KEY_4) then state.brush = CHEST end
  if input.key_pressed(input.KEY_5) then state.brush = TRAPDOOR end
  if input.key_pressed(input.KEY_0) then state.brush = AIR end
  if input.key_pressed(input.KEY_F1) then
    state.show_light = not state.show_light
  end
  if input.key_pressed(input.KEY_F2) then
    state.show_spawns = not state.show_spawns
  end
  if input.key_pressed(input.KEY_R) then
    local fresh = Game.init()
    for k, v in pairs(fresh) do state[k] = v end
    return
  end

  if not usagi.IS_DEV then
    return
  end

  local mx, my = input.mouse()
  local tx = math.floor(mx / TILE) + 1
  local ty = math.floor(my / TILE) + 1
  if in_bounds(tx, ty) and input.mouse_held(input.MOUSE_LEFT) then
    if get_tile(state.world, tx, ty) ~= state.brush then
      set_tile(state.world, tx, ty, state.brush)
      recompute_light(state.world)
      begin_fluid_rebuild(state.world)
    end
  end
end

function Game.init()
  math.randomseed(os.time())
  return {
    world = build_demo_world(),
    mobs = {},
    items = {},
    counts = { bones = 0, spider_eye = 0 },
    tick_timer = GAME_TICK_INTERVAL,
    brush = SOLID,
    show_light = false,
    show_spawns = false,
    float_text = nil,
    float_time = 0,
  }
end

function Game.update(state, dt)
  update_editing(state)
  update_fluids(state.world, dt)
  update_spawning(state, dt)

  for i = #state.mobs, 1, -1 do
    local mob = state.mobs[i]
    update_mob(state, mob, dt)
    if not mob.alive then
      drop_item(state, mob)
      table.remove(state.mobs, i)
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
  elseif kind == CHEST then
    gfx.rect_fill(x, y + 2, TILE, TILE - 2, COLOR.CHEST)
    gfx.rect(x, y + 2, TILE, TILE - 2, COLOR.TEXT)
    gfx.line(x + 3, y + 2, x + 3, y + TILE - 1, gfx.COLOR_YELLOW)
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

local function draw_world(world)
  for ty = 1, GRID_H do
    for tx = 1, GRID_W do
      local kind = world.tiles[ty][tx]
      if kind ~= AIR and kind ~= WATER and kind ~= LAVA then
        draw_tile(kind, (tx - 1) * TILE, (ty - 1) * TILE)
      end
    end
  end

  for ty = 1, GRID_H do
    for tx = 1, GRID_W do
      local fluid = get_fluid(world, tx, ty)
      if fluid then
        draw_flow(fluid, (tx - 1) * TILE, (ty - 1) * TILE)
      end
    end
  end

  for _, chest in ipairs(world.chests) do
    gfx.text(chest.label, chest.x - 16, chest.y - 9, COLOR.DIM)
  end
end

local function draw_mob(mob)
  local color = mob.kind == "spider" and COLOR.SPIDER or COLOR.SKEL
  gfx.rect_fill(mob.x, mob.y, mob.w, mob.h, color)
  if mob.kind == "spider" then
    gfx.line(mob.x - 2, mob.y + 2, mob.x, mob.y + 3, color)
    gfx.line(mob.x + mob.w, mob.y + 3, mob.x + mob.w + 2, mob.y + 2, color)
  else
    gfx.px(mob.x + 1, mob.y + 3, gfx.COLOR_BLACK)
    gfx.px(mob.x + 4, mob.y + 3, gfx.COLOR_BLACK)
    gfx.line(mob.x + 1, mob.y + 8, mob.x + mob.w - 2, mob.y + 8, gfx.COLOR_DARK_GRAY)
  end
end

local function draw_item(item)
  local color = item.kind == "bones" and COLOR.BONE or COLOR.EYE
  gfx.circ_fill(item.x, item.y, 2, color)
end

local function brush_name(kind)
  if kind == SOLID then return "block" end
  if kind == WATER then return "water" end
  if kind == LAVA then return "lava" end
  if kind == CHEST then return "chest" end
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

local function draw_light_overlay(world)
  for ty = 1, GRID_H do
    for tx = 1, GRID_W do
      local level = get_light(world, tx, ty)
      local x = (tx - 1) * TILE
      local y = (ty - 1) * TILE
      gfx.rect(x, y, TILE, TILE, light_color(level))
      gfx.text(tostring(level), x + 1, y + 1, light_color(level))
    end
  end
end

local function draw_spawn_overlay(world)
  for floor_ty = 3, GRID_H do
    for tx = 1, GRID_W do
      if if_spawnable(world, tx, floor_ty) then
        local x = (tx - 1) * TILE
        local y = (floor_ty - 3) * TILE
        gfx.rect_ex(x, y, TILE, TILE * 2, 2, gfx.COLOR_GREEN)
        gfx.text("S", x + 5, y + 5, gfx.COLOR_GREEN)
      end
    end
  end
end

function Game.draw(state, _dt)
  gfx.clear(COLOR.BG)
  draw_world(state.world)

  for _, item in ipairs(state.items) do
    draw_item(item)
  end
  for _, mob in ipairs(state.mobs) do
    draw_mob(mob)
  end

  if state.show_light then
    draw_light_overlay(state.world)
  end
  if state.show_spawns then
    draw_spawn_overlay(state.world)
  end

  gfx.text("Bones " .. state.counts.bones .. "/5000", 210, 344, COLOR.TEXT)
  gfx.text("Mobs " .. #state.mobs .. "/" .. MAX_MOBS, 548, 5, COLOR.TEXT)

  if state.float_time > 0 and state.float_text then
    gfx.text(state.float_text, 142, 154 - state.float_time * 8, gfx.COLOR_GREEN)
  end

  if usagi.IS_DEV then
    gfx.text("Dev: 1 block 2 water 3 lava 4 chest 5 trapdoor 0 erase | F1 light F2 spawns | R reset", 4, 4, COLOR.DIM)
    gfx.text("brush: " .. brush_name(state.brush), 4, 16, COLOR.DIM)
  end
end

return Game

local Game = require("game")

function _config()
  return {
    name = "Mob Farming",
    game_id = "com.example.mobfarming",
    game_width = 640,
    game_height = 360,
  }
end

function _init()
  State = Game.init()
end

function _update(dt)
  Game.update(State, dt)
end

function _draw(dt)
  Game.draw(State, dt)
end

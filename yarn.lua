-- yarn
-- v1.3
--
-- live-buffer granular sampler.
--
-- input feeds a 30s circular
-- buffer; 6 grain bobbins
-- weave it back into cloth.
--
-- E1 select bobbin
-- E2 page param 1
-- E3 page param 2
-- K1 next page
-- K2 freeze
-- K3 stitch  (long: drop)
--
-- pages:
--  1 weight   | tension
--  2 position | length
--  3 density  | tilt
--  4 reverse  | stutter

engine.name = "Yarn"

-- ---------------------------------------------------------------
-- constants
-- ---------------------------------------------------------------

local NUM_BOBBINS = 6
local DROP_DUR    = 4.0
local LONG_PRESS  = 0.5

local PAGES = {
  { name = "weight | tension",   p1 = "weight",   p2 = "tension"   },
  { name = "position | length",  p1 = "position", p2 = "length"    },
  { name = "density | tilt",     p1 = "density",  p2 = "tilt"      },
  { name = "reverse | stutter",  p1 = "reverse",  p2 = "stutter"   },
}
local NUM_PAGES = #PAGES

-- ---------------------------------------------------------------
-- runtime state
-- ---------------------------------------------------------------

local bobbins = {}
local state = {
  sel_bobbin = 1,
  page       = 1,                -- 1..NUM_PAGES
  frozen     = false,
  amp_in     = 0,
  rec_phase  = 0,
  drops      = {},
  k3_down_t  = nil,
}

local amp_poll, rec_phase_poll
local main_clock_id, redraw_clock_id

-- ---------------------------------------------------------------
-- engine drivers
-- ---------------------------------------------------------------

local function semitones_to_rate(st) return 2 ^ (st / 12) end

local function send_bobbin(i, key, val)
  bobbins[i][key] = val
  if     key == "weight"   then engine.bobbin_level(i, val)
  elseif key == "position" then engine.bobbin_position(i, val)
  elseif key == "twist"    then engine.bobbin_position_jit(i, val)
  elseif key == "tension"  then engine.bobbin_rate(i, semitones_to_rate(val))
  elseif key == "length"   then engine.bobbin_size(i, val)
  elseif key == "density"  then engine.bobbin_density(i, val)
  elseif key == "pan"      then engine.bobbin_pan(i, val)
  elseif key == "reverse"  then engine.bobbin_reverse(i, val)
  elseif key == "stutter"  then engine.bobbin_stutter(i, val)
  elseif key == "tilt"     then engine.bobbin_tilt(i, val)
  elseif key == "scatter"  then
    engine.bobbin_rate_jit(i, val * 0.5)
    engine.bobbin_pan_jit(i,  val)
    engine.bobbin_size_jit(i, val)
  end
end

local function bobbin_default()
  return {
    weight   = 0,
    tension  = 0,        -- semitones (-24..+24)
    position = 0.5,
    twist    = 0.0,
    length   = 0.10,
    density  = 12,
    scatter  = 0.0,
    pan      = 0.0,
    reverse  = 0.0,
    stutter  = 0.0,
    tilt     = 0.0,
  }
end

-- ---------------------------------------------------------------
-- polls
-- ---------------------------------------------------------------

local function on_amp_poll(a)   state.amp_in    = a end
local function on_phase_poll(p) state.rec_phase = p end

-- ---------------------------------------------------------------
-- drop fade
-- ---------------------------------------------------------------

local function update_drops()
  local now = util.time()
  for i, d in pairs(state.drops) do
    local f = math.min((now - d.start_t) / d.dur, 1.0)
    local w = d.from_w * (1 - f)
    send_bobbin(i, "weight", w)
    -- keep param value in sync so screen reflects fade
    params:set("b" .. i .. "_weight", w, true)
    if f >= 1.0 then state.drops[i] = nil end
  end
end

-- ---------------------------------------------------------------
-- main loop
-- ---------------------------------------------------------------

local function main_loop()
  while true do
    clock.sleep(0.05)
    update_drops()
  end
end

-- ---------------------------------------------------------------
-- params
-- ---------------------------------------------------------------

local function build_params()
  params:add_separator("yarn")

  params:add_control("record_level", "record level",
    controlspec.new(0, 1.5, "lin", 0.01, 0.85))
  params:set_action("record_level", function(v) engine.record_level(v) end)

  params:add_control("reverb_mix", "reverb mix",
    controlspec.new(0, 1, "lin", 0.01, 0.20))
  params:set_action("reverb_mix", function(v) audio.level_eng_rev(v) end)

  params:add_control("crush", "crush",
    controlspec.new(0, 1, "lin", 0.01, 0))
  params:set_action("crush", function(v) engine.crush(v) end)

  for i = 1, NUM_BOBBINS do
    params:add_separator("bobbin "..i)

    params:add_control("b"..i.."_weight", "weight",
      controlspec.new(0, 1, "lin", 0.01, 0))
    params:set_action("b"..i.."_weight", function(v) send_bobbin(i, "weight", v) end)

    params:add_control("b"..i.."_tension", "tension",
      controlspec.new(-24, 24, "lin", 1, 0, "st"))
    params:set_action("b"..i.."_tension", function(v) send_bobbin(i, "tension", v) end)

    params:add_control("b"..i.."_position", "position",
      controlspec.new(0, 1, "lin", 0.001, 0.5))
    params:set_action("b"..i.."_position", function(v) send_bobbin(i, "position", v) end)

    params:add_control("b"..i.."_length", "length",
      controlspec.new(0.001, 0.5, "exp", 0, 0.10, "s"))
    params:set_action("b"..i.."_length", function(v) send_bobbin(i, "length", v) end)

    params:add_control("b"..i.."_density", "density",
      controlspec.new(0.5, 50, "exp", 0, 12, "/s"))
    params:set_action("b"..i.."_density", function(v) send_bobbin(i, "density", v) end)

    params:add_control("b"..i.."_tilt", "tilt",
      controlspec.new(-1, 1, "lin", 0.01, 0))
    params:set_action("b"..i.."_tilt", function(v) send_bobbin(i, "tilt", v) end)

    params:add_control("b"..i.."_twist", "twist",
      controlspec.new(0, 1, "lin", 0.01, 0))
    params:set_action("b"..i.."_twist", function(v) send_bobbin(i, "twist", v) end)

    params:add_control("b"..i.."_scatter", "scatter",
      controlspec.new(0, 1, "lin", 0.01, 0))
    params:set_action("b"..i.."_scatter", function(v) send_bobbin(i, "scatter", v) end)

    params:add_control("b"..i.."_pan", "pan",
      controlspec.new(-1, 1, "lin", 0.01, 0))
    params:set_action("b"..i.."_pan", function(v) send_bobbin(i, "pan", v) end)

    params:add_control("b"..i.."_reverse", "reverse",
      controlspec.new(0, 1, "lin", 0.01, 0))
    params:set_action("b"..i.."_reverse", function(v) send_bobbin(i, "reverse", v) end)

    params:add_control("b"..i.."_stutter", "stutter",
      controlspec.new(0, 1, "lin", 0.01, 0))
    params:set_action("b"..i.."_stutter", function(v) send_bobbin(i, "stutter", v) end)
  end

  params:bang()
end

-- ---------------------------------------------------------------
-- screen
-- ---------------------------------------------------------------

local function fmt_param(key, val)
  if     key == "tension"  then
    return (val == 0) and "0 st" or string.format("%+d st", val)
  elseif key == "weight"   then return string.format("%.2f", val)
  elseif key == "position" then return string.format("%.2f", val)
  elseif key == "length"   then return (val < 0.01) and string.format("%dms", math.floor(val*1000)) or string.format("%.0fms", val*1000)
  elseif key == "density"  then return string.format("%.0f/s", val)
  elseif key == "twist"    then return string.format("%.2f", val)
  elseif key == "scatter"  then return string.format("%.2f", val)
  elseif key == "tilt"     then
    if val == 0 then return "neutral"
    elseif val > 0 then return string.format("+%.2f", val)
    else return string.format("%.2f", val) end
  elseif key == "pan"      then
    if val == 0 then return "C"
    elseif val < 0 then return string.format("L%.0f", val * -100)
    else return string.format("R%.0f", val * 100) end
  elseif key == "reverse"  then return string.format("%.2f", val)
  elseif key == "stutter"  then return string.format("%.2f", val)
  end
  return tostring(val)
end

function redraw()
  screen.clear()

  -- 6 bobbin rows: 8px each, top 48px
  for i = 1, NUM_BOBBINS do
    local y = (i - 1) * 8
    local b = bobbins[i]
    local sel = (i == state.sel_bobbin)

    -- selection mark + index
    if sel then
      screen.level(2)
      screen.rect(0, y, 128, 8)
      screen.fill()
    end
    screen.level(sel and 14 or 4)
    screen.move(2, y + 6)
    screen.text(tostring(i))

    -- weight bar
    local bar_w = math.floor(b.weight * 70)
    if bar_w > 0 then
      screen.level(b.weight > 0.05 and 12 or 5)
      screen.rect(10, y + 2, bar_w, 4)
      screen.fill()
    else
      screen.level(2)
      screen.rect(10, y + 2, 70, 4)
      screen.fill()
    end

    -- tension display
    screen.level(sel and 12 or 4)
    screen.move(86, y + 6)
    local tlabel = (b.tension == 0) and "0 st" or string.format("%+d st", b.tension)
    screen.text(tlabel)

    -- frozen indicator on the position dot when bobbin is being scrubbed
    screen.level(sel and 14 or 6)
    local px = 110 + math.floor(b.position * 16)
    screen.rect(px, y + 2, 1, 4)
    screen.fill()
  end

  -- page indicator (row 48-55)
  local page = PAGES[state.page]
  local b = bobbins[state.sel_bobbin]
  screen.level(10)
  screen.move(2, 54)
  screen.text("b" .. state.sel_bobbin .. "  " .. page.p1 .. " " .. fmt_param(page.p1, b[page.p1])
              .. "   " .. page.p2 .. " " .. fmt_param(page.p2, b[page.p2]))
  -- page number on right
  screen.level(4)
  screen.move(126, 54)
  screen.text_right(string.format("%d/%d", state.page, NUM_PAGES))

  -- bottom strip (row 57-63)
  screen.level(state.frozen and 4 or 14)
  screen.move(2, 62)
  screen.text(state.frozen and "FROZEN" or "REC")

  -- amp meter
  local amp_w = util.clamp(math.floor(state.amp_in * 200), 0, 60)
  screen.level(3)
  screen.rect(40, 60, 60, 1)
  screen.fill()
  screen.level(12)
  screen.rect(40, 60, amp_w, 1)
  screen.fill()

  -- rec head
  screen.level(3)
  screen.rect(40, 62, 60, 1)
  screen.fill()
  screen.level(state.frozen and 6 or 10)
  local ph = math.floor(state.rec_phase * 60)
  screen.rect(40 + ph, 61, 1, 3)
  screen.fill()

  -- crush indicator (small dot, brightness scales with crush amount)
  local crush_v = params:get("crush") or 0
  if crush_v > 0 then
    screen.level(util.clamp(math.floor(crush_v * 15), 1, 15))
    screen.rect(124, 60, 3, 3)
    screen.fill()
  end

  screen.update()
end

local function redraw_loop()
  while true do
    clock.sleep(1/15)
    redraw()
  end
end

-- ---------------------------------------------------------------
-- controls
-- ---------------------------------------------------------------

local function stitch_selected()
  local b = bobbins[state.sel_bobbin]
  engine.stitch(b.position, semitones_to_rate(b.tension), b.length, b.pan)
end

local function drop_selected()
  local i = state.sel_bobbin
  state.drops[i] = {
    start_t = util.time(),
    dur     = DROP_DUR,
    from_w  = bobbins[i].weight,
  }
end

local function toggle_freeze()
  state.frozen = not state.frozen
  engine.freeze(state.frozen and 1 or 0)
end

-- ---------------------------------------------------------------
-- norns hooks
-- ---------------------------------------------------------------

function init()
  for i = 1, NUM_BOBBINS do bobbins[i] = bobbin_default() end

  -- master limiter (safety) + reverb send
  audio.comp_mix(1.0)
  audio.comp_param("ratio", 6.0)
  audio.comp_param("threshold", -3.0)
  audio.comp_param("attack", 0.005)
  audio.comp_param("release", 0.10)
  audio.comp_on()
  audio.rev_on()
  audio.rev_param("rt60", 4.0)
  audio.rev_param("dry_level", 0.0)
  audio.rev_param("early_level", -6.0)
  audio.rev_param("tail_level", -8.0)

  build_params()

  amp_poll = poll.set("amp_in", on_amp_poll)
  amp_poll.time = 0.07
  amp_poll:start()

  rec_phase_poll = poll.set("rec_phase", on_phase_poll)
  rec_phase_poll.time = 0.10
  rec_phase_poll:start()

  main_clock_id   = clock.run(main_loop)
  redraw_clock_id = clock.run(redraw_loop)
end

function key(n, z)
  if n == 1 then
    if z == 1 then
      state.page = (state.page % NUM_PAGES) + 1
    end
    return
  end
  if n == 2 then
    if z == 1 then toggle_freeze() end
    return
  end
  if n == 3 then
    if z == 1 then
      state.k3_down_t = util.time()
    else
      local held = util.time() - (state.k3_down_t or util.time())
      state.k3_down_t = nil
      if held > LONG_PRESS then drop_selected() else stitch_selected() end
    end
    return
  end
end

function enc(n, d)
  if n == 1 then
    state.sel_bobbin = util.clamp(state.sel_bobbin + d, 1, NUM_BOBBINS)
    return
  end
  local p = PAGES[state.page]
  local key = (n == 2) and p.p1 or p.p2
  params:delta("b" .. state.sel_bobbin .. "_" .. key, d)
end

function cleanup()
  if amp_poll       then amp_poll:stop()       end
  if rec_phase_poll then rec_phase_poll:stop() end
  if main_clock_id   then clock.cancel(main_clock_id)   end
  if redraw_clock_id then clock.cancel(redraw_clock_id) end
end

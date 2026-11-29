--- === Zeg ===
---
--- Dictation with zeg: a hotkey starts `zeg listen`,
--- and pressing it again stops it, runs `zeg finish`
--- and pastes the text into the window that was focused at the start.
---
--- All the logic is in the zeg binary; this Spoon only runs it.

local obj = {}
obj.__index = obj

obj.name = "Zeg"
obj.version = "0.1"
obj.author = "Sahid Velji"
obj.homepage = "https://github.com/sahidvelji/zeg"
obj.license = "MIT - https://opensource.org/licenses/MIT"

--- Zeg.binary
--- Variable
--- The path to the zeg binary.
--- If nil, the first dictation looks up `zeg` on the login shell's PATH.
obj.binary = nil

-- "idle", "recording" or "finishing".
local state = "idle"
local task = nil
local window = nil
local app = ""
local startedAt = 0

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function showError(stderr, fallback)
  local message = trim(stderr or "")
  if message == "" then
    message = fallback
  end
  hs.alert.show("zeg: " .. message, 5)
end

local function binary()
  if obj.binary == nil then
    -- The interactive login shell may print escape codes, such as one
    -- setting the cursor shape, before the path, so keep only the path.
    local output, ok = hs.execute("command -v zeg", true)
    if ok then
      obj.binary = output:match("(/%S+)%s*$")
    end
  end
  return obj.binary
end

local function paste(text)
  hs.pasteboard.setContents(text)
  local delay = 0
  if window ~= nil and window ~= hs.window.focusedWindow() then
    window:focus()
    -- Give the window time to take focus before the keystroke.
    delay = 0.1
  end
  hs.timer.doAfter(delay, function()
    hs.eventtap.keyStroke({ "cmd" }, "v")
  end)
end

local function finish(listenOutput, duration)
  state = "finishing"
  local args = { "finish", "--json", "--app", app, "--duration", string.format("%.1f", duration) }
  task = hs.task.new(obj.binary, function(exitCode, stdout, stderr)
    state = "idle"
    task = nil
    -- On a mistake in the config or a rule file,
    -- zeg finish still prints the text unchanged, so paste it anyway.
    if exitCode ~= 0 then
      showError(stderr, "finish failed with status " .. exitCode)
    end
    if stdout ~= "" then
      paste(stdout)
    end
  end, args)
  task:start()
  task:setInput(listenOutput)
  task:closeInput()
end

local function start()
  local path = binary()
  if path == nil then
    hs.alert.show("zeg: can't find the zeg binary; set spoon.Zeg.binary", 5)
    return
  end
  window = hs.window.focusedWindow()
  local frontmost = hs.application.frontmostApplication()
  app = (frontmost and frontmost:bundleID()) or ""
  startedAt = hs.timer.secondsSinceEpoch()
  state = "recording"
  task = hs.task.new(path, function(exitCode, stdout, stderr)
    local duration = hs.timer.secondsSinceEpoch() - startedAt
    if exitCode ~= 0 then
      state = "idle"
      task = nil
      showError(stderr, "listen failed with status " .. exitCode)
    elseif stdout == "" then
      -- Nothing was heard.
      state = "idle"
      task = nil
    else
      finish(stdout, duration)
    end
  end, { "listen", "--json" })
  if not task:start() then
    state = "idle"
    task = nil
    hs.alert.show("zeg: can't run " .. path, 5)
  end
end

--- Zeg:toggle()
--- Method
--- Starts a dictation, or stops the current one and pastes its text.
--- Does nothing while the previous dictation is being finished.
function obj:toggle()
  if state == "idle" then
    start()
  elseif state == "recording" then
    -- SIGINT makes zeg listen print what it heard and exit.
    task:interrupt()
  end
  return self
end

--- Zeg:bindHotkeys(mapping)
--- Method
--- Binds hotkeys for Zeg.
---
--- Parameters:
---  * mapping - A table with the key `toggle`, which starts and stops a dictation,
---    such as `{ toggle = { { "ctrl", "shift" }, "d" } }`
function obj:bindHotkeys(mapping)
  hs.spoons.bindHotkeysToSpec({
    toggle = function()
      self:toggle()
    end,
  }, mapping)
  return self
end

return obj

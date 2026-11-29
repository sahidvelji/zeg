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

-- "idle", "recording", "stopping" (SIGINT sent, waiting for zeg listen
-- to print what it heard) or "finishing" (zeg finish is running).
local state = "idle"
local task = nil
local window = nil
local app = ""
local startedAt = 0
local duration = 0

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
  -- Without Accessibility access, macOS drops the keystroke silently.
  if not hs.accessibilityState() then
    hs.alert.show("zeg: copied; press Cmd-V, and give Hammerspoon Accessibility access to paste", 5)
    return
  end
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

local function finish(listenOutput)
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
  -- Input given before start is written to stdin, which is then closed;
  -- a task started without input gets its stdin closed at launch.
  task:setInput(listenOutput)
  if not task:start() then
    state = "idle"
    task = nil
    hs.alert.show("zeg: can't run " .. obj.binary, 5)
  end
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
  -- hs.task reads a pipe only once the task exits, and a long dictation's
  -- JSON can outgrow the pipe and block zeg listen, while a streaming
  -- callback can deliver the last output after the task has ended.
  -- So zeg listen writes to a file, created readable by the user alone,
  -- and the shell execs it so that SIGINT reaches zeg itself.
  local output = os.tmpname()
  task = hs.task.new("/bin/sh", function(exitCode, _, stderr)
    local file = io.open(output, "r")
    local stdout = file and file:read("a") or ""
    if file then
      file:close()
    end
    os.remove(output)
    if exitCode ~= 0 then
      state = "idle"
      task = nil
      showError(stderr, "listen failed with status " .. exitCode)
    elseif stdout == "" then
      -- Nothing was heard.
      state = "idle"
      task = nil
    else
      finish(stdout)
    end
  end, { "-c", 'exec "$0" listen --json > "$1"', path, output })
  if not task:start() then
    state = "idle"
    task = nil
    hs.alert.show("zeg: can't run " .. path, 5)
  end
end

--- Zeg:toggle()
--- Method
--- Starts a dictation, or stops the current one and pastes its text.
--- Does nothing while the previous dictation is being stopped or finished.
function obj:toggle()
  if state == "idle" then
    start()
  elseif state == "recording" then
    -- One SIGINT makes zeg listen print what it heard and exit;
    -- a second would lose the text, so later presses are ignored.
    state = "stopping"
    duration = hs.timer.secondsSinceEpoch() - startedAt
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

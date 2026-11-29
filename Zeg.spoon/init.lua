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

--- Zeg.history
--- Variable
--- The history file, read by the paste-again hotkey after Hammerspoon restarts.
--- Set it to match `history` in zeg's config if that is changed.
obj.history = os.getenv("HOME") .. "/.local/share/zeg/history.jsonl"

-- "idle", "recording", "stopping" (SIGINT sent, waiting for zeg listen
-- to print what it heard) or "finishing" (zeg finish is running).
local state = "idle"
local task = nil
local cancelled = false
local window = nil
local app = ""
local startedAt = 0
local duration = 0
-- The last text pasted, for the paste-again hotkey.
local lastText = nil
local pill = nil
local pillTimer = nil
-- Ends zeg listen if it hasn't exited soon after SIGINT.
local stopTimer = nil
local stopTimedOut = false
local escape = nil
-- What the clipboard held before a paste, until the restore timer puts it back.
local savedClipboard = nil
local restoreTimer = nil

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

-- Shows the pill grey while zeg listen starts, then red with the time
-- since the microphone's audio began reaching the speech engine,
-- which zeg signals by creating the file at readyPath.
local function showPill(readyPath)
  local screen = hs.screen.mainScreen():frame()
  local width, height = 96, 32
  pill = hs.canvas.new({
    x = screen.x + (screen.w - width) / 2,
    y = screen.y + 8,
    w = width,
    h = height,
  })
  pill:level(hs.canvas.windowLevels.overlay)
  pill:behavior({ "canJoinAllSpaces", "stationary" })
  pill:appendElements({
    type = "rectangle",
    action = "fill",
    fillColor = { white = 0, alpha = 0.75 },
    roundedRectRadii = { xRadius = height / 2, yRadius = height / 2 },
  }, {
    type = "circle",
    action = "fill",
    fillColor = { white = 0.6 },
    center = { x = height / 2, y = height / 2 },
    radius = 5,
  }, {
    type = "text",
    text = "…",
    textColor = { white = 1 },
    textFont = "Menlo",
    textSize = 15,
    frame = { x = height - 4, y = 6, w = width - height, h = height - 12 },
  })
  pill:show()
  pillTimer = hs.timer.doEvery(0.05, function()
    if hs.fs.attributes(readyPath) == nil then
      return
    end
    os.remove(readyPath)
    pillTimer:stop()
    local readyAt = hs.timer.secondsSinceEpoch()
    pill[2].fillColor = { red = 1, green = 0.23, blue = 0.19 }
    pill[3].text = "0:00"
    pillTimer = hs.timer.doEvery(1, function()
      local seconds = math.floor(hs.timer.secondsSinceEpoch() - readyAt)
      pill[3].text = string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
    end)
  end)
end

local function hidePill()
  if pillTimer ~= nil then
    pillTimer:stop()
    pillTimer = nil
  end
  if pill ~= nil then
    pill:delete()
    pill = nil
  end
end

-- Pastes text with the clipboard and Cmd-V, then puts back what the
-- clipboard held. With refocus, it first focuses the window that was
-- focused when the dictation started.
local function paste(text, refocus)
  lastText = text
  -- A paste while an earlier restore is pending would save the earlier
  -- dictation, so keep the clipboard saved before the first one.
  if restoreTimer ~= nil then
    restoreTimer:stop()
    restoreTimer = nil
  else
    savedClipboard = hs.pasteboard.readAllData()
  end
  hs.pasteboard.setContents(text)
  -- Without Accessibility access, macOS drops the keystroke silently.
  if not hs.accessibilityState() then
    hs.alert.show("zeg: copied; press Cmd-V, and give Hammerspoon Accessibility access to paste", 5)
    return
  end
  local delay = 0
  if refocus and window ~= nil and window ~= hs.window.focusedWindow() then
    window:focus()
    -- Give the window time to take focus before the keystroke.
    delay = 0.1
  end
  hs.timer.doAfter(delay, function()
    hs.eventtap.keyStroke({ "cmd" }, "v")
    local pasted = hs.pasteboard.changeCount()
    -- Apps read the clipboard after the keystroke arrives, some slowly,
    -- and restoring too soon would paste the old contents, so wait a
    -- second; leave the clipboard alone if something else has copied since.
    restoreTimer = hs.timer.doAfter(1, function()
      restoreTimer = nil
      if hs.pasteboard.changeCount() == pasted then
        hs.pasteboard.writeAllData(savedClipboard)
      end
      savedClipboard = nil
    end)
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
      paste(stdout, true)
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

-- Ends recording: hides the pill and gives Escape back to other apps.
local function stopRecording()
  hidePill()
  escape:disable()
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
  cancelled = false
  stopTimedOut = false
  state = "recording"
  -- hs.task reads a pipe only once the task exits, and a long dictation's
  -- JSON can outgrow the pipe and block zeg listen, while a streaming
  -- callback can deliver the last output after the task has ended.
  -- So zeg listen writes to a file, created readable by the user alone.
  -- The shell execs zeg, so zeg takes the shell's place as Hammerspoon's
  -- child: SIGINT reaches zeg itself, and zeg exits if Hammerspoon does.
  -- Reloading Hammerspoon's config garbage-collects the task, which sends
  -- it SIGTERM, so the microphone never stays on.
  local output = os.tmpname()
  local readyPath = output .. ".ready"
  task = hs.task.new("/bin/sh", function(exitCode, _, stderr)
    stopRecording()
    os.remove(readyPath)
    if stopTimer ~= nil then
      stopTimer:stop()
      stopTimer = nil
    end
    local file = io.open(output, "r")
    local stdout = file and file:read("a") or ""
    if file then
      file:close()
    end
    os.remove(output)
    -- Paste unless the dictation was cancelled, failed or heard nothing.
    if not cancelled and exitCode == 0 and stdout ~= "" then
      finish(stdout)
      return
    end
    state = "idle"
    task = nil
    if stopTimedOut then
      hs.alert.show("zeg: listen didn't stop, so the dictation was lost", 5)
    elseif not cancelled and exitCode ~= 0 then
      showError(stderr, "listen failed with status " .. exitCode)
    end
  end, { "-c", 'exec "$0" listen --json --ready-file "$2" > "$1"', path, output, readyPath })
  if not task:start() then
    state = "idle"
    task = nil
    os.remove(output)
    hs.alert.show("zeg: can't run " .. path, 5)
    return
  end
  showPill(readyPath)
  escape:enable()
end

-- Escape while recording: SIGTERM ends zeg listen at once, losing the
-- text, so nothing is pasted or saved.
escape = hs.hotkey.new({}, "escape", function()
  if state == "recording" then
    cancelled = true
    stopRecording()
    task:terminate()
  end
end)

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
    stopRecording()
    task:interrupt()
    -- zeg listen normally exits within a second or two of SIGINT;
    -- if it hangs, end it rather than leave the Spoon stuck.
    local stopping = task
    stopTimer = hs.timer.doAfter(10, function()
      stopTimer = nil
      if task == stopping and state == "stopping" then
        stopTimedOut = true
        task:terminate()
      end
    end)
  end
  return self
end

--- Zeg:pasteAgain()
--- Method
--- Pastes the last dictation again into the focused window.
--- After Hammerspoon restarts, the last dictation comes from the history file.
function obj:pasteAgain()
  local text = lastText
  if text == nil then
    local line = hs.execute("/usr/bin/tail -n 1 '" .. obj.history:gsub("'", "'\\''") .. "'")
    local record = line ~= "" and hs.json.decode(line) or nil
    text = record and record.final
  end
  if text == nil or text == "" then
    hs.alert.show("zeg: no dictation to paste", 2)
    return self
  end
  paste(text, false)
  return self
end

--- Zeg:bindHotkeys(mapping)
--- Method
--- Binds hotkeys for Zeg.
---
--- Parameters:
---  * mapping - A table with these keys, each optional:
---    * `toggle`: starts and stops a dictation
---    * `pasteAgain`: pastes the last dictation again
---
---    For example, `{ toggle = { { "ctrl", "shift" }, "d" }, pasteAgain = { { "ctrl", "shift" }, "v" } }`.
function obj:bindHotkeys(mapping)
  hs.spoons.bindHotkeysToSpec({
    toggle = function()
      self:toggle()
    end,
    pasteAgain = function()
      self:pasteAgain()
    end,
  }, mapping)
  return self
end

return obj

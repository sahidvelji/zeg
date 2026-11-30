--- === Zeg ===
---
--- Dictation with zeg: a hotkey starts `zeg listen --finish`,
--- and pressing it again stops it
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

-- "idle", "recording" or "stopping" (SIGINT sent, waiting for zeg listen
-- to finish the dictation and print it).
local state = "idle"
local task = nil
local cancelled = false
local window = nil
-- The last text pasted, for the paste-again hotkey.
local lastText = nil
local pill = nil
local pillTimer = nil
local escape = nil
-- What the clipboard held before a paste, until the restore timer puts it back.
local savedClipboard = nil
local restoreTimer = nil

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function showError(stderr, fallback)
  local message = trim(stderr or ""):gsub("^zeg: ", "")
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
-- which zeg signals by creating the file at readyPath. The file names
-- the microphone recording when none of the configured ones is, and the
-- pill widens to warn with that name.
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
    local file = io.open(readyPath, "r")
    local microphone = file and file:read("a") or ""
    if file then
      file:close()
    end
    os.remove(readyPath)
    pillTimer:stop()
    local suffix = microphone ~= "" and ("  ⚠ " .. microphone) or ""
    if suffix ~= "" then
      local size = hs.drawing.getTextDrawingSize("0:00" .. suffix, { font = "Menlo", size = 15 })
      local frame = pill:frame()
      -- The measured width can be a few points short, and wrapped text is hidden.
      local extra = math.max(0, size.w + 12 - pill[3].frame.w)
      pill:frame({ x = frame.x - extra / 2, y = frame.y, w = frame.w + extra, h = frame.h })
      pill[3].frame = { x = height - 4, y = 6, w = width - height + extra, h = height - 12 }
    end
    local readyAt = hs.timer.secondsSinceEpoch()
    pill[2].fillColor = { red = 1, green = 0.23, blue = 0.19 }
    pill[3].text = "0:00" .. suffix
    pillTimer = hs.timer.doEvery(1, function()
      local seconds = math.floor(hs.timer.secondsSinceEpoch() - readyAt)
      pill[3].text = string.format("%d:%02d", math.floor(seconds / 60), seconds % 60) .. suffix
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

-- Ends recording: hides the pill and gives Escape back to other apps.
local function stopRecording()
  hidePill()
  escape:disable()
end

-- Ends recording of a dictation zeg will clean up: the pill stays,
-- grey, until zeg prints the text.
local function showFinishing()
  escape:disable()
  if pillTimer ~= nil then
    pillTimer:stop()
    pillTimer = nil
  end
  if pill ~= nil then
    pill[2].fillColor = { white = 0.6 }
    -- Small enough to fit the pill's width.
    pill[3].textSize = 11
    pill[3].text = "finishing"
  end
end

-- The login shell's PATH, looked up once (false if that failed),
-- so zeg finds a cleanup command such as claude
-- that is installed where Hammerspoon's PATH doesn't reach.
local shellPath = nil
local function loginPath()
  if shellPath == nil then
    -- Keep only the last line, after any escape codes the shell prints.
    local output, ok = hs.execute("printenv PATH", true)
    shellPath = ok and output:match("(/[^\r\n]*)%s*$") or false
  end
  return shellPath or nil
end

-- Whether the current dictation is cleaned up before pasting.
local cleaning = false

-- Starts a dictation; with cleanup, zeg cleans up the text before printing it.
local function start(cleanup)
  local path = binary()
  if path == nil then
    hs.alert.show("zeg: can't find the zeg binary; set spoon.Zeg.binary", 5)
    return
  end
  window = hs.window.focusedWindow()
  local frontmost = hs.application.frontmostApplication()
  local app = (frontmost and frontmost:bundleID()) or ""
  cancelled = false
  cleaning = cleanup
  state = "recording"
  -- hs.task reads a pipe only once the task exits, and a long dictation
  -- can outgrow the pipe and block zeg listen, while a streaming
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
    local file = io.open(output, "r")
    local stdout = file and file:read("a") or ""
    if file then
      file:close()
    end
    os.remove(output)
    state = "idle"
    task = nil
    if cancelled then
      return
    end
    if exitCode ~= 0 then
      showError(stderr, "listen failed with status " .. exitCode)
    else
      -- Such as a cleanup that failed, so the text is pasted uncleaned;
      -- other stderr, such as the cleanup command's own, is left out,
      -- and so is a missing microphone, which the pill already showed.
      local warnings = {}
      for line in (stderr or ""):gmatch("[^\n]+") do
        if line:find("^warning: ") and not line:find("^warning: none of the microphones") then
          table.insert(warnings, line)
        end
      end
      if #warnings > 0 then
        hs.alert.show("zeg: " .. table.concat(warnings, "\n"), 5)
      end
    end
    -- On a mistake in a rule file, zeg still prints the text unchanged,
    -- so paste whatever it printed.
    if stdout ~= "" then
      paste(stdout, true)
    end
  end, {
    "-c",
    'exec "$0" listen --finish' .. (cleanup and " --cleanup" or "") .. ' --app "$3" --ready-file "$2" > "$1"',
    path,
    output,
    readyPath,
    app,
  })
  if cleanup and loginPath() then
    local environment = task:environment()
    environment.PATH = loginPath()
    task:setEnvironment(environment)
  end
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

-- Starts a dictation, or stops the current one, however it was started.
local function press(cleanup)
  if state == "idle" then
    start(cleanup)
  elseif state == "recording" then
    -- One SIGINT makes zeg listen finish the dictation and print it;
    -- a second would lose the text, so later presses are ignored.
    -- zeg exits by itself if finishing hangs, so the Spoon never stays stuck.
    state = "stopping"
    if cleaning then
      showFinishing()
    else
      stopRecording()
    end
    task:interrupt()
  end
end

--- Zeg:toggle()
--- Method
--- Starts a dictation, or stops the current one and pastes its text.
--- Does nothing while the previous dictation is being stopped.
function obj:toggle()
  press(false)
  return self
end

--- Zeg:cleanup()
--- Method
--- Starts a dictation whose text zeg cleans up with its cleanup_command
--- before it is pasted, or stops the current one like `toggle`.
function obj:cleanup()
  press(true)
  return self
end

--- Zeg:pasteAgain()
--- Method
--- Pastes the last dictation since Hammerspoon started again into the focused window.
function obj:pasteAgain()
  if lastText == nil then
    hs.alert.show("zeg: no dictation to paste", 2)
    return self
  end
  paste(lastText, false)
  return self
end

--- Zeg:bindHotkeys(mapping)
--- Method
--- Binds hotkeys for Zeg.
---
--- Parameters:
---  * mapping - A table with these keys, each optional:
---    * `toggle`: starts and stops a dictation
---    * `cleanup`: starts a dictation that is cleaned up before pasting, or stops one
---    * `pasteAgain`: pastes the last dictation again
---
---    For example, `{ toggle = { { "ctrl", "shift" }, "d" }, pasteAgain = { { "ctrl", "shift" }, "v" } }`.
function obj:bindHotkeys(mapping)
  hs.spoons.bindHotkeysToSpec({
    toggle = function()
      self:toggle()
    end,
    cleanup = function()
      self:cleanup()
    end,
    pasteAgain = function()
      self:pasteAgain()
    end,
  }, mapping)
  return self
end

return obj

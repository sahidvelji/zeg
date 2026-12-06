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

-- Errors also go to the Hammerspoon console, since an alert is gone in seconds.
-- Only errors: the transcript is never logged.
local log = hs.logger.new("Zeg")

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

local function showError(message)
  log.e(message)
  hs.alert.show("zeg: " .. message, 5)
end

-- Logs zeg's exit status and all of its stderr, and shows the stderr.
local function showListenError(exitCode, stderr)
  local details = trim(stderr or "")
  log.ef("zeg listen exited with status %d%s", exitCode, details ~= "" and (": " .. details) or "")
  local message = details:gsub("^zeg: ", "")
  if message == "" then
    message = "listen failed with status " .. exitCode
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

-- The pill's dot: grey while zeg starts and finishes, red while recording.
local dotColours = { grey = { white = 0.6 }, red = { red = 1, green = 0.23, blue = 0.19 } }
local dot = nil

local function setDot(colour)
  dot = colour
  pill[2].fillColor = dotColours[colour]
end

-- The width the pill's text needs to stay on one line.
local function textWidth(text)
  local size = hs.drawing.getTextDrawingSize(text, { font = "Menlo", size = 15 })
  -- The measured width can be a few points short, and wrapped text is hidden.
  return size.w + 12
end

-- Widens the pill, keeping it centred, so its text fits on one line.
local function fitPill(text)
  local textFrame = pill[3].frame
  local extra = math.max(0, textWidth(text) - textFrame.w)
  if extra == 0 then
    return
  end
  local frame = pill:frame()
  pill:frame({ x = frame.x - extra / 2, y = frame.y, w = frame.w + extra, h = frame.h })
  pill[3].frame = { x = textFrame.x, y = textFrame.y, w = textFrame.w + extra, h = textFrame.h }
end

-- Sets the pill's text, widening the pill first if the text needs it.
local function setPillText(text)
  fitPill(text)
  pill[3].text = text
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
    fillColor = dotColours.grey,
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
  dot = "grey"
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
    local readyAt = hs.timer.secondsSinceEpoch()
    setDot("red")
    setPillText("0:00" .. suffix)
    pillTimer = hs.timer.doEvery(1, function()
      local seconds = math.floor(hs.timer.secondsSinceEpoch() - readyAt)
      setPillText(string.format("%d:%02d", math.floor(seconds / 60), seconds % 60) .. suffix)
    end)
  end)
end

-- Turns the pill grey with a label, such as "transcribing", for the wait
-- between stopping the recording and zeg listen exiting.
local function showPillWaiting(label)
  if pill == nil then
    return
  end
  if pillTimer ~= nil then
    pillTimer:stop()
    pillTimer = nil
  end
  setDot("grey")
  setPillText(label)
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

-- Ends the dictation's feedback: hides the pill and gives Escape back to other apps.
local function dismiss()
  hidePill()
  escape:disable()
end

local function start()
  local path = binary()
  if path == nil then
    showError("can't find the zeg binary; set spoon.Zeg.binary")
    return
  end
  window = hs.window.focusedWindow()
  local frontmost = hs.application.frontmostApplication()
  local app = (frontmost and frontmost:bundleID()) or ""
  cancelled = false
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
    dismiss()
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
      showListenError(exitCode, stderr)
    end
    -- On a mistake in a rule file, zeg still prints the text unchanged,
    -- so paste whatever it printed.
    if stdout ~= "" then
      paste(stdout, true)
    elseif exitCode == 0 then
      -- Tells silence apart from a paste into the wrong window.
      hs.alert.show("zeg: no speech captured", 2)
    end
  end, {
    "-c",
    'exec "$0" listen --finish --app "$3" --ready-file "$2" > "$1"',
    path,
    output,
    readyPath,
    app,
  })
  if not task:start() then
    state = "idle"
    task = nil
    os.remove(output)
    showError("can't run " .. path)
    return
  end
  showPill(readyPath)
  escape:enable()
end

-- Escape while recording or finishing: SIGTERM ends zeg listen at once.
-- Escape cancels: nothing is pasted, and while recording nothing is saved
-- either. Once you've stopped, zeg may already have saved the dictation to
-- history. Until the task exits, the toggle hotkey is ignored.
escape = hs.hotkey.new({}, "escape", function()
  if state ~= "idle" then
    cancelled = true
    state = "stopping"
    dismiss()
    task:terminate()
  end
end)

--- Zeg:toggle()
--- Method
--- Starts a dictation, or stops the current one and pastes its text.
--- Does nothing while the previous dictation is being stopped.
function obj:toggle()
  if state == "idle" then
    start()
  elseif state == "recording" then
    -- One SIGINT makes zeg listen finish the dictation and print it;
    -- a second would lose the text, so later presses are ignored.
    -- zeg exits by itself if finishing hangs, so the Spoon never stays stuck.
    state = "stopping"
    showPillWaiting("transcribing")
    task:interrupt()
  end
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

--- Zeg:status() -> table
--- Method
--- Describes the current dictation, for checking the Spoon from a script.
---
--- Returns:
---  * A table with `state` ("idle", "recording" or "stopping"),
---    `cancelled` (whether Escape cancelled the last dictation),
---    `restoringClipboard` (whether a paste's clipboard restore is pending)
---    and, while the pill shows, `pill`: its `text`, its dot's `colour`
---    ("grey" or "red") and `fits` (whether the text fits on one line).
function obj:status()
  local status = { state = state, cancelled = cancelled, restoringClipboard = restoreTimer ~= nil }
  if pill ~= nil then
    local text = pill[3].text
    status.pill = { text = text, colour = dot, fits = textWidth(text) <= pill[3].frame.w }
  end
  return status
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

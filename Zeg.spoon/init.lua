--- === Zeg ===
---
--- Dictation with zeg: a hotkey starts `zeg listen --finish`,
--- and pressing it again stops it
--- and pastes the text into the window that was focused at the start.
--- With `engine = "devin"` in zeg's config, the hotkey drives the Devin
--- desktop app's dictation instead and passes its text to `zeg finish`.
---
--- All the logic is in the zeg binary; this Spoon only runs it and drives Devin.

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

--- Zeg.devinApp
--- Variable
--- The name of the Devin desktop app, as the menu bar shows it, for `engine = "devin"`.
obj.devinApp = "Devin"

-- Errors also go to the Hammerspoon console, since an alert is gone in seconds.
-- Only errors: the transcript is never logged.
local log = hs.logger.new("Zeg")

-- "idle", "starting" (bringing Devin to the front), "recording" or
-- "stopping" (SIGINT sent, waiting for zeg listen to finish the dictation
-- and print it, or stopping Devin and collecting its text).
local state = "idle"
-- The engine of the current dictation: "speechtranscriber" or "devin".
local engine = nil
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

-- Logs a zeg command's exit status and all of its stderr, and shows the stderr.
local function showZegError(command, exitCode, stderr)
  local details = trim(stderr or "")
  log.ef("zeg %s exited with status %d%s", command, exitCode, details ~= "" and (": " .. details) or "")
  local message = details:gsub("^zeg: ", "")
  if message == "" then
    message = command .. " failed with status " .. exitCode
  end
  hs.alert.show("zeg: " .. message, 5)
end

local function shellQuote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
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

-- Shows the pill with a grey dot.
local function createPill()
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
end

-- Turns the pill's dot red and shows the time since now, each second.
-- With limit, the time counts down over the last 10 seconds before it.
local function startClock(suffix, limit)
  local startedAt = hs.timer.secondsSinceEpoch()
  local function text()
    local seconds = math.floor(hs.timer.secondsSinceEpoch() - startedAt)
    local clock = string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
    if limit ~= nil and limit - seconds <= 10 then
      clock = clock .. string.format("  stops in %d", math.max(0, limit - seconds))
    end
    return clock .. suffix
  end
  setDot("red")
  setPillText(text())
  pillTimer = hs.timer.doEvery(1, function()
    setPillText(text())
  end)
end

-- Shows the pill grey while zeg listen starts, then red with the time
-- since the microphone's audio began reaching the speech engine,
-- which zeg signals by creating the file at readyPath. The file names
-- the microphone recording when none of the configured ones is, and the
-- pill widens to warn with that name.
local function showPill(readyPath)
  createPill()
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
    startClock(microphone ~= "" and ("  ⚠ " .. microphone) or "")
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

-- Saves what the clipboard holds, for a paste to put back.
local function saveClipboard()
  -- A paste while an earlier restore is pending would save the earlier
  -- dictation, so keep the clipboard saved before the first one.
  if restoreTimer ~= nil then
    restoreTimer:stop()
    restoreTimer = nil
  else
    savedClipboard = hs.pasteboard.readAllData()
  end
end

-- Puts back the clipboard saveClipboard saved, when nothing is pasted.
local function restoreClipboard()
  if savedClipboard ~= nil then
    hs.pasteboard.writeAllData(savedClipboard)
    savedClipboard = nil
  end
end

-- Pastes text with the clipboard and Cmd-V, then puts back what the
-- clipboard held, or what saveClipboard saved when saved is true.
-- With refocus, it first focuses the window that was focused when the
-- dictation started.
local function paste(text, refocus, saved)
  lastText = text
  if not saved then
    saveClipboard()
  end
  hs.pasteboard.setContents(text)
  -- Without Accessibility access, macOS drops the keystroke silently.
  if not hs.accessibilityState() then
    hs.alert.show("zeg: copied; press Cmd-V, and give Hammerspoon Accessibility access to paste", 5)
    savedClipboard = nil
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

local function startListen(path, app)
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
      showZegError("listen", exitCode, stderr)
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

-- Devin's dictation: the key that starts and stops it, how long it records
-- before stopping by itself, how long its last words take to arrive after
-- that, and how long to wait for its text once stopped: transcribing a
-- full minute of speech can take well over 15 seconds.
local devinToggle = { { "cmd", "shift" }, "m" }
local devinLimit = 60
local devinGrace = 1
local devinTextTimeout = 90
-- The timer of the step in progress: waiting for Devin to come to the
-- front, for the recording limit, or for Devin's text.
local devinTimer = nil
local devinStartedAt = nil
-- Whether the Spoon is copying Devin's text, with the clipboard saved.
local collecting = false
local zegPath = nil
local targetApp = nil

local function stopDevinTimer()
  if devinTimer ~= nil then
    devinTimer:stop()
    devinTimer = nil
  end
end

-- Presses a key in the frontmost app, briefly, so probing doesn't stall Hammerspoon.
local function press(modifiers, key)
  hs.eventtap.keyStroke(modifiers, key, 20000)
end

-- Whether Devin is in front with a window, so keystrokes reach it and
-- no other app.
local function devinInFront()
  local front = hs.application.frontmostApplication()
  return front ~= nil and front:name() == obj.devinApp and front:focusedWindow() ~= nil
end

-- Clears Devin's input, unless another app has come to the front.
local function clearDevinInput()
  if devinInFront() then
    press({ "cmd" }, "a")
    press({}, "delete")
  end
end

-- Ends a Devin dictation, putting the clipboard back if its text was
-- being copied, and focuses the window focused at the start.
local function endDevin()
  stopDevinTimer()
  if collecting then
    restoreClipboard()
    collecting = false
  end
  dismiss()
  state = "idle"
  if window ~= nil then
    window:focus()
  end
end

-- Opens or activates Devin, waiting up to 3 seconds for its first window
-- when it has to launch, then calls onFront once Devin has stayed in front
-- with a window for 0.1 seconds. Shows an error and ends the dictation if
-- Devin can't open or isn't in front within 5 seconds.
local function focusDevin(onFront)
  stopDevinTimer()
  if hs.application.open(obj.devinApp, 3, true) == nil then
    endDevin()
    showError("can't open " .. obj.devinApp .. "; set spoon.Zeg.devinApp")
    return
  end
  local deadline = hs.timer.secondsSinceEpoch() + 5
  local ticksInFront = 0
  devinTimer = hs.timer.doEvery(0.05, function()
    ticksInFront = devinInFront() and ticksInFront + 1 or 0
    if ticksInFront >= 2 then
      stopDevinTimer()
      onFront()
    elseif hs.timer.secondsSinceEpoch() > deadline then
      endDevin()
      showError("can't bring " .. obj.devinApp .. " to the front")
    end
  end)
end

-- Pipes Devin's text through zeg finish, then pastes what it prints into
-- the window focused at the start.
local function finishDevin(text, duration)
  local arguments = { "finish", "--engine", "devin", "--app", targetApp, "--duration", string.format("%.1f", duration) }
  task = hs.task.new(zegPath, function(exitCode, stdout, stderr)
    task = nil
    endDevin()
    if exitCode ~= 0 then
      showZegError("finish", exitCode, stderr)
    end
    -- On a mistake in a rule file, zeg still prints the text unchanged.
    if stdout ~= "" then
      paste(stdout, true, true)
    else
      restoreClipboard()
    end
  end, arguments)
  -- Queue the text before start: on a task without a streaming callback,
  -- start closes stdin when no input is queued, and hs.task closes it
  -- itself once the text is written.
  task:setInput(text)
  if not task:start() then
    task = nil
    restoreClipboard()
    endDevin()
    showError("can't run " .. zegPath)
  end
end

-- Copies Devin's text out of its input with Cmd-A and Cmd-C every 0.2 seconds.
-- Its text appears whole a moment after it stops, so the first copy with
-- text is complete. An empty input copies nothing, leaving the clipboard
-- as it was, so only a copy since collecting began counts.
local function collectDevin(duration)
  saveClipboard()
  collecting = true
  local copied = hs.pasteboard.changeCount()
  local deadline = hs.timer.secondsSinceEpoch() + devinTextTimeout
  devinTimer = hs.timer.doEvery(0.2, function()
    local text = hs.pasteboard.changeCount() ~= copied and hs.pasteboard.getContents() or nil
    if text ~= nil and trim(text) ~= "" then
      stopDevinTimer()
      collecting = false
      clearDevinInput()
      finishDevin(text, duration)
    elseif hs.timer.secondsSinceEpoch() > deadline then
      endDevin()
      showError('Devin returned no text; set engine = "speechtranscriber" in zeg\'s config to dictate on this Mac')
    elseif not devinInFront() then
      -- Cmd-A and Cmd-C would copy another app's contents.
      endDevin()
      showError(obj.devinApp .. " left the front before its text arrived; nothing was pasted")
    else
      press({ "cmd" }, "a")
      press({ "cmd" }, "c")
    end
  end)
end

-- Whether Devin has stopped by itself at its recording limit.
local function devinStoppedItself()
  return hs.timer.secondsSinceEpoch() - devinStartedAt >= devinLimit
end

-- Starts Devin's dictation after clearing its input, which also discards
-- anything typed there.
local function startDevin(path, app)
  zegPath, targetApp = path, app
  state = "starting"
  createPill()
  escape:enable()
  focusDevin(function()
    clearDevinInput()
    press(devinToggle[1], devinToggle[2])
    state = "recording"
    devinStartedAt = hs.timer.secondsSinceEpoch()
    startClock("", devinLimit)
    -- Devin stops by itself at the limit; collect what it heard.
    devinTimer = hs.timer.doAfter(devinLimit + devinGrace, function()
      devinTimer = nil
      state = "stopping"
      showPillWaiting("transcribing")
      focusDevin(function()
        collectDevin(devinLimit)
      end)
    end)
  end)
end

local function stopDevin()
  state = "stopping"
  stopDevinTimer()
  showPillWaiting("transcribing")
  local duration = math.min(hs.timer.secondsSinceEpoch() - devinStartedAt, devinLimit)
  focusDevin(function()
    -- Once Devin has stopped by itself, its key would start a new recording.
    if not devinStoppedItself() then
      press(devinToggle[1], devinToggle[2])
    end
    collectDevin(duration)
  end)
end

-- Escape while recording, or while waiting to stop, stops Devin and clears
-- its input; while collecting, it stops copying and puts the clipboard back.
-- Either way nothing is saved. Once zeg finish is running, it is too late
-- to cancel.
local function cancelDevin()
  if task ~= nil then
    return
  end
  cancelled = true
  if state == "recording" or (state == "stopping" and not collecting) then
    state = "stopping"
    stopDevinTimer()
    -- Also gives Escape back, so a second press can't skip stopping Devin.
    dismiss()
    focusDevin(function()
      if not devinStoppedItself() then
        press(devinToggle[1], devinToggle[2])
      end
      -- Clear the text Devin shows a moment after stopping; the next
      -- dictation clears anything that arrives later.
      devinTimer = hs.timer.doAfter(1, function()
        devinTimer = nil
        clearDevinInput()
        endDevin()
      end)
    end)
  elseif collecting then
    clearDevinInput()
    endDevin()
  else
    endDevin()
  end
end

-- Escape while recording or finishing: SIGTERM ends zeg listen at once.
-- Escape cancels: nothing is pasted, and while recording nothing is saved
-- either. Once you've stopped, zeg may already have saved the dictation to
-- history. Until the task exits, the toggle hotkey is ignored.
escape = hs.hotkey.new({}, "escape", function()
  if engine == "devin" then
    cancelDevin()
  elseif state ~= "idle" then
    cancelled = true
    state = "stopping"
    dismiss()
    task:terminate()
  end
end)

local function start()
  local path = binary()
  if path == nil then
    showError("can't find the zeg binary; set spoon.Zeg.binary")
    return
  end
  window = hs.window.focusedWindow()
  local frontmost = hs.application.frontmostApplication()
  local app = (frontmost and frontmost:bundleID()) or ""
  -- Takes a few milliseconds. Only stdout is the engine; on a mistake in
  -- the config, run it again to show the error.
  local command = shellQuote(path) .. " config get engine"
  local output, ok = hs.execute(command .. " 2>/dev/null")
  if not ok then
    showError((trim(hs.execute(command .. " 2>&1")):gsub("^Error: ", "")))
    return
  end
  cancelled = false
  engine = trim(output)
  if engine == "devin" then
    startDevin(path, app)
  else
    startListen(path, app)
  end
end

--- Zeg:toggle()
--- Method
--- Starts a dictation, or stops the current one and pastes its text.
--- Does nothing while Devin comes to the front or the previous dictation is being stopped.
function obj:toggle()
  if state == "idle" then
    start()
  elseif state == "recording" and engine == "devin" then
    stopDevin()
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
--- Does nothing during a dictation.
function obj:pasteAgain()
  -- During a dictation, a paste would land in Devin's input or replace
  -- the clipboard saved for after it.
  if state ~= "idle" then
    return self
  end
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
---  * A table with `engine` (the last dictation's, such as "speechtranscriber" or "devin"),
---    `state` ("idle", "starting" while Devin comes to the front, "recording" or "stopping"),
---    `cancelled` (whether Escape cancelled the last dictation),
---    `restoringClipboard` (whether a paste's clipboard restore is pending)
---    and, while the pill shows, `pill`: its `text`, its dot's `colour`
---    ("grey" or "red") and `fits` (whether the text fits on one line).
function obj:status()
  local status = { engine = engine, state = state, cancelled = cancelled, restoringClipboard = restoreTimer ~= nil }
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

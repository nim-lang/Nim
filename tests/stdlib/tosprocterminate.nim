discard """
  cmd: "nim $target $options -r $file"
  targets: "c cpp"
  matrix: "--mm:refc; --mm:orc"
"""

import os, osproc, times, std / monotimes
import std/assertions

# On Windows, don't use "notepad": it resolves through the App Execution
# Alias to the UWP Notepad, whose launcher exits immediately and spawns
# the real window as a descendant. `osproc` only tracks the direct child,
# so terminate()/waitForExit() report success while the window survives
# as an orphan. `ping -t` stays a single direct child instead.
when defined(windows):
  const ProgramWhichDoesNotEnd = "ping"
  const ProgramArgs = ["-t", "127.0.0.1"]
elif defined(openbsd):
  const ProgramWhichDoesNotEnd = "/bin/cat"
  const ProgramArgs: array[0, string] = []
else:
  const ProgramWhichDoesNotEnd = "/bin/sh"
  const ProgramArgs: array[0, string] = []

echo("starting " & ProgramWhichDoesNotEnd)
var process = startProcess(ProgramWhichDoesNotEnd, args = ProgramArgs)
# It must still be running after 1s: a program that exits immediately
# (e.g. a launcher shim) would make the termination checks below vacuous.
sleep(1000)
doAssert process.running()
echo("stopping process")
process.terminate()
var TimeToWait = 5000
while process.running() and TimeToWait > 0:
  sleep(100)
  TimeToWait = TimeToWait - 100

doAssert not process.running()
echo("stopped process")

process.close()

echo("starting " & ProgramWhichDoesNotEnd)
process = startProcess(ProgramWhichDoesNotEnd, args = ProgramArgs)
sleep(1000)
doAssert process.running()
echo("process should be stopped after 2s")

let start = getMonoTime()
discard process.waitForExit(2000)
let took = getMonoTime() - start

doAssert not process.running()
# some additional time to account for overhead
doAssert took < initDuration(seconds = 3)

echo("stopped process after ", took)

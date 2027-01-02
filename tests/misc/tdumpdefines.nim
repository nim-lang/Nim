discard """
  targets: "c cpp"
  joinable: false
"""

import std/[json, os, osproc]

const
  greeting* {.strdefine.} = "hello" ## Text to display.
  verbose* {.booldefine: "app.verbose".} = false ## Show details.
  ordinary* = 42

when defined(windows):
  const retries* {.intdefine.} = 3
else:
  const delay* {.define.} = 5

let cmd = quoteShell(getCurrentCompilerExe()) & " dump --dump.format:defines --hints:off " &
  quoteShell(currentSourcePath())
let (output, status) = execCmdEx(cmd)
doAssert status == 0, output
doAssert parseJson(output) == %*[
  {"name": "greeting", "doc": "Text to display."},
  {"name": "app.verbose", "doc": "Show details."},
  {"name": "retries", "doc": ""},
  {"name": "delay", "doc": ""}
]

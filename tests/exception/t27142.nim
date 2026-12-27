discard """
  matrix: "--mm:refc --exceptions:goto; --mm:markAndSweep --exceptions:goto; --mm:orc --exceptions:goto"
  outputsub: '''hook 1
hook 2
Error: unhandled exception: x [ValueError]'''
  exitcode: 1
"""

# bug #27142

import std/strutils

onUnhandledException = proc (msg: string) {.nimcall, gcsafe.} =
  # several calls that can raise: all of them have to run
  stdout.writeLine "hook 1"
  stdout.writeLine "hook 2"
  stdout.write msg.substr(msg.find("Error:"))

raise newException(ValueError, "x")

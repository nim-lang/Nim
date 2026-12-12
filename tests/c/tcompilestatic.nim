discard """
  output: '''44'''
  cmd: "nim c --experimental:staticCompile $file"
  disabled: "win"
  joinable: "false"
"""

{.compile: "tcompilestatic.c".}

proc foo(a, b: cint): cint {.importc: "foo", cdecl.}

echo foo(40, 4)

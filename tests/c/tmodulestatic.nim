discard """
  output: '''44'''
  cmd: "sh -c '$nim c $file && $filedir/tmodulestatic && nm $filedir/tmodulestatic | grep -q foo && ! nm $filedir/tmodulestatic | grep -q never_called'"
  disabled: "win"
  joinable: "false"
"""

{.experimental: "staticCompile".}
{.compile: "tcompilestatic.c".}
{.compile: "ttrimstatic.c".}

proc foo(a, b: cint): cint {.importc: "foo", cdecl.}

echo foo(40, 4)

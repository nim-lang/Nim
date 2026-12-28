discard """
  output: '''44'''
  cmd: "sh -c '$nim c --experimental:staticCompile $file && $filedir/ttrimstatic && nm $filedir/ttrimstatic | grep -q foo && ! nm $filedir/ttrimstatic | grep -q never_called'"
  disabled: "win"
  joinable: "false"
"""

{.compile: "tcompilestatic.c".}
{.compile: "ttrimstatic.c".}

proc foo(a, b: cint): cint {.importc: "foo", cdecl.}

echo foo(40, 4)

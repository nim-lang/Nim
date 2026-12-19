discard """
  output: '''
yey
from a macro
'''
"""

# bug #20974: an `exportc` routine nested in another routine must be emitted
# even when nothing in the module calls it directly

proc heya* =
  proc zzz {.exportc.} =
    echo "yey"

heya()
proc zzz {.importc.}
zzz()

# the use case of the issue: the nested routine comes from a macro
import std/macros

macro exported(name: static string, msg: static string): untyped =
  let id = ident(name)
  result = quote do:
    proc `id`() {.exportc.} =
      echo `msg`

proc host* =
  exported("zzzMacro", "from a macro")

host()
proc zzzMacro {.importc.}
zzzMacro()

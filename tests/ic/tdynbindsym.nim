discard """
  output: '''
42
101
int 1 / string a
int 2
102
8
6
8
green
10
15
1001
7
12
'''
"""

# IC: a dynamic `bindSym` of a macro of an imported module looks up in the
# scope of the call, as `nim c` does, not in the importer's scope.

import std/macros
import mdynbindsym
{.experimental: "dynamicBindSym".}

proc helper(x: int): int = x * 3

macro callHere(name: static string; x: untyped): untyped =
  result = newCall(bindSym(name), x)

echo callIt("helper", 21)                     # a private proc
echo callIt("depProc", 1)                     # imported with `from`, re-exported
echo callIt("over", 1), " / ", callIt("over", "a")  # overloads; the imports
                                              # that would be ambiguous are filtered
echo callOpen("over", 2)
echo viaProc("depProc", 2)
echo viaProc("helper", 4)
echo callTempl("helper", 3)                   # a macro that a template defines
echo callIt("dep2Private", 1)                 # imported with `{.all.}`
echo symOf("green")                           # a pure enum field
echo callLocal(5)                             # a template local to the macro
echo callHere("helper", 5)                    # this module's scope
echo callIt("laterProc", 1)                   # declared after the macro
echo callIt("merged2", 5)                     # one module, two `from` imports
echo viaGeneric("helper", 6)                  # in a generic compile-time proc

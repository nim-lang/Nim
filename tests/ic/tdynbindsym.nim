discard """
  output: '''
42
101
int 1 / string a
int 2
102
8
6
15
'''
"""

# IC: a dynamic `bindSym` of a macro of an imported module looks up in the
# top-level scope of that module, not in the importer's.

import std/macros
import mdynbindsym
{.experimental: "dynamicBindSym".}

proc helper(x: int): int = x * 3

macro callHere(name: static string; x: untyped): untyped =
  result = newCall(bindSym(name), x)

echo callIt("helper", 21)                     # a private proc
echo callIt("depProc", 1)                     # from an import of mdynbindsym
echo callIt("over", 1), " / ", callIt("over", "a")  # overloads
echo callOpen("over", 2)
echo viaProc("depProc", 2)
echo viaProc("helper", 4)
echo callTempl("helper", 3)                   # a macro that a template defines
echo callHere("helper", 5)                    # this module's scope

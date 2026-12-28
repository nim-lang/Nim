discard """
  targets: "c js"
  output: '''
5 @["x"]
8 @["z"]
'''
"""

# bug #24696
# A `compileTime` variable is available at runtime too. There it starts with its
# declared value, changes made at compile time are not carried over.

import std/macros

var a {.compileTime.} = 5
var s {.compileTime.} = @["x"]
var zero {.compileTime.}: int
var t {.compileTime.}: seq[string]
var unused {.compileTime.}: seq[NimNode]

static:
  a = 100
  s.add "y"

echo a, " ", s

doAssert zero == 0
zero = 1
doAssert zero == 1

proc bump(x: var int) = inc x

proc change() =
  inc a
  bump(a)

change()
inc a
t.add "z"
echo a, " ", t

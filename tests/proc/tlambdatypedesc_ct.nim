discard """
  targets: "c js"
  output: '''
1
'''
"""

# bug #23048: compile-time uses of such a proc keep working

import std/macros

static:
  let p = proc (): auto = void
  doAssert p != nil

type T = typeof((proc (): auto = int))

proc ct() {.compileTime.} =
  let p = proc (): auto = int
  doAssert p != nil

macro m(): untyped =
  let p = proc (): auto = int
  doAssert p != nil
  result = newLit(1)

static: ct()
echo m()

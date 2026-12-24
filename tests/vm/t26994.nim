discard """
  action: compile
"""

import std/sequtils

const values = @["a", "b"]
static:
  for value in values:
    let key = value
    doAssert values.filter(proc(s: string): bool = s == key) == @[value]

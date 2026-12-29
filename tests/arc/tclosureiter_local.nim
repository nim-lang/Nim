discard """
  nimout: '''
--expandArc: test

while true:
  block :stateLoop:
    case :envP.`:state`
    of 0:
      var c
      try:
        open(c)
        :envP.`:state` = -1
        break :stateLoop
      finally:
        `=destroy`(c)
    else:
      return
-- end of expandArc ------------------------
'''
  cmd: '''nim c --mm:orc --expandArc:test --hints:off $file'''
"""

# bug #26071: a local without a `yield` in its scope is not in the environment,
# and its declaration does not write to it
type
  Test = object
    v: int

proc `=destroy`(t: Test) = discard
proc open(t: var Test) = t.v = 1

proc main =
  iterator test(): int {.closure.} =
    var c: Test
    c.open()
  for _ in test(): discard

main()

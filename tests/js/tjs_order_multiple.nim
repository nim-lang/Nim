discard """
  targets: "js"
"""

var trace = ""
proc step(c: char): int {.noinline.} =
  trace.add c
  trace.len
proc cond(): bool {.noinline.} =
  trace.add 'q'
  true
let a = [step('a'), step('b'), (if cond(): step('c') else: 0), step('d')]
doAssert trace == "abqcd" and a == [1,2,4,5]

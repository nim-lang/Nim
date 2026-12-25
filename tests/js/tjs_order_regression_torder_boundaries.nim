discard """
  targets: "js"
"""

var trace = ""
var k = 0
var value = 7
proc step(c: char): int {.noinline.} =
  trace.add c
  inc k
  k
proc select(): int {.noinline.} =
  trace.add 'q'
  1
proc update(): bool {.noinline.} =
  trace.add 'u'
  value = 13
  true
proc fail(): int {.noinline.} =
  trace.add 'f'
  raise newException(ValueError, "ordinary calculation")
proc reset() =
  trace = ""
  k = 0
  value = 7
proc show(name: string; a,b:int) =
  case name
  of "prior_plain_read":
    doAssert trace == "u" and a == 7 and b == 2
  of "case_expr":
    doAssert trace == "aqb" and a == 1 and b == 2
  of "try_expr":
    doAssert trace == "afb" and a == 1 and b == 2
  of "literal_control":
    doAssert trace == "u" and a == 7 and b == 2
  else: doAssert false
reset()
let firstRead = [value, (if update(): 2 else: 3)]
show("prior_plain_read",firstRead[0],firstRead[1])
reset()
let c = [
  step('a'),
  (case select()
   of 1: step('b')
   else: step('c'))]
show("case_expr",c[0],c[1])
reset()
let t = [
  step('a'),
  (try: fail() except ValueError: step('b'))]
show("try_expr",t[0],t[1])
reset()
let fixed = [7, (if update(): 2 else: 3)]
show("literal_control",fixed[0],fixed[1])

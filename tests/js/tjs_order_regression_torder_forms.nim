discard """
  targets: "js"
"""

var trace = ""
var counter = 0
proc step(c: char): int {.noinline.} =
  trace.add c
  inc counter
  counter
proc choose(value: bool): bool {.noinline.} =
  trace.add 'q'
  value
proc reset() =
  trace = ""
  counter = 0
proc show(name: string; a,b:int) =
  case name
  of "array_plain":
    doAssert trace == "ab" and a == 1 and b == 2
  of "array_if_second":
    doAssert trace == "aqb" and a == 1 and b == 2
  of "array_if_false":
    doAssert trace == "aqc" and a == 1 and b == 2
  of "array_if_first":
    doAssert trace == "qba" and a == 1 and b == 2
  of "sequence":
    doAssert trace == "aqb" and a == 1 and b == 2
  of "tuple":
    doAssert trace == "aqb" and a == 1 and b == 2
  of "object":
    doAssert trace == "aqb" and a == 1 and b == 2
  of "arithmetic":
    doAssert trace == "aqb" and a == 12 and b == 0
  of "call":
    doAssert trace == "aqb" and a == 1 and b == 2
  of "block_expr":
    doAssert trace == "aqb" and a == 1 and b == 2
  of "nested_if":
    doAssert trace == "aqqc" and a == 1 and b == 2
  of "explicit_temps":
    doAssert trace == "aqb" and a == 1 and b == 2
  of "short_circuit":
    doAssert trace == "qq" and a == 0 and b == 1
  else: doAssert false
proc pair(x,y:int): tuple[x,y:int] {.noinline.} = (x,y)
type Record = object
  x,y:int
reset()
let direct = [step('a'), step('b')]
show("array_plain", direct[0], direct[1])
reset()
let later = [step('a'), (if choose(true): step('b') else: step('c'))]
show("array_if_second", later[0], later[1])
reset()
let laterFalse = [step('a'), (if choose(false): step('b') else: step('c'))]
show("array_if_false", laterFalse[0], laterFalse[1])
reset()
let earlier = [(if choose(true): step('b') else: step('c')), step('a')]
show("array_if_first", earlier[0], earlier[1])
reset()
let s = @[step('a'), (if choose(true): step('b') else: step('c'))]
show("sequence", s[0], s[1])
reset()
let t = (step('a'), (if choose(true): step('b') else: step('c')))
show("tuple", t[0], t[1])
reset()
let o = Record(x: step('a'), y: (if choose(true): step('b') else: step('c')))
show("object", o.x, o.y)
reset()
let calc = step('a') * 10 + (if choose(true): step('b') else: step('c'))
show("arithmetic", calc, 0)
reset()
let p = pair(step('a'), (if choose(true): step('b') else: step('c')))
show("call", p.x, p.y)
reset()
let bl = [step('a'), (block: discard choose(true); step('b'))]
show("block_expr", bl[0], bl[1])
reset()
let nested = [step('a'), (if choose(true): (if choose(false): step('b') else: step('c')) else: step('d'))]
show("nested_if", nested[0], nested[1])
reset()
let x = step('a')
let y = if choose(true): step('b') else: step('c')
let control = [x,y]
show("explicit_temps", control[0], control[1])
reset()
let flags = [choose(false) and choose(true), choose(true) or choose(false)]
show("short_circuit", ord(flags[0]), ord(flags[1]))

discard """
  targets: "c cpp js"
"""

type
  Operation = proc (a, b: int): int
  Holder[V: static[tuple[op: Operation]]] = object
  PairHolder[V: static[tuple[one, two: Operation]]] = object
  Ordinary[V: static[tuple[one: int, two: string]]] = object

proc sumValues(a, b: int): int {.nimcall.} = a + b
proc multiplyValues(a, b: int): int {.nimcall.} = a * b

const named: tuple[op: Operation] = (op: sumValues)
const anonymous: tuple[op: Operation] = (op: proc(a, b: int): int = a - b)
const both: tuple[one, two: Operation] = (one: sumValues, two: multiplyValues)

let namedHolder = Holder[named]()
let anonymousHolder = Holder[anonymous]()
let pairHolder = PairHolder[both]()
let namedOp = namedHolder.V.op
let anonymousOp = anonymousHolder.V.op
let one = pairHolder.V.one
let two = pairHolder.V.two
doAssert namedOp(3, 4) == 7
doAssert anonymousOp(3, 4) == -1
doAssert one(3, 4) == 7
doAssert two(3, 4) == 12

# Ordinary runtime closure tuples can carry independent non-nil environments.
proc createPair(x: int): tuple[one, two: Operation] =
  let y = x + 1
  (one: proc(a, b: int): int = a + b + x,
   two: proc(a, b: int): int = a + b + y)

let captured = createPair(10)
doAssert captured.one(3, 4) == 17
doAssert captured.two(3, 4) == 18

let ordinary = Ordinary[(one: 3, two: "plain")]()
doAssert ordinary.V == (one: 3, two: "plain")

discard """
  targets: "js"
"""
var trace = ""
proc mark(c: char): int {.noinline.} =
  trace.add c
  trace.len
proc choose(): bool {.noinline.} =
  trace.add 'q'
  true
type E = enum e0,e1,e2,e3,e4
let u = uint32(mark('a')) + (if choose(): uint32(mark('b')) else: 0'u32)
doAssert trace == "aqb" and u == 4
trace = ""
let i = [int8(mark('a')), (if choose(): int8(mark('b')) else: 0'i8)]
doAssert trace == "aqb" and i == [1'i8,3'i8]
trace = ""
let f = float64(mark('a')) + (if choose(): float64(mark('b')) else: 0.0)
doAssert trace == "aqb" and f == 4.0
trace = ""
let e = [E(mark('a')), (if choose(): E(mark('b')) else: e0)]
doAssert trace == "aqb" and e == [e1,e3]
trace = ""
let b = [mark('a') == 1, (if choose(): mark('b') == 3 else: false)]
doAssert trace == "aqb" and b == [true,true]

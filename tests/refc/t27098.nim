discard """
  matrix: "--mm:refc; --mm:refc -d:release; --mm:orc"
  targets: "c cpp"
"""

# bug #27098: moving a `sink` parameter must not copy it, but a value that the
# caller still uses must not be shared with the callee either.

import std/[isolation, tables]

template address(x: untyped): uint = cast[uint](addr x[0])

type
  Bytes = seq[byte]
  Dist = distinct seq[int]

var
  store: seq[byte]
  strStore: string
  intStore: seq[int]

proc hop2(msg: sink seq[byte]) = store = move(msg)
proc hop1(msg: sink seq[byte]) = hop2(move(msg))

proc strHop2(msg: sink string) = strStore = move(msg)
proc strHop1(msg: sink string) = strHop2(move(msg))

proc fwd(msg: sink seq[byte])
proc callFwd(msg: sink seq[byte]) = fwd(move(msg))
proc fwd(msg: sink seq[byte]) = store = move(msg)

proc gen[T](msg: sink T; dest: var T) = dest = move(msg)
proc genHop[T](msg: sink T; dest: var T) = gen(move(msg), dest)

proc aliasHop(msg: sink Bytes) = store = move(msg)

proc mutate(msg: sink seq[int]): int =
  msg[0] = 100
  msg.add 5
  result = msg[0] + msg.len

proc readOnly(msg: sink seq[int]): int = msg[0]

proc put(msg: sink seq[int]) = intStore = move(msg)
proc passOn(msg: sink seq[int]) =
  put(msg)
  msg[0] = 77
  doAssert intStore[0] != 77

proc putDist(msg: sink Dist) = intStore = seq[int](move(msg))

type Obj = object
  s: string
  data: seq[int]

proc plainPut(msg: sink seq[int]) = intStore = msg
proc plainTwice(msg: sink seq[int]): seq[int] =
  intStore = msg
  result = msg
proc setField(o: var Obj; s: sink string; d: sink seq[int]) =
  o.s = s
  o.data = d

proc getLent(x: seq[int]): lent seq[int] = x
proc getVar(x: var seq[int]): var seq[int] = x

proc moves =
  block:
    var m = newSeq[byte](1024)
    let p = address(m)
    hop1(move(m))
    doAssert address(store) == p
    doAssert m.len == 0
  block:
    var m = newSeq[byte](1024)
    let p = address(m)
    callFwd(move(m))
    doAssert address(store) == p
  block:
    var m = newSeq[byte](1024)
    let p = address(m)
    genHop(move(m), store)
    doAssert address(store) == p
  block:
    var m = newSeq[byte](1024)
    let p = address(m)
    aliasHop(move(m))
    doAssert address(store) == p
  block:
    var m = newString(1024)
    let p = address(m)
    strHop1(move(m))
    doAssert address(strStore) == p
  block:
    var m = newSeq[byte](1024)
    let p = address(m)
    let indirect = hop1
    indirect(move(m))
    doAssert address(store) == p

  block: # the last read of a `sink` parameter is a move:
    var m = newSeq[int](1024)
    let p = address(m)
    plainPut(move(m))
    doAssert address(intStore) == p
  block:
    var t: Table[string, seq[int]]
    var m = newSeq[int](1024)
    let p = address(m)
    t["a"] = move(m)
    doAssert address(t["a"]) == p

proc loops =
  var elems = @[@[1], @[2]]
  for e in elems:
    put(e)
    intStore[0] = 50
  for e in mitems(elems):
    put(e)
    intStore[0] = 50
  doAssert elems == @[@[1], @[2]]
  let e = elems[0]
  put(e)
  intStore[0] = 50
  doAssert elems == @[@[1], @[2]]
  var acc = @[0]
  for i in 1..3:
    put(acc)
    acc[0] = i
    doAssert intStore == @[i-1]

type Base = ref object of RootObj
type Derived = ref object of Base
method m(b: Base; x: sink seq[int]) {.base.} = discard
method m(b: Derived; x: sink seq[int]) = intStore = move(x)

proc moreCopies =
  var a = @[1, 2, 3]
  plainPut(a)
  a[0] = 9
  doAssert intStore == @[1, 2, 3]
  var b = plainTwice(a)
  b[0] = 4
  doAssert intStore == @[9, 2, 3]
  doAssert a == @[9, 2, 3]
  let base: Base = Derived()
  base.m(a)
  a[0] = 8
  doAssert intStore == @[9, 2, 3]
  var o: Obj
  var s = "abc"
  o.setField(s, a)
  s[0] = 'X'
  a[0] = 1
  doAssert o == Obj(s: "abc", data: @[8, 2, 3])
  var t: Table[string, seq[int]]
  t[s] = a
  s[0] = 'Y'
  a[0] = 2
  doAssert t["Xbc"] == @[1, 2, 3]
  var inner = proc () = put(a)
  inner()
  a[0] = 3
  doAssert intStore == @[2, 2, 3]

var g = @[1, 2, 3]
put(g)
g[0] = 9
doAssert intStore == @[1, 2, 3]

proc copies =
  var a = @[1, 2, 3]
  put(a)
  a[0] = 9
  doAssert intStore == @[1, 2, 3]

  doAssert mutate(a) == 104
  doAssert a == @[9, 2, 3]
  doAssert readOnly(a) == 9

  passOn(a)
  doAssert a == @[9, 2, 3]
  doAssert intStore == @[9, 2, 3]

  let indirect = put
  indirect(a)
  a[0] = 10
  doAssert intStore == @[9, 2, 3]

  put(getLent(a))
  a[0] = 11
  doAssert intStore == @[10, 2, 3]

  put(getVar(a))
  a[0] = 12
  doAssert intStore == @[11, 2, 3]

  put(if a.len == 3: a else: @[])
  a[0] = 13
  doAssert intStore == @[12, 2, 3]

  putDist(Dist(a))
  a[0] = 14
  doAssert intStore == @[13, 2, 3]

  const c = @[1, 2]
  put(c)
  intStore[0] = 5
  put(c)
  doAssert intStore == @[1, 2]

  var s = "abc"
  strHop1(s)
  s[0] = 'X'
  doAssert strStore == "abc"
  strHop1($s)
  s[0] = 'Y'
  doAssert strStore == "Xbc"

  for i in 0..1:
    strHop1("literal")
    doAssert strStore == "literal"
    strStore[0] = 'L'

  put(@[])
  doAssert intStore.len == 0
  strHop1("")
  doAssert strStore.len == 0

moves()
copies()
moreCopies()
loops()

static:
  # the VM does not rely on the code generator's copies:
  var a = @[1, 2, 3]
  doAssert mutate(a) == 104
  doAssert a == @[1, 2, 3]
GC_fullCollect()

proc magics =
  # magics with `sink` parameters
  var a = "abc"
  var b = @[1, 2]
  let sl = a .. a
  var iso = isolate(@[3, 4])
  var strs: seq[string]
  strs.add a
  var seqs: seq[seq[int]]
  seqs.add b
  let sl2 = b .. b
  a[0] = 'x'
  b[0] = 9
  doAssert sl.a == "abc" and sl.b == "abc"
  doAssert sl2.a == @[1, 2] and sl2.b == @[1, 2]
  doAssert strs == @["abc"]
  doAssert seqs == @[@[1, 2]]
  doAssert extract(iso) == @[3, 4]

magics()

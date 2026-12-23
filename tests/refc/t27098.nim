discard """
  matrix: "--mm:refc; --mm:refc -d:release; --mm:orc"
  targets: "c cpp"
"""

# bug #27098: moving a `sink` parameter must not copy it, but a value that the
# caller still uses must not be shared with the callee either.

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

static:
  # the VM does not rely on the code generator's copies:
  var a = @[1, 2, 3]
  doAssert mutate(a) == 104
  doAssert a == @[1, 2, 3]
GC_fullCollect()

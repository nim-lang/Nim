discard """
  matrix: "--mm:refc; --mm:arc; --mm:orc"
"""

# bug #27205: tuple unpacking in a closure iterator copied every field

var p: pointer

proc f(): (seq[int], int) =
  result[0] = newSeq[int](1)
  p = addr result[0][0]

proc nested(): ((seq[int], int), int) =
  result[0] = f()

block:
  iterator iter(): int {.closure.} =
    let (a, b) = f()
    doAssert addr(a[0]) == p
    yield b
    var (c, _) = f()
    doAssert addr(c[0]) == p
    yield b
    let ((d, e), g) = nested()
    doAssert addr(d[0]) == p
    yield e + g

  let it = iter
  for i in 1..4: discard it()
  doAssert finished(it)

block: # assignments
  iterator iter(): int {.closure.} =
    var
      a: seq[int]
      b: int
    for i in 1..2:
      (a, b) = f()
      doAssert addr(a[0]) == p
      yield b
    (b, a) = (1, @[2, 3])
    yield b
    doAssert a == @[2, 3]

  let it = iter
  for i in 1..4: discard it()
  doAssert finished(it)

block: # the source stays intact
  iterator iter(): int {.closure.} =
    let t = (@[1], "a")
    let (a, b) = t
    yield a[0]
    doAssert a == @[1] and b == "a" and t == (@[1], "a")

  let it = iter
  for i in 1..2: discard it()
  doAssert finished(it)

when defined(gcDestructors):
  type Unique = object
    id: int

  var destroyed: seq[int]

  proc `=destroy`(x: Unique) =
    if x.id != 0: destroyed.add x.id
  proc `=wasMoved`(x: var Unique) = x.id = 0
  proc `=copy`(dest: var Unique, src: Unique) {.error.}

  proc pair(a, b: int): (Unique, Unique) = (Unique(id: a), Unique(id: b))

  proc main =
    iterator iter(): int {.closure.} =
      let (a, b) = pair(1, 2)
      yield a.id
      var c, d: Unique
      (c, d) = pair(3, 4)
      yield b.id
      let (e, _) = pair(5, 6)
      yield c.id + d.id + e.id
      doAssert destroyed.len == 0

    let it = iter
    doAssert it() == 1
    doAssert it() == 2
    doAssert it() == 12
    discard it()
    doAssert finished(it)

  main()
  doAssert destroyed.len == 6
  for i in 1..6: doAssert i in destroyed

discard """
  matrix: "--mm:refc; --mm:markAndSweep; --mm:orc"
  targets: "c cpp"
"""

# bug #27193: `add` copied the result of a call

type
  Obj = object
    id: int
    data: seq[int]
    name: string

var p: pointer

proc makeSeq(): seq[int] =
  result = @[1, 2, 3]
  p = addr result[0]

proc makeStr(n: int): string =
  result = newString(100)
  result[0] = char(ord('a') + n)
  p = addr result[0]

proc makeObj(): Obj =
  result = Obj(id: 7, data: @[1, 2, 3], name: "x")
  p = addr result.data[0]

proc makeTup(): (int, seq[int]) =
  result = (7, @[1, 2, 3])
  p = addr result[1][0]

block: # results of calls are moved
  var a: seq[seq[int]]
  a.add makeSeq()
  doAssert addr(a[0][0]) == p
  var b: seq[string]
  b.add makeStr(0)
  doAssert addr(b[0][0]) == p
  var c: seq[Obj]
  c.add makeObj()
  doAssert addr(c[0].data[0]) == p
  var d: seq[(int, seq[int])]
  d.add makeTup()
  doAssert addr(d[0][1][0]) == p

block: # an explicit move
  var x = @[1, 2, 3]
  p = addr x[0]
  var a: seq[seq[int]]
  a.add move(x)
  doAssert addr(a[0][0]) == p
  doAssert x.len == 0

block: # everything else is still copied
  var x = @[1, 2, 3]
  var o = makeObj()
  var a: seq[seq[int]]
  var c: seq[Obj]
  a.add x
  a.add a[0]
  c.add o
  c.add c[0]
  x[0] = 10
  a[0][0] = 20
  o.data[0] = 10
  c[0].data[0] = 20
  doAssert a == @[@[20, 2, 3], @[1, 2, 3]]
  doAssert c[1].data == @[1, 2, 3]
  doAssert x == @[10, 2, 3]
  doAssert o.data == @[10, 2, 3]

proc varResult(s: var seq[string]): var string = s[0]
proc lentResult(s: seq[string]): lent string = s[0]

block: # calls that return a view of their argument
  var x = @["abc"]
  var a: seq[string]
  a.add varResult(x)
  a.add lentResult(x)
  a.add $x[0]
  for s in mitems(a): s[0] = 'X'
  doAssert x == @["abc"]
  doAssert a == @["Xbc", "Xbc", "Xbc"]

proc grow(s: var seq[string]; n: int): string =
  # the evaluation of the element changes the seq
  if n > 0: s.add grow(s, n - 1)
  result = makeStr(n)

block: # the moved values survive a collection
  var a: seq[string]
  var c: seq[Obj]
  a.add grow(a, 20)
  for i in 0..<2000:
    c.add makeObj()
    c[^1].data.add i
    if i mod 100 == 0: GC_fullCollect()
  doAssert a.len == 21
  for i, s in a:
    doAssert s.len == 100 and s[0] == char(ord('a') + i)
  for i, o in c:
    doAssert o.data == @[1, 2, 3, i] and o.name == "x"

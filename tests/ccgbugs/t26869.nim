discard """
  matrix: "--mm:refc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc -d:release --reportLargeStackObjects:100000 --warningAsError:LargeStackObject"
  output: '''
3
1 3
4 3
5 3
6 3
ok
'''
"""

# bug #26869: no stack copy of a field value that cannot alias the destination

type
  A = object
    data: array[16 * 1024 * 1024, byte]
  B = object
    data: array[16 * 1024 * 1024, byte]
  B2 = object
    data: array[16 * 1024 * 1024, byte]
    x: int

proc f(a: A, b: var B) =
  # `a.data` has a type that occurs in `B`, but `a: A` cannot overlap a `B`
  b = B(data: a.data)

let
  a = new A
  b = new B
a.data[7] = 3
f(a[], b[])
echo b.data[7]

# `b` is the only pointer to a fresh object: no field value can live in it
# and no callee can read it, so every constructor is fine in place

type
  L = object
    x, y: int

func g(): int = 1
func next(x: int): int = x + 1
template mk(): L =
  var tmp = L(x: 1)
  tmp.y = 2
  tmp

proc f1(a: A): ref B2 =
  var b = new B2
  b[] = B2(data: a.data, x: g())
  b

proc f2(a: A): ref B2 =
  var b: ref B2
  new(b)
  var x = 4
  b[] = B2(data: a.data, x: x)
  b

proc f3(a: A; x: int): ref B2 =
  var b = (ref B2)(x: 1)
  b.x = 2
  b[] = B2(data: a.data, x: next(x))
  b

type
  B3 = object
    data: array[16 * 1024 * 1024, byte]
    l: L

proc f4(a: A): ref B3 =
  var b = new B3
  var l = L(x: 1, y: 2)
  b[] = B3(data: a.data, l: l)
  b[] = B3(data: a.data, l: mk())
  b

echo f1(a[]).x, " ", f1(a[]).data[7]
echo f2(a[]).x, " ", f2(a[]).data[7]
echo f3(a[], 4).x, " ", f3(a[], 4).data[7]
echo f4(a[]).l.y + 4, " ", f4(a[]).data[7]

# the pointer escaped: the value can read the destination

type
  C2 = object
    x, y: int

var gp: ref C2
var gptr: ptr int
proc readG(): int = gp.x
proc readPtr(): int = gptr[]

proc e1(): ref C2 =
  var b = new C2
  b.x = 3
  let c = b
  b[] = C2(y: c.x)
  b

proc e2(): ref C2 =
  var b = new C2
  b.x = 3
  gp = b
  b[] = C2(y: readG())
  b

proc e3(): ref C2 =
  var b = new C2
  b.x = 3
  gptr = addr b.x
  b[] = C2(y: readPtr())
  b

proc e4(cond: bool): ref C2 =
  var b = new C2
  if cond: b = gp
  b[] = C2(y: readG())
  b

proc e5(): ref C2 =
  var b = new C2
  for i in 0..1:
    b[] = C2(y: readG())
    gp = b
    b.x = 3
  b

proc e6(): ref C2 =
  var b = new C2
  let cl = proc (): int = b.x
  b.x = 3
  b[] = C2(y: cl())
  b

proc e7(): ref C2 =
  var (b, i) = (gp, 1)
  b[] = C2(y: readG() + i)
  b

doAssert e1().y == 3
doAssert e2().y == 3
doAssert e3().y == 3
gp.x = 7
doAssert e4(true).y == 7
gp = C2.new
doAssert e5().y == 3
doAssert e6().y == 3
gp.x = 7
doAssert e7().y == 8

# the field value can really live inside the destination: it must be read
# before the destination is overwritten

type
  C = object
    data: array[4, int]
    x: int
  Outer = object
    c: C

proc g(o: var Outer, c: var C) =
  c = C(x: 5, data: o.c.data)

var o = Outer(c: C(data: [1, 2, 3, 4], x: 9))
g(o, o.c)
doAssert o.c.data == [1, 2, 3, 4]
doAssert o.c.x == 5
echo "ok"

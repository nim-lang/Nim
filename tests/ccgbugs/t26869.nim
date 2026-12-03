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

# a second field whose value is a side effect free call, a scalar local or a
# scalar parameter: none of them can live behind `b`

func g(): int = 1

proc f1(a: A, b: var B2) =
  b = B2(data: a.data, x: g())

proc f2(a: A, b: var B2) =
  var x = 4
  b = B2(data: a.data, x: x)

proc f3(a: A, b: var B2) =
  let x = 5
  b = B2(data: a.data, x: x)

proc f4(a: A, b: var B2, x: int) =
  b = B2(data: a.data, x: x)

let b2 = new B2
f1(a[], b2[]); echo b2.x, " ", b2.data[7]
f2(a[], b2[]); echo b2.x, " ", b2.data[7]
f3(a[], b2[]); echo b2.x, " ", b2.data[7]
f4(a[], b2[], 6); echo b2.x, " ", b2.data[7]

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

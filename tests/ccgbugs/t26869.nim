discard """
  matrix: "--mm:refc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc -d:release --reportLargeStackObjects:100000 --warningAsError:LargeStackObject"
  output: '''
3
ok
'''
"""

# bug #26869: no stack copy of a field value that cannot alias the destination

type
  A = object
    data: array[16 * 1024 * 1024, byte]
  B = object
    data: array[16 * 1024 * 1024, byte]

proc f(a: A, b: var B) =
  # `a.data` has a type that occurs in `B`, but `a: A` cannot overlap a `B`
  b = B(data: a.data)

let
  a = new A
  b = new B
a.data[7] = 3
f(a[], b[])
echo b.data[7]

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

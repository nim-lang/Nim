discard """
  matrix: "--mm:refc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc -d:release --reportLargeStackObjects:100000 --warningAsError:LargeStackObject"
  output: '''
3 1
3 2
3 3
3 4
3 15
3 16
8
9 12
1 100 2
ok
'''
"""

# bug #26904: a scalar local or by value parameter, and a side effect free
# call of such values, cannot live in the destination `b[]`; the large field
# value is not copied into a stack temporary

type
  A = object
    data: array[16 * 1024 * 1024, byte]
  B = object
    data: array[16 * 1024 * 1024, byte]
    x: int

func g(): int = 4
func h(x, y: int): int = x * y + 1

proc fParam(a: A, b: var B, x: int) =
  b = B(data: a.data, x: x)

proc fVar(a: A, b: var B) =
  var x = 2
  b = B(data: a.data, x: x)

proc fLet(a: A, b: var B) =
  let x = 3
  b = B(data: a.data, x: x)

proc fCall(a: A, b: var B) =
  b = B(data: a.data, x: g())

proc fCallArgs(a: A, b: var B, x: int) =
  let y = 2
  b = B(data: a.data, x: h(x, y) + 2)

proc fConv(a: A, b: var B, x: int8) =
  b = B(data: a.data, x: x)

let
  a = new A
  b = new B
a.data[7] = 3
fParam(a[], b[], 1)
echo b.data[7], " ", b.x
fVar(a[], b[])
echo b.data[7], " ", b.x
fLet(a[], b[])
echo b.data[7], " ", b.x
fCall(a[], b[])
echo b.data[7], " ", b.x
fCallArgs(a[], b[], 6)
echo b.data[7], " ", b.x
fConv(a[], b[], 16)
echo b.data[7], " ", b.x

# values that do read the destination must still see its old contents

type
  S = object
    x, y: int

func readS(p: ptr S): int = p.x

proc viaPtr(s: var S) =
  let p = addr s.x
  s = S(x: 5, y: p[] + 1)

proc viaFunc(s: var S) =
  s = S(x: 9, y: readS(addr s) + 1)

var s = S(x: 7, y: 0)
viaPtr(s)
echo s.y
s = S(x: 11, y: 0)
viaFunc(s)
echo s.x, " ", s.y

# a value kept in place must not be reordered after a hoisted value that
# writes what it reads

proc bump(l: var S): int =
  inc l.x
  result = 100

proc viaBump(s: var S) =
  var l = S(x: 1, y: 2)
  s = S(x: l.x, y: bump(l))
  echo s.x, " ", s.y, " ", l.x

viaBump(s)
echo "ok"

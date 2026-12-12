discard """
  matrix: "--mm:refc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc -d:release --reportLargeStackObjects:100000 --warningAsError:LargeStackObject"
  output: '''
3 1
3 2
3 6
3 9
3 7
ok
'''
"""

# bug #26904: no stack copy of a large field value in `b = B(..., x: x)`

type
  A = object
    data: array[16 * 1024 * 1024, byte]
  B = object
    data: array[16 * 1024 * 1024, byte]
    x: int

func g(): int = 2

proc f(a: A, b: var B, x: int) =
  b = B(data: a.data, x: x)

proc fCall(a: A, b: var B) =
  b = B(data: a.data, x: g())

proc fLocal(a: A, b: var B) =
  var tmp = (x: 5, y: 6)
  b = B(data: a.data, x: tmp.y)

proc fPlus(a: A, b: var B, x: int) =
  b = B(data: a.data, x: x + 1)

type
  Small = object
    a: array[3, int]

proc fArrayParam(a: A, b: var B, s: Small, i: int) =
  b = B(data: a.data, x: s.a[i])

let
  a = new A
  b = new B
a.data[7] = 3
f(a[], b[], 1)
echo b.data[7], " ", b.x
fCall(a[], b[])
echo b.data[7], " ", b.x
fLocal(a[], b[])
echo b.data[7], " ", b.x
fPlus(a[], b[], 8)
echo b.data[7], " ", b.x
fArrayParam(a[], b[], Small(a: [1, 7, 2]), 1)
echo b.data[7], " ", b.x
echo "ok"

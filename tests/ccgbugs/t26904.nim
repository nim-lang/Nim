discard """
  matrix: "--mm:refc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc -d:release --reportLargeStackObjects:100000 --warningAsError:LargeStackObject"
  output: '''
3 1
3 2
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

let
  a = new A
  b = new B
a.data[7] = 3
f(a[], b[], 1)
echo b.data[7], " ", b.x
fCall(a[], b[])
echo b.data[7], " ", b.x
echo "ok"

discard """
  matrix: "--mm:orc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject:on; --mm:arc -d:useMalloc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject:on"
  output: '''
@[1, 2]
@[3]
@[4]
@[5, 6]
@[7]
'''
"""

# bug #26850: `x[] = y[]` must not copy the 16 MB object into a stack
# temporary: `y` keeps its object alive, a plain `=copy` is safe.
type Big = object
  data: array[16 * 1024 * 1024, byte]
  s: seq[int]

proc main =
  let
    x = new Big
    y = new Big
  y.s = @[1, 2]
  y.data[7] = 7
  x[] = y[]
  doAssert x.data[7] == 7
  echo x.s

main()

let
  gx = new Big
  gy = new Big
gy.s = @[3]
gx[] = gy[]
echo gx.s

# these still need the temporary (bug #26773): only `dest` keeps the source
# alive, or the source is borrowed
type Node = object
  next: ref Node
  values: seq[int]

proc viaCursor =
  var x = Node(next: (ref Node)(values: @[4]))
  let n = x.next
  x = n[]
  echo x.values

proc borrowed(x: var Node; n: ref Node) =
  x = n[]

proc viaParam =
  var x = Node(next: (ref Node)(values: @[5, 6]))
  borrowed(x, x.next)
  echo x.values

proc explicitCursor =
  var x = Node(next: (ref Node)(values: @[7]))
  let n {.cursor.} = x.next
  x = n[]
  echo x.values

viaCursor()
viaParam()
explicitCursor()

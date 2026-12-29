discard """
  output: '''@[0]
@[1]
@[2]
@[3]'''
  joinable: false
"""

# bug #6434

type
  Foo* = object
    boo: int

var sink_counter = 0
var assign_counter = 0

proc `=sink`(dest: var Foo, src: Foo) =
  sink_counter.inc

proc `=`(dest: var Foo, src: Foo) =
  assign_counter.inc

proc createFoo(): Foo = Foo(boo: 0)

proc test(): auto =
  var a, b = createFoo()
  return (a, b, Foo(boo: 5))

var (ag, bg, _) = test()

doAssert assign_counter == 0
doAssert sink_counter == 0

# bug #11510
proc main =
  for i in 0 ..< 4:
    var buffer: seq[int] # = @[] # uncomment to make it work
    # var buffer: string # also this is broken
    buffer.add i
    echo buffer

main()

# bug #14986: a `{.global.}` local must not be destroyed when its scope ends
block:
  type Foo = object
    x: seq[int]

  proc `=destroy`(a: var Foo) =
    a.x.reset

  proc main() =
    var g1: ptr Foo
    var g2: ptr Foo
    block:
      var f1 {.threadvar.}: Foo
      var f2 {.global.}: Foo
      f1 = Foo(x: @[1])
      f2 = Foo(x: @[2])
      g1 = f1.addr
      g2 = f2.addr
      doAssert g1.x == @[1]
      doAssert g2.x == @[2]
    doAssert g1.x == @[1]
    doAssert g2.x == @[2] # failed: the destructor ran at the end of the block

  main()

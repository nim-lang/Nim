discard """
  description: '''IC: nested generic closures of a generic instance are the same in each module that a codegen batch emits them into'''
"""

#? metamorphic

# See trelift.nim. There are 5 modules that use the instances, and `c1` does not
# use all of them: the copy that the merge stage keeps, the one of the module that
# sorts first, is then not the first one of its batch for at least one instance.

#!FILE nested.nim
type R* = object

# generic closures in generic closures, with an iterator at the bottom
proc nested*[T](_: typedesc[R]; x: T): string =
  var n = 0
  proc mid[U](y: U): string {.closure.} =
    var m = @[y]
    proc leaf[V](z: V): string {.closure.} =
      inc n
      m.add y
      iterator it(): string {.closure.} =
        yield $x & $y
        yield $z & $m.len & $n
      let i = it
      for s in i(): result.add s
    result = leaf(1) & leaf(x)
  mid('u') & mid(x)

proc allNested*(s: string): string = R.nested(7) & R.nested(s)
#!FILE c1.nim
import nested
proc c1*(): string = R.nested("c1")
#!FILE c2.nim
import nested
proc c2*(): string = R.nested(7) & R.nested("c2")
#!FILE c3.nim
import nested
proc c3*(): string = R.nested(7) & R.nested("c3")
#!FILE c4.nim
import nested
proc c4*(): string = R.nested(7) & R.nested("c4")
#!FILE c5.nim
import nested
proc c5*(): string = R.nested(7) & R.nested("c5")
#!FILE main.nim
import nested, c5, c4, c3, c2, c1
echo c1(), " ", c2(), " ", c3(), " ", c4(), " ", c5(), " ", allNested("m")
#!STEP

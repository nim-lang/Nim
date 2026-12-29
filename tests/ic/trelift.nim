discard """
  description: '''IC: a generic instance with lambdas to lift is the same in each module that a codegen batch emits it into'''
"""

#? metamorphic

# `get` has a `typedesc` param, so no module is the home of its instance: it is
# emitted into each module that uses it. Lambda lifting works only once per
# routine, so the copies have to come from the same lift.
#
# The error needs 2 modules that use the instance in one codegen batch, without
# the module that defines it. 5 such modules after `z` ensure this wherever the
# batches (4 modules each) start.

#!FILE z.nim
type R* = object

# the env of `f` is only known from the `up` field of the env of `it`
proc viaIter*(T: typedesc[R]): int =
  proc g(): int {.closure.} = 1
  proc f(): int =
    iterator it(): int {.closure.} =
      yield g()
    let i = it
    i()
  f()

# the outermost routine has to create its env in each copy
proc viaProc*(T: typedesc[R]): int =
  let x = 1
  proc f(): int = x
  f()

proc captures*(T: typedesc[R]; s: string): string =
  var x = @[s]
  proc g(): string = x[0] & "!"
  proc f(): string =
    let y = s & "?"
    iterator it(): string {.closure.} =
      x.add y
      yield g() & x[^1]
    let i = it
    i()
  f()

# the iterator is used by a sibling, whose body creates the env of the iterator
proc viaSibling*(T: typedesc[R]; s: string): string =
  let args = @[s, "?"]
  iterator items2(): string {.closure.} =
    for x in args: yield x
  proc first(): string =
    for x in items2(): return x
  first()

proc all*(s: string): string =
  $R.viaIter() & $R.viaProc() & R.captures(s) & R.viaSibling(s)
#!FILE c1.nim
import z
proc c1*(): string =
  $R.viaIter() & $R.viaProc() & R.captures("c1") & R.viaSibling("c1")
#!FILE c2.nim
import z
proc c2*(): string =
  $R.viaIter() & $R.viaProc() & R.captures("c2") & R.viaSibling("c2")
#!FILE c3.nim
import z
proc c3*(): string =
  $R.viaIter() & $R.viaProc() & R.captures("c3") & R.viaSibling("c3")
#!FILE c4.nim
import z
proc c4*(): string =
  $R.viaIter() & $R.viaProc() & R.captures("c4") & R.viaSibling("c4")
#!FILE c5.nim
import z
proc c5*(): string =
  $R.viaIter() & $R.viaProc() & R.captures("c5") & R.viaSibling("c5")
#!FILE main.nim
import z, c5, c4, c3, c2, c1
echo c1(), " ", c2(), " ", c3(), " ", c4(), " ", c5(), " ", all("m")
#!STEP expect: 11c1!c1?c1 11c2!c2?c2 11c3!c3?c3 11c4!c4?c4 11c5!c5?c5 11m!m?m

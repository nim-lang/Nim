discard """
  targets: "c cpp"
"""

# `cast[ptr T](x)[]` is what the integer `x` points to, also where its address is taken implicitly.
# It used to be the location of `x` itself, as in `cast[var T](x)` (bug #5972).

import std/macros

proc bump(x: var int) = inc x
proc view(u: uint): var int = cast[ptr int](u)[]
proc viewAs[T](u: uint): var T = cast[ptr T](u)[]
template at(T: typedesc, u: uint): untyped = cast[ptr T](u)[]
macro bumpAt(u: uint) =
  newCall(bindSym"bump", newTree(nnkDerefExpr, newTree(nnkCast, newTree(nnkPtrTy, ident"int"), u)))
proc look(u: uint): lent int = cast[ptr int](u)[]

proc main =
  var a = [1, 2]
  let where = cast[uint](addr a[1])

  block: # a variable that holds the address
    var u = where
    bump(cast[ptr int](u)[])
    doAssert a[1] == 3
    doAssert u == where

  block: # an expression has no location at all
    bump(cast[ptr int](cast[uint](addr a[0]) + uint(sizeof(int)))[])
    doAssert a[1] == 4

  block: # results
    bump(view(where))
    doAssert a[1] == 5
    doAssert look(where) == 5

  block: # the argument of an iterator
    var u = where
    for x in mitems(cast[ptr array[1, int]](u)[]): inc x
    doAssert a[1] == 6
    doAssert u == where

  block: # the same from a generic, a template and a macro
    var u = where
    bump(viewAs[int](u))
    bump(int.at(u))
    bumpAt(u)
    doAssert a[1] == 9
    doAssert u == where

  doAssert a[0] == 1

main()

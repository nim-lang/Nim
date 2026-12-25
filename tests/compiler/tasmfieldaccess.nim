discard """
  targets: "c cpp"
  output: "ok"
"""

# bug #18133: `obj.field` in `asm` and `emit` was copied verbatim, which is
# wrong if the object is passed by pointer or its name is mangled.

type
  UInt128 = object
    lo, hi: uint64
  Wrapper = object
    value: UInt128

proc setNested(w: var Wrapper) =
  {.emit: "`w.value.lo` = 1; `w.value.hi` = 2;".}

proc setRef(r: ref UInt128) =
  {.emit: "`r.lo` = 3;".}

proc setPtr(p: ptr UInt128) =
  {.emit: "`p.lo` = 4;".}

proc setLocal(): UInt128 =
  var local: UInt128
  {.emit: "`local.lo` = 5;".}
  result = local
  {.emit: "`result.hi` = 6;".}

when defined(amd64):
  proc mulq(x, y: uint64, r: var UInt128) =
    asm """
      "mulq %[`y`]"
      : "=d"(`r.hi`), "=a"(`r.lo`)
      : [`x`] "a"(`x`), [`y`] "rm"(`y`)
    """

  var r: UInt128
  mulq(1234567890987654321'u64, 9876543210123456789'u64, r)
  doAssert r == UInt128(lo: 3016209205842180997'u64, hi: 660998118283024817'u64)

var w: Wrapper
setNested(w)
doAssert w.value == UInt128(lo: 1, hi: 2)

let rf = new UInt128
setRef(rf)
doAssert rf.lo == 3

var v: UInt128
setPtr(addr v)
doAssert v.lo == 4

doAssert setLocal() == UInt128(lo: 5, hi: 6)

echo "ok"

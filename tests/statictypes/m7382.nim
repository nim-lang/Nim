type
  BitsHolder[bits: static[int]] = object

  MpUintImpl[bh] = object
    when bh is BitsHolder[32]: lo*, hi*: uint16
    elif bh is BitsHolder[16]: lo*, hi*: uint8

  MpUint*[bits: static[int]] = MpUintImpl[BitsHolder[bits]]

proc toMpUint*(n: uint16): MpUint[16] {.inline.} =
  cast[MpUint[16]](n)

proc toMpUint*(n: uint32): MpUint[32] {.inline.} =
  cast[MpUint[32]](n)

proc `+=`*(x: var MpUint, y: MpUint) =
  type SubT = type x.lo
  let tmp = x.lo
  x.lo += y.lo
  x.hi += SubT(x.lo < tmp) + y.hi

proc `+`*(x, y: MpUint): MpUint =
  result = x
  result += y

proc naiveMul(x, y: uint16): MpUint[32] =
  toMpUint(x.uint32 * y.uint32)

proc `*`*(x, y: MpUint): MpUint =
  mixin naiveMul
  result = naiveMul(x.lo, y.lo)
  result.hi += (naiveMul(x.hi, y.lo) + naiveMul(x.lo, y.hi)).lo

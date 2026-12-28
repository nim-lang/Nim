discard """
  targets: "c cpp"
"""

type Box[N: static[int]] = object
  value: int

converter toBox[N: static[int]](x: int): Box[N] =
  Box[N](value: x + N)

proc take[N: static[int]](a, b: Box[N]): int =
  a.value + b.value

let ready = Box[17](value: 1)
doAssert take(toBox[17](3), ready) == 21
doAssert take[17](toBox[17](3), ready) == 21

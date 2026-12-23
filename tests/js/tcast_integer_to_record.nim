discard """
  action: reject
  targets: "js"
  errormsg: "the JS backend cannot reinterpret an integer as an object or tuple"
"""

type Pair = object
  lo, hi: uint16

let bits = 10'u32
echo cast[Pair](bits).lo

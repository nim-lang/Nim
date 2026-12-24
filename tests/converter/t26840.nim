discard """
  targets: "c cpp js"
"""

# bug #26840

type
  Wrapper[T] = distinct T
  Box[T] = object
    val: T

converter unwrap[T](x: Wrapper[T]): lent T = T(x)
converter unbox[T](x: var Box[T]): var T = x.val

proc len2(x: openArray[byte]): int = x.len
proc last(x: openArray[char]): char = x[^1]

block: # `lent` result
  let s = Wrapper[seq[byte]](@[1'u8, 2])
  doAssert len2(s) == 2
  let a = Wrapper[array[3, byte]]([1'u8, 2, 3])
  doAssert len2(a) == 3
  let str = Wrapper[string]("abc")
  doAssert last(str) == 'c'

block: # `var` result
  var b = Box[seq[byte]](val: @[1'u8, 2])
  doAssert len2(b) == 2

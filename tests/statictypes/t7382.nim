discard """
  matrix: "--mm:refc; --mm:orc"
  targets: "c cpp"
"""

# issue #7382: a static generic type got different layouts in different modules

import m7382

let a = toMpUint(10'u32)
doAssert sizeof(a) == 4
doAssert a + a == toMpUint(20'u32)
doAssert a * a == toMpUint(100'u32)

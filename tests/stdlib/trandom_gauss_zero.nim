discard """
  matrix: "--nanChecks:on"
  targets: "c cpp"
"""

import std/[assertions, random]

block: # bug #27197
  const expected = -0.5923646431890376
  var rng = initRand(2883283205141089536'i64)
  var probe = rng
  doAssert probe.rand(1.0) == 0.0
  doAssert abs(rng.gauss() - expected) < 1e-12

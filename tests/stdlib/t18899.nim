discard """
  matrix: "--os:any --mm:orc -d:useMalloc"
  targets: "c"
"""

# bug #18899: std/times failed to compile with --os:any (undeclared 'Tm')

import std/[times, assertions]

let t = getTime()
doAssert t.toUnix > 1_600_000_000'i64
doAssert epochTime() > 1_600_000_000.0
doAssert now().year >= 2020
doAssert dateTime(2000, mJan, 1, zone = utc()).toTime.toUnix == 946684800'i64

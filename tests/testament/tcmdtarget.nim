discard """
  matrix: "--path:../.."
  output: "ok"
"""

# bug #16344: a `cmd` with a hardcoded backend was run once per entry of
# `targets` and reported under the wrong backend.

import ../../testament/specs

doAssert cmdTarget("$nim c -r $file") == {targetC}
doAssert cmdTarget("$nim cpp --threads:on $file") == {targetCpp}
doAssert cmdTarget("$nim --hints:off js $options $file") == {targetJS}
doAssert cmdTarget(compilerPrefix & " objc $file") == {targetObjC}
doAssert cmdTarget("$nim $target $options $file") == {}
doAssert cmdTarget("$nim c -b:cpp $file") == {}
doAssert cmdTarget("$nim c --backend:js $file") == {}
doAssert cmdTarget("$nim check $file") == {}
doAssert cmdTarget("./$file") == {}

echo "ok"

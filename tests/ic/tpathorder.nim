discard """
  description: '''IC: a later `--path` takes precedence over an earlier one, as with `nim c` (#26933)'''
"""

#? metamorphic

#!FILE d1/mpathorder.nim
const which* = "d1"
#!FILE d2/mpathorder.nim
const which* = "d2"
#!FILE main.nim
import mpathorder
echo which
#!FLAGS --path:d1 --path:d2
#!STEP expect: d2

#!FLAGS --path:d2 --path:d1
#!STEP expect: d1

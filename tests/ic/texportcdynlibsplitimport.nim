discard """
  description: '''IC defines an imported `{.exportc, dynlib.}` global once when its module and the importer are split into extra C files (#26891)'''
  output: '''18 -3 13 11'''
"""

# `-d:icCPartBytes:1` is in `texportcdynlibsplitimport_temp.nim.cfg`.
import mexportcdynlibsplit

proc u1(x: cint): cint = x + kExported + vExported + tExported
proc u2(x: cint): cint = x * kExported - vExported

tExported = 5
vExported = 9
echo u1(1), " ", u2(2), " ", p1(1), " ", p2(2)

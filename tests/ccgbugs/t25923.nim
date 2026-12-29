discard """
  matrix: "--lineDir:on --stackTrace:on; --lineDir:on --stackTrace:off"
  output: '''9
11'''
"""

proc f() =
  var x {.noinit.}: cint
  {.emit: "`x` = __LINE__;".}
  echo x
  {.emit: "`x` = __LINE__;".}
  echo x

f()

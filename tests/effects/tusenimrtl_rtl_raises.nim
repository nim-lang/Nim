discard """
  cmd: "nim check -d:useNimRtl $options $file"
  action: "reject"
  errormsg: "parseInt(\"123\") can raise an unlisted exception: ValueError"
"""

import std/strutils

proc mustNotRaise() {.raises: [].} =
  discard parseInt("123")

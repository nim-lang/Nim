discard """
action: "reject"
cmd: "nim check $file"
errormsg: "expected expression, but got multiple statements [ValueError]"
file: "macros.nim"
"""

import macros
# an unhandled exception ends the evaluation of its `static` block (#26865)
static:
  discard parseStmt("'")
static:
  discard parseExpr("'")
static:
  discard parseExpr("""
proc foo()
proc foo() = discard
""")

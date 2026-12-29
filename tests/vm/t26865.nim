discard """
  cmd: "nim check --hints:off $file"
  action: "reject"
  errormsg: "unhandled exception: x [ValueError]"
"""

# bug #26865: after an unhandled exception the VM ran the `finally` sections
# (and with them the destructors) a second time

static:
  for m in [@[1]]:
    doAssert m.len == 2

proc f() =
  var x = [@[1]]
  raise newException(ValueError, "x")

static: f()

discard """
  targets: "c cpp js"
"""

# The index is evaluated before the statement-list RHS, exactly once.
proc check() =
  var trace = ""
  proc mark(s: string): int =
    trace.add s
    0

  var a = [0, 0]
  a[mark("L")] = (discard mark("R"); 7)
  doAssert trace == "LR"
  doAssert a == [7, 0]

  trace.setLen(0)
  a[mark("L")] = (if mark("C") == 0: (discard mark("R"); 8) else: 9)
  doAssert trace == "LCR"
  doAssert a == [8, 0]

  # The index value is captured before the RHS changes it.
  var i = 0
  a[i] = (i = 1; 9)
  doAssert i == 1
  doAssert a == [9, 0]

  # The RHS can still read the original array.
  trace.setLen(0)
  a[mark("L")] = (discard mark("R"); a[0] + 1)
  doAssert trace == "LR"
  doAssert a == [10, 0]

check()
static: check()

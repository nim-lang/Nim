discard """
  targets: "c cpp"
  matrix: "-d:staticProcIdentityForward; -d:staticProcIdentityReverse"
"""

when defined(staticProcIdentityReverse):
  import mstaticprocidentityright as right
  import mstaticprocidentityleft as left
else:
  import mstaticprocidentityleft as left
  import mstaticprocidentityright as right

static:
  doAssert not (typeof(left.named) is typeof(right.named))
  doAssert not (typeof(left.anonymous) is typeof(right.anonymous))
  doAssert not (typeof(left.generic) is typeof(right.generic))
  doAssert typeof(left.shared) is typeof(right.shared)

doAssert left.named.p[0](3) == 4
doAssert right.named.p[0](3) == 5
doAssert left.anonymous.p[0](3) == 6
doAssert right.anonymous.p[0](3) == 7
doAssert left.generic.p[0](3) == 8
doAssert right.generic.p[0](3) == 9
doAssert left.shared.p[0](3) == 13
doAssert right.shared.p[0](3) == 13

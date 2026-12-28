discard """
  matrix: "--mm:refc; --mm:markAndSweep"
  targets: "c cpp"
  output: '''
false
false
false
false
true
'''
"""

# bug #26882
type
  Base = object of RootObj
    x: int
  Sub = object of Base
  Holder = object
    b: Base

var s = newSeq[Base](1)
echo s[0] of Sub
s.setLen(3)
echo s[2] of Sub
var h = newSeq[Holder](2)
echo h[1].b of Sub
var a = newSeq[array[2, Base]](1)
echo a[0][1] of Sub
var r = newSeq[ref Base](1)
echo r[0] == nil

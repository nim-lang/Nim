discard """
  matrix: "--mm:refc; --mm:orc"
  targets: "c js"
  output: '''
sizeof: 1
alignof: 2
is: true 3
when: 4
when without branch: 9
proc sizeof: 5
proc alignof: 6
proc is: true 7
proc when: 8
generic: true 1 1 3
initializer runs once: 1
'''
"""

# Given a name declared inside an operand that is only checked (#19287),
# When the name is used after the operand,
# Then the declaration has code, so the name has its value at run time and the
# folded result is still right.

var calls = 0
proc f(): int =
  inc calls
  result = 1

# module level
let s1 = sizeof((let k1 = 1; k1))
echo "sizeof: ", k1
doAssert s1 == sizeof(int)

let a1 = alignof((let k2 = 2; k2))
doAssert a1 == alignof(int)
echo "alignof: ", k2

let c1 = (let k3 = 3; k3) is int
echo "is: ", c1, " ", k3

when (let k4 = 4; k4 == 4):
  echo "when: ", k4
else:
  doAssert false

when (let k9 = 9; k9 == 0):
  doAssert false
echo "when without branch: ", k9

proc p() =
  let s = sizeof((let k = 5; k))
  doAssert s == sizeof(int)
  echo "proc sizeof: ", k
  let a = alignof((let k2 = 6; k2))
  doAssert a == alignof(int)
  echo "proc alignof: ", k2
  let c = (let k3 = 7; k3) is int
  echo "proc is: ", c, " ", k3
  when (let k4 = 8; k4 == 8):
    echo "proc when: ", k4
  else:
    doAssert false
p()

proc g[T](x: T) =
  let s = sizeof((let k = x; k))
  let c = (let k2 = x; k2) is T
  when (let k3 = 3; k3 == 3):
    doAssert s == sizeof(T)
    echo "generic: ", c, " ", k, " ", k2, " ", k3
g(1)

# only the declarations run: the initializer is called, the value is not folded away
block:
  let s = sizeof((let kk = f(); kk))
  doAssert s == sizeof(int)
  echo "initializer runs once: ", calls

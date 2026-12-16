discard """
  matrix: "--mm:refc; --mm:orc"
  targets: "c js"
  output: '''
sizeof: 0
alignof: 0
proc sizeof: 0
proc alignof: 0
template: 0
generic: 0
var: []
var: [abc]
macro: 0
shared: 0
shared: 0
nested: 0 0
initializer does not run: 0
const: 8 8
is: true 0
when: 0
when without branch: 0
proc is: true 0
proc when: 0
generic is: true 0 0
is and when: 0
the value of the name: 0
initializer does not run for is and when: 0
'''
"""

# Given a name declared inside the operand of sizeof or alignof, the left
# operand of is or a when condition (#19287),
# When the name is used after the operand,
# Then the backend declares it with the default value of its type, and the
# initializer is not run.

var calls = 0
proc f(): int =
  inc calls
  result = 1

# module level
let s1 = sizeof((let k1 = 1; k1))
doAssert s1 == sizeof(int)
echo "sizeof: ", k1

let a1 = alignof((let k2 = 2; k2))
doAssert a1 == alignof(int)
echo "alignof: ", k2

proc p() =
  let s = sizeof((let k = 5; k))
  doAssert s == sizeof(int)
  echo "proc sizeof: ", k
  let a = alignof((let k2 = 6; k2))
  doAssert a == alignof(int)
  echo "proc alignof: ", k2
p()

# a gensym'ed let of a template
template tmpl(): int =
  let g = 10
  sizeof((let h = g; h))

proc useTemplate() =
  doAssert tmpl() == sizeof(int)
  echo "template: ", 0
useTemplate()

proc g[T](x: T) =
  let s = sizeof((let k = x; k))
  doAssert s == sizeof(T)
  echo "generic: ", k
g(1)

# a var of a managed type can be assigned after the operand
let s2 = sizeof((var ks = "x"; ks))
doAssert s2 == sizeof(string)
echo "var: [", ks, "]"
ks = "a" & "bc"
when defined(c):
  GC_fullCollect()
echo "var: [", ks, "]"

# a macro makes the operand
import std/macros
macro mkOperand(): untyped =
  result = quote do:
    (let km {.inject.} = 11; km)

let sm = sizeof(mkOperand())
doAssert sm == sizeof(int)
echo "macro: ", km

# a module level name that is first used in a routine and then in another
let sh = sizeof((let ksh = 12; ksh))
doAssert sh == sizeof(int)
proc useA() = echo "shared: ", ksh
proc useB() = echo "shared: ", ksh
useA()
useB()

# declarations inside the initializer of a declaration
let sn = sizeof((let kn = (let kn2 = 1; kn2); kn))
doAssert sn == sizeof(int)
echo "nested: ", kn, " ", kn2

# the initializer is not run: a declaration only has the default value
block:
  let s = sizeof((let kk = f(); kk))
  doAssert s == sizeof(int)
  echo "initializer does not run: ", calls

# compile time contexts still fold the call
const cs = sizeof((let kc = 1'i64; kc))
const ca = alignof((let kc2 = 1'i64; kc2))
echo "const: ", cs, " ", ca

# the left operand of 'is' and a 'when' condition
let c1 = (let k3 = 3; k3) is int
echo "is: ", c1, " ", k3

when (let k4 = 4; k4 == 4):
  echo "when: ", k4
else:
  doAssert false

when (let k9 = 9; k9 == 0):
  doAssert false
echo "when without branch: ", k9

proc q() =
  let c = (let k3 = 7; k3) is int
  echo "proc is: ", c, " ", k3
  when (let k4 = 8; k4 == 8):
    echo "proc when: ", k4
  else:
    doAssert false
q()

proc h[T](x: T) =
  let c = (let k2 = x; k2) is T
  when (let k3 = 3; k3 == 3):
    echo "generic is: ", c, " ", k2, " ", k3
  else:
    doAssert false
h(1)

# an `is` in a `when` condition
when ((let ki = 1; ki) is int):
  echo "is and when: ", ki

# the initializer is not run by 'is' or 'when' either
block:
  let c = (let kk = f(); kk) is int
  when (let kw = 5; kw == 5):
    echo "the value of the name: ", kw
  doAssert c
  echo "initializer does not run for is and when: ", calls

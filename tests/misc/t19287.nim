discard """
  matrix: "--mm:refc; --mm:orc"
  targets: "c js"
  output: '''
sizeof: 1
alignof: 2
proc sizeof: 5
proc alignof: 6
template: 0
generic: 1
var: [x]
var: [abc]
macro: 11
shared: 12
shared: 12
nested: 1 1
sizeof runs the initializer: 1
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
generic when: 0
generic when after: 0
generic when: 0
generic when after: 0
generic when else: 0
generic is of T: true [0]
generic is of T: false []
generic when of T: int false
generic when of T: other false
'''
"""

# Given a name declared inside the operand of sizeof or alignof (#19287),
# When the name is used after the operand,
# Then the backend runs the operand like any expression: the name has the value
# of its initializer.
#
# Given a name declared inside the left operand of is or a when condition,
# When the name is used after the operand,
# Then the backend declares it with the default value of its type, and the
# initializer is not run: sem decides these at compile time.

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

# the operand runs, with its side effects
block:
  let before = calls
  let s = sizeof((let kk = f(); kk))
  doAssert s == sizeof(int)
  echo "sizeof runs the initializer: ", calls - before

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
  let before = calls
  let c = (let kk = f(); kk) is int
  when (let kw = 5; kw == 5):
    echo "the value of the name: ", kw
  doAssert c
  echo "initializer does not run for is and when: ", calls - before

# a condition that depends on the type parameter, decided when the generic is
# instantiated
proc ta[T](x: T) =
  when (let w = sizeof(T); w > 0):
    echo "generic when: ", w
  else:
    doAssert false
  echo "generic when after: ", w
ta(1)
ta("s")

proc tb[T](x: T) =
  when (let w2 = sizeof(T); w2 > 100):
    doAssert false
  else:
    echo "generic when else: ", w2
tb(1)

proc tc[T](x: T) =
  echo "generic is of T: ", ((let k = default(T); k) is int), " [", k, "]"
tc(1)
tc("s")

proc td[T](x: T) =
  # the branch is chosen because w3 is true, but the name has the default value
  # of its type, as every name of a checked operand
  when (let w3 = (T is int); w3):
    echo "generic when of T: int ", w3
  else:
    echo "generic when of T: other ", w3
td(1)
td(1.0)

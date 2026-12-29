discard """
  targets: "c cpp js"
"""

# bug #19979: an unnamed tuple built from a `typedesc` param, used as a
# generic argument in a signature

type
  Test[T] = object
    value: T
  Pair[A, B] = object
    a: A
    b: B

proc test(T: typedesc): Test[(T,)] = discard
proc two(T: typedesc): Test[(T, T)] = discard
proc mixed(T: typedesc): Test[(int, T)] = discard
proc nested(T: typedesc): Test[((T,), T)] = discard
proc deep(T: typedesc): Test[Test[(T,)]] = discard
proc inSeq(T: typedesc): seq[Test[(T,)]] = discard
proc param(T: typedesc, x: Test[(T,)]): string = $x
proc pair(T, U: typedesc): Pair[(T,), (U, T)] = discard
proc made(T: typedesc): Test[(T,)] =
  result.value = (default(T),)

doAssert $test(int) == "(value: (0,))"
doAssert test(string) is Test[(string,)]
doAssert two(float) is Test[(float, float)]
doAssert mixed(string) is Test[(int, string)]
doAssert nested(int) is Test[((int,), int)]
doAssert deep(int) is Test[Test[(int,)]]
doAssert inSeq(int) is seq[Test[(int,)]]
doAssert param(int, Test[(int,)](value: (5,))) == "(value: (5,))"
doAssert pair(int, bool) is Pair[(int,), (bool, int)]
doAssert made(char).value is (char,)
doAssert not compiles(param(string, Test[(int,)]()))

static:
  doAssert made(int).value == (0,)

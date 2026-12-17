discard """
  targets: "c cpp js"
"""

type Sig[T] = proc(t: typedesc[T]): int {.nimcall.}

proc choose(t: typedesc[int]): int = 7
proc choose(t: typedesc[string]): int = 12

proc invoke(f: Sig[int]; key: int): int = f(int)
proc invoke(f: Sig[string]; key: string): int = f(string)
proc recover(f: Sig[int]): int = f(int)
proc noMatch(f: Sig[float]): int = f(float)
proc either(f: Sig[int]): int = f(int)
proc either(f: Sig[string]): int = f(string)

doAssert recover(choose) == 7
doAssert invoke(choose, 1) == 7
doAssert invoke(choose, "key") == 12
static:
  doAssert not compiles(noMatch(choose))
  doAssert not compiles(either(choose))

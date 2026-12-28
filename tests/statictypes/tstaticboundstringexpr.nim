discard """
  targets: "c cpp js"
"""

type
  Text[S: static[string]] = object
  Size[N: static[int]] = object
  Suffixed[S: static[string]] = Text[S & "!"]

proc withSuffix[S: static[string]](a: Text[S], b: Text[S & "!"]): string = S
proc withLength[S: static[string]](a: Text[S], b: Size[len(S)]): string = S
proc viaAlias[S: static[string]](a: Text[S], b: Suffixed[S]): string = S
proc nested[S: static[string]](a: Text[S], b: Size[len(S & "!")]): string = S

doAssert withSuffix(Text["a"](), Text["a!"]()) == "a"
doAssert withSuffix(Text[""](), Text["!"]()) == ""
doAssert withLength(Text["abc"](), Size[3]()) == "abc"
doAssert viaAlias(Text["a"](), Text["a!"]()) == "a"
doAssert nested(Text["a"](), Size[2]()) == "a"

static:
  doAssert not compiles(withSuffix(Text["a"](), Text["b!"]()))
  doAssert not compiles(withLength(Text["abc"](), Size[4]()))
  doAssert not compiles(viaAlias(Text["a"](), Text["b!"]()))
  doAssert not compiles(nested(Text["a"](), Size[1]()))

proc choose[S: static[string]](a: Text[S], b: Text[S & "!"]): string = "generic"
proc choose(a: Text["a"], b: Text["a!"]): string = "concrete"
doAssert choose(Text["a"](), Text["a!"]()) == "concrete"

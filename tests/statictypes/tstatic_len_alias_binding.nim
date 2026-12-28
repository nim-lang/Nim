discard """
  action: run
  targets: "c cpp js"
"""

type Text[S: static[string]] = object
type Index[I: static[int]] = object
type Inner[S: static[string]] = Index[S.len]
type Outer[S: static[string]] = Inner[S]
proc use[S: static[string]](a: Text[S], b: Outer[S], c: Text[S]): string = S
doAssert use(Text["abc"](), Index[3](), Text["abc"]()) == "abc"
doAssert use(Text[""](), Index[0](), Text[""]()) == ""
static: doAssert not compiles(use(Text["abc"](), Index[0](), Text["abc"]()))
static: doAssert not compiles(use(Text["abc"](), Index[3](), Text["xyz"]()))

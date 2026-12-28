discard """
  action: run
  targets: "c cpp js"
"""

type Text[S: static[string]] = object
type Index[N: static[int]] = object
type Inner[S: static[string]] = Index[len(S)]
type Outer[S: static[string]] = Inner[S]

proc bound[S: static[string]](text: Text[S], index: Outer[S]): string = S

doAssert bound(Text["abc"](), Index[3]()) == "abc"
doAssert bound(Text[""](), Index[0]()) == ""
doAssert bound(Text["\0é"](), Index[3]()) == "\0é"

static: doAssert not compiles(bound(Text["abc"](), Index[2]()))

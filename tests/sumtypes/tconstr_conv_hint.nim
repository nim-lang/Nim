discard """
  matrix: "--mm:refc; --mm:orc"
  action: run
  output: "Some(val: 4)"
  nimout: '''
tconstr_conv_hint.nim(38, 10) Hint: conversion from string to itself is pointless [ConvFromXtoItselfNotNeeded]
'''
"""

# bug #26830: when the generic parameters of a sum type constructor cannot
# be inferred, the compiler's own error message suggests a type conversion.
# That conversion is load-bearing and must not be flagged as pointless.

type
  Opt[T] = object
    case
    of None: discard
    of Some: val: T
  SomeData = object
    myVal: Opt[int]

proc someSetter(data: var SomeData, val: Opt[int]) =
  data.myVal = val

var data: SomeData

{.hintAsError[ConvFromXtoItselfNotNeeded]:on.}
# a nullary sum type constructor cannot infer the generic parameters, so
# the suggested conversion is required; neither of these may emit the hint:
someSetter(data, Opt[int](None()))
someSetter(data, Opt[int](Some(val: 4)))
{.hintAsError[ConvFromXtoItselfNotNeeded]:off.}

echo data.myVal

# control: a genuinely pointless conversion still emits the hint:
var s = "x"
discard s.string

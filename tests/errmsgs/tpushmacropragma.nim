discard """
  cmd: "nim check --hints:off $file"
  action: "reject"
  nimoutFull: true
  nimout: '''
tpushmacropragma.nim(36, 1) template/generic instantiation from here
tpushmacropragma.nim(35, 8) Error: invalid pragma: tm; 'tm' is a template and macro or template pragmas cannot be pushed
tpushmacropragma.nim(36, 1) template/generic instantiation from here
tpushmacropragma.nim(35, 12) Error: invalid pragma: mc; 'mc' is a macro and macro or template pragmas cannot be pushed
tpushmacropragma.nim(36, 1) template/generic instantiation from here
tpushmacropragma.nim(35, 18) Error: invalid pragma: tm(); 'tm' is a template and macro or template pragmas cannot be pushed
'''
"""

import mpushmacropragma/mcustom except foo

# a custom pragma overloaded with an ordinary template can still be pushed,
# whichever is declared first
template foo(x: int): int = x
template foo() {.pragma.}
template bar() {.pragma.}
template bar(x: int): int = x

{.push foo, bar.}
proc a(): int = 1
{.pop.}

# the template binds its own module's `foo`, not the local one
pushFoo()

template tm(body: untyped) = body
macro mc(body: untyped): untyped = body

# reported only where the pushed pragmas are applied
{.push tm, mc, tm().}
proc b(): int = 1
echo 1
{.pop.}

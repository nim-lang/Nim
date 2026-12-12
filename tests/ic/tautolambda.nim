discard """
  output: '''40 23 @[2, 3]'''
"""

# IC: `auto` param lambdas, cached in another module, keep the body resolved
# at their call site.

import mautolambda

echo viaAuto(), " ", viaAutoDo(3), " ", viaGeneric(@[1, 2])

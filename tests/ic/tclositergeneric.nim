discard """
  description: '''IC: a closure iterator using `typeof` of a captured local survives its enclosing routine being lambda-lifted twice in one process (#26934)'''
  output: '''0'''
"""

import mclositgenc, mclositgenb

echo c1() + c2()

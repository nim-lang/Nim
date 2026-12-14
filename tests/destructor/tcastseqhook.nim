discard """
  output: '''@[1.5, 2.0]'''
"""

# the copy of a `cast[seq[float]](seq[Meters])` operand uses a `=copy` hook that sem lifted (#26928)

import mcastseqhook

echo Track().values(@[Meters(1.5), Meters(2.0)])

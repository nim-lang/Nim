discard """
  description: '''IC: an effect that a closure argument brings into an `.effectsOf` call keeps its type across modules (#26927)'''
  output: '''caught'''
"""

import meffectsofclosure

proc useFoo() {.tags: [MyTag].} =
  foo()

proc useBar() {.raises: [ValueError].} =
  bar(10)

useFoo()
try:
  useBar()
except ValueError:
  echo "caught"

discard """
  action: reject
  errormsg: "routine declaration expected in the new-styled concept, but found: hello"
  line: 9
"""

type
  A = concept
    hello

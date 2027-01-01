discard """
  action: "reject"
  errormsg: "cannot import module 'mcompiles_failing': it has errors that a previous `compiles` ignored"
  line: 11
"""

# this was accepted, and then the C compiler or the linker failed (bug #27212)
when compiles((; import mcompiles_failing)):
  {.error: "the import has to fail".}

import mcompiles_failing
echo failing()

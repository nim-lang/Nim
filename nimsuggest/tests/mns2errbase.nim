# Fails at its top level, in compile-time code (see tns2_import_error).
const answer* = 1

static:
  doAssert answer == 2

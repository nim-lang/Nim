# Fails at its top level with an `{.error.}` pragma (see tns2_import_error_pragma).
const answer* = 1

{.error: "some error".}

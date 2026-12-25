discard """
  action: "reject"
  matrix: "--mm:refc --threads:on -d:threadsafe"
  errormsg: "`-d:threadsafe` is not supported with `--mm:refc`; use `--mm:orc` instead"
  file: "selectors.nim"
"""

# bug #10205
import std/selectors

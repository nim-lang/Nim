discard """
  cmd: "nim check $options $file"
  action: "compile"
  matrix: "--cc:clang; --cc:gcc"
"""

# `config/nim.cfg` sets `cc = gcc`, which used to clobber a command-line
# `--cc:` before the config files' `@if` conditionals were evaluated
# (bug #26943): tcmdlinecc.nim.cfg saw the config's choice, not the
# command line's.
static:
  when defined(clang):
    doAssert defined(cmdlineCCTookClang) and not defined(cmdlineCCTookGcc)
  elif defined(gcc):
    doAssert defined(cmdlineCCTookGcc) and not defined(cmdlineCCTookClang)
  else:
    doAssert false

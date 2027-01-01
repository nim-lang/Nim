discard """
  output: '''
init of plugin
plugin
'''
  targets: "c cpp js"
"""

# bug #27212: the code of `mcompiles_plugin` was missing because it is first
# imported after the error in `mcompiles_failing`.

when compiles((; import mcompiles_failing)):
  {.error: "the import has to fail".}

# the module is cached, but it still has errors:
when compiles((; import mcompiles_failing)):
  {.error: "the second import has to fail too".}

import mcompiles_plugin
echo pluginName()

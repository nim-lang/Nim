discard """
  description: '''IC applies a module's localPassC options to every C file the module is split into (#26826)'''
  output: '''1
42
44
45
46'''
"""

# `-d:icCPartBytes:1` is in `tlocalpasscsplit_temp.nim.cfg`.
import mlocalpasscsplit
echo first()
echo getFoo()
echo getFoo2()
echo getFoo3()
echo getFoo4()

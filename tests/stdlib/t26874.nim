discard """
  cmd: "nim c --threads:on -d:ssl --mm:orc $file"
  disabled: "windows"
"""

# bug #26874

import std/[assertions, httpclient, typedthreads]

when defined(posix):
  import std/posix
  when defined(linux):
    import std/[strutils, syncio]

  proc rssKb(): int =
    when defined(linux):
      try:
        let fields = readFile("/proc/self/statm").splitWhitespace()
        if fields.len < 2:
          return -1
        let pageSize = sysconf(SC_PAGESIZE)
        if pageSize <= 0:
          return -1
        result = parseInt(fields[1]) * pageSize div 1024
      except CatchableError:
        result = -1
    else:
      var usage: Rusage
      if getrusage(RUSAGE_SELF, addr usage) != 0:
        return -1
      when defined(macosx):
        result = int(usage.ru_maxrss) div 1024
      else:
        result = int(usage.ru_maxrss)

proc worker(x: int) {.thread.} =
  let client = newHttpClient()
  client.close()

proc runThreads(count: int) =
  for i in 1..count:
    var thread: Thread[int]
    createThread(thread, worker, i)
    joinThread(thread)

when defined(posix):
  runThreads(10)
  let baseline = rssKb()
  runThreads(40)
  let current = rssKb()
  if baseline < 0 or current < 0:
    echo "RSS measurement unavailable; skipping leak assertion"
  else:
    let growth = current - baseline
    doAssert growth < 10 * 1024,
      "default SSL contexts leaked by short-lived threads: RSS grew by " &
      $growth & " KB"

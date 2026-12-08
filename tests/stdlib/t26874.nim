discard """
  cmd: "nim c --threads:on -d:ssl --mm:orc $file"
  disabled: "windows"
"""

# bug #26874

import std/[assertions, httpclient, os, osproc, strutils, typedthreads]

proc rssKb(): int =
  let output = execProcess("ps", args = ["-o", "rss=", "-p", $getCurrentProcessId()],
    options = {poUsePath})
  parseInt(output.strip())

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
  let growth = rssKb() - baseline
  doAssert growth < 10 * 1024,
    "default SSL contexts leaked by short-lived threads: RSS grew by " &
    $growth & " KB"

## Balance package CI batches by estimated running time rather than package count.
## Estimates include cloning, dependency installation and the package's test command.
## Update the slow-package estimates from successful Packages CI logs when needed.
## Initial measurements: https://github.com/nim-lang/Nim/actions/runs/37336005489
## Updated from three runs with a warm ccache (median per package):
## https://github.com/jasagiri/Nim/actions/runs/46230203493 (attempt 2) and
## https://github.com/jasagiri/Nim/actions/runs/46240571903 (attempts 1 and 2)

import std/algorithm

const packageDurations = [
  (name: "alea", linux: 16, macos: 32),
  (name: "arraymancer", linux: 45, macos: 52),
  (name: "bigints", linux: 23, macos: 26),
  (name: "bncurve", linux: 24, macos: 32),
  (name: "chronos", linux: 115, macos: 100),
  (name: "confutils", linux: 188, macos: 176),
  (name: "constantine", linux: 46, macos: 57),
  (name: "datamancer", linux: 112, macos: 191),
  (name: "docopt", linux: 18, macos: 18),
  (name: "eth", linux: 53, macos: 50),
  (name: "faststreams", linux: 55, macos: 59),
  (name: "ggplotnim", linux: 74, macos: 93),
  (name: "httputils", linux: 17, macos: 37),
  (name: "json_rpc", linux: 310, macos: 251),
  (name: "json_serialization", linux: 70, macos: 89),
  (name: "lockfreequeues", linux: 49, macos: 103),
  (name: "metrics", linux: 121, macos: 151),
  (name: "nat_traversal", linux: 12, macos: 37),
  (name: "netty", linux: 10, macos: 29),
  (name: "nimcrypto", linux: 138, macos: 199),
  (name: "NimData", linux: 18, macos: 36),
  (name: "nimib", linux: 42, macos: 56),
  (name: "nimlsp", linux: 38, macos: 44),
  (name: "nimPNG", linux: 20, macos: 28),
  (name: "nimterop", linux: 122, macos: 10),
  (name: "nitter", linux: 39, macos: 50),
  (name: "noise", linux: 22, macos: 28),
  (name: "norm", linux: 14, macos: 25),
  (name: "normalize", linux: 23, macos: 37),
  (name: "numericalnim", linux: 33, macos: 32),
  (name: "pixie", linux: 123, macos: 10),
  (name: "presto", linux: 62, macos: 96),
  (name: "prologue", linux: 22, macos: 34),
  (name: "serialization", linux: 21, macos: 36),
  (name: "ssz_serialization", linux: 118, macos: 168),
  (name: "stew", linux: 60, macos: 48),
  (name: "taskpools", linux: 226, macos: 131),
  (name: "testutils", linux: 74, macos: 53),
  (name: "toml_serialization", linux: 42, macos: 31),
  (name: "unittest2", linux: 236, macos: 276),
  (name: "weave", linux: 129, macos: 10),
  (name: "web3", linux: 60, macos: 102),
  (name: "websock", linux: 42, macos: 56)
]

func estimatedDuration(name, platform: string): int =
  for duration in packageDurations:
    if duration.name == name:
      return if platform == "macosx": duration.macos else: duration.linux
  result = 10 # Most small packages take less than ten seconds, including setup.

proc weightedBatchAssignments(names: openArray[string], durations: openArray[int],
    batchCount: int): seq[int] =
  doAssert batchCount > 0
  doAssert names.len == durations.len
  type WeightedPackage = tuple[index: int, name: string, seconds: int]
  var ordered: seq[WeightedPackage]
  for index, name in names:
    ordered.add (index, name, durations[index])
  ordered.sort(proc(a, b: WeightedPackage): int =
    result = cmp(b.seconds, a.seconds)
    if result == 0:
      result = cmp(a.name, b.name)
  )

  result = newSeq[int](names.len)
  var loads = newSeq[int](batchCount)
  for package in ordered:
    var batch = 0
    for candidate in 1..<batchCount:
      if loads[candidate] < loads[batch]:
        batch = candidate
    result[package.index] = batch
    loads[batch] += package.seconds

proc packageBatchAssignments*(names: openArray[string], batchCount: int,
    platform = hostOS): seq[int] =
  ## Return one batch index per package. Schedule the longest packages first,
  ## each into the batch with the lowest estimated load. Ties use package names
  ## and then batch indices, so all runners compute the same partition.
  var durations: seq[int]
  for name in names:
    durations.add estimatedDuration(name, platform)
  result = weightedBatchAssignments(names, durations, batchCount)

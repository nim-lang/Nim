## Keeps one GitHub Actions cache entry per CI job: after a job saved its ccache under `--key`,
## deletes the entries whose key starts with `--prefix` and that were created before it.
##
## Every devel push saves a new ccache entry for each job, and the repository's 10 GB hold only
## about two pushes of them, so GitHub evicted entries before the next run could read them; the
## slowest jobs (macOS) were hit most.
##
## Uses the `gh` CLI with `GH_TOKEN` and `GITHUB_REPOSITORY`; the job needs `actions: write`.
## Exit code 0 when nothing had to be deleted or every deletion worked, 1 otherwise.
##
## Usage: ccache_prune --prefix:ccache-Linux_amd64- --key:ccache-Linux_amd64-<sha>

import std/[json, os, osproc, parseopt, streams, strutils]

type
  CacheEntry* = object
    id*: BiggestInt
    key*: string
    createdAt*: string ## ISO 8601 in UTC, as gh prints it: 2026-12-09T11:57:00.59551Z

proc parseEntries*(listing: string): seq[CacheEntry] =
  ## The entries of `gh cache list --json id,key,createdAt`.
  for e in parseJson(listing):
    result.add CacheEntry(id: e["id"].getBiggestInt, key: e["key"].getStr,
                          createdAt: e["createdAt"].getStr)

proc instant*(createdAt: string): string =
  ## A string whose order is the time order. gh prints a fraction of a second with a varying
  ## number of digits ("00.59551Z", "15.831559Z"), so the text itself does not sort by time.
  let z = if createdAt.endsWith('Z'): createdAt[0 ..< ^1] else: createdAt
  let dot = z.find('.')
  if dot < 0:
    result = z & "." & repeat('0', 9)
  else:
    let frac = z[dot + 1 .. ^1]
    result = z[0 ..< dot] & "." & frac & repeat('0', max(0, 9 - frac.len))

proc olderThan*(entries: openArray[CacheEntry], key: string): tuple[listed: bool, ids: seq[BiggestInt]] =
  ## Whether `key` is listed, and the ids of the other entries created before it.
  var own = ""
  for e in entries:
    if e.key == key:
      result.listed = true
      own = instant(e.createdAt)
  if not result.listed: return
  for e in entries:
    if e.key != key and instant(e.createdAt) < own:
      result.ids.add e.id

proc run(args: openArray[string]): tuple[output: string, code: int] =
  ## Runs gh; its stdout is returned, its stderr is copied to the job log (gh writes little there).
  let p = startProcess("gh", args = args, options = {poUsePath})
  defer: p.close()
  let output = p.outputStream.readAll()
  let err = p.errorStream.readAll()
  result = (output, p.waitForExit())
  if err.len > 0: stderr.write err

proc main() =
  var prefix, key = ""
  for kind, name, value in getopt():
    case kind
    of cmdLongOption:
      case name
      of "prefix": prefix = value
      of "key": key = value
      else: quit "ccache_prune: unknown option --" & name
    else: quit "ccache_prune: usage: ccache_prune --prefix:P --key:K"
  let repo = getEnv("GITHUB_REPOSITORY")
  if prefix.len == 0 or key.len == 0 or repo.len == 0:
    quit "ccache_prune: --prefix, --key and GITHUB_REPOSITORY are required"
  if not key.startsWith(prefix):
    quit "ccache_prune: --key " & key & " does not start with --prefix " & prefix
  let listing = run(["cache", "list", "-R", repo, "--key", prefix, "--limit", "100",
                     "--json", "id,key,createdAt"])
  if listing.code != 0: quit "ccache_prune: gh cache list failed", listing.code
  let (listed, ids) = olderThan(parseEntries(listing.output), key)
  if not listed:
    echo "::warning::", key, " is not listed; nothing deleted"
    return
  var failed = 0
  for id in ids:
    echo "deleting cache ", id
    if run(["cache", "delete", "-R", repo, $id]).code != 0: inc failed
  if failed > 0:
    echo "::warning::", failed, " of ", ids.len, " older entries could not be deleted"
    quit 1

when isMainModule:
  main()

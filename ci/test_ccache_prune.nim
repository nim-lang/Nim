# Tests of ci/ccache_prune.nim: which cache entries a job deletes after saving its own.
import std/unittest
import ccache_prune

suite "ccache_prune":
  test "deletes only the entries created before the one this run saved":
    let entries = parseEntries("""[
      {"createdAt":"2026-12-08T10:00:00.5Z","id":1,"key":"ccache-L-aaa"},
      {"createdAt":"2026-12-09T11:57:00.59551Z","id":2,"key":"ccache-L-bbb"},
      {"createdAt":"2026-12-09T12:30:00.1Z","id":3,"key":"ccache-L-ccc"}]""")
    let r = olderThan(entries, "ccache-L-bbb")
    check r.listed
    check r.ids == @[BiggestInt 1]

  test "an entry that is not listed deletes nothing":
    let r = olderThan(parseEntries("""[{"createdAt":"2026-12-08T10:00:00Z","id":1,"key":"ccache-L-aaa"}]"""), "ccache-L-zzz")
    check not r.listed
    check r.ids.len == 0

  test "fractions of a second with different numbers of digits keep the time order":
    # as text, "00.59551Z" sorts before "00.5955Z" although it is later
    check instant("2026-12-09T11:57:00.5955Z") < instant("2026-12-09T11:57:00.59551Z")
    check instant("2026-12-09T11:57:00Z") < instant("2026-12-09T11:57:00.000001Z")
    let r = olderThan(parseEntries("""[
      {"createdAt":"2026-12-09T11:57:00.59551Z","id":1,"key":"ccache-L-later"},
      {"createdAt":"2026-12-09T11:57:00.5955Z","id":2,"key":"ccache-L-own"}]"""), "ccache-L-own")
    check r.ids.len == 0

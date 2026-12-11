discard """
  matrix: "--mm:refc; --mm:orc"
"""

import std/editdistance
import std/[random, unicode]
import std/assertions

doAssert editDistance("", "") == 0
doAssert editDistance("kitten", "sitting") == 3 # from Wikipedia
doAssert editDistance("flaw", "lawn") == 2 # from Wikipedia

doAssert editDistance("привет", "превет") == 1
doAssert editDistance("Åge", "Age") == 1
# editDistance, one string is longer in bytes, but shorter in rune length
# first string: 4 bytes, second: 6 bytes, but only 3 runes
doAssert editDistance("aaaa", "×××") == 4

block veryLongStringEditDistanceTest:
  const cap = 256
  var
    s1 = newStringOfCap(cap)
    s2 = newStringOfCap(cap)
  while len(s1) < cap:
    s1.add 'a'
  while len(s2) < cap:
    s2.add 'b'
  doAssert editDistance(s1, s2) == cap

block combiningCodePointsEditDistanceTest:
  const s = "A\xCC\x8Age"
  doAssert editDistance(s, "Age") == 1

doAssert editDistanceAscii("", "") == 0
doAssert editDistanceAscii("kitten", "sitting") == 3 # from Wikipedia
doAssert editDistanceAscii("flaw", "lawn") == 2 # from Wikipedia


doAssert(editDistance("prefix__hallo_suffix", "prefix__hallo_suffix") == 0)
doAssert(editDistance("prefix__hallo_suffix", "prefix__hallo_suffi1") == 1)
doAssert(editDistance("prefix__hallo_suffix", "prefix__HALLO_suffix") == 5)
doAssert(editDistance("prefix__hallo_suffix", "prefix__ha_suffix") == 3)
doAssert(editDistance("prefix__hallo_suffix", "prefix") == 14)
doAssert(editDistance("prefix__hallo_suffix", "suffix") == 14)
doAssert(editDistance("prefix__hallo_suffix", "prefix__hao_suffix") == 2)
doAssert(editDistance("main", "malign") == 2)

proc naive(a, b: seq[Rune]): int =
  ## textbook Levenshtein distance, the reference for the randomized blocks
  var d = newSeq[seq[int]](a.len + 1)
  for i in 0 .. a.len:
    d[i] = newSeq[int](b.len + 1)
    d[i][0] = i
  for j in 0 .. b.len: d[0][j] = j
  for i in 1 .. a.len:
    for j in 1 .. b.len:
      d[i][j] = min(min(d[i - 1][j] + 1, d[i][j - 1] + 1),
                    d[i - 1][j - 1] + (if a[i - 1] == b[j - 1]: 0 else: 1))
  d[a.len][b.len]

proc randomString(r: var Rand, alphabet: openArray[string], n: int): string =
  for i in 0 ..< n: result.add alphabet[r.rand(alphabet.high)]

block asciiExamples:
  doAssert editDistanceAscii("Kitten", "Bitten") == 1
  doAssert editDistanceAscii("", "") == 0
  doAssert editDistanceAscii("abc", "") == 3
  doAssert editDistanceAscii("", "abc") == 3
  doAssert editDistanceAscii("a", "b") == 1
  doAssert editDistanceAscii("a", "a") == 0
  doAssert editDistanceAscii("a", "ba") == 1
  doAssert editDistanceAscii("a", "bb") == 2
  doAssert editDistanceAscii("ba", "a") == 1
  doAssert editDistanceAscii("bb", "a") == 2

block unicodeMultiByte:
  doAssert editDistance("é", "e") == 1
  doAssert editDistance("日本語", "日本") == 1
  doAssert editDistance("日本語", "日本人") == 1
  doAssert editDistance("a日b", "aéb") == 1
  doAssert editDistance("日", "日日日") == 2
  doAssert editDistance("日", "本日本") == 2
  doAssert editDistance("日", "本本") == 2

block unicodeMatchesNaive:
  var r = initRand(12345)
  let alphabets = [@["a", "b"], @["a", "b", "c", "d"], @["a", "é", "日", "b", "😀"]]
  for it in 0 ..< 3000:
    let alphabet = alphabets[it mod 3]
    let a = randomString(r, alphabet, r.rand(0 .. 9))
    let b = randomString(r, alphabet, r.rand(0 .. 9))
    let want = naive(toRunes(a), toRunes(b))
    doAssert editDistance(a, b) == want
    doAssert editDistance(b, a) == want

block asciiMatchesNaive:
  var r = initRand(54321)
  let alphabets = [@["a", "b"], @["a", "b", "c", "d"]]
  for it in 0 ..< 3000:
    let alphabet = alphabets[it mod 2]
    let a = randomString(r, alphabet, r.rand(0 .. 9))
    let b = randomString(r, alphabet, r.rand(0 .. 9))
    let want = naive(toRunes(a), toRunes(b))
    doAssert editDistanceAscii(a, b) == want
    doAssert editDistanceAscii(b, a) == want

block longStringsMatchNaive:
  var r = initRand(99)
  let alphabet = @["a", "b", "c", "d"]
  for it in 0 ..< 300:
    let a = randomString(r, alphabet, r.rand(10 .. 40))
    let b = randomString(r, alphabet, r.rand(10 .. 40))
    let want = naive(toRunes(a), toRunes(b))
    doAssert editDistance(a, b) == want
    doAssert editDistanceAscii(a, b) == want

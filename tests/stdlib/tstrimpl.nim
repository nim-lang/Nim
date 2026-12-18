discard """
  matrix: "--mm:refc; --mm:orc"
"""

import std/private/strimpl

import std/assertions

doAssert find(cstring"Hello Nim", cstring"Nim") == 6
doAssert find(cstring"Hello Nim", cstring"N") == 6
doAssert find(cstring"Hello Nim", cstring"I") == -1
doAssert find(cstring"Hello Nim", cstring"O") == -1

block cmpNimIdentifierComparesFirstCharacterExactly:
  doAssert cmpNimIdentifier("Abc", "abc") != 0
  doAssert cmpNimIdentifier("abc", "Abc") != 0
  doAssert cmpNimIdentifier(cstring"Abc", cstring"abc") != 0

block cmpNimIdentifierIgnoresCaseAndUnderscoresAfterTheFirstCharacter:
  doAssert cmpNimIdentifier("aBC", "abc") == 0
  doAssert cmpNimIdentifier("a_b_C", "abc") == 0
  doAssert cmpNimIdentifier(cstring"a_b_C", cstring"abc") == 0

block cmpNimIdentifierOrdersLikeStrings:
  doAssert cmpNimIdentifier("abc", "abd") < 0
  doAssert cmpNimIdentifier("abd", "abc") > 0
  doAssert cmpNimIdentifier("abc", "abcd") < 0
  doAssert cmpNimIdentifier("abcd", "abc") > 0
  doAssert cmpNimIdentifier("", "a") < 0
  doAssert cmpNimIdentifier("a", "") > 0
  doAssert cmpNimIdentifier("", "") == 0

block findCharInRange:
  doAssert find(cstring"hello", 'l') == 2
  doAssert find(cstring"hello", 'l', 3) == 3
  doAssert find(cstring"hello", 'h') == 0
  doAssert find(cstring"hello", 'o') == 4
  doAssert find(cstring"hello", 'z') == -1
  doAssert find(cstring"hello", 'l', 4) == -1
  # both ends of start..last are included
  doAssert find(cstring"hello", 'l', 0, 1) == -1
  doAssert find(cstring"hello", 'l', 0, 2) == 2
  doAssert find(cstring"hello", 'o', 0, 3) == -1
  doAssert find(cstring"abcabc", 'c', 3, 5) == 5
  doAssert find(cstring"abcabc", 'c', 3, 4) == -1
  doAssert find(cstring"hello", 'l', 2, 2) == 2
  doAssert find(cstring"hello", 'o', 3, 3) == -1

block findSubstringFromStart:
  doAssert find(cstring"hello world", cstring"wor") == 6
  doAssert find(cstring"hello world", cstring"hello") == 0
  doAssert find(cstring"hello world", cstring"xyz") == -1
  doAssert find(cstring"hello", cstring"hello") == 0
  doAssert find(cstring"hello", cstring"llo") == 2
  doAssert find(cstring"abc", cstring"abcd") == -1

block findSubstringReportsIndexFromTheStartOfTheString:
  doAssert find(cstring"hello world", cstring"wor", 7) == -1
  doAssert find(cstring"hello world", cstring"o", 5) == 7
  doAssert find(cstring"abc", cstring"abc", 1) == -1
  doAssert find(cstring"abc", cstring"bc", 1) == 1
  doAssert find(cstring"abc", cstring"c", 2) == 2
  doAssert find(cstring"abcabc", cstring"abc", 1) == 3
  doAssert find(cstring"hello", cstring"lo", 3) == 3
  doAssert find(cstring"hello", cstring"lo", 4) == -1
  doAssert find(cstring"hello", cstring"ello", 1) == 1
  doAssert find(cstring"hello", cstring"ello", 2) == -1

block findSubstringStartingBeyondTheEnd:
  doAssert find(cstring"abc", cstring"bc", 10) == -1
  doAssert find(cstring"abc", cstring"bc", 3) == -1

block findSingleCharacterSubstringInRange:
  doAssert find(cstring"hello", cstring"l", 0, 1) == -1
  doAssert find(cstring"hello", cstring"l", 0, 2) == 2

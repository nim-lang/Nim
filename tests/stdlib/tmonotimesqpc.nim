discard """
  targets: "c"
"""

import std/monotimes {.all.}
import std/assertions

block: # bug #27148
  func ns(ticks, frequency: uint64): int64 =
    qpcTicksToNanoseconds(ticks, frequency)

  # Frequencies which do not divide one billion.
  doAssert ns(1, 24_000_000) == 41
  doAssert ns(3, 24_000_000) == 125
  doAssert ns(23_999_999, 24_000_000) == 999_999_958
  doAssert ns(24_000_000, 24_000_000) == 1_000_000_000
  doAssert ns(240_000_000, 24_000_000) == 10_000_000_000
  doAssert ns(14_318_180, 14_318_180) == 1_000_000_000
  doAssert ns(19_200_000, 19_200_000) == 1_000_000_000

  # Whole seconds and a partial second after a long uptime.
  let day = 24_000_000'u64 * 86_400
  doAssert ns(day + 3, 24_000_000) == 86_400_000_000_125

  # The usual 10 MHz case and a higher frequency stay precise.
  doAssert ns(123, 10_000_000) == 12_300
  doAssert ns(8, 3_200_000_000'u64) == 2
  doAssert ns(3_200_000_000'u64, 3_200_000_000'u64) == 1_000_000_000

  # The fallback must not overflow when even the remainder is large.
  let frequency = 32_000_000_000'u64
  doAssert ns(frequency * 3 div 4, frequency) == 750_000_000
  doAssert ns(frequency + frequency div 2, frequency) == 1_500_000_000

  # Even the largest possible frequency preserves the integer floor.
  doAssert ns(high(uint64) - 1, high(uint64)) == 999_999_999
  doAssert ns(high(uint64) div 3, high(uint64)) == 333_333_333
  doAssert ns(high(uint64), high(uint64)) == 1_000_000_000

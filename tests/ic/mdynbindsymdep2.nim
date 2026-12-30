proc over*(x: string): string = "dep2 " & x   # excluded by `mdynbindsym`
proc dep2Private(x: int): int = x + 7

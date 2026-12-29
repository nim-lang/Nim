type Holder*[p: static[tuple]] = object

proc sharedStep*(x: int): int = x + 10
proc offset*[delta: static[int]](x: int): int = x + delta

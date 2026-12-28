type Box[N: static[int]] = object
proc f[N,D: static[int]](a: Box[N], b: Box[D], c: Box[N+D]): int = 1
proc f[N,D: static[int]](a: Box[N], b: Box[D], c: Box[N-D]): int = 2
doAssert f(Box[high(int)](), Box[1](), Box[high(int)-1]()) == 2
doAssert f(Box[7](), Box[2](), Box[9]()) == 1

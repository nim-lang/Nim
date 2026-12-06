template foo*() {.pragma.}

template pushFoo*() =
  {.push foo.}
  proc inTemplate(): int = 1
  {.pop.}

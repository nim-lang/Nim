discard """
  targets: "c cpp"
  matrix: "--mm:arc; --mm:orc"
  output: '''
fruity
juicy
'''
"""

# The table of a type whose base method is only reached through the table:
# the C++ backend wrote the table before the method had a name, `{((void*) )}`.
type
  Fruit = object of RootObj
    name: string
  Apple = object of Fruit
  Pear = object of Fruit

method eat(f: Fruit) {.base.} =
  raise newException(Exception, "PURE VIRTUAL CALL")

method eat(f: Apple) =
  echo "fruity"

method eat(f: Pear) =
  echo "juicy"

proc feed(f: Fruit) = eat(f)

# an object assignment asks for the type info of Fruit (the slicing check)
# before anything else names the base method
var x = Fruit(name: "x")
var y: Fruit
y = x

feed(Apple(name: "a"))
feed(Pear(name: "b"))

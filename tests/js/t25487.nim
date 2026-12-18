discard """
  action: compile
"""

import std/dom

block: # bug #25487
  let parent = document.createElement("div")
  let child = document.createElement("span")
  parent.appendChild(child)
  doAssert parent.contains(child)
  doAssert child.isEqualNode(child.cloneNode(true))
  doAssert child.isSameNode(child)

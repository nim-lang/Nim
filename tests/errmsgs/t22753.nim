discard """
cmd: "nim check --hints:off $file"
action: "reject"
nimoutFull: true
nimout: '''
t22753.nim(15, 13) Error: array expects two type parameters
t22753.nim(16, 1) Error: expression 'x' has no type (or is ambiguous)
t22753.nim(16, 1) Error: expression 'x' has no type (or is ambiguous)
t22753.nim(16, 1) Error: expression 'x' has no type (or is ambiguous)
t22753.nim(16, 2) Error: expression '' has no type (or is ambiguous)
t22753.nim(16, 2) Error: '' cannot be assigned to
'''
"""

var x: array[3] # bug #22753
x[0] = 9

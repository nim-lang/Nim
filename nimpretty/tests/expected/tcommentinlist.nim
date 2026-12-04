# bug #26694: a comment line inside a list or a condition must not change the
# indentation of the lines after it
from std/strutils import contains

proc anyOf(s: string, parts: openArray[string]): bool =
  for part in parts:
    if part in s: return true

proc classify(p: string): string =
  if p.anyOf([".aws", "aws.json", "aws.yml", "aws.yaml", "credential", ".ssh", "id_rsa",
              "id_ed25519", ".npmrc",
              # keys for paid APIs
              "anthropic", "openai"]):
    return "creds"
  return "other"

echo classify("/.aws/credentials")

proc check(a, b: bool): string =
  if a and
      # a comment line inside the condition
      b:
    return "both"
  return "not both"

echo check(true, true)

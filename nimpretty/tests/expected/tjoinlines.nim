# bug #26691: `and` at the end of a joined line keeps its space
import std/json

let after = %*[{"rule": {"chain": "nginwho", "expr": [1, 2, 3]}}]
block:
  block:
    var rules: seq[string]
    for node in after:
      if node.contains("rule") and node["rule"]["chain"].getStr() ==
          "nginwho" and node["rule"]["expr"].len > 2:
        rules.add("match")
    echo rules

# bug #26692: a binary `&` at the end of a joined line keeps its space
proc makeCommand(name, key, cert: string): string =
  result = "openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=" &
      name & " -addext subjectAltName=IP:127.0.0.1 -keyout " & key & " -out " &
          cert &
      " 2>/dev/null"

echo makeCommand("example", "key.pem", "cert.pem")

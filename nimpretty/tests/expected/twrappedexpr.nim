# bug #26693: joining the lines of a wrapped expression must not leave an
# empty line and a line at column 0
from std/os import quoteShell, `/`

proc run(args: string): (string, int) = (args, 0)

let tempDir = "/tmp/nginwho"
let (output, exitCode) = run("--processNginxLogs --serve --rootDir=" &
    quoteShell(tempDir) & " --port=18557" &
    " --logFilePath=" & quoteShell(tempDir / "access.log") & " --dbPath=" &
        quoteShell(tempDir / "x.db"))
echo output, " ", exitCode

let dbPath = tempDir / "x.db"
block:
  block:
    let (output, exitCode) = run("--processNginxLogs --serve --root=" &
        quoteShell(tempDir) & " --port=18557" &
        " --logPath=" & quoteShell(tempDir / "access.log") & " --dbPath=" &
            quoteShell(dbPath))
    echo output, " ", exitCode

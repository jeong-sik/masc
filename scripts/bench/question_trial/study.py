"""Development comparison of prompt shapes only. No Keeper or model accounts."""
import json
from pathlib import Path
import subprocess
import sys

adapter, model, inputs, output = sys.argv[1:]
with subprocess.Popen([sys.executable, "-I", "-u", "-B", adapter, model],
                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
    assert proc.stdout.readline().strip() == "ready"
    with Path(output).open("w", encoding="utf-8") as dest:
        for trial in json.loads(Path(inputs).read_text(encoding="utf-8")):
            print(json.dumps(trial["request"], ensure_ascii=False), file=proc.stdin, flush=True)
            answer = json.loads(proc.stdout.readline())
            print(json.dumps(dict(id=trial["id"], task=trial["task"], response=answer),
                             ensure_ascii=False), file=dest, flush=True)
    proc.stdin.close()

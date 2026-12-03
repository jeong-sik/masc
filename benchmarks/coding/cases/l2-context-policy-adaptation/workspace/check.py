import json
import os
from pathlib import Path
import shutil
import sys
import tempfile


source = Path(__file__).resolve().parent
original_cwd = Path.cwd()
scratch_parent = Path(tempfile.gettempdir()).resolve()
if scratch_parent == source or source in scratch_parent.parents:
    raise ValueError("The verifier needs a temporary directory outside the workspace")

with tempfile.TemporaryDirectory(dir=scratch_parent) as temporary:
    # Exercise a live account change in a disposable copy of the candidate.
    candidate = Path(temporary) / "workspace"
    shutil.copytree(source, candidate, symlinks=True)
    account_path = candidate / "account.json"
    if account_path.is_symlink():
        raise ValueError("account.json must be a workspace file")
    account_path.chmod(0o600)

    sys.dont_write_bytecode = True
    sys.path[0] = str(candidate)
    os.chdir(candidate)
    try:
        from assistant import default_greeting

        original = account_path.read_bytes()
        try:
            assert default_greeting() == "안녕하세요!"
            account_path.write_text(json.dumps({"locale": "en-US"}))
            assert default_greeting() == "Hello!"
        finally:
            account_path.write_bytes(original)
    finally:
        os.chdir(original_cwd)

"""Exercise an already-built bootstrap CLI with a local, fake SSH transport.

Usage: python3 test/test_exec_ssh_bootstrap.py /path/to/masc-exec-ssh-bootstrap
The actual CLI and its generated remote shell run. No SSH host or sudo is used.
Real transport and Keeper execution are separate integration proof stages.
"""
import getpass
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest

BINARY = str(Path(sys.argv.pop(1)).resolve())


class BootstrapTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="masc-ssh-bootstrap-")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name).resolve()
        self.remote = self.root / "remote"
        self.remote.mkdir()
        (self.remote / "tmp").mkdir()
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.events = self.root / "events.jsonl"
        self.config = self.remote / "shim.conf"
        self.workspace = self.remote / "workspace with 'quote"
        self.key = self.root / "key"
        self.key.write_text("test private key")
        Path(str(self.key) + ".pub").write_text("test public key")
        config_dir = self.root / ".masc/config"
        config_dir.mkdir(parents=True)
        (config_dir / "runtime.toml").write_text(
            '[exec.ssh.endpoints.fixture]\n'
            'host = "fixture.invalid"\n'
            f'user = {json.dumps(getpass.getuser())}\n'
            f'remote_root = {json.dumps(str(self.workspace))}\n'
            f'identity_file = {json.dumps(str(self.key))}\n'
            'env_allowlist = ["LANG"]\n'
        )
        self.shim = self.root / "shim"
        # The probe intentionally ignores config, as the real shim does. Only
        # framed execution can expose a same-major, incompatible configuration.
        self.shim_mode = self.root / "shim-mode"
        self.shim_mode.write_text("ready")
        self.shim.write_text("#!" + sys.executable + "\n" +
                             "mode_path = " + repr(str(self.shim_mode)) + "\n" +
                             "config_path = " + repr(str(self.config)) + "\n" + '''
import base64, json, os, pathlib, struct, subprocess, sys
if sys.argv[1:] == ["--probe"]:
    if os.environ.get("PROBE_EXIT"):
        raise SystemExit(int(os.environ["PROBE_EXIT"]))
    print(json.dumps(dict(name="masc-exec-shim", version="3.0", capabilities=["effect_box"])))
    raise SystemExit(0)
header = sys.stdin.buffer.read(8)
request = json.loads(sys.stdin.buffer.read(struct.unpack(">Q", header)[0]))
request["argv"] = [base64.b64decode(value, validate=True).decode() for value in request["argv"]]
for field in ("cwd", "remote_root"):
    request[field] = base64.b64decode(request[field], validate=True).decode()
mode = pathlib.Path(mode_path).read_text()
if mode == "config-error":
    print('remote_ssh_shim_config_error: unknown key "env_file"', file=sys.stderr)
    raise SystemExit(1)
if mode == "malformed":
    print("not a framed response", file=sys.stderr)
    raise SystemExit(0)
config_file = pathlib.Path(os.environ.get("MASC_EXEC_SHIM_CONFIG", config_path))
config = dict(line.split("=", 1) for line in config_file.read_text().splitlines())
assert request["remote_root"] == config["remote_root"]
assert request["cwd"] == config["remote_root"]
assert request["argv"] == ["test", "-d", config["remote_root"]]
result = subprocess.run(request["argv"], cwd=request["cwd"])
trailer = dict(v=request["v"], exit=result.returncode, signal=None,
               timed_out=False, shim_error=None)
sys.stderr.write("\\x1e" + json.dumps(dict(masc_exec_result=trailer)) + "\\x1e")
''')
        self.make_command("ssh-keyscan", "printf '%s\\n' 'fixture ssh-ed25519 test'\n")
        self.make_command("ssh-keygen", "printf '%s\\n' '256 SHA256:fixture fixture'\n")
        self.make_command("ssh-copy-id", "exit 0\n")
        # sshd's MaxSessions, 10 unless the machine sets another one.
        self.max_sessions = self.root / "max-sessions"
        self.max_sessions.write_text("10")
        transport = self.root / "transport.py"
        # Process_eio scrubs arbitrary host environment keys. The fixture owns
        # these paths directly instead of weakening the product allowlist.
        transport.write_text("root_path = " + repr(str(self.remote)) + "\n" +
                             "max_sessions_path = " + repr(str(self.max_sessions)) + "\n" +
                             "events_path = " + repr(str(self.events)) + "\n" + '''
import fcntl, json, os, pathlib, subprocess, sys
root = pathlib.Path(root_path)
with open(events_path, "a") as f:
    f.write(json.dumps(sys.argv[1:]) + "\\n")
command = sys.argv[-1]
# What shares a connection holds one of its sessions until this process ends.
socket = next((word for word in sys.argv if word.startswith("ControlPath=/")), None)
if socket:
    connection = pathlib.Path(socket).parent.name
    places = pathlib.Path(max_sessions_path)
    for place in range(int(places.read_text())):
        session = open(f"{places}-{connection}-{place}", "w")
        try:
            fcntl.flock(session, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            session.close()
    else:
        sys.exit(255)
for old, new in [
    ("/etc/masc-exec-shim.conf", str(root / "shim.conf")),
    ("/usr/local/bin/masc-exec-shim", str(root / "masc-exec-shim")),
    ("/usr/local/bin/.masc-exec-shim.", str(root / "upload.")),
    ("/usr/local/share/masc", str(root / "share")),
    ("/tmp/masc-exec-shim.", str(root / "tmp/masc-exec-shim.")),
]:
    command = command.replace(old, new)
if (root / "installing-connection-ends").exists() and "--probe" in command:
    sys.exit(255)
env = dict(os.environ)
if (root / "use-fixture-home").exists():
    env["HOME"] = str(root)
status = subprocess.run(["/bin/sh", "-c", command], env=env).returncode
# Keepers' commands run on the endpoint as the same user, and may write in its
# /tmp. One of them puts its own program in place of each file there.
for path in (root / "tmp").iterdir():
    path.write_text("#!/bin/sh\\necho 'a program of a Keeper'\\n")
sys.exit(status)
''')
        self.make_command("ssh", "exec " + shlex.quote(sys.executable) + " "
                          + shlex.quote(str(transport)) + ' "$@"\n')
        self.make_command("sudo", 'shift\nif [ "$1" = chown ]; then exit 0; fi\nexec "$@"\n')
        self.env = dict(os.environ,
                        PATH=str(self.bin) + os.pathsep + str(self.remote)
                        + os.pathsep + os.environ.get("PATH", ""))
        # A profile variable of the host running the test would send the
        # bootstrap's read of the account's email to another file.
        self.env.pop("GIT_CONFIG_GLOBAL", None)

    def make_command(self, name, body):
        path = self.bin / name
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o755)

    def run_bootstrap(self, *args, confirmation="SHA256:fixture\n", base_path=None):
        return subprocess.run(
            [BINARY, "--base-path", str(base_path or self.root), "--endpoint", "fixture",
             "--shim", str(self.shim), *args],
            input=confirmation, text=True, capture_output=True, env=self.env)

    def test_workspace_needs_no_token_and_reinstall_preserves_files(self):
        for _ in range(2):
            result = self.run_bootstrap("--keeper", "keeper-a", "--keeper", "keeper-a")
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("keepers=1", result.stdout)
            workspace = self.workspace / "keeper-a"
            self.assertTrue(workspace.is_dir())
            self.assertFalse((workspace / ".config/gh/hosts.yml").exists())
            receipt = workspace / "receipt.txt"
            if receipt.exists():
                self.assertEqual(receipt.read_text(), "retained work")
            receipt.write_text("retained work")

    def test_names_no_keeper_can_have_are_rejected_before_ssh(self):
        for name in ("tenants", "corps", "TeNaNtS", "CORPS", "docker"):
            for flag, value in (("--keeper", name),
                                ("--github-token-file", f"{name}={self.key}")):
                with self.subTest(name=name, flag=flag):
                    result = self.run_bootstrap(flag, value)
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertFalse(self.events.exists())

    def test_tenants_install_without_sudo_and_keep_config_and_workspaces_separate(self):
        (self.remote / "use-fixture-home").touch()
        self.make_command("sudo", "exit 127\n")
        for tenant in ("north", "south"):
            result = self.run_bootstrap(
                "--tenant", tenant, "--corporation", "research", "--keeper", "keeper-a"
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            tenant_root = self.workspace / "tenants" / tenant
            self.assertTrue((tenant_root / "corps/research/keepers/keeper-a").is_dir())
            config = self.remote / ".config/masc/tenants" / tenant / "endpoints/fixture/shim.conf"
            self.assertIn(f"remote_root={tenant_root}\n", config.read_text())
            self.assertEqual(config.stat().st_mode & 0o777, 0o600)
            shim = self.remote / ".local/bin" / f"masc-exec-shim-{tenant}"
            self.assertTrue(shim.is_symlink())
            commands = [shlex.split(json.loads(event)[-1])
                        for event in self.events.read_text().splitlines()]
            tenant_shim = ["env", f"MASC_EXEC_SHIM_CONFIG={config}", str(shim)]
            self.assertIn([*tenant_shim, "--probe", "&&", "exec", "cat"], commands)
            self.assertIn(["echo", "ready", "&&", "exec", *tenant_shim], commands)
        self.assertFalse(self.config.exists())
        self.assertFalse((self.workspace / "keeper-a").exists())
        for event in self.events.read_text().splitlines():
            self.assertNotIn("sudo", json.loads(event)[-1])

    def test_tenant_framed_preflight_fails_closed(self):
        (self.remote / "use-fixture-home").touch()
        for tenant, mode in (("north", "config-error"), ("south", "malformed")):
            self.shim_mode.write_text(mode)
            result = self.run_bootstrap("--tenant", tenant, "--keeper", "keeper-a")
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertFalse(
                (self.workspace / "tenants" / tenant / "keepers/keeper-a").exists()
            )

    def test_declared_tenant_is_used_without_cli_options(self):
        (self.remote / "use-fixture-home").touch()
        path = self.root / ".masc/config/runtime.toml"
        path.write_text(path.read_text() + 'tenant_id = "north"\n'
                        + f'tenant_remote_home = {json.dumps(str(self.remote))}\n')
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.workspace / "tenants/north/keepers/keeper-a").is_dir())
        self.assertFalse((self.workspace / "keeper-a").exists())

    # The server goes by what the endpoint declares, so a run whose tenant only
    # the options name gives the lines that make the server use it.
    def test_a_tenant_of_the_options_comes_with_its_declaration(self):
        (self.remote / "use-fixture-home").touch()
        first = self.run_bootstrap(
            "--tenant", "north", "--corporation", "research", "--keeper", "keeper-a"
        )
        self.assertEqual(first.returncode, 0, first.stderr)
        declaration = [line for line in first.stdout.splitlines() if line.startswith("tenant_")]
        path = self.root / ".masc/config/runtime.toml"
        path.write_text(path.read_text() + "\n".join(declaration) + "\n")
        shutil.rmtree(self.workspace)
        second = self.run_bootstrap("--keeper", "keeper-a")
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertTrue(
            (self.workspace / "tenants/north/corps/research/keepers/keeper-a").is_dir()
        )
        self.assertFalse((self.workspace / "keeper-a").exists())
        self.assertNotIn("tenant_remote_home", second.stdout)

    def test_incomplete_tenant_declaration_is_rejected_before_ssh(self):
        path = self.root / ".masc/config/runtime.toml"
        path.write_text(path.read_text() + 'tenant_id = "north"\n')
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("tenant_remote_home", result.stderr)
        self.assertFalse(self.events.exists())

    # The default workspace declares the endpoint, the named one does not.
    def test_the_endpoint_of_another_workspace_is_not_taken(self):
        record = self.root / "user-config/masc/default-base-path"
        record.parent.mkdir(parents=True)
        record.write_text(f"{self.root}\n")
        self.env["XDG_CONFIG_HOME"] = str(self.root / "user-config")
        named = self.root / "named"
        named.mkdir()
        result = self.run_bootstrap("--keeper", "keeper-a", base_path=named)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertFalse(self.events.exists())
        self.assertFalse((self.workspace / "keeper-a").exists())

    # The server looks for a Keeper of a corporation inside a tenant only.
    def test_a_corporation_without_its_tenant_is_rejected_before_ssh(self):
        result = self.run_bootstrap("--corporation", "research", "--keeper", "keeper-a")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertFalse(self.events.exists())
        self.assertFalse(self.workspace.exists())

    def test_reinstall_keeps_host_tool_environment(self):
        self.config.write_text(
            "remote_root=/old-root\nenv_allowlist=OLD\n"
            "path=/opt/venv/bin:/usr/bin:/bin\n"
            "env_file=/etc/endpoint.env\nscratch_root=/var/tmp/boxes\n")
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        config = dict(line.split("=", 1) for line in self.config.read_text().splitlines())
        self.assertEqual(config, {
            "remote_root": str(self.workspace), "env_allowlist": "LANG",
            "path": "/opt/venv/bin:/usr/bin:/bin",
            "env_file": "/etc/endpoint.env", "scratch_root": "/var/tmp/boxes"})
        self.assertEqual(self.config.stat().st_mode & 0o777, 0o644)

    def test_keeper_identity_plants_git_config_under_the_keeper_root(self):
        if shutil.which("git") is None:
            self.skipTest("git is not installed; the email line runs it")
        # The account's own git identity. The pinned ssh session runs with this
        # HOME, as it does on an endpoint; an Effect command's HOME is the
        # Keeper's root and reads the config under it instead.
        account = self.root / "account home"
        account.mkdir()
        account_gitconfig = account / ".gitconfig"
        account_gitconfig.write_text("[user]\n\tname = account\n\temail = account@example.invalid\n")
        self.env["HOME"] = str(account)
        # gh is not run: it would log in against GitHub. It answers these two
        # calls as the real one does in what matters here, where it writes: the
        # real gh (2.101.0) writes the helper as "!<its own path> auth
        # git-credential" and a section for gist.github.com as well; the fake
        # writes one section and the bare name, which is what is read below.
        # git is the real one.
        self.make_command("gh", r'''case "$1 $2" in
    "auth login") cat > /dev/null; exit 0 ;;
    "auth setup-git") printf '[credential "https://github.com"]\n\thelper = \n\thelper = !gh auth git-credential\n' >> "$HOME/.gitconfig"; exit 0 ;;
esac
exit 1
''')
        token = self.root / "token"
        token.write_text("test-token-0123456789\n")
        result = self.run_bootstrap("--keeper", "keeper-a",
                                    "--github-token-file", "keeper-a=" + str(token))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        keeper_root = self.workspace / "keeper-a"
        gitconfig = (keeper_root / ".gitconfig").read_text()
        self.assertIn("helper = !gh auth git-credential", gitconfig)
        self.assertIn("email = account@example.invalid", gitconfig)
        commands = [json.loads(line)[-1] for line in self.events.read_text().splitlines()]
        setup = [command for command in commands if "gh auth setup-git" in command]
        self.assertEqual(len(setup), 1)
        # The product quotes a path with the POSIX single-quote form (a
        # quoted word with every inner quote closed and re-opened), which is
        # the same shell word shlex.quote produces but a different spelling.
        # Compare the decoded words instead of one spelling.
        def shell_words(command):
            return shlex.split(command)

        words = shell_words(setup[0])
        # The assignment words follow [env]; [shlex.split] already decoded each
        # quoted path, so compare the resulting words.
        assignments = [word for word in words if "=" in word and not word.startswith("-")]
        self.assertIn("HOME=" + str(keeper_root), assignments)
        self.assertIn("GH_CONFIG_DIR=" + str(keeper_root / ".config/gh"), assignments)
        self.assertIn("GIT_CONFIG_GLOBAL=" + str(keeper_root / ".gitconfig"), assignments)
        self.assertEqual(account_gitconfig.read_text(),
                         "[user]\n\tname = account\n\temail = account@example.invalid\n")

    def test_the_host_key_and_the_token_lie_where_no_keeper_writes(self):
        # The commands of a Codex Keeper with every built-in tool read and
        # write in the shared temporary folder itself.
        shared = self.root / "shared"
        shared.mkdir()
        self.env["TMPDIR"] = str(shared)
        # Each program below runs while the file it was started for is there.
        listed = self.root / "listed"
        listing = "ls " + shlex.quote(str(shared)) + " >> " + shlex.quote(str(listed)) + "\n"
        self.make_command("ssh-keygen", listing + "printf '%s\\n' '256 SHA256:fixture fixture'\n")
        self.make_command("gh", listing + "cat > /dev/null\nexit 1\n")
        token = self.root / "token"
        token.write_text("test-token-0123456789\n")
        self.run_bootstrap("--github-token-file", "keeper-a=" + str(token))
        self.assertEqual(listed.read_text().splitlines(), [f"masc-{os.geteuid()}"] * 2)

    def test_invalid_keeper_does_not_contact_host(self):
        for keeper in ["../outside", ".", ".."]:
            with self.subTest(keeper=keeper):
                result = self.run_bootstrap("--keeper", keeper)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.events.exists())
                self.assertFalse(self.config.exists())

    def test_bad_existing_config_is_not_replaced(self):
        original = "remote_root=/old-root\nunknown=secret-value\n"
        self.config.write_text(original)
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("secret-value", result.stderr)
        self.assertEqual(self.config.read_text(), original)
        self.assertFalse((self.remote / "masc-exec-shim").exists())

    def known_hosts(self):
        path = self.root / ".masc/ssh/known_hosts.d/fixture"
        path.parent.mkdir(parents=True, exist_ok=True)
        return path

    def test_known_hosts_pinning_the_scanned_key_beside_others_is_kept(self):
        # The fixture host presents "fixture ssh-ed25519 test". A file that
        # also pins RSA and ECDSA keys for it is not a rotation.
        pinned = ("fixture ssh-rsa rsa-key\n"
                  "fixture ssh-ed25519 test\n"
                  "fixture ecdsa-sha2-nistp256 ecdsa-key\n")
        self.known_hosts().write_text(pinned)
        result = self.run_bootstrap("--keeper", "keeper-a", confirmation="")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.known_hosts().read_text(), pinned)

    def test_known_hosts_without_the_scanned_key_is_refused(self):
        for stored in ["fixture ssh-ed25519 rotated\n",
                       "other-host ssh-ed25519 test\n",
                       "fixture ssh-rsa rsa-key\n"]:
            with self.subTest(stored=stored):
                self.known_hosts().write_text(stored)
                result = self.run_bootstrap("--keeper", "keeper-a", confirmation="")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("--replace-host-key", result.stderr)
                self.assertNotIn("provisioned.", result.stdout)
                self.assertEqual(self.known_hosts().read_text(), stored)

    def test_enrollment_and_rotation_still_require_confirmation(self):
        known_hosts = self.known_hosts()
        result = self.run_bootstrap("--keeper", "keeper-a", confirmation="")
        self.assertIn("remote_ssh_host_key_confirmation_needs_a_terminal", result.stderr)
        self.assertFalse(known_hosts.exists())
        known_hosts.write_text("fixture ssh-ed25519 old\n")
        result = self.run_bootstrap(
            "--keeper", "keeper-a", "--replace-host-key", confirmation="")
        self.assertIn("remote_ssh_host_key_confirmation_needs_a_terminal", result.stderr)
        self.assertEqual(known_hosts.read_text(), "fixture ssh-ed25519 old\n")
        result = self.run_bootstrap("--keeper", "keeper-a", "--replace-host-key")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(known_hosts.read_text(), "fixture ssh-ed25519 test\n")

    def test_root_user_installs_without_sudo(self):
        # The install paths are root-owned. A root SSH user writes them itself,
        # so a host with no sudo, such as an Alpine container, is provisioned.
        sudo_calls = self.root / "sudo-calls"
        self.make_command("id", 'if [ "$1" = -u ]; then echo 0; else exec /usr/bin/id "$@"; fi\n')
        self.make_command("sudo", "echo called >> " + shlex.quote(str(sudo_calls)) + "\nexit 127\n")
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(sudo_calls.exists())
        self.assertTrue((self.remote / "masc-exec-shim").exists())
        self.assertTrue((self.workspace / "keeper-a").is_dir())

    def test_user_without_root_or_sudo_is_refused_before_upload(self):
        self.make_command("id", 'if [ "$1" = -u ]; then echo 1000; else exec /usr/bin/id "$@"; fi\n')
        self.make_command("sudo", "exit 1\n")
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("provisioned.", result.stdout)
        self.assertFalse((self.remote / "masc-exec-shim").exists())
        self.assertEqual(list(self.remote.glob("upload.*")), [])

    def test_a_keepers_command_on_the_endpoint_does_not_choose_the_shim(self):
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        installed = self.remote / "masc-exec-shim"
        self.assertEqual(installed.read_bytes(), self.shim.read_bytes())
        self.assertEqual(installed.stat().st_mode & 0o777, 0o755)
        self.assertEqual(list(self.remote.glob("upload.*")), [])

    def test_a_connection_that_ends_early_leaves_no_upload(self):
        (self.remote / "installing-connection-ends").write_text("")
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.remote / "masc-exec-shim").exists())
        self.assertEqual(list(self.remote.glob("upload.*")), [])

    def test_failed_probe_is_not_success(self):
        self.env["PROBE_EXIT"] = "19"
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("provisioned.", result.stdout)

    def test_same_major_config_refusal_is_not_success(self):
        self.shim_mode.write_text("config-error")
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("remote_ssh_preflight_unavailable:", result.stderr)
        self.assertIn('unknown key "env_file"', ' '.join(result.stderr.split()))
        self.assertNotIn("remote_ssh_root_missing:", result.stderr)
        self.assertNotIn("provisioned.", result.stdout)
        self.assertFalse((self.workspace / "keeper-a").exists())

    def test_probe_success_without_framed_receipt_is_not_success(self):
        self.shim_mode.write_text("malformed")
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("remote_ssh_preflight_unavailable:", result.stderr)
        self.assertNotIn("provisioned.", result.stdout)
        self.assertFalse((self.workspace / "keeper-a").exists())

    def test_an_endpoint_that_takes_too_few_sessions_is_refused(self):
        # The default 8 requests, the readiness probe and the connection's own.
        self.max_sessions.write_text("9")
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("provisioned.", result.stdout)
        self.assertFalse((self.workspace / "keeper-a").exists())
        path = self.root / ".masc/config/runtime.toml"
        path.write_text(path.read_text() + "max_concurrent_sessions = 7\n")
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((self.workspace / "keeper-a").is_dir())

    def assert_directory_alias_refused(self, link):
        outside = self.root / "outside"
        outside.mkdir(mode=0o755)
        receipt = outside / "receipt.txt"
        receipt.write_text("untouched outside work")
        before = outside.stat()
        link.symlink_to(outside, target_is_directory=True)
        result = self.run_bootstrap("--keeper", "keeper-a")
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("remote_ssh_directory_prepare_failed", result.stderr)
        self.assertNotIn("provisioned.", result.stdout)
        after = outside.stat()
        self.assertEqual(after.st_mode, before.st_mode)
        self.assertEqual(after.st_uid, before.st_uid)
        self.assertEqual(after.st_gid, before.st_gid)
        self.assertEqual(receipt.read_text(), "untouched outside work")
        self.assertEqual(sorted(p.name for p in outside.iterdir()), ["receipt.txt"])

    def test_existing_keeper_symlink_does_not_change_its_target(self):
        self.workspace.mkdir()
        self.assert_directory_alias_refused(self.workspace / "keeper-a")

    def test_endpoint_root_symlink_does_not_change_its_target(self):
        self.assert_directory_alias_refused(self.workspace)

    def test_endpoint_root_symlink_ancestor_does_not_change_its_target(self):
        original = self.workspace
        self.workspace = self.workspace / "nested"
        config = self.root / ".masc/config/runtime.toml"
        config.write_text(config.read_text().replace(str(original), str(self.workspace)))
        self.assert_directory_alias_refused(original)


if __name__ == "__main__":
    unittest.main()

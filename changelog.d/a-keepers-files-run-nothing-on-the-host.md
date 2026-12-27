### Upgrade notes

- Before you update, follow `docs/guides/upgrade-0.92-to-0.93.ko.md`. It has the checks and the commands for these notes.
- A Keeper with a Docker sandbox no longer starts on Claude Code while the user's config folder (`$XDG_CONFIG_HOME/masc`, or `~/.config/masc`) lies inside the workspace. The same holds for Kimi Code, Grok Build and Mistral Vibe while `keeper.tools.native` is `read` or `full`. The refusal says so. Move the folder and set `XDG_CONFIG_HOME` to a folder outside the workspace.
- Before you update, answer the approvals that wait. After the update, a Keeper that answers through Codex, Kimi Code, Mistral Vibe, Grok Build, Antigravity or Muse Code starts one new conversation, whatever its sandbox. The conversations that 0.92.0 stored are tied to the descriptions of its tools, and those changed. A Keeper on Claude Code starts one only if its sandbox is Docker, because the client starts in another folder there. In a new conversation, a request that waited for an approval does not go on where it stopped. Your answer goes to the Keeper's next turn.
- A repository registered with a folder in `.masc/playground` is not synced any more, and the repositories page shows why. Remove it there and register it again by its Git address.
- Run `masc-exec-ssh-bootstrap` again for each SSH endpoint, with the shim of this release. The fixes in the shim do not apply there before. The guests of microVMs get their shim with the installation.
- If you have SSH or microVM Keepers and the address of a registered repository holds a password or a token, replace that token. Other programs in those sandboxes could read it.
- Every Docker Keeper gets a new container, for which its image has to be on the server's computer. The container that an earlier version made, running or stopped, is not used any more and stays. When the new ones work, call `masc_keeper_sandbox_stop` with `container_kind` set to `all` and a `timeout_sec`, such as 60. It removes the containers of both versions, and the new one is made again at the next command.
- If you build the sandbox image yourself, keep `python3` and `git` in it: the checkout list of a Docker Keeper is made with them. Before you update, move the files you want to keep out of the folders that the image declares as volumes. The new container does not have them, and they go with the old one.
- Write and Edit on an SSH endpoint or in a microVM need `mv -T`, `readlink -f`, `stat -c`, `sha256sum` and `flock` there. GNU coreutils has the first four, and util-linux has `flock`.
- If the `command` of a `macos_say` voice names a program of your own, it now gets `--` before the text.
- The installer keeps its downloads in the folder it installs to until it ends, so they need room there.
- A masc that was killed may have left copies of sign-ins and tokens in the temporary folder, and masc does not remove those any more. The guide has a command that finds them.
- If a Codex Keeper has `keeper.tools.native = "full"`: after you stop the old server and before you start this one, end the programs that its commands left running, or restart the computer. The new limits do not hold for them.
- With such a Keeper, start `masc` commands and the terminal client with the `TMPDIR` of the server or with none, and install no official client while it works. The files of a `masc` with another `TMPDIR`, and those of the vendor's installer on macOS, lie where its commands may write.
- Run `scripts/install-alphatex.sh` from this version's source again if you open or record songs in the terminal, if a Keeper makes WAV files, or if you start `masc-alphatex` yourself.

### Fixed

- Files that a Docker Keeper writes in its sandbox could start programs on the server's computer. The server compared the files of the Keeper's checkouts with its own git for `masc_keeper_status`, started the official clients in the folder the sandbox writes, and opened language servers in it. Now the checkout list is made inside the sandbox, the clients start in a folder of the Keeper's own that no sandbox writes, and no language server on the server's computer opens a file in a Keeper's folder or by a path that leads through one.
- The account files that masc mounts into a Docker Keeper's container lie where no sandbox writes. In the Keeper's folder, a sandbox could decide which file of the server's computer was written or mounted in their place.
- The commands of a Codex Keeper with `keeper.tools.native = "full"` run on the server's computer, and may write in its temporary folder and in a HOME of their own. Codex itself used the same HOME, and the other official clients, voice, the conversion of pictures, videos and documents, browser work, the add-ons that MASC starts, the music programs, the terminal client, the editor and `masc setup` kept files in the temporary folder. A command could change what such a program read, or read a sign-in or a key there. Codex now has a HOME that no command writes, and the files lie in a private folder, `masc-<user id>`, that these commands cannot enter. A radio station that runs under a service manager of its own makes its recordings in its own folder.
- The installer runs nothing from the temporary folder, and leaves none of its folders on the PATH of a server that it starts. The guides download the installer to the home folder.
- At its start the server removes old files only from that private folder. In the temporary folder, a link could have led it to other files.
- On an SSH endpoint, a Keeper's command could put another program in the place of the shim while the bootstrap installed it. The shim is uploaded where only root writes now. There and in the guest of a microVM, a command could also lead the shim's log and its cleanup to files outside the command's limits. The shim writes and removes only its own files now.
- The program that lists a Keeper's checkouts in its sandbox no longer gets the passwords and tokens in the addresses of registered repositories.
- A git that the server starts only to read no longer reaches a remote. When that git lacked the security fixes of May 2024, such a read could start a program that the repository names.
- A Keeper's folder can no longer be registered as a repository, and git on the server's computer enters no submodule. The server runs git in a registered folder, and a submodule of it can be a Keeper's folder.
- A file that a Keeper or an add-on sends to an exchange or shared folder can no longer become the settings of git there.
- A message that starts with `-` is spoken by the macOS `say` voice as it is written. `say` read it as one of its own options, and such a message could replace a file on the server's computer.
- Write and Edit on an SSH endpoint or in a microVM no longer leave the Keeper's folder through a symbolic link without an approval. Append no longer changes a file outside the folder that has a second name (a hard link) inside it.
- Write refuses a folder, a named pipe and a device as its target on an SSH endpoint and in a microVM. With a folder it said that it had succeeded, and left a hidden file in that folder.
- An Edit on an SSH endpoint or in a microVM replaces a file only while the file holds the text the Edit read. It compared the length alone, so in the Keeper's folder it could write over other text of the same length, or over another file when a link had changed since.
- When two calls write one file on an SSH endpoint or in a microVM at the same time, neither takes the text of the other away any more. The second one waits. If it is an Edit made from the text before, it is refused.
- When a write in the Keeper's folder on an SSH endpoint or in a microVM fails before it changed the file, the answer says that nothing was written. When the text of an append stopped on its way, the answer says that a part of it may be in the file.
- The diff view answers for the asked file only. A folder, a pattern or an object that is not a commit could show lines of files that the file view refuses.
- When reading or searching files in a Docker Keeper's container fails, the error holds what the command said. It held only the exit code and a digest.

### Changed

- The built-in tools of an official client no longer see the work folder of a Docker Keeper, nor the `AGENTS.md` or `CLAUDE.md` in it. MASC's own tools do, as before.
- `masc_keeper_status` gives the checkouts of a Docker Keeper up to 40 seconds, as those of the other sandboxes. It was 5.
- For a Codex Keeper with `keeper.tools.native = "full"`, aliases and functions of the `.zshrc` in its HOME no longer reach its commands, and the skills in the `.agents/skills` there are not listed. What the `.zshenv` there sets still reaches them.
- On an SSH endpoint and in a microVM, an Edit in the Keeper's folder of a name that is a symbolic link changes the file the link leads to. An edited copy took the place of the link before. Write and Edit refuse when the path of that folder itself holds a link, as Read did already.
- In a microVM on Apple container, the `_build` of a checkout is a link that MASC makes to a volume outside the Keeper's folder. Write and Edit refuse a path below it now, as Read did already. Commands write there as before.
- A Keeper or an add-on cannot send a file named `.git` or `HEAD` to an exchange or shared folder, nor any file into a folder in which git keeps a repository. Reading is as it was.
- Changes inside a submodule that are not committed yet do not count in the Code view and on the repositories page, and a sync does not fetch submodules. A submodule that stands on another commit still shows as changed.
- `/api/v1/git/diff` answers 400 for a folder with changed files in it, for a `base_ref` that names two revisions, and for an object that is not a commit.
- In a registered partial clone, a read or a sync that needs an object the clone lacks fails, whatever the version of git. A git without the security fixes of May 2024 fetched the object. Remove such a repository and register it again by its Git address: the server then makes a full clone.
- `/api/v1/ide/lsp` refuses a Docker Keeper with the code `keeper_language_server_not_run`.
- `masc runtime-serving-context` reads the connection from its standard input. The option `--spec` is gone.

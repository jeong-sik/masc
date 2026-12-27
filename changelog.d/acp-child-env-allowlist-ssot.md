### Fixed

- Project ACP host, usage, and login subprocess environments for all five ACP drivers (`antigravity`, `kimi_code`, `mistral_vibe`, `muse_code`, `grok_build`) through a shared child-environment allowlist (`Runtime_child_environment.project_allowlist`) instead of inheriting the server's raw environment, preventing server tokens, provider API keys, SSH agent sockets, and dynamic-linker or runtime injection variables from leaking into child processes.

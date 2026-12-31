### Fixed

- Running the installer again keeps the HTTP port saved for the workspace. Without `MASC_HTTP_PORT` it used to pass `--port 8935` to setup, which saved 8935 over the workspace's port, and to print it in the commands it suggests. A workspace that was moved to 8935 this way stays there; `masc workspace-connection --base-path <workspace> --port <port> --save` saves its own port again.
- An error about a workspace's `connection.toml` names the file, and tells a TOML syntax error from a port that is not an integer from 1 through 65535.

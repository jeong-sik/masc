val run :
  base_path:string ->
  port:int ->
  host:string ->
  log_path:string option ->
  int
(** Replaces this workspace's running server with the executable running this
    command. The kernel says which process holds the workspace and announces
    loopback [port]. The running workspace server is asked to stop with
    host-UID kernel lease + port announcement authority. Any other holder of
    the port or the workspace is refused untouched, an owner that announces
    nothing is refused by its pid, and so is a [host] that is not an IP address
    or that 127.0.0.1 cannot reach. Before the running server is asked to stop,
    this build reads the stores whose policy can refuse boot and judges the
    runtime.toml the replacement's boot loads, as that boot judges it
    ({!Keeper_runtime_config.judge_file}). It also builds the login clients
    of the workspace's config.json from this command's environment, which the
    replacement inherits, and from the files they name, as that boot builds
    them
    ({!Server_account_login.clients_of_config}). Any of these refusals leaves
    the server running.
    The replacement is
    [masc start --wait-for-previous-owner] when a server was asked to stop and
    plain [masc start] when none ran, spawned in a session of its own (no
    controlling terminal, so it serves rather than supervises) with its output
    appended to [log_path] (default
    [<base>/.masc/logs/masc-start-<UTC time>.log], opened only after the stop
    request). Returns 0 once [/health/ready] answers 200 and the replacement
    holds the announcement byte of [port], 1 when it is refused or the
    replacement exits first. *)

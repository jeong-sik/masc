val cmd : int Cmdliner.Cmd.t
(** Replaces this workspace's running server with the executable running this
    command. The kernel says which process holds the workspace and announces
    loopback [port]. The running workspace server is asked to stop with
    host-UID kernel lease + port announcement authority. Any other holder of
    the port or the workspace is refused untouched, an owner that announces
    nothing is refused by its pid, and so is a [host] that is not an IP address
    or that 127.0.0.1 cannot reach. Before the running server is asked to stop,
    this build looks for the external store that confirms the accounts of the
    workspace: it reads the install record in the masc config directory of this
    command's environment, which the replacement inherits, and checks that the
    store the record names is there ({!Authz_install_record},
    {!Authz_presence}). It opens neither the store nor the authorization log, so
    whether the two agree is left to the replacement's boot. It then reads the
    stores whose policy can refuse boot and loads the settings the
    replacement's boot loads, its runtime.toml and this command's environment,
    by the function that boot uses ({!Keeper_runtime_config.load_and_apply}).
    It checks the model settings with {!Runtime_model_catalog_boot.check_replacement}
    so a refused file cannot silently leave the replacement without Keepers.
    Then it judges the login clients of the workspace's config.json as that boot judges them
    ({!Server_account_login.judge_boot}): built from this environment and the
    files they name, and their redirects compared with the base URL those
    settings give. Any of these refusals leaves the server running.
    A store refusal made only of files this build cannot decode is the
    operator's to accept: with [accept_store_quarantine] the server is asked
    to stop, the files are listed, and the replacement gets
    [--accept-store-quarantine], so its boot moves them aside
    ({!Masc.Keeper_store_boot_reconcile.quarantine}). The running server still
    writes its stores, so that boot reads them again and can move other files
    than the ones listed. A store that cannot be read at all refuses with the
    flag too. A file that boot cannot move aside is found only by that boot:
    it refuses, the previous server is gone, and this command returns 1 with
    the end of the log.
    The replacement is
    [masc start --wait-for-previous-owner] when a server was asked to stop and
    [masc start] when none ran, each with [--accept-store-quarantine] when
    it was accepted, spawned in a session of its own (no
    controlling terminal, so it serves rather than supervises) with its output
    appended to [log_path] (default
    [<base>/.masc/logs/masc-start-<UTC time>.log], opened only after the stop
    request). Returns 0 once [/health/ready] answers 200 and the replacement
    holds the announcement byte of [port], 1 when it is refused or the
    replacement exits first. *)

(** Says that this server process committed a runtime.toml text
    (RFC-0480 §3.4).

    The server's writers of the file go through
    {!Runtime_config_commit.commit_config_text_locked}, which moves
    {!Runtime.config_text_revision} once the new text is visible on disk. The
    startup journal rollback and config-root seeding write it before this
    fiber is installed and before the listener starts, so no reader misses
    them. The TUI saves through this server's routes and has no writer of its
    own. [masc config set], [masc web-search-setup], [masc voice-local-setup],
    [masc browser-lane-setup] and [masc models connect] save through them
    while this server runs, and write the file in their own process only when
    no server of this workspace answers (RFC-0482).
    [install ~sw ~base_path] forks a fiber on [sw] that waits for each move
    without polling, puts the values that hold without a restart in force
    ({!Keeper_runtime_config.apply_saved}, and the trigger policy of the Slack
    and Discord gateways), brings forward pending tick deadlines before
    announcing the save ({!Keeper_keepalive_signal.advance_pending_ticks}), sends
    {!Runtime_config_changed_event} to the observers and wakes the Keepers that
    sleep on a longer interval ({!Server_keeper_cadence}). Commits that land
    together send one signal. An edit made to the file outside the server has no
    writer here and is not announced.

    A failed broadcast is counted on [keeper_sse_broadcast_failures] and logged
    at WARN. Values that could not be put in force are logged at ERROR and the
    ones already in force stay. The fiber keeps waiting either way. *)

val install : sw:Eio.Switch.t -> base_path:string -> unit

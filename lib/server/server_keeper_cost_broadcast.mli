val cache_key : base_path:string -> window_minutes:int -> string
(** The {!Dashboard_cache} key of one workspace's cost answer for one standard
    window. The cost route reads under it, and this module drops it. *)

val install : sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> config:Workspace.config -> unit
(** Announce [keeper_costs] on two changes of the Keeper cost window's answer,
    and drop the cached cost windows first so the read the announcement
    starts computes again:

    - a row the window counts is written
      ({!Keeper_types_support.install_cost_row_written_observer});
    - a row or day file the window keeps leaves its default window
      ({!Dashboard_http_keeper_feeds.keeper_costs_next_change}). The fiber
      forked on [sw] sleeps until the earliest such instant and wakes early
      when a read keeps new rows; it keeps no timer per row.

    Every workspace's cached windows are dropped, because a writer may spell
    the workspace path differently from the reader that built the key. *)

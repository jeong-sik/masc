val install : sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> config:Workspace.config -> unit
(** Announce [keeper_costs] on two changes of the Keeper cost window's answer:

    - a row the window counts is written
      ({!Keeper_types_support.install_cost_row_written_observer});
    - a row or day file the window keeps leaves its default window
      ({!Dashboard_http_keeper_feeds.keeper_costs_next_change},
      {!Server_window_edges}). *)

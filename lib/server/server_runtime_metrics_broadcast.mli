val install : sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> config:Workspace.config -> unit
(** Announce [runtime_metrics] on two changes of the answer of
    {!Runtime_metrics_history}:

    - a cost ledger row lands in [config]'s workspace
      ({!Cost_ledger_row_signal}; decision rows announce at their writer,
      {!Keeper_types_support.append_decision_record});
    - a row or cost day file the history keeps leaves its window
      ({!Server_window_edges}). *)

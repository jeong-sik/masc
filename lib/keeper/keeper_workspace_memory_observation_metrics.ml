(* The briefing, the World Memory digest, reaches a keeper only when it calls
   keeper_workspace_memory_read; the turn prompt carries the ledger digest,
   counts and briefing status. This records the briefing's byte size and the
   classified claim count, so their growth can be read from the metric store.
   Both describe the workspace, not the keeper whose turn observed them, so
   they carry no labels: every keeper turn writes the same one series. *)

let record (observation : Workspace_memory_ledger.observation) =
  match observation with
  | Workspace_memory_ledger.Missing | Workspace_memory_ledger.Unavailable _ -> ()
  | Workspace_memory_ledger.Available { claim_count; briefing; _ } ->
    Otel_metric_store.set_gauge
      (Keeper_metrics.to_string Keeper_metrics.WorkspaceMemoryLedgerClaims)
      (Float.of_int claim_count);
    (* Without a briefing there is no size to record: the gauge keeps the last
       one measured. *)
    Option.iter
      (fun text ->
         Otel_metric_store.set_gauge
           (Keeper_metrics.to_string Keeper_metrics.WorkspaceMemoryBriefingBytes)
           (Float.of_int (String.length text)))
      briefing

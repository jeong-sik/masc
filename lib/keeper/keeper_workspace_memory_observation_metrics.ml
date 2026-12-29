(* Two Keepers can see different counts and briefings on the same turn.
   These gauges measure the available view, not delivery of its body. *)
let record ~keeper_name (observation : Workspace_memory_ledger.observation) =
  let labels = [ "keeper", keeper_name ] in
  match observation with
  | Workspace_memory_ledger.Missing | Workspace_memory_ledger.Unavailable _ -> ()
  | Workspace_memory_ledger.Available { claim_count; briefing; _ } ->
    Otel_metric_store.set_gauge ~labels
      (Keeper_metrics.to_string Keeper_metrics.WorkspaceMemoryLedgerClaims)
      (Float.of_int claim_count);
    (* Without a briefing there is no size to record: the gauge keeps the last
       one measured. *)
    Option.iter
      (fun text ->
         Otel_metric_store.set_gauge ~labels
           (Keeper_metrics.to_string Keeper_metrics.WorkspaceMemoryBriefingBytes)
           (Float.of_int (String.length text)))
      briefing

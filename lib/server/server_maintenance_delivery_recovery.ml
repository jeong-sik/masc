type kind = Goal_effects | Broadcast_mentions

type settlement =
  | Goal_settled of (unit, string) result
  | Broadcast_settled of (Workspace_broadcast.reconciliation_report, string) result

type t =
  { on_settled : base_path:string -> settlement -> unit
  ; mutable goal_active : bool
  ; mutable broadcast_active : bool
  }

let create ?(on_settled=(fun ~base_path:_ _ -> ())) () =
  {on_settled;goal_active=false;broadcast_active=false}

let label = function Goal_effects -> "goal_effects" | Broadcast_mentions -> "broadcast_mentions"
let active supervisor = function
  | Goal_effects -> supervisor.goal_active
  | Broadcast_mentions -> supervisor.broadcast_active
let set_active supervisor kind value = match kind with
  | Goal_effects -> supervisor.goal_active <- value
  | Broadcast_mentions -> supervisor.broadcast_active <- value

let names =
  { Server_reserved_worker.trace = "maintenance_delivery"
  ; observer_failed = "maintenance delivery observer failed"
  ; retained = "maintenance delivery retained"
  }

let log_settlement = function
  | Goal_settled (Ok ()) -> ()
  | Goal_settled (Error detail) ->
      Log.Server.warn "goal audit outbox flush deferred: %s" detail
  | Broadcast_settled (Error detail) ->
      Log.Server.warn "broadcast mention reconciliation unavailable: %s" detail
  | Broadcast_settled (Ok report) ->
      List.iter
        (fun (receipt : Workspace_broadcast.mention_outbox_quarantine_receipt) ->
          Log.Server.error
            "broadcast mention quarantine source=%s quarantine=%s reason=%s sha256=%s detail=%s"
            receipt.source_name receipt.quarantine_name
            (Workspace_broadcast.mention_outbox_quarantine_reason_to_string receipt.reason)
            receipt.raw_sha256 receipt.detail)
        report.quarantine_receipts;
      if report.pending_rows > 0 || report.corrupt_rows > 0 then
        Log.Server.info
          "broadcast mention reconciliation outbox=%d pending=%d accepted=%d already_accepted=%d deferred=%d rejected=%d corrupt=%d"
          report.outbox_rows report.pending_rows report.accepted report.already_accepted
          report.deferred report.rejected report.corrupt_rows

let pulse ~sw ~config supervisor kind =
  Eio.Switch.check sw;
  if not (active supervisor kind) then
    let base_path = config.Workspace_utils.base_path in
    Server_reserved_worker.start ~sw ~names ~subject:("kind=" ^ label kind) ~base_path
      ~set_active:(set_active supervisor kind)
      ~work:(fun () ->
        match kind with
        | Goal_effects -> Goal_settled (Goal_store.flush_pending_events config)
        | Broadcast_mentions ->
            Broadcast_settled (Workspace_broadcast.reconcile_pending_mentions config))
      ~record:log_settlement
      ~observer:(supervisor.on_settled ~base_path)

(* Whether a turn may still append to its journal, as the chat operation registry
   answers: a queued or running operation is a live turn. A settled one, no row,
   or a Keeper the inventory no longer holds cannot append. Any other error
   passes, so its journal waits for a later pass. *)
let liveness ~base_path ~keeper_name ~operation_id
  : Keeper_chat_journal_audit.operation_liveness
  =
  match Keeper_owner.Chat_operation.Operation_id.of_string operation_id with
  | Error _ ->
    (* The registry holds no such id, so none of its turns appends here. *)
    Turn_settled
  | Ok operation_id ->
    (match Keeper_owner_registry.exact_operation ~base_path ~keeper_name operation_id with
     | Ok (Some { state = Queued | Running _; _ }) -> Turn_running
     | Ok (Some { state = Failed { failure = { kind = Interrupted_by_restart; _ }; _ }; _ }) ->
       Turn_interrupted
     | Ok (Some { state = Cancelled _; _ }) -> Cancelled_in_queue
     | Ok
         (Some
            { state =
                ( Succeeded _
                | Failed
                    { failure =
                        { kind =
                            ( Turn_cancelled
                            | Turn_exception
                            | Store_unavailable
                            | No_queued_operation
                            | Invalid_input
                            | Turn_invariant
                            | Delivery_failed )
                        ; _
                        }
                    ; _
                    } )
            ; _
            })
     | Ok None
     | Error (Command_lookup_failed (Owner_not_found _)) -> Turn_settled
     | Error
         (( Command_lookup_failed
              ( Inventory_not_installed _
              | Owner_unavailable _
              | Owner_initialization_failed _
              | Inventory_stopping )
          | Command_lifecycle_reserved _
          | Command_rejected _ ) as error) ->
       Registry_unanswered (Keeper_owner_registry.command_error_to_string error))
;;

let report (keeper, operation_id, verdict) =
  let line () =
    Printf.sprintf
      "chat-journal-audit keeper=%s op=%s verdict=%s"
      keeper
      operation_id
      (Keeper_chat_journal_audit.show_verdict verdict)
  in
  match (verdict : Keeper_chat_journal_audit.verdict) with
  | Match -> ()
  | Results_cut_by_stop _ -> Log.Keeper.info "%s" (line ())
  | Journal_missing
  | Journal_truncated
  | Mismatch _
  | Journal_unreadable _
  | Journal_corrupt _
  | Journal_unsupported_version _
  | Store_unreadable _
  | Store_corrupt _
  | Liveness_unknown _ ->
    let metric =
      if Keeper_chat_journal_audit.needs_retry verdict then Keeper_metrics.ChatJournalAuditIncomplete
      else Keeper_metrics.ChatJournalAuditMismatches in
    Otel_metric_store.inc_counter
      (Keeper_metrics.to_string metric)
      ~labels:
        [ "keeper", keeper; "verdict", Keeper_chat_journal_audit.verdict_label verdict ]
      ();
    Log.Keeper.error "%s" (line ())
;;

let auditor ~base_path =
  let reported = ref Keeper_chat_journal_audit.Audited.empty in
  let pending = ref Keeper_chat_journal_audit.Audited.empty in
  fun () ->
    let { Keeper_chat_journal_audit.verdicts; unlisted; audited; retry } =
      Keeper_chat_journal_audit.sweep
        ~base_dir:base_path
        ~lookback_sec:(2. *. Masc_time_constants.hour)
        ~liveness:(liveness ~base_path)
        ~audited:!reported ~retry:!pending
        ()
    in
    reported := audited;
    pending := retry;
    List.iter
      (fun { Keeper_chat_journal_audit.folder; reason } ->
         Log.Keeper.error "chat-journal-audit cannot list %s: %s" folder reason)
      unlisted;
    List.iter report verdicts
;;

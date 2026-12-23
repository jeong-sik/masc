(** Compact runtime-trust rows of the operator snapshot. *)

let project_compact_runtime_trust runtime_trust =
  let member key =
    match Json_util.assoc_member_opt key runtime_trust with
    | Some v -> v
    | None -> `Null
  in
  `Assoc
    [ "disposition", member "disposition"
    ; "disposition_reason", member "disposition_reason"
    ; "operator_disposition", member "operator_disposition"
    ; "operator_disposition_reason", member "operator_disposition_reason"
    ; "needs_attention", member "needs_attention"
    ; "attention_reason", member "attention_reason"
    ; "next_human_action", member "next_human_action"
    ; "execution", member "execution"
    ; "latest_terminal_reason", member "latest_terminal_reason"
    ; "latest_next_action", member "latest_next_action"
    ; "latest_causal_event", member "latest_causal_event"
    ]
;;

let fleet_readers ~profile_snapshot ~config =
  let trust, attention =
    Keeper_runtime_trust_snapshot.fleet_readers ~profile_snapshot ~config
  in
  let compact_trust ~meta =
    match trust ~meta with
    | json -> project_compact_runtime_trust json
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn ->
      Log.Dashboard.warn
        "operator snapshot trust compact failed for keeper %s: %s"
        meta.Keeper_meta_contract.name
        (Printexc.to_string exn);
      `Null
  in
  compact_trust, attention
;;

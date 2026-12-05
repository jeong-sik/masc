let scope_json (config : Llm_provider.Provider_config.t) =
  `String
    (match config.admission_account with
     | Some (_ : Llm_provider.Provider_config.Admission_account.t) ->
       "process_admission_account"
     | None -> "process_endpoint_credential")
;;

let snapshot_json = function
  | None -> `Null
  | Some (snapshot : Llm_provider.Slot_scheduler.snapshot) ->
    `Assoc
      [ "max_slots", `Int snapshot.max_slots
      ; "active", `Int snapshot.active
      ; "available", `Int snapshot.available
      ; "queue_length", `Int snapshot.queue_length
      ]
;;

let member_of_api ~runtime_id sealed =
  let config = Runtime_account_access.api_declaration sealed in
  match config.max_concurrent_requests, Runtime_account_access.is_person_api sealed with
  | Some (_ : int), false -> Some (runtime_id, sealed)
  (* Without a declared max a send skips admission
     (Provider_admission.with_admission), so it is in no queue. *)
  | None, (true | false) -> None
  (* The caller's own key decides a person's pool when the person calls. *)
  | Some (_ : int), true -> None
;;

let member (rt : Runtime_instance.t) =
  match rt.execution with
  | Runtime_execution.Agent_core sealed -> member_of_api ~runtime_id:rt.id sealed
  | Runtime_execution.Codex_app_server _
  | Runtime_execution.Antigravity_cli _
  | Runtime_execution.Claude_code _
  | Runtime_execution.Acp _ -> None
;;

(* The pool's first member stands for it: scheduler identity is an equality,
   so a later member that matches the first matches them all. *)
type pool =
  { first : Runtime_account_access.api_sealed
  ; runtime_ids : string list
  }

let pools members =
  let join found (runtime_id, sealed) =
    let rec place = function
      | [] -> [ { first = sealed; runtime_ids = [ runtime_id ] } ]
      | pool :: rest ->
        if Runtime_account_access.same_api_admission_endpoint pool.first sealed
        then { pool with runtime_ids = pool.runtime_ids @ [ runtime_id ] } :: rest
        else pool :: place rest
    in
    place found
  in
  List.fold_left join [] members
;;

let group members = List.map (fun pool -> pool.runtime_ids) (pools members)

let pools_json members =
  `List
    (List.mapi
       (fun index pool ->
          `Assoc
            [ "pool", `String (Printf.sprintf "pool:%d" (index + 1))
            ; "scope", scope_json (Runtime_account_access.api_declaration pool.first)
            ; "runtime_ids", `List (List.map (fun id -> `String id) pool.runtime_ids)
            ; "snapshot", snapshot_json (Runtime_account_access.api_admission_snapshot pool.first)
            ])
       (pools members))
;;

let json runtimes = pools_json (List.filter_map member runtimes)

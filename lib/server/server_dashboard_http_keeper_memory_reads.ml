(* See server_dashboard_http_keeper_memory_reads.mli. *)

module Http = Http_server_eio

(* Surface only the current fact structure. [current] is derived solely from
   membership in this snapshot and is never persisted as another authority. *)
let memory_os_fact_json ~current (fact : Keeper_memory_os_types.fact) =
  `Assoc
    [ "memory_id", `String (Keeper_memory_os_types.memory_id fact)
    ; "claim", `String fact.claim
    ; "category", `String (Keeper_memory_os_types.category_to_string fact.category)
    ; "first_seen", `Float fact.first_seen
    ; "current", `Bool current
    ; "basis", Keeper_memory_os_types.basis_to_json fact.basis
     ]
;;

let memory_os_support_invalidation_json
    (invalidation : Keeper_memory_os_current.support_invalidation)
  =
  `Assoc
    [ "fact", memory_os_fact_json ~current:false invalidation.fact
    ; ( "missing_premise_ids"
      , `List
          (List.map
             (fun premise_id -> `String premise_id)
             invalidation.missing_premise_ids) )
    ]
;;

let memory_os_change_json (change : Keeper_memory_os_current.change) =
  `Assoc
    [ "added", `List (List.map (memory_os_fact_json ~current:true) change.added)
    ; "removed", `List (List.map (memory_os_fact_json ~current:false) change.removed)
    ; "retained", `Int change.retained
    ; ( "invalidated"
      , `List
          (List.map memory_os_support_invalidation_json change.invalidated) )
    ]
;;

let memory_os_dashboard_json ~(config : Workspace.config) ~keeper_id =
  let keepers_dir = (Keeper_memory_writers.binding ~base_path:config.base_path).keepers_dir in
  let snapshot, read_error =
    match
      Keeper_memory_os_current.read_for_keepers_dir ~keepers_dir ~keeper_id
    with
    | Ok snapshot -> snapshot, None
    | Error message -> None, Some message
  in
  let facts, change, revision, updated_at, source =
    match snapshot with
    | None ->
      ( []
      , `Assoc
          [ "added", `List []
          ; "removed", `List []
          ; "retained", `Int 0
          ; "invalidated", `List []
          ]
      , 0
      , None
      , `Null )
    | Some snapshot ->
      let source = snapshot.Keeper_memory_os_current.source in
      ( snapshot.facts
      , memory_os_change_json snapshot.change
      , snapshot.revision
      , Some snapshot.updated_at
      , `Assoc
          [ "kind", `String (Keeper_memory_os_current.source_kind_to_string source.kind)
          ; "trace_id", `String source.trace_id
          ] )
  in
  let current_facts = List.length facts in
  `Assoc
    [ "keeper", `String keeper_id
    ; ( "snapshot_store"
      , `String
          (Keeper_memory_os_current.path_for_keepers_dir
             ~keepers_dir
             ~keeper_id) )
    ; "recall_enabled", `Bool (Keeper_memory_os_recall.enabled ())
    ; "revision", `Int revision
    ; "updated_at", (match updated_at with Some value -> `Float value | None -> `Null)
    ; "update_source", source
    ; ( "read_errors"
      , match read_error with
        | None -> `List []
        | Some error ->
          `List [ `Assoc [ "scope", `String "snapshot"; "error", `String error ] ] )
    ; ( "facts"
      , `Assoc
          [ "shown", `Int (List.length facts)
          ; "current", `Int current_facts
          ; ( "items"
            , `List (List.map (memory_os_fact_json ~current:true) facts) )
          ] )
    ; "change", change
    ]
;;

(* Every read below is about one named Keeper. *)
let with_valid_name reqd name answer =
  if Keeper_config.validate_name name
  then answer ()
  else
    Http.Response.json_value ~status:`Bad_request
      (`Assoc [ "error", `String (Printf.sprintf "invalid keeper name: %s" name) ])
      reqd
;;

(* The file read, the JSON and its text are one worker job. *)
let respond_read ~name req reqd read =
  Http.Response.json_value_of_work ~request:req (Pool_work.cpu ~name read) reqd
;;

let handle_working_context_get state req reqd name =
  with_valid_name reqd name @@ fun () ->
  let config = Mcp_server.workspace_config state in
  respond_read ~name:__FUNCTION__ req reqd (fun () ->
    let keepers_dir =
      Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
    in
    match
      Keeper_librarian_context.read_with_snapshot_sha256
        ~keepers_dir
        ~keeper_id:name
    with
    | Error detail ->
      `Internal_server_error,
      `Assoc
        [ "keeper", `String name
        ; "read_error", `String detail
        ]
    | Ok None ->
      `OK,
      `Assoc
        [ "keeper", `String name
        ; "present", `Bool false
        ]
    | Ok (Some (snapshot, snapshot_sha256)) ->
      `OK,
      `Assoc
        [ "keeper", `String name
        ; "present", `Bool true
        ; "snapshot_sha256", `String snapshot_sha256
        ; "snapshot", Keeper_librarian_context.public_snapshot_json snapshot
        ])
;;

let handle_facts_get state req reqd name =
  with_valid_name reqd name @@ fun () ->
  let config = Mcp_server.workspace_config state in
  respond_read ~name:__FUNCTION__ req reqd (fun () ->
    `OK, Keeper_memory_facts.read ~config ~keeper:name |> Keeper_memory_facts.to_json)
;;

let handle_journal_get state req reqd name =
  with_valid_name reqd name @@ fun () ->
  match
    Server_utils.int_query_param req "limit" ~default:Keeper_memory_journal.default_limit
  with
  | Error detail ->
    Http.Response.json_value ~status:`Bad_request (`Assoc [ "error", `String detail ]) reqd
  | Ok limit ->
  let config = Mcp_server.workspace_config state in
  let with_activity = Server_utils.query_param req "activity" = Some "1" in
  respond_read ~name:__FUNCTION__ req reqd (fun () ->
    match Keeper_memory_journal.read ~config ~keeper:name ~limit ~with_activity with
    | Error detail ->
      `Internal_server_error, Keeper_memory_journal.read_error_to_json ~keeper:name detail
    | Ok journal -> `OK, Keeper_memory_journal.to_json journal)
;;

let handle_memory_os_internals_get state req reqd name =
  with_valid_name reqd name @@ fun () ->
  let config = Mcp_server.workspace_config state in
  respond_read ~name:__FUNCTION__ req reqd (fun () ->
    ( `OK
    , Keeper_memory_internals.read ~config ~keeper:name |> Keeper_memory_internals.to_json ))
;;

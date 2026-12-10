type file_stat =
  { size_bytes : int
  ; mtime : float
  }

type source_kind =
  | Agent_core_current
  | Agent_core_history
[@@deriving enumerate]

type summary =
  { snapshot_id : string
  ; source_kind : source_kind
  ; path : string
  ; file_stat : file_stat option
  ; created_at : float
  ; message_count : int
  ; system_prompt_present : bool
  ; latest_preview : string option
  }

type unreadable =
  { snapshot_id : string
  ; path : string
  ; file_stat : file_stat option
  ; error : Keeper_checkpoint_store.checkpoint_load_error
  }

type current =
  | Current_available of summary
  | Current_unavailable of Keeper_checkpoint_store.checkpoint_load_error

type t =
  { keeper_name : string
  ; trace_id : Keeper_id.Trace_id.t
  ; session_dir : string
  ; current : current
  ; history : summary list
  ; history_errors : unreadable list
  }

type lookup_error =
  | Meta_unreadable of string
  | Keeper_not_found

type status =
  | Available
  | Missing
  | Unavailable
[@@deriving enumerate]

type error_kind =
  | Kind_not_found
  | Kind_superseded_version
  | Kind_store_error
  | Kind_parse_error
  | Kind_io_error
  | Kind_agent_core_error
  | Kind_objects_invalid
[@@deriving enumerate]

let source_kind_to_string = function
  | Agent_core_current -> "agent_core_current"
  | Agent_core_history -> "agent_core_history"
;;

let status_to_string = function
  | Available -> "available"
  | Missing -> "missing"
  | Unavailable -> "unavailable"
;;

let error_kind_to_string = function
  | Kind_not_found -> "not_found"
  | Kind_superseded_version -> "superseded_version"
  | Kind_store_error -> "store_error"
  | Kind_parse_error -> "parse_error"
  | Kind_io_error -> "io_error"
  | Kind_agent_core_error -> "agent_core_error"
  | Kind_objects_invalid -> "objects_invalid"
;;

(* The dashboard wire has no kind for a later-version checkpoint, so it is
   shown as a parse error that names both versions. *)
let newer_version_detail ~expected ~got =
  Printf.sprintf "version mismatch: expected %d, got %d" expected got
;;

let error_kind (error : Keeper_checkpoint_store.checkpoint_load_error) =
  match error with
  | Keeper_checkpoint_store.Not_found -> Kind_not_found
  | Superseded_version _ -> Kind_superseded_version
  | Store_error _ -> Kind_store_error
  | Parse_error _ | Newer_version _ -> Kind_parse_error
  | Io_error _ | Read_failed _ -> Kind_io_error
  | Agent_core_error _ -> Kind_agent_core_error
  | Objects_invalid _ -> Kind_objects_invalid
;;

(* The keeper starts fresh and the next save replaces a superseded file, so
   the dashboard reads it as an absent checkpoint rather than an outage the
   operator has to clear. *)
let status_of_error (error : Keeper_checkpoint_store.checkpoint_load_error) =
  match error with
  | Keeper_checkpoint_store.Not_found | Superseded_version _ -> Missing
  | Newer_version _ | Store_error _ | Parse_error _ | Io_error _ | Read_failed _
  | Agent_core_error _ | Objects_invalid _ -> Unavailable
;;

let current_status = function
  | Current_available _ -> Available
  | Current_unavailable error -> status_of_error error
;;

let error_detail (error : Keeper_checkpoint_store.checkpoint_load_error) =
  match error with
  | Keeper_checkpoint_store.Not_found -> None
  | Superseded_version { expected; got } ->
    Some (Printf.sprintf "expected %d, found %d" expected got)
  | Store_error detail
  | Parse_error detail
  | Io_error detail
  | Read_failed { detail; _ }
  | Agent_core_error detail -> Some detail
  | Newer_version { expected; got } -> Some (newer_version_detail ~expected ~got)
  | Objects_invalid _ ->
    Some (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
;;

let preview_max_bytes = 180

let truncate_preview text =
  if String.length text <= preview_max_bytes
  then text
  else
    String_util.utf8_safe ~max_bytes:preview_max_bytes ~suffix:"…" text
    |> String_util.to_string
;;

(* A turn context carrier and outside text keep the User role they were
   created with, so the origin, not the role, says they are not conversation. *)
let preview_of_message (message : Agent_core.Types.message) =
  match message.role, message.origin with
  | Agent_core.Types.System, _
  | ( (User | Assistant | Tool)
    , ( Agent_core.Types.System_context
      | Agent_core.Types.Historical_system_context
      | Agent_core.Types.Outside_context ) ) -> None
  | ( (User | Assistant | Tool)
    , ( Agent_core.Types.Conversation
      | Agent_core.Types.Recovery_instruction
      | Agent_core.Types.Tool_result_followup
      | Agent_core.Types.Agent_instruction ) ) ->
    Agent_core.Types.text_of_message message
    |> String_util.trim_nonempty
    |> Option.map truncate_preview
;;

let file_stat_of_path (path : string) =
  try
    let stat = Unix.stat path in
    Some { size_bytes = stat.st_size; mtime = stat.st_mtime }
  with
  | Unix.Unix_error _ -> None
;;

(* Read from the head and the few objects the row needs. *)
let summary_of ~source_kind ~snapshot_id ~path
      (summary : string Keeper_checkpoint_store.checkpoint_summary)
  =
  { snapshot_id
  ; source_kind
  ; path
  ; file_stat = file_stat_of_path path
  ; created_at = summary.created_at
  ; message_count = summary.message_count
  ; system_prompt_present =
      (match summary.system_prompt with
       | Some prompt -> Option.is_some (String_util.trim_nonempty prompt)
       | None -> false)
  ; latest_preview = summary.latest
  }
;;

let of_meta (config : Workspace.config) (meta : Keeper_meta_contract.keeper_meta) =
  let trace_id = meta.runtime.trace_id in
  let session_id = Keeper_id.Trace_id.to_string trace_id in
  let session_dir = Keeper_types_support.keeper_session_dir config session_id in
  let current_path =
    Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id
  in
  let current, archived_current_id =
    match
      Keeper_checkpoint_store.summarize_canonical
        ~session_dir
        ~session_id
        ~latest:preview_of_message
    with
    | Ok summary ->
      ( Current_available
          (summary_of
             ~source_kind:Agent_core_current
             ~snapshot_id:(Filename.basename current_path)
             ~path:current_path
             summary)
      , Keeper_checkpoint_store.agent_core_history_snapshot_id_of_created_at
          summary.created_at )
    | Error error -> Current_unavailable error, ""
  in
  let history, history_errors =
    Keeper_checkpoint_store.list_agent_core_history_files ~session_dir
    |> List.filter (fun snapshot_id -> not (String.equal snapshot_id archived_current_id))
    |> List.fold_left
         (fun (available, failures) snapshot_id ->
            let path =
              Keeper_checkpoint_store.agent_core_history_path ~session_dir ~snapshot_id
            in
            match
              Keeper_checkpoint_store.summarize_agent_core_history_file
                ~session_dir
                ~snapshot_id
                ~latest:preview_of_message
            with
            | Ok summary ->
              ( summary_of ~source_kind:Agent_core_history ~snapshot_id ~path summary
                :: available
              , failures )
            | Error error ->
              ( available
              , { snapshot_id; path; file_stat = file_stat_of_path path; error }
                :: failures ))
         ([], [])
    |> fun (available, failures) -> List.rev available, List.rev failures
  in
  { keeper_name = meta.name; trace_id; session_dir; current; history; history_errors }
;;

let read (config : Workspace.config) name =
  match Keeper_meta_store.read_meta_resolved config name with
  | Error message -> Error (Meta_unreadable message)
  | Ok None -> Error Keeper_not_found
  | Ok (Some (_, meta)) -> Ok (of_meta config meta)
;;

type error = Unknown_keeper | History_unavailable of string

let error_to_string = function
  | Unknown_keeper -> "No registered Keeper or retained history exists for this name."
  | History_unavailable _ -> "Keeper history is temporarily unavailable; retry the request."

module Physical = Keeper_chat_history_page
module Autonomous = Keeper_autonomous_turn_source

type metadata = Metadata_absent | Metadata_current | Metadata_unavailable of string

let metadata_evidence ~config path =
  match Keeper_meta_store.read_meta_file_path_read_only
      ~ownership_root:config.Workspace.base_path path with
  | Ok None -> Metadata_absent
  | Ok (Some _) -> Metadata_current
  | Error (Keeper_meta_store.Unreadable detail | Keeper_meta_store.Invalid_json detail | Keeper_meta_store.Not_current detail) ->
    Metadata_unavailable detail

let trace_root_readable path =
  try
    match Unix.stat path with
    | { Unix.st_kind = Unix.S_DIR; _ } -> Ok ()
    | { Unix.st_kind = Unix.(S_REG | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } ->
      Error (History_unavailable ("trace root is not a directory: " ^ path))
  with Unix.Unix_error (cause, operation, argument) ->
    if cause = Unix.ENOENT then Ok ()
    else Error (History_unavailable
        (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message cause)))

(* Whether the name has a history at all, and its autonomous turns. *)
let inspect ~config ~keeper_name =
  let open Result.Syntax in
  let physical path = Physical.inspect_source ~path
      |> Result.map_error (fun error -> History_unavailable (Physical.error_to_string error)) in
  let* chat = physical
      (Keeper_chat_store.chat_path ~base_dir:config.Workspace.base_path ~keeper_name) in
  (* Path derivation only: Keeper_types_profile.keeper_meta_path would create
     the root on an unknown-name read. Historical metadata is evidence of the
     owner even when that Keeper is offline or its declaration was removed. *)
  let meta_path = Filename.concat (Workspace.keepers_runtime_dir config)
      (Keeper_runtime_root_entry.keeper_basename ~keeper_name Keeper_runtime_root_entry.Metadata) in
  let meta = metadata_evidence ~config meta_path in
  let* autonomous = Autonomous.read_snapshot_result ~config ~keeper_name
      |> Result.map_error (fun detail -> History_unavailable detail) in
  let retained_elsewhere =
    Keeper_registry.is_registered ~base_path:config.Workspace.base_path keeper_name
    || Physical.source_is_present chat || Autonomous.snapshot_has_records autonomous in
  let* () = match retained_elsewhere, meta with
    | true, (Metadata_absent | Metadata_current | Metadata_unavailable _)
    | false, Metadata_current -> Ok ()
    | false, Metadata_absent -> Error Unknown_keeper
    | false, Metadata_unavailable detail -> Error (History_unavailable detail) in
  let* () = trace_root_readable (Keeper_types_support.keeper_raw_trace_dir config keeper_name) in
  Ok autonomous

let read_json ~config ~keeper_name ~render =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let open Result.Syntax in
    let* autonomous = inspect ~config ~keeper_name in
    let* messages = Keeper_chat_store.load_result ~base_dir:config.Workspace.base_path ~keeper_name
        |> Result.map_error (fun error -> History_unavailable (Physical.error_to_string error)) in
    let* turns = Autonomous.project_snapshot_result ~config ~keeper_name autonomous
        |> Result.map_error (fun detail -> History_unavailable detail) in
    Ok (render messages turns))

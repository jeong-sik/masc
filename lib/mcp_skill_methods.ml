(** JSON-RPC handlers for the MCP skill methods over the published Skill
    catalog. See the .mli for the lazy-loading and pin-verification
    contract. *)

module SS = Skill_catalog_snapshot
module Svc = Skill_catalog_snapshot_service

open Result.Syntax

type method_ =
  | List
  | Get

let method_of_string = function
  | "skills/list" -> Some List
  | "skills/get" -> Some Get
  | _ -> None

let response ~id result =
  `Assoc [ "jsonrpc", `String "2.0"; "id", id; "result", result ]

(* Refusals carry a closed [reason] in [data] so clients branch on the kind
   and never parse [message]. *)
type refusal_reason =
  | Unknown_skill
  | Snapshot_unavailable
  | File_unreadable
  | Snapshot_stale
  | Approval_invalidated

let refusal_reason_to_wire = function
  | Unknown_skill -> "unknown_skill"
  | Snapshot_unavailable -> "snapshot_unavailable"
  | File_unreadable -> "file_unreadable"
  | Snapshot_stale -> "snapshot_stale"
  | Approval_invalidated -> "approval_invalidated"

let refusal ~id ~reason ?(data = []) message =
  let code =
    match reason with
    | Unknown_skill | Snapshot_stale | Approval_invalidated ->
      Mcp_error_code.Invalid_params
    | Snapshot_unavailable | File_unreadable ->
      Mcp_error_code.Not_ready
  in
  Mcp_error_code.response ~id code message
    ~data:(`Assoc (("reason", `String (refusal_reason_to_wire reason)) :: data))

type availability =
  | Ready of { base_path : string; snapshot : SS.t }
  | Not_registered
  | Uninitialized
  | Invalid_base_path

let published_snapshot ~base_path =
  match Svc.find_workspace_of_base_path ~base_path with
  | Error _ -> Invalid_base_path
  | Ok None -> Not_registered
  | Ok Some workspace -> (
      match Svc.current_published ~workspace with
      | None -> Uninitialized
      | Some { snapshot; config_path = _ } ->
        Ready { base_path = Svc.workspace_base_path workspace; snapshot })

let public_file_path ~base_path path =
  match Fpath.of_string base_path, Fpath.of_string path with
  | Ok base, Ok path ->
    let base = Fpath.rem_empty_seg (Fpath.normalize base) in
    let path = Fpath.normalize path in
    (match Fpath.rem_prefix base path with
     | Some path -> `String (Fpath.to_string path)
     | None -> `Null)
  | Error _, (Ok _ | Error _) | Ok _, Error _ -> `Null

(* Use the selected source of this entry in this snapshot. Both the list
   address and the get read name the same file. *)
let resolved_entry_file ~snapshot (entry : SS.entry) =
  match List.nth_opt (SS.sources snapshot) entry.source_index with
  | None -> None
  | Some scan -> (
      match scan.source.resolution with
      | Skill_source_config.Resolved root ->
        let directory = Filename.concat root entry.directory in
        let ownership_root = Option.value scan.source.source.marketplace_root ~default:root in
        Some (ownership_root, Filename.concat directory "SKILL.md")
      | Skill_source_config.Anchor_unavailable _
      | Skill_source_config.Anchor_invalid _
      | Skill_source_config.Path_rejected _ -> None)

let entry_metadata_json ~snapshot ~base_path (entry : SS.entry) =
  let path =
    match resolved_entry_file ~snapshot entry with
    | Some (_, file) -> public_file_path ~base_path file
    | None -> `Null
  in
  `Assoc
    [ ("name", `String entry.document.name)
    ; ("description", `String entry.document.description)
    ; ( "packageId"
      , `String (Skill_reference.package_id_to_string entry.identity.package_id) )
    ; ( "sourceId"
      , `String (Skill_source_config.source_id_to_string entry.identity.source_id) )
    ; ("path", path)
    ; ("size", `Int entry.byte_size)
    ; ( "sha256"
      , `String (Skill_reference.content_revision_to_string entry.content_revision) )
    ]

let is_withheld withheld (entry : SS.entry) =
  List.mem (Skill_source_config.source_id_to_string entry.identity.source_id) withheld

let handle_list ~base_path ~withheld ~id snapshot =
  let skills =
    SS.effective_entries snapshot
    |> List.filter (fun entry -> not (is_withheld withheld entry))
    |> List.map (entry_metadata_json ~snapshot ~base_path)
  in
  response ~id
    (`Assoc
      [ ("skills", `List skills)
      ; ( "snapshotRevision"
        , `String (SS.snapshot_revision_to_string (SS.snapshot_revision snapshot)) )
      ; ( "catalogRevision"
        , `String (SS.catalog_revision_to_string (SS.catalog_revision snapshot)) )
      ])

let string_param fields key =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`String value) -> Ok (Some value)
  | Some _ -> Error (Printf.sprintf "params.%s must be a string" key)

let content_revision_param fields key =
  let* text = string_param fields key in
  match text with
  | None -> Ok None
  | Some text ->
    Skill_reference.content_revision_of_string text
    |> Result.map Option.some
    |> Result.map_error (fun error ->
      Printf.sprintf "params.%s: %s" key (Agent_core_sha256.hex_error_to_string error))

let int_param fields key =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`Int value) -> Ok (Some value)
  | Some _ -> Error (Printf.sprintf "params.%s must be an integer" key)

let get_params params =
  match params with
  | Some (`Assoc fields) ->
    let* name = string_param fields "name" in
    let* expected_sha256 = content_revision_param fields "expectedSha256" in
    let* expected_size = int_param fields "expectedSize" in
    (match name with
     | Some name when name <> "" -> Ok (name, expected_sha256, expected_size)
     | Some _ | None -> Error "params.name must be a non-empty string")
  | Some _ | None -> Error "params must be an object with name"

let serve_verified_entry ~id ~path ~expected_sha256 ~expected_size
      (entry : SS.entry) (source : Fs_compat.owned_regular_file_prefix) =
  let observed_size = source.file_size in
  let pinned_sha256 =
    Skill_reference.content_revision_to_string entry.content_revision
  in
  let stale data =
    refusal ~id ~reason:Snapshot_stale
      ~data:
        ([ "name", `String entry.document.name
         ; "expectedSha256", `String pinned_sha256
         ] @ data)
      (Printf.sprintf
         "Skill '%s' no longer matches the published snapshot; re-run skills/list after the server refreshes its snapshot"
         entry.document.name)
  in
  if observed_size <> entry.byte_size then
    stale
      [ "expectedSize", `Int entry.byte_size
      ; "observedSize", `Int observed_size
      ]
  else
    let observed = Skill_reference.content_revision_of_source_text source.content in
    let observed_sha256 = Skill_reference.content_revision_to_string observed in
    if not (Skill_reference.equal_content_revision entry.content_revision observed) then
      stale [ "observedSha256", `String observed_sha256 ]
    else
      let invalidated data =
        refusal ~id ~reason:Approval_invalidated
          ~data:(("name", `String entry.document.name) :: data)
          (Printf.sprintf
             "Skill '%s' no longer matches this client's pin; re-run skills/list and re-approve"
             entry.document.name)
      in
      match expected_sha256, expected_size with
      | Some expected, _
        when not (Skill_reference.equal_content_revision expected observed) ->
        invalidated
          [ "expectedSha256", `String (Skill_reference.content_revision_to_string expected)
          ; "observedSha256", `String observed_sha256
          ]
      | _, Some expected when expected <> observed_size ->
        invalidated [ "expectedSize", `Int expected; "observedSize", `Int observed_size ]
      | (Some _ | None), (Some _ | None) ->
        response ~id
          (`Assoc
             [ "name", `String entry.document.name
             ; "packageId",
               `String (Skill_reference.package_id_to_string entry.identity.package_id)
             ; "sourceId",
               `String (Skill_source_config.source_id_to_string entry.identity.source_id)
             ; "path", path
             ; "size", `Int observed_size
             ; "sha256", `String observed_sha256
             ; "body", `String entry.document.body
             ])

let handle_get ~base_path ~withheld ~id ~name ~expected_sha256 ~expected_size snapshot =
  let found =
    match SS.find_effective_by_name snapshot name with
    | Some entry when is_withheld withheld entry -> None
    | (Some _ | None) as found -> found
  in
  match found with
  | None ->
    refusal ~id ~reason:Unknown_skill ~data:[ "name", `String name ]
      (Printf.sprintf "Skill '%s' is not in the published skill catalog" name)
  | Some entry ->
    match resolved_entry_file ~snapshot entry with
    | None ->
      refusal ~id ~reason:File_unreadable ~data:[ "name", `String name ]
        (Printf.sprintf "Skill '%s' has no resolved source in this snapshot" name)
    | Some (ownership_root, file) ->
      let path = public_file_path ~base_path file in
      let unreadable () =
        refusal ~id ~reason:File_unreadable
          ~data:[ "name", `String name; "path", path ]
          (Printf.sprintf "Skill '%s' is published but its SKILL.md could not be read" name)
      in
      (match
         Fs_compat.load_owned_regular_file_prefix
           ~ownership_root ~max_bytes:entry.byte_size file
       with
       | Error error ->
         Log.Misc.warn "MCP skills/get: could not read published Skill %S: %s" name
           (Fs_compat.owned_regular_file_read_error_to_string error);
         unreadable ()
       | Ok None ->
         Log.Misc.warn "MCP skills/get: published Skill %S file is absent" name;
         unreadable ()
       | Ok (Some source) ->
         serve_verified_entry ~id ~path ~expected_sha256 ~expected_size entry source)

let handle ~base_path ~withheld ~id method_ params =
  match published_snapshot ~base_path with
  | Invalid_base_path ->
    refusal ~id ~reason:Snapshot_unavailable
      "The skill snapshot workspace could not be resolved"
  | Not_registered ->
    refusal ~id ~reason:Snapshot_unavailable
      "No skill snapshot has been registered for this workspace"
  | Uninitialized ->
    refusal ~id ~reason:Snapshot_unavailable
      "The skill snapshot for this workspace has not been published yet"
  | Ready { base_path; snapshot } -> (
      match method_ with
      | List -> handle_list ~base_path ~withheld ~id snapshot
      | Get -> (
          match get_params params with
          | Error message -> Mcp_error_code.response ~id Mcp_error_code.Invalid_params message
          | Ok (name, expected_sha256, expected_size) ->
            handle_get ~base_path ~withheld ~id ~name ~expected_sha256 ~expected_size snapshot ))

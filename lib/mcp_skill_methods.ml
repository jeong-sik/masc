(** JSON-RPC handlers for the MCP skill methods over the published Skill
    catalog. See the .mli for the lazy-loading and pin-verification
    contract. *)

module SS = Skill_catalog_snapshot
module Svc = Skill_catalog_snapshot_service

let ( let* ) = Result.bind

type method_ =
  | List
  | Get

let method_of_string = function
  | "skills/list" -> Some List
  | "skills/get" -> Some Get
  | _ -> None

let response ~id result =
  `Assoc [ "jsonrpc", `String "2.0"; "id", id; "result", result ]

let error_with_wire_code ~id code message =
  `Assoc
    [ "jsonrpc", `String "2.0"
    ; "id", id
    ; "error", `Assoc [ "code", `Int code; "message", `String message ]
    ]

let error ~id code message =
  error_with_wire_code ~id (Mcp_error_code.to_wire_code code) message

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
      Mcp_error_code.to_wire_code Mcp_error_code.Invalid_params
    | Snapshot_unavailable | File_unreadable ->
      Mcp_error_code.to_wire_code Mcp_error_code.Not_ready
  in
  `Assoc
    [ ("jsonrpc", `String "2.0")
    ; ("id", id)
    ; ( "error"
      , `Assoc
          [ ("code", `Int code)
          ; ("message", `String message)
          ; ( "data"
            , `Assoc (("reason", `String (refusal_reason_to_wire reason)) :: data) )
          ] )
    ]

type availability =
  | Ready of SS.t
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
      | Some published -> Ready published.snapshot)

(* The file address is exposed relative to the workspace. A package that
   lives outside the workspace gets no address rather than a host path —
   the same boundary the snapshot's public projection draws. *)
let relative_skill_file ~base_path directory =
  let prefix = base_path ^ "/" in
  let prefix_length = String.length prefix in
  if
    String.length directory >= prefix_length
    && String.equal (String.sub directory 0 prefix_length) prefix
  then
    Some
      (String.sub directory prefix_length (String.length directory - prefix_length)
      ^ "/SKILL.md")
  else None

(* A scan records each package directory relative to its source root, so both
   the workspace-relative address and the on-disk file need the resolved
   source root from the snapshot's own source list. An unresolved source, or
   one resolved outside the workspace, yields no address — the same boundary
   the snapshot's public projection draws. *)
let resolved_entry_directory ~snapshot (entry : SS.entry) =
  match List.nth_opt (SS.sources snapshot) entry.source_index with
  | None -> None
  | Some scan -> (
      match scan.source.resolution with
      | Skill_source_config.Resolved resolved_path ->
        Some (Filename.concat resolved_path entry.directory)
      | Skill_source_config.Anchor_unavailable _ -> None
      | Skill_source_config.Anchor_invalid _ -> None
      | Skill_source_config.Path_rejected _ -> None)

let entry_metadata_json ~snapshot ~base_path (entry : SS.entry) =
  let path =
    match
      Option.bind (resolved_entry_directory ~snapshot entry)
        (relative_skill_file ~base_path)
    with
    | Some relative -> `String relative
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

let handle_list ~base_path ~id snapshot =
  let skills =
    List.map (entry_metadata_json ~snapshot ~base_path) (SS.effective_entries snapshot)
  in
  response ~id
    (`Assoc
      [ ("skills", `List skills)
      ; ( "snapshotRevision"
        , `String (SS.snapshot_revision_to_string (SS.snapshot_revision snapshot)) )
      ; ( "catalogRevision"
        , `String (SS.catalog_revision_to_string (SS.catalog_revision snapshot)) )
      ])

(* Sys_error text embeds the host path (pangyo CR 6119044116), so a rejection
   message may only keep the errno phrase after the last ": ". Detail without
   a ": " (the fixed End_of_file phrase) carries no path and is returned as is. *)
let path_free_reason detail =
  match String.rindex_opt detail ':' with
  | Some i when i + 2 <= String.length detail ->
    String.sub detail (i + 2) (String.length detail - i - 2)
  | _ -> detail

let read_file_bytes path =
  try
    let ic = open_in_bin path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr ic)
      (fun () -> Ok (really_input_string ic (in_channel_length ic)))
  with
  | Sys_error message -> Error (path_free_reason message)
  | End_of_file -> Error "the file ended before its declared length could be read"

let observed_sha256 bytes =
  Skill_reference.content_revision_to_string
    (Skill_reference.content_revision_of_source_text bytes)

let string_param fields key =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`String value) -> Ok (Some value)
  | Some _ -> Error (Printf.sprintf "params.%s must be a string" key)

let int_param fields key =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`Int value) -> Ok (Some value)
  | Some _ -> Error (Printf.sprintf "params.%s must be an integer" key)

let get_params params =
  match params with
  | Some (`Assoc fields) ->
    let* name = string_param fields "name" in
    let* expected_sha256 = string_param fields "expectedSha256" in
    let* expected_size = int_param fields "expectedSize" in
    (match name with
     | Some name when name <> "" -> Ok (name, expected_sha256, expected_size)
     | Some _ | None -> Error "params.name must be a non-empty string")
  | Some _ | None -> Error "params must be an object with name"

let handle_get ~base_path ~id ~name ~expected_sha256 ~expected_size snapshot =
  match SS.find_effective_by_name snapshot name with
  | None ->
    refusal ~id ~reason:Unknown_skill ~data:[ ("name", `String name) ]
      (Printf.sprintf "Skill '%s' is not in the published skill catalog" name)
  | Some entry -> (
      match resolved_entry_directory ~snapshot entry with
      | None ->
        refusal ~id ~reason:File_unreadable
          ~data:[ ("name", `String name) ]
          (Printf.sprintf
             "Skill '%s' is published but its source root is no longer resolved"
             name)
      | Some directory -> (
          let file = Filename.concat directory "SKILL.md" in
          match read_file_bytes file with
      | Error detail ->
        let path =
          match relative_skill_file ~base_path directory with
          | Some relative -> `String relative
          | None -> `Null
        in
        refusal ~id ~reason:File_unreadable
          ~data:[ ("name", `String name); ("path", path) ]
          (Printf.sprintf
             "Skill '%s' is published but its SKILL.md could not be read: %s"
             name detail)
      | Ok bytes -> (
          let observed_sha256 = observed_sha256 bytes in
          let observed_size = String.length bytes in
          let pinned_sha256 =
            Skill_reference.content_revision_to_string entry.content_revision
          in
          (* The published pin decides first: a snapshot whose bytes moved
             under it serves nothing, whoever pinned what. *)
          if not (String.equal pinned_sha256 observed_sha256) then
            refusal ~id ~reason:Snapshot_stale
              ~data:
                [ ("name", `String name)
                ; ("expectedSha256", `String pinned_sha256)
                ; ("observedSha256", `String observed_sha256)
                ]
              (Printf.sprintf
                 "Skill '%s' file bytes no longer match the published snapshot revision; re-run skills/list after the server refreshes its snapshot"
                 name)
          else
            let sha_matches =
              match expected_sha256 with
              | Some pinned -> String.equal pinned observed_sha256
              | None -> true
            in
            let size_matches =
              match expected_size with
              | Some pinned -> pinned = observed_size
              | None -> true
            in
            if not sha_matches then
              refusal ~id ~reason:Approval_invalidated
                ~data:
                  [ ("name", `String name)
                  ; ( "expectedSha256"
                    , `String (Option.value ~default:"" expected_sha256) )
                  ; ("observedSha256", `String observed_sha256)
                  ]
                (Printf.sprintf
                   "Skill '%s' no longer matches the revision this client pinned; the existing approval is invalidated — re-run skills/list and re-approve"
                   name)
            else if not size_matches then
              refusal ~id ~reason:Approval_invalidated
                ~data:
                  [ ("name", `String name)
                  ; ("expectedSize", `Int (Option.value ~default:0 expected_size))
                  ; ("observedSize", `Int observed_size)
                  ]
                (Printf.sprintf
                   "Skill '%s' byte size no longer matches what this client pinned; the existing approval is invalidated — re-run skills/list and re-approve"
                   name)
            else
              let path =
                match relative_skill_file ~base_path directory with
                | Some relative -> `String relative
                | None -> `Null
              in
              response ~id
                (`Assoc
                  [ ("name", `String entry.document.name)
                  ; ( "packageId"
                    , `String
                        (Skill_reference.package_id_to_string entry.identity.package_id) )
                  ; ( "sourceId"
                    , `String
                        (Skill_source_config.source_id_to_string
                           entry.identity.source_id) )
                  ; ("path", path)
                  ; ("size", `Int observed_size)
                  ; ("sha256", `String observed_sha256)
                  ; ("body", `String entry.document.body) ]))))

let handle ~base_path ~id method_ params =
  match published_snapshot ~base_path with
  | Invalid_base_path ->
    refusal ~id ~reason:Snapshot_unavailable
      (Printf.sprintf "No skill snapshot workspace exists for base path '%s'" base_path)
  | Not_registered ->
    refusal ~id ~reason:Snapshot_unavailable
      (Printf.sprintf "No skill snapshot has been registered for base path '%s'" base_path)
  | Uninitialized ->
    refusal ~id ~reason:Snapshot_unavailable
      (Printf.sprintf "The skill snapshot for base path '%s' has not been published yet" base_path)
  | Ready snapshot -> (
      match method_ with
      | List -> handle_list ~base_path ~id snapshot
      | Get -> (
          match get_params params with
          | Error message -> error ~id Mcp_error_code.Invalid_params message
          | Ok (name, expected_sha256, expected_size) ->
            handle_get ~base_path ~id ~name ~expected_sha256 ~expected_size snapshot ))

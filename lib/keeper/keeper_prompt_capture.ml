(** See [keeper_prompt_capture.mli]. *)

let ( let* ) = Result.bind

type block =
  { id : Prompt_block_id.t
  ; text : string
  }

type capture =
  { captured_at : float
  ; trace_id : string
  ; absolute_turn : int
  ; blocks : block list
  ; assembled : string option
  ; system_prompt : string option
  ; system_prompt_partition : Yojson.Safe.t option
  }

type block_destination =
  | System_prompt
  | Extra_context
[@@deriving enumerate]

let block_destination_to_string = function
  | System_prompt -> "system_prompt"
  | Extra_context -> "extra_context"
;;

let equal_block_destination a b =
  match a, b with
  | System_prompt, System_prompt | Extra_context, Extra_context -> true
  | System_prompt, Extra_context | Extra_context, System_prompt -> false
;;

type index_block =
  { ib_id : Prompt_block_id.t
  ; ib_bytes : int
  ; ib_sha256 : string
  ; ib_destination : block_destination
  }

type index_entry =
  { ie_trace_id : string
  ; ie_absolute_turn : int
  ; ie_turn_ref : Ids.Turn_ref.t
  ; ie_captured_at : float
  ; ie_blocks : index_block list
  ; ie_ordinary_memory_ids : string list option
  ; ie_total_block_bytes : int
  ; ie_assembled_bytes : int
  ; ie_has_assembled : bool
  ; ie_system_prompt_bytes : int
  ; ie_has_system_prompt : bool
  }

type index_page =
  { ip_keeper : string
  ; ip_entries : index_entry list
  ; ip_skipped_rows : int
  }

type diff_line =
  | Diff_context of
      { old_line : int
      ; new_line : int
      ; text : string
      }
  | Diff_removed of
      { old_line : int
      ; text : string
      }
  | Diff_added of
      { new_line : int
      ; text : string
      }

type diff_hunk =
  { dh_old_start : int
  ; dh_old_count : int
  ; dh_new_start : int
  ; dh_new_count : int
  ; dh_lines : diff_line list
  }

type block_diff =
  | Block_added of
      { id : Prompt_block_id.t
      ; to_bytes : int
      ; to_sha256 : string
      ; to_destination : block_destination
      ; added_lines : int
      ; hunks : diff_hunk list
      }
  | Block_removed of
      { id : Prompt_block_id.t
      ; from_bytes : int
      ; from_sha256 : string
      ; from_destination : block_destination
      ; removed_lines : int
      ; hunks : diff_hunk list
      }
  | Block_changed of
      { id : Prompt_block_id.t
      ; from_bytes : int
      ; to_bytes : int
      ; delta_bytes : int
      ; from_sha256 : string
      ; to_sha256 : string
      ; from_destination : block_destination
      ; to_destination : block_destination
      ; added_lines : int
      ; removed_lines : int
      ; hunks : diff_hunk list
      }
  | Block_unchanged of
      { id : Prompt_block_id.t
      ; bytes : int
      ; sha256 : string
      ; destination : block_destination
      }

type carrier_diff =
  | Carrier_both_absent
  | Carrier_same of
      { bytes : int
      ; sha256 : string
      }
  | Carrier_added of
      { to_bytes : int
      ; to_sha256 : string
      ; added_lines : int
      ; hunks : diff_hunk list
      }
  | Carrier_removed of
      { from_bytes : int
      ; from_sha256 : string
      ; removed_lines : int
      ; hunks : diff_hunk list
      }
  | Carrier_changed of
      { from_bytes : int
      ; to_bytes : int
      ; delta_bytes : int
      ; from_sha256 : string
      ; to_sha256 : string
      ; added_lines : int
      ; removed_lines : int
      ; hunks : diff_hunk list
      }

type prompt_diff =
  { pd_keeper : string
  ; pd_from_turn_ref : Ids.Turn_ref.t
  ; pd_to_turn_ref : Ids.Turn_ref.t
  ; pd_from_captured_at : float
  ; pd_to_captured_at : float
  ; pd_from_total_bytes : int
  ; pd_to_total_bytes : int
  ; pd_delta_bytes : int
  ; pd_blocks : block_diff list
  ; pd_system_prompt : carrier_diff
  ; pd_assembled : carrier_diff
  }

type read_error =
  | Unknown_keeper of string
  | Not_captured
  | Turn_not_captured of Ids.Turn_ref.t
  | Store_read_failed of Dated_jsonl.read_error
  | Malformed of string
  | Invalid_artifact_reference of string
  | Artifact_read_failed of string
  | Artifact_missing of string
  | Artifact_length_mismatch of
      { sha256 : string
      ; expected : int
      ; actual : int
      }

let read_error_to_string = function
  | Unknown_keeper keeper -> Printf.sprintf "invalid keeper name: %s" keeper
  | Not_captured -> "this keeper has not assembled a turn since prompt capture existed"
  | Turn_not_captured turn_ref ->
    Printf.sprintf "no prompt capture for %s" (Ids.Turn_ref.to_string turn_ref)
  | Store_read_failed error -> Dated_jsonl.read_error_to_string error
  | Malformed detail -> Printf.sprintf "capture could not be decoded: %s" detail
  | Invalid_artifact_reference detail ->
    "prompt capture artifact reference is invalid: " ^ detail
  | Artifact_read_failed detail -> "prompt capture artifact read failed: " ^ detail
  | Artifact_missing sha256 -> "prompt capture artifact is absent: " ^ sha256
  | Artifact_length_mismatch { sha256; expected; actual } ->
    Printf.sprintf
      "prompt capture artifact length mismatch sha256=%s expected=%d actual=%d"
      sha256
      expected
      actual
;;

let row_schema = "masc.prompt-capture-row.v1"
let index_schema = "masc.prompt-capture-index.v1"
let capture_schema = "masc.prompt-capture.v1"
let diff_schema = "masc.prompt-diff.v1"
let text_mime = "text/plain;charset=utf-8"

(* Internal persisted row representation: every text body lives in
   [Tool_blob_store] behind a canonical [Tool_output] marker, matching
   [Keeper_provider_input_snapshot]. *)
type artifact =
  { art_bytes : int
  ; art_content_ref : string
  }

type stored_block =
  { sb_id : Prompt_block_id.t
  ; sb_artifact : artifact
  }

type stored_row =
  { row_keeper : string
  ; row_trace_id : string
  ; row_absolute_turn : int
  ; row_turn_ref : Ids.Turn_ref.t
  ; row_captured_at : float
  ; row_blocks : stored_block list
  ; row_ordinary_memory_ids : string list option
  ; row_assembled : artifact option
  ; row_system_prompt : artifact option
  ; row_system_prompt_partition : Yojson.Safe.t option
  }

module Artifact_key = struct
  type t = string * string

  let compare (left_sha, left_mime) (right_sha, right_mime) =
    match String.compare left_sha right_sha with
    | 0 -> String.compare left_mime right_mime
    | order -> order
  ;;
end

module Artifact_map = Map.Make (Artifact_key)
module String_set = Set.Make (String)

(* --- System Prompt Partition Helpers --- *)

let valid_system_prompt_partition = function
  | `Assoc binding
    when List.assoc_opt "carrier" binding = Some (`String "system_prompt") ->
    (match List.assoc_opt "partition" binding with
     | Some (`Assoc fields) ->
       List.assoc_opt "schema" fields
       = Some (`String "masc.logical-context-partition.v2")
       &&
       (match List.assoc_opt "spans" fields with
        | Some (`List _) -> true
        | Some (`Assoc _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null)
        | None -> false)
     | Some (`List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null)
     | None -> false)
  | `Assoc _ | `List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null ->
    false
;;

let system_prompt_block_ids = function
  | None -> []
  | Some (`Assoc binding) ->
    (match List.assoc_opt "partition" binding with
     | Some (`Assoc pfields) ->
       (match List.assoc_opt "spans" pfields with
        | Some (`List spans) ->
          List.filter_map
            (function
              | `Assoc sfields ->
                (match List.assoc_opt "source" sfields with
                 | Some (`Assoc src) ->
                   (match List.assoc_opt "kind" src with
                    | Some (`String "block") ->
                      (match List.assoc_opt "block" src with
                       | Some (`String raw_id) ->
                         (match Prompt_block_id.of_string raw_id with
                          | Ok id -> Some id
                          | Error _ -> None)
                       | Some (`Assoc _ | `List _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null)
                       | None -> None)
                    | Some (`String "unattributed") ->
                      (match List.assoc_opt "reason" src with
                       | Some (`String "existing_prefix") ->
                         Some Prompt_block_id.Keeper_instructions
                       | Some (`String _ | `Assoc _ | `List _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null)
                       | None -> None)
                    | Some (`String _ | `Assoc _ | `List _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null)
                    | None -> None)
                 | Some (`List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null)
                 | None -> None)
              | `List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null ->
                None)
            spans
        | Some (`Assoc _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null)
        | None -> [])
     | Some (`List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null)
     | None -> [])
  | Some (`List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null) -> []
;;

let destination_of_block ~system_blocks id =
  if List.exists (Prompt_block_id.equal id) system_blocks
  then System_prompt
  else Extra_context
;;

(* --- Strict JSON Codecs for Persisted Rows --- *)

let exact_fields expected fields =
  List.length expected = List.length fields
  && List.for_all (fun name -> List.mem_assoc name fields) expected
;;

let field name fields =
  match List.assoc_opt name fields with
  | Some value -> Ok value
  | None -> Error ("missing field " ^ name)
;;

let nonempty_string name = function
  | `String value when not (String.equal value "") -> Ok value
  | `String _ | `Assoc _ | `List _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null ->
    Error (name ^ " must be a non-empty string")
;;

let nonnegative_int name = function
  | `Int value when value >= 0 -> Ok value
  | `Int _ | `Assoc _ | `List _ | `String _ | `Bool _ | `Intlit _ | `Float _ | `Null ->
    Error (name ^ " must be a non-negative integer")
;;

let artifact_to_json artifact =
  `Assoc
    [ "bytes", `Int artifact.art_bytes
    ; "content_ref", `String artifact.art_content_ref
    ]
;;

let artifact_of_json = function
  | `Assoc fields when exact_fields [ "bytes"; "content_ref" ] fields ->
    let* bytes_json = field "bytes" fields in
    let* bytes = nonnegative_int "artifact.bytes" bytes_json in
    let* content_ref_json = field "content_ref" fields in
    let* content_ref = nonempty_string "artifact.content_ref" content_ref_json in
    Ok { art_bytes = bytes; art_content_ref = content_ref }
  | `Assoc _ -> Error "artifact fields are not exact"
  | `List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null ->
    Error "artifact must be an object"
;;

let stored_block_to_json sb =
  `Assoc
    [ "id", `String (Prompt_block_id.to_string sb.sb_id)
    ; "artifact", artifact_to_json sb.sb_artifact
    ]
;;

let stored_block_of_json = function
  | `Assoc fields when exact_fields [ "id"; "artifact" ] fields ->
    let* id_json = field "id" fields in
    let* raw_id = nonempty_string "block.id" id_json in
    let* sb_id = Prompt_block_id.of_string raw_id in
    let* art_json = field "artifact" fields in
    let* sb_artifact = artifact_of_json art_json in
    Ok { sb_id; sb_artifact }
  | `Assoc _ -> Error "block fields are not exact"
  | `List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null ->
    Error "block must be an object"
;;

let ordinary_memory_ids_to_json = function
  | None -> `Null
  | Some ids -> `List (List.map (fun id -> `String id) ids)

let validate_ordinary_memory_ids ~has_recall = function
  | None | Some [] -> Ok ()
  | Some (_ :: _) when not has_recall ->
    Error "ordinary memory IDs require a nonempty memory_os_recall block"
  | Some ids ->
    let rec check seen = function
      | [] -> Ok ()
      | id :: rest when Keeper_memory_os_types.is_ordinary_memory_id id
                     && not (String_set.mem id seen) ->
        check (String_set.add id seen) rest
      | _ :: _ -> Error "invalid or duplicate ordinary memory id in prompt capture"
    in
    check String_set.empty ids

let row_to_json row =
  `Assoc
    [ "schema", `String row_schema
    ; "keeper", `String row.row_keeper
    ; "trace_id", `String row.row_trace_id
    ; "absolute_turn", `Int row.row_absolute_turn
    ; "turn_ref", Ids.Turn_ref.to_yojson row.row_turn_ref
    ; "captured_at", `Float row.row_captured_at
    ; "blocks", `List (List.map stored_block_to_json row.row_blocks)
    ; "ordinary_memory_ids", ordinary_memory_ids_to_json row.row_ordinary_memory_ids
    ; ( "assembled"
      , match row.row_assembled with
        | None -> `Null
        | Some art -> artifact_to_json art )
    ; ( "system_prompt"
      , match row.row_system_prompt with
        | None -> `Null
        | Some art -> artifact_to_json art )
    ; ( "system_prompt_partition"
      , Option.value ~default:`Null row.row_system_prompt_partition )
    ]
;;

let decode_stored_blocks = function
  | `List items ->
    let rec loop seen acc = function
      | [] -> Ok (List.rev acc)
      | item :: rest ->
        let* sb = stored_block_of_json item in
        if List.exists (Prompt_block_id.equal sb.sb_id) seen
        then
          Error
            (Printf.sprintf
               "duplicate prompt block id: %s"
               (Prompt_block_id.to_string sb.sb_id))
        else loop (sb.sb_id :: seen) (sb :: acc) rest
    in
    loop [] [] items
  | `Assoc _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null ->
    Error "blocks must be a list"
;;

let row_of_json = function
  | `Assoc fields
    when exact_fields
           [ "schema"
           ; "keeper"
           ; "trace_id"
           ; "absolute_turn"
           ; "turn_ref"
           ; "captured_at"
           ; "blocks"
           ; "assembled"
           ; "system_prompt"
           ; "system_prompt_partition"
           ]
           (List.remove_assoc "ordinary_memory_ids" fields) ->
    let* schema_json = field "schema" fields in
    let* schema = nonempty_string "schema" schema_json in
    let* () =
      if String.equal schema row_schema
      then Ok ()
      else Error ("unknown schema " ^ schema)
    in
    let* keeper_json = field "keeper" fields in
    let* row_keeper = nonempty_string "keeper" keeper_json in
    let* trace_json = field "trace_id" fields in
    let* row_trace_id = nonempty_string "trace_id" trace_json in
    let* turn_json = field "absolute_turn" fields in
    let* row_absolute_turn = nonnegative_int "absolute_turn" turn_json in
    let* turn_ref_json = field "turn_ref" fields in
    let* row_turn_ref = Ids.Turn_ref.of_yojson turn_ref_json in
    let expected_turn_ref =
      Ids.Turn_ref.make ~trace_id:row_trace_id ~absolute_turn:row_absolute_turn
    in
    let* () =
      if Ids.Turn_ref.equal row_turn_ref expected_turn_ref
      then Ok ()
      else Error "turn_ref does not match trace_id and absolute_turn"
    in
    let* captured_at_json = field "captured_at" fields in
    let* row_captured_at =
      match captured_at_json with
      | `Float value when Float.is_finite value && value >= 0. -> Ok value
      | `Int value when value >= 0 -> Ok (Float.of_int value)
      | `Float _ | `Int _ | `Assoc _ | `List _ | `String _ | `Bool _ | `Intlit _ | `Null ->
        Error "captured_at must be a non-negative finite number"
    in
    let* blocks_json = field "blocks" fields in
    let* row_blocks = decode_stored_blocks blocks_json in
    let* row_ordinary_memory_ids =
      match List.assoc_opt "ordinary_memory_ids" fields with
      | None | Some `Null -> Ok None
      | Some (`List ids) ->
        let rec decode acc = function
          | [] -> Ok (Some (List.rev acc))
          | `String id :: rest -> decode (id :: acc) rest
          | _ :: _ -> Error "ordinary_memory_ids must contain strings"
        in
        decode [] ids
      | Some _ -> Error "ordinary_memory_ids must be a list or null"
    in
    let* () = validate_ordinary_memory_ids row_ordinary_memory_ids
        ~has_recall:(List.exists (fun block -> Prompt_block_id.equal block.sb_id Memory_os_recall
          && block.sb_artifact.art_bytes > 0) row_blocks) in
    let* assembled_json = field "assembled" fields in
    let* row_assembled =
      match assembled_json with
      | `Null -> Ok None
      | (`Assoc _ | `List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _) as json ->
        Result.map Option.some (artifact_of_json json)
    in
    let* sys_json = field "system_prompt" fields in
    let* part_json = field "system_prompt_partition" fields in
    let* row_system_prompt, row_system_prompt_partition =
      match sys_json, part_json with
      | `Null, `Null -> Ok (None, None)
      | (`Assoc _ as art_json), (`Assoc _ as partition)
        when valid_system_prompt_partition partition ->
        let* art = artifact_of_json art_json in
        Ok (Some art, Some partition)
      | ( (`Null | `Assoc _ | `List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _)
        , (`Null | `Assoc _ | `List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _) ) ->
        Error "capture system prompt and partition must be present together"
    in
    Ok
      { row_keeper
      ; row_trace_id
      ; row_absolute_turn
      ; row_turn_ref
      ; row_captured_at
      ; row_blocks
      ; row_ordinary_memory_ids
      ; row_assembled
      ; row_system_prompt
      ; row_system_prompt_partition
      }
  | `Assoc _ -> Error "capture row fields are not exact"
  | `List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null ->
    Error "capture row must be an object"
;;

let row_of_recent_entry = function
  | Dated_jsonl.Malformed_json { path; line_number; detail } ->
    Error
      (Malformed
         (Printf.sprintf
            "%s:%s: %s"
            path
            (Option.fold ~none:"?" ~some:string_of_int line_number)
            detail))
  | Dated_jsonl.Parsed json ->
    Result.map_error (fun detail -> Malformed detail) (row_of_json json)
;;

(* --- Artifact Reuse & Blob I/O --- *)

let artifact_reference artifact =
  match Tool_output.decode_from_agent_core artifact.art_content_ref with
  | Tool_output.Decoded reference when reference.bytes = artifact.art_bytes ->
    Ok reference
  | Tool_output.Decoded reference ->
    Error
      (Invalid_artifact_reference
         (Printf.sprintf
            "declared bytes %d do not match marker bytes %d"
            artifact.art_bytes
            reference.bytes))
  | Tool_output.Not_marker ->
    Error (Invalid_artifact_reference "value is not an artifact marker")
  | Tool_output.Invalid_marker { detail } ->
    Error (Invalid_artifact_reference detail)
;;

let reusable_artifacts row =
  let add reusable artifact =
    match Tool_output.decode_from_agent_core artifact.art_content_ref with
    | Tool_output.Decoded reference when reference.bytes = artifact.art_bytes ->
      Artifact_map.add (reference.sha256, reference.mime) artifact reusable
    | Tool_output.Decoded _ | Tool_output.Not_marker | Tool_output.Invalid_marker _ ->
      reusable
  in
  let reusable =
    List.fold_left
      (fun reusable sb -> add reusable sb.sb_artifact)
      Artifact_map.empty
      row.row_blocks
  in
  let reusable =
    match row.row_assembled with
    | Some art -> add reusable art
    | None -> reusable
  in
  match row.row_system_prompt with
  | Some art -> add reusable art
  | None -> reusable
;;

let latest_row_for_reuse store =
  match
    Dated_jsonl.find_latest_entry_result store (fun entry ->
      Some (row_of_recent_entry entry))
  with
  | Error error -> Error (Store_read_failed error)
  | Ok None -> Ok None
  | Ok (Some (Ok row)) -> Ok (Some row)
  | Ok (Some (Error error)) -> Error error
;;

let store_artifact blob_store ~reusable payload =
  let bytes_length = String.length (Tool_blob_store.prepared_bytes payload) in
  let sha256 = Tool_blob_store.prepared_sha256 payload in
  match Artifact_map.find_opt (sha256, text_mime) reusable with
  | Some artifact when artifact.art_bytes = bytes_length -> artifact, reusable
  | Some _ | None ->
    let reference =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Tool_blob_store.put_prepared_durable_reuse blob_store ~payload ~mime:text_mime)
    in
    let reference = Tool_output.with_preview reference "" in
    let artifact =
      { art_bytes = bytes_length
      ; art_content_ref =
          Tool_output.encode_for_agent_core (Tool_output.Stored reference)
      }
    in
    artifact, Artifact_map.add (sha256, text_mime) artifact reusable
;;

let fetch_artifact blob_store artifact =
  let* reference = artifact_reference artifact in
  match Tool_blob_store.fetch blob_store ~sha256:reference.sha256 with
  | Error error ->
    Error (Artifact_read_failed (Tool_blob_store.fetch_error_to_string error))
  | Ok None -> Error (Artifact_missing reference.sha256)
  | Ok (Some content) when String.length content = artifact.art_bytes ->
    Ok (reference.sha256, content)
  | Ok (Some content) ->
    Error
      (Artifact_length_mismatch
         { sha256 = reference.sha256
         ; expected = artifact.art_bytes
         ; actual = String.length content
         })
;;

(* --- Write --- *)

(* The turn this describes is already proceeding. Losing its capture is an
   observation gap, not a reason to fail dispatch. Cancellation is never
   absorbed. *)
let write ~config ~keeper ~trace_id ~absolute_turn ~ordinary_memory_ids ~blocks ~assembled ~system_prompt =
  if not (Keeper_config.validate_name keeper)
  then
    Log.Keeper.warn
      ~keeper_name:keeper
      "prompt capture write skipped: invalid keeper name=%s"
      keeper
  else match validate_ordinary_memory_ids ordinary_memory_ids
      ~has_recall:(List.exists (fun (id, text) -> Prompt_block_id.equal id Memory_os_recall
        && String.length text > 0) blocks) with
  | Error detail -> Log.Keeper.warn ~keeper_name:keeper "prompt capture write skipped: %s" detail
  | Ok () ->
  let write_inner () =
    let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn in
    let redact = Observability_redact.redact_text in
    let system_prompt_partition =
      Option.map Keeper_context_assembly.system_prompt_receipt_to_json system_prompt
    in
    let block_payloads, assembled_payload, system_payload =
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        let b_payloads =
          List.map
            (fun (id, text) ->
               id, Tool_blob_store.prepare_payload ~bytes:(redact text))
            blocks
        in
        let a_payload =
          Option.map
            (fun text -> Tool_blob_store.prepare_payload ~bytes:(redact text))
            assembled
        in
        let s_payload =
          Option.map
            (fun (issued : Keeper_context_assembly.system_prompt) ->
               Tool_blob_store.prepare_payload ~bytes:(redact issued.text))
            system_prompt
        in
        b_payloads, a_payload, s_payload)
    in
    let store = Keeper_types_support.keeper_prompt_capture_store config keeper in
    let blob_store = Tool_blob_store.create ~base_path:config.Workspace.base_path in
    let reusable =
      match latest_row_for_reuse store with
      | Ok (Some row) -> reusable_artifacts row
      | Ok None -> Artifact_map.empty
      | Error error ->
        Log.Keeper.warn
          ~keeper_name:keeper
          "prompt capture artifact reuse unavailable: %s"
          (read_error_to_string error);
        Artifact_map.empty
    in
    let reusable, row_blocks =
      List.fold_left_map
        (fun reusable (id, payload) ->
           let art, reusable = store_artifact blob_store ~reusable payload in
           reusable, { sb_id = id; sb_artifact = art })
        reusable
        block_payloads
    in
    let row_assembled, reusable =
      match assembled_payload with
      | None -> None, reusable
      | Some payload ->
        let art, reusable = store_artifact blob_store ~reusable payload in
        Some art, reusable
    in
    let row_system_prompt, _ =
      match system_payload with
      | None -> None, reusable
      | Some payload ->
        let art, reusable = store_artifact blob_store ~reusable payload in
        Some art, reusable
    in
    let row =
      { row_keeper = keeper
      ; row_trace_id = trace_id
      ; row_absolute_turn = absolute_turn
      ; row_turn_ref = turn_ref
      ; row_captured_at = Time_compat.now ()
      ; row_blocks
      ; row_ordinary_memory_ids = ordinary_memory_ids
      ; row_assembled
      ; row_system_prompt
      ; row_system_prompt_partition = system_prompt_partition
      }
    in
    Dated_jsonl.append store (row_to_json row)
  in
  match write_inner () with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as error) -> raise error
  | exception exn ->
    Log.Keeper.warn
      ~keeper_name:keeper
      "prompt capture write failed trace=%s turn=%d: %s"
      trace_id
      absolute_turn
      (Printexc.to_string exn)
;;

(* --- Read & Index --- *)

let index_entry_of_row row =
  let system_blocks = system_prompt_block_ids row.row_system_prompt_partition in
  let rec build_blocks acc total_bytes = function
    | [] -> Ok (List.rev acc, total_bytes)
    | sb :: rest ->
      let* reference = artifact_reference sb.sb_artifact in
      let ib =
        { ib_id = sb.sb_id
        ; ib_bytes = sb.sb_artifact.art_bytes
        ; ib_sha256 = reference.sha256
        ; ib_destination = destination_of_block ~system_blocks sb.sb_id
        }
      in
      build_blocks (ib :: acc) (total_bytes + sb.sb_artifact.art_bytes) rest
  in
  let* ie_blocks, ie_total_block_bytes = build_blocks [] 0 row.row_blocks in
  let* ie_assembled_bytes, ie_has_assembled =
    match row.row_assembled with
    | None -> Ok (0, false)
    | Some art ->
      let* _ = artifact_reference art in
      Ok (art.art_bytes, true)
  in
  let* ie_system_prompt_bytes, ie_has_system_prompt =
    match row.row_system_prompt with
    | None -> Ok (0, false)
    | Some art ->
      let* _ = artifact_reference art in
      Ok (art.art_bytes, true)
  in
  Ok
    { ie_trace_id = row.row_trace_id
    ; ie_absolute_turn = row.row_absolute_turn
    ; ie_turn_ref = row.row_turn_ref
    ; ie_captured_at = row.row_captured_at
    ; ie_blocks
    ; ie_ordinary_memory_ids = row.row_ordinary_memory_ids
    ; ie_total_block_bytes
    ; ie_assembled_bytes
    ; ie_has_assembled
    ; ie_system_prompt_bytes
    ; ie_has_system_prompt
    }
;;

let hydrate_row ~config row =
  let blob_store = Tool_blob_store.create ~base_path:config.Workspace.base_path in
  let rec fetch_blocks acc = function
    | [] -> Ok (List.rev acc)
    | sb :: rest ->
      let* _, text = fetch_artifact blob_store sb.sb_artifact in
      fetch_blocks ({ id = sb.sb_id; text } :: acc) rest
  in
  let* blocks = fetch_blocks [] row.row_blocks in
  let* assembled =
    match row.row_assembled with
    | None -> Ok None
    | Some art ->
      let* _, text = fetch_artifact blob_store art in
      Ok (Some text)
  in
  let* system_prompt =
    match row.row_system_prompt with
    | None -> Ok None
    | Some art ->
      let* _, text = fetch_artifact blob_store art in
      Ok (Some text)
  in
  Ok
    { captured_at = row.row_captured_at
    ; trace_id = row.row_trace_id
    ; absolute_turn = row.row_absolute_turn
    ; blocks
    ; assembled
    ; system_prompt
    ; system_prompt_partition = row.row_system_prompt_partition
    }
;;

let find_row ~config ~keeper ~turn_ref =
  if not (Keeper_config.validate_name keeper)
  then Error (Unknown_keeper keeper)
  else (
    let store = Keeper_types_support.keeper_prompt_capture_store config keeper in
    let wanted_trace = Ids.Turn_ref.trace_id turn_ref in
    let wanted_turn = Ids.Turn_ref.absolute_turn turn_ref in
    match
      Dated_jsonl.find_latest_entry_result store (fun entry ->
        match row_of_recent_entry entry with
        | Error error -> Some (Error error)
        | Ok row when Ids.Turn_ref.equal row.row_turn_ref turn_ref ->
          if String.equal row.row_keeper keeper
          then Some (Ok row)
          else Some (Error (Malformed "capture row keeper does not match store"))
        | Ok row
          when String.equal row.row_trace_id wanted_trace
               && row.row_absolute_turn < wanted_turn ->
          Some (Error (Turn_not_captured turn_ref))
        | Ok _ -> None)
    with
    | Error error -> Error (Store_read_failed error)
    | Ok None -> Error (Turn_not_captured turn_ref)
    | Ok (Some result) -> result)
;;

let read ~config ~keeper =
  if not (Keeper_config.validate_name keeper)
  then Error (Unknown_keeper keeper)
  else (
    let store = Keeper_types_support.keeper_prompt_capture_store config keeper in
    match
      Dated_jsonl.find_latest_entry_result store (fun entry ->
        Some (row_of_recent_entry entry))
    with
    | Error error -> Error (Store_read_failed error)
    | Ok None -> Error Not_captured
    | Ok (Some (Error error)) -> Error error
    | Ok (Some (Ok row)) ->
      if String.equal row.row_keeper keeper
      then hydrate_row ~config row
      else Error (Malformed "capture row keeper does not match store"))
;;

let read_turn ~config ~keeper ~turn_ref =
  let* row = find_row ~config ~keeper ~turn_ref in
  hydrate_row ~config row
;;

let default_index_limit = 50

let list_recent ~config ~keeper ~limit =
  if not (Keeper_config.validate_name keeper)
  then Error (Unknown_keeper keeper)
  else (
    let limit = Int.max 1 limit in
    let store = Keeper_types_support.keeper_prompt_capture_store config keeper in
    match Dated_jsonl.read_recent_result store limit with
    | Error error -> Error (Store_read_failed error)
    | Ok rows_oldest_first ->
      let entries_rev, _, skipped =
        List.fold_left
          (fun (acc, seen, skipped) entry ->
             match row_of_recent_entry entry with
             | Error _ -> acc, seen, skipped + 1
             | Ok row when not (String.equal row.row_keeper keeper) ->
               acc, seen, skipped + 1
             | Ok row ->
               let key = Ids.Turn_ref.to_string row.row_turn_ref in
               if String_set.mem key seen
               then acc, seen, skipped
               else
                 (match index_entry_of_row row with
                  | Ok index_entry ->
                    index_entry :: acc, String_set.add key seen, skipped
                  | Error _ -> acc, seen, skipped + 1))
          ([], String_set.empty, 0)
          (List.rev rows_oldest_first)
      in
      Ok
        { ip_keeper = keeper
        ; ip_entries = List.rev entries_rev
        ; ip_skipped_rows = skipped
        })
;;

(* --- Pure Linear-Space Line Diff (Hirschberg LCS + Unified Hunks) --- *)

let unified_context_lines = 3

let split_lines_single text =
  if String.length text = 0
  then [||]
  else
    let parts = String.split_on_char '\n' text in
    let trimmed =
      match List.rev parts with
      | "" :: rest when List.length parts > 1 -> List.rev rest
      | [] | _ :: _ -> parts
    in
    Array.of_list trimmed
;;

let split_lines_pair ~before ~after =
  if String.length before = 0
  then [||], split_lines_single after
  else if String.length after = 0
  then split_lines_single before, [||]
  else if String.ends_with ~suffix:"\n" before && String.ends_with ~suffix:"\n" after
  then split_lines_single before, split_lines_single after
  else
    ( Array.of_list (String.split_on_char '\n' before)
    , Array.of_list (String.split_on_char '\n' after) )
;;

let lcs_row ~reverse a a0 a_len b b0 b_len =
  let prev = Array.make (b_len + 1) 0 in
  let curr = Array.make (b_len + 1) 0 in
  for i = 0 to a_len - 1 do
    let ai = if reverse then a.(a0 + a_len - 1 - i) else a.(a0 + i) in
    curr.(0) <- 0;
    for j = 0 to b_len - 1 do
      let bj = if reverse then b.(b0 + b_len - 1 - j) else b.(b0 + j) in
      curr.(j + 1)
      <- (if String.equal ai bj
          then prev.(j) + 1
          else Int.max prev.(j + 1) curr.(j))
    done;
    Array.blit curr 0 prev 0 (b_len + 1)
  done;
  prev
;;

let rec hirschberg a a0 a_len b b0 b_len acc =
  let p = ref 0 in
  while !p < a_len && !p < b_len && String.equal a.(a0 + !p) b.(b0 + !p) do
    incr p
  done;
  let acc = ref acc in
  for k = 0 to !p - 1 do
    acc :=
      Diff_context { old_line = a0 + k + 1; new_line = b0 + k + 1; text = a.(a0 + k) }
      :: !acc
  done;
  let a0' = a0 + !p in
  let a_len' = a_len - !p in
  let b0' = b0 + !p in
  let b_len' = b_len - !p in
  let s = ref 0 in
  while
    !s < a_len'
    && !s < b_len'
    && String.equal a.(a0' + a_len' - 1 - !s) b.(b0' + b_len' - 1 - !s)
  do
    incr s
  done;
  let a_mid = a_len' - !s in
  let b_mid = b_len' - !s in
  let mid_acc =
    if a_mid = 0
    then (
      let cur = ref !acc in
      for j = 0 to b_mid - 1 do
        cur := Diff_added { new_line = b0' + j + 1; text = b.(b0' + j) } :: !cur
      done;
      !cur)
    else if b_mid = 0
    then (
      let cur = ref !acc in
      for i = 0 to a_mid - 1 do
        cur := Diff_removed { old_line = a0' + i + 1; text = a.(a0' + i) } :: !cur
      done;
      !cur)
    else if a_mid = 1
    then (
      let target = a.(a0') in
      let found = ref (-1) in
      let j = ref 0 in
      while !j < b_mid && !found < 0 do
        if String.equal target b.(b0' + !j) then found := !j;
        incr j
      done;
      let cur = ref !acc in
      if !found >= 0
      then (
        for k = 0 to !found - 1 do
          cur := Diff_added { new_line = b0' + k + 1; text = b.(b0' + k) } :: !cur
        done;
        cur :=
          Diff_context { old_line = a0' + 1; new_line = b0' + !found + 1; text = target }
          :: !cur;
        for k = !found + 1 to b_mid - 1 do
          cur := Diff_added { new_line = b0' + k + 1; text = b.(b0' + k) } :: !cur
        done;
        !cur)
      else (
        cur := Diff_removed { old_line = a0' + 1; text = target } :: !cur;
        for k = 0 to b_mid - 1 do
          cur := Diff_added { new_line = b0' + k + 1; text = b.(b0' + k) } :: !cur
        done;
        !cur))
    else (
      let mid = a_mid / 2 in
      let fwd = lcs_row ~reverse:false a a0' mid b b0' b_mid in
      let bwd = lcs_row ~reverse:true a (a0' + mid) (a_mid - mid) b b0' b_mid in
      let best_k = ref 0 in
      let best_score = ref (-1) in
      for k = 0 to b_mid do
        let score = fwd.(k) + bwd.(b_mid - k) in
        if score > !best_score
        then (
          best_score := score;
          best_k := k)
      done;
      let left_acc = hirschberg a a0' mid b b0' !best_k !acc in
      hirschberg
        a
        (a0' + mid)
        (a_mid - mid)
        b
        (b0' + !best_k)
        (b_mid - !best_k)
        left_acc)
  in
  let out = ref mid_acc in
  for k = 0 to !s - 1 do
    out :=
      Diff_context
        { old_line = a0' + a_mid + k + 1
        ; new_line = b0' + b_mid + k + 1
        ; text = a.(a0' + a_mid + k)
        }
      :: !out
  done;
  !out
;;

let group_hunks (lines : diff_line list) =
  let arr = Array.of_list lines in
  let len = Array.length arr in
  if len = 0
  then [], 0, 0
  else (
    let old_before = Array.make (len + 1) 0 in
    let new_before = Array.make (len + 1) 0 in
    let removed_total = ref 0 in
    let added_total = ref 0 in
    let ranges_rev = ref [] in
    for i = 0 to len - 1 do
      let ob = old_before.(i) in
      let nb = new_before.(i) in
      match arr.(i) with
      | Diff_context _ ->
        old_before.(i + 1) <- ob + 1;
        new_before.(i + 1) <- nb + 1
      | Diff_removed _ ->
        old_before.(i + 1) <- ob + 1;
        new_before.(i + 1) <- nb;
        incr removed_total;
        let lo = Int.max 0 (i - unified_context_lines) in
        let hi = Int.min (len - 1) (i + unified_context_lines) in
        ranges_rev :=
          (match !ranges_rev with
           | (prev_lo, prev_hi) :: rest when lo <= prev_hi + 1 ->
             (prev_lo, Int.max prev_hi hi) :: rest
           | ([] | _ :: _) as current -> (lo, hi) :: current)
      | Diff_added _ ->
        old_before.(i + 1) <- ob;
        new_before.(i + 1) <- nb + 1;
        incr added_total;
        let lo = Int.max 0 (i - unified_context_lines) in
        let hi = Int.min (len - 1) (i + unified_context_lines) in
        ranges_rev :=
          (match !ranges_rev with
           | (prev_lo, prev_hi) :: rest when lo <= prev_hi + 1 ->
             (prev_lo, Int.max prev_hi hi) :: rest
           | ([] | _ :: _) as current -> (lo, hi) :: current)
    done;
    let hunks =
      List.rev !ranges_rev
      |> List.map (fun (lo, hi) ->
        let dh_lines =
          List.init (hi - lo + 1) (fun offset -> arr.(lo + offset))
        in
        let dh_old_count = old_before.(hi + 1) - old_before.(lo) in
        let dh_new_count = new_before.(hi + 1) - new_before.(lo) in
        let dh_old_start =
          old_before.(lo) + if dh_old_count = 0 then 0 else 1
        in
        let dh_new_start =
          new_before.(lo) + if dh_new_count = 0 then 0 else 1
        in
        { dh_old_start; dh_old_count; dh_new_start; dh_new_count; dh_lines })
    in
    hunks, !added_total, !removed_total)
;;

let diff_texts ~before ~after =
  let a, b = split_lines_pair ~before ~after in
  let flat =
    hirschberg a 0 (Array.length a) b 0 (Array.length b) [] |> List.rev
  in
  group_hunks flat
;;

let all_added_hunks text =
  let lines = split_lines_single text in
  let count = Array.length lines in
  if count = 0
  then [], 0
  else
    ( [ { dh_old_start = 0
        ; dh_old_count = 0
        ; dh_new_start = 1
        ; dh_new_count = count
        ; dh_lines =
            List.init count (fun idx ->
              Diff_added { new_line = idx + 1; text = lines.(idx) })
        }
      ]
    , count )
;;

let all_removed_hunks text =
  let lines = split_lines_single text in
  let count = Array.length lines in
  if count = 0
  then [], 0
  else
    ( [ { dh_old_start = 1
        ; dh_old_count = count
        ; dh_new_start = 0
        ; dh_new_count = 0
        ; dh_lines =
            List.init count (fun idx ->
              Diff_removed { old_line = idx + 1; text = lines.(idx) })
        }
      ]
    , count )
;;

(* --- Diff Turns --- *)

let diff_carrier blob_store from_opt to_opt =
  match from_opt, to_opt with
  | None, None -> Ok Carrier_both_absent
  | None, Some to_art ->
    let* to_sha256, to_text = fetch_artifact blob_store to_art in
    let hunks, added_lines = all_added_hunks to_text in
    Ok
      (Carrier_added
         { to_bytes = to_art.art_bytes; to_sha256; added_lines; hunks })
  | Some from_art, None ->
    let* from_sha256, from_text = fetch_artifact blob_store from_art in
    let hunks, removed_lines = all_removed_hunks from_text in
    Ok
      (Carrier_removed
         { from_bytes = from_art.art_bytes; from_sha256; removed_lines; hunks })
  | Some from_art, Some to_art ->
    let* from_ref = artifact_reference from_art in
    let* to_ref = artifact_reference to_art in
    if
      String.equal from_ref.sha256 to_ref.sha256
      && from_art.art_bytes = to_art.art_bytes
    then Ok (Carrier_same { bytes = to_art.art_bytes; sha256 = to_ref.sha256 })
    else (
      let* from_sha256, from_text = fetch_artifact blob_store from_art in
      let* to_sha256, to_text = fetch_artifact blob_store to_art in
      let hunks, added_lines, removed_lines =
        diff_texts ~before:from_text ~after:to_text
      in
      Ok
        (Carrier_changed
           { from_bytes = from_art.art_bytes
           ; to_bytes = to_art.art_bytes
           ; delta_bytes = to_art.art_bytes - from_art.art_bytes
           ; from_sha256
           ; to_sha256
           ; added_lines
           ; removed_lines
           ; hunks
           }))
;;

let diff_turns ~config ~keeper ~from_ref ~to_ref =
  let* from_row = find_row ~config ~keeper ~turn_ref:from_ref in
  let* to_row = find_row ~config ~keeper ~turn_ref:to_ref in
  let blob_store = Tool_blob_store.create ~base_path:config.Workspace.base_path in
  let from_sys = system_prompt_block_ids from_row.row_system_prompt_partition in
  let to_sys = system_prompt_block_ids to_row.row_system_prompt_partition in
  let find_in blocks id =
    List.find_opt (fun sb -> Prompt_block_id.equal sb.sb_id id) blocks
  in
  let rec diff_to_blocks acc = function
    | [] -> Ok (List.rev acc)
    | to_sb :: rest ->
      let to_destination = destination_of_block ~system_blocks:to_sys to_sb.sb_id in
      let* item =
        match find_in from_row.row_blocks to_sb.sb_id with
        | None ->
          let* to_sha256, to_text = fetch_artifact blob_store to_sb.sb_artifact in
          let hunks, added_lines = all_added_hunks to_text in
          Ok
            (Block_added
               { id = to_sb.sb_id
               ; to_bytes = to_sb.sb_artifact.art_bytes
               ; to_sha256
               ; to_destination
               ; added_lines
               ; hunks
               })
        | Some from_sb ->
          let from_destination =
            destination_of_block ~system_blocks:from_sys from_sb.sb_id
          in
          let* from_ref_art = artifact_reference from_sb.sb_artifact in
          let* to_ref_art = artifact_reference to_sb.sb_artifact in
          let same_content =
            String.equal from_ref_art.sha256 to_ref_art.sha256
            && from_sb.sb_artifact.art_bytes = to_sb.sb_artifact.art_bytes
          in
          if same_content && equal_block_destination from_destination to_destination
          then
            Ok
              (Block_unchanged
                 { id = to_sb.sb_id
                 ; bytes = to_sb.sb_artifact.art_bytes
                 ; sha256 = to_ref_art.sha256
                 ; destination = to_destination
                 })
          else if same_content
          then
            Ok
              (Block_changed
                 { id = to_sb.sb_id
                 ; from_bytes = from_sb.sb_artifact.art_bytes
                 ; to_bytes = to_sb.sb_artifact.art_bytes
                 ; delta_bytes = 0
                 ; from_sha256 = from_ref_art.sha256
                 ; to_sha256 = to_ref_art.sha256
                 ; from_destination
                 ; to_destination
                 ; added_lines = 0
                 ; removed_lines = 0
                 ; hunks = []
                 })
          else (
            let* from_sha256, from_text = fetch_artifact blob_store from_sb.sb_artifact in
            let* to_sha256, to_text = fetch_artifact blob_store to_sb.sb_artifact in
            let hunks, added_lines, removed_lines =
              diff_texts ~before:from_text ~after:to_text
            in
            Ok
              (Block_changed
                 { id = to_sb.sb_id
                 ; from_bytes = from_sb.sb_artifact.art_bytes
                 ; to_bytes = to_sb.sb_artifact.art_bytes
                 ; delta_bytes =
                     to_sb.sb_artifact.art_bytes - from_sb.sb_artifact.art_bytes
                 ; from_sha256
                 ; to_sha256
                 ; from_destination
                 ; to_destination
                 ; added_lines
                 ; removed_lines
                 ; hunks
                 }))
      in
      diff_to_blocks (item :: acc) rest
  in
  let rec diff_removed_blocks acc = function
    | [] -> Ok (List.rev acc)
    | from_sb :: rest ->
      (match find_in to_row.row_blocks from_sb.sb_id with
       | Some _ -> diff_removed_blocks acc rest
       | None ->
         let from_destination =
           destination_of_block ~system_blocks:from_sys from_sb.sb_id
         in
         let* from_sha256, from_text = fetch_artifact blob_store from_sb.sb_artifact in
         let hunks, removed_lines = all_removed_hunks from_text in
         let item =
           Block_removed
             { id = from_sb.sb_id
             ; from_bytes = from_sb.sb_artifact.art_bytes
             ; from_sha256
             ; from_destination
             ; removed_lines
             ; hunks
             }
         in
         diff_removed_blocks (item :: acc) rest)
  in
  let* to_diffs = diff_to_blocks [] to_row.row_blocks in
  let* removed_diffs = diff_removed_blocks [] from_row.row_blocks in
  let* pd_system_prompt =
    diff_carrier blob_store from_row.row_system_prompt to_row.row_system_prompt
  in
  let* pd_assembled =
    diff_carrier blob_store from_row.row_assembled to_row.row_assembled
  in
  let sum_bytes blocks =
    List.fold_left (fun acc sb -> acc + sb.sb_artifact.art_bytes) 0 blocks
  in
  let pd_from_total_bytes = sum_bytes from_row.row_blocks in
  let pd_to_total_bytes = sum_bytes to_row.row_blocks in
  Ok
    { pd_keeper = keeper
    ; pd_from_turn_ref = from_row.row_turn_ref
    ; pd_to_turn_ref = to_row.row_turn_ref
    ; pd_from_captured_at = from_row.row_captured_at
    ; pd_to_captured_at = to_row.row_captured_at
    ; pd_from_total_bytes
    ; pd_to_total_bytes
    ; pd_delta_bytes = pd_to_total_bytes - pd_from_total_bytes
    ; pd_blocks = to_diffs @ removed_diffs
    ; pd_system_prompt
    ; pd_assembled
    }
;;

(* --- Public JSON Projections --- *)

let capture_response_to_json ~keeper capture =
  let turn_ref =
    Ids.Turn_ref.make ~trace_id:capture.trace_id ~absolute_turn:capture.absolute_turn
  in
  let system_blocks = system_prompt_block_ids capture.system_prompt_partition in
  let rich_block_to_json (block : block) =
    let payload = Tool_blob_store.prepare_payload ~bytes:block.text in
    let destination = destination_of_block ~system_blocks block.id in
    `Assoc
      [ "id", `String (Prompt_block_id.to_string block.id)
      ; "bytes", `Int (String.length block.text)
      ; "sha256", `String (Tool_blob_store.prepared_sha256 payload)
      ; "destination", `String (block_destination_to_string destination)
      ; "text", `String block.text
      ]
  in
  `Assoc
    [ "schema", `String capture_schema
    ; "keeper", `String keeper
    ; "turn_ref", Ids.Turn_ref.to_yojson turn_ref
    ; "trace_id", `String capture.trace_id
    ; "absolute_turn", `Int capture.absolute_turn
    ; "captured_at", `Float capture.captured_at
    ; "blocks", `List (List.map rich_block_to_json capture.blocks)
    ; ( "assembled"
      , match capture.assembled with
        | None -> `Null
        | Some text -> `String text )
    ; ( "assembled_bytes"
      , `Int (match capture.assembled with None -> 0 | Some text -> String.length text) )
    ; ( "system_prompt"
      , match capture.system_prompt with
        | None -> `Null
        | Some text -> `String text )
    ; ( "system_prompt_partition"
      , Option.value ~default:`Null capture.system_prompt_partition )
    ]
;;

let index_block_to_json ib =
  `Assoc
    [ "id", `String (Prompt_block_id.to_string ib.ib_id)
    ; "bytes", `Int ib.ib_bytes
    ; "sha256", `String ib.ib_sha256
    ; "destination", `String (block_destination_to_string ib.ib_destination)
    ]
;;

let index_entry_to_json entry =
  `Assoc
    [ "turn_ref", Ids.Turn_ref.to_yojson entry.ie_turn_ref
    ; "trace_id", `String entry.ie_trace_id
    ; "absolute_turn", `Int entry.ie_absolute_turn
    ; "captured_at", `Float entry.ie_captured_at
    ; "block_count", `Int (List.length entry.ie_blocks)
    ; "total_block_bytes", `Int entry.ie_total_block_bytes
    ; "assembled_bytes", `Int entry.ie_assembled_bytes
    ; "has_assembled", `Bool entry.ie_has_assembled
    ; "system_prompt_bytes", `Int entry.ie_system_prompt_bytes
    ; "has_system_prompt", `Bool entry.ie_has_system_prompt
    ; "blocks", `List (List.map index_block_to_json entry.ie_blocks)
    ; "ordinary_memory_ids", ordinary_memory_ids_to_json entry.ie_ordinary_memory_ids
    ]
;;

let index_page_to_json page =
  `Assoc
    [ "schema", `String index_schema
    ; "keeper", `String page.ip_keeper
    ; "count", `Int (List.length page.ip_entries)
    ; "skipped_rows", `Int page.ip_skipped_rows
    ; "entries", `List (List.map index_entry_to_json page.ip_entries)
    ]
;;

let diff_line_to_json = function
  | Diff_context { old_line; new_line; text } ->
    `Assoc
      [ "kind", `String "context"
      ; "old_line", `Int old_line
      ; "new_line", `Int new_line
      ; "text", `String text
      ]
  | Diff_removed { old_line; text } ->
    `Assoc
      [ "kind", `String "removed"
      ; "old_line", `Int old_line
      ; "text", `String text
      ]
  | Diff_added { new_line; text } ->
    `Assoc
      [ "kind", `String "added"
      ; "new_line", `Int new_line
      ; "text", `String text
      ]
;;

let diff_hunk_to_json hunk =
  `Assoc
    [ "old_start", `Int hunk.dh_old_start
    ; "old_count", `Int hunk.dh_old_count
    ; "new_start", `Int hunk.dh_new_start
    ; "new_count", `Int hunk.dh_new_count
    ; "lines", `List (List.map diff_line_to_json hunk.dh_lines)
    ]
;;

let block_diff_to_json = function
  | Block_added { id; to_bytes; to_sha256; to_destination; added_lines; hunks } ->
    `Assoc
      [ "status", `String "added"
      ; "id", `String (Prompt_block_id.to_string id)
      ; "to_bytes", `Int to_bytes
      ; "to_sha256", `String to_sha256
      ; "to_destination", `String (block_destination_to_string to_destination)
      ; "added_lines", `Int added_lines
      ; "hunks", `List (List.map diff_hunk_to_json hunks)
      ]
  | Block_removed { id; from_bytes; from_sha256; from_destination; removed_lines; hunks }
    ->
    `Assoc
      [ "status", `String "removed"
      ; "id", `String (Prompt_block_id.to_string id)
      ; "from_bytes", `Int from_bytes
      ; "from_sha256", `String from_sha256
      ; "from_destination", `String (block_destination_to_string from_destination)
      ; "removed_lines", `Int removed_lines
      ; "hunks", `List (List.map diff_hunk_to_json hunks)
      ]
  | Block_changed
      { id
      ; from_bytes
      ; to_bytes
      ; delta_bytes
      ; from_sha256
      ; to_sha256
      ; from_destination
      ; to_destination
      ; added_lines
      ; removed_lines
      ; hunks
      } ->
    `Assoc
      [ "status", `String "changed"
      ; "id", `String (Prompt_block_id.to_string id)
      ; "from_bytes", `Int from_bytes
      ; "to_bytes", `Int to_bytes
      ; "delta_bytes", `Int delta_bytes
      ; "from_sha256", `String from_sha256
      ; "to_sha256", `String to_sha256
      ; "from_destination", `String (block_destination_to_string from_destination)
      ; "to_destination", `String (block_destination_to_string to_destination)
      ; "added_lines", `Int added_lines
      ; "removed_lines", `Int removed_lines
      ; "hunks", `List (List.map diff_hunk_to_json hunks)
      ]
  | Block_unchanged { id; bytes; sha256; destination } ->
    `Assoc
      [ "status", `String "unchanged"
      ; "id", `String (Prompt_block_id.to_string id)
      ; "bytes", `Int bytes
      ; "sha256", `String sha256
      ; "destination", `String (block_destination_to_string destination)
      ]
;;

let carrier_diff_to_json = function
  | Carrier_both_absent -> `Assoc [ "status", `String "both_absent" ]
  | Carrier_same { bytes; sha256 } ->
    `Assoc
      [ "status", `String "same"
      ; "bytes", `Int bytes
      ; "sha256", `String sha256
      ]
  | Carrier_added { to_bytes; to_sha256; added_lines; hunks } ->
    `Assoc
      [ "status", `String "added"
      ; "to_bytes", `Int to_bytes
      ; "to_sha256", `String to_sha256
      ; "added_lines", `Int added_lines
      ; "hunks", `List (List.map diff_hunk_to_json hunks)
      ]
  | Carrier_removed { from_bytes; from_sha256; removed_lines; hunks } ->
    `Assoc
      [ "status", `String "removed"
      ; "from_bytes", `Int from_bytes
      ; "from_sha256", `String from_sha256
      ; "removed_lines", `Int removed_lines
      ; "hunks", `List (List.map diff_hunk_to_json hunks)
      ]
  | Carrier_changed
      { from_bytes
      ; to_bytes
      ; delta_bytes
      ; from_sha256
      ; to_sha256
      ; added_lines
      ; removed_lines
      ; hunks
      } ->
    `Assoc
      [ "status", `String "changed"
      ; "from_bytes", `Int from_bytes
      ; "to_bytes", `Int to_bytes
      ; "delta_bytes", `Int delta_bytes
      ; "from_sha256", `String from_sha256
      ; "to_sha256", `String to_sha256
      ; "added_lines", `Int added_lines
      ; "removed_lines", `Int removed_lines
      ; "hunks", `List (List.map diff_hunk_to_json hunks)
      ]
;;

let prompt_diff_to_json diff =
  let blocks_added, blocks_removed, blocks_changed, blocks_unchanged =
    List.fold_left
      (fun (a, r, c, u) -> function
         | Block_added _ -> a + 1, r, c, u
         | Block_removed _ -> a, r + 1, c, u
         | Block_changed _ -> a, r, c + 1, u
         | Block_unchanged _ -> a, r, c, u + 1)
      (0, 0, 0, 0)
      diff.pd_blocks
  in
  `Assoc
    [ "schema", `String diff_schema
    ; "keeper", `String diff.pd_keeper
    ; "from_turn_ref", Ids.Turn_ref.to_yojson diff.pd_from_turn_ref
    ; "to_turn_ref", Ids.Turn_ref.to_yojson diff.pd_to_turn_ref
    ; "from_captured_at", `Float diff.pd_from_captured_at
    ; "to_captured_at", `Float diff.pd_to_captured_at
    ; ( "summary"
      , `Assoc
          [ "from_total_bytes", `Int diff.pd_from_total_bytes
          ; "to_total_bytes", `Int diff.pd_to_total_bytes
          ; "delta_bytes", `Int diff.pd_delta_bytes
          ; "blocks_added", `Int blocks_added
          ; "blocks_removed", `Int blocks_removed
          ; "blocks_changed", `Int blocks_changed
          ; "blocks_unchanged", `Int blocks_unchanged
          ] )
    ; "blocks", `List (List.map block_diff_to_json diff.pd_blocks)
    ; "system_prompt", carrier_diff_to_json diff.pd_system_prompt
    ; "assembled", carrier_diff_to_json diff.pd_assembled
    ]
;;

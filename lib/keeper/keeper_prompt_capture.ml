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

let block_destination_to_string = function
  | System_prompt -> "system_prompt"
  | Extra_context -> "extra_context"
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

let row_to_json row =
  `Assoc
    [ "schema", `String row_schema
    ; "keeper", `String row.row_keeper
    ; "trace_id", `String row.row_trace_id
    ; "absolute_turn", `Int row.row_absolute_turn
    ; "turn_ref", Ids.Turn_ref.to_yojson row.row_turn_ref
    ; "captured_at", `Float row.row_captured_at
    ; "blocks", `List (List.map stored_block_to_json row.row_blocks)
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
           fields ->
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
let write ~config ~keeper ~trace_id ~absolute_turn ~blocks ~assembled ~system_prompt =
  if not (Keeper_config.validate_name keeper)
  then
    Log.Keeper.warn
      ~keeper_name:keeper
      "prompt capture write skipped: invalid keeper name=%s"
      keeper
  else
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

(* --- Public JSON Projections --- *)

let block_to_json (block : block) =
  `Assoc
    [ "id", `String (Prompt_block_id.to_string block.id)
    ; "bytes", `Int (String.length block.text)
    ; "text", `String block.text
    ]
;;

let to_json capture =
  `Assoc
    [ "captured_at", `Float capture.captured_at
    ; "trace_id", `String capture.trace_id
    ; "absolute_turn", `Int capture.absolute_turn
    ; "blocks", `List (List.map block_to_json capture.blocks)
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

(** See [keeper_prompt_capture.mli]. *)

open Result.Syntax
open Keeper_capture_row

type block_destination =
  | System_prompt
  | Extra_context
  | Unverified
[@@deriving enumerate]

type block =
  { id : Prompt_block_id.t
  ; text : string
  ; destination : block_destination
  }

type capture =
  { capture_id : string
  ; captured_at : float
  ; trace_id : string
  ; absolute_turn : int
  ; blocks : block list
  ; assembled : string option
  ; system_prompt : string option
  ; system_prompt_partition : Yojson.Safe.t option
  }

let block_destination_to_string = function
  | System_prompt -> "system_prompt"
  | Extra_context -> "extra_context"
  | Unverified -> "unverified"
;;

(* An unavailable placement cannot establish a move between carriers. *)
let changed_destination a b =
  match a, b with
  | System_prompt, Extra_context | Extra_context, System_prompt -> true
  | System_prompt, System_prompt | Extra_context, Extra_context
  | Unverified, _ | (System_prompt | Extra_context), Unverified -> false
;;

type index_block =
  { ib_id : Prompt_block_id.t
  ; ib_bytes : int
  ; ib_sha256 : Agent_core_sha256.t
  ; ib_destination : block_destination
  }

type index_entry =
  { ie_trace_id : string
  ; ie_absolute_turn : int
  ; ie_turn_ref : Ids.Turn_ref.t
  ; ie_captured_at : float
  ; ie_capture_id : string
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

type block_diff =
  | Block_added of
      { id : Prompt_block_id.t
      ; to_bytes : int
      ; to_sha256 : Agent_core_sha256.t
      ; to_destination : block_destination
      ; added_lines : int
      ; hunks : Line_diff.hunk list
      }
  | Block_removed of
      { id : Prompt_block_id.t
      ; from_bytes : int
      ; from_sha256 : Agent_core_sha256.t
      ; from_destination : block_destination
      ; removed_lines : int
      ; hunks : Line_diff.hunk list
      }
  | Block_changed of
      { id : Prompt_block_id.t
      ; from_bytes : int
      ; to_bytes : int
      ; delta_bytes : int
      ; from_sha256 : Agent_core_sha256.t
      ; to_sha256 : Agent_core_sha256.t
      ; from_destination : block_destination
      ; to_destination : block_destination
      ; added_lines : int
      ; removed_lines : int
      ; hunks : Line_diff.hunk list
      }
  | Block_unchanged of
      { id : Prompt_block_id.t
      ; bytes : int
      ; sha256 : Agent_core_sha256.t
      ; destination : block_destination
      }

type carrier_diff =
  | Carrier_both_absent
  | Carrier_same of
      { bytes : int
      ; sha256 : Agent_core_sha256.t
      }
  | Carrier_added of
      { to_bytes : int
      ; to_sha256 : Agent_core_sha256.t
      ; added_lines : int
      ; hunks : Line_diff.hunk list
      }
  | Carrier_removed of
      { from_bytes : int
      ; from_sha256 : Agent_core_sha256.t
      ; removed_lines : int
      ; hunks : Line_diff.hunk list
      }
  | Carrier_changed of
      { from_bytes : int
      ; to_bytes : int
      ; delta_bytes : int
      ; common_prefix_bytes : int
      ; from_sha256 : Agent_core_sha256.t
      ; to_sha256 : Agent_core_sha256.t
      ; added_lines : int
      ; removed_lines : int
      ; hunks : Line_diff.hunk list
      }

type prompt_diff =
  { pd_keeper : string
  ; pd_from_turn_ref : Ids.Turn_ref.t
  ; pd_to_turn_ref : Ids.Turn_ref.t
  ; pd_from_captured_at : float
  ; pd_to_captured_at : float
  ; pd_from_capture_id : string
  ; pd_to_capture_id : string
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
  | Artifact_unreadable of Keeper_capture_row.artifact_error

let read_error_to_string = function
  | Unknown_keeper keeper -> Printf.sprintf "invalid keeper name: %s" keeper
  | Not_captured -> "this keeper has not assembled a turn since prompt capture existed"
  | Turn_not_captured turn_ref ->
    Printf.sprintf "no prompt capture for %s" (Ids.Turn_ref.to_string turn_ref)
  | Store_read_failed error -> Dated_jsonl.read_error_to_string error
  | Malformed detail -> Printf.sprintf "capture could not be decoded: %s" detail
  | Artifact_unreadable error -> artifact_error_to_string ~store:"prompt capture" error
;;

let row_schema = "masc.prompt-capture-row.v1"
let index_schema = "masc.prompt-capture-index.v1"
let capture_schema = "masc.prompt-capture.v1"
let diff_schema = "masc.prompt-diff.v1"
let text_mime = "text/plain;charset=utf-8"

(* Internal persisted row representation: every text body lives in
   [Tool_blob_store] behind a canonical [Tool_output] marker, matching
   [Keeper_provider_input_snapshot]. *)
type stored_block =
  { sb_id : Prompt_block_id.t
  ; sb_artifact : artifact
  ; sb_destination : block_destination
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

module String_set = Set.Make (String)

(* --- System Prompt Partition Helpers --- *)

let valid_system_prompt_partition = function
  | `Assoc binding
    when String_assoc.unique "carrier" binding = Some (`String "system_prompt") ->
    (match String_assoc.unique "partition" binding with
     | Some (`Assoc fields) ->
       String_assoc.unique "schema" fields
       = Some (`String "masc.logical-context-partition.v2")
       &&
       (match String_assoc.unique "spans" fields with
        | Some (`List _) -> true
        | Some (`Assoc _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null)
        | None -> false)
     | Some (`List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null)
     | None -> false)
  | `Assoc _ | `List _ | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Null ->
    false
;;

(* --- Strict JSON Codecs for Persisted Rows --- *)

let stored_block_to_json sb =
  let fields =
    [ "id", `String (Prompt_block_id.to_string sb.sb_id)
    ; "artifact", artifact_to_json sb.sb_artifact
    ]
  in
  match sb.sb_destination with
  | Unverified -> `Assoc fields
  | System_prompt | Extra_context ->
    `Assoc (fields @ [ "destination", `String (block_destination_to_string sb.sb_destination) ])
;;

let stored_block_of_json json =
  let* fields =
    Json_decode_fields.object_fields ~context:"block" ~required:[ "id"; "artifact" ]
      ~optional:[ "destination" ] json
  in
  let* raw_id = nonempty_string "block.id" (List.assoc "id" fields) in
  let* sb_id = Prompt_block_id.of_string raw_id in
  let* sb_artifact = artifact_of_json (List.assoc "artifact" fields) in
  let* sb_destination =
    match List.assoc_opt "destination" fields with
    | None -> Ok Unverified
    | Some (`String "system_prompt") -> Ok System_prompt
    | Some (`String "extra_context") -> Ok Extra_context
    | Some _ -> Error "invalid block destination"
  in
  Ok { sb_id; sb_artifact; sb_destination }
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

(* Include the carrier and block artifact references in the capture identity. *)
let capture_digest json = Yojson.Safe.to_string json |> Agent_core_sha256.digest_string
let capture_id row = row_to_json row |> capture_digest |> Agent_core_sha256.to_hex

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

let row_of_json json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"capture row"
      ~required:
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
      ~optional:[ "ordinary_memory_ids" ]
      json
  in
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
  let* () =
    let rec check_layout extra = function
      | [] -> Ok ()
      | block :: rest ->
        match block.sb_destination with
        | System_prompt when not extra && Option.is_some row_system_prompt ->
          check_layout false rest
        | Extra_context when Option.is_some row_assembled -> check_layout true rest
        | System_prompt | Extra_context | Unverified -> Error "inconsistent prompt block layout"
    in
    if List.for_all (fun b -> b.sb_destination = Unverified) row_blocks
    then Ok ()
    else check_layout false row_blocks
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
  artifact_reference artifact |> Result.map_error (fun error -> Artifact_unreadable error)
;;

let fetch_artifact blob_store artifact =
  fetch_artifact blob_store artifact
  |> Result.map_error (fun error -> Artifact_unreadable error)
;;

let artifacts_of_row row =
  List.map (fun sb -> sb.sb_artifact) row.row_blocks
  @ Option.to_list row.row_assembled
  @ Option.to_list row.row_system_prompt
;;

(* Every Keeper turn asks this before its request goes out. Finding the row
   lists the store's month and day directories first, so a worker does the
   whole search, not the decoding alone. *)
let latest_reusable_artifacts store =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match Dated_jsonl.find_latest_entry_result store Option.some with
    | Error error -> Error (Store_read_failed error)
    | Ok None -> Ok (reusable [])
    | Ok (Some entry) ->
      let+ latest = row_of_recent_entry entry in
      reusable (artifacts_of_row latest))
;;

(* --- Write --- *)

(* The turn this describes is already proceeding. Losing its capture is an
   observation gap, not a reason to fail dispatch. Cancellation is never
   absorbed. *)
let write_observing ~on_committed ~config ~keeper ~trace_id ~absolute_turn ~ordinary_memory_ids ~assembly =
  let assembly = Keeper_context_assembly.without_connector_personal_memory assembly in
  let blocks =
    let placed destination (id, text) = { id; text; destination } in
    List.map (placed System_prompt) (Keeper_context_assembly.issued_system_blocks assembly)
    @ List.map (placed Extra_context) assembly.blocks
  in
  let system_prompt = assembly.system_prompt and assembled = assembly.extra_system_context in
  let rec distinct seen = function
    | [] -> true
    | block :: rest ->
      let name = Prompt_block_id.to_string block.id in
      not (String_set.mem name seen) && distinct (String_set.add name seen) rest
  in
  if not (Keeper_config.validate_name keeper)
  then
    Log.Keeper.warn
      ~keeper_name:keeper
      "prompt capture write skipped: invalid keeper name=%s"
      keeper
  else if not (distinct String_set.empty blocks)
  then Log.Keeper.warn ~keeper_name:keeper "prompt capture write skipped: repeated block id"
  else match validate_ordinary_memory_ids ordinary_memory_ids
      ~has_recall:(List.exists (fun { id; text; _ } -> Prompt_block_id.equal id Memory_os_recall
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
            (fun { id; text; destination } ->
               id, destination, Tool_blob_store.prepare_payload ~bytes:(redact text))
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
      match latest_reusable_artifacts store with
      | Ok reusable -> reusable
      | Error error ->
        Log.Keeper.warn
          ~keeper_name:keeper
          "prompt capture artifact reuse unavailable: %s"
          (read_error_to_string error);
        reusable []
    in
    let reusable, row_blocks =
      List.fold_left_map
        (fun reusable (id, destination, payload) ->
           let art, reusable = store_artifact blob_store ~reusable ~mime:text_mime payload in
           reusable, { sb_id = id; sb_artifact = art; sb_destination = destination })
        reusable
        block_payloads
    in
    let row_assembled, reusable =
      match assembled_payload with
      | None -> None, reusable
      | Some payload ->
        let art, reusable = store_artifact blob_store ~reusable ~mime:text_mime payload in
        Some art, reusable
    in
    let row_system_prompt, _ =
      match system_payload with
      | None -> None, reusable
      | Some payload ->
        let art, reusable = store_artifact blob_store ~reusable ~mime:text_mime payload in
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
    let prepared, digest =
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        let json = row_to_json row in
        Dated_jsonl.row json, capture_digest json)
    in
    Dated_jsonl.append_row ~on_committed:(fun () -> on_committed digest) store prepared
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

let write_with_receipt ~config ~keeper ~trace_id ~absolute_turn ~ordinary_memory_ids ~assembly =
  let committed = ref None in
  write_observing ~config ~keeper ~trace_id ~absolute_turn ~ordinary_memory_ids ~assembly
    ~on_committed:(fun digest -> committed := Some digest);
  !committed
;;

let write = write_observing ~on_committed:ignore

(* --- Read & Index --- *)

let index_entry_of_row row =
  let rec build_blocks acc total_bytes = function
    | [] -> Ok (List.rev acc, total_bytes)
    | sb :: rest ->
      let* reference = artifact_reference sb.sb_artifact in
      let ib =
        { ib_id = sb.sb_id
        ; ib_bytes = sb.sb_artifact.art_bytes
        ; ib_sha256 = reference.sha256
        ; ib_destination = sb.sb_destination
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
    ; ie_capture_id = capture_id row
    ; ie_blocks
    ; ie_ordinary_memory_ids = row.row_ordinary_memory_ids
    ; ie_total_block_bytes
    ; ie_assembled_bytes
    ; ie_has_assembled
    ; ie_system_prompt_bytes
    ; ie_has_system_prompt
    }
;;

(* The index and diff deliberately never fetch unchanged blocks. Only a
   detail read already has the full text of both carriers. For an unstamped
   capture, verify the exact ordered rendering (including separators) of
   both and the complete System receipt before assigning any block.
   In particular, equal text under a different source id is insufficient. *)
let verify_rendering ~system_prompt ~system_prompt_partition ~assembled blocks =
  match system_prompt, blocks with
  | Some system, { destination = Unverified; _ } :: _ ->
    let separator = Keeper_context_assembly.block_separator in
    let render blocks = String.concat separator (List.map (fun b -> b.text) blocks) in
    (* An empty base can be absent from the block list. Its zero-length
       span and the separator before the first observation must still be
       present in the reissued receipt. *)
    let base, base_text, rest =
      match blocks with
      | first :: rest when Prompt_block_id.equal first.id Keeper_instructions ->
        [first], first.text, rest
      | [] | _ :: _ -> [], "", blocks
    in
    let rec split remaining before after =
      match remaining, after with
      | 0, _ -> Some (List.rev before, after)
      | _, [] -> None
      | _, block :: rest ->
        let bytes = String.length block.text + String.length separator in
        if bytes > remaining then None
        else split (remaining - bytes) (block :: before) rest
    in
    (match split (String.length system - String.length base_text) [] rest with
     | Some (suffix, extra)
       when Option.exists
              (fun receipt ->
                 Keeper_context_assembly.verifies_system_blocks ~text:system ~receipt ~base_text
                   (List.map (fun b -> b.id, b.text) suffix))
              system_prompt_partition
            && Option.equal String.equal
                 (match extra with [] -> None | _ :: _ -> Some (render extra)) assembled ->
       let place destination block = { block with destination } in
       List.map (place System_prompt) (base @ suffix) @ List.map (place Extra_context) extra
     | Some _ | None -> blocks)
  | Some _, ({ destination = (System_prompt | Extra_context); _ } :: _ | [])
  | None, _ -> blocks
;;

let hydrate_row ~config row =
  let blob_store = Tool_blob_store.create ~base_path:config.Workspace.base_path in
  let rec fetch_blocks acc = function
    | [] -> Ok (List.rev acc)
    | sb :: rest ->
      let* _, text = fetch_artifact blob_store sb.sb_artifact in
      fetch_blocks ({ id = sb.sb_id; text; destination = sb.sb_destination } :: acc) rest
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
    { capture_id = capture_id row
    ; captured_at = row.row_captured_at
    ; trace_id = row.row_trace_id
    ; absolute_turn = row.row_absolute_turn
    ; blocks = verify_rendering ~system_prompt ~assembled
        ~system_prompt_partition:row.row_system_prompt_partition blocks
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

let index_for_turns ~config ~keeper turns =
  let module Entries = Map.Make (String) in
  if not (Keeper_config.validate_name keeper)
  then Error (Unknown_keeper keeper)
  else
    let remaining = ref (String_set.of_list (List.map Ids.Turn_ref.to_string turns)) in
    let entries = ref Entries.empty in
    let visit item =
      match row_of_recent_entry item with
      | Error reason -> Some (Error reason)
      | Ok row when not (String.equal row.row_keeper keeper) ->
        Some (Error (Malformed "capture row keeper does not match store"))
      | Ok row ->
        let key = Ids.Turn_ref.to_string row.row_turn_ref in
        if not (String_set.mem key !remaining) then None
        else
          (match index_entry_of_row row with
           | Error reason -> Some (Error reason)
           | Ok entry ->
             entries := Entries.add key entry !entries;
             remaining := String_set.remove key !remaining;
             if String_set.is_empty !remaining then Some (Ok ()) else None)
    in
    let* () =
      if String_set.is_empty !remaining then Ok ()
      else
        let store = Keeper_types_support.keeper_prompt_capture_store config keeper in
        match Dated_jsonl.find_latest_entry_result store visit with
        | Error error -> Error (Store_read_failed error)
        | Ok None -> Ok ()
        | Ok (Some result) -> result
    in
    let index = !entries in
    Ok (fun turn -> Entries.find_opt (Ids.Turn_ref.to_string turn) index)
;;

let list_recent ~config ~keeper ~limit =
  if not (Keeper_config.validate_name keeper)
  then Error (Unknown_keeper keeper)
  else (
    let limit = Int.max 1 limit in
    let store = Keeper_types_support.keeper_prompt_capture_store config keeper in
    (* A retry writes another preparation under the same turn reference.
       Count distinct captures as we walk, not lines before deduplication.
       The reverse reader stops as soon as the page is full. *)
    let seen = ref String_set.empty in
    let entries_rev = ref [] in
    let remaining = ref limit in
    let skipped = ref 0 in
    let visit entry =
      (match row_of_recent_entry entry with
       | Error _ -> incr skipped
       | Ok row when not (String.equal row.row_keeper keeper) -> incr skipped
       | Ok row ->
         let key = Ids.Turn_ref.to_string row.row_turn_ref in
         if not (String_set.mem key !seen) then (
           seen := String_set.add key !seen;
           match index_entry_of_row row with
           | Error _ -> incr skipped
           | Ok index_entry ->
             entries_rev := index_entry :: !entries_rev;
             decr remaining));
      if !remaining = 0 then Some () else None
    in
    match Dated_jsonl.find_latest_entry_result store visit with
    | Error error -> Error (Store_read_failed error)
    | Ok _ ->
      Ok
        { ip_keeper = keeper
        ; ip_entries = List.rev !entries_rev
        ; ip_skipped_rows = !skipped
        })
;;

(* --- Line Diff --- *)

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

let diff_texts ~before ~after =
  let before, after = split_lines_pair ~before ~after in
  Line_diff.hunks ~before ~after
;;

let all_added_hunks text =
  let lines = split_lines_single text in
  let count = Array.length lines in
  if count = 0
  then [], 0
  else
    ( [ { Line_diff.old_start = 0
        ; old_count = 0
        ; new_start = 1
        ; new_count = count
        ; lines =
            List.init count (fun idx ->
              Line_diff.Added { new_line = idx + 1; text = lines.(idx) })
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
    ( [ { Line_diff.old_start = 1
        ; old_count = count
        ; new_start = 0
        ; new_count = 0
        ; lines =
            List.init count (fun idx ->
              Line_diff.Removed { old_line = idx + 1; text = lines.(idx) })
        }
      ]
    , count )
;;

(* --- Diff Turns --- *)

(* Both texts are available here, before splitting into lines. Block
   digests alone miss shared bytes inside a changed block. *)
let common_prefix_bytes before after =
  let limit = Int.min (String.length before) (String.length after) in
  let rec scan i =
    if i < limit && Char.equal before.[i] after.[i] then scan (i + 1) else i
  in
  scan 0
;;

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
      Agent_core_sha256.equal from_ref.sha256 to_ref.sha256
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
           ; common_prefix_bytes = common_prefix_bytes from_text to_text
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
  let find_in blocks id =
    List.find_opt (fun sb -> Prompt_block_id.equal sb.sb_id id) blocks
  in
  let rec diff_to_blocks acc = function
    | [] -> Ok (List.rev acc)
    | to_sb :: rest ->
      let to_destination = to_sb.sb_destination in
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
          let from_destination = from_sb.sb_destination in
          let* from_ref_art = artifact_reference from_sb.sb_artifact in
          let* to_ref_art = artifact_reference to_sb.sb_artifact in
          let same_content =
            Agent_core_sha256.equal from_ref_art.sha256 to_ref_art.sha256
            && from_sb.sb_artifact.art_bytes = to_sb.sb_artifact.art_bytes
          in
          if same_content && not (changed_destination from_destination to_destination)
          then
            Ok
              (Block_unchanged
                 { id = to_sb.sb_id
                 ; bytes = to_sb.sb_artifact.art_bytes
                 ; sha256 = to_ref_art.sha256
                 ; destination = (if from_destination = Unverified then Unverified else to_destination)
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
         let from_destination = from_sb.sb_destination in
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
    ; pd_from_capture_id = capture_id from_row
    ; pd_to_capture_id = capture_id to_row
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
  let rich_block_to_json (block : block) =
    `Assoc
      [ "id", `String (Prompt_block_id.to_string block.id)
      ; "bytes", `Int (String.length block.text)
      ; "sha256", `String (Agent_core_sha256.hex block.text)
      ; "destination", `String (block_destination_to_string block.destination)
      ; "text", `String block.text
      ]
  in
  `Assoc
    [ "schema", `String capture_schema
    ; "keeper", `String keeper
    ; "turn_ref", Ids.Turn_ref.to_yojson turn_ref
    ; "trace_id", `String capture.trace_id
    ; "absolute_turn", `Int capture.absolute_turn
    ; "capture_id", `String capture.capture_id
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
    ; "sha256", `String (Agent_core_sha256.to_hex ib.ib_sha256)
    ; "destination", `String (block_destination_to_string ib.ib_destination)
    ]
;;

let index_entry_to_json ?cache_field entry =
  `Assoc
    ([ "turn_ref", Ids.Turn_ref.to_yojson entry.ie_turn_ref
    ; "trace_id", `String entry.ie_trace_id
    ; "absolute_turn", `Int entry.ie_absolute_turn
    ; "capture_id", `String entry.ie_capture_id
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
    @ match cache_field with
      | Some field -> [ field entry.ie_turn_ref ]
      | None -> [])
;;

let index_page_to_json ?cache_field page =
  `Assoc
    [ "schema", `String index_schema
    ; "keeper", `String page.ip_keeper
    ; "count", `Int (List.length page.ip_entries)
    ; "skipped_rows", `Int page.ip_skipped_rows
    ; "entries", `List (List.map (index_entry_to_json ?cache_field) page.ip_entries)
    ]
;;

let diff_line_to_json = function
  | Line_diff.Context { old_line; new_line; text } ->
    `Assoc
      [ "kind", `String "context"
      ; "old_line", `Int old_line
      ; "new_line", `Int new_line
      ; "text", `String text
      ]
  | Line_diff.Removed { old_line; text } ->
    `Assoc
      [ "kind", `String "removed"
      ; "old_line", `Int old_line
      ; "text", `String text
      ]
  | Line_diff.Added { new_line; text } ->
    `Assoc
      [ "kind", `String "added"
      ; "new_line", `Int new_line
      ; "text", `String text
      ]
;;

let diff_hunk_to_json (hunk : Line_diff.hunk) =
  `Assoc
    [ "old_start", `Int hunk.old_start
    ; "old_count", `Int hunk.old_count
    ; "new_start", `Int hunk.new_start
    ; "new_count", `Int hunk.new_count
    ; "lines", `List (List.map diff_line_to_json hunk.lines)
    ]
;;

let block_diff_to_json = function
  | Block_added { id; to_bytes; to_sha256; to_destination; added_lines; hunks } ->
    `Assoc
      [ "status", `String "added"
      ; "id", `String (Prompt_block_id.to_string id)
      ; "to_bytes", `Int to_bytes
      ; "to_sha256", `String (Agent_core_sha256.to_hex to_sha256)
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
      ; "from_sha256", `String (Agent_core_sha256.to_hex from_sha256)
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
      ; "from_sha256", `String (Agent_core_sha256.to_hex from_sha256)
      ; "to_sha256", `String (Agent_core_sha256.to_hex to_sha256)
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
      ; "sha256", `String (Agent_core_sha256.to_hex sha256)
      ; "destination", `String (block_destination_to_string destination)
      ]
;;

let carrier_diff_to_json = function
  | Carrier_both_absent -> `Assoc [ "status", `String "both_absent" ]
  | Carrier_same { bytes; sha256 } ->
    `Assoc
      [ "status", `String "same"
      ; "bytes", `Int bytes
      ; "sha256", `String (Agent_core_sha256.to_hex sha256)
      ]
  | Carrier_added { to_bytes; to_sha256; added_lines; hunks } ->
    `Assoc
      [ "status", `String "added"
      ; "to_bytes", `Int to_bytes
      ; "to_sha256", `String (Agent_core_sha256.to_hex to_sha256)
      ; "added_lines", `Int added_lines
      ; "hunks", `List (List.map diff_hunk_to_json hunks)
      ]
  | Carrier_removed { from_bytes; from_sha256; removed_lines; hunks } ->
    `Assoc
      [ "status", `String "removed"
      ; "from_bytes", `Int from_bytes
      ; "from_sha256", `String (Agent_core_sha256.to_hex from_sha256)
      ; "removed_lines", `Int removed_lines
      ; "hunks", `List (List.map diff_hunk_to_json hunks)
      ]
  | Carrier_changed
      { from_bytes
      ; to_bytes
      ; delta_bytes
      ; common_prefix_bytes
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
      ; "common_prefix_bytes", `Int common_prefix_bytes
      ; "from_sha256", `String (Agent_core_sha256.to_hex from_sha256)
      ; "to_sha256", `String (Agent_core_sha256.to_hex to_sha256)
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
    ; "from_capture_id", `String diff.pd_from_capture_id
    ; "to_capture_id", `String diff.pd_to_capture_id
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

open Result.Syntax
open Json_decode_fields
open Wire_common

let keeper_prompt_captures_path ~keeper ~limit =
  Prompt_captures_graphql_query.get_path ~keeper ~limit:(max 1 limit)

let keeper_prompt_capture_path ~keeper ~turn_ref =
  Printf.sprintf "/api/v1/keepers/%s/prompt-capture?turn_ref=%s"
    (percent_encode keeper) (percent_encode turn_ref)

let keeper_prompt_diff_path ~keeper ~from_ref ~to_ref =
  Printf.sprintf "/api/v1/keepers/%s/prompt-diff?from=%s&to=%s"
    (percent_encode keeper) (percent_encode from_ref) (percent_encode to_ref)


(* --- Multi-Turn Prompt & Context Captures --- *)

type prompt_block_destination =
  | Dest_system_prompt
  | Dest_extra_context
  | Dest_unverified

let equal_prompt_block_destination a b =
  match (a, b) with
  | Dest_system_prompt, Dest_system_prompt -> true
  | Dest_extra_context, Dest_extra_context | Dest_unverified, Dest_unverified -> true
  | Dest_unverified, (Dest_extra_context | Dest_system_prompt)
  | (Dest_extra_context | Dest_system_prompt), Dest_unverified
  | Dest_system_prompt, Dest_extra_context
  | Dest_extra_context, Dest_system_prompt ->
      false

let decode_prompt_block_destination ~field json =
  let* raw = required_nonblank_string json field in
  match raw with
  | "system_prompt" -> Ok Dest_system_prompt
  | "extra_context" -> Ok Dest_extra_context
  | "unverified" -> Ok Dest_unverified
  | other ->
      Error (Printf.sprintf "unknown %s: %S" field other)

let sha256_of_hex ~field raw =
  Agent_core_sha256.of_hex raw
  |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) ->
         Printf.sprintf "invalid %s: expected 64 lowercase hex chars, got %S"
           field raw)

let required_sha256_field json field =
  let* raw = required_nonblank_string json field in
  sha256_of_hex ~field raw

(* The id covers both carriers and the block references. It cannot be
   reconstructed by hashing the displayed block text. Older detail replies
   omit it. Do not turn a malformed or repeated id into a legacy reply. *)
let capture_id_of_string ~field value =
  match Agent_core_sha256.of_hex value with
  | Ok id -> Ok (Some id)
  | Error _ -> Error ("invalid prompt capture id in " ^ field)

let capture_id_field json field =
  let fields = match json with `Assoc fields -> fields | _ -> [] in
  match List.filter (fun (key, _) -> String.equal key field) fields with
  | [] -> Ok None
  | [_, `String value] -> capture_id_of_string ~field value
  | _ -> Error ("expected a single prompt capture id in " ^ field)

let required_positive_int_field json field =
  let* n = required_int_field json field in
  if n >= 1 then Ok n
  else Error (Printf.sprintf "field %s must be >= 1, got %d" field n)

let require_schema json expected =
  let* actual = required_nonblank_string json "schema" in
  if String.equal actual expected then Ok ()
  else
    Error
      (Printf.sprintf "unexpected schema: expected %S, got %S" expected actual)

let parse_turn_ref_string ~field raw =
  match Ids.Turn_ref.of_string raw with
  | Some tr -> Ok tr
  | None -> Error (Printf.sprintf "invalid %s: %S" field raw)

let require_turn_ref_matches ~field ~raw_turn_ref ~trace_id ~absolute_turn =
  let* parsed = parse_turn_ref_string ~field raw_turn_ref in
  let expected = Ids.Turn_ref.make ~trace_id ~absolute_turn in
  if Ids.Turn_ref.equal parsed expected then Ok ()
  else
    Error
      (Printf.sprintf "%s %S does not match %s" field raw_turn_ref
         (Ids.Turn_ref.to_string expected))

type prompt_index_block = {
  pib_id : Prompt_block_id.t;
  pib_bytes : int;
  pib_sha256 : Agent_core_sha256.t;
  pib_destination : prompt_block_destination;
}

type prompt_index_entry = {
  pie_turn_ref : string;
  pie_trace_id : string;
  pie_absolute_turn : int;
  pie_captured_at_unix : float;
  pie_capture_id : Agent_core_sha256.t option;
  pie_total_block_bytes : int;
  pie_assembled_bytes : int;
  pie_has_assembled : bool;
  pie_system_prompt_bytes : int;
  pie_has_system_prompt : bool;
  pie_ordinary_memory_ids : string list option;
  pie_blocks : prompt_index_block list;
}

type prompt_capture_index = {
  pci_keeper : string;
  pci_skipped_rows : int;
  pci_entries : prompt_index_entry list;
}

let prompt_capture_nonblank field value =
  match String.trim value with
  | "" ->
      Error (Printf.sprintf "keeperPromptCaptures %s must not be blank" field)
  | trimmed -> Ok trimmed

let decode_prompt_index_block (row : Prompt_captures_graphql_t.block) =
  let* raw_id = prompt_capture_nonblank "blocks[].id" row.id in
  let* pib_id = Prompt_block_id.of_string raw_id in
  let* pib_bytes = nonnegative ~what:"keeperPromptCaptures blocks[].bytes" row.bytes in
  let* raw_sha256 = prompt_capture_nonblank "blocks[].sha256" row.sha256 in
  let* pib_sha256 = sha256_of_hex ~field:"sha256" raw_sha256 in
  let pib_destination =
    match row.destination with
    | Prompt_captures_graphql_t.Block_dest_system_prompt -> Dest_system_prompt
    | Prompt_captures_graphql_t.Block_dest_extra_context -> Dest_extra_context
    | Prompt_captures_graphql_t.Block_dest_unverified -> Dest_unverified
  in
  Ok { pib_id; pib_bytes; pib_sha256; pib_destination }

let unique_block_ids id blocks =
  let names = List.map (fun b -> Prompt_block_id.to_string (id b)) blocks in
  if List.length (List.sort_uniq String.compare names) = List.length names
  then Ok ()
  else Error "repeated block id in prompt capture"

let decode_prompt_index_entry (row : Prompt_captures_graphql_t.entry) =
  let* pie_turn_ref = prompt_capture_nonblank "entries[].turnRef" row.turn_ref in
  let* pie_trace_id = prompt_capture_nonblank "entries[].traceId" row.trace_id in
  let* pie_absolute_turn =
    nonnegative ~what:"keeperPromptCaptures entries[].absoluteTurn" row.absolute_turn
  in
  let* () =
    require_turn_ref_matches ~field:"turn_ref" ~raw_turn_ref:pie_turn_ref
      ~trace_id:pie_trace_id ~absolute_turn:pie_absolute_turn
  in
  let* pie_captured_at_unix =
    if Float.is_finite row.captured_at then Ok row.captured_at
    else Error "keeperPromptCaptures entries[].capturedAt must be finite"
  in
  let* pie_capture_id =
    match row.capture_id with
    | None -> Ok None
    | Some value -> capture_id_of_string ~field:"entries[].captureId" value
  in
  let* pie_total_block_bytes =
    nonnegative ~what:"keeperPromptCaptures entries[].totalBlockBytes" row.total_block_bytes
  in
  let* pie_assembled_bytes =
    nonnegative ~what:"keeperPromptCaptures entries[].assembledBytes" row.assembled_bytes
  in
  let* pie_system_prompt_bytes =
    nonnegative ~what:"keeperPromptCaptures entries[].systemPromptBytes"
      row.system_prompt_bytes
  in
  let* pie_blocks = decode_list "blocks" decode_prompt_index_block row.blocks in
  let* () = unique_block_ids (fun b -> b.pib_id) pie_blocks in
  let rec accounts_for remaining = function
    | [] -> Int.equal remaining 0
    | b :: rest -> b.pib_bytes <= remaining && accounts_for (remaining - b.pib_bytes) rest
  in
  let* () =
    if not (accounts_for pie_total_block_bytes pie_blocks)
    then Error "keeperPromptCaptures: totalBlockBytes disagrees with the blocks"
    else if (not row.has_assembled && pie_assembled_bytes <> 0)
         || (not row.has_system_prompt && pie_system_prompt_bytes <> 0)
    then Error "keeperPromptCaptures: absent prompt text cannot have bytes"
    else Ok ()
  in
  Ok
    {
      pie_turn_ref;
      pie_trace_id;
      pie_absolute_turn;
      pie_captured_at_unix;
      pie_capture_id;
      pie_total_block_bytes;
      pie_assembled_bytes;
      pie_has_assembled = row.has_assembled;
      pie_system_prompt_bytes;
      pie_has_system_prompt = row.has_system_prompt;
      pie_ordinary_memory_ids = row.ordinary_memory_ids;
      pie_blocks;
    }

let decode_prompt_capture_index json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Prompt_captures_graphql_t.query_root) =
    try
      Ok
        (Prompt_captures_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeperPromptCaptures GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeperPromptCaptures GraphQL JSON error: " ^ msg)
  in
  let index = root.Prompt_captures_graphql_t.keeper_prompt_captures in
  let* pci_keeper = prompt_capture_nonblank "keeper" index.keeper in
  let* pci_skipped_rows =
    nonnegative ~what:"keeperPromptCaptures skippedRows" index.skipped_rows
  in
  let* pci_entries =
    decode_list "entries" decode_prompt_index_entry index.entries
  in
  let turns = List.map (fun entry -> entry.pie_turn_ref) pci_entries in
  if List.compare_lengths (List.sort_uniq String.compare turns) turns <> 0
  then Error "keeperPromptCaptures: multiple index entries for the same turn"
  else Ok { pci_keeper; pci_skipped_rows; pci_entries }

type prompt_captured_block = {
  pcb_id : Prompt_block_id.t;
  pcb_bytes : int;
  pcb_sha256 : Agent_core_sha256.t;
  pcb_destination : prompt_block_destination;
  pcb_text : string;
}

type prompt_capture = {
  pc_keeper : string;
  pc_turn_ref : string;
  pc_trace_id : string;
  pc_absolute_turn : int;
  pc_captured_at_unix : float;
  pc_capture_id : Agent_core_sha256.t option;
  pc_blocks : prompt_captured_block list;
  pc_assembled : string option;
  pc_assembled_bytes : int;
  pc_system_prompt : string option;
  pc_system_prompt_partition : Yojson.Safe.t option;
}

let decode_prompt_captured_block json =
  let* raw_id = required_nonblank_string json "id" in
  let* pcb_id = Prompt_block_id.of_string raw_id in
  let* pcb_text = required_string_field json "text" in
  let* pcb_bytes = required_nonnegative_int_field json "bytes" in
  let* pcb_sha256 = required_sha256_field json "sha256" in
  let* pcb_destination =
    decode_prompt_block_destination ~field:"destination" json
  in
  if not (Int.equal pcb_bytes (String.length pcb_text)) then
    Error
      (Printf.sprintf "prompt-capture block %s: bytes %d != text length %d"
         raw_id pcb_bytes (String.length pcb_text))
  else
    let computed = Agent_core_sha256.digest_string pcb_text in
    if not (Agent_core_sha256.equal pcb_sha256 computed) then
      Error
        (Printf.sprintf "prompt-capture block %s: sha256 mismatch" raw_id)
    else Ok { pcb_id; pcb_bytes; pcb_sha256; pcb_destination; pcb_text }

let decode_nullable_partition json =
  let* raw = required_member json "system_prompt_partition" in
  match raw with
  | `Null -> Ok None
  | `Assoc _ -> Ok (Some raw)
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      field_type_error "system_prompt_partition" "object or null" raw

let decode_prompt_capture json =
  let* _, body = unwrap_v2_or_raw json in
  let* () = require_schema body "masc.prompt-capture.v1" in
  let* pc_keeper = required_nonblank_string body "keeper" in
  let* pc_turn_ref = required_nonblank_string body "turn_ref" in
  let* pc_trace_id = required_nonblank_string body "trace_id" in
  let* pc_absolute_turn = required_nonnegative_int_field body "absolute_turn" in
  let* () =
    require_turn_ref_matches ~field:"turn_ref" ~raw_turn_ref:pc_turn_ref
      ~trace_id:pc_trace_id ~absolute_turn:pc_absolute_turn
  in
  let* pc_captured_at_unix = required_finite_float body "captured_at" in
  let* pc_capture_id = capture_id_field body "capture_id" in
  let* raw_blocks = required_list_field body "blocks" in
  let* pc_blocks =
    decode_list "blocks" decode_prompt_captured_block raw_blocks
  in
  let* () = unique_block_ids (fun b -> b.pcb_id) pc_blocks in
  let* pc_assembled = required_nullable_string_field body "assembled" in
  let* pc_assembled_bytes =
    required_nonnegative_int_field body "assembled_bytes"
  in
  let expected_assembled_bytes =
    match pc_assembled with None -> 0 | Some s -> String.length s
  in
  if not (Int.equal pc_assembled_bytes expected_assembled_bytes) then
    Error
      (Printf.sprintf "prompt-capture assembled_bytes %d != %d"
         pc_assembled_bytes expected_assembled_bytes)
  else
    let* pc_system_prompt =
      required_nullable_string_field body "system_prompt"
    in
    let* pc_system_prompt_partition = decode_nullable_partition body in
    match (pc_system_prompt, pc_system_prompt_partition) with
    | None, Some _ ->
        Error
          "prompt-capture: system_prompt_partition present without system_prompt"
    | Some _, None ->
        Error
          "prompt-capture: system_prompt present without system_prompt_partition"
    | None, None | Some _, Some _ ->
        Ok
          {
            pc_keeper;
            pc_turn_ref;
            pc_trace_id;
            pc_absolute_turn;
            pc_captured_at_unix;
            pc_capture_id;
            pc_blocks;
            pc_assembled;
            pc_assembled_bytes;
            pc_system_prompt;
            pc_system_prompt_partition;
          }

type prompt_diff_line =
  | Diff_context of { old_line : int; new_line : int; text : string }
  | Diff_removed of { old_line : int; text : string }
  | Diff_added of { new_line : int; text : string }

type prompt_diff_hunk = {
  pdh_old_start : int;
  pdh_old_count : int;
  pdh_new_start : int;
  pdh_new_count : int;
  pdh_lines : prompt_diff_line list;
}

type prompt_block_diff =
  | Block_diff_added of {
      id : Prompt_block_id.t;
      to_bytes : int;
      to_sha256 : Agent_core_sha256.t;
      to_destination : prompt_block_destination;
      added_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Block_diff_removed of {
      id : Prompt_block_id.t;
      from_bytes : int;
      from_sha256 : Agent_core_sha256.t;
      from_destination : prompt_block_destination;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Block_diff_changed of {
      id : Prompt_block_id.t;
      from_bytes : int;
      to_bytes : int;
      delta_bytes : int;
      from_sha256 : Agent_core_sha256.t;
      to_sha256 : Agent_core_sha256.t;
      from_destination : prompt_block_destination;
      to_destination : prompt_block_destination;
      added_lines : int;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Block_diff_unchanged of {
      id : Prompt_block_id.t;
      bytes : int;
      sha256 : Agent_core_sha256.t;
      destination : prompt_block_destination;
    }

type prompt_carrier_diff =
  | Carrier_both_absent
  | Carrier_same of { bytes : int; sha256 : Agent_core_sha256.t }
  | Carrier_added of {
      to_bytes : int;
      to_sha256 : Agent_core_sha256.t;
      added_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Carrier_removed of {
      from_bytes : int;
      from_sha256 : Agent_core_sha256.t;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Carrier_changed of {
      from_bytes : int;
      to_bytes : int;
      delta_bytes : int;
      from_sha256 : Agent_core_sha256.t;
      to_sha256 : Agent_core_sha256.t;
      added_lines : int;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }

type prompt_diff_summary = {
  pds_from_total_bytes : int;
  pds_to_total_bytes : int;
  pds_delta_bytes : int;
  pds_blocks_added : int;
  pds_blocks_removed : int;
  pds_blocks_changed : int;
  pds_blocks_unchanged : int;
}

type prompt_diff = {
  pd_keeper : string;
  pd_from_turn_ref : string;
  pd_to_turn_ref : string;
  pd_from_captured_at_unix : float;
  pd_to_captured_at_unix : float;
  pd_from_capture_id : Agent_core_sha256.t option;
  pd_to_capture_id : Agent_core_sha256.t option;
  pd_summary : prompt_diff_summary;
  pd_blocks : prompt_block_diff list;
  pd_system_prompt : prompt_carrier_diff;
  pd_assembled : prompt_carrier_diff;
}

let decode_prompt_diff_line json =
  let* kind = required_nonblank_string json "kind" in
  match kind with
  | "context" ->
      let* old_line = required_positive_int_field json "old_line" in
      let* new_line = required_positive_int_field json "new_line" in
      let* text = required_string_field json "text" in
      Ok (Diff_context { old_line; new_line; text })
  | "removed" ->
      let* old_line = required_positive_int_field json "old_line" in
      let* text = required_string_field json "text" in
      Ok (Diff_removed { old_line; text })
  | "added" ->
      let* new_line = required_positive_int_field json "new_line" in
      let* text = required_string_field json "text" in
      Ok (Diff_added { new_line; text })
  | other -> Error (Printf.sprintf "unknown prompt diff line kind: %S" other)

let decode_prompt_diff_hunk json =
  let* pdh_old_start = required_nonnegative_int_field json "old_start" in
  let* pdh_old_count = required_nonnegative_int_field json "old_count" in
  let* pdh_new_start = required_nonnegative_int_field json "new_start" in
  let* pdh_new_count = required_nonnegative_int_field json "new_count" in
  let* raw_lines = required_list_field json "lines" in
  let* pdh_lines = decode_list "lines" decode_prompt_diff_line raw_lines in
  Ok { pdh_old_start; pdh_old_count; pdh_new_start; pdh_new_count; pdh_lines }

let decode_hunks_field json =
  let* raw = required_list_field json "hunks" in
  decode_list "hunks" decode_prompt_diff_hunk raw

let decode_prompt_block_diff json =
  let* status = required_nonblank_string json "status" in
  let* raw_id = required_nonblank_string json "id" in
  let* id = Prompt_block_id.of_string raw_id in
  match status with
  | "added" ->
      let* to_bytes = required_nonnegative_int_field json "to_bytes" in
      let* to_sha256 = required_sha256_field json "to_sha256" in
      let* to_destination =
        decode_prompt_block_destination ~field:"to_destination" json
      in
      let* added_lines = required_nonnegative_int_field json "added_lines" in
      let* hunks = decode_hunks_field json in
      Ok
        (Block_diff_added
           { id; to_bytes; to_sha256; to_destination; added_lines; hunks })
  | "removed" ->
      let* from_bytes = required_nonnegative_int_field json "from_bytes" in
      let* from_sha256 = required_sha256_field json "from_sha256" in
      let* from_destination =
        decode_prompt_block_destination ~field:"from_destination" json
      in
      let* removed_lines = required_nonnegative_int_field json "removed_lines" in
      let* hunks = decode_hunks_field json in
      Ok
        (Block_diff_removed
           {
             id;
             from_bytes;
             from_sha256;
             from_destination;
             removed_lines;
             hunks;
           })
  | "changed" ->
      let* from_bytes = required_nonnegative_int_field json "from_bytes" in
      let* to_bytes = required_nonnegative_int_field json "to_bytes" in
      let* delta_bytes = required_int_field json "delta_bytes" in
      if not (Int.equal delta_bytes (to_bytes - from_bytes)) then
        Error
          (Printf.sprintf "block diff %s: delta_bytes %d != %d" raw_id
             delta_bytes (to_bytes - from_bytes))
      else
        let* from_sha256 = required_sha256_field json "from_sha256" in
        let* to_sha256 = required_sha256_field json "to_sha256" in
        let* from_destination =
          decode_prompt_block_destination ~field:"from_destination" json
        in
        let* to_destination =
          decode_prompt_block_destination ~field:"to_destination" json
        in
        let* added_lines = required_nonnegative_int_field json "added_lines" in
        let* removed_lines =
          required_nonnegative_int_field json "removed_lines"
        in
        let* hunks = decode_hunks_field json in
        Ok
          (Block_diff_changed
             {
               id;
               from_bytes;
               to_bytes;
               delta_bytes;
               from_sha256;
               to_sha256;
               from_destination;
               to_destination;
               added_lines;
               removed_lines;
               hunks;
             })
  | "unchanged" ->
      let* bytes = required_nonnegative_int_field json "bytes" in
      let* sha256 = required_sha256_field json "sha256" in
      let* destination =
        decode_prompt_block_destination ~field:"destination" json
      in
      Ok (Block_diff_unchanged { id; bytes; sha256; destination })
  | other ->
      Error (Printf.sprintf "unknown prompt block diff status: %S" other)

let decode_prompt_carrier_diff json =
  let* status = required_nonblank_string json "status" in
  match status with
  | "both_absent" -> Ok Carrier_both_absent
  | "same" ->
      let* bytes = required_nonnegative_int_field json "bytes" in
      let* sha256 = required_sha256_field json "sha256" in
      Ok (Carrier_same { bytes; sha256 })
  | "added" ->
      let* to_bytes = required_nonnegative_int_field json "to_bytes" in
      let* to_sha256 = required_sha256_field json "to_sha256" in
      let* added_lines = required_nonnegative_int_field json "added_lines" in
      let* hunks = decode_hunks_field json in
      Ok (Carrier_added { to_bytes; to_sha256; added_lines; hunks })
  | "removed" ->
      let* from_bytes = required_nonnegative_int_field json "from_bytes" in
      let* from_sha256 = required_sha256_field json "from_sha256" in
      let* removed_lines = required_nonnegative_int_field json "removed_lines" in
      let* hunks = decode_hunks_field json in
      Ok (Carrier_removed { from_bytes; from_sha256; removed_lines; hunks })
  | "changed" ->
      let* from_bytes = required_nonnegative_int_field json "from_bytes" in
      let* to_bytes = required_nonnegative_int_field json "to_bytes" in
      let* delta_bytes = required_int_field json "delta_bytes" in
      if not (Int.equal delta_bytes (to_bytes - from_bytes)) then
        Error
          (Printf.sprintf "carrier diff delta_bytes %d != %d" delta_bytes
             (to_bytes - from_bytes))
      else
        let* from_sha256 = required_sha256_field json "from_sha256" in
        let* to_sha256 = required_sha256_field json "to_sha256" in
        let* added_lines = required_nonnegative_int_field json "added_lines" in
        let* removed_lines =
          required_nonnegative_int_field json "removed_lines"
        in
        let* hunks = decode_hunks_field json in
        Ok
          (Carrier_changed
             {
               from_bytes;
               to_bytes;
               delta_bytes;
               from_sha256;
               to_sha256;
               added_lines;
               removed_lines;
               hunks;
             })
  | other -> Error (Printf.sprintf "unknown prompt carrier diff status: %S" other)

let decode_prompt_diff_summary json =
  let* pds_from_total_bytes =
    required_nonnegative_int_field json "from_total_bytes"
  in
  let* pds_to_total_bytes =
    required_nonnegative_int_field json "to_total_bytes"
  in
  let* pds_delta_bytes = required_int_field json "delta_bytes" in
  if not (Int.equal pds_delta_bytes (pds_to_total_bytes - pds_from_total_bytes))
  then
    Error
      (Printf.sprintf "prompt diff summary delta_bytes %d != %d" pds_delta_bytes
         (pds_to_total_bytes - pds_from_total_bytes))
  else
    let* pds_blocks_added =
      required_nonnegative_int_field json "blocks_added"
    in
    let* pds_blocks_removed =
      required_nonnegative_int_field json "blocks_removed"
    in
    let* pds_blocks_changed =
      required_nonnegative_int_field json "blocks_changed"
    in
    let* pds_blocks_unchanged =
      required_nonnegative_int_field json "blocks_unchanged"
    in
    Ok
      {
        pds_from_total_bytes;
        pds_to_total_bytes;
        pds_delta_bytes;
        pds_blocks_added;
        pds_blocks_removed;
        pds_blocks_changed;
        pds_blocks_unchanged;
      }

let decode_prompt_diff json =
  let* _, body = unwrap_v2_or_raw json in
  let* () = require_schema body "masc.prompt-diff.v1" in
  let* pd_keeper = required_nonblank_string body "keeper" in
  let* pd_from_turn_ref = required_nonblank_string body "from_turn_ref" in
  let* _ = parse_turn_ref_string ~field:"from_turn_ref" pd_from_turn_ref in
  let* pd_to_turn_ref = required_nonblank_string body "to_turn_ref" in
  let* _ = parse_turn_ref_string ~field:"to_turn_ref" pd_to_turn_ref in
  let* pd_from_captured_at_unix = required_finite_float body "from_captured_at" in
  let* pd_to_captured_at_unix = required_finite_float body "to_captured_at" in
  let* pd_from_capture_id = capture_id_field body "from_capture_id" in
  let* pd_to_capture_id = capture_id_field body "to_capture_id" in
  let* raw_summary = required_object_field body "summary" in
  let* pd_summary = decode_prompt_diff_summary raw_summary in
  let* raw_blocks = required_list_field body "blocks" in
  let* pd_blocks = decode_list "blocks" decode_prompt_block_diff raw_blocks in
  let added_n, removed_n, changed_n, unchanged_n =
    List.fold_left
      (fun (a, r, c, u) -> function
        | Block_diff_added _ -> (a + 1, r, c, u)
        | Block_diff_removed _ -> (a, r + 1, c, u)
        | Block_diff_changed _ -> (a, r, c + 1, u)
        | Block_diff_unchanged _ -> (a, r, c, u + 1))
      (0, 0, 0, 0) pd_blocks
  in
  if
    not
      (Int.equal pd_summary.pds_blocks_added added_n
       && Int.equal pd_summary.pds_blocks_removed removed_n
       && Int.equal pd_summary.pds_blocks_changed changed_n
       && Int.equal pd_summary.pds_blocks_unchanged unchanged_n)
  then
    Error "prompt diff summary block counts do not match blocks list"
  else
    let* raw_sys = required_object_field body "system_prompt" in
    let* pd_system_prompt = decode_prompt_carrier_diff raw_sys in
    let* raw_asm = required_object_field body "assembled" in
    let* pd_assembled = decode_prompt_carrier_diff raw_asm in
    Ok
      {
        pd_keeper;
        pd_from_turn_ref;
        pd_to_turn_ref;
        pd_from_captured_at_unix;
        pd_to_captured_at_unix;
        pd_from_capture_id;
        pd_to_capture_id;
        pd_summary;
        pd_blocks;
        pd_system_prompt;
        pd_assembled;
      }

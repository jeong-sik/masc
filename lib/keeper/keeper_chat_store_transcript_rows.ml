open Keeper_chat_types
open Keeper_chat_store_redaction
open Keeper_chat_store_row_codec
open Keeper_chat_store_line_decode

(* ── Transcript cache (RFC main-domain-scheduler-latency §8.8, P4k) ────
   [load_all] used to read the whole transcript, parse every row and redact
   every message on the calling fiber, on every keeper wake: 1.7-3.5 MB and
   2,000-3,700 rows per keeper on the live root, and the regex passes of the
   redaction alone were 19% of the main domain's busy time (2026-09-05).
   The transcript is append-only — the store's one writer appends under the
   private JSONL lock — so a load parses only the rows past the last parsed
   row boundary and appends them to what was parsed before. The cache is per
   path and holds while the file keeps its identity (device, inode), has not
   shrunk below the parsed boundary, and the redaction snapshot the messages
   were redacted with has the same exact values as the one in force. Compiled
   redaction patterns are domain-local; their identity is not a revision of
   the policy. Anything else, and a
   torn tail, reload the whole transcript through the rows reader. Parsing
   and redaction run on the domain pool when one is installed. *)
type transcript_cache =
  { device : int
  ; inode : int
  ; parsed_end : int  (** Offset just past the last parsed ['\n']-terminated row. *)
  ; observation : Keeper_chat_observation_index.t
  ; redaction : Keeper_secret_redaction.t
  }

let default_max_cached_transcripts = 64
let default_max_entry_bytes = 8 * 1024 * 1024
let default_max_total_bytes = 64 * 1024 * 1024

type lru_node =
  { key : string
  ; mutable weight_bytes : int
  ; mutable prev : lru_node option
  ; mutable next : lru_node option
  }

let transcript_caches : (string, transcript_cache) Hashtbl.t = Hashtbl.create 16
let lru_nodes : (string, lru_node) Hashtbl.t = Hashtbl.create 16
let lru_head : lru_node option ref = ref None
let lru_tail : lru_node option ref = ref None
let lru_total_bytes = ref 0
let lru_max_entries = ref default_max_cached_transcripts
let lru_max_entry_bytes = ref default_max_entry_bytes
let lru_max_total_bytes = ref default_max_total_bytes
let transcript_caches_mu = Stdlib.Mutex.create ()

(* Caller holds [transcript_caches_mu]. O(1) unlink from doubly-linked LRU. *)
let lru_unlink_locked node =
  (match node.prev with
   | Some p -> p.next <- node.next
   | None -> lru_head := node.next);
  (match node.next with
   | Some n -> n.prev <- node.prev
   | None -> lru_tail := node.prev);
  node.prev <- None;
  node.next <- None
;;

(* Caller holds [transcript_caches_mu]. O(1) push to head (most recently used). *)
let lru_push_head_locked node =
  node.prev <- None;
  node.next <- !lru_head;
  (match !lru_head with
   | Some h -> h.prev <- Some node
   | None -> lru_tail := Some node);
  lru_head := Some node
;;

let remove_locked path =
  Hashtbl.remove transcript_caches path;
  match Hashtbl.find_opt lru_nodes path with
  | None -> ()
  | Some node ->
    lru_unlink_locked node;
    lru_total_bytes := max 0 (!lru_total_bytes - node.weight_bytes);
    Hashtbl.remove lru_nodes path
;;

let evict_excess_locked () =
  let rec loop () =
    let over_count = Hashtbl.length lru_nodes > !lru_max_entries in
    let over_bytes = !lru_total_bytes > !lru_max_total_bytes in
    if over_count || over_bytes
    then (
      match !lru_tail with
      | None -> ()
      | Some victim ->
        remove_locked victim.key;
        loop ())
  in
  loop ()
;;

let upsert_locked path (cache : transcript_cache) =
  let weight = max 0 cache.parsed_end in
  if weight > !lru_max_entry_bytes || !lru_max_entries <= 0 || !lru_max_total_bytes <= 0
  then remove_locked path
  else (
    Hashtbl.replace transcript_caches path cache;
    (match Hashtbl.find_opt lru_nodes path with
     | Some node ->
       lru_total_bytes := max 0 (!lru_total_bytes - node.weight_bytes) + weight;
       node.weight_bytes <- weight;
       lru_unlink_locked node;
       lru_push_head_locked node
     | None ->
       let node = { key = path; weight_bytes = weight; prev = None; next = None } in
       Hashtbl.replace lru_nodes path node;
       lru_total_bytes := !lru_total_bytes + weight;
       lru_push_head_locked node);
    evict_excess_locked ())
;;

let lookup_transcript path =
  Stdlib.Mutex.protect transcript_caches_mu (fun () ->
    match Hashtbl.find_opt transcript_caches path with
    | None -> None
    | Some cache ->
      (match Hashtbl.find_opt lru_nodes path with
       | Some node ->
         lru_unlink_locked node;
         lru_push_head_locked node
       | None -> ());
      Some cache)
;;

let remember_transcript path cache =
  Stdlib.Mutex.protect transcript_caches_mu (fun () -> upsert_locked path cache)
;;

(* The registration of a load that went on from [from]. It stands only while
   the table still holds that very entry: a purge in between removed it, and a
   load that finished first put its own in. *)
let advance_transcript path ~from cache =
  Stdlib.Mutex.protect transcript_caches_mu (fun () ->
    match Hashtbl.find_opt transcript_caches path with
    | Some held when held == from -> upsert_locked path cache
    | Some _ | None -> ())
;;

let forget_transcript path =
  Stdlib.Mutex.protect transcript_caches_mu (fun () -> remove_locked path)
;;

let with_transcript_cache_limits ~max_entries ~max_entry_bytes ~max_total_bytes f =
  let prev =
    Stdlib.Mutex.protect transcript_caches_mu (fun () ->
      let prev = !lru_max_entries, !lru_max_entry_bytes, !lru_max_total_bytes in
      lru_max_entries := max 0 max_entries;
      lru_max_entry_bytes := max 0 max_entry_bytes;
      lru_max_total_bytes := max 0 max_total_bytes;
      (* Shed any single entries now over [max_entry_bytes]. *)
      let oversized =
        Hashtbl.fold
          (fun key node acc -> if node.weight_bytes > !lru_max_entry_bytes then key :: acc else acc)
          lru_nodes
          []
      in
      List.iter remove_locked oversized;
      evict_excess_locked ();
      prev)
  in
  Fun.protect
    ~finally:(fun () ->
      let prev_entries, prev_entry_bytes, prev_total_bytes = prev in
      Stdlib.Mutex.protect transcript_caches_mu (fun () ->
        lru_max_entries := prev_entries;
        lru_max_entry_bytes := prev_entry_bytes;
        lru_max_total_bytes := prev_total_bytes;
        evict_excess_locked ()))
    f
;;

let transcript_identity path =
  match Unix.stat path with
  | st -> Some (st.Unix.st_dev, st.Unix.st_ino, st.Unix.st_size)
  | exception Unix.Unix_error _ -> None
;;

let is_trim_space = function
  | ' ' | '\012' | '\n' | '\r' | '\t' -> true
  | _ -> false
;;

let trim_if_needed line =
  let len = String.length line in
  if len = 0
  then ""
  else if not (is_trim_space (String.unsafe_get line 0))
          && not (is_trim_space (String.unsafe_get line (len - 1)))
  then line
  else String.trim line
;;

let trimmed_slice_bounds text ~start ~stop =
  let rec skip_left i =
    if i < stop && is_trim_space (String.unsafe_get text i)
    then skip_left (i + 1)
    else i
  in
  let left = skip_left start in
  if left >= stop
  then left, left
  else (
    let rec skip_right j =
      if j > left && is_trim_space (String.unsafe_get text (j - 1))
      then skip_right (j - 1)
      else j
    in
    left, skip_right stop)
;;

type transcript_position = Line_number of int | Byte_offset of int

(* On valid input only the JSON reader needs a copy of the slice. The
   single-line decoder owns syntax diagnostics and counts a dropped row
   once, so give it the original line on malformed JSON. *)
let decode_slice ~file_path text ~off ~len =
  match Llm_provider.Compact_json.from_substring text ~off ~len with
  | json -> parse_json_decoded ~file_path json
  | exception Yojson.Json_error _ -> parse_line_decoded ~file_path (String.sub text off len)
;;

let unreadable ~path ~position cause =
  let location =
    match position with
    | Line_number line -> Printf.sprintf "%s:%d" path line
    | Byte_offset offset -> Printf.sprintf "%s at byte %d" path offset
  in
  { location; cause }
;;

let strict_decoded_message ~path ~redaction ~position decoded =
  match decoded with
  | { strict_decode_error = Some cause; _ } -> `Unreadable (unreadable ~path ~position cause)
  | { message = Some message; strict_decode_error = None } ->
    `Message (redact_message redaction message)
  | { message = None; strict_decode_error = None } ->
    `Unreadable (unreadable ~path ~position (Invalid_row_contract "unreadable chat row"))
;;

let parse_transcript_json_strict ~path ~redaction ~position json =
  strict_decoded_message ~path ~redaction ~position
    (parse_json_decoded ~file_path:path json)
;;

let parse_transcript_row_strict ~path ~redaction ~position line =
  let trimmed = trim_if_needed line in
  if String.equal trimmed ""
  then `Blank
  else
    strict_decoded_message ~path ~redaction ~position
      (parse_line_decoded ~file_path:path trimmed)
;;

let parse_transcript_rows ~path ~redaction rows =
  let len = String.length rows in
  let rec loop pos acc =
    if pos >= len
    then List.rev acc
    else (
      let line_end, next_pos =
        match String.index_from_opt rows pos '\n' with
        | Some newline -> newline, newline + 1
        | None -> len, len
      in
      let left, right = trimmed_slice_bounds rows ~start:pos ~stop:line_end in
      if left >= right
      then loop next_pos acc
      else (
        let decoded = decode_slice ~file_path:path rows ~off:left ~len:(right - left) in
        match decoded.message with
        | None -> loop next_pos acc
        | Some message -> loop next_pos (redact_message redaction message :: acc)))
  in
  loop 0 []
;;

type captured_row = { raw_line : string; projected_line : string; captured_message : chat_message }

let captured_row_message row = row.captured_message
let captured_row_same_source left right = String.equal left.raw_line right.raw_line
let captured_row_to_json row =
  `Assoc ["raw_line", `String row.raw_line; "projected_line", `String row.projected_line]

let redacted_row_fields = ["content"; "attachments"; "blocks"; "audio"; "approval_lifecycle"]

let projected_row_line raw_line (message : chat_message) =
  let encoded = encode_line ~role:message.role ~content:message.content ~ts:message.ts
      ~message_id:message.id ?attachments:message.attachments ?tool_call_id:message.tool_call_id
      ?execution_id:message.execution_id ?tool_call_name:message.tool_call_name
      ?surface:message.surface ?conversation_id:message.conversation_id
      ?external_message_id:message.external_message_id ?workspace_id:message.workspace_id
      ?sender_workspace_id:message.sender_workspace_id
      ?dashboard_sender:message.dashboard_sender
      ?speaker:message.speaker ?audio:message.audio ?blocks:message.blocks
      ~mentions:message.mentions ?turn_ref:message.turn_ref
      ?failure_kind:message.failure_kind
      ?stream_lifecycle:message.stream_lifecycle ?approval_lifecycle:message.approval_lifecycle
      ?provenance:message.delivery_provenance () |> Llm_provider.Compact_json.from_string in
  match Llm_provider.Compact_json.from_string raw_line, encoded with
  | `Assoc raw, `Assoc fields ->
    `Assoc (List.map (fun (key, value) ->
      key, if List.mem key redacted_row_fields then
        (match List.assoc_opt key fields with Some redacted -> redacted | None -> value)
      else value) raw) |> Yojson.Safe.to_string
  | _ -> raw_line
;;

let captured_row_of_json = function
  | `Assoc fields when List.sort String.compare (List.map fst fields) = ["projected_line";"raw_line"] ->
    (match List.assoc "raw_line" fields, List.assoc "projected_line" fields with
     | `String raw_line, `String projected_line ->
       let decode line =
         try
           let value = Llm_provider.Compact_json.from_string line in
           match value with
           | `Assoc fields when List.length fields = List.length (List.sort_uniq String.compare (List.map fst fields)) ->
             (match parse_transcript_json_strict ~path:"captured chat row"
                ~redaction:Keeper_secret_redaction.empty ~position:(Line_number 1) value with
              | `Message message when Float.is_finite message.ts -> Ok (fields, message)
              | `Message _ -> Error "captured chat timestamp is not finite"
              | `Unreadable error -> Error (strict_decode_error_to_string error))
           | _ -> Error "invalid or duplicate captured chat row fields"
         with Yojson.Json_error detail -> Error detail in
       let open Result.Syntax in
       let* raw_fields, _ = decode raw_line in
       let* projected_fields, captured_message = decode projected_line in
       let immutable fields = List.filter (fun (key, _) -> not (List.mem key redacted_row_fields)) fields in
       if not (Yojson.Safe.equal (`Assoc (immutable raw_fields)) (`Assoc (immutable projected_fields)))
          || List.sort String.compare (List.map fst raw_fields) <> List.sort String.compare (List.map fst projected_fields)
       then Error "captured chat projection changed original identity or field presence"
       else Ok {raw_line; projected_line; captured_message}
     | _ -> Error "captured chat rows must contain original strings")
  | _ -> Error "unexpected captured chat row fields"
;;

(* Decoding uses the trimmed slice. A capture must instead keep all bytes
   of its source line, including surrounding whitespace but excluding LF. *)
let collect_strict_rows ~path ~redaction rows ~collect =
  let len = String.length rows in
  let rec loop pos line_no acc =
    if pos >= len
    then Ok (List.rev acc)
    else (
      let line_end, next_pos =
        match String.index_from_opt rows pos '\n' with
        | Some newline -> newline, newline + 1
        | None -> len, len
      in
      let left, right = trimmed_slice_bounds rows ~start:pos ~stop:line_end in
      if left >= right
      then loop next_pos (line_no + 1) acc
      else (
        match
          strict_decoded_message
            ~path
            ~redaction
            ~position:(Line_number line_no)
            (decode_slice ~file_path:path rows ~off:left ~len:(right - left))
        with
        | `Unreadable error -> Error error
        | `Message message ->
          (match collect ~start:pos ~stop:line_end message acc with
           | Ok next -> loop next_pos (line_no + 1) next
           | Error cause -> Error (unreadable ~path ~position:(Line_number line_no) cause))))
  in
  loop 0 1 []
;;

let parse_transcript_rows_result ~path ~redaction rows =
  collect_strict_rows ~path ~redaction rows
    ~collect:(fun ~start:_ ~stop:_ message acc -> Ok (message :: acc))
;;

let parse_transcript_captures_result ~select ~path ~redaction rows =
  collect_strict_rows ~path ~redaction rows ~collect:(fun ~start ~stop message acc ->
    if not (Float.is_finite message.ts)
    then Error (Invalid_row_contract "captured chat timestamp is not finite")
    else if not (select message) then Ok acc
    else (
      let raw_line = String.sub rows start (stop - start) in
      let open Result.Syntax in
      let* projected_line =
        (* Re-reading the untrimmed source or encoding a preserved field
           can fail even after the typed message decoded successfully. *)
        try Ok (projected_row_line raw_line message) with
        | Yojson.Json_error _ ->
          Error (Invalid_row_contract "captured chat row cannot be projected as JSON")
      in
      let row = { raw_line; projected_line; captured_message = message } in
      match captured_row_of_json (captured_row_to_json row) with
      | Ok restored when restored.captured_message = message -> Ok (row :: acc)
      | Ok _ ->
        Error (Invalid_row_contract "captured chat projection cannot preserve its complete typed row")
      | Error detail -> Error (Invalid_row_contract detail)))
;;

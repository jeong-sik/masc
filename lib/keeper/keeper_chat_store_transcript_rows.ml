open Keeper_chat_types
open Keeper_chat_store_redaction
open Keeper_chat_store_row_codec
open Keeper_chat_store_line_decode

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

let parse_transcript_row ~path ~redaction row =
  let left, right = trimmed_slice_bounds row ~start:0 ~stop:(String.length row) in
  if left >= right
  then `Blank
  else
    match (decode_slice ~file_path:path row ~off:left ~len:(right - left)).message with
    | None -> `Unreadable
    | Some message -> `Message (redact_message redaction message)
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
      ?slack_bot_id:message.slack_bot_id
      ?slack_secondary_content:message.slack_secondary_content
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

let captured_row_of_json json =
  let open Result.Syntax in
  let* fields = Json_decode_fields.object_fields
      ~context:"captured chat row" ~required:["raw_line";"projected_line"] json in
  match List.assoc "raw_line" fields, List.assoc "projected_line" fields with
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
    let* raw_fields, _ = decode raw_line in
    let* projected_fields, captured_message = decode projected_line in
    let immutable fields = List.filter (fun (key, _) -> not (List.mem key redacted_row_fields)) fields in
    if not (Yojson.Safe.equal (`Assoc (immutable raw_fields)) (`Assoc (immutable projected_fields)))
       || List.sort String.compare (List.map fst raw_fields) <> List.sort String.compare (List.map fst projected_fields)
    then Error "captured chat projection changed original identity or field presence"
    else Ok {raw_line; projected_line; captured_message}
  | _ -> Error "captured chat rows must contain original strings"
;;

(* Decoding uses the trimmed slice. A capture must instead keep all bytes
   of its source line, including surrounding whitespace but excluding LF. *)
let collect_strict_rows ?on_invalid ~path ~redaction rows ~collect =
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
        | `Unreadable error ->
          (match on_invalid with
           | None -> Error error
           | Some note -> note error; loop next_pos (line_no + 1) acc)
        | `Message message ->
          (match collect ~start:pos ~stop:line_end message acc with
           | Ok next -> loop next_pos (line_no + 1) next
           | Error cause -> Error (unreadable ~path ~position:(Line_number line_no) cause))))
  in
  loop 0 1 []
;;

let parse_audit_rows ~on_invalid ~path ~redaction rows =
  collect_strict_rows ~on_invalid ~path ~redaction rows
    ~collect:(fun ~start:_ ~stop:_ message acc -> Ok (message :: acc))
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

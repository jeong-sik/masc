module Relay = Graphql_relay_connection
open Result.Syntax

type source =
  | Mas_connector
  | Mas_fork_walk
  | Mas_patchbay_addon
  | Mas_hitl
  | Mas_system_log
[@@deriving enumerate]

let source_name = function
  | Mas_connector -> "CONNECTOR"
  | Mas_fork_walk -> "FORK_WALK"
  | Mas_patchbay_addon -> "PATCHBAY_ADDON"
  | Mas_hitl -> "HITL"
  | Mas_system_log -> "SYSTEM_LOG"

let source_rank = function
  | Mas_connector -> 0
  | Mas_fork_walk -> 1
  | Mas_patchbay_addon -> 2
  | Mas_hitl -> 3
  | Mas_system_log -> 4

type severity =
  | Mal_debug
  | Mal_info
  | Mal_warn
  | Mal_error
[@@deriving enumerate]

let severity_name = function
  | Mal_debug -> "DEBUG"
  | Mal_info -> "INFO"
  | Mal_warn -> "WARN"
  | Mal_error -> "ERROR"

type identity =
  | Connector_receipt of string
  | Fork_id of string
  | Webhook_receipt of string
  | Settlement_id of string
  | Log_sequence of int

type entry =
  { mae_identity : identity
  ; mae_severity : severity
  ; mae_observed_at : float
  ; mae_keeper : string option
  ; mae_title : string
  ; mae_detail_code : string option
  ; mae_correlation_id : string option
  ; mae_route_href : string option
  ; mae_fields_json : string
  }

type ordering = Sequence | Lexical_v1

type cursor =
  { c_observed_at : float
  ; c_identity : identity
  ; c_ordering : ordering
  }

let source = function
  | Connector_receipt _ -> Mas_connector
  | Fork_id _ -> Mas_fork_walk
  | Webhook_receipt _ -> Mas_patchbay_addon
  | Settlement_id _ -> Mas_hitl
  | Log_sequence _ -> Mas_system_log

let id_prefix = function
  | Mas_connector -> "conn:"
  | Mas_fork_walk -> "fork:"
  | Mas_patchbay_addon -> "wh:"
  | Mas_hitl -> "hitl:"
  | Mas_system_log -> "log:"

let id_payload = function
  | Connector_receipt id | Fork_id id | Webhook_receipt id | Settlement_id id -> id
  | Log_sequence seq -> Int.to_string seq

let entry_id id = id_prefix (source id) ^ id_payload id

let invalid_cursor = "invalid mergedActivityConnection cursor"

let decode_identity rank raw =
  let has_rank src = String.equal (Int.to_string (source_rank src)) rank in
  match List.find_opt has_rank all_of_source with
  | None -> Error invalid_cursor
  | Some src ->
      let prefix = id_prefix src in
      let start = String.length prefix in
      if not (String.starts_with ~prefix raw) || String.length raw = start then
        Error invalid_cursor
      else
        let id = String.sub raw start (String.length raw - start) in
        match src with
        | Mas_connector -> Ok (Connector_receipt id)
        | Mas_fork_walk -> Ok (Fork_id id)
        | Mas_patchbay_addon -> Ok (Webhook_receipt id)
        | Mas_hitl -> Ok (Settlement_id id)
        | Mas_system_log -> (
            match int_of_string_opt id with
            | Some seq when seq >= 0 && String.equal (Int.to_string seq) id ->
                Ok (Log_sequence seq)
            | Some _ | None -> Error invalid_cursor)

let compare_identity ordering a b =
  match a, b with
  | Connector_receipt x, Connector_receipt y
  | Fork_id x, Fork_id y
  | Webhook_receipt x, Webhook_receipt y
  | Settlement_id x, Settlement_id y -> String.compare y x
  | Log_sequence x, Log_sequence y -> (
      match ordering with
      | Sequence -> Int.compare y x
      | Lexical_v1 -> String.compare (Int.to_string y) (Int.to_string x))
  | (Connector_receipt _ | Fork_id _ | Webhook_receipt _ | Settlement_id _ | Log_sequence _), _ ->
      Int.compare (source_rank (source a)) (source_rank (source b))

let compare_keys ordering ta a tb b =
  match Float.compare tb ta with
  | 0 -> compare_identity ordering a b
  | n -> n

let compare_entries ordering a b =
  compare_keys ordering a.mae_observed_at a.mae_identity
    b.mae_observed_at b.mae_identity

let compare_entry_desc = compare_entries Sequence

let cursor_of_entry c_ordering e =
  { c_observed_at = e.mae_observed_at; c_identity = e.mae_identity; c_ordering }

let compare_cursor a b =
  match a.c_ordering, b.c_ordering with
  | Sequence, Lexical_v1 -> -1
  | Lexical_v1, Sequence -> 1
  | Sequence, Sequence | Lexical_v1, Lexical_v1 ->
      compare_keys a.c_ordering a.c_observed_at a.c_identity
        b.c_observed_at b.c_identity

(* Existing pages sorted IDs as text. Keep that order throughout the
   continuation, even after the original anchor leaves the reader's window.
   Only requests without an anchor start in the new order. *)
let legacy_prefix = "v1:"
let sequence_prefix = "v2:"

let legacy_timestamp hex =
  match Int64.of_string_opt ("0x" ^ hex) with
  | Some bits when String.equal hex (Printf.sprintf "%Lx" bits) ->
      let t = Int64.float_of_bits bits in
      if Float.is_finite t then Ok t else Error invalid_cursor
  | Some _ | None -> Error invalid_cursor

let decode_key raw =
  let c_ordering, timestamp, start =
    if String.starts_with ~prefix:legacy_prefix raw then
      Lexical_v1, legacy_timestamp, String.length legacy_prefix
    else if String.starts_with ~prefix:sequence_prefix raw then
      Sequence, Relay.decode_float_bits_hex, String.length sequence_prefix
    else
      (* The initial Relay encoder wrapped the old order in a fixed-width
         timestamp without a version tag. *)
      Lexical_v1, Relay.decode_float_bits_hex, 0
  in
  let separator from =
    match String.index_from_opt raw from ':' with
    | None -> Error invalid_cursor
    | Some at -> Ok at
  in
  let* first = separator start in
  let* second = separator (first + 1) in
  let* c_observed_at = timestamp (String.sub raw start (first - start)) in
  let rank = String.sub raw (first + 1) (second - first - 1) in
  let wire_id = String.sub raw (second + 1) (String.length raw - second - 1) in
  let* c_identity = decode_identity rank wire_id in
  Ok { c_observed_at; c_identity; c_ordering }

let encode_key c =
  let stamp =
    match c.c_ordering with
    | Sequence -> sequence_prefix ^ Relay.encode_float_bits_hex c.c_observed_at
    | Lexical_v1 ->
        legacy_prefix ^ Printf.sprintf "%Lx" (Int64.bits_of_float c.c_observed_at)
  in
  let rank = source_rank (source c.c_identity) in
  stamp ^ ":" ^ Int.to_string rank ^ ":" ^ entry_id c.c_identity

let cursor_codec : cursor Relay.key_codec =
  { prefix = "mergedActivity"
  ; encode_key
  ; decode_key
  ; equal_key = (fun a b -> compare_cursor a b = 0)
  ; compare_key = compare_cursor
  }

let encode_cursor e =
  Relay.encode_key_cursor cursor_codec (cursor_of_entry Sequence e)

let decode_cursor raw =
  if String.starts_with ~prefix:legacy_prefix raw then decode_key raw
  else Relay.decode_key_cursor cursor_codec raw

let prepare_page ?(first = 80) ?after () =
  let* after =
    match after with
    | Some raw when String.starts_with ~prefix:legacy_prefix raw ->
        let* key = decode_key raw in
        Ok (Some (Relay.encode_key_cursor cursor_codec key))
    | None | Some _ -> Ok after
  in
  let* selection =
    Relay.prepare_keyset ~codec:cursor_codec ~first:(min first 200) ?after ()
  in
  let ordering =
    match Relay.after_key selection with
    | None -> Sequence
    | Some c -> c.c_ordering
  in
  Ok (fun rows ->
      List.sort (compare_entries ordering) rows
      |> Relay.apply_keyset selection ~key_of:(cursor_of_entry ordering))

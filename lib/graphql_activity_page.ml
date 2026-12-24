module Relay = Graphql_relay_connection
open Result.Syntax

type source =
  | Mas_connector
  | Mas_fork_walk
  | Mas_patchbay_addon
  | Mas_hitl
[@@deriving enumerate]

let source_name = function
  | Mas_connector -> "CONNECTOR"
  | Mas_fork_walk -> "FORK_WALK"
  | Mas_patchbay_addon -> "PATCHBAY_ADDON"
  | Mas_hitl -> "HITL"

let source_rank = function
  | Mas_connector -> 0
  | Mas_fork_walk -> 1
  | Mas_patchbay_addon -> 2
  | Mas_hitl -> 3

type severity =
  | Mal_info
  | Mal_warn
[@@deriving enumerate]

let severity_name = function
  | Mal_info -> "INFO"
  | Mal_warn -> "WARN"

type identity =
  | Connector_receipt of string
  | Fork_id of string
  | Webhook_receipt of string
  | Settlement_id of string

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

type cursor =
  { c_observed_at : float
  ; c_identity : identity
  }

let source = function
  | Connector_receipt _ -> Mas_connector
  | Fork_id _ -> Mas_fork_walk
  | Webhook_receipt _ -> Mas_patchbay_addon
  | Settlement_id _ -> Mas_hitl

let id_prefix = function
  | Mas_connector -> "conn:"
  | Mas_fork_walk -> "fork:"
  | Mas_patchbay_addon -> "wh:"
  | Mas_hitl -> "hitl:"

let id_payload = function
  | Connector_receipt id | Fork_id id | Webhook_receipt id | Settlement_id id -> id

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

let compare_identity a b =
  match a, b with
  | Connector_receipt x, Connector_receipt y
  | Fork_id x, Fork_id y
  | Webhook_receipt x, Webhook_receipt y
  | Settlement_id x, Settlement_id y -> String.compare y x
  | (Connector_receipt _ | Fork_id _ | Webhook_receipt _ | Settlement_id _), _ ->
      Int.compare (source_rank (source a)) (source_rank (source b))

let compare_keys ta a tb b =
  match Float.compare tb ta with
  | 0 -> compare_identity a b
  | n -> n

let compare_entry_desc a b =
  compare_keys a.mae_observed_at a.mae_identity b.mae_observed_at b.mae_identity

let cursor_of_entry e =
  { c_observed_at = e.mae_observed_at; c_identity = e.mae_identity }

let decode_key raw =
  let separator from =
    match String.index_from_opt raw from ':' with
    | None -> Error invalid_cursor
    | Some at -> Ok at
  in
  let* first = separator 0 in
  let* second = separator (first + 1) in
  let* c_observed_at = Relay.decode_float_bits_hex (String.sub raw 0 first) in
  let rank = String.sub raw (first + 1) (second - first - 1) in
  let wire_id = String.sub raw (second + 1) (String.length raw - second - 1) in
  let* c_identity = decode_identity rank wire_id in
  Ok { c_observed_at; c_identity }

let encode_key c =
  let rank = source_rank (source c.c_identity) in
  Relay.encode_float_bits_hex c.c_observed_at
  ^ ":" ^ Int.to_string rank ^ ":" ^ entry_id c.c_identity

let compare_cursor a b =
  compare_keys a.c_observed_at a.c_identity b.c_observed_at b.c_identity

let cursor_codec : cursor Relay.key_codec =
  { prefix = "mergedActivity"
  ; encode_key
  ; decode_key
  ; equal_key = (fun a b -> compare_cursor a b = 0)
  ; compare_key = compare_cursor
  }

let encode_cursor e = Relay.encode_key_cursor cursor_codec (cursor_of_entry e)
let decode_cursor raw = Relay.decode_key_cursor cursor_codec raw

let prepare_page ?(first = 80) ?after () =
  let* selection =
    Relay.prepare_keyset ~codec:cursor_codec ~first:(min first 200) ?after ()
  in
  Ok (fun rows ->
      List.sort compare_entry_desc rows
      |> Relay.apply_keyset selection ~key_of:cursor_of_entry)

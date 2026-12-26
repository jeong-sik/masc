(** Gate_protocol -- the types the connectors and the Channel Gate share.
    See [gate_protocol.mli] for the full contract. *)

(* ── Types ───────────────────────────────────────────────────── *)

type inbound_message = {
  channel : string;
  channel_user_id : string;
  channel_user_name : string;
  channel_workspace_id : string;
  keeper_name : string;
  content : string;
  idempotency_key : string;
  metadata : (string * string) list;
}

type turn_stats = {
  model_used : string;
  duration_ms : int;
  tokens_used : int;
}

type message_request_status =
  | Accepted
  | Acceptance_uncertain
  | Queued
  | Running
  | Done
  | Failed
  | Lost
  | Cancelled

type message_request = {
  request_id : string;
  destination_type : string;
  destination_id : string;
  channel : string;
  actor_id : string option;
  status : message_request_status;
  modalities : string list;
  transport : string option;
  metadata : (string * string) list;
}

type outbound_message = {
  keeper_name : string;
  content : string;
  structured : Yojson.Safe.t option;
  turn_stats : turn_stats option;
  message_request : message_request option;
}

(* ── Validation ──────────────────────────────────────────────── *)

type validation_error =
  | Empty_content
  | Content_too_long of int
  | Empty_keeper_name
  | Empty_channel_user_id
  | Empty_idempotency_key

let validation_error_to_string = function
  | Empty_content -> "content is required"
  | Content_too_long len ->
      Printf.sprintf "content too long: %d chars" len
  | Empty_keeper_name -> "keeper_name is required"
  | Empty_channel_user_id -> "channel_user_id is required"
  | Empty_idempotency_key -> "idempotency_key is required"

let validate ~max_content_length (msg : inbound_message) =
  let name = String.trim msg.keeper_name in
  if name = "" then Error Empty_keeper_name
  else if String.trim msg.channel_user_id = "" then Error Empty_channel_user_id
  else if String.trim msg.idempotency_key = "" then Error Empty_idempotency_key
  else
    if String.trim msg.content = "" then Error Empty_content
    else
      let len = String.length msg.content in
      if len > max_content_length then Error (Content_too_long len)
      else Ok ()

(* ── Errors ──────────────────────────────────────────────────── *)

type gate_error =
  | Validation of validation_error
  | Keeper_error of string
  | Dispatch_unavailable
  | Internal of string

let gate_error_to_string = function
  | Validation e -> validation_error_to_string e
  | Keeper_error msg -> Printf.sprintf "keeper error: %s" msg
  | Dispatch_unavailable -> "keeper dispatch unavailable"
  | Internal _ -> "internal error"

(* ── Dispatch Result ─────────────────────────────────────────── *)

type dispatch_result =
  | Reply of
      { content : string
      ; structured : Yojson.Safe.t option
      ; stats : turn_stats option
      ; message_request : message_request option
      }
  | Keeper_error_result of string
  | Unavailable_result

(* ── JSON helpers ────────────────────────────────────────────── *)

let error_json msg =
  `Assoc [ ("ok", `Bool false); ("error", `String msg) ]

(** Channel_gate -- deterministic router for external chat platforms.
    See [channel_gate.mli] for the full contract.

    This module owns structural validation.
    Types come from {!Gate_protocol}.
    Keeper dispatch is injected via [dispatch_fn]. *)

(* ── Re-exported types from Gate_protocol ────────────────────── *)

type inbound_message = Gate_protocol.inbound_message = {
  channel : string;
  channel_user_id : string;
  channel_user_name : string;
  channel_workspace_id : string;
  keeper_name : string;
  content : string;
  idempotency_key : string;
  metadata : (string * string) list;
}

type turn_stats = Gate_protocol.turn_stats = {
  model_used : string;
  duration_ms : int;
  tokens_used : int;
}

type outbound_message = Gate_protocol.outbound_message = {
  keeper_name : string;
  content : string;
  structured : Yojson.Safe.t option;
  turn_stats : turn_stats option;
  message_request : Gate_protocol.message_request option;
}

type validation_error = Gate_protocol.validation_error =
  | Empty_content
  | Content_too_long of int
  | Empty_keeper_name
  | Empty_channel_user_id
  | Empty_idempotency_key

type gate_error = Gate_protocol.gate_error =
  | Validation of validation_error
  | Keeper_error of string
  | Dispatch_unavailable
  | Internal of string

type dispatch_fn =
  channel:string ->
  channel_user_id:string ->
  channel_user_name:string ->
  channel_workspace_id:string ->
  keeper_name:string ->
  idempotency_key:string ->
  metadata:(string * string) list ->
  content:string ->
  Gate_protocol.dispatch_result

(* ── Configuration ──────────────────────────────────────────── *)

(* [max 1] for the same reason as the sibling below: the caller compares
   [String.length content > max_content_length ()], so a non-positive setting
   would reject every inbound message instead of raising the ceiling. *)
let max_content_length () =
  Env_setting.Int_knob.get Env_setting.Int_knob.Channel_gate_max_content_bytes |> max 1

(* ── Delegated helpers ───────────────────────────────────────── *)

let validation_error_to_string = Gate_protocol.validation_error_to_string
let gate_error_to_string = Gate_protocol.gate_error_to_string
let inbound_of_json = Gate_protocol.inbound_of_json
let outbound_to_json = Gate_protocol.outbound_to_json
let error_json = Gate_protocol.error_json

(* ── Validation (uses local dedup) ───────────────────────────── *)

let validate (msg : inbound_message) =
  Gate_protocol.validate
    ~max_content_length:(max_content_length ())
    msg

(* ── Dispatch ────────────────────────────────────────────────── *)

let handle_inbound ~dispatch (msg : inbound_message) =
  match validate msg with
  | Error e -> Error (Validation e)
  | Ok () ->
    let keeper_name = String.trim msg.keeper_name in
    (match
       dispatch
         ~channel:msg.channel
         ~channel_user_id:msg.channel_user_id
         ~channel_user_name:msg.channel_user_name
         ~channel_workspace_id:msg.channel_workspace_id
         ~keeper_name
         ~idempotency_key:msg.idempotency_key
         ~metadata:msg.metadata
         ~content:msg.content
     with
     | Gate_protocol.Reply { content; structured; stats; message_request } ->
       Ok { keeper_name; content; structured; turn_stats = stats; message_request }
     | Gate_protocol.Keeper_error_result err -> Error (Keeper_error err)
     | Gate_protocol.Unavailable_result -> Error Dispatch_unavailable)

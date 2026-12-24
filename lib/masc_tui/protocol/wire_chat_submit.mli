(** Chat message wire codecs: what a person sends to a Keeper. *)

val keeper_chat_stream_path : string

type chat_origin =
  | Origin_bare
  | Origin_connector of string

type submit_mode =
  | Follow_up
  | Steer of {
      control_token : string;
      operation_id : string;
    }
  | Steer_autonomous_turn of {
      control_token : string;
      interrupt_token : string;
    }
(** [Follow_up] sends no [admission_intent]: the server queues the message
    behind whatever turn holds the Keeper. [Steer] cuts exactly
    [operation_id], an operation this client submitted. The server resolves
    that id against its operation store and cuts it only while it is the one
    running. [Steer_autonomous_turn] cuts the autonomous turn the Owner
    published with [interrupt_token] in [Query.keeperTurns]. The Owner cuts it
    only while that token still names its running turn, and then gives the
    next slot to the chat queue, where this message keeps its queue position.
    Neither form names a chat request another client sent. *)

type chat_attachment = Wire_attachment.t

type chat_submit_request = {
  request_id : string;
  keeper_name : string;
  message : string;
  origin : chat_origin;
  mode : submit_mode;
  turn_instructions : string option;
  since_seq : int option;
  attachments : chat_attachment list;
}

val encode_chat_submit_request : chat_submit_request -> Yojson.Safe.t
(** Encode a strict allowlist request body for [POST /api/v1/keepers/chat/stream].
    Emits only server-declared keys ([request_id], [name], [message], optional
    [channel], [turn_instructions], [since_seq], [attachments], and structured
    [admission_intent] object for [Steer]). *)

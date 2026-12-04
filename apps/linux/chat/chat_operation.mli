(** The resume rules of RFC-native-keeper-chat-clients D3 「이어 받기」 as a
    value: inputs are what happened to one sent message, outputs are what the
    app does next. The app runs the commands (network, disk, screen) and
    saves [record] whenever it changes. A port of
    apps/apple/MascClient/Sources/ChatOperation.swift without its background
    phase: a desktop window keeps its stream while it is hidden, and nothing
    suspends the process the way iOS does.

    What the server does, which the rules lean on
    (lib/server/server_routes_http_keeper_stream.ml):
    - A body the parser takes is answered 200 with an event stream at once;
      a refused submit is a RUN_ERROR in that stream with no RUN_STARTED
      before it ([submit_refusal_frame]). RUN_STARTED goes out only for an
      accepted operation, so RUN_ERROR before it refuses this POST and
      RUN_ERROR after it ends the run.
    - A resume of a known operation replays the journal from since_seq, that
      event included, then streams live or sends the run's end from the
      record. A missing journal replays nothing ([journal_replay_frames],
      [~none:[]]), so a settled operation whose journal is gone answers
      RUN_STARTED and then the run's end, with no journal frame between. *)

type record = {
  keeper : string;
  request_id : string;
      (** The chat/stream request_id. The server uses it as the operation id. *)
  body : string;
      (** The request body exactly as first sent. A resume sends it again with
          since_seq set, so the admission the server compares stays the same. *)
  accepted : bool;
      (** The response's RUN_STARTED named this operation: the server took the
          request. *)
}
(** What the app keeps on disk for one message it sent, until the operation
    ends. It changes once, when the server takes the request. *)

module Position_set : Set.S with type elt = Received_frame.position

(** An item a frame ends, by the id the frame names it with. *)
type ended_item =
  | Text_message of string
  | Reasoning_message of string
  | Reasoning of string
  | Tool_call of string

module Ended_set : Set.S with type elt = ended_item

val ended_item : Keeper_chat_wire_t.frame -> ended_item option

type shown = {
  received : Position_set.t;  (** Positions of the journal frames shown. *)
  ended : Ended_set.t;
      (** Items whose end was shown. The ends the server writes when it
          closes a run have no position, and a resume sends them again. *)
}
(** What one screen has shown of an operation. It lives with the screen and
    is not saved: an app started again draws a new screen, which has shown
    nothing, so its resume asks for the whole journal. *)

val nothing_shown : shown

(** How to proceed with an operation when its running app signs in again. *)
type after_sign_in =
  | First_post_refused
      (** The first POST received HTTP 401 before admission and can be sent
          with the same request ID after the workspace session is renewed. *)
  | Replay_after_lookup of shown
      (** The server may have received an earlier POST. Check the recorded
          operation before resuming from the frames already shown. *)

(** How an operation ended. The app deletes the record and shows this on the
    message. *)
type ending =
  | Finished  (** RUN_FINISHED, or RUN_ERROR after RUN_STARTED, arrived. *)
  | Not_sent
      (** The server refused the first POST before it touched the operation,
          or does not know an operation it never accepted: 「보내지 않음」. *)
  | Unconfirmed
      (** The app cannot tell what became of a message the server may have
          taken: 「보낸 것으로 확인되지 않음」. The history is what is left. *)
  | Other_operation of string  (** The response's RUN_STARTED named another operation. *)
  | Malformed of Received_frame.stream_error  (** An event of the response was not a frame. *)

type attempt = {
  since_seq : int option;  (** since_seq this POST carries; [None] for the first submit. *)
  failures : int;  (** Attempts in a row before this one that brought no journal frame. *)
  started : bool;  (** RUN_STARTED arrived on this POST: the server accepted it. *)
  journal_frame_arrived : bool;
      (** A frame with a journal position arrived on this POST, new or already shown. *)
}
(** One POST of the operation. *)

type phase =
  | Looking_up of { failures : int }
      (** The app asked the server whether it knows the operation. *)
  | Streaming of attempt  (** A POST is open or waiting for its delay. *)
  | Signed_out
      (** The server refused the token. The record stays; after sign-in the
          app restores it. *)
  | Ended of ending

(** Why a POST or the lookup brought no answer. The operation waits and
    asks again the same way for each; the screen says which. *)
type interruption =
  | Stream_ended  (** The answer's body ended before the run's end. *)
  | Went_quiet  (** No bytes for the transport's idle limit. *)
  | Unavailable of int
      (** 408, 429 or 5xx, or a lookup 404 that names no operation (the
          server answers so while its Keeper owners start or stop). *)
  | Unreachable of string
      (** No HTTP answer: the connection failed or broke. The transport's
          own words, for the screen; nothing branches on them. *)

(** What [GET /api/v1/keepers/:k/chat/operations/:id] answered. A type of
    its own, so a lookup cannot answer with a frame or a broken stream. *)
type lookup =
  | Known  (** 200. *)
  | Unknown
      (** 404 with the unknown_operation error naming this Keeper and this
          operation. *)
  | No_answer of interruption
  | Token_refused  (** 401. *)
  | Lookup_refused  (** Another 4xx: the server will not say. *)

type input =
  | Frame of Received_frame.t
  | Unrecognized_frame of Received_frame.unrecognized
      (** A frame a newer server added: its position counts as shown, and
          nothing is drawn. *)
  | Malformed_event of Received_frame.stream_error
  | Disconnected of interruption  (** The POST ended without the run's end. *)
  | Unauthorized  (** 401 on the POST. *)
  | Refused
      (** Another 4xx on the POST: sending the same request again gets the
          same answer. *)
  | Looked_up of lookup

type command =
  | Post of { since_seq : int option; after_ms : int }
      (** POST chat/stream with the stored body after the delay; since_seq set
          when not [None]. *)
  | Look_up of { after_ms : int }  (** GET the operation by its request_id after the delay. *)
  | Show of Keeper_chat_wire_t.frame
  | Reload_history
  | Sign_in of after_sign_in
  | End of ending
      (** Delete the record and show how the operation ended. The open POST
          closes, or the one waiting for its delay is dropped: nothing comes
          after [End]. *)

type t = {
  record : record;
  shown : shown;
  phase : phase;
}

val retry_delays_ms : int list
(** The waits before trying again: the first after progress or after one try
    that brought nothing, then one step further for each more such try in a
    row, the last one repeating. The same steps as the TUI reattach
    (lib/masc_tui/app/cmd_executor.ml [chat_reattach_backoff_s]). The TUI
    stops after the fifth; the app keeps the last step, because a person is
    looking at the message. *)

val submit : record -> t * command list
(** A new message: the first POST, without since_seq. The app saves the
    record before it runs the POST. *)

val restore : ?after_sign_in:after_sign_in -> record -> t * command list
(** A record restored from disk starts with a lookup. The running window
    may also have the result of its previous attempt and the frames it
    showed before signing in again. *)

val resume_seq : t -> int
(** since_seq for a resume: the seq of the largest position shown. The
    server replays from that event, that event included, and the shown set
    drops what was shown. With nothing shown, the whole journal comes again. *)

val handle : t -> input -> t * command list
(** Feeds what happened next. Inputs come only from the POST or lookup the
    latest command started; a closed stream's late news would look like the
    open one's, so the runner drops it. *)

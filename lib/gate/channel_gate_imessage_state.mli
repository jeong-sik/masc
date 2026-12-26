(** Channel_gate_imessage_state — iMessage in-process connector state.

    Implements {!Channel_gate_connector.ROWS} so it can be registered at server
    startup via
    [Channel_gate_connector.register_rows (module Channel_gate_imessage_state)].

    The in-process gateway ({!Server_imessage_in_process_gateway}) is the only
    iMessage transport. It reads Messages.app's SQLite store through
    {!Imessage_chat_db} and replies through {!Imessage_applescript}; there is no
    sidecar and no status file. Liveness is a value this module owns, which is
    the whole reason the connector moved in-process — a value cannot be stale,
    cannot sit at a path nobody reads, and cannot outlive the process that set
    it. *)

include Channel_gate_connector.ROWS

val bind_if :
  still:(Channel_gate_binding_store.binding option -> bool) ->
  channel_id:string ->
  keeper_name:string ->
  actor_name:string ->
  (unit, Channel_gate_binding_store.mutation_error) result
(** {!bind} when [still] holds for the channel's row, as
    {!Channel_gate_binding_store.bind} asks it. *)

(** {1 Reply routing} *)

type reply_mode =
  | Self_chat
      (** Replies go to the note-to-self conversation, so a keeper answering a
          group chat does not post into it. The default. *)
  | Source_chat  (** Replies go back to the conversation the message came from. *)

val parse_reply_mode : string -> (reply_mode, string) result
(** Parse [MASC_IMESSAGE_REPLY_MODE]. An unrecognised value is an error, not a
    fallback: a typo that silently routed replies to the wrong conversation
    would be visible only to whoever received them. *)

val reply_mode_to_string : reply_mode -> string

val configured_reply_mode : unit -> (reply_mode, string) result
(** {!parse_reply_mode} of the configured value, or {!Self_chat} when unset.
    Unset and unrecognised are different answers. *)

(** {1 In-process gateway support} *)

type keeper_binding_resolution =
  { keeper_name : string
  ; incoming_channel_id : string
  ; bound_channel_id : string
  }

val resolve_keeper_for_channel_result :
  channel_id:string ->
  ( keeper_binding_resolution option
    , Channel_gate_binding_store.binding_store_error )
    result
(** Resolve the keeper bound to [channel_id]. A store read failure stays
    distinct from an unbound conversation. *)

(** Liveness, published by the gateway's poll fiber. Closed sum. *)
type poll_state =
  | Not_started  (** The fiber has not completed a poll yet. *)
  | Polling  (** The most recent poll read chat.db. *)
  | Degraded of string  (** The most recent poll failed; carries the reason. *)

val record_poll_ok : cursor_rowid:int -> unit
(** Called after each successful poll. Publishes liveness and the cursor that
    {!status_json} reports. This setter and those below call
    [Gate_connector_announce.changed] when the value they publish changes,
    except the cursor, which moves with every poll. *)

val record_poll_error : string -> unit
(** Called when a poll fails. The connector reports itself disconnected with
    this reason rather than staying quietly "connected". *)

val record_not_started : unit -> unit
(** Reset poll liveness back to {!Not_started} when the gateway fiber stops
    cleanly on hot-disable or hot-reload. *)

val record_self_chat_look : (string option, string) result -> unit
(** Publishes what a look into chat.db for the note-to-self conversation found:
    its handle, that there is none, or why the look failed. A handle that was
    found stays when a later look fails. *)

val forget_self_chat : unit -> unit
(** Nobody has looked yet. The gateway calls this as it starts, right before
    its first look, so a handle found in another chat.db takes no reply. A start
    that is refused before that look keeps the handle that was found. *)

val record_startup_error : string -> unit
val clear_startup_error : unit -> unit
(** Record/clear a fail-closed gateway bootstrap error, so an unusable
    configuration does not present as an ordinary disconnected connector. *)

(** {1 Outbound} *)

val reply_target : chat_guid:string option -> (string, string) result
(** The Messages.app chat a reply is addressed to, given the conversation the
    message arrived on. In {!Self_chat} mode that is the note-to-self
    conversation, configured or found; in {!Source_chat} mode it is [chat_guid].
    Returns an error when the configured mode has no target, so a reply is
    refused rather than sent to whichever conversation happens to be at hand. *)

val send_message :
  ?timeout_sec:float -> chat_guid:string -> content:string -> unit
  -> (unit, Imessage_applescript.error) result
(** Send one reply through Messages.app. *)

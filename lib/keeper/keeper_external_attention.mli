(** Keeper_external_attention — durable, connector-neutral attention lifecycle.

    This store records external attention before keeper dispatch. Adapter
    policy decides which platform events become attention; this module only
    persists the typed surface/conversation coordinates and folds lifecycle
    events into a pending projection.

    Stored at:
    [<base_path>/.masc/external_attention/<sanitized-keeper>.jsonl]. *)

(** {1 Coordinates} *)

(** Re-export of the shared surface vocabulary; see
    {!Surface_ref}. *)
type surface_ref = Surface_ref.t =
  | Dashboard of { session_id : string option }
  | Discord of {
      guild_id : string option;
      channel_id : string;
      channel_name : string option;
      parent_channel_id : string option;
      thread_id : string option;
    }
  | Slack of {
      team_id : string option;
      channel_id : string;
      channel_name : string option;
          (** What the room is called, where the workspace let us ask. The id
              is the identity and stays; the name is for the reader, who has
              no way to tell [C09TK9L4DV4] from [C09TK9L4DV5]. *)
      thread_ts : string option;
    }
  | Webhook of { source : string; event_id : string }
  | Agent
  | Broadcast
  | Gate of { label : string; address : (string * string) list }

type conversation_ref = {
  conversation_id : string;
  surface : surface_ref;
}

type external_message_ref = {
  surface : surface_ref;
  message_id : string;
  reply_to_message_id : string option;
}

(** {1 Attention event model} *)

type urgency =
  | Mention
  | Direct_message
  | Ambient
  | System

type account_evidence =
  | Account_without_original_proof of Connector_account_ref.t
  | Account_of_original_message of Connector_account_ref.t
  (** The gateway confirmed this is a user-authored original message. *)

type actor = {
  actor_id : string option;
  display_name : string option;
  authority : Keeper_chat_store.speaker_authority;
  account : account_evidence option;
  (** When present, the account and original message must agree with the
      recorded actor and conversation surface. Older rows can carry an
      account reference without proving authorship of the original message. *)
}

type attachment = private {
  file_id : string option;
      (** An opaque service ID eligible for lookup, when supplied on the
          original message. Older rows and display-only files have none. *)
  name : string option;  (** [None] when the service gave the file no name. *)
  media_type : string option;
  bytes : int option;
}
(** A file that came with the message, as the gateway saw it. Its bytes and
    download address are not kept here. *)

val attachment : name:string option -> media_type:string option -> bytes:int option -> attachment
(** A size below zero is not a size: it is kept as unknown, so every stored
    file reads back. *)

val with_file_id : string -> attachment -> attachment
(** Preserve the ID of the original file across a gateway retry. *)

type item = {
  event_id : string;
  dedupe_key : string;
  keeper_name : string;
  conversation : conversation_ref;
  external_message : external_message_ref option;
  source_label : string;
  actor : actor;
  urgency : urgency;
  content_preview : string;
  content_ref : string option;
  received_at : float;
  metadata : (string * string) list;
  attachments : attachment list option;
      (** The files of the message. [None] for an item recorded before the
          gateway listed them, distinct from a message with none. *)
}

val original_message_account : item -> Connector_account_ref.t option
(** Account that this observation can supply as original-message evidence. *)

val original_message_scope : item -> Connector_memory_scope.t option
(** Personal Memory scope proven by the original item. Verification requires
    a canonical message ID. Unattested authors or incomplete addresses do not
    qualify. *)

(** What the store records: an external message arrived and this is what it
    was. Whether a Keeper still owes it an answer is not here. Since #34662 the
    event queue's pending entry does not answer it either: a completed turn
    consumes the entry whether or not it replied. No store answers it, and
    none is meant to: two stores answering one question is how they came to
    disagree. *)
type event = Recorded of item

val event_id_of_dedupe_key : string -> string
val discord_message_dedupe_key : conversation_id:string -> message_id:string -> string

(** {1 Labels and JSON codecs} *)

val urgency_to_string : urgency -> string

val surface_ref_to_json : surface_ref -> Yojson.Safe.t
val surface_ref_of_json : Yojson.Safe.t -> (surface_ref, string) result

val conversation_ref_to_json : conversation_ref -> Yojson.Safe.t
val conversation_ref_of_json : Yojson.Safe.t -> (conversation_ref, string) result

val external_message_ref_to_json : external_message_ref -> Yojson.Safe.t

val external_message_ref_of_json :
  Yojson.Safe.t -> (external_message_ref, string) result

val item_to_json : item -> Yojson.Safe.t
val item_of_json : Yojson.Safe.t -> (item, string) result

val event_to_json : event -> Yojson.Safe.t
val event_of_json : Yojson.Safe.t -> (event, string) result

(** {1 Store operations} *)

type record_result =
  [ `Recorded
  | `Duplicate of item
  | `Error of string
  ]

val dedup_window_bytes : int
(** Size of the recent-tail window [record] scans for duplicate
    [event_id]s. The scan starts at the beginning of the row crossing this
    window, if any, and does not include earlier rows. Exposed for tests that
    need to size input past the window. *)

val record :
  ?slack_activity_team_id:string -> ?activity_text:string -> ?authored_text:string ->
  base_path:string -> item ->
  record_result
(** [slack_activity_team_id] labels the Slack activity receipt. If omitted,
    the activity uses the item's workspace when known. [activity_text] is the
    message as written, before the gateway added a line per file for the
    Keeper; it defaults to [content_preview]. The item's routing identity and
    text are stored as received; its files' names and media types are masked
    with the Keeper's secrets. Its metadata also keeps a workspace that
    differs from the item's, and [activity_text] masked with the Keeper's
    secrets when that differs from [content_preview], for
    {!activity_channel} and {!activity_text}. When supplied, [authored_text]
    is the text before display-only material is added. Its redacted
    mention IDs are recorded once for the original event.

    Appends [Recorded item] unless [event_id] already appears within the
    last {!dedup_window_bytes} of the log or in the one row crossing its
    start. The scan and append share one admission lock with strict readers.
    A new item's persisted [received_at]
    is sampled under that lock, replacing the caller's ingress timestamp;
    duplicate admission preserves the stored item and samples no new time.
    An event outside the bounded window can be appended again.
    Use {!record_original} when the observation drives a delivery. *)

val record_original :
  ?slack_activity_team_id:string -> ?activity_text:string -> ?authored_text:string ->
  base_path:string -> item -> ([ `Recorded of item | `Duplicate of item ], string) result
(** Find the earliest event with this ID or append the new observation in
    one locked transaction. The complete log must decode. A damaged row or
    unfinished tail blocks admission. Sync the existing row on replay and
    return the stored observation including the original routing facts. *)

val confirm_original :
  base_path:string -> keeper_name:string -> event_id:string -> (item option, string) result
(** Sync and return the first observation, if any, without adding an event.
    For replays whose current payload would be a control or empty input. *)

val activity_channel : item -> External_activity.channel option
(** The server or workspace {!record} gave the item's activity row. A reader
    compares it with a row to tell that the row is this item's. [None] for a
    surface without an activity row. *)

val authored_mentions : item -> Keeper_identity.Keeper_id.t list
(** The original writer's mentions, excluding generated captions and files.
    Older rows without a decision supply no additional mentions. *)

val activity_text : item -> string
(** The message as the timeline may start from: masked with the secrets the
    Keeper had when it arrived, and, for an item that lists its files,
    without the file lines the gateway added. An item recorded before files
    were listed reads with those lines. A secret replaced since then is no longer known to the
    redaction, so the text as received would show it. Secrets added later
    still have to be masked by the reader. *)

val attention_path : base_path:string -> keeper_name:string -> string

val load_events : base_path:string -> keeper_name:string -> event list
(** Best-effort public projection. Complete rows before an incomplete final
    fragment remain visible; malformed complete rows and store failures return
    the empty list as before. Durable cursor consumers use
    {!load_events_result}. *)

val load_recent_events : base_path:string -> keeper_name:string -> event list
(** Best-effort projection bounded to the recent {!dedup_window_bytes} tail
    window (including the row crossing its start). Complete rows before an
    incomplete final fragment remain visible; malformed rows and store failures
    log a warning and return [[]]. *)

val slack_attention_user_ids : channel_id:string -> event list -> string list
(** Valid Slack user ids ([U...]/[W...]) observed as human speakers
    ([External] or [Owner]) or inline [<@U...>] / [<@W...>] mentions in
    recorded attention events for [channel_id], sorted and deduplicated. *)

type malformed_line_error =
  | Json_syntax_error of string
  | Invalid_payload of string

type read_error =
  | Malformed_line of
      { path : string
      ; line_no : int
      ; cause : malformed_line_error
      }
  | Incomplete_tail of
      { path : string
      ; rows_end : int
      ; end_offset : int
      }
  | Non_regular_file of
      { path : string
      ; kind : Unix.file_kind
      ; cleanup_failure : Fs_compat.private_jsonl_operation_failure option
      }
  | Io_failed of
      { path : string
      ; cause : exn
      }
  | Settlement_failed of
      { path : string
      ; primary_cause : exn option
      ; cleanup_failure : Fs_compat.private_jsonl_operation_failure
      }

val read_error_to_string : read_error -> string

val load_events_result :
  base_path:string -> keeper_name:string -> (event list, read_error) result
(** Fail-closed whole-log reader for durable consumers. A final fragment
    without its newline is {!Incomplete_tail}; complete rows before it are not
    returned as a successful snapshot. *)

val recorded_items_by_event_ids :
  base_path:string -> keeper_name:string -> event_ids:string list ->
  ((string * item) list, read_error) result
(** One-scan batch counterpart to [load_events_result] +
    per-id [Recorded] lookup: loads the event log exactly once, then
    preserves whole-log read failures and resolves every id in [event_ids]
    against that one in-memory load
    (first [Recorded] match per id, same semantics as looking each id up
    individually). An id with no [Recorded] entry is simply absent from
    the result; the returned pairs preserve [event_ids]' order. Calling
    [load_events] once per id here is the same O(file)-per-call trap the
    [dedup_window_bytes] comment above documents for [record]'s dedup
    scan — this is the read-side counterpart, for the turn-batched
    Connector_attention intake (N companions must not cost N full-file
    reads). *)

val recent_recorded_item :
  base_path:string -> keeper_name:string -> event_id:string -> (item option, string) result
(** Read within the same byte window as ingress duplicate detection. An item
    outside the window supplies no proof to the hot request path. *)

val store_read_error : base_path:string -> keeper_name:string -> string option
(** [Some detail] when the store exists and this build cannot decode it, [None]
    otherwise. A log that will not parse is the Keeper's own evidence failing,
    which no other surface reports; the operator inventory raises a row on it.
    Reading is all-or-nothing by line, so one bad row fails the whole load. *)

val store_read_errors :
  base_path:string -> string list -> (string * string option) list
(** Check stores in input order, preserving duplicate names. Every file is
    read under the same lock as {!store_read_error}. A successful syntax and
    event validation may be reused only after checking the contents of
    the previous complete prefix. Appended rows keep their file line numbers.
    Errors, incomplete tails and transaction failures are always checked
    again. Multi-store scans check cancellation between stores and decoded
    rows. Single-store calls use {!store_read_error} directly. *)

module For_testing : sig
  val record_with_clock : now:(unit -> float) -> base_path:string -> item -> record_result
end

val dirname : string
(** The directory external attention sits in below [<base>/.masc]. *)

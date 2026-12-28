(** Keeper_chat_reply_draft — what a streaming connector shows while a run is
    live, and what it leaves in the channel when the run ends.

    One Keeper run can hold several provider responses: in a tool loop the
    model writes, calls a tool, and writes again in the next response. The
    text before a tool call is narration on the way to the answer. The server
    already names the answer: {!Keeper_chat_events.Reply_details} carries the
    turn's reply and outcome. Telegram and iMessage send only that reply
    ({!Keeper_chat_run_signal.visible_text}). {!Keeper_chat_discord} streams,
    so it also needs a live preview; this module keeps the preview and,
    through {!Keeper_chat_blocks.connector_projection}, the answer or status
    a streaming connector leaves. {!Keeper_chat_slack} streams text and
    tool cards. Slack streams only append, so the adapter stops and deletes
    a stream holding retired text and carries its cards to the next one.

    The preview is the text of the provider response that is still open.
    Text of a new response replaces it. A tool call start means the open
    response turned into a tool call, so its text leaves the preview. Both are
    read from event kinds and response tags, never from the text itself.

    On Discord the narration is visible until its tool call starts. That
    cost buys a reply that fills in as it streams
    (docs/rfc/RFC-a-connector-reply-is-the-turns-answer.md). *)

type t

val empty : t
(** The state at [Run_started]. *)

val append_text : t -> response:Keeper_chat_events.text_response -> string -> t
(** One admitted [Text_delta]. Text of the open response is extended; text
    of any other response opens a new preview in its place. *)

val tool_call_started : t -> t
(** [Tool_call_start] or [Native_tool_start]: the open response turned into a
    tool call, and its text is no longer previewed. *)

val attempt_restarted : t -> t
(** [Agent_core_runtime_attempt_started]: the retired attempt's text is no
    longer previewed. A settled final is kept without its retired media. *)

val settle : t -> Keeper_chat_events.reply_details -> t
(** [Reply_details]: the server's decision for this turn. *)

val preview : t -> string
(** The open response's text, or [""] when no response is open. *)

val stable_prefix : string -> string
(** Text up to and including the last ASCII whitespace delimiter. *)

val stable_preview : t -> string
(** The completed words of the live draft. If a delimiter belongs to a
    grapheme that continues into the open word, the whole grapheme waits.
    The open word is never concatenated or scanned again to find its start. *)

val preview_response : t -> Keeper_chat_events.text_response option
(** Owner of the open preview. [None] after a tool call or attempt restart
    until the next admitted text. *)

type delivery = private
  { projection : Keeper_chat_blocks.connector_projection option
        (** What the run came to: the server's projection of the reply that
            {!settle} named. Without one, text that the server wrote itself
            ([Server_text]) and that is still open is the reply: the server
            writes such text only as a terminal message, as when a run ends
            needing reconciliation. Otherwise [None]: the run ended without an
            answer, such as a cancelled stream. *)
  ; shown : Keeper_chat_blocks.connector_projection option
        (** What the channel is given of it. A reviewer releases answers, so
            in a [reviewed] reply only a [projection] with an [answer_turn] is
            shown: a status, what the Keeper said before it stopped for an
            approval and text the server wrote stay with the operator. *)
  ; selected_response : Keeper_chat_events.text_response option
        (** The owner of the streamed text that became the reply. The terminal
            scope picks the open provider response, including its generation.
            [None] for a status, a silent turn or a reply with no matching
            stream. *)
  ; prefix_response : Keeper_chat_events.text_response option
        (** The same, and also the open provider response pinned at an unscoped
            settlement, while it is still current. An append-only surface
            compares the exact wire prefix before it reuses that text. This
            never authorizes a different response or a partial server
            replay. *)
  ; answer_turn : Ids.Turn_ref.t option
        (** The turn whose answer text [projection] is. [None] for a status,
            for what the Keeper said before it stopped for an approval, for a
            turn without an answer, and for text the server wrote without
            {!settle}. *)
  ; media : Connector_laws.media_disposition
  }

val delivery : reviewed:bool -> t -> delivery
(** The complete decision at [Run_finished]. An unsettled server reply carries
    no files and no turn rating. A settled checkpoint or approval wait includes
    the files that the run produced, and a restart retires them. Only nonblank
    text can own a response. *)

(** A run can retry, replace a stream or change provider responses many
    times. Only its first acknowledged text preview contributes a sample.
    A pacing attempt, a card, a terminal answer or an uncertain write
    cannot confirm a preview. The timer belongs to one adapter. *)
module First_preview : sig
  type t
  val create : [ `Slack | `Discord ] -> t
  val run_started : t -> unit
  val acknowledged : t -> unit
end

(** One stream's write budget. Clock readings and provider instructions
    enter at the edge. A local batching interval can only skip previews. *)
module Pacing : sig
  type t
  type decision = Send | Merge | Wait of float
  val create : ?now:(unit -> float) -> unit -> t
  val sent : t -> unit
  val restart : t -> unit
  (** Clear the previous draft's local interval, preserving any Retry-After. *)

  val defer : t -> seconds:float -> unit
  val remaining : t -> float
  val plan : t -> Connector_laws.write_intent -> decision
end

(** Keeper_chat_reply_draft — what a streaming connector shows while a run is
    live, and what it leaves in the channel when the run ends.

    One Keeper run can hold several provider responses: in a tool loop the
    model writes, calls a tool, and writes again in the next response. The
    text before a tool call is narration on the way to the answer. The server
    already names the answer: {!Keeper_chat_events.Reply_details} carries the
    turn's reply and outcome. Telegram and iMessage send only a visible reply
    ({!Keeper_chat_run_signal.visible_text}). {!Keeper_chat_discord} streams,
    so it also needs a live preview; this module keeps the preview and,
    through {!Keeper_chat_blocks.connector_projection}, the answer or status
    a streaming connector leaves. {!Keeper_chat_slack} shows tool cards while
    the run is live and only the answer it leaves: a Slack stream only
    appends, so narration it showed could not be taken back.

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
    longer previewed. A settled final is kept. *)

val settle : t -> Keeper_chat_events.reply_details -> t
(** [Reply_details]: the server's decision for this turn. *)

val preview : t -> string
(** The open response's text, or [""] when no response is open. *)

val final : t -> Keeper_chat_blocks.connector_projection option
(** What the channel keeps when the run finishes.

    After {!settle}, the server's projection of that reply. Before it, text
    the server wrote itself ([Server_text]) that is still open is
    the reply: the server writes such text only as a terminal message, as
    when a run ends needing reconciliation. Otherwise [None]: the run ended
    without an answer, such as a cancelled stream. *)

val answer_turn : t -> Ids.Turn_ref.t option
(** The turn whose answer text {!final} leaves. [None] for a status, a turn
    without an answer, and text the server wrote without {!settle}. *)

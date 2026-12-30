(** Keeper_continuation_channel — the connector/channel a wake or approval
    should continue the conversation on.

    Captured at submission time (approval create, mention intake) and carried
    through the wake payload so a resumed keeper replies where the
    conversation started instead of proceeding on its own state.

    [Unrouted] is the fail-closed value: when the originating connector cannot
    be determined it is represented explicitly rather than defaulting to a
    convenience channel. The variant is closed and matches are exhaustive so a
    new connector forces a compile error at every routing site.

    This module is a pure data type. It lives below the main [masc] library, so
    connector constructors carry the lossless coordinate fields used by
    [Surface_ref] without depending on that higher-level module. *)

type t = private
  | Dashboard of { thread_id : string }
  | Discord of {
      guild_id : string option;
      channel_id : string;
      parent_channel_id : string option;
      thread_id : string option;
      reply_to_message_id : string option;
      user_id : string;
    }
  | Slack of {
      team_id : string option;
      channel_id : string;
      thread_ts : string option;
      user_id : string;
      sender_team_id : string option;
          (** The workspace of the person who wrote, as the event names it.
              With [user_id] it is the Slack account a link names
              ({!Slack_sender_access}), so a turn of a Person Keeper finds
              its speaker from it when it starts. In a Slack Connect channel
              it is not [team_id]. [None] when the event named none: such a
              message is never taken for a linked person. *)
      direct_messages_team_id : string option;
          (** The workspace of the DM this message came from: the Keeper's
              own app received it (RFC a-keeper-has-its-own-slack-app §3.8).
              [None] for a channel message. *)
      registration : string option;
          (** Internal reference to this Keeper's original app and owner
              registration. An invited writer also needs the original
              grant. Never infer a missing reference from live state. *)
    }
  | Telegram of {
      bot_user_id : int64;
      chat_id : int64;
      direct_messages_topic_id : int64 option;
      message_thread_id : int option;
      reply_to_message_id : int option;
      user_id : int64;
    }
  | Imessage of {
      chat_identifier : string;
      chat_guid : string option;
      user_id : string;
    }
  | Gate of {
      channel : string;
      workspace_id : string option;
      conversation_id : string option;
      user_id : string;
    }
  | Keeper of { keeper_name : string }
  | Unrouted of { reason : string }

val dashboard : thread_id:string -> (t, string) result

(** [keeper ~keeper_name] routes the continuation to another Keeper's own
    event queue. A Keeper that submits work on behalf of a person keeps the
    person's channel; a Keeper that submits work for itself is the reader of
    the reply, and this names it. Without this destination such a reply is
    addressed to a screen instead of to the Keeper waiting for it. *)
val keeper : keeper_name:string -> (t, string) result

val discord :
  guild_id:string option ->
  channel_id:string ->
  parent_channel_id:string option ->
  thread_id:string option ->
  ?reply_to_message_id:string ->
  user_id:string ->
  unit ->
  (t, string) result

(** [discord_thread_parent channel ~parent_channel_id] preserves a Discord
    continuation's concrete channel and marks it as a thread whose parent is
    [parent_channel_id]. Other connector continuations are unchanged. *)
val discord_thread_parent : t -> parent_channel_id:string -> t

val slack :
  sender_team_id:string option ->
  team_id:string option ->
  channel_id:string ->
  thread_ts:string option ->
  user_id:string ->
  (t, string) result
(** A Slack channel message the Keeper's own app received. *)

val slack_direct_message :
  sender_team_id:string option ->
  direct_messages_team_id:string ->
  team_id:string option ->
  channel_id:string ->
  thread_ts:string option ->
  user_id:string ->
  (t, string) result
(** A Slack direct message in workspace [direct_messages_team_id] that the
    Keeper's own app received. *)

val with_slack_registration : t -> string -> (t, string) result
(** Bind a newly received Slack route to the verified registration from
    admission. Checks the canonical record reference, not its authority.
    Repeating that reference is idempotent. A different reference and a
    non-Slack route are rejected. *)

val telegram :
  bot_user_id:int64 -> chat_id:int64 -> message_thread_id:int option -> direct_messages_topic_id:int64 option ->
  reply_to_message_id:int option -> user_id:int64 -> (t, string) result
(** Native bot/chat/topic/reply coordinates. Bot identity is checked again at
    send time so a credential for a different bot cannot deliver this route. *)

(** [imessage] routes a continuation back to a Messages.app conversation.
    [chat_identifier] is the conversation and the binding key, so it is
    required. [chat_guid] is the handle a reply is addressed to and is optional
    because the connector's default reply mode answers in the note-to-self
    conversation, whose handle it resolves for itself. Closes the gap that made
    an iMessage-originated keeper resume as [Unrouted] (#24497). *)
val imessage :
  chat_identifier:string ->
  chat_guid:string option ->
  user_id:string ->
  (t, string) result

(** [gate] is the route of a stored operation whose message came in under a
    generic gate channel label, with its external [user_id]. Nothing writes a
    new one; {!of_yojson} reads the old ones. *)
val gate :
  channel:string ->
  workspace_id:string option ->
  conversation_id:string option ->
  user_id:string ->
  (t, string) result

(** [unrouted reason] is the fail-closed channel carrying a diagnostic
    [reason] explaining why no connector could be determined. It raises
    [Invalid_argument] for a blank diagnostic. Every constructor therefore
    admits only values replayable by {!of_yojson}. *)
val unrouted : string -> t

(** [is_routable t] is [false] only for [Unrouted]; a routable channel has a
    concrete reply destination. *)
val is_routable : t -> bool

(** [has_own_turn t] is [true] for a conversation whose rows get a turn of that
    conversation alone: a Slack or Discord one (RFC
    a-keeper-asks-in-discord-and-edits-its-own-post D1). Such a turn can name
    the conversation and speak there. A row of any other channel shares a turn
    with work that has none. Intake partitions by it, a question records only
    such a conversation as where its answer goes, and a fallback grant lookup
    stays out of such a turn, so the three agree. The decision of an approval
    gets a turn of the conversation where its call was asked, of any kind
    ({!Keeper_scheduling_laws.Turn_rows}). *)
val has_own_turn : t -> bool

(** [is_lane_of ~keeper_name t] is [true] for the channel of [keeper_name]
    itself, where a turn without a conversation runs. *)
val is_lane_of : keeper_name:string -> t -> bool

(** The connector named by a stored channel word, decoded once. [kind_label]
    above names a full route [t]; this names only the connector word, for
    the places that carried that word as a bare string beside a typed route
    and re-compared spellings at every use site. *)
type kind =
  | Kind_dashboard
  | Kind_discord
  | Kind_slack
  | Kind_telegram
  | Kind_imessage
  | Kind_keeper
  | Kind_gate_label of string
  | Kind_blank

val kind_of_channel_word : string -> kind
(** Trim then match case-insensitively: the known connector words decode to
    their constructor, any other non-blank word is a gate label carried
    verbatim (trimmed), and blank is [Kind_blank]. Total so a gate label
    needs no error arm; match exhaustively instead of comparing spellings. *)

val channel_word_of_kind : kind -> string
(** The stored spelling of a [kind]: the connector word, the gate label
    itself, or [""] for [Kind_blank]. Inverse of {!kind_of_channel_word}
    on every word the producers emit. *)

(** [kind_label t] is a stable lowercase tag for metrics / observability:
    ["dashboard"] | ["discord"] | ["slack"] | ["telegram"] | ["imessage"] | ["gate"] | ["keeper"] | ["unrouted"]. *)
val kind_label : t -> string

(** [describe t] is a human-readable one-line summary for logs. *)
val describe : t -> string

(** [slack_sender_team_id t] is the workspace of the person who wrote a Slack
    message ([sender_team_id]); [None] when the event named none and for every
    other channel. A chat row keeps it so a later read can find the writer's
    link or grant. *)
val slack_sender_team_id : t -> string option

(** Compare all stored coordinates, including the registration or the reason
    there is no route. Use for checking a stored request across a lock release.
    Delivery and replay require {!same_route}. *)
val same_record : t -> t -> bool

(** [same_route a b] is [true] when two channels denote the same reply
    destination, used to coalesce continuations without losing routing. Two
    [Unrouted] values are never the same route (an unroutable value has no
    destination to share). *)
val same_route : t -> t -> bool

type slack_location
val slack_location : t -> slack_location option
(** Workspace, channel, thread and DM binding, independent of admission.
    Use only for scheduling. Batching still requires [same_conversation]. *)

(** [same_conversation a b] is [true] when two channels identify the same
    connector conversation for stimulus-batching purposes: same
    channel/thread location, regardless of which specific message a reply
    would target. A Slack thread belongs to its workspace, channel and
    DM binding and admission reference. A message outside the thread stays outside. Discord's
    [reply_to_message_id] is per message within a channel. Different authors
    can share a conversation. [Unrouted] never matches. *)
val same_conversation : t -> t -> bool

val receives_delivery_notice : failed:t -> incoming:t -> external_message_id:string option -> bool
(** An incoming message can hear about a missing reply in its conversation.
    A new top-level message in the same Slack DM can also hear about a
    failure in an earlier thread. This does not authorize delivery or batching. *)

(** Lossless internal encoding for persistent records and trusted transport.
    Includes the Slack registration. Use {!public_yojson} for display. *)
val to_yojson : t -> Yojson.Safe.t

(** Channel coordinates for prompts, tools and public APIs. The internal
    registration is omitted. This projection cannot restore authority. *)
val public_yojson : t -> Yojson.Safe.t

(** [public_yojson_at path record] applies the display projection to an
    already encoded channel at the given object field path. Leaves the
    other fields and their order intact. Never use this for replay. *)
val public_yojson_at : string list -> Yojson.Safe.t -> Yojson.Safe.t

(** [of_yojson json] parses a tagged object produced by {!to_yojson}. A
    missing or unknown ["kind"], a missing or blank required field, or a
    blank/non-string connector coordinate is an [Error]. Only absent or null
    optional coordinates become [None]; there are no field aliases or
    permissive defaults. *)
val of_yojson : Yojson.Safe.t -> (t, string) result

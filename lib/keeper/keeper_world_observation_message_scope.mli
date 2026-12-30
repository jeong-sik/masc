(** Message-scope helpers for keeper world observation. *)

open Keeper_meta_contract

val message_feed_targets : keeper_meta -> string list
(** The names this Keeper answers to, as canonical ids:
    {!Keeper_lane_mentions.effective_target_ids} of its effective settings. *)

val self_ids : keeper_meta -> Keeper_identity.Keeper_id.t list
(** The keeper's own identities, minted from [meta.name] and
    [meta.agent_name] at the parse boundary.  Usually a
    single canonical id; at most two. *)

val is_self_author
  :  self_ids:Keeper_identity.Keeper_id.t list
  -> string
  -> bool
(** [is_self_author ~self_ids author] mints [author]'s id and compares
    with {!Keeper_identity.Keeper_id.equal} — the single source of truth
    for "is this author one of us?". *)

type pending_kind =
  | Mention
  | Scope

type pending_message = {
  message_id : string;
  writers : Outside_text_writer.identity list;
      (** Who wrote the row ({!Keeper_surface_read.user_line_writers}). *)
  sent_by : Keeper_identity.Keeper_id.t option;
      (** The Keeper that sent it ({!Keeper_surface_read.sending_keeper}). *)
  speaker : string;
  content : string;
  kind : pending_kind;
  skipped_before : int;
      (** Rows left out just before this one: a person's Keeper is shown only the
          newest of what others wrote. Acknowledging this row passes them, so
          the prompt says how many there were. *)
}
(** One unacknowledged lane row. Stable [message_id] is the exact durable
    acknowledgement cursor; list order is persisted source order. The rendered
    row names [message_id], so a resumed session that compares rows by their
    bytes tells two mentions with the same text apart. *)

type fleet_message = {
  fleet_message_id : string;
  fleet_speaker : string;
  fleet_content : string;
}
(** One keeper broadcast projected into this keeper's transcript.
    [fleet_message_id] is the source {!Keeper_chat_store.chat_message} id. The
    layer carries no acknowledgement cursor, but the rendered row names the id:
    a resumed session compares rows by their bytes, and two broadcasts with the
    same speaker and text are two rows. List order is persisted source order. *)

val pairs_of_kind : pending_kind -> pending_message list -> (string * string) list
val has_kind : pending_kind -> pending_message list -> bool

type statement = Quoted | Before_approval
(** A quote on any channel can precede an approval wait. Neither case
    establishes an action's outcome or the current gate state. *)

type assistant_line =
  | Own_line of statement  (** The Keeper's own reply or post. *)
  | Operator_reply of Outside_text_writer.identity
      (** A reply an operator wrote and sent on the Keeper's Discord account
          (its delivery key is [Operator_reply]), with who wrote it. The
          line's speaker column is ["operator"]. *)

type direct_line_role =
  | User of Outside_text_writer.identity list
      (** Who wrote the line ({!Keeper_surface_read.user_line_writers}). *)
  | Assistant of assistant_line
  | Previous_dashboard_user of Outside_text_writer.identity list
  | Previous_dashboard_assistant of statement
     (** Earlier quotes kept separately from the latest lines. *)
  | Tool_call (** One name or an ordered sequence from a single delivery. *)
  | Delegation_receipt (** A tool call with a verified lookup key. *)
(** closed-sum role for a direct-conversation line, replacing the
    former [role_label : string]. The renderer derives the display label from
    this via {!direct_line_role_to_label}; no consumer re-derives semantics
    from a free string. *)

val direct_line_role_to_label : direct_line_role -> string
(** The display role distinguishes older dashboard quotes from the recent
    lines. Tool calls and delegation receipts share the tool role. *)

type recent_direct_line = {
  role : direct_line_role;
  speaker_label : string option;
  content : string;
}
(** Bounded transcript line for direct-chat continuity. Tool rows carry
    the name and, when verified, a dashboard delegate's lookup identity.
    Assistant transport failures are omitted because
    they are server failures, not keeper utterances. Assistant rows carrying
    synthesized voice audio are also omitted from this prompt context so the
    keeper does not quote its own spoken output back into the next turn. *)

(** How many lines a transcript preview keeps. *)
val default_recent_direct_limit : int

(** One preview line of [text]: sanitized UTF-8, line breaks collapsed to
    spaces, cut at the preview byte limit with ["..."] marking the cut. *)
val preview_text : string -> string

(** What a preview calls the speaker of a line: the recorded speaker name,
    else the surface's lane label, else ["someone"]. *)
val speaker_display : Keeper_chat_store.chat_message -> string

(** The newest [limit] lines of the transcript, oldest first. Contiguous
    tool slots with verified identities in the same delivery and turn
    share a line up to the preview byte limit, except delegations. Passive
    rows, copies of addressed broadcasts and accepted user rows supplied
    in [current_input] are excluded before applying the limit. *)
val recent_direct_conversation_of_messages
  :  ?current_input:Keeper_invocation_contract.direct_message
  -> ?limit:int
  -> Keeper_chat_store.chat_message list
  -> recent_direct_line list

(** The same lines of the stored chat, of the running conversation only
    ({!Keeper_session_record.holds_row}): the chat keeps the rows of the ones
    a clear ended. After selecting those lines, look up their dashboard
    delegate calls by execution id and exact turn in one index read.
    A later completed turn can attest to receipt of a completion notice.
    Missing or ambiguous admissions leave the tool name alone. For a
    [current_input] present in the preview, the previous dashboard question
    and its single answer can precede those [limit] lines. Only missing
    lines from the same recorded person and lane qualify. The scan stops
    at the preceding dashboard input or the start of this conversation.
    An unreadable row separates tool sequences and precludes any
    further search for the preceding exchange.
    No lines when the chat or session record cannot be read. *)
val collect_recent_direct_conversation
  :  ?current_input:Keeper_invocation_contract.direct_message
  -> ?limit:int
  -> config:Workspace.config
  -> meta:keeper_meta
  -> unit
  -> recent_direct_line list

val render_recent_direct_conversation_context
  :  recent_direct_line list
  -> string

val writers : recent_direct_line list -> Outside_text_writer.identity list
(** Whose words the lines put in front of the model, through
    {!Outside_text_laws.entry_writers}: each user line's writers and each
    operator reply's writer ([Embedded]). The Keeper's own lines and tool names
    add none: what this conversation wrote holds only writers the record
    has, and {!collect_recent_direct_conversation} gives no line of an earlier
    one. *)

(** The lines of [messages], in file order, that this Keeper owes an answer: the
    ones in a lane after the row [ack_id] names, all of them when no row has
    that id. A line is answered by a later assistant utterance with the same
    typed [turn_ref] or the same typed delivery key. An unrelated assistant row
    and a transport-failure row never clear input. A passive row is never in a
    lane. A history clear answers no line, so the ones from before it are still
    owed. *)
val pending_messages_of_messages
  :  ?ack_id:string
  -> targets:string list
  -> Keeper_chat_store.chat_message list
  -> pending_message list

val pending_writers : pending_message list -> Outside_text_writer.identity list
(** Whose words the lines put in front of the model, through
    {!Outside_text_laws.entry_writers}: each line's writers ([Embedded]),
    {!Outside_text_laws.Unknown_writer} for one whose row names nobody. *)

(** Whether the Keeper of [meta] still owes the stored row [message_id] an
    answer, by the same reading. [Error] when its transcript was not read. *)
val owes
  :  base_dir:string
  -> meta:keeper_meta
  -> message_id:string
  -> (bool, string) result

(** [fleet_messages_of_messages ~limit messages] returns the newest
    [limit] keeper broadcasts projected into this transcript, in arrival order.
    Only unaddressed [Surface_ref.Broadcast] or [Surface_ref.Agent] rows
    outside the reactive lanes qualify, so the answer is the same whoever reads
    them. An addressed broadcast can enter its recipient's pending messages but
    never the fleet layer. [limit <= 0] returns
    the empty list. No watermark: unlike the lanes this is standing context,
    and lane acknowledgement only advances on autonomous turns. Pure. *)
val fleet_messages_of_messages
  :  limit:int
  -> Keeper_chat_store.chat_message list
  -> fleet_message list

(** Both layers of the Keeper's stored transcript, in one read from its last row
    back. The first call for a transcript goes to the acknowledged row, or to
    the first row when none was acknowledged, and past it until it has
    [fleet_limit] fleet rows. What it found is kept in memory, and a later call
    reads only the rows added since, unless the question changed: other
    targets, a larger [fleet_limit], another redaction policy, or an
    acknowledged row that is neither the earlier one nor a line then owed.

    On a Keeper that a person owns, [fleet_limit] also bounds the mentions, and
    a mention or a fleet row comes in as one preview line: other people write
    them, and the turn that reads them runs on the owner's Runtime. *)
val collect_message_scope_and_fleet
  :  config:Workspace.config
  -> meta:keeper_meta
  -> fleet_limit:int
  -> pending_message list * fleet_message list

val forget : string -> unit
(** Drop from memory what was found in the transcript at this path
    ({!Keeper_chat_store.chat_path}). For a purge: the lines are what people
    wrote. *)

(** Keeper_surface_read — pull-based lane context.

    Pure projection behind the [keeper_surface_read] tool: filter the
    keeper's chat log to one connector lane and derive the lane's
    participant roster by folding over the rows. No store of its own —
    the chat log is the only source, so the roster ages out with log
    retention (log-bounded by design, no separate person
    store). Paging uses the chat store's physical cursor. *)

(** One person seen on the lane, derived from user lines carrying a
    [speaker_id]. Keeper/assistant lines are the
    keeper's own output and are never participants. *)
type participant = {
  id : string;
  name : string option;  (** Most recent non-empty name observed. *)
  authority : Keeper_chat_store.speaker_authority;
  first_seen : float;
  last_seen : float;
  message_count : int;
}

val default_limit : int
val normalize_limit : int -> int
(** Apply the existing local page limit before loading the store page. The
    limit bounds physical rows; a lane-filtered page can contain fewer rows. *)

(** Binding knowledge the runtime can prove (task-1596): how the Keeper
    reaches Slack and its bound Discord channels. When [respond] receives
    it, labels the runtime can prove wrong are refused with the same
    error shape as [Keeper_surface_post] ([{"error": …}]) instead of a
    silent zero-row page: "slack" when the Keeper does not reach Slack,
    "discord" when it has no bound channels nor bound servers there
    (post's doctrine, mirrored on the read side),
    and any other non-core label absent from the loaded page's lane
    labels when that page is the whole history (no requested [cursor] and
    no [next_cursor]) — the refusal names the labels the page does carry.
    On any other page such a label reads as an empty page. Core
    lanes (dashboard/agent/broadcast/webhook) always pass; absent
    bindings keep the projection pure and unverified. *)
type connector_bindings =
  { slack : Channel_gate_slack_state.reach
        (** How the Keeper reaches Slack ({!Channel_gate_slack_state.of_keeper}):
            through its own app, or not at all, with the reason. *)
  ; discord : string list
  ; discord_servers : string list
        (** Server rows: a Keeper bound only to a server still has Discord
            lanes to read. *)
  }

val user_line_writer : Keeper_chat_store.chat_message -> Outside_text_writer.identity
(** Who wrote one user line, from what the row kept: the identity
    {!row_writer} judges. A dashboard line without a [dashboard_sender] is
    [Unknown_writer], whether or not the installation runs with accounts (RFC
    a-turn-that-read-others-text-asks-before-acting-outward §3.1): the row
    does not say who sent it. *)

val user_line_writers : Keeper_chat_store.chat_message -> Outside_text_writer.identity list
(** The sender and any unverified secondary writers on the row. *)

val row_writer :
  facts:Outside_text_writer.facts ->
  principal:Outside_text_writer.principal ->
  Keeper_chat_store.chat_message ->
  Outside_text_writer.writer option
(** Where the writer of one user line stands to the turn's principal (RFC
    a-turn-that-read-others-text-asks-before-acting-outward §3.9); [None] for
    the Keeper's own lines, tool lines and host lines.
    - A Slack connector line is the Slack account of the workspace the row
      kept ([sender_workspace_id]), judged for this Keeper. A row
      without that workspace reads as [unknown].
    - A Discord connector line is its Discord account.
    - A dashboard line is the masc person its route verified, which the row
      kept ([dashboard_sender]). A dashboard line without one, a Keeper's
      line, an agent session's line and a line without a speaker read as
      [unknown]. *)

val sending_keeper : Keeper_chat_store.chat_message -> Keeper_identity.Keeper_id.t option
(** The Keeper that sent a user line. [None] for a line somebody else wrote. *)

val lane_writers : surface:string -> Keeper_chat_store.history_page -> Outside_text_writer.identity list
(** The writers of the rows {!respond} shows for [surface], one per row. A
    user line is its writer ({!row_writer}'s identity); every other line keeps
    no record of the session that wrote it and is [Unknown_writer]. *)

val own_rows :
  keeper_name:string ->
  surface:string ->
  (int * Keeper_chat_store.chat_message) list ->
  Keeper_session_record.written_at list
(** When each row that [keeper_name] left on [surface]'s lane was written, of
    the rows of a page with the byte each starts at
    ({!Keeper_chat_store.load_placed_page_result}): its answers, its calls, what
    the host noted beside them, and what it sent to itself. Its model wrote
    them out of the text its conversation held then, so the reader gives them to
    {!Keeper_session_record.enter_read_back}. A fork's answer to a channel says
    neither the turn nor the byte: it can be stored after a clear although the
    fork read what came before. A tool row without a turn says no byte either:
    the turn that made the call names itself on the rows it stores, so this row
    was stored by somebody else, maybe later. *)

(** [respond] filters [page.history_messages] to
    rows whose typed [surface] ([Surface_ref.lane_label]) equals
    [surface] (trimmed, exact),
    returning a JSON object string: [{surface, messages, participants,
    lane_row_count, returned, has_more, next_cursor}].

    - [messages]: every matching row in [page], in append order, each with
      role/content/ts and speaker fields when present, plus a [source]
      response field holding the row's [Surface_ref.lane_label] — the
      same field vocabulary as the REST history endpoint. A reaction row also
      has [reaction] [{emoji, message_id}]. A line [writer] judges also has
      [writer], next to [speaker_authority] ({!row_writer}).
    - [participants]: roster folded over the loaded lane rows that are not
      reaction rows, sorted by [last_seen] descending.
    - [next_cursor] is the store page's opaque cursor, or JSON null when
      the prefix is exhausted. [has_more] is derived from its presence.
      Pass it as the next call's [cursor], including after an empty lane
      page. Neither timestamps nor the filtered rows reconstruct a cursor.
    - Rows without a typed surface never match. A persisted surface that
      does not decode refuses the store page rather than being read as unscoped.
    - [cursor]: the cursor the page was loaded with; [None] for the
      newest page.
    - A blank [surface] is refused ([Error]), not read as a default lane.
    - With [~bindings] (task-1596) a provably wrong label is refused — see
      [connector_bindings].

    [Error] carries the refusal sentence. Every refusal is a label the
    caller named and can correct. *)
val respond :
  ?bindings:connector_bindings ->
  ?passive_replay_error:string ->
  writer:(Keeper_chat_store.chat_message -> Outside_text_writer.writer option) ->
  surface:string ->
  cursor:Keeper_chat_history_page.cursor option ->
  Keeper_chat_store.history_page ->
  (string, string) result

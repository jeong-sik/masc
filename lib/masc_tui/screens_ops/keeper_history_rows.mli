(** The rows of the messages a Keeper has stored, and the copy kept from one frame to the next. *)

type history_layout
(** Everything the chat history rows of one keeper depend on besides the
    messages: the keeper, the width, the theme, the language, the time zone,
    the origin mode, the tools mode, the thinking mode, the runtime names
    and the cut replies. *)

val history_layout_of :
  model:Masc_tui_store.Model.t ->
  keeper_name:string ->
  width:int ->
  history_layout

(** The history rows of the keepers whose chat was drawn last, one keeper
    per slot. [rows] lays the messages out the first time it is asked for a
    layout and messages, and returns the same rows while both are still
    equal. A frame that draws a chat therefore does not lay its stored
    messages out again; a new message, or another width, theme, language,
    time zone, origin mode, tools mode or thinking mode, lays them out again
    in that keeper's slot. A keeper that was not kept takes a slot and, when
    every slot is taken, the keeper drawn longest ago loses theirs
    ([evictions]). The program that runs the TUI creates one and hands it to
    [Keeper_dive.render_tabs_body]. *)
module History_rows : sig
  type t

  type stats = {
    capacity : int;
    entries : int;
    hits : int;
    misses : int;
    evictions : int;
  }

  val default_capacity : int

  val create : ?capacity:int -> unit -> t

  val stats : t -> stats

  val rows :
    t ->
    layout:history_layout ->
    messages:Masc_tui_protocol.Wire_chat_history.chat_message list ->
    Keeper_transcript_rows.transcript_row list

  val rows_array :
    t ->
    layout:history_layout ->
    messages:Masc_tui_protocol.Wire_chat_history.chat_message list ->
    Keeper_transcript_rows.transcript_row array
end

val peer_label :
  Masc_tui_core.Say.lang ->
  Masc_tui_protocol.Wire_chat_history.chat_peer ->
  Masc_tui_protocol.Wire_chat_history.chat_surface option ->
  string
(** Header label for a non-operator user row, combining sanitized author and
    connector origin (e.g. [<nick> · Discord · <server> · #<channel>]),
    omitting absent or control-only parts. *)

val build_history_rows : layout:history_layout -> Masc_tui_protocol.Wire_chat_history.chat_message list -> Keeper_transcript_rows.transcript_row list

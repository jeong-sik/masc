(** Which passive rows a triggered turn quotes, and how far replies have read
    (RFC discord-server-binding-and-passive-reading, section 2.2).

    Nothing stores a read position: both answers come from the transcript. A
    triggered turn records what it quoted on its own user row, and that quote
    counts as read only once the transcript holds the reply of the same
    delivery. Appending the reply is therefore what moves the position. A turn
    that failed or has not answered moves nothing, and the position is the
    furthest row any reply reached, so a late reply never moves it back.

    Every function takes the whole transcript in file order, as
    {!Keeper_chat_store.load_all_result} returns it, and looks only at rows of
    [conversation_id]. A parent channel and each of its threads are separate
    conversations. *)

type error =
  | Upper_bound_not_found of { row_id : string }
      (** No passive row of the conversation has this id, so the interval it
          bounds cannot be read. *)
  | Quoted_row_not_found of { row_id : string }
      (** A recorded quote names a row that is not a passive row of the
          conversation. *)

val error_to_string : error -> string

val newest_row_id :
  conversation_id:string ->
  Keeper_chat_store.chat_message list ->
  string option
(** The newest passive row, which a trigger accepted now records as the end of
    what it may quote. [None] when there is no passive row. *)

val select :
  conversation_id:string ->
  upper_bound_row_id:string ->
  Keeper_chat_store.chat_message list ->
  (Keeper_chat_store.passive_quote option, error) result
(** The passive rows after the read position and up to [upper_bound_row_id],
    keeping the newest
    {!Keeper_world_observation_message_scope.default_recent_direct_limit} and
    counting the older ones as omitted. [Ok None] when every row up to the
    bound has been read. *)

type line =
  { speaker : string
  ; text : string
  }
(** One quoted row, both parts already cut and collapsed to one line by
    {!Keeper_world_observation_message_scope.preview_text}. They are other
    people's words. *)

val quoted_lines :
  conversation_id:string ->
  Keeper_chat_store.passive_quote ->
  Keeper_chat_store.chat_message list ->
  (line list, error) result
(** The rows a quote names, oldest first. A retry of the same trigger reads its
    recorded quote through this instead of selecting again. *)

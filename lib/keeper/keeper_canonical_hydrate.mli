(** The stored turns that continue a message history.

    Every runtime commits its turns to {!Keeper_canonical_turn_store}. A turn
    that ran where no checkpoint was saved is not in the saved history, so a
    turn starts from that history followed by the stored turns after the last
    one it holds. A stored turn that the history lacks before that one is not
    put back.

    {1 Which stored turns a history holds}

    Stored turns are looked for in the order they were committed, each from
    where the one before it ended.

    - A turn that a message from there on names ({!Keeper_turn_ref_metadata})
      ends at the last message naming it.
    - A turn no message from there on names is looked for by its text, among
      the messages that name no turn: its input in a user message, then its
      reply in an assistant message before the next user message that names a
      turn or says something. A turn stored without a reply ends at its input,
      and one stored without an input ends at its reply.

    The names are read in one pass over the history. The text of a whole
    history is read only when a stored turn has to be looked for by it; a
    tail's text is always read, to see that no earlier turn ends in it. *)

(** The stored turns after the last one the history holds, in order; every
    turn when it holds none. *)
val turns_after_last_held
  :  Agent_core.Types.message list
  -> Keeper_canonical_turn_store.canonical_turn list
  -> Keeper_canonical_turn_store.canonical_turn list

(** The messages of {!turns_after_last_held}, with [existing_messages] as the
    history. When it holds no conversation, only system messages or none, this
    is the whole {!Keeper_canonical_turn_store.handoff_messages}, its anchor
    included. Read-only. *)
val missing_turns
  :  keepers_dir:string
  -> keeper_id:string
  -> existing_messages:Agent_core.Types.message list
  -> (Agent_core.Types.message list, Keeper_canonical_turn_store.store_error) result

(** Why a tail cannot give the answer {!missing_turns} gives for the whole
    history. The newest stored turn is the latest of the stored turns the tail
    names. *)
type whole_history_required =
  | No_conversation_in_tail
  (** The tail holds only system messages, so the messages before it
      decide whether the whole history has a conversation. *)
  | No_stored_turn_in_tail
  (** The tail names none of the stored turns after the anchor. *)
  | Earlier_turn_marked_after_newest of
      { turn_id : Ids.Turn_id.t
      ; newest : Ids.Turn_id.t
      }
  (** An earlier stored turn is named at or after the last message naming the
      newest one, so matching it moves past the newest one. *)
  | No_user_message_up_to_newest of { newest : Ids.Turn_id.t }
  (** No user message up to the last one naming the newest turn stops a reply
      search, so an input before the tail can match a reply after it. *)
  | Earlier_turn_text_after_newest of
      { turn_id : Ids.Turn_id.t
      ; newest : Ids.Turn_id.t
      }
  (** The input of an earlier stored turn, or the reply of one with no
      input, is in a message naming no turn where a match could end after the
      newest one. *)

val whole_history_required_to_string : whole_history_required -> string

(** What {!turns_after_last_held} answers for the whole history, read from a
    tail of it. When no earlier stored turn can end a match after the last
    message naming the newest one, the whole history's matching reaches the
    newest one there too, and every later turn then reads only the tail. *)
val turns_after_last_held_in_tail
  :  Agent_core.Types.message list
  -> Keeper_canonical_turn_store.canonical_turn list
  -> (Keeper_canonical_turn_store.canonical_turn list, whole_history_required) result

type tail_hydration =
  | Hydrated of Agent_core.Types.message list
  | Whole_history_required of whole_history_required

(** {!missing_turns} for a tail of the history whose first message is message
    [first_message] of the whole history. With [first_message] 0 it answers as
    {!missing_turns}. Read-only. *)
val missing_turns_after
  :  keepers_dir:string
  -> keeper_id:string
  -> first_message:int
  -> tail_messages:Agent_core.Types.message list
  -> (tail_hydration, Keeper_canonical_turn_store.store_error) result

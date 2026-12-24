(** The list a fresh ACP session starts from, and where its range opens on it.

    The turn before a rollover, or an attempt refused for its size, leaves the
    conversation compacted in the canonical turn store: the summary and the
    turns after it. The start that follows sends that handoff list when it
    holds anything. Every other start sends the turn's own list.

    Each list numbers its own messages, so a place in one is no place in the
    other. What a start chooses its range by (the recorded front, the
    Librarian's read end, the turn boundary) is a place in the turn's list. *)

type handoff

type t =
  | From_turn of Agent_core.Types.message list
      (** The turn's list, with the canonical turns it lacks appended. Its
          messages keep the turn's numbers. *)
  | From_handoff of handoff

(** [load ~initial messages] is the list a start sends in place of
    [messages], the turn's list after its hooks ran; [initial] is that list
    before them, and [history_front] is where both start in the stored
    history. With [prefer_handoff] it is the handoff list, unless that list is
    empty or the store cannot be read. *)
val load
  :  keepers_dir:string
  -> keeper_id:string
  -> prefer_handoff:bool
  -> history_front:Keeper_turn_history.front
  -> initial:Agent_core.Types.message list
  -> Agent_core.Types.message list
  -> t

val messages : t -> Agent_core.Types.message list

(** What the turn's hooks appended to its conversation: [messages] is the
    turn's list after they ran, [initial] the one before. *)
val nudges_after
  :  initial:Agent_core.Types.message list
  -> Agent_core.Types.message list
  -> Agent_core.Types.message list

(** Where a range of the handoff list opens when the Librarian names no read
    end: its first turn. The compaction already chose which turns stay. *)
val turn_start : Keeper_carried_front.turn_start

(** A read end taken on [history], the turn's list before its hooks ran, as a
    place in the handoff list: right after the last turn whose every message
    comes before the read end, found by turn id. A turn read in part goes out
    whole, and with no such turn in the list all of it does. *)
val read_end
  :  history:Agent_core.Types.message list
  -> handoff
  -> Keeper_turn_driver_try_provider.continuity
  -> Keeper_turn_driver_try_provider.continuity

(** What a request cut from the handoff list carried. Its front is
    {!Model_input_front.Stored.Handoff_list}: it names no message of the
    history. *)
val window_observation
  :  Runtime_model_input_tail_window.window_observation
  -> Runtime_model_input_tail_window.window_observation

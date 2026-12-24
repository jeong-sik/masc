(** How far back a turn reads its saved history (RFC
    keeper-checkpoint-cost-follows-what-a-turn-touches, S3f).

    Where a turn's requests start is written down before the turn begins:
    where the last turn ended, where Memory has read to, the front the newest
    answered request carried, and the window each runtime's size ledger
    holds. Each names a message by its number in the saved history, so all of
    them are known before a message is read, and a history read back past the
    earliest one places every one of them where the whole history does. *)

(** What names a message of the saved history. *)
type place =
  | Last_turn_end  (** The mark the turn log's last unit ends at. *)
  | Memory_read_end
      (** The closed messages Memory has read: the last line of its commit
          log, which an open writer holds. *)
  | Answered_front
      (** {!Keeper_carried_front.recorded_front_message}: the seed. *)
  | Runtime_ledger  (** {!Keeper_model_input_ledger.Table.names_from}. *)

(** Why the places say nothing about where to start. *)
type unplaced =
  | No_turn_recorded  (** The turn log has no line. *)
  | Turn_log_unread of Keeper_turn_log_store.read_error
  | Last_turn_on_another_trace of { trace : string }
  | Memory_log_unread of Librarian_log_store.read_error
  | Turn_records_unread of { detail : string }

type t =
  | Whole_history of unplaced
  | Back_to of
      { message : int  (** The earliest message a place names. *)
      ; place : place  (** The one that names it. *)
      }

(** Read the places for a turn of [keeper_name] on [trace_id]. A runtime's
    refused start is not one of them: a request opens after it, so a history
    that starts past it has nothing to place. *)
val read : config:Workspace.config -> keeper_name:string -> trace_id:string -> t

(** The message to read back to ({!Keeper_turn_history.load}'s [from]); 0 for
    the whole history. It lies before [message], so every place has a message
    of the history before it, as it has in the whole history. And it lies at
    or before a line of every grid a runtime counts its capacity cut on. *)
val from : t -> int

(** Where to read back to instead, when the history read from {!from} starts
    too late: [messages], whose first is message [first_message] of the whole
    history. [None] when it starts early enough, or when the earliest place is
    not in it.

    The earliest place may fall inside an atom, as the end of a turn that
    stopped between two results of one call does. A request then starts at the
    message that opened the atom, and that message may lie before the line
    {!from} chose. Read back to a line before the opening message, the later of
    the place and the capacity cut is the same atom as on the whole history
    ([the_end_starts_where_the_whole_history_does] of [proofs/tail_window]).
    The end of the history counts as inside its newest atom, which the next
    message may join. A history read back to there gives [None]. *)
val further_back :
  t -> first_message:int -> Agent_core.Types.message list -> int option

val to_string : t -> string

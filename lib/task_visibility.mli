(** Which Tasks a screen lists. The backlog keeps every Task; a screen lists the
    ones that have not ended, then the few that ended lately. The dashboard
    execution payload and GraphQL [TasksSnapshot.currentTasks] both read this
    one rule. *)

(** How many recently ended Tasks are listed. The day window is the filter; this
    bounds the list when many Tasks end at once. *)
val recent_terminal_limit : int

(** When a Task ended: its completion or cancellation timestamp, [None] while it
    has not ended. *)
val terminal_timestamp : Masc_domain.task -> string option

(** [recent_terminal ~cutoff tasks] selects the Tasks that ended at or after
    [cutoff], newest terminal timestamp first, bounded by
    {!recent_terminal_limit}.

    Ordering is part of the contract. Truncating in backlog order, which is
    insertion order, listed the oldest of the qualifying Tasks once more than the
    limit ended inside the window. A Task whose terminal timestamp does not parse
    is left out rather than pinned to an invented time. *)
val recent_terminal :
  cutoff:float -> Masc_domain.task list -> Masc_domain.task list

type t =
  { active : Masc_domain.task list  (** Not ended, in backlog order. *)
  ; recent : Masc_domain.task list
        (** Ended in the day before [now], ordered by {!recent_terminal}. *)
  }

val current : now:float -> Masc_domain.task list -> t

(** [active] followed by [recent]: the order a screen lists them in. *)
val listed : t -> Masc_domain.task list

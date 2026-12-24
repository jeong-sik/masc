(** Turn addresses explicitly recorded by successful [keeper_memory_search]
    calls. The private query and tool payload stay in the decision log. *)

type t

val decision_tail_max_bytes : int
(** The most bytes one read takes from the end of a Keeper's decision log. *)

val read : config:Workspace.config -> keeper:string -> t
(** Reads the tail of this Keeper's active decision log once, on the caller's
    thread. Rotation, delivery to an unrecorded turn, and other retrieval
    tools limit coverage. *)

type occurrence =
  { turn_ref : Ids.Turn_ref.t
  ; recorded_at : float
  ; count : int
  }

val turns : t -> memory_id:string -> occurrence list
(** One row per observed turn, latest search first. [count] counts search
    records returning this ordinary ID, including repeated searches in one turn. *)

type status =
  | Status_available
  | Status_partial
  | Status_absent
  | Status_unavailable

type coverage =
  { status : status
  ; unreadable_rows : int
  ; unlinked_searches : int
  }

val coverage : t -> coverage
(** Completeness of the read. An unavailable or partial history cannot
    establish a zero retrieval count. *)

val source : string
(** The tool whose records are counted, as an answer names it. *)

val scope : string
(** Which log was read, as an answer names it. *)

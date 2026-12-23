(** What the operator sees of each Keeper's Board-attention judging (RFC
    board-attention-failure-reaches-the-keeper D6).

    A read-only projection of the candidate and partition ledgers: the three
    ways a walk can end, as counts and times. Nothing here writes, and no
    command acts on what it shows. Cause sentences stay in the ledgers and the
    lane observation. *)

type waiting =
  { count : int
  ; oldest_created_at : float
      (** The [created_at] of the oldest [Ready] partition. *)
  }
(** Roots waiting for their lane: [Ready] partitions. *)

type failed =
  { count : int
  ; latest_failed_at : float
  }
(** Judgment failures the candidate ledger still holds: [Judgment_failed]
    candidates and candidates consumed as [Failed_and_delivered]. A consumed
    row pruned behind the Board cursor is no longer counted. *)

(** The kind of masc's own record failure that blocked a root, without its
    payload. Derived from {!Keeper_board_attention_partition.blocked_reason}. *)
type held_reason =
  | Candidate_membership_conflict
  | Durable_partition_invariant
  | Exact_flow_replayed
  | Exact_flow_bookkeeping_failed
  | Exact_completion_failed
  | Unexpected_worker_failure
  | Exact_execution_quarantined

val all_of_held_reason : held_reason list

val held_reason_of_blocked : Keeper_board_attention_partition.blocked_reason -> held_reason

val held_reason_to_string : held_reason -> string
(** The partition ledger's own [kind] name for the reason. *)

type held =
  { reason : held_reason
  ; count : int
  ; latest_blocked_at : float
  }
(** [Blocked] partitions of one reason. They stay until the Keeper's
    worker next starts and returns them to [Ready]. *)

type keeper_status =
  { keeper_name : string
  ; waiting : waiting option  (** [None]: no [Ready] partition. *)
  ; failed : failed option  (** [None]: no failure on the ledger. *)
  ; held : held list
      (** One entry per reason present, in {!all_of_held_reason} order. *)
  }

type ledger =
  | Candidate_ledger
  | Partition_ledger

type read_problem =
  | Ledger_unavailable
      (** The read failed. The Keeper is left out of [keepers]. *)
  | Rows_unreadable of int
      (** The candidate ledger was read, and this many rows did not decode.
          The Keeper's counts leave them out. *)

type read_error =
  { keeper_name : string
  ; ledger : ledger
  ; problem : read_problem
  }

type t =
  { keepers : keeper_status list
  ; errors : read_error list
  }

val of_ledgers :
  keeper_name:string ->
  partitions:Keeper_board_attention_partition.t list ->
  candidates:Keeper_board_attention_candidate.candidate list ->
  keeper_status
(** The counts for one Keeper's two ledgers as read. *)

val read : base_path:string -> keeper_names:string list -> t
(** Read both ledgers of each named Keeper, in the order given. *)

val read_error_to_string : read_error -> string
(** One line naming the Keeper, the ledger and the problem. *)

val to_yojson : t -> Yojson.Safe.t
(** [{"keepers": [...], "errors": [...]}]. Times are Unix seconds. An absent
    section is [null]. *)

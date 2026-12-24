(** Wire codecs of the Board attention each Keeper has waiting, failed, or held. *)

val keeper_board_attention_status_path : keeper:string -> string

(** One Keeper's Board-attention judging as the server counts it
    ([Query.keeperBoardAttention]). Read only. *)
type board_attention_waiting = { count : int; oldest_created_at : float }

type board_attention_failed = { count : int; latest_failed_at : float }

(** The partition ledger's own kinds of a record failure that held a root. *)
type board_attention_held_reason =
  | Board_attention_candidate_membership_conflict
  | Board_attention_durable_partition_invariant
  | Board_attention_exact_flow_replayed
  | Board_attention_exact_flow_bookkeeping_failed
  | Board_attention_exact_completion_failed
  | Board_attention_unexpected_worker_failure
  | Board_attention_exact_execution_quarantined

val board_attention_held_reason_to_string : board_attention_held_reason -> string
(** The ledger's own kind name, shown as is. *)

type board_attention_held = {
  reason : board_attention_held_reason;
  count : int;
  latest_blocked_at : float;
}

type board_attention_keeper = {
  keeper_name : string;
  waiting : board_attention_waiting option;
  failed : board_attention_failed option;
  held : board_attention_held list;
}

type board_attention_ledger =
  | Board_attention_candidate_ledger
  | Board_attention_partition_ledger

type board_attention_read_problem =
  | Board_attention_ledger_unavailable
  | Board_attention_rows_unreadable of int

type board_attention_read_error = {
  keeper_name : string;
  ledger : board_attention_ledger;
  problem : board_attention_read_problem;
}

type board_attention_status = {
  keepers : board_attention_keeper list;
  errors : board_attention_read_error list;
}

val decode_board_attention_status :
  Yojson.Safe.t -> (board_attention_status, string) result

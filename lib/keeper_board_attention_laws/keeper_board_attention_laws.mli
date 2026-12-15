
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2



val existsb : ('a1 -> bool) -> 'a1 list -> bool

type candidate_kind =
| CK_Pending
| CK_Judged
| CK_Judgment_failed
| CK_Consumed_judged
| CK_Consumed_failed

val all_candidate_kinds : candidate_kind list

type candidate_action =
| CA_Record_judgment
| CA_Record_failure
| CA_Consume_judged
| CA_Consume_failed

val all_candidate_actions : candidate_action list

type candidate_decision =
| CD_Write
| CD_Already_same
| CD_Refused_other
| CD_Error_kind

val candidate_decide :
  candidate_kind -> candidate_action -> bool -> bool -> candidate_decision

type partition_kind =
| PK_Ready
| PK_Running
| PK_Completed
| PK_Failed
| PK_Settled
| PK_Blocked

val all_partition_kinds : partition_kind list

type progress_kind =
| PG_Unbound
| PG_Bound
| PG_Advancing

val all_progress_kinds : progress_kind list

type progress_flags = { pf_last_bound_none : bool; pf_kept_eq : bool;
                        pf_next_diff : bool; pf_next_eq : bool }

val progress_legal : progress_kind -> progress_kind -> progress_flags -> bool

val partition_legal :
  partition_kind -> partition_kind -> progress_kind -> bool -> bool -> bool
  -> bool

module Snapshot :
 sig
  type scope =
  | LocalReceipt
  | SharedQueue

  type response =
  | Finished
  | Hold
  | Stop

  val failed : scope -> candidate_kind -> bool -> response

  type 'a outcome =
  | Settled of 'a
  | Held of 'a

  val advance :
    ('a1 option * 'a1 list) -> 'a1 outcome -> 'a1 option * 'a1 list

  val continuation : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool
 end

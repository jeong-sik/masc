
type candidate_kind =
| CK_Pending
| CK_Judged
| CK_Judgment_failed
| CK_Consumed_judged
| CK_Consumed_failed

(** val all_candidate_kinds : candidate_kind list **)

let all_candidate_kinds =
  CK_Pending :: (CK_Judged :: (CK_Judgment_failed :: (CK_Consumed_judged :: (CK_Consumed_failed :: []))))

type candidate_action =
| CA_Record_judgment
| CA_Record_failure
| CA_Consume_judged
| CA_Consume_failed

(** val all_candidate_actions : candidate_action list **)

let all_candidate_actions =
  CA_Record_judgment :: (CA_Record_failure :: (CA_Consume_judged :: (CA_Consume_failed :: [])))

type candidate_decision =
| CD_Write
| CD_Already_same
| CD_Refused_other
| CD_Error_kind

(** val candidate_decide :
    candidate_kind -> candidate_action -> bool -> bool -> candidate_decision **)

let candidate_decide kind action same_payload same_delivery =
  match action with
  | CA_Record_judgment ->
    (match kind with
     | CK_Pending -> CD_Write
     | CK_Judged -> if same_payload then CD_Already_same else CD_Refused_other
     | CK_Judgment_failed -> CD_Error_kind
     | CK_Consumed_judged ->
       if same_payload then CD_Already_same else CD_Refused_other
     | CK_Consumed_failed -> CD_Error_kind)
  | CA_Record_failure ->
    (match kind with
     | CK_Pending -> CD_Write
     | CK_Judged -> CD_Error_kind
     | CK_Judgment_failed ->
       if same_payload then CD_Already_same else CD_Error_kind
     | CK_Consumed_judged -> CD_Error_kind
     | CK_Consumed_failed ->
       if same_payload then CD_Already_same else CD_Error_kind)
  | CA_Consume_judged ->
    (match kind with
     | CK_Pending -> CD_Error_kind
     | CK_Judged -> if same_payload then CD_Write else CD_Error_kind
     | CK_Judgment_failed -> CD_Error_kind
     | CK_Consumed_judged ->
       if (&&) same_payload same_delivery
       then CD_Already_same
       else CD_Error_kind
     | CK_Consumed_failed -> CD_Error_kind)
  | CA_Consume_failed ->
    (match kind with
     | CK_Pending -> CD_Error_kind
     | CK_Judged -> CD_Error_kind
     | CK_Judgment_failed -> if same_payload then CD_Write else CD_Error_kind
     | CK_Consumed_judged -> CD_Error_kind
     | CK_Consumed_failed ->
       if (&&) same_payload same_delivery
       then CD_Already_same
       else CD_Error_kind)

type partition_kind =
| PK_Ready
| PK_Running
| PK_Completed
| PK_Failed
| PK_Settled
| PK_Blocked

(** val all_partition_kinds : partition_kind list **)

let all_partition_kinds =
  PK_Ready :: (PK_Running :: (PK_Completed :: (PK_Failed :: (PK_Settled :: (PK_Blocked :: [])))))

type progress_kind =
| PG_Unbound
| PG_Bound
| PG_Advancing

(** val all_progress_kinds : progress_kind list **)

let all_progress_kinds =
  PG_Unbound :: (PG_Bound :: (PG_Advancing :: []))

type progress_flags = { pf_last_bound_none : bool; pf_kept_eq : bool;
                        pf_next_diff : bool; pf_next_eq : bool }

(** val progress_legal :
    progress_kind -> progress_kind -> progress_flags -> bool **)

let progress_legal previous next flags =
  match previous with
  | PG_Unbound ->
    (match next with
     | PG_Unbound -> false
     | PG_Bound -> true
     | PG_Advancing -> flags.pf_last_bound_none)
  | PG_Bound ->
    (match next with
     | PG_Unbound -> false
     | PG_Bound -> false
     | PG_Advancing -> (&&) flags.pf_kept_eq flags.pf_next_diff)
  | PG_Advancing ->
    (match next with
     | PG_Unbound -> false
     | PG_Bound -> flags.pf_next_eq
     | PG_Advancing -> (&&) flags.pf_kept_eq flags.pf_next_diff)

(** val partition_legal :
    partition_kind -> partition_kind -> progress_kind -> bool -> bool -> bool
    -> bool **)

let partition_legal previous next next_progress progress_ok completion_ok fail_ok =
  match previous with
  | PK_Ready ->
    (match next with
     | PK_Ready -> false
     | PK_Running ->
       (match next_progress with
        | PG_Unbound -> true
        | PG_Bound -> false
        | PG_Advancing -> false)
     | PK_Completed -> false
     | PK_Failed -> false
     | PK_Settled -> false
     | PK_Blocked -> false)
  | PK_Running ->
    (match next with
     | PK_Ready -> true
     | PK_Running -> progress_ok
     | PK_Completed -> completion_ok
     | PK_Failed -> fail_ok
     | PK_Settled -> false
     | PK_Blocked -> true)
  | PK_Completed ->
    (match next with
     | PK_Ready -> false
     | PK_Running -> false
     | PK_Completed -> false
     | PK_Failed -> false
     | PK_Settled -> true
     | PK_Blocked -> false)
  | PK_Failed ->
    (match next with
     | PK_Ready -> false
     | PK_Running -> false
     | PK_Completed -> false
     | PK_Failed -> false
     | PK_Settled -> true
     | PK_Blocked -> false)
  | PK_Settled -> false
  | PK_Blocked -> false

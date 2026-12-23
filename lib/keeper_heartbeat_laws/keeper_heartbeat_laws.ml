
type sender_kind =
| Sk_human
| Sk_connector
| Sk_keeper
| Sk_own_async
| Sk_system

(** val all_sender_kinds : sender_kind list **)

let all_sender_kinds =
  Sk_human :: (Sk_connector :: (Sk_keeper :: (Sk_own_async :: (Sk_system :: []))))

type input_kind =
| Ik_direct_message
| Ik_board_mention_or_reply
| Ik_board_broadcast
| Ik_board_reaction_or_vote
| Ik_board_attention_ambient
| Ik_delegate_completion
| Ik_own_async_completion
| Ik_task_cancelled_or_rejected
| Ik_task_outcome_approved
| Ik_scheduled_wake
| Ik_workspace_broadcast

(** val all_input_kinds : input_kind list **)

let all_input_kinds =
  Ik_direct_message :: (Ik_board_mention_or_reply :: (Ik_board_broadcast :: (Ik_board_reaction_or_vote :: (Ik_board_attention_ambient :: (Ik_delegate_completion :: (Ik_own_async_completion :: (Ik_task_cancelled_or_rejected :: (Ik_task_outcome_approved :: (Ik_scheduled_wake :: (Ik_workspace_broadcast :: []))))))))))

type stimulus_wake_policy =
| Wp_now
| Wp_at_tick
| Wp_carry

(** val all_stimulus_wake_policies : stimulus_wake_policy list **)

let all_stimulus_wake_policies =
  Wp_now :: (Wp_at_tick :: (Wp_carry :: []))

type completion_authority_kind =
| Auth_human_operator
| Auth_system_llm_agent

(** val all_completion_authority_kinds : completion_authority_kind list **)

let all_completion_authority_kinds =
  Auth_human_operator :: (Auth_system_llm_agent :: [])

(** val sender_of_authority : completion_authority_kind -> sender_kind **)

let sender_of_authority = function
| Auth_human_operator -> Sk_human
| Auth_system_llm_agent -> Sk_system

(** val stimulus_wake_policy_of :
    input_kind -> sender_kind -> stimulus_wake_policy **)

let stimulus_wake_policy_of ik sk =
  match ik with
  | Ik_direct_message ->
    (match sk with
     | Sk_human -> Wp_now
     | Sk_connector -> Wp_now
     | Sk_keeper -> Wp_at_tick
     | Sk_own_async -> Wp_now
     | Sk_system -> Wp_now)
  | Ik_board_mention_or_reply ->
    (match sk with
     | Sk_human -> Wp_now
     | Sk_connector -> Wp_now
     | Sk_keeper -> Wp_at_tick
     | Sk_own_async -> Wp_at_tick
     | Sk_system -> Wp_at_tick)
  | Ik_board_broadcast ->
    (match sk with
     | Sk_human -> Wp_now
     | Sk_connector -> Wp_now
     | Sk_keeper -> Wp_at_tick
     | Sk_own_async -> Wp_at_tick
     | Sk_system -> Wp_at_tick)
  | Ik_board_reaction_or_vote ->
    (match sk with
     | Sk_human -> Wp_carry
     | Sk_connector -> Wp_carry
     | Sk_keeper -> Wp_carry
     | Sk_own_async -> Wp_carry
     | Sk_system -> Wp_carry)
  | Ik_board_attention_ambient ->
    (match sk with
     | Sk_human -> Wp_carry
     | Sk_connector -> Wp_carry
     | Sk_keeper -> Wp_carry
     | Sk_own_async -> Wp_carry
     | Sk_system -> Wp_carry)
  | Ik_delegate_completion ->
    (match sk with
     | Sk_human -> Wp_now
     | Sk_connector -> Wp_now
     | Sk_keeper -> Wp_at_tick
     | Sk_own_async -> Wp_now
     | Sk_system -> Wp_at_tick)
  | Ik_own_async_completion ->
    (match sk with
     | Sk_human -> Wp_now
     | Sk_connector -> Wp_now
     | Sk_keeper -> Wp_now
     | Sk_own_async -> Wp_now
     | Sk_system -> Wp_now)
  | Ik_task_cancelled_or_rejected ->
    (match sk with
     | Sk_human -> Wp_now
     | Sk_connector -> Wp_now
     | Sk_keeper -> Wp_at_tick
     | Sk_own_async -> Wp_at_tick
     | Sk_system -> Wp_at_tick)
  | Ik_task_outcome_approved ->
    (match sk with
     | Sk_human -> Wp_carry
     | Sk_connector -> Wp_carry
     | Sk_keeper -> Wp_carry
     | Sk_own_async -> Wp_carry
     | Sk_system -> Wp_carry)
  | Ik_scheduled_wake ->
    (match sk with
     | Sk_human -> Wp_now
     | Sk_connector -> Wp_now
     | Sk_keeper -> Wp_now
     | Sk_own_async -> Wp_now
     | Sk_system -> Wp_now)
  | Ik_workspace_broadcast ->
    (match sk with
     | Sk_human -> Wp_now
     | Sk_connector -> Wp_now
     | Sk_keeper -> Wp_at_tick
     | Sk_own_async -> Wp_at_tick
     | Sk_system -> Wp_at_tick)

(** val task_verdict_wake_policy :
    input_kind -> completion_authority_kind -> stimulus_wake_policy **)

let task_verdict_wake_policy ik auth =
  stimulus_wake_policy_of ik (sender_of_authority auth)

type canceller =
| Canceller_operator
| Canceller_agent of bool
| Canceller_system

(** val sender_of_canceller : canceller -> sender_kind **)

let sender_of_canceller = function
| Canceller_operator -> Sk_human
| Canceller_agent names_a_keeper ->
  if names_a_keeper then Sk_keeper else Sk_human
| Canceller_system -> Sk_system

(** val cancellation_wake_policy : canceller -> stimulus_wake_policy **)

let cancellation_wake_policy c =
  stimulus_wake_policy_of Ik_task_cancelled_or_rejected
    (sender_of_canceller c)

type idle_backoff_stage =
| Stage_30m
| Stage_1h
| Stage_2h

(** val all_idle_backoff_stages : idle_backoff_stage list **)

let all_idle_backoff_stages =
  Stage_30m :: (Stage_1h :: (Stage_2h :: []))

type idle_activity =
| Act_quiet_since_self_wake
| Act_reacted_since_self_wake

(** val all_idle_activities : idle_activity list **)

let all_idle_activities =
  Act_quiet_since_self_wake :: (Act_reacted_since_self_wake :: [])

(** val effective_idle_stage :
    bool -> idle_backoff_stage -> idle_backoff_stage **)

let effective_idle_stage has_first_reaction boundary_stage =
  if has_first_reaction then Stage_30m else boundary_stage

(** val next_self_wake_stage :
    idle_activity -> idle_backoff_stage -> idle_backoff_stage **)

let next_self_wake_stage act eff =
  match act with
  | Act_quiet_since_self_wake ->
    (match eff with
     | Stage_30m -> Stage_1h
     | Stage_1h -> Stage_2h
     | Stage_2h -> Stage_2h)
  | Act_reacted_since_self_wake ->
    (match eff with
     | Stage_30m -> Stage_30m
     | Stage_1h -> Stage_30m
     | Stage_2h -> Stage_30m)

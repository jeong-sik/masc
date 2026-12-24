
type sender_kind =
| Sk_human
| Sk_connector
| Sk_keeper
| Sk_own_async
| Sk_system

val all_sender_kinds : sender_kind list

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

val all_input_kinds : input_kind list

type stimulus_wake_policy =
| Wp_now
| Wp_at_tick
| Wp_carry

val all_stimulus_wake_policies : stimulus_wake_policy list

type completion_authority_kind =
| Auth_human_operator
| Auth_system_llm_agent

val all_completion_authority_kinds : completion_authority_kind list

val sender_of_authority : completion_authority_kind -> sender_kind

val stimulus_wake_policy_of :
  input_kind -> sender_kind -> stimulus_wake_policy

val task_verdict_wake_policy :
  input_kind -> completion_authority_kind -> stimulus_wake_policy

type canceller =
| Canceller_operator
| Canceller_agent of bool
| Canceller_system

val sender_of_canceller : canceller -> sender_kind

val cancellation_wake_policy : canceller -> stimulus_wake_policy

type idle_backoff_stage =
| Stage_30m
| Stage_1h
| Stage_2h

val all_idle_backoff_stages : idle_backoff_stage list

type idle_activity =
| Act_quiet_since_self_wake
| Act_reacted_since_self_wake

val all_idle_activities : idle_activity list

val effective_idle_stage : bool -> idle_backoff_stage -> idle_backoff_stage

val next_self_wake_stage :
  idle_activity -> idle_backoff_stage -> idle_backoff_stage

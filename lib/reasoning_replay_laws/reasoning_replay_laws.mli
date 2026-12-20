
val negb : bool -> bool



type replay_policy =
| No_replay
| All_assistant_messages
| Tool_call_assistant_messages_all_history
| Tool_call_assistant_messages_latest_user_turn
| Provider_opaque_state

type replay_obligation =
| Every_selected_message
| Open_exchange_messages

type position =
| Closed_prior
| Open_exchange
| Unbounded

val position_at : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> position

val newest_caller : ('a1 -> 'a2 option) -> 'a1 list -> 'a2 option

type 'a stored_source =
| Source_absent
| Source_invalid
| Source_incompatible of 'a
| Source_compatible

type boundary =
| Checkpoint_restore
| Provider_dispatch

type source_change_policy =
| Reject_incompatible
| Exclude_unselected

val effective_policy : bool -> bool -> replay_policy -> replay_policy

val in_open_exchange : position -> bool

val selects_text : replay_policy -> bool -> position -> bool

val selects : replay_policy -> bool -> position -> bool

val requires : replay_obligation -> replay_policy -> bool -> position -> bool

type 'a admission =
| Admit_compatible
| Admit_excluded of 'a
| Refuse_unbound
| Refuse_invalid_source
| Refuse_incompatible of 'a
| Refuse_required of 'a

val check_continuity :
  source_change_policy -> boundary -> replay_obligation -> replay_policy ->
  bool -> position -> 'a1 stored_source -> 'a1 admission

val admitted : 'a1 admission -> bool

type 'a projection =
| Replay_reasoning
| Strip_opaque_text
| Drop_by_policy
| Drop_incompatible of 'a
| Drop_missing_source
| Drop_invalid_source

val project_reasoning :
  replay_policy -> bool -> position -> 'a1 stored_source -> 'a1 projection

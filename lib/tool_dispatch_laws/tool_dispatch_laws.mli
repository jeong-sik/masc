
val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type dispatch_outcome =
| Outcome_handled
| Outcome_no_handler

val all_dispatch_outcomes : dispatch_outcome list

val outcome_of_option : 'a1 option -> dispatch_outcome

type tool_surface =
| Surface_mcp
| Surface_keeper
| Surface_internal

val all_tool_surfaces : tool_surface list

type observer_owner =
| Dispatch_here
| Keeper_bridge

val observer_for_surface : tool_surface -> observer_owner

type ('a, 'r) pre_hook_decision =
| Hook_pass
| Hook_proceed of 'a
| Hook_reject of 'r

val sample_pre_hook_decisions :
  'a1 -> 'a2 -> ('a1, 'a2) pre_hook_decision list

val run_pre_hook_chain :
  ('a3 -> 'a1 -> ('a1, 'a2) pre_hook_decision) -> 'a1 -> 'a3 list -> 'a2
  option * 'a1

val select_handler : 'a1 option -> 'a1 -> 'a1

val execute_selected :
  'a2 option -> ('a3 -> 'a1 -> ('a1, 'a2) pre_hook_decision) -> 'a3 list ->
  'a1 -> ('a1 -> 'a2 option) -> 'a2 option * dispatch_outcome

val execute_dispatch_core :
  ('a3 -> 'a1 -> ('a1, 'a2) pre_hook_decision) -> 'a3 list -> 'a1 -> ('a1 ->
  'a2) option -> 'a2 option * dispatch_outcome

type response_stop_class =
| Stop_tool_use
| End_turn
| Max_tokens
| Stop_sequence
| Refusal
| Content_filter
| Repetition_truncation
| Pause_turn
| Compaction
| Context_window_exceeded
| Unmatched_tool_calls
| Unknown_stop

val all_response_stop_classes : response_stop_class list

val tool_execution_admitted : response_stop_class -> bool

type scope_end =
| Provider_stopped of response_stop_class
| Cut_off

val keeps_tool_row : bool -> scope_end -> bool

val rows_after :
  ('a1 -> bool) -> ('a1 -> bool) -> scope_end -> 'a1 list -> 'a1 list

val rows_owed :
  ('a2 -> 'a2 -> bool) -> 'a2 list -> ('a1 * 'a2 option) list -> ('a1 * 'a2)
  list

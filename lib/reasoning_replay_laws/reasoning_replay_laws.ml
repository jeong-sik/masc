
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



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

(** val position_at :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> position **)

let position_at earlier index = function
| Some caller -> if earlier caller index then Open_exchange else Closed_prior
| None -> Unbounded

(** val newest_caller : ('a1 -> 'a2 option) -> 'a1 list -> 'a2 option **)

let rec newest_caller coordinate = function
| [] -> None
| row :: rest ->
  let current = coordinate row in
  (match current with
   | Some _ -> current
   | None -> newest_caller coordinate rest)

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

(** val effective_policy : bool -> bool -> replay_policy -> replay_policy **)

let effective_policy request_tools_gate tools_present policy =
  if (&&) request_tools_gate (negb tools_present)
  then (match policy with
        | No_replay -> No_replay
        | All_assistant_messages -> No_replay
        | Tool_call_assistant_messages_all_history -> No_replay
        | Tool_call_assistant_messages_latest_user_turn -> No_replay
        | Provider_opaque_state -> Provider_opaque_state)
  else policy

(** val in_open_exchange : position -> bool **)

let in_open_exchange = function
| Closed_prior -> false
| Open_exchange -> true
| Unbounded -> true

(** val selects_text : replay_policy -> bool -> position -> bool **)

let selects_text policy tool_call pos =
  match policy with
  | No_replay -> false
  | All_assistant_messages -> true
  | Tool_call_assistant_messages_all_history -> tool_call
  | Tool_call_assistant_messages_latest_user_turn ->
    (&&) tool_call (in_open_exchange pos)
  | Provider_opaque_state -> false

(** val selects : replay_policy -> bool -> position -> bool **)

let selects policy tool_call pos =
  match policy with
  | No_replay -> selects_text policy tool_call pos
  | All_assistant_messages -> selects_text policy tool_call pos
  | Tool_call_assistant_messages_all_history ->
    selects_text policy tool_call pos
  | Tool_call_assistant_messages_latest_user_turn ->
    selects_text policy tool_call pos
  | Provider_opaque_state -> true

(** val requires :
    replay_obligation -> replay_policy -> bool -> position -> bool **)

let requires obligation policy tool_call pos =
  (&&) (selects policy tool_call pos)
    (match obligation with
     | Every_selected_message -> true
     | Open_exchange_messages -> in_open_exchange pos)

type 'a admission =
| Admit_compatible
| Admit_excluded of 'a
| Refuse_unbound
| Refuse_invalid_source
| Refuse_incompatible of 'a
| Refuse_required of 'a

(** val check_continuity :
    source_change_policy -> boundary -> replay_obligation -> replay_policy ->
    bool -> position -> 'a1 stored_source -> 'a1 admission **)

let check_continuity change at_boundary obligation policy tool_call pos = function
| Source_absent -> Refuse_unbound
| Source_invalid -> Refuse_invalid_source
| Source_incompatible stored ->
  (match change with
   | Reject_incompatible -> Refuse_incompatible stored
   | Exclude_unselected ->
     (match at_boundary with
      | Checkpoint_restore -> Admit_excluded stored
      | Provider_dispatch ->
        (match pos with
         | Closed_prior -> Admit_excluded stored
         | Open_exchange ->
           if requires obligation policy tool_call pos
           then Refuse_required stored
           else Admit_excluded stored
         | Unbounded ->
           if requires obligation policy tool_call pos
           then Refuse_required stored
           else Admit_excluded stored)))
| Source_compatible -> Admit_compatible

(** val admitted : 'a1 admission -> bool **)

let admitted = function
| Admit_compatible -> true
| Admit_excluded _ -> true
| Refuse_unbound -> false
| Refuse_invalid_source -> false
| Refuse_incompatible _ -> false
| Refuse_required _ -> false

type 'a projection =
| Replay_reasoning
| Strip_opaque_text
| Drop_by_policy
| Drop_incompatible of 'a
| Drop_missing_source
| Drop_invalid_source

(** val project_reasoning :
    replay_policy -> bool -> position -> 'a1 stored_source -> 'a1 projection **)

let project_reasoning policy tool_call pos = function
| Source_absent -> Drop_missing_source
| Source_invalid -> Drop_invalid_source
| Source_incompatible stored -> Drop_incompatible stored
| Source_compatible ->
  (match policy with
   | No_replay ->
     if selects_text policy tool_call pos
     then Replay_reasoning
     else Drop_by_policy
   | All_assistant_messages ->
     if selects_text policy tool_call pos
     then Replay_reasoning
     else Drop_by_policy
   | Tool_call_assistant_messages_all_history ->
     if selects_text policy tool_call pos
     then Replay_reasoning
     else Drop_by_policy
   | Tool_call_assistant_messages_latest_user_turn ->
     if selects_text policy tool_call pos
     then Replay_reasoning
     else Drop_by_policy
   | Provider_opaque_state -> Strip_opaque_text)

module Laws = Reasoning_replay_laws

(* Each conversion names every constructor, so a new one on either side stops
   the build here until the proof and this mapping both cover it. *)
let policy : Reasoning_replay_contract.replay_policy -> Laws.replay_policy = function
  | Reasoning_replay_contract.No_replay -> Laws.No_replay
  | Reasoning_replay_contract.All_assistant_messages -> Laws.All_assistant_messages
  | Reasoning_replay_contract.Tool_call_assistant_messages_all_history ->
    Laws.Tool_call_assistant_messages_all_history
  | Reasoning_replay_contract.Tool_call_assistant_messages_latest_user_turn ->
    Laws.Tool_call_assistant_messages_latest_user_turn
  | Reasoning_replay_contract.Provider_opaque_state -> Laws.Provider_opaque_state
;;

let contract_policy : Laws.replay_policy -> Reasoning_replay_contract.replay_policy =
  function
  | Laws.No_replay -> Reasoning_replay_contract.No_replay
  | Laws.All_assistant_messages -> Reasoning_replay_contract.All_assistant_messages
  | Laws.Tool_call_assistant_messages_all_history ->
    Reasoning_replay_contract.Tool_call_assistant_messages_all_history
  | Laws.Tool_call_assistant_messages_latest_user_turn ->
    Reasoning_replay_contract.Tool_call_assistant_messages_latest_user_turn
  | Laws.Provider_opaque_state -> Reasoning_replay_contract.Provider_opaque_state
;;

let obligation : Reasoning_replay_contract.replay_obligation -> Laws.replay_obligation =
  function
  | Reasoning_replay_contract.Every_selected_message -> Laws.Every_selected_message
  | Reasoning_replay_contract.Open_exchange_messages -> Laws.Open_exchange_messages
;;

let effective_policy ~request_tools_gate ~tools_present replay_policy =
  contract_policy (Laws.effective_policy request_tools_gate tools_present (policy replay_policy))
;;

let position ~message_index ~latest_user_message_index : Laws.position =
  match latest_user_message_index with
  | None -> Laws.Unbounded
  | Some user_message_index ->
    if message_index > user_message_index then Laws.Open_exchange else Laws.Closed_prior
;;

let stored_source ~rotation_policy ~target
  : Types.Reasoning_source.classification -> Types.Reasoning_source.t Laws.stored_source
  = function
  | Types.Reasoning_source.Absent -> Laws.Source_absent
  | Types.Reasoning_source.Invalid | Types.Reasoning_source.Duplicate -> Laws.Source_invalid
  | Types.Reasoning_source.Present stored ->
    if Types.Reasoning_source.rotation_admits ~rotation_policy ~stored ~target
    then Laws.Source_compatible
    else Laws.Source_incompatible stored
;;

(* See server_dashboard_http_keeper_get_route.mli. *)

module Types = Server_dashboard_http_keeper_api_types

type keeper_route =
  | Metrics
  | Github_identity
  | Chat_history_page
  | Chat_initial_reply
  | Chat_history
  | Checkpoints
  | File_changes
  | Paused_work
  | Runtime_trace
  | Config
  | Tool_stats
  | Tool_result
  | Tool_calls
  | Activity_summary
  | Waiting_inventory
  | Board_attention_status
  | Working_context
  | Memory_facts
  | Memory_journal
  | Memory_os_internals
  | Operator_note
  | Next_request
  | Prompt_captures
  | Prompt_capture
  | Prompt_diff
  | Provider_input_part
  | Reply_memory_formation
  | Reply_evidence
  | Reply_evidence_part
  | Provider_input
  | Cache_outcome
  | Raw_traces
  | Raw_trace
  | Turn_records
  | Turn_transcript
  | Trajectory
  | Transitions
  | Lifecycle
  | Eval
  | State_diagram
  | Composite
[@@deriving enumerate]

type t = Keeper of keeper_route * string

let all = all_of_keeper_route

(* A suffix the types module already names is taken from there. *)
let suffix = function
  | Metrics -> "/metrics"
  | Github_identity -> Types.keeper_suffix_github_identity
  | Chat_history_page -> "/chat/history/page"
  | Chat_initial_reply -> "/chat/history/initial-reply"
  | Chat_history -> "/chat/history"
  | Checkpoints -> Types.keeper_suffix_checkpoints
  | File_changes -> Types.keeper_suffix_file_changes
  | Paused_work -> Types.keeper_suffix_paused_work
  | Runtime_trace -> Types.keeper_suffix_runtime_trace
  | Config -> Types.keeper_suffix_config
  | Tool_stats -> "/tool-stats"
  | Tool_result -> "/tool-result"
  | Tool_calls -> "/tool-calls"
  | Activity_summary -> "/activity-summary"
  | Waiting_inventory -> "/waiting-inventory"
  | Board_attention_status -> "/board-attention/status"
  | Working_context -> Types.keeper_suffix_working_context
  | Memory_facts -> "/memory-facts"
  | Memory_journal -> "/memory-journal"
  | Memory_os_internals -> "/memory-os-internals"
  | Operator_note -> Types.keeper_suffix_operator_note
  | Next_request -> "/next-request"
  | Prompt_captures -> Types.keeper_suffix_prompt_captures
  | Prompt_capture -> Types.keeper_suffix_prompt_capture
  | Prompt_diff -> Types.keeper_suffix_prompt_diff
  | Provider_input_part -> Types.keeper_suffix_provider_input_part
  | Reply_memory_formation -> "/provider-input/memory-formation"
  | Reply_evidence -> "/reply-evidence"
  | Reply_evidence_part -> "/reply-evidence/part"
  | Provider_input -> Types.keeper_suffix_provider_input
  | Cache_outcome -> Types.keeper_suffix_cache_outcome
  | Raw_traces -> "/raw-traces"
  | Raw_trace -> "/raw-trace"
  | Turn_records -> "/turn-records"
  | Turn_transcript -> "/turn-transcript"
  | Trajectory -> "/trajectory"
  | Transitions -> "/transitions"
  | Lifecycle -> "/lifecycle"
  | Eval -> "/eval"
  | State_diagram -> "/state-diagram"
  | Composite -> "/composite"
;;

let of_path path =
  let prefix = Types.keeper_api_prefix in
  if not (String.starts_with ~prefix path)
  then None
  else (
    let plen = String.length prefix in
    let tlen = String.length path in
    List.find_map
      (fun route ->
         let tail = suffix route in
         let slen = String.length tail in
         if tlen > plen + slen && String.ends_with ~suffix:tail path
         then (
           match String.trim (String.sub path plen (tlen - plen - slen)) with
           | "" -> None
           | name -> Some (Keeper (route, name)))
         else None)
      all)
;;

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

(* This match decides which keeper GET routes need a
   token.

   A route's permission is decided here and nowhere else: deciding it
   somewhere else is how two doors onto the same data ended up with different
   gates. [Raw_trace] requires [CanAdmin] because it returns hidden reasoning;
   [Trajectory] with [include_thinking] returns the same reasoning and once
   required nothing. Same data, same gate. *)
let permission ?(include_thinking = false) =
  ignore include_thinking;
  function
  | Keeper (route, _name) ->
    (match route with
     | Turn_records | Metrics -> Some Masc_domain.CanReadState
     (* Counts, runtimes, times and byte sizes of two requests, the kind the
        turn records already serve, and no request content: the snapshot
        comparison returns where the two inputs differ, never what they hold. *)
     | Cache_outcome | Memory_os_internals -> Some Masc_domain.CanReadState
     | Checkpoints
     | Paused_work
     | Github_identity
     | Raw_traces
     | Raw_trace
     (* A part is an item of the request the list door describes; prompt-captures,
        prompt-capture, prompt-diff, and next-request expose assembled prompt
        and memory context. *)
     | Provider_input
     | Provider_input_part
     | Reply_memory_formation
     | Reply_evidence
     | Reply_evidence_part
     | Prompt_captures
     | Prompt_capture
     | Prompt_diff
     | Next_request
     | Memory_journal
     (* The fact rows are the journal's committed content, read back as the
        current set. *)
     | Memory_facts
     | Working_context
     (* [File_changes] returns the exact text a keeper wrote to a file, which
        is part of what the raw trace already holds. A lighter gate here would
        be a second door onto the first door's content. *)
     | File_changes
     (* Trajectory, tool-calls tail, and exact execution lookup all return raw
        tool arguments and results, so query parameters cannot select a weaker
        door onto the same bytes. *)
     | Trajectory
     | Tool_calls
     | Tool_result -> Some Masc_domain.CanAdmin
     | Chat_history_page
     | Chat_initial_reply
     | Chat_history
     | Runtime_trace
     | Config
     | Tool_stats
     | Waiting_inventory
     (* One Keeper's row of the counts the operator snapshot serves for the
        fleet. Like every Keeper subpath GET it passes the Private_read
        Keeper access check in [Server_routes_http_routes_keepers]; [None]
        here adds no permission beyond that check. *)
     | Board_attention_status
     | Operator_note
     | Turn_transcript
     | Transitions
     | Lifecycle
     | Eval
     | State_diagram
     | Composite -> None)
;;

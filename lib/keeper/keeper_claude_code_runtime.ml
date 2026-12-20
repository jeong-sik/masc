open Result.Syntax

let config_error = Keeper_official_client_host.config_error
let internal_error = Keeper_official_client_host.internal_error

module Host = Keeper_official_client_host
module Capacity = Keeper_context_overflow.Observation
module Session_store = Keeper_official_client_session_store
module Effect_cell = Keeper_official_client_attempt.Effect_cell

let runtime_label = "Claude Code"

let host_stop_turn_identity ~session_id ~turn_count =
  Printf.sprintf "%s:host-stop:%d" session_id turn_count
;;

let project_messages ~started_at messages =
  let rendering = Keeper_official_client_context_codec.Session_start { started_at } in
  let rec loop system history = function
    | [] -> Ok (List.rev system, List.rev history)
    | (message : Agent_core.Types.message) :: rest ->
      (match message.role with
       | Agent_core.Types.System ->
         loop (Host.encode_start_message ~started_at message :: system) history rest
       | Agent_core.Types.User | Agent_core.Types.Assistant | Agent_core.Types.Tool ->
         loop
           system
           (Keeper_official_client_context_codec.to_json rendering message :: history)
           rest)
  in
  loop [] [] messages
;;

(* [session_started_at] heads the envelope so the model reads every
   [result_time] age against one stated moment (RFC
   replayed-tool-results-carry-their-time, D3). *)
let initial_turn_prompt ~session_started_at ~history ~goal =
  match history with
  | [] -> goal
  | _ :: _ ->
    `Assoc
      [ "schema", `String "masc.claude-code.initial-turn.v2"
      ; "session_started_at", `String (Time_codec.rfc3339_of_unix session_started_at)
      ; ( "history"
        , `List history )
      ; "current_goal", `String goal
      ]
    |> Yojson.Safe.to_string
;;

let unbounded_model_input_capacity_bytes = max_int

let measure_model_input_message_bytes message =
  String.length (Host.encode_history_message message)
;;

let load_compaction_anchor ~base_path ~keeper_name =
  if String.equal (String.trim base_path) ""
  then None
  else (
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:keeper_name with
    | Ok anchor -> anchor
    | Error err ->
      Log.Keeper.warn ~keeper_name "Claude Code compaction anchor load failed: %s"
        (Keeper_compaction.store_error_to_string err);
      None)
;;

(* [messages] is the offered list, [prefix] its atoms the request left out.
   A tail's list commits over the whole history: its messages before the base
   are read first and the prefix moves to the whole list's atoms
   ({!Keeper_turn_history.whole_for_eviction}), so a tail with no atom of its
   own left out still archives the atoms before its base. *)
let commit_compaction_anchor_for_messages
      ~base_path ~keeper_name ~history_front ~trigger ~prefix messages =
  if String.equal (String.trim base_path) ""
     || (prefix <= 0 && Keeper_turn_history.front_first_message history_front = 0)
  then None
  else (
    match
      Keeper_turn_history.whole_for_eviction
        history_front messages { Keeper_compaction_atom.prefix; later = [] }
    with
    | Error reason ->
      Log.Keeper.warn ~keeper_name "Claude Code anchored compaction skipped: %s" reason;
      load_compaction_anchor ~base_path ~keeper_name
    | Ok (messages, eviction) ->
      let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
      match
        Keeper_compaction.compact_evicted_messages
          ~keepers_dir
          ~keeper_id:keeper_name
          ~trigger
          ~frame:Keeper_compaction_atom.Message_history
          ~messages
          ~eviction
          ()
      with
      | Ok (Some anchor) ->
        Log.Keeper.info ~keeper_name
          "Claude Code anchored compaction committed epoch=%d covers=%s"
          anchor.epoch_id
          (Keeper_compaction_atom.coverage_to_string anchor.coverage);
        Some anchor
      | Ok None -> load_compaction_anchor ~base_path ~keeper_name
      | Error err ->
        Log.Keeper.warn ~keeper_name "Claude Code anchored compaction commit failed: %s"
          (Keeper_compaction.store_error_to_string err);
        load_compaction_anchor ~base_path ~keeper_name)
;;

let attach_rollover_anchor_if_needed
      ~rollover_anchor
      ~commit_evicted_prefix
      ~minimal_anchor_only
      ~first_message
      ~offered
      ~windowed
  =
  if List.exists Runtime_model_input_tail_window.is_working_state windowed
     || List.exists Runtime_model_input_tail_window.is_compaction_anchor windowed
  then windowed
  else (
    let offered_messages, dropped_atoms =
      Keeper_compaction.prefix_eviction_of_window ~offered ~windowed
    in
    (* A tail ([first_message] past 0) leaves out its messages before the
       base too, as the whole history would when the window opens past them. *)
    let leaves_out = dropped_atoms > 0 || first_message > 0 in
    let anchor =
      if leaves_out
      then
        (match commit_evicted_prefix ~dropped_atoms offered_messages with
         | Some committed -> Some committed
         | None -> rollover_anchor)
      else if minimal_anchor_only
      then rollover_anchor
      else None
    in
    match anchor with
    | Some anchor when minimal_anchor_only || leaves_out ->
      Keeper_compaction.anchor_to_message anchor :: windowed
    | Some _ | None -> windowed)
;;

(* Keep the durable conversation intact and narrow only the provider-bound
   start seed. The seed starts unbounded and narrows after Claude has explicitly
   rejected the prior view as too large. The next structural boundary is computed before source projections append
   synthetic evidence, matching the Codex official-client path. *)
(* The cut is the same one [Keeper_turn_driver_try_provider] makes on the
   Agent Core path, and that path reports it: [project_with_drop] returns how
   much of the history survived, [observe] pairs it with what was offered, and
   the turn record carries the pair. Here the same call went through [project],
   which keeps the messages and drops the counts, so every official-client turn
   wrote a record with no window reading and no input composition -- which is
   what [/context] reads. Same measurement, reported instead of discarded. *)
let minimal_anchor_only_messages messages =
  let labelled, _ = Runtime_model_input_tail_window.annotate messages in
  List.filter_map
    (fun (msg, label) ->
       match label with
       | Runtime_model_input_tail_window.Pinned -> Some msg
       | Runtime_model_input_tail_window.Atom _ -> None)
    labelled
;;

let model_input_projection_for_capacity ~input_source
    ?argument_projection
    ~session_mode
    ?(rollover_anchor = None)
    ?(commit_evicted_prefix = fun ~dropped_atoms:_ _ -> None)
    ?(minimal_anchor_only = false)
    ~capacity_bytes
    ~observed_capacity
    ?on_model_input_window_observation
    ?carried_front_seed
    ?librarian_front
    ?on_carried_front
    ~turn_start
    ~first_message
    ~base_path
    ~keeper_name
    ~runtime_id
    source_projection
    messages =
  let finish windowed =
    let windowed =
      match session_mode with
      | Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved ->
        attach_rollover_anchor_if_needed
          ~rollover_anchor
          ~commit_evicted_prefix
          ~minimal_anchor_only
          ~first_message
          ~offered:messages
          ~windowed
      | Runtime_claude_code.Resume _ -> windowed
    in
    let () =
      match session_mode with
      | Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved ->
        observed_capacity :=
          (if minimal_anchor_only
           then Capacity.empty
           else
             Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
               Capacity.measure_transmitted_history
                 ~capacity:capacity_bytes
                 ~unbounded_capacity:unbounded_model_input_capacity_bytes
                 ~measure_message_bytes:measure_model_input_message_bytes
                 windowed))
      | Runtime_claude_code.Resume _ ->
        (* A Resume sent none of this range, so its overflow says nothing about
           the range's size: the vendor session it resumed is what was full.
           Mirror [Keeper_codex_runtime]: always offer the ladder's own halved
           step even with 0 local checkpoint atoms so [on_shrink_retry] resolves
           into [Restart_fresh] instead of aborting. *)
        observed_capacity := Capacity.resume ~capacity:capacity_bytes
    in
    Host.project_source source_projection windowed
  in
  if minimal_anchor_only
  then finish (minimal_anchor_only_messages messages)
  else
    Host.start_range_projection
      ~input_source
      ?argument_projection
      ~capacity_bytes
      ~unbounded_capacity_bytes:unbounded_model_input_capacity_bytes
      ~reserved_bytes:0
      ?on_model_input_window_observation
      ?carried_front_seed
      ?librarian_front
      ?on_carried_front
      ~turn_start
      ~first_message
      ~base_path
      ~keeper_name
      ~runtime_id
      ~finish
      messages
;;

(* A late usage report belongs to the credential selected at turn start. *)
let record_usage_windows ~quota_scope report =
  if not (Runtime_provider_usage_window.is_person_scope quota_scope)
  then Runtime_provider_usage_window.record
    ~scope:quota_scope ~observed_at:(Time_compat.now ()) report
;;

(* The CLI frame carries Anthropic exclusive counts; the shared constructor
   produces the canonical inclusive api_usage without changing its scope. *)
let api_usage_of_turn_usage (usage : Runtime_claude_code.turn_usage) =
  Agent_core.Llm_provider.Backend_anthropic.usage_of_wire_counts
    ~input_tokens:usage.input_tokens
    ~output_tokens:usage.output_tokens
    ~cache_creation_input_tokens:usage.cache_creation_input_tokens
    ~cache_read_input_tokens:usage.cache_read_input_tokens
;;

let reported_cache_usage_of_turn_usage (usage : Runtime_claude_code.turn_usage)
  : Agent_core.Types.reported_cache_usage
  =
  { cache_creation_input_tokens = usage.reported_cache_creation_input_tokens
  ; cache_read_input_tokens = usage.reported_cache_read_input_tokens
  }
;;

(* Always installed so usage-window and turn usage reports are recorded. A
   turn nobody streams, traces or observes gets only those; its other events
   are ignored as before. *)
let claude_stream_callback ?on_provider_retry ?on_child_content_observation ?on_native_task_observation ?on_native_tool_progress ?on_native_tool_completion ?receipts ~keeper_name ~quota_scope ~raw_trace_run ~turn_count
    ~on_native_action ~on_usage_report ~position ~on_compacted on_event =
  (* The result frame's uuid is the response identity the completion hook
     also writes for a Claude Code turn; the session is the conversation. *)
  let report_usage ~session_id ~turn_id ~model usage =
    Option.iter
      (fun report ->
         report
           { Keeper_client_usage_report.official_turn = turn_count
           ; response_id = turn_id
           ; model
           ; conversation_id = session_id
           ; position
           ; usage_scope = Runtime_usage_scope.Turn_total
           ; count =
               Keeper_client_usage_report.Running_count
                 (Keeper_client_usage_report.counts_of_usage
                    (api_usage_of_turn_usage usage)
                    ~reported:(reported_cache_usage_of_turn_usage usage))
           ; vendor_total_tokens = None
           })
      on_usage_report
  in
  (* No observer of any kind: a stub that only feeds the usage windows.
     Nine optional callbacks are not a closed set to pattern-match over —
     structural [None] comparison says the same thing in one condition. *)
  if on_event = None
     && raw_trace_run = None
     && on_native_action = None
     && receipts = None
     && on_native_tool_completion = None
     && on_native_tool_progress = None
     && on_native_task_observation = None
     && on_child_content_observation = None
     && on_provider_retry = None
  then
    Some
      (function
        | Runtime_claude_code.Usage_windows_reported report ->
          record_usage_windows ~quota_scope report
        | Runtime_claude_code.Conversation_compacted -> on_compacted ()
        | Runtime_claude_code.Provider_retry_observed _ -> ()
        | Runtime_claude_code.Usage_reported { session_id; turn_id; model; usage } ->
          report_usage ~session_id ~turn_id ~model usage
        | Turn_started _ | Text_delta _ | Thinking_delta _ | Child_content_observed _ | Content_block_stopped _ | Dynamic_tool_started _ | Dynamic_tool_finished _
        | Native_tool_started _ | Native_tool_finished _ | Native_tool_progress _ | Native_task_observed _ | Turn_finished _ -> ())
  else
    let emit event = Option.iter (fun callback -> callback event) on_event in
    let next_tool_index = ref 1 in
    let content_indexes = Hashtbl.create 8 in
    let closed_content = Hashtbl.create 8 in
    let first_text = ref true in
    let last_text_index = ref None in
    let fresh_text_index () =
      if !first_text then (first_text := false; 0)
      else let index = !next_tool_index in incr next_tool_index; index
    in
    let content_index block channel =
      match Hashtbl.find_opt content_indexes (block, channel) with
      | Some index -> index
      | None ->
          let index = match channel with
            | Runtime_claude_code.Text_content -> fresh_text_index ()
            | Thinking_content ->
                let index = !next_tool_index in incr next_tool_index; index in
          Hashtbl.add content_indexes (block, channel) index;
          index
    in
    let stop_content index =
      if not (Hashtbl.mem closed_content index) then begin
        Hashtbl.add closed_content index ();
        emit (Agent_core.Types.ContentBlockStop {index})
      end
    in
    let tool_indexes = Hashtbl.create 8 in
    let native_tool_indexes = Hashtbl.create 8 in
    (* Each [message.id] is one model response; the text blocks it carries are
       one assistant message, and the next response's text is the next. *)
    let text_stream = Keeper_official_client_text_stream.create ~equal:String.equal () in
    let emit_text ~index text =
      emit (Agent_core.Types.ContentBlockDelta
        { index; delta = Agent_core.Types.TextDelta text })
    in
    Some
      (function
        | Runtime_claude_code.Turn_started { turn_id; model } ->
          emit (Agent_core.Types.MessageStart { id = turn_id; model; usage = None })
        | Runtime_claude_code.Text_delta { message_id; block; text } ->
          let index = content_index block Runtime_claude_code.Text_content in
          last_text_index := Some index;
          emit_text ~index
            (Keeper_official_client_text_stream.forward text_stream ~message:message_id text)
        | Runtime_claude_code.Thinking_delta { block; text; _ } ->
          let index = content_index block Runtime_claude_code.Thinking_content in
          emit (Agent_core.Types.ContentBlockDelta
            { index; delta = Agent_core.Types.ThinkingDelta text })
        | Runtime_claude_code.Child_content_observed content ->
          (* Child content never enters root SSE, content indexes or usage. *)
          Option.iter (fun observe -> observe content) on_child_content_observation
        | Runtime_claude_code.Content_block_stopped {block; channel} ->
          Option.iter stop_content (Hashtbl.find_opt content_indexes (block, channel))
        | Runtime_claude_code.Dynamic_tool_started
            { call_id; tool_name; arguments } ->
          Keeper_official_client_text_stream.tool_row text_stream;
          let index = !next_tool_index in
          incr next_tool_index;
          Option.iter
            (fun receipts ->
               Keeper_official_client_tool_receipts.start receipts ~call_id ~block_index:index)
            receipts;
          Hashtbl.replace tool_indexes call_id index;
          emit
            (Agent_core.Types.ContentBlockStart
               { index
               ; content_type = "tool_use"
               ; tool_id = Some call_id
               ; tool_name = Some tool_name
               });
          emit
            (Agent_core.Types.ContentBlockDelta
               { index
               ; delta =
                   Agent_core.Types.InputJsonSnapshot
                     (Yojson.Safe.to_string arguments)
               })
        | Runtime_claude_code.Dynamic_tool_finished { call_id } ->
          Option.iter
            (fun receipts -> Keeper_official_client_tool_receipts.finish receipts ~call_id)
            receipts;
          Option.iter
            (fun index ->
               Hashtbl.remove tool_indexes call_id;
               emit (Agent_core.Types.ContentBlockStop { index }))
            (Hashtbl.find_opt tool_indexes call_id)
        | Runtime_claude_code.Native_tool_started observation ->
          Option.iter
            (fun observe -> Runtime_native_tools.observe_exact_action ~official_turn:turn_count ~observe observation)
            on_native_action;
          Host.record_raw_native_tool
            ~keeper_name
            ~raw_trace_run
            ~phase:`Started
            observation;
          (* A MASC tool call already has its tool_use block from
             [Dynamic_tool_started]. Its [mcp__masc__*] step registers no
             index, so its progress and end below find no block (#39360). *)
          if Runtime_native_tools.opens_native_block observation then begin
            let index =
              match Option.bind observation.identity (Hashtbl.find_opt native_tool_indexes) with
              | Some index -> index
              | None ->
                  let index = !next_tool_index in
                  incr next_tool_index;
                  Option.iter
                    (fun identity -> Hashtbl.add native_tool_indexes identity index)
                    observation.identity;
                  index
            in
            emit
              (Agent_core.Types.ContentBlockStart
                 { index
                 ; content_type = Runtime_native_tools.stream_content_type
                 ; tool_id = Runtime_native_tools.call_id observation
                 ; tool_name = observation.tool_name
                 })
          end
        | Runtime_claude_code.Native_task_observed observation ->
          Option.iter (fun observe -> observe observation) on_native_task_observation
        | Runtime_claude_code.Native_tool_progress {identity; progress} ->
          Option.iter (fun index ->
            Option.iter (fun observe -> observe ~block_index:index
              ~tool_call_id:(match identity with Runtime_native_tools.Call_id id -> Some id
                | Provider_step _ -> None) progress) on_native_tool_progress)
            (Hashtbl.find_opt native_tool_indexes identity)
        | Runtime_claude_code.Native_tool_finished {observation; completion} ->
          Host.record_raw_native_tool
            ~keeper_name
            ~raw_trace_run
            ~phase:`Finished
            observation;
          Option.iter
            (fun identity ->
               Option.iter
                 (fun index ->
                    Option.iter (fun finish -> finish ~block_index:index
                      ~tool_call_id:(Runtime_native_tools.call_id observation) completion)
                      on_native_tool_completion;
                    Hashtbl.remove native_tool_indexes identity;
                    emit (Agent_core.Types.ContentBlockStop { index }))
                 (Hashtbl.find_opt native_tool_indexes identity))
            observation.identity
        | Runtime_claude_code.Usage_windows_reported report ->
          record_usage_windows ~quota_scope report
        | Runtime_claude_code.Conversation_compacted -> on_compacted ()
        | Runtime_claude_code.Provider_retry_observed retry ->
          Option.iter (fun observe -> observe retry) on_provider_retry
        | Runtime_claude_code.Usage_reported { session_id; turn_id; model; usage } ->
          report_usage ~session_id ~turn_id ~model usage
        | Runtime_claude_code.Turn_finished { text } ->
          Option.iter (fun remainder ->
            let index = match !last_text_index with
              | Some index when not (Hashtbl.mem closed_content index) -> index
              | Some _ | None -> fresh_text_index () in
            emit_text ~index remainder;
            stop_content index)
            (Keeper_official_client_text_stream.remainder text_stream ~final_text:text);
          emit
            (Agent_core.Types.MessageDelta
               { stop_reason = Some Agent_core.Types.EndTurn; usage = None });
          emit Agent_core.Types.MessageStop)
;;

(* [Runtime_claude_code] has already told a spent window from a throttle.
   A spent window waits until the reset it states; a throttle states no
   wait. *)
let provider_error_of_quota_block ~observed_at ~detail
  : Runtime_claude_code.quota_block -> Llm_provider.Error.provider_error
  = function
  | Runtime_claude_code.Quota_spent { resets_at; windows = _ } ->
    Llm_provider.Error.HardQuota
      { provider = "claude_code"
      ; retry_after =
          Option.map
            (fun timestamp -> Float.max 0.0 (Float.of_int timestamp -. observed_at))
            resets_at
      ; detail
      }
  | Runtime_claude_code.Rate_throttled ->
    Llm_provider.Error.RateLimit { provider = "claude_code"; retry_after = None; detail }
;;

(* Where an unexpected exception left the Claude Code runtime; the internal
   error names it so an operator can tell it from the Agent Core runner. *)
let runtime_boundary_site = "claude_code.runtime_boundary"

(* Organization policy limits or managed settings could not be fetched
   before the session opened (network, proxy, or Anthropic error). This is a
   transient upstream unavailability only when no HTTP status overrides it:
   both route classification ([ProviderUnavailable]) and session recovery
   ([Pre_dispatch_failed]) share this predicate so they cannot diverge. *)
let startup_refused_is_transient_unavailability ~reason ~api_error_status =
  match reason, api_error_status with
  | Runtime_claude_code.Org_config_required_unavailable, None -> true
  | Runtime_claude_code.Org_config_required_unavailable, Some _
  | ( Runtime_claude_code.Org_config_refused
    | Runtime_claude_code.Other_startup_failure _ )
    , (None | Some _) -> false
;;

let claude_error_to_core_error ?response_clock ?account = function
  | Runtime_claude_code.Invalid_config detail ->
    config_error ~field:"claude_code" detail
  | Runtime_claude_code.Subscription_required detail ->
    Agent_core.Error.Provider
      (Llm_provider.Error.AuthError { provider = "claude_code"; detail })
  | Runtime_claude_code.Quota_blocked ({ block; _ } as blocked) ->
    let module Clock = Keeper_official_client_attempt.Response_clock in
    let observed_at =
      match Option.bind response_clock Clock.read with
      | Some at -> at
      | None -> Time_compat.now () in
    (* Preserve the original absolute time alongside the route's relative
       retry hint. Only this selected provider error carries a reset. *)
    (match response_clock, block with
     | Some clock, Runtime_claude_code.Quota_spent { resets_at = Some at; _ } ->
       Clock.record ~quota_reset_at:(float_of_int at) clock observed_at
     | None, _ | Some _, (Quota_spent { resets_at = None; _ } | Rate_throttled) -> ());
    Agent_core.Error.Provider
      (provider_error_of_quota_block
         ~observed_at
         ~detail:(Runtime_claude_code.error_to_string (Quota_blocked blocked))
         block)
  (* When an account uses a registered API key and Claude reports 401/403,
     preserve a typed [Key_refused] rather than collapsing it with
     subscription sign-in ([Not_signed_in]). *)
  | Runtime_claude_code.Turn_failed_with_observation
      { api_error_status = (Some 401 | Some 403) as api_error_status; detail; _ }
  | Runtime_claude_code.Startup_refused
      { api_error_status = (Some 401 | Some 403) as api_error_status; detail; _ }
    when (match account with
          | Some acc -> Runtime_claude_code.key_refused acc ~api_error_status
          | None -> false) ->
    Keeper_provider_refusal.core_error
      (Keeper_provider_refusal.Key_refused { provider = "claude_code"; detail })
  (* The CLI reports these denials in a terminal result, even when its
     process subtype is [success]. Preserve the provider's HTTP distinction:
     the existing account-access route asks for operator action after the
     declared candidates are exhausted; a generic provider failure does not.
     Activity still controls the separate effect fence at the caller. *)
  | Runtime_claude_code.Turn_failed_with_observation
      { api_error_status = Some 401; detail; _ }
  | Runtime_claude_code.Startup_refused
      { api_error_status = Some 401; detail; _ } ->
    Agent_core.Error.Provider
      (Llm_provider.Error.AuthError { provider = "claude_code"; detail })
  | Runtime_claude_code.Turn_failed_with_observation
      { api_error_status = Some 402
      ; tool_effect_attempted = false
      ; response_emitted = false
      ; detail
      ; _
      }
  | Runtime_claude_code.Turn_failed_with_observation
      { api_error_cause = Some Runtime_claude_code.Billing_error
      ; tool_effect_attempted = false
      ; response_emitted = false
      ; detail
      ; _
      } ->
    Agent_core.Error.Provider
      (Llm_provider.Error.HardQuota
         { provider = "claude_code"; retry_after = None; detail })
  | Runtime_claude_code.Turn_failed_with_observation
      { api_error_status = Some 403
      ; tool_effect_attempted = false
      ; response_emitted = false
      ; detail
      ; _
      }
    when (match account with
          | Some acc ->
            Option.is_none
              (Runtime_official_account.key_file (Runtime_account_access.account acc))
          | None -> false) ->
    Agent_core.Error.Provider
      (Llm_provider.Error.HardQuota
         { provider = "claude_code"; retry_after = None; detail })
  | Runtime_claude_code.Turn_failed_with_observation
      { api_error_status = None
      ; api_error_cause = Some Runtime_claude_code.Rate_limit
      ; tool_effect_attempted = false
      ; response_emitted = false
      ; detail
      ; _
      } ->
    Agent_core.Error.Provider
      (Llm_provider.Error.RateLimit
         { provider = "claude_code"; retry_after = None; detail })
  | Runtime_claude_code.Turn_failed_with_observation
      { api_error_status = Some 403; detail; _ }
  | Runtime_claude_code.Startup_refused
      { api_error_status = Some 403; detail; _ } ->
    Agent_core.Error.Provider
      (Llm_provider.Error.AuthorizationError { provider = "claude_code"; detail })
  (* A turn refused for a login past its time limit ends with no HTTP status;
     the diagnostic envelope's typed cause is what says the account must sign
     in. The cause decides only then: a result that carries any status keeps
     that status's own reading, so a 400 or a 5xx after an earlier
     authentication diagnostic stays a provider failure. *)
  | Runtime_claude_code.Turn_failed_with_observation
      { api_error_status = None
      ; api_error_cause = Some Runtime_claude_code.Authentication_failed
      ; detail
      ; _
      } ->
    Agent_core.Error.Provider
      (Llm_provider.Error.AuthError { provider = "claude_code"; detail })
  | Runtime_claude_code.Startup_refused
      { reason; api_error_status = (Some _ | None) as api_error_status; detail } ->
    if startup_refused_is_transient_unavailability ~reason ~api_error_status
    then
      Agent_core.Error.Provider
        (Llm_provider.Error.ProviderUnavailable { provider = "claude_code"; detail })
    else
      (match reason, api_error_status with
       | Runtime_claude_code.Org_config_refused, None ->
         Agent_core.Error.Provider
           (Llm_provider.Error.AuthError { provider = "claude_code"; detail })
       | Runtime_claude_code.Org_config_required_unavailable, (None | Some _)
       | Runtime_claude_code.Org_config_refused, Some _
       | Runtime_claude_code.Other_startup_failure _, (None | Some _) ->
         Agent_core.Error.Provider
           (Llm_provider.Error.ProviderReportedError
              { provider = "claude_code"; error_type = Some "startup_refused"; detail }))
  | Runtime_claude_code.Turn_failed detail
  | Runtime_claude_code.Turn_failed_with_observation
      { api_error_status = Some _
      ; api_error_cause =
          Some
            ( Runtime_claude_code.Authentication_failed
            | Runtime_claude_code.Billing_error
            | Runtime_claude_code.Rate_limit
            | Runtime_claude_code.Other_api_error_cause )
          | None
      ; detail
      ; _
      }
  | Runtime_claude_code.Turn_failed_with_observation
      { api_error_status = None
      ; api_error_cause =
          Some
            ( Runtime_claude_code.Billing_error
            | Runtime_claude_code.Rate_limit
            | Runtime_claude_code.Other_api_error_cause )
          | None
      ; detail
      ; _
      } ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderReportedError
         { provider = "claude_code"; error_type = Some "turn_failed"; detail })
  | Runtime_claude_code.Timeout { seconds; _ } ->
    Agent_core.Error.Api
      (Agent_core.Retry.Timeout
         { message =
             Printf.sprintf "Claude Code did not finish an admission step within %.3fs" seconds
         ; phase = None
         })
  | Runtime_claude_code.Spawn_refused refusal ->
    Keeper_provider_refusal.core_error
      (Keeper_provider_refusal.Spawn_refused
         { provider = "claude_code"
         ; detail = Process_eio.spawn_refusal_to_string refusal
         })
  (* The twin of the Codex runtime's closed connection: the
     client exited or its stdout reached EOF. Rotation is unchanged —
     [Keeper_runtime_attempt.core_error_to_runtime_outcome] rebuilds the
     [ProviderUnavailable] this used to be. *)
  | Runtime_claude_code.Process_exited { detail; turn_admitted } ->
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Runtime_connection_closed
         { runtime_id = "claude_code"; detail; turn_accepted = turn_admitted })
  (* A host-side failure, not the client's reply. As Protocol_error it would
     be filed as a provider parse error although nothing was misread
     (#39768). The lane walk stops on either, so only the label differs. *)
  | Runtime_claude_code.Unhandled_exception exn_repr ->
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Internal_unhandled_exception
         { site = runtime_boundary_site; exn_repr; transport_error_kind = None })
  | Runtime_claude_code.Turn_transport_interrupted _ as error ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderUnavailable
         { provider = "claude_code"
         ; detail = Runtime_claude_code.error_to_string error
         })
  | Runtime_claude_code.Context_window_exceeded
      { message; tool_effect_attempted = false; response_emitted = false } ->
    Agent_core.Error.Api
      (Llm_provider.Retry.ContextOverflow { message; limit = None })
  | Runtime_claude_code.Context_window_exceeded _ as error ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderReportedError
         { provider = "claude_code"
         ; error_type = Some "context_window_exceeded_after_observed_activity"
         ; detail = Runtime_claude_code.error_to_string error
         })
  | Runtime_claude_code.Protocol_error { stage; detail } ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ParseError
         { detail = Printf.sprintf "%s: %s" stage detail })
  | Runtime_claude_code.Unsupported_control_request subtype ->
    Agent_core.Error.Provider
      (Llm_provider.Error.UnknownVariant
         { type_name = "claude_code.control_request"; value = subtype })
  | Runtime_claude_code.Stopped_by_host _ ->
    Agent_core.Error.Internal
      "Claude Code host stop escaped the typed checkpoint boundary"
;;

(* The subscription probe runs on the host before the session claim and before
   any request is built, and only this binding runs it: no other candidate in
   the lane reads this CLI's auth document. A probe that could not be read or
   accepted, did not spawn, or did not answer in time says nothing about the
   provider and nothing every candidate would hit, so it is this binding
   refusing the turn before dispatch: [Attempt_rejected]. The walk moves to
   the next candidate ([Keeper_turn_driver_try_runtime.attempt_rejected_should_try_next]),
   [Keeper_official_client_attempt.dispatch_of_client_result] records
   [Rejected_before_dispatch], and no standing evidence outlives the turn
   (#47787). Fusion makes the same split with [Claude_admission_failure].
   A CLI that reports it is not logged in keeps its typed credential class
   ([AuthError]), and an invalid binding configuration keeps
   [Config_mismatch]. *)
let admission_probe_error_to_core_error ?account = function
  | Runtime_claude_code.Protocol_error { stage; detail } ->
    Agent_core.Error.Api
      (Llm_provider.Retry.InvalidRequest
         { message = Printf.sprintf "%s: %s" stage detail
         ; reason = Llm_provider.Retry.Attempt_rejected
         })
  | (Runtime_claude_code.Spawn_refused _ | Runtime_claude_code.Timeout _) as error ->
    Agent_core.Error.Api
      (Llm_provider.Retry.InvalidRequest
         { message = Runtime_claude_code.error_to_string error
         ; reason = Llm_provider.Retry.Attempt_rejected
         })
  | ( Runtime_claude_code.Invalid_config _
    | Runtime_claude_code.Subscription_required _
    | Runtime_claude_code.Unsupported_control_request _
    | Runtime_claude_code.Turn_transport_interrupted _
    | Runtime_claude_code.Context_window_exceeded _
    | Runtime_claude_code.Turn_failed _
    | Runtime_claude_code.Turn_failed_with_observation _
    | Runtime_claude_code.Startup_refused _
    | Runtime_claude_code.Stopped_by_host _
    | Runtime_claude_code.Quota_blocked _
    | Runtime_claude_code.Process_exited _
    | Runtime_claude_code.Unhandled_exception _ ) as error ->
    claude_error_to_core_error ?account error
;;

let recovery_failure_of_client_error = function
  | Runtime_claude_code.Spawn_refused refusal ->
    Session_store.recovery_failure_of_spawn_refusal refusal
  | Runtime_claude_code.Process_exited _ | Runtime_claude_code.Timeout _ ->
    Session_store.Transport_interrupted
  | Runtime_claude_code.Turn_transport_interrupted _ ->
    Session_store.Transport_interrupted
  | Runtime_claude_code.Invalid_config _
  | Runtime_claude_code.Protocol_error _
  | Runtime_claude_code.Unsupported_control_request _ ->
    Session_store.Protocol_failed
  (* No recovery kind names a host exception. Its disposition is the one
     Protocol_failed carries -- Ambiguous: what the client did is unknown --
     and the record's detail names the exception. *)
  | Runtime_claude_code.Unhandled_exception _ -> Session_store.Protocol_failed
  (* Pre-initialize org-config unavailability failed before the CLI opened or
     touched the resumed session and before any input was sent: releasing as
     [Pre_dispatch_failed] restores the previous settled session instead of
     discarding it for a fresh cold start. *)
  | Runtime_claude_code.Startup_refused { reason; api_error_status; detail = _ } ->
    if startup_refused_is_transient_unavailability ~reason ~api_error_status
    then Session_store.Pre_dispatch_failed
    else Session_store.Provider_rejected
  | Runtime_claude_code.Subscription_required _
  | Runtime_claude_code.Turn_failed _
  | Runtime_claude_code.Turn_failed_with_observation _
  | Runtime_claude_code.Quota_blocked _ ->
    Session_store.Provider_rejected
  | Runtime_claude_code.Context_window_exceeded
      { tool_effect_attempted; response_emitted; _ } ->
    (* Same activity axis as [context_overflow_retry_safe] above: an
       observation-free overflow exhausted the in-run shrink floor; observed
       response/tool activity instead fenced the retry. Both retain recovery
       on the same identity, but only the former establishes floor rejection. *)
    Session_store.Input_rejected
      (if tool_effect_attempted || response_emitted
       then Session_store.Effect_fenced
       else Session_store.Bootstrap_floor_exceeded)
  | Runtime_claude_code.Stopped_by_host _ -> Session_store.Protocol_failed
;;

(* A Gate continuation may only resume the session it was captured in. When
   that session refuses the resume as a context overflow, the vendor's own
   conversation is taken as full: shrinking history does not change the
   resume prompt, and no fresh start may carry the continuation. Retained
   receipts in the resume prompt can be what overflows instead; that case is
   recorded the same way (RFC retained-results-carrier-shrinks-to-an-address
   §5.4). That is not an input rejection an operator can retry --
   [Retry_previous] would send into the same full session -- so it is
   recorded [Vendor_session_full]: the continuation
   ends for good ({!Keeper_direct_gate_continuation.failed_run_end} reads it) and
   the next ordinary turn supersedes it with a fresh session. Whether a
   response or tool effect was observed first is kept in the record. *)
let recovery_failure_of_attempt ~session_mode ~gate_continuation error =
  match session_mode, gate_continuation, error with
  | ( Runtime_claude_code.Resume _
    , true
    , Runtime_claude_code.Context_window_exceeded
        { tool_effect_attempted; response_emitted; _ } ) ->
    Session_store.Vendor_session_full
      (if tool_effect_attempted || response_emitted
       then Session_store.Activity_observed
       else Session_store.No_activity_observed)
  | ( ( Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved
      | Runtime_claude_code.Resume _ )
    , (true | false)
    , ( Runtime_claude_code.Invalid_config _
      | Runtime_claude_code.Spawn_refused _
      | Runtime_claude_code.Protocol_error _
      | Runtime_claude_code.Subscription_required _
      | Runtime_claude_code.Unsupported_control_request _
      | Runtime_claude_code.Turn_transport_interrupted _
      | Runtime_claude_code.Context_window_exceeded _
      | Runtime_claude_code.Turn_failed _
      | Runtime_claude_code.Turn_failed_with_observation _
      | Runtime_claude_code.Startup_refused _
      | Runtime_claude_code.Stopped_by_host _
      | Runtime_claude_code.Quota_blocked _
      | Runtime_claude_code.Process_exited _
      | Runtime_claude_code.Unhandled_exception _
      | Runtime_claude_code.Timeout _ ) ) ->
    recovery_failure_of_client_error error
;;

(* [Pre_dispatch_failed] is only valid while the durable claim is still in
   [Start] (before [on_session_ready] promoted it to [Active] or
   [Turn_inflight]). Downgrade any later phase to [Provider_rejected] so an
   already-admitted session never auto-releases as transient. *)
let guard_pre_dispatch_phase ~phase failure =
  match failure with
  | Session_store.Pre_dispatch_failed ->
    (match phase with
     | Session_store.Start _ -> Session_store.Pre_dispatch_failed
     | Session_store.Ready
     | Session_store.Active _
     | Session_store.Turn_inflight _
     | Session_store.Recovery_required _
     | Session_store.Settled _ -> Session_store.Provider_rejected)
  | Session_store.Spawn_resources_busy
  | Session_store.Spawn_refused_same_input
  | Session_store.Spawn_failed_cause_unknown
  | Session_store.Owner_stopped_turn
  | Session_store.Retryable_turn_failed
  | Session_store.Transport_interrupted
  | Session_store.Protocol_failed
  | Session_store.Provider_rejected
  | Session_store.Input_rejected _
  | Session_store.Host_hook_failed
  | Session_store.State_persistence_failed
  | Session_store.Process_restarted
  | Session_store.Vendor_session_full _ -> failure
;;

(* Same inclusive convention as [api_usage_of_turn_usage], for the input side
   of the newest request only. Preserve each reported component even when
   the other is missing. *)
let request_context_of_request_input (input : Runtime_claude_code.request_input)
  : Runtime_observation.request_context
  =
  { input_tokens =
      input.input_tokens + input.cache_creation_input_tokens + input.cache_read_input_tokens
  ; cache =
      (match
         ( input.reported_cache_creation_input_tokens
         , input.reported_cache_read_input_tokens )
       with
       | None, None -> None
       | cache_creation_input_tokens, cache_read_input_tokens ->
         Some { cache_creation_input_tokens; cache_read_input_tokens })
  ; output_tokens = None (* an assistant frame's output is a streaming snapshot *)
  ; provenance = Turn_input_provenance.Measured_request
  }
;;

let completed_turn_response ~latency_ms ~turn_id ~model ~text ~turn_total
  : Agent_core.Types.api_response
  =
  { Agent_core.Types.id = turn_id
  ; model
  ; unreadable_tool_uses = []
  ; stop_reason = EndTurn
  ; content = [ Text text ]
  ; usage = Option.map api_usage_of_turn_usage turn_total
  ; telemetry =
      Some
        { Agent_core.Types.default_inference_telemetry with
          request_latency_ms = Some latency_ms
        ; canonical_model_id = Some model
        ; reported_cache_usage =
            Option.map reported_cache_usage_of_turn_usage turn_total
        }
  }
;;

module For_testing = struct
  let claude_error_to_core_error_for_account ~account error =
    claude_error_to_core_error ~account error
  let claude_error_to_core_error error = claude_error_to_core_error error
  let request_context_of_request_input = request_context_of_request_input
  let completed_turn_response = completed_turn_response

  let observe_stream_native_action ~turn_count ~observe event =
    match
      claude_stream_callback
        ~keeper_name:"test"
        ~quota_scope:(Runtime_quota_window.scope_of_claude_code_home None)
        ~raw_trace_run:None
        ~turn_count
        ~on_native_action:(Some observe)
        ~on_usage_report:None
        ~position:Keeper_usage_resolution.Fresh
        ~on_compacted:(fun () -> ())
        None
    with
    | Some callback -> callback event
    | None -> invalid_arg "native observer did not install Claude stream callback"
  ;;
  let host_stop_turn_identity = host_stop_turn_identity
  let recovery_failure_of_client_error = recovery_failure_of_client_error
  let recovery_failure_of_attempt = recovery_failure_of_attempt

  let start_seed_projection ~input_source ~capacity_bytes ?carried_front_seed ?librarian_front ?on_carried_front
        ~turn_start ?on_model_input_window_observation ~keeper_name ~runtime_id messages
    =
    model_input_projection_for_capacity ~input_source
      ~session_mode:Runtime_claude_code.Start
      ~capacity_bytes
      ~observed_capacity:(ref Capacity.empty)
      ?on_model_input_window_observation
      ?carried_front_seed
      ?librarian_front
      ?on_carried_front
      ~turn_start
      ~first_message:0
      ~base_path:Keeper_registry.For_testing.unregistered_base_path
      ~keeper_name
      ~runtime_id
      None
      messages
  ;;

  let unbounded_capacity_bytes = unbounded_model_input_capacity_bytes

  let observe_resume_shrink_capacity ~input_source ~capacity_bytes ~turn_start
        ~keeper_name ~runtime_id messages
    =
    let observed_capacity = ref Capacity.empty in
    let* _ =
      model_input_projection_for_capacity ~input_source
        ~session_mode:(Runtime_claude_code.Resume { session_id = "test-session" })
        ~capacity_bytes
        ~observed_capacity
        ~turn_start
        ~first_message:0
        ~base_path:Keeper_registry.For_testing.unregistered_base_path
        ~keeper_name
        ~runtime_id
        None
        messages
    in
    let observation = !observed_capacity in
    Ok (observation.next_capacity_bytes, observation.floor_capacity_bytes)
  ;;
end

(* The same-run shrink
   retry is the one re-entry an input rejection admits. [on_shrink_retry]
   fires only after the sequence verified every authority condition — a typed
   observation-free overflow (the only shape mapped to [Api ContextOverflow]
   in [claude_error_to_core_error]) and a strictly smaller next capacity — so
   consuming the just-written [Input_rejected] recovery with
   an explicit recovery resolution cannot bypass the fence: a
   next-cycle replay never passes through that callback, and [Effect_fenced]
   recoveries are never resolved here because an effect-observed overflow is
   never retry-safe. A failed resolution is not retried here; the next
   attempt's claim surfaces the refusal instead. *)
(* The retry is always a fresh start. A resume sends the vendor session the
   same prompt at every capacity, so only a start carries the shrunk range;
   an attempt bound to its previous session (a Gate continuation) is never
   authorized to shrink-retry, see [context_overflow_retry_safe]. *)
let resolve_input_rejected_for_shrink_retry ~base_path ~keeper_name ~runtime_id ()
  =
  match Session_store.load_for_runtime ~base_path ~keeper_name ~client_kind:Claude_code ~runtime_id with
  | Error _ -> ()
  | Ok
      ( Some
          ({ Session_store.phase = Recovery_required
                           { failure = Input_rejected Bootstrap_floor_exceeded
                           ; recovery_id
                           ; _
                           }
             ; runtime_id = stored_runtime_id
             ; _
             } as expected ) )
    when String.equal stored_runtime_id runtime_id ->
    (match
       Session_store.resolve_recovery
         ~base_path
         ~keeper_name
         ~expected
         ~recovery_id
         ~resolution:Session_store.Restart_fresh
         ~resolved_by:"context-overflow-shrink-retry"
         ~resolved_at:(Time_compat.now ())
     with
     | Ok _ -> ()
     | Error _ -> ())
  | Ok None
  | Ok
      (Some
        { Session_store.phase =
            ( Ready | Start _ | Active _ | Turn_inflight _ | Settled _ )
        ; _
        })
  | Ok
      (Some
        { Session_store.phase =
            Recovery_required
              { failure =
                  ( Pre_dispatch_failed
                  | Spawn_resources_busy
                  | Spawn_refused_same_input
                  | Spawn_failed_cause_unknown
                  | Owner_stopped_turn
                  | Retryable_turn_failed
                  | Transport_interrupted
                  | Protocol_failed
                  | Provider_rejected
                  | Input_rejected (Bootstrap_floor_exceeded | Effect_fenced)
                  | Host_hook_failed
                  | State_persistence_failed
                  | Process_restarted
                  | Vendor_session_full _ )
              ; _
              }
        ; _
        }) -> ()
;;

let recording_effect_attempt ~effect_cell =
  Keeper_official_client_attempt.fence_effect_capable_call
    ~observe_effect_attempted:(fun () -> Effect_cell.attempted effect_cell)
;;

(* Under [none] and [read] ([Granted _]) with no declared MCP server, the CLI
   may run only the read-only built-ins its [--tools] list grants, so every
   mutating effect of the turn passes through a MASC handler that
   [recording_effect_attempt] observes. Under [full] ([Client_default]), or
   with a declared server, the client can act out of MASC's sight from the
   moment a prompt write starts, so unknown prompt delivery, transport
   interruptions, and post-admission exits must fence same-turn failover as
   [Observation_unavailable]. *)
let note_uncertainty_beyond_masc_tools ~built_ins ~declared_servers effect_cell =
  match built_ins, declared_servers with
  | Runtime_native_tools.Granted _, [] -> ()
  | Runtime_native_tools.Granted _, _ :: _
  | Runtime_native_tools.Client_default, ([] | _ :: _) ->
    Effect_cell.unobserved effect_cell
;;

(* What the stream itself shows:
   - An ungranted built-in tool call starting under [Client_default] (or
     outside [Granted names]) records [Effect_attempted].
   - Non-empty user-visible [Text_delta] emitted to a live stream consumer
     fences same-turn failover ([Observation_unavailable]) so a backup
     candidate never silently splices a duplicate reply onto already-streamed
     tokens.
   - A tool call wrapping a MASC tool is judged by its handler. *)
let observe_stream_effect ~built_ins ~live_stream_consumer ~streamed_user_text
    ~effect_cell (event : Runtime_claude_code.stream_event) =
  match event with
  | Runtime_claude_code.Text_delta { text; _ } ->
    if live_stream_consumer && not (String.equal text "")
    then (
      streamed_user_text := true;
      Effect_cell.unobserved effect_cell)
  | Runtime_claude_code.Native_tool_started
      { Runtime_native_tools.origin = Runtime_native_tools.Mcp_wrapper; _ } -> ()
  | Runtime_claude_code.Native_tool_started
      { Runtime_native_tools.origin = Runtime_native_tools.Built_in; tool_name; _ } ->
    (match built_ins, tool_name with
     | Runtime_native_tools.Granted names, Some name ->
       if not (List.mem name names) then Effect_cell.attempted effect_cell
     | Runtime_native_tools.Granted _, None
     | Runtime_native_tools.Client_default, (Some _ | None) ->
       Effect_cell.attempted effect_cell)
  | Runtime_claude_code.Turn_started _
  | Runtime_claude_code.Thinking_delta _
  | Runtime_claude_code.Child_content_observed _
  | Runtime_claude_code.Content_block_stopped _
  | Runtime_claude_code.Dynamic_tool_started _
  | Runtime_claude_code.Dynamic_tool_finished _
  | Runtime_claude_code.Native_tool_finished _
  | Runtime_claude_code.Native_tool_progress _
  | Runtime_claude_code.Native_task_observed _
  | Runtime_claude_code.Usage_windows_reported _
  | Runtime_claude_code.Provider_retry_observed _
  | Runtime_claude_code.Conversation_compacted
  | Runtime_claude_code.Usage_reported _
  | Runtime_claude_code.Turn_finished _ -> ()
;;

(* Only a positive HTTP-status witness from the submitted turn is an
   observed provider rejection. A startup refusal or the CLI's own quota
   verdict without that status cannot establish it. *)
let provider_http_failure_status (error : Runtime_claude_code.error) =
  match error with
  | Turn_failed_with_observation { api_error_status; _ }
  | Quota_blocked { api_error_status; _ } ->
      (match api_error_status with
       | Some status when status >= 400 && status <= 599 -> Some status
       | Some _ | None -> None)
  | Invalid_config _ | Spawn_refused _ | Protocol_error _ | Subscription_required _
  | Unsupported_control_request _ | Turn_transport_interrupted _ | Context_window_exceeded _
  | Turn_failed _ | Startup_refused _ | Stopped_by_host _ | Process_exited _
  | Unhandled_exception _ | Timeout _ -> None
;;

let run_without_lifecycle ~response_clock ~continuation_channel ~on_guidance_prepared ~input_source ~result_scope ~media_store ~official_task_reference ~composed_context ~accepts_image_input ~on_session_settled ~on_results_ready ~input_write_started ~on_input_never_sent ~retained_results ~minimal_anchor_only_latched ~rollover_eviction_active ~required_native_posture ~official_client_continuation ~runtime_id ~autocompact_window ~configured_reasoning_effort ~quota_scope ~keeper_name ~keeper_turn_id
    ~pre_tool_rejects ~base_path ~goal ~goal_blocks ~system_prompt
    ~tools ~loading_plan ~initial_messages ~model_input_projection_for
    ~on_transmitted_model_input ~hooks ~context_injector
    ~context ~terminal_effect_state ~event_bus ~raw_trace ~live_stream_consumer ~on_event ~effect_cell
    ~context_overflow_retry_safe
    ~on_official_client_tool_boundary ~on_official_client_result_handoff ~on_native_action ~on_native_tool_progress ~on_native_tool_completion ~on_native_task_observation ~on_child_content_observation
    ~on_provider_retry ~on_usage_report ~on_tool_execution ~on_failed_execution
    ~(account : Runtime_claude_code.authorized_account) ~(config : Runtime_execution.claude_code) =
  on_results_ready None;
  context_overflow_retry_safe := false;
  match Eio_context.get_env_opt (), Eio_context.get_clock_opt () with
  | None, _ ->
    Error
      (config_error
         ~field:"eio_env"
         "Claude Code runtime requires the initialized Eio standard environment")
  | _, None ->
    Error
      (config_error
         ~field:"eio_clock"
         "Claude Code runtime requires the initialized Eio clock")
  | Some env, Some clock ->
    let* git_author_environment =
      Keeper_id.Keeper_name.of_string keeper_name
      |> Result.map Host.git_author_environment
      |> Result.map_error (config_error ~field:"keeper_name")
    in
    let hooks =
      match hooks with
      | Some hooks -> hooks
      | None -> Agent_core.Hooks.empty
    in
    let receipts =
      Option.map
        (fun notify ->
           Keeper_official_client_tool_receipts.create
             ~delivery:Keeper_official_client_tool_receipts.Immediate
             ~notify)
        on_tool_execution
    in
    let hooks =
      match receipts with
      | Some receipts -> Keeper_official_client_tool_receipts.hooks receipts hooks
      | None -> hooks
    in
    let owner_epoch = Session_store.process_epoch () in
    let* stored_session =
      Session_store.load_reconciled_for_runtime
        ~base_path
        ~keeper_name
        ~client_kind:Claude_code
        ~runtime_id
        ~current_owner_epoch:owner_epoch
        ~required_at:(Time_compat.now ())
    in
    let* claim_plan =
      match
        Session_store.plan_claim
          ~expected:stored_session
          ~client_kind:Claude_code
          ~runtime_id
      with
      | Ok plan -> Ok plan
      | Error error -> Error (Session_store.core_error_of_claim_error error)
    in
    let superseded_rejection =
      Session_store.superseded_input_rejection
        ~expected:stored_session
        ~client_kind:Claude_code
        ~runtime_id
    in
    let minimal_anchor_only =
      match superseded_rejection with
      | Session_store.Superseding_bootstrap_floor_exceeded ->
        rollover_eviction_active := true;
        if not !minimal_anchor_only_latched
        then (
          minimal_anchor_only_latched := true;
          Log.Keeper.info ~keeper_name
            "Claude Code superseding Input_rejected(Bootstrap_floor_exceeded) with minimal anchor-only fresh start runtime=%s"
            runtime_id);
        true
      | Session_store.Superseding_effect_fenced ->
        rollover_eviction_active := true;
        Log.Keeper.info ~keeper_name
          "Claude Code superseding Input_rejected(Effect_fenced) on next turn into fresh session runtime=%s"
          runtime_id;
        !minimal_anchor_only_latched
      | Session_store.Not_superseding_input_rejection -> !minimal_anchor_only_latched
    in
    let* native_posture =
      Host.resolve_native_posture
        ~posture_source:
          (Runtime_native_tools.posture_source_of_required required_native_posture)
        ~base_path
        ~keeper_name
        ~client_label:"Claude Code"
        ~default:Runtime_native_tools.claude_code_default
        ~none_supported:
          (Runtime_execution.own_tools_closed
             (Runtime_execution.own_tools ~measured:None (Claude_code config)))
    in
    (* Claude Code reads without asking inside its cwd and, under
       [--permission-mode dontAsk], refuses a read outside it. The base path
       holds the server's own files under [.masc], so the cwd is the Keeper's
       own folder, as for Codex and ACP (#39314, #39444).
       RFC-a-keeper-built-in-tool-reads-only-its-own-folder §1.1, §3.1. *)
    let* sandbox_profile, declared_servers =
      match required_native_posture with
      | Some _ -> Ok (None, false)
      | None ->
        let* defaults =
          Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
            ~base_path keeper_name
          |> Result.map_error (fun error ->
            config_error ~field:"keeper.sandbox_profile"
              (Keeper_types_profile.keeper_toml_load_error_to_string error))
        in
        Ok
          ( defaults.sandbox_profile
          , match defaults.mcp_servers with
            | [] -> false
            | _ :: _ -> true )
    in
    (* Built-in reads and the declared MCP servers Claude Code launches do
       not pass masc: their writers go on the session record before the turn
       runs (RFC a-turn-that-read-others-text-asks-before-acting-outward §3.5).
       A turn with no masc tool launches no declared server; it still records
       them, which only asks more. *)
    let* () =
      Keeper_tool_entry.record_native_reads ~base_path ~input_source ~declared_servers
        native_posture
    in
    let* native_cwd =
      Keeper_native_cwd.resolve ~config_dir:(Env_config_core.masc_config_dir_opt ())
        ~base_path ~keeper_name ~sandbox_profile Keeper_native_cwd.Claude_code
      |> Result.map_error (config_error ~field:"claude_code.native_workspace")
    in
    let* () = on_guidance_prepared () in
    (* Before the plan is read; see the same note in keeper_codex_runtime.ml.
       Claude Code keeps a session under the folder it ran in, so the folder
       enters the digest: a session from another folder is not resumed. *)
    let tool_surface_sha256 =
      Session_store.tool_surface_sha256
        ?account_home:(Some (Runtime_official_account.home (Runtime_account_access.account account)))
        ~native_cwd ~native_posture tools
    in
    let* () = match official_client_continuation with
      | None -> Ok ()
      | Some checkpoint ->
        Keeper_official_client_session_store.validate_continuation ~checkpoint
          ~expected:stored_session ~client_kind:Claude_code ~runtime_id ~tool_surface_sha256
        |> Result.map_error (fun (_ : string) ->
          Keeper_official_client_session_refusal.core_error Keeper_official_client_session_refusal.Gate_continuation_unresumable) in
    let claim_plan =
      Session_store.reconcile_tool_surface claim_plan ~tool_surface_sha256
    in
    (* A sessionless input (a completion review, a Slack guest walk) sends
       its seed whole every time and is never resumed, so the client keeps
       no transcript of it: a guest walk's would hold the guest's words in
       the account home. It starts even when the store holds a settled
       session under this base path and name: a sessionless input continues
       no earlier session. It settles nothing either ([release_unsaved]), so
       that session stays for the next Keeper history input. *)
    let session_mode =
      match input_source, claim_plan.previous_settlement with
      | Keeper_request_source.Sessionless _, (None | Some _) ->
        Runtime_claude_code.Start_unsaved
      | Keeper_request_source.Keeper_history _, None -> Runtime_claude_code.Start
      | Keeper_request_source.Keeper_history _, Some { session_id; _ } ->
        Runtime_claude_code.Resume { session_id }
    in
    let turn_count = claim_plan.turn_count in
    let* historical_task_message = match official_task_reference with
      | None -> Ok None
      | Some reference -> Keeper_official_task_reference.message
          ~current:official_client_continuation reference
        |> Result.map Option.some
        |> Result.map_error Keeper_official_client_session_refusal.core_error in
    let initial_messages = Option.to_list historical_task_message @ initial_messages in
    let* prepared =
      Host.prepare_turn
        ~composed_context
        ~configured_reasoning_effort
        ~runtime_label
        ~keeper_name
        ~turn_count
        ~system_prompt
        ~tools
        ~initial_messages
        ~model_input_projection:None
        ~hooks:(Some hooks)
    in
    (* A local input error must stop the lane even on a signed-out home.
       Check the goal and the tools selected by the hooks before asking the
       client about this account. *)
    let* goal, images =
      match goal_blocks with
      | None -> Ok (goal, [])
      | Some blocks ->
        Host.text_and_images_of_blocks
          ~media_store ~runtime_label ~field:"goal_blocks" blocks
    in
    let terminal_error = ref None in
    let* (host_dynamic_tools, _) =
      Host.dynamic_tools
        ~continuation_channel
        ~result_scope:None
        ~arrived_stimuli:Host.Arrived_stimuli_disabled
        ~content_transport:Runtime_official_client_tool.Mcp
        ~accepts_image_input
        (* These lanes drive a provider CLI that has no place to show an
           operator prompt mid-turn, so a decision asking for one is rejected
           rather than admitted. *)
        ~tool_approval:None
        ~runtime_label
        ~keeper_name
        ~turn_count
        ~tools:prepared.tools
        ~loading_plan
        ~hooks
        ~event_bus
        ~context_injector
        ~context
        ~terminal_effect_state
        ~terminal_error
        ~pre_tool_rejects
        ~raw_trace_run:None
        ?on_tool_boundary:on_official_client_tool_boundary
        ~on_result_handoff:on_official_client_result_handoff
        ()
    in
    let dynamic_tools =
      List.map (recording_effect_attempt ~effect_cell) host_dynamic_tools
    in
    let* () =
      Runtime_claude_code.validate_turn_inputs ~dynamic_tools ~images
      |> Result.map_error (claude_error_to_core_error ~account)
    in
    (* A signed-out home cannot take this input. Check it after the host
       has validated the hook result, before projecting history or loading
       retained results. Only the current attempt owns this admission. *)
    (* Declared servers belong to the Keeper's own turns. A sessionless input
       (a completion review, a Slack guest) runs without them, and a review
       runs under a disposable name that has no TOML to read. A turn that gets
       no masc tool (a runtime without tool support, [tools.masc_enabled =
       false], a person Keeper turn) gets no declared server either. *)
    let* mcp_servers =
      match input_source, required_native_posture with
      | Keeper_request_source.Sessionless _, (None | Some _)
      (* A program-defined posture reads no declaration from the Keeper TOML. *)
      | Keeper_request_source.Keeper_history _, Some _ -> Ok []
      | Keeper_request_source.Keeper_history _, None ->
        let* defaults =
          Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
            ~base_path
            keeper_name
          |> Result.map_error (fun load_error ->
            config_error
              ~field:"keeper.tools.mcp_servers"
              (Keeper_types_profile.keeper_toml_load_error_to_string load_error))
        in
        (match host_dynamic_tools, defaults.mcp_servers with
         | [], [] -> Ok []
         | [], _ :: _ ->
           Log.Keeper.warn
             ~keeper_name
             "declared MCP servers are not launched: this turn has no masc tool";
           Ok []
         | _ :: _, ([] | _ :: _) -> Ok defaults.mcp_servers)
    in
    let process_config : Runtime_claude_code.config =
      { cli_path = config.cli_path
      ; mcp_servers
      ; cwd = native_cwd
      ; model = config.model
      ; native = native_posture
      ; system_prompt = None
      ; admission_timeout_s = config.timeout_s
        (* A keeper turn is a conversation, not a schema contract: nothing
           downstream parses its text against a domain schema. *)
      ; output_schema = None
      ; autocompact_window
      ; git_author_environment
      }
    in
    let process_mgr = (Posix_spawn_process_mgr.foreground_mgr ~clock
      ~grace_seconds:Process_eio.child_exit_grace_seconds) in
    let process_cwd = Eio.Path.(Eio.Stdenv.fs env / native_cwd) in
    let* admitted_subscription =
      match
        Runtime_claude_code.probe_subscription
          ~mgr:process_mgr
          ~clock
          ~cwd:process_cwd
          ~account
          process_config
      with
      | Ok subscription -> Ok subscription
      | Error error -> Error (admission_probe_error_to_core_error ~account error)
    in
    let* prepared =
      Host.project_turn_history
        ~runtime_label
        ~model_input_projection:
          (model_input_projection_for
             ~minimal_anchor_only
             ~history_prefix:(Option.to_list historical_task_message)
             session_mode)
        prepared
    in
    let* () = Keeper_official_task_reference.require_preserved
      ~reference:historical_task_message prepared.messages
      (* The host's own model-input projection removed the reference it was
         given: a MASC contract break, not a setting or a session state. *)
      |> Result.map_error internal_error in
    (* Every attempt of the run carries the snapshot its first attempt loaded,
       in the form the run holds by then, and acknowledges that snapshot (RFC
       retained-results-carrier-shrinks-to-an-address §5.1, §6.1). The form is
       by address from the start when the run supersedes a size rejection, and
       otherwise once the capacity-refusal hook switched it. *)
    let* tool_outbox, retained_carrier =
      Keeper_official_client_retained_results.load
        ~keeper_name
        ~superseded:
          (Session_store.superseded_size_refusal
             ~expected:stored_session
             ~client_kind:Claude_code
             ~runtime_id)
        retained_results
      |> Result.map_error internal_error in
    let prepared = {prepared with Host.messages = prepared.messages
      @ Option.to_list (Keeper_client_tool_outbox.carrier_message retained_carrier)} in
    let started_at = Time_compat.now () in
    let* system_messages, history = project_messages ~started_at prepared.messages in
    let snapshot_messages =
      List.filter (fun message -> not (Host.is_composed_system_context message))
        prepared.messages in
    (* Claude Code resumes with the system prompt it recorded at the session's
       first launch ([--system-prompt-snapshot on], pinned by
       [Runtime_claude_code.command]): every later
       request and resume sends that record as-is until the conversation is
       compacted, whatever [--system-prompt-file] holds. What changes per turn
       or per operation -- the context carrier's blocks, the Librarian working
       state and the historical task reference ({!Host.is_carried_on_resume})
       -- is therefore sent in front of the resume prompt, and the canonical
       conversation, which the vendor session already holds, is not sent. The
       session also keeps every resume prompt as history, so a carried context
       goes out only when the session does not already hold it as sent
       ({!Host.resume_prompt}). What it holds is read from the frontier the
       resumed settlement acknowledged; a start holds everything it composed.
       The frontier and the input report say so. *)
    let composed_context = prepared.composed_context in
    let prompt, held_context =
      match session_mode with
      | Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved ->
        ( Host.start_prompt prepared
            (initial_turn_prompt ~session_started_at:started_at ~history ~goal)
        , Host.start_held_context ~turn_observation:prepared.turn_observation
            ?composed_context prepared.messages )
      | Runtime_claude_code.Resume { session_id } ->
        let goal =
          Keeper_turn_bridge.prepend_resume_handoff
            ~input_source
            ~base_path
            ~keeper_name
            ~client_kind:Keeper_semantic_execution.Claude_code
            ~runtime_id
            ~session_id
            ~goal
        in
        let delivery =
          Host.resume_prompt
            ~goal
            ~held:(Session_store.held_context_for_resume claim_plan ~expected:stored_session)
            ~turn_observation:prepared.turn_observation
            ?composed_context
            prepared.messages
        in
        delivery.prompt, delivery.held_context
    in
    let context_frontier : Session_store.context_frontier =
      {message_count=List.length snapshot_messages;
       delivery=(match session_mode with
         | Start | Start_unsaved -> Prepared_start_context
         | Resume _ -> Held_by_vendor_session);
       acknowledged_turn=None; held_context} in
    let report_transmitted_input () =
      on_transmitted_model_input
        (match session_mode with
         | Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved ->
           Host.Whole_input_transmitted prepared.messages
         | Runtime_claude_code.Resume _ -> Host.Held_by_client_session)
    in
    (* A resume file only takes effect once the conversation is compacted and
       the client records a new prompt. It keeps out what the resume prompt
       carries, so that record never holds a stale copy of it. *)
    let system_file_messages =
      match session_mode with
      | Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved -> system_messages
      | Runtime_claude_code.Resume _ ->
        prepared.messages
        |> List.filter_map (fun (message : Agent_core.Types.message) ->
          match message.role with
          | Agent_core.Types.System when not (Host.is_carried_on_resume message) ->
            Some (Host.encode_history_message message)
          | Agent_core.Types.System
          | Agent_core.Types.User
          | Agent_core.Types.Assistant
          | Agent_core.Types.Tool -> None)
    in
    (* [None] means "masc named no system prompt, take the client's built-in
       one" since #33072 stopped passing [--system-prompt ""]. The probe and
       fusion callers build [None] directly and do not pass through this
       path. This composition always carries [prepared.system_prompt], which
       [Host.prepare_turn] refused when blank, so the joined text is never
       empty (#33165). *)
    let system_prompt =
      Some
        ((prepared.system_prompt :: system_file_messages)
         |> List.filter (fun text -> String.trim text <> "")
         |> String.concat "\n\n"
         |> String.trim)
    in
    let client_config = { process_config with system_prompt } in
    let* () =
      Runtime_claude_code.validate_prompt client_config ~session_mode ~prompt
      |> Result.map_error (claude_error_to_core_error ~account)
    in
    (* Claude Code owns the native vocabulary. The prepared intent reaches
       that admission directly, independent of a bare HTTP catalog row.
       The same admitted value feeds raw trace and native argv. *)
    let effective_reasoning_effort =
      Option.map Runtime_claude_code.cli_admitted_reasoning_effort
        prepared.reasoning_effort
    in
    (match prepared.reasoning_effort, effective_reasoning_effort with
     | Some asked, Some snapped
       when Llm_provider.Reasoning_effort.compare asked snapped <> 0 ->
       Log.Keeper.info
         ~keeper_name
         "%s reasoning effort snapped to the CLI vocabulary: model=%s asked=%s effective=%s"
         runtime_label
         (Option.value config.model ~default:runtime_id)
         (Llm_provider.Reasoning_effort.to_string asked)
         (Llm_provider.Reasoning_effort.to_string snapped)
     | _ -> ());
    let raw_trace_run =
      Host.start_raw_trace
        ~keeper_name
        ~raw_trace
        ~prompt
        ?model:config.model
        ?reasoning_effort:
          (Option.map
             Llm_provider.Reasoning_effort.to_string
             effective_reasoning_effort)
        ()
    in
    let* (host_dynamic_tools, result_producer) =
      Host.dynamic_tools
        ~continuation_channel
        ~result_scope:(Some result_scope)
        ~base_path
        ~arrived_stimuli:(Host.arrived_stimuli_of_input_source input_source)
        ~content_transport:Runtime_official_client_tool.Mcp
        ~accepts_image_input
        (* These lanes drive a provider CLI that has no place to show an
           operator prompt mid-turn, so a decision asking for one is rejected
           rather than admitted. *)
        ~tool_approval:None
        ~runtime_label
        ~keeper_name
        ~turn_count
        ~tools:prepared.tools
        ~loading_plan
        ~hooks
        ~event_bus
        ~context_injector
        ~context
        ~terminal_effect_state
        ~terminal_error
        ~pre_tool_rejects
        ~raw_trace_run
        ?on_tool_boundary:on_official_client_tool_boundary
        ~on_result_handoff:on_official_client_result_handoff
        ()
    in
    let produced_results = ref None in
    let close_delivery_frontier () =
      if Option.is_none !produced_results then
        produced_results := Option.map Keeper_client_tool_outbox.close_delivery_frontier result_producer
    in
    let natural_completion = ref false in
    let dynamic_tools =
      List.map (recording_effect_attempt ~effect_cell) host_dynamic_tools
    in
    let* claimed_session =
      match
        Session_store.claim_with_context_frontier
          ~context_frontier:(Some context_frontier)
          ~base_path
          ~keeper_name
          ~expected:stored_session
          ~client_kind:Claude_code
          ~owner_epoch
          ~runtime_id
          ~tool_surface_sha256
          ~updated_at:(Time_compat.now ())
      with
      | Ok session -> Ok session
      | Error detail ->
        let error = internal_error ("Claude Code session claim failed: " ^ detail) in
        Host.finish_raw_error ~keeper_name raw_trace_run error;
        Error error
    in
    let session_state = ref claimed_session in
    (* Set when the client reports it compacted the conversation this turn. *)
    let compacted = ref false in
    (* A compacted conversation holds a summary, not the copies it was sent,
       so the settlement records that it holds none and the next resume sends
       every carried context again. *)
    let settle_session ~session_id ~turn_id =
      if !compacted
      then
        Session_store.settle_holding
          ~held_context:[]
          ~base_path
          ~keeper_name
          ~expected:!session_state
          ~session_id
          ~turn_id
          ~updated_at:(Time_compat.now ())
      else
        Session_store.settle
          ~base_path
          ~keeper_name
          ~expected:!session_state
          ~session_id
          ~turn_id
          ~updated_at:(Time_compat.now ())
    in
    (* An unsaved start saved nothing a later launch can resume, so it settles
       nothing. Settling it would name its session as the one to resume, and
       the next Keeper history input on this base path and name would pass
       [--resume] for a session the client never wrote. The binding goes back
       to the one this claim found, byte for byte but its time, so that input
       resumes the session it had before. With no binding before the claim it
       goes back to [Ready] with no turn and no frontier, which a claim plans
       as it plans no binding. Nothing is published as settled: no session of
       this run can be continued. *)
    let release_unsaved ~expected =
      let restore =
        match stored_session with
        | Some binding -> binding
        | None ->
          { expected with
            Session_store.phase = Ready
          ; turn_count = 0
          ; context_frontier = None
          }
      in
      Session_store.revert_claim
        ~base_path
        ~keeper_name
        ~expected
        ~restore
        ~reverted_at:(Time_compat.now ())
    in
    let end_session ~session_id ~turn_id =
      match session_mode with
      | Runtime_claude_code.Start_unsaved ->
        Result.map
          (fun released -> session_state := released)
          (release_unsaved ~expected:!session_state)
      | Runtime_claude_code.Start | Runtime_claude_code.Resume _ ->
        Result.map
          (fun settled ->
             session_state := settled;
             on_session_settled settled)
          (settle_session ~session_id ~turn_id)
    in
    let recovery_failure = ref Session_store.Transport_interrupted in
    let state_persistence_failed = ref false in
    let update_session label transition =
      match transition !session_state with
      | Ok next ->
        session_state := next;
        Ok ()
      | Error detail ->
        state_persistence_failed := true;
        recovery_failure := Session_store.State_persistence_failed;
        Error (Printf.sprintf "Claude Code session %s failed: %s" label detail)
    in
    let require_recovery detail =
      match !session_state with
      | { Session_store.phase = (Ready | Settled _ | Recovery_required _); _ } ->
        Ok ()
      | ({ Session_store.phase = (Start _ | Active _ | Turn_inflight _); _ } as expected) ->
        (match
           Session_store.require_recovery
             ~base_path
             ~keeper_name
             ~expected
             ~failure:!recovery_failure
             ~detail
             ~required_at:(Time_compat.now ())
         with
         | Ok recovery ->
           session_state := recovery;
           Ok ()
         | Error detail -> Error detail)
    in
    (* A transient failure of an unsaved run reverts its claim as the run's
       end does: a transient release would keep this run's tool surface and
       frontier on the session the claim found, and the next Keeper history
       input would not resume it. *)
    let settle_failed_claim detail =
      match Session_store.failure_disposition !recovery_failure with
      | Transient ->
        (match !session_state with
         | { phase = (Ready | Settled _ | Recovery_required _); _ } -> Ok ()
         | ({ phase = (Start _ | Active _ | Turn_inflight _); _ } as expected) ->
           let released =
             match session_mode with
             | Runtime_claude_code.Start_unsaved -> release_unsaved ~expected
             | Runtime_claude_code.Start | Runtime_claude_code.Resume _ ->
               Session_store.release_transient
                 ~base_path
                 ~keeper_name
                 ~expected
                 ~failure:!recovery_failure
                 ~released_at:(Time_compat.now ())
           in
           Result.map (fun released -> session_state := released) released)
      | Ambiguous | Fatal -> require_recovery detail
    in
    (* Same gap #28101 closed for Codex, on the other official-client path. A
       claude_code turn resumes a server-side session, so the accumulated
       conversation is not held here and cannot be measured from this process.
       What this process does send every turn - the prompt, the system prompt
       and the tool declarations - is measurable, and a live refusal says that
       part alone is the problem: a live Keeper was told the request is ~2,226,104
       tokens against a 1,000,000 limit while "this conversation is only
       ~1,094,432 tokens - the rest is system prompt, tool definitions, and
       attachment content" (#27427). Recording the half this process controls
       is what lets that sentence be checked against a number rather than
       believed. Sizes are bytes this process holds, not provider tokens.

       [tool_surface_bytes] counts every declared tool, including those behind
       Claude Code's tool search ([ENABLE_TOOL_SEARCH=true]), so it is an upper
       bound on what the model reads. [upfront_*] is the share declared
       [Upfront], which Claude Code keeps in context from the start. *)
    let upfront_tools = Runtime_official_client_tool.upfront_tools dynamic_tools in
    Log.Keeper.info
      ~keeper_name
      "%s turn composition: mode=%s prompt_bytes=%d system_prompt_bytes=%d \
       tools=%d tool_surface_bytes=%d upfront_tools=%d upfront_bytes=%d"
      runtime_label
      (match session_mode with
       | Runtime_claude_code.Start -> "start"
       | Runtime_claude_code.Start_unsaved -> "start_unsaved"
       | Runtime_claude_code.Resume _ -> "resume")
      (String.length prompt)
      (Option.fold ~none:0 ~some:String.length client_config.Runtime_claude_code.system_prompt)
      (List.length dynamic_tools)
      (Runtime_claude_code.dynamic_tool_bytes dynamic_tools)
      (List.length upfront_tools)
      (Runtime_claude_code.dynamic_tool_bytes upfront_tools);
    let started_at = Time_compat.now () in
    let settle_host_stop ~latest_request_input stop =
      match (!session_state).Session_store.phase with
      | Turn_inflight { session_id; turn_id; _ } ->
        let turn_id =
          Option.value
            turn_id
            ~default:(host_stop_turn_identity ~session_id ~turn_count)
        in
        let* () =
          match turn_id, (!session_state).phase with
          | turn_id, Turn_inflight { turn_id = None; _ } ->
            update_session "host-stop turn identity transition" (fun expected ->
              Session_store.mark_turn_started
                ~base_path
                ~keeper_name
                ~expected
                ~session_id
                ~turn_id
                ~turn_count
                ~updated_at:(Time_compat.now ()))
            |> Result.map_error internal_error
          | _, Turn_inflight { turn_id = Some _; _ } -> Ok ()
          (* The phase carries six constructors and the entry guard admits
             three, so this arm is reachable by [Start] and [Active] as well as
             by anything a concurrent transition leaves behind. It was
             [assert false]: a claim of unreachability the compiler cannot
             check, in a chain that already returns [Error]. Returning one
             loses nothing the assert provided and does not take the process
             with it -- masc#28983's shape, where a wildcard promise became an
             Assert_failure at run time. *)
          | ( _
            , (( Session_store.Ready
               | Session_store.Start _
               | Session_store.Active _
               | Session_store.Recovery_required _
               | Session_store.Settled _ ) as other) ) ->
            let phase_name =
              match other with
              | Session_store.Ready -> "Ready"
              | Session_store.Start _ -> "Start"
              | Session_store.Active _ -> "Active"
              | Session_store.Turn_inflight _ -> "Turn_inflight"
              | Session_store.Recovery_required _ -> "Recovery_required"
              | Session_store.Settled _ -> "Settled"
            in
            Error
              (internal_error
                 (Printf.sprintf
                    "host-stop turn identity: expected Turn_inflight, phase is %s"
                    phase_name))
        in
        let projected =
          Host.host_stop_result
            ~keeper_name
            ?keeper_turn_id
            ~runtime_id
            ~model:(Option.value config.model ~default:runtime_id)
            ~session_id
            ~turn_id
            ~provider_turn_ordinal:turn_count
            ~turns_used:turn_count
            ~latency_ms:
              (Some (Int.of_float ((Time_compat.now () -. started_at) *. 1000.0)))
            ~request_context:
              (Option.map request_context_of_request_input latest_request_input)
            stop
        in
        let* () =
          match projected with
          | Error _ -> Ok ()
          | Ok result ->
            Host.invoke_turn_completion_hooks
              ~runtime_label
              ~keeper_name
              ~turn_count
              ~hooks
              result.response
        in
        recovery_failure := Session_store.State_persistence_failed;
        (match end_session ~session_id ~turn_id with
         | Error detail ->
           Error
             (internal_error
                ("Claude Code host-stop settlement failed: " ^ detail))
         | Ok () -> projected)
      | Ready | Start _ | Active _ | Recovery_required _ | Settled _ ->
        Error
          (internal_error
             "Claude Code host stop arrived without an acknowledged provider turn")
    in
    let settle_cancellation exn =
      let backtrace = Printexc.get_raw_backtrace () in
      recovery_failure
        := (if Keeper_owner_signals.is_owner_cancel_reason exn then
              Session_store.Owner_stopped_turn
            else Session_store.Transport_interrupted);
      let detail = "Claude Code turn cancelled: " ^ Printexc.to_string exn in
      (match Eio.Cancel.protect (fun () -> settle_failed_claim detail) with
       | Ok () -> ()
       | Error recovery_detail ->
         Log.Keeper.error
           ~keeper_name
           "Claude Code cancellation recovery persistence failed: %s"
           recovery_detail);
      Eio.Cancel.protect (fun () ->
        Host.finish_raw_error ~keeper_name raw_trace_run (internal_error detail));
      Printexc.raise_with_backtrace exn backtrace
    in
    let settle_unexpected_exception exn =
      let backtrace = Printexc.get_raw_backtrace () in
      (match Session_store.failure_disposition !recovery_failure with
       | Transient -> recovery_failure := Session_store.Transport_interrupted
       | Ambiguous | Fatal -> ());
      let detail = "Claude Code turn raised unexpected exception: " ^ Printexc.to_string exn in
      (match Eio.Cancel.protect (fun () -> settle_failed_claim detail) with
       | Ok () -> ()
       | Error recovery_detail ->
         Log.Keeper.error
           ~keeper_name
           "Claude Code unexpected-exception recovery persistence failed: %s"
           recovery_detail);
      Eio.Cancel.protect (fun () ->
        Host.finish_raw_error ~keeper_name raw_trace_run (internal_error detail));
      Printexc.raise_with_backtrace exn backtrace
    in
    let turn_result =
      try
        (* This scope owns one actual CLI invocation, not the routed candidate or
           its capacity retries. Input observations precede native registration. *)
        let task_binding = match on_native_task_observation, on_child_content_observation with
          | None, None -> None
          | Some _, _ | _, Some _ -> Some (Keeper_claude_task_binding.create ()) in
        let built_ins =
          Runtime_native_tools.claude_code_built_ins
            ~mcp_resources:(process_config.mcp_servers <> [])
            native_posture
        in
        let streamed_user_text = ref false in
        let on_input_observation
            (observation : Runtime_claude_input_attribution.observation) =
          (* An interrupted user-message write has unknown delivery even when
             its timeout escapes before [on_prompt_sent]. Under a posture whose
             effects can bypass MASC ([Client_default]) that delivery is safety
             evidence; under [Granted _] no mutating built-in can run without
             MASC interception. *)
          (match observation.phase with
           | Runtime_claude_input_attribution.Write_unknown ->
             input_write_started := true;
             note_uncertainty_beyond_masc_tools
                 ~built_ins
                 ~declared_servers:process_config.mcp_servers
                 effect_cell
           | Runtime_claude_input_attribution.Written
           | Runtime_claude_input_attribution.Consumed
           | Runtime_claude_input_attribution.Settled _ ->
             input_write_started := true
           | Runtime_claude_input_attribution.Prepared -> ());
          Option.iter
            (fun binding -> Keeper_claude_task_binding.observe_input binding observation)
            task_binding
        in
        let on_bound_task = match task_binding, on_native_task_observation with
          | Some binding, Some observe -> Some (fun observation ->
              match Keeper_claude_task_binding.bind_task binding observation with
              | Ok bound -> observe bound
              | Error reason -> Log.Runtime_agent.debug
                  "Claude native task input binding unavailable: %s"
                  (Keeper_claude_task_binding.rejection_to_string reason))
          | None, _ | _, None -> None in
        let on_bound_child = match task_binding, on_child_content_observation with
          | Some binding, Some observe -> Some (fun content ->
              observe (Keeper_claude_task_binding.observe_child binding content))
          | None, _ | _, None -> None in
        let on_stream_event =
          claude_stream_callback ?receipts ?on_native_tool_progress ?on_native_tool_completion ?on_provider_retry
            ?on_native_task_observation:on_bound_task
            ?on_child_content_observation:on_bound_child
            ~keeper_name ~quota_scope ~raw_trace_run ~turn_count ~on_native_action
            ~on_usage_report
            ~position:
              (match session_mode with
               | Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved ->
                 Keeper_usage_resolution.Fresh
               | Runtime_claude_code.Resume _ -> Keeper_usage_resolution.Resumed)
            ~on_compacted:(fun () -> compacted := true)
            on_event
        in
        let on_stream_event =
          Some
            (fun event ->
              observe_stream_effect
                ~built_ins
                ~live_stream_consumer
                ~streamed_user_text
                ~effect_cell
                event;
              Option.iter (fun forward -> forward event) on_stream_event)
        in
        let prompt_sent_at = ref None in
        let terminal_received_at = ref None in
        let client_result =
           Runtime_claude_code.run_turn
             ?authorize_input:(Keeper_request_source.before_fork_write input_source on_guidance_prepared)
             ~on_protocol_result:(fun _ ->
               Keeper_official_client_attempt.Response_clock.record response_clock (Time_compat.now ()))
             ~mgr:process_mgr
             ~clock
             ~cwd:process_cwd
             ~dynamic_tools
             ?reasoning_effort:effective_reasoning_effort
             ~session_mode
             ~admitted_subscription
             ~on_session_ready:(fun ~session_id ->
               update_session "active transition" (fun expected ->
                 Session_store.mark_active
                   ~base_path
                   ~keeper_name
                   ~expected
                   ~session_id
                   ~updated_at:(Time_compat.now ())))
             ~on_prompt_sent:(fun () ->
               input_write_started := true;
               prompt_sent_at := Some (Mtime_clock.now ());
               note_uncertainty_beyond_masc_tools
                 ~built_ins
                 ~declared_servers:process_config.mcp_servers
                 effect_cell;
               report_transmitted_input ())
             ~on_turn_starting:(fun ~session_id ->
               update_session "turn-starting transition" (fun expected ->
                 Session_store.mark_turn_starting
                   ~base_path
                   ~keeper_name
                   ~expected
                   ~session_id
                   ~updated_at:(Time_compat.now ())))
             ~on_turn_started:(fun ~session_id ~turn_id ->
               update_session "turn-started transition" (fun expected ->
                 Session_store.mark_turn_started
                   ~base_path
                   ~keeper_name
                   ~expected
                   ~session_id
                   ~turn_id
                   ~turn_count
                   ~updated_at:(Time_compat.now ())))
             ~on_terminal_received:(fun () ->
               terminal_received_at := Some (Mtime_clock.now ());
               close_delivery_frontier ())
             ?on_stream_event ~on_input_observation
             ~account
             client_config
             ~prompt
             ~images
        in
        (match client_result with
         | Error (Runtime_claude_code.Stopped_by_host { stop; latest_request_input }) ->
           recovery_failure := Session_store.Host_hook_failed;
           (match stop, !terminal_error with
            | Host.Terminal_tool_boundary _, _
          when Option.is_some on_official_client_tool_boundary ->
              settle_host_stop ~latest_request_input stop
            | ( Host.Terminal_tool_boundary _
              , Some detail ) -> Error (internal_error detail)
            | ( Host.Terminal_tool_boundary _
              , None ) -> settle_host_stop ~latest_request_input stop)
         | Error
             (( Runtime_claude_code.Invalid_config _
              | Runtime_claude_code.Spawn_refused _
              | Runtime_claude_code.Protocol_error _
              | Runtime_claude_code.Subscription_required _
              | Runtime_claude_code.Unsupported_control_request _
              | Runtime_claude_code.Turn_transport_interrupted _
              | Runtime_claude_code.Context_window_exceeded _
              | Runtime_claude_code.Turn_failed _
              | Runtime_claude_code.Turn_failed_with_observation _
              | Runtime_claude_code.Startup_refused _
              | Runtime_claude_code.Quota_blocked _
              | Runtime_claude_code.Process_exited _
              | Runtime_claude_code.Unhandled_exception _
              | Runtime_claude_code.Timeout _ ) as error) ->
           (* A refused Resume sends the vendor's own conversation and the
              resume prompt, and shrinking history changes neither: the
              overflow is that conversation, or retained receipts in the
              resume prompt. The retry is therefore a fresh start, carrying
              the range of its capacity and the retained-result carrier in the
              form the capacity-refusal hook left it. A Gate continuation
              forbids that fresh start --
              it must stay in its original session -- so that turn ends on the
              typed overflow instead of respawning the same refused input. *)
           context_overflow_retry_safe :=
             (match session_mode, official_client_continuation, error with
              | Runtime_claude_code.Resume _, Some _, _ -> false
              | ( ( Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved
                  | Runtime_claude_code.Resume _ )
                , (Some _ | None)
                , Runtime_claude_code.Context_window_exceeded
                    { tool_effect_attempted = false; response_emitted = false; _ } ) ->
                true
              | ((Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved), (Some _ | None), Runtime_claude_code.Context_window_exceeded { tool_effect_attempted = false; response_emitted = true;_})
              | ((Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved), (Some _ | None), Runtime_claude_code.Context_window_exceeded { tool_effect_attempted = true; response_emitted = _;_})
              | ((Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved), (Some _ | None), (Runtime_claude_code.Invalid_config _ | (Runtime_claude_code.Spawn_refused _ | (Runtime_claude_code.Protocol_error _ | (Runtime_claude_code.Subscription_required _ | (Runtime_claude_code.Unsupported_control_request _ | (Runtime_claude_code.Turn_transport_interrupted _ | (Runtime_claude_code.Turn_failed _ | (Runtime_claude_code.Turn_failed_with_observation _ | (Runtime_claude_code.Startup_refused _ | (Runtime_claude_code.Stopped_by_host _ | (Runtime_claude_code.Quota_blocked _ | (Runtime_claude_code.Process_exited _ | (Runtime_claude_code.Unhandled_exception _ | Runtime_claude_code.Timeout _))))))))))))))
              | (Runtime_claude_code.Resume _, None, Runtime_claude_code.Context_window_exceeded { tool_effect_attempted = false; response_emitted = true;_})
              | (Runtime_claude_code.Resume _, None, Runtime_claude_code.Context_window_exceeded { tool_effect_attempted = true; response_emitted = _;_})
              | (Runtime_claude_code.Resume _, None, (Runtime_claude_code.Invalid_config _ | (Runtime_claude_code.Spawn_refused _ | (Runtime_claude_code.Protocol_error _ | (Runtime_claude_code.Subscription_required _ | (Runtime_claude_code.Unsupported_control_request _ | (Runtime_claude_code.Turn_transport_interrupted _ | (Runtime_claude_code.Turn_failed _ | (Runtime_claude_code.Turn_failed_with_observation _ | (Runtime_claude_code.Startup_refused _ | (Runtime_claude_code.Stopped_by_host _ | (Runtime_claude_code.Quota_blocked _ | (Runtime_claude_code.Process_exited _ | (Runtime_claude_code.Unhandled_exception _ | Runtime_claude_code.Timeout _)))))))))))))) -> false);
           (* A provider can reject after the prompt was sent but before any
              response or MCP tool effect. Preserve the typed no-effect fact so
              failover is allowed for that narrow case.
              An overflow with no activity is the same fact: when the halving
              walk finds no view that fits, the lane moves to its next runtime
              instead of fencing the turn as if the client might have acted.
              An incomplete user-message write or post-admission exit marks
              transport uncertainty without downgrading an observed effect,
              under a posture whose effects can bypass MASC. *)
           (match error with
            | Runtime_claude_code.Startup_refused _ ->
              (* Refused before [initialize] finished, so nothing was written. *)
              if not !streamed_user_text then Effect_cell.quiet effect_cell;
              if not !input_write_started then on_input_never_sent ()
            | Runtime_claude_code.Turn_failed_with_observation
                { tool_effect_attempted = false; response_emitted = false; _ }
            | Runtime_claude_code.Quota_blocked
                { tool_effect_attempted = false; response_emitted = false; _ }
            | Runtime_claude_code.Context_window_exceeded
                { tool_effect_attempted = false; response_emitted = false; _ } ->
              if not !streamed_user_text then Effect_cell.quiet effect_cell
            | Runtime_claude_code.Turn_transport_interrupted _
            | Runtime_claude_code.Process_exited { turn_admitted = true; _ } ->
              note_uncertainty_beyond_masc_tools
                 ~built_ins
                 ~declared_servers:process_config.mcp_servers
                 effect_cell
            | Runtime_claude_code.Turn_failed_with_observation _
            | Runtime_claude_code.Quota_blocked _
            | Runtime_claude_code.Context_window_exceeded _
            | Runtime_claude_code.Process_exited { turn_admitted = false; _ }
            | Runtime_claude_code.Invalid_config _
            | Runtime_claude_code.Spawn_refused _
            | Runtime_claude_code.Protocol_error _
            | Runtime_claude_code.Subscription_required _
            | Runtime_claude_code.Unsupported_control_request _
            | Runtime_claude_code.Turn_failed _
            | Runtime_claude_code.Stopped_by_host _
            | Runtime_claude_code.Unhandled_exception _
            | Runtime_claude_code.Timeout _ ->
              (* This arm covers every failure in this or-pattern, not only
                 the time-out. Without a write of the turn input the client cannot
                 have acted on it, so a retained review may move to its next
                 slot (#59302). *)
              if not !input_write_started then on_input_never_sent ());
           if not !state_persistence_failed
           then
             recovery_failure :=
               recovery_failure_of_attempt
                 ~session_mode
                 ~gate_continuation:(Option.is_some official_client_continuation)
                 error
               |> guard_pre_dispatch_phase ~phase:(!session_state).Session_store.phase;
           (match !prompt_sent_at, !terminal_received_at, provider_http_failure_status error with
            | Some sent, Some received, Some status ->
                let latency_ms =
                  Int.of_float (Mtime.Span.to_float_ns (Mtime.span sent received) /. 1e6)
                in
                let capture =
                  Runtime_observation.create_attempt_capture
                    ~runtime_id ~keeper_name ?turn_id:keeper_turn_id ()
                in
                Runtime_observation.record_attempt_terminal capture
                  ~model_id:(Option.value config.model ~default:runtime_id)
                  ~latency_ms:(Some latency_ms)
                  ~error:(Some (Printf.sprintf "Claude Code reported HTTP %d" status));
                on_failed_execution
                  (Runtime_observation.runtime_observation_of_capture ~selected_model:None
                     ~capture ~attempt_details_source:"claude_code_http_error"
                     ~agent_core_internal_runtime_allowed:false ())
            | None, _, _ | Some _, None, _ | Some _, Some _, None -> ());
           Error (claude_error_to_core_error
             ~response_clock
             ~account error)
         | Ok turn ->
           natural_completion := true;
           recovery_failure := Session_store.Protocol_failed;
           let expected_resumed =
             match session_mode with
             | Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved -> false
             | Runtime_claude_code.Resume _ -> true
           in
           let* () =
             if Bool.equal expected_resumed turn.resumed
             then Ok ()
             else
               Error
                 (internal_error
                    "Claude Code reported a session mode different from the durable claim plan")
           in
           recovery_failure := Session_store.Host_hook_failed;
           let* () =
             match !terminal_error with
             | None -> Ok ()
             | Some detail -> Error (internal_error detail)
           in
           let latency_ms =
             Int.of_float ((Time_compat.now () -. started_at) *. 1000.0)
           in
           (* The response usage is what the turn spent, from the result
              frame; the newest request's input rides apart as the context it
              occupied. *)
           let usage_scope =
             match turn.usage.turn_total with
             | Some _ -> Runtime_usage_scope.Turn_total
             | None -> Runtime_usage_scope.Usage_scope_unavailable
           in
           let request_context =
             Option.map request_context_of_request_input turn.usage.latest_request_input
           in
           let response =
             completed_turn_response
               ~latency_ms
               ~turn_id:turn.turn_id
               ~model:turn.model
               ~text:turn.text
               ~turn_total:turn.usage.turn_total
           in
           let* () =
             Host.invoke_turn_completion_hooks
               ~runtime_label
               ~keeper_name
               ~turn_count
               ~hooks
               response
           in
           recovery_failure := Session_store.State_persistence_failed;
           let* () =
             match end_session ~session_id:turn.session_id ~turn_id:turn.turn_id with
             | Ok () -> Ok ()
             | Error detail ->
               Error
                 (internal_error
                    ("Claude Code session settlement failed: " ^ detail))
           in
           let capture =
             Runtime_observation.create_attempt_capture
               ~runtime_id ~keeper_name ?turn_id:keeper_turn_id ()
           in
           Runtime_observation.record_attempt_terminal
             capture
             ~model_id:turn.model
             ~latency_ms:(Some latency_ms)
             ~error:None;
           let runtime_observation =
             Runtime_observation.runtime_observation_of_capture
               ~selected_model:(Some turn.model)
               ~capture
               ~attempt_details_source:"claude_code"
               ~agent_core_internal_runtime_allowed:false
               ~usage_scope
               ?request_context
               ()
           in
           Ok
             { Runtime_agent.response
             ; checkpoint = None
             ; session_id = turn.session_id
             ; session_resumed = None
             ; turns = turn_count
             ; trace_ref = None
             ; run_validation = None
             ; runtime_observation = Some runtime_observation
             ; cooperative_boundary = None
             ; stop_reason = Completed { provider_turn_ordinal = turn_count }
             })
      with
      (* A stop the owner raised is not an ambiguity: it knows the turn did
         not finish and why. Only an unexplained cancellation needs an
         operator to adjudicate what the transport left behind (#28012). *)
      | Eio.Cancel.Cancelled _ as exn -> settle_cancellation exn
      | exn when Keeper_owner_signals.is_owner_cancel_reason exn ->
        settle_cancellation exn
      | (Out_of_memory | Stack_overflow | Sys.Break) as exn -> raise exn
      | exn -> settle_unexpected_exception exn
    in
    let turn_result =
      let* result = turn_result in
      let produced = if !natural_completion then Option.to_list !produced_results else [] in
      on_results_ready (Some (Keeper_client_tool_outbox.pending_consumption (tool_outbox :: produced)));
      Ok result
    in
    match turn_result with
    | Ok result -> Ok (Host.finish_raw_success ~keeper_name raw_trace_run result)
    | Error original_error ->
      let original_detail = Agent_core.Error.to_string original_error in
      let final_error =
        match Eio.Cancel.protect (fun () -> settle_failed_claim original_detail) with
        | Ok () -> original_error
        | Error recovery_detail ->
          internal_error
            (Printf.sprintf
               "Claude Code turn failed and recovery state persistence also failed: original=%s recovery=%s"
               original_detail
               recovery_detail)
      in
      Eio.Cancel.protect (fun () ->
        Host.finish_raw_error ~keeper_name raw_trace_run final_error);
      Error final_error
;;

let run ?continuation_channel ?(on_guidance_prepared = fun () -> Ok ()) ~input_source ~media_store ?argument_source ?on_memory_capacity_refusal ?official_task_reference ?composed_context ~accepts_image_input ?required_native_posture ?official_client_continuation ~runtime_id ~autocompact_window ~configured_reasoning_effort ~keeper_name ?keeper_turn_id ~pre_tool_rejects ~base_path ~outbox_viewer ~read_retained_media ~goal ~goal_blocks ~system_prompt
    ~tools ?(loading_plan = Keeper_official_client_host.All_on_demand) ~initial_messages ~model_input_projection
    ~on_transmitted_model_input ~hooks ~context_injector
    ~context
    ?(terminal_effect_state = fun () -> Keeper_tools_agent_core.Terminal_effect_open)
    ?on_model_input_window_observation
    ?carried_front_seed
    ?librarian_front
    ?on_carried_front
    ~turn_start
    ~history_front
    ?on_official_client_tool_boundary
    ?(on_official_client_result_handoff = fun ~invocation:_ ~content:_ -> ())
    ?on_native_tool_progress ?on_provider_retry ?on_native_tool_completion ?on_child_content_observation ?on_native_task_observation
    ?on_native_action
    ?on_usage_report
    ?on_tool_execution
    ~event_bus ~raw_trace ?live_stream_consumer ~on_event ~(account : Runtime_claude_code.authorized_account)
    ~(config : Runtime_execution.claude_code) () =
  let first_message = Keeper_turn_history.front_first_message history_front in
  let live_stream_consumer =
    match live_stream_consumer with
    | Some flag -> flag
    | None -> Option.is_some on_event
  in
  let quota_scope = Runtime_account_access.claude_quota_scope config.account_home in
  let observed_capacity = ref Capacity.empty in
  let context_overflow_retry_safe = ref false in
  let rollover_anchor = ref (load_compaction_anchor ~base_path ~keeper_name) in
  let minimal_anchor_only_latched = ref false in
  let rollover_eviction_active = ref false in
  (* The prefix this run last committed, in its own list's atoms. *)
  let committed_evicted_atoms = ref None in
  let shrink_trigger =
    ref (Keeper_compaction.Provider_context_overflow { provider_limit_tokens = None })
  in
  let commit_evicted_prefix ~dropped_atoms offered_messages =
    (* Asked only when the request leaves something out, so a run that
       committed nothing yet commits even a tail's zero of its own atoms. *)
    let leaves_out_more =
      match !committed_evicted_atoms with
      | None -> true
      | Some committed -> dropped_atoms > committed
    in
    if !rollover_eviction_active && leaves_out_more
    then (
      match
        commit_compaction_anchor_for_messages
          ~base_path ~keeper_name ~history_front ~trigger:!shrink_trigger
          ~prefix:dropped_atoms offered_messages
      with
      | Some anchor ->
        committed_evicted_atoms := Some dropped_atoms;
        rollover_anchor := Some anchor;
        Some anchor
      | None -> !rollover_anchor)
    else !rollover_anchor
  in
  (* Whether this run's [tools] include keeper_artifact_read. A turn hook
     that sets [tool_choice] to [None_] drops these tools from one request
     ({!Host.prepare_turn}); that request then names a reader it does not
     offer, and offers none of the run's tools to call again. *)
  let retained_results =
    Keeper_client_tool_outbox.run_carrier ~base_path ~keeper_name
      ~artifact_reader_available:
        (Result.is_ok (Keeper_recovery_transmission.require_reader tools))
      ~viewer:outbox_viewer ~read_media:read_retained_media
  in
  (* The carrier step answers a size refusal before memory and history do. *)
  let on_memory_capacity_refusal =
    Keeper_client_tool_outbox.run_carrier_reprojection retained_results
      ~then_:
        (Option.value on_memory_capacity_refusal
           ~default:(fun ~refusal:_ -> Ok Keeper_memory_delivery_reprojection.Unchanged))
  in
  Keeper_official_client_attempt.run ~event_bus ~keeper_name
    (fun ~result_scope
         { Keeper_official_client_attempt.on_session_settled; on_results_ready;
           on_failed_execution; effect_cell; response_clock; on_input_never_sent } ->
      (* Set by the first write of the turn input, finished or not. It spans
         the capacity retries of this attempt. *)
      let input_write_started = ref false in
      Keeper_context_overflow.retry
        ~on_memory_capacity_refusal
        ~on_memory_retry:(fun () ->
          resolve_input_rejected_for_shrink_retry ~base_path ~keeper_name ~runtime_id ())
        (* The provider's typed overflow narrows the initially unbounded turn. *)
        ~starting_capacity:unbounded_model_input_capacity_bytes
        ~same_run_retry_authorized:(fun () ->
          match input_source with
          | Keeper_request_source.Sessionless _ -> false
          | Keeper_request_source.Keeper_history _ -> !context_overflow_retry_safe)
        ~shrink_capacity:(fun ~capacity ~default_capacity:_ ->
          Capacity.retry_capacity ~capacity !observed_capacity)
        (* The measured history supplies the retry target. Claude Code
           charges no additional local reserve against that target. *)
        ~shrink_admits_history:(fun ~capacity:_ -> true)
        ~on_shrink_retry:
          (fun ~shrink_attempt ~previous_capacity:previous_capacity_bytes ~capacity:capacity_bytes ->
            resolve_input_rejected_for_shrink_retry
              ~base_path
              ~keeper_name
              ~runtime_id
              ();
            rollover_eviction_active := true;
            shrink_trigger :=
              if capacity_bytes < unbounded_model_input_capacity_bytes / 2
              then
                let observed_bytes =
                  if previous_capacity_bytes = unbounded_model_input_capacity_bytes
                  then min max_int (capacity_bytes * 2)
                  else previous_capacity_bytes
                in
                Keeper_compaction.Explicit_hard_limit { capacity_bytes; observed_bytes }
              else
                Keeper_compaction.Provider_context_overflow { provider_limit_tokens = None };
            Log.Keeper.warn
              ~keeper_name
              "Claude typed context overflow; shrinking provider-bound history: attempt=%d previous_capacity_bytes=%d capacity_bytes=%d"
              shrink_attempt
              previous_capacity_bytes
              capacity_bytes)
        ~attempt:(fun ~capacity:capacity_bytes ->
          Keeper_official_client_attempt.Response_clock.restart response_clock;
          run_without_lifecycle ~response_clock ~continuation_channel ~on_guidance_prepared ~input_source ~result_scope ~media_store ~official_task_reference ~composed_context ~accepts_image_input ~on_session_settled ~on_results_ready ~on_failed_execution ~input_write_started ~on_input_never_sent ~retained_results ~minimal_anchor_only_latched ~rollover_eviction_active ~official_client_continuation
            ~configured_reasoning_effort
          ~required_native_posture
            ~runtime_id
            ~autocompact_window
            ~quota_scope
            ~keeper_name
            ~keeper_turn_id
    ~pre_tool_rejects
            ~base_path
            ~goal
            ~goal_blocks
            ~system_prompt
            ~tools
            ~loading_plan
            ~initial_messages
            (* A resume still projects: the Librarian working state it
               carries in front of the prompt is placed by this projection.
               It reports no window and no carried front, though -- the range
               it measures is not what a resume sends. *)
            ~model_input_projection_for:(fun ~minimal_anchor_only ~history_prefix session_mode ->
              let observed callback =
                match session_mode with
                | Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved -> callback
                | Runtime_claude_code.Resume _ -> None
              in
              Some
                (fun ~tools ->
                  let argument_projection = match session_mode with
                    | Runtime_claude_code.Start | Runtime_claude_code.Start_unsaved ->
                      Option.bind argument_source (fun source ->
                        Host.argument_projection source ~tools ~history_prefix)
                    | Runtime_claude_code.Resume _ -> None in
                  model_input_projection_for_capacity ~input_source
                   ?argument_projection
                   ~session_mode
                   ~rollover_anchor:!rollover_anchor
                   ~commit_evicted_prefix
                   ~minimal_anchor_only
                   ~capacity_bytes
                   ~observed_capacity
                   ?on_model_input_window_observation:
                     (observed on_model_input_window_observation)
                   ?carried_front_seed
                   ?librarian_front
                   ?on_carried_front:(observed on_carried_front)
                   ~turn_start
                   ~first_message
                   ~base_path
                   ~keeper_name
                   ~runtime_id
                   model_input_projection))
            (* Reported inside the attempt rather than from the projection.
               The projection cannot see [session_mode], and on this lane that
               is the whole question: it runs on every turn, but only a [Start]
               puts its result on the wire. A lane that reports nothing wrote
               every Claude Code turn's input attribution as zero
               (masc#32995); a lane that reports the projection on a resume
               attributes history the client already holds. *)
            ~on_transmitted_model_input
            ~hooks
          ~context_injector
          ~context
          ~terminal_effect_state
          ~event_bus
            ~raw_trace
            ~live_stream_consumer
            ~on_event
            ~effect_cell
            ~context_overflow_retry_safe
        ~on_official_client_tool_boundary ~on_official_client_result_handoff ~on_native_action ~on_native_tool_progress ~on_native_tool_completion ~on_native_task_observation ~on_child_content_observation
            ~on_usage_report
            ~on_provider_retry
            ~on_tool_execution
            ~account
            ~config)
        ())
;;

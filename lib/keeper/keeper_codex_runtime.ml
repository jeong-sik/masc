open Result.Syntax

let config_error = Keeper_official_client_host.config_error
let internal_error = Keeper_official_client_host.internal_error

module Host = Keeper_official_client_host

type successful_tool_completion =
  | No_successful_tool_completion
  | Successful_tool_completion

type attempt_outcome =
  { outcome : Keeper_official_client_attempt.outcome
  ; successful_tool_completion : successful_tool_completion
  }

let runtime_label = "Codex"

let finish_raw_error ~keeper_name raw_trace_run error =
  match raw_trace_run with
  | None -> ()
  | Some active ->
    ignore
      (Host.observe_raw_trace ~keeper_name ~stage:Host.Run_finish (fun () ->
         Agent_core.Raw_trace.finish_run
           active
           ~final_text:None
           ~stop_reason:None
           ~error:(Some (Agent_core.Error.to_string error))))
;;

let finish_raw_success ~keeper_name raw_trace_run (result : Runtime_agent.run_result) =
  match raw_trace_run with
  | None -> result
  | Some active ->
    let all_blocks_recorded = ref true in
    result.response.content
    |> List.iteri (fun block_index block ->
      if
        Option.is_none
          (Host.observe_raw_trace
             ~keeper_name
             ~stage:Host.Assistant_block
             (fun () ->
                Agent_core.Raw_trace.record_assistant_block active ~block_index block))
      then all_blocks_recorded := false);
    let finished =
      Host.observe_raw_trace ~keeper_name ~stage:Host.Run_finish (fun () ->
         Agent_core.Raw_trace.finish_run
           active
           ~final_text:
             (Agent_core.Types.text_of_response result.response
              |> String_util.trim_nonempty)
           ~stop_reason:
             (Some
                (Agent_core.Types.stop_reason_to_string
                   result.response.stop_reason))
           ~error:None)
    in
    (match !all_blocks_recorded, finished with
     | true, Some trace_ref -> { result with trace_ref = Some trace_ref }
     | false, _ | _, None -> result)
;;

(* Codex admits explicit effort against the selected account's model/list
   inside the app-server connection. The shared catalog clamp is for clients
   without that discovery contract. *)

let project_messages ~started_at messages =
  let rec loop developer history = function
    | [] -> Ok (List.rev developer, List.rev history)
    | (message : Agent_core.Types.message) :: rest ->
      (match message.role with
       | Agent_core.Types.System ->
         loop (Host.encode_history_message message :: developer) history rest
       | Agent_core.Types.User ->
         let text = Host.encode_start_message ~started_at message in
         loop developer
           ({ Runtime_codex_app_server.role = User; text } :: history)
           rest
       | Agent_core.Types.Assistant ->
         let text = Host.encode_start_message ~started_at message in
         loop developer
           ({ Runtime_codex_app_server.role = Assistant; text } :: history)
           rest
       | Agent_core.Types.Tool ->
         let text = Host.encode_start_message ~started_at message in
         loop developer
           ({ Runtime_codex_app_server.role = User; text } :: history)
           rest)
  in
  loop [] [] messages
;;

let unbounded_model_input_capacity_bytes = max_int

(* A Start seeds a new thread with history ([thread/inject_items]); a Resume
   sends none of it, since the thread holds the conversation. A Start carries
   the same range the Claude Code and Antigravity lanes send
   ([carried_model_input_projection]), so the history a new thread receives is
   bounded before anything is written (window RFC §4.1). The byte capacity
   starts unbounded; the range is the only cut until the provider names a
   typed overflow and the shrink ladder narrows it. *)

let measure_model_input_message_bytes (message : Agent_core.Types.message) =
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
      Log.Keeper.warn ~keeper_name "Codex compaction anchor load failed: %s"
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
      Log.Keeper.warn ~keeper_name "Codex anchored compaction skipped: %s" reason;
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
          "Codex anchored compaction committed epoch=%d covers=%s"
          anchor.epoch_id
          (Keeper_compaction_atom.coverage_to_string anchor.coverage);
        Some anchor
      | Ok None -> load_compaction_anchor ~base_path ~keeper_name
      | Error err ->
        Log.Keeper.warn ~keeper_name "Codex anchored compaction commit failed: %s"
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

(* The next structural retry boundary, computed from the bounded history
   before source projections append synthetic evidence (for example Gate
   replay). Using the bounded view also means the oracle reaches [None] at the
   newest-atom floor instead of authorizing an identical provider retry from
   the original unwindowed history. *)
let record_next_shrink_capacity
    ~measure_message_bytes
    ~capacity_bytes
    ~observed_next_shrink_capacity_bytes
    windowed =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    let measured =
      Runtime_model_input_tail_window.measure_history ~measure_message_bytes windowed
    in
    let target_capacity_bytes =
      if capacity_bytes = unbounded_model_input_capacity_bytes
      then
        Keeper_context_overflow.default_shrink_capacity
          ~capacity:(Runtime_model_input_tail_window.measured_bytes measured)
      else
        Keeper_context_overflow.default_shrink_capacity
          ~capacity:capacity_bytes
    in
    observed_next_shrink_capacity_bytes :=
      Runtime_model_input_tail_window.next_shrink_capacity_bytes
        ~allow_empty_history:true
        ~target_capacity_bytes
        measured)
;;

(* The history a Start carries: the range the other official-client lanes
   carry ([Host.carried_start_range]), not the whole checkpoint history. A
   Resume still runs this projection, since the per-turn context it sends in
   front of the goal is placed by it, but writes none of the history; the
   caller gives it no observers, and [thread_mode] keeps the range it did
   not send from narrowing the fresh thread that retries it. The
   provider-bound copy is cut; the durable conversation is not rewritten.
   Only history is measured: what the attempt sends besides it is not
   charged against the capacity.

   The range starts where the last answered request's range did (the
   seed), at the Librarian's absorbed point when that is later, and
   otherwise at the end of the last completed turn, exactly as on the
   Claude Code and Antigravity lanes. After a typed overflow the shrink
   ladder's capacity cuts inside the range and names a front of its own; the
   later front wins, so the ladder keeps narrowing instead of being widened
   back by the seed. *)
let minimal_anchor_only_messages messages =
  let labelled, _ = Runtime_model_input_tail_window.annotate messages in
  List.filter_map
    (fun (msg, label) ->
       match label with
       | Runtime_model_input_tail_window.Pinned -> Some msg
       | Runtime_model_input_tail_window.Atom _ -> None)
    labelled
;;

let carried_model_input_projection ~input_source
    ?argument_projection
    ?(rollover_anchor = None)
    ?(commit_evicted_prefix = fun ~dropped_atoms:_ _ -> None)
    ?(minimal_anchor_only = false)
    ~thread_mode
    ~measure_message_bytes
    ~capacity_bytes
    ~observed_next_shrink_capacity_bytes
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
  let finish sent =
    let sent =
      match thread_mode with
      | Runtime_codex_app_server.Start ->
        attach_rollover_anchor_if_needed
          ~rollover_anchor
          ~commit_evicted_prefix
          ~minimal_anchor_only
          ~first_message
          ~offered:messages
          ~windowed:sent
      | Runtime_codex_app_server.Resume _ -> sent
    in
    (match thread_mode with
     | Runtime_codex_app_server.Start ->
       if minimal_anchor_only
       then observed_next_shrink_capacity_bytes := None
       else
         record_next_shrink_capacity
           ~measure_message_bytes
           ~capacity_bytes
           ~observed_next_shrink_capacity_bytes
           sent
     | Runtime_codex_app_server.Resume _ ->
       (* A Resume sent none of this range, so its overflow says nothing
          about the range's size: the thread it resumed is what was full.
          Sizing the retry from the range would open the fresh thread that
          retries it smaller than it needs to be. The retry gets the
          ladder's own step from the attempt's capacity instead; the first
          step still carries the whole range, and the
          fresh thread's own overflow, if any, narrows from what it sent. *)
       observed_next_shrink_capacity_bytes :=
         Some
           (Keeper_context_overflow.default_shrink_capacity
              ~capacity:capacity_bytes));
    Host.project_source source_projection sent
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

let codex_dynamic_tool ~observe_effect_attempted ~observe_successful_tool_completion
    (tool : Host.dynamic_tool) :
    Runtime_codex_app_server.dynamic_tool =
  let tool =
    Keeper_official_client_attempt.fence_effect_capable_call ~observe_effect_attempted tool
  in
  { tool with
    call =
      (fun ~call_id input ->
        let result = tool.call ~call_id input in
        (* This is evidence that the handler returned a successful tool result,
           which is sufficient to accept a tool-only provider terminal. It is
           not durable-effect truth and grants no retry authority. *)
        if result.success then observe_successful_tool_completion ();
        result)
  }
;;

(* A late report stays with the CLI home selected for this turn, even if the
   provider row is rebound while the app-server is running. *)
let record_usage_windows ~quota_scope report =
  if not (Runtime_provider_usage_window.is_person_scope quota_scope)
  then Runtime_provider_usage_window.record
    ~scope:quota_scope ~observed_at:(Time_compat.now ()) report
;;

(* A turn refused for spent usage carries no reset time
   ([turn_failure_to_provider_error]), and the router stops picking the
   account, so no later turn will report its windows either. The account
   can still say when it resets without a turn, so ask it once. The read
   outlives this turn ({!Runtime_provider_usage_read.read_codex_after_spent_usage_refusal}),
   and the refused turn returns without waiting on it. *)
let read_usage_after_quota_refusal ~keeper_name ~quota_scope ~clock ~cwd ~account config =
  if Runtime_provider_usage_window.is_person_scope quota_scope then () else
  match Runtime_provider_usage_read.read_codex_after_spent_usage_refusal
          ~clock ~cwd ~scope:quota_scope ~account config with
  | Runtime_provider_usage_read.Started | Runtime_provider_usage_read.Already_reading -> ()
  | Runtime_provider_usage_read.No_root_switch ->
    Log.Keeper.warn
      ~keeper_name
      "Codex usage not read after a quota refusal: no server root switch"
  | Runtime_provider_usage_read.Scheduling_failed ->
    Log.Keeper.warn
      ~keeper_name
      "Codex usage not read after a quota refusal: background scheduling failed"
;;

(* Every state the run passed through is compared with the
   final one, not each state with the next: a revert after a setup refusal
   names again the thread the claim had dropped, and that thread stays. *)
let forgotten_threads ~keeper_name ~visited ~final =
  List.fold_left
    (fun thread_ids before ->
      match
        Keeper_official_client_session_store.forgotten_sessions
          ~before:(Some before) ~after:final
      with
      | Keeper_official_client_session_store.Same_client forgotten ->
        List.fold_left
          (fun thread_ids id ->
            if List.exists (String.equal id) thread_ids then thread_ids
            else thread_ids @ [ id ])
          thread_ids forgotten
      | Other_client { session_ids = []; _ } -> thread_ids
      | Other_client { client_kind; runtime_id; session_ids } ->
        Log.Keeper.warn ~keeper_name
          "Codex thread delete not sent for %d thread(s) of %s runtime %s"
          (List.length session_ids)
          (Keeper_semantic_execution.official_client_kind_to_string client_kind)
          runtime_id;
        thread_ids)
    [] visited
;;

let delete_forgotten_threads ~keeper_name ~mgr ~clock ~cwd ~account config = function
  | [] -> ()
  | thread_ids ->
    (match Runtime_codex_app_server.delete_threads ~mgr ~clock ~cwd ~account config thread_ids with
     | Error error ->
       Log.Keeper.warn ~keeper_name "Codex thread delete for %d thread(s) failed: %s"
         (List.length thread_ids) (Runtime_codex_app_server.error_to_string error)
     | Ok results ->
       List.iter
         (function
           | thread_id, Ok () ->
             Log.Keeper.info ~keeper_name "Codex thread %s deleted" thread_id
           | thread_id, Error error ->
             Log.Keeper.warn ~keeper_name "Codex thread %s delete failed: %s" thread_id
               (Runtime_codex_app_server.error_to_string error))
         results)
;;

type forgotten_thread_delete =
  | Forked_on_root_switch
  | No_owner_root_switch

(* The turn does not wait for the delete. The store has already settled, so
   the delete cannot change the turn, but a fresh app-server can take more
   than a minute to answer thread/delete, and the Keeper takes no message
   until its turn ends. The delete runs in a fiber of the server root switch,
   as the usage read after a quota refusal does
   ([read_usage_after_quota_refusal]), and like that read it is skipped when
   the owner domain has no live root switch. *)
let delete_forgotten_threads_after_turn ~keeper_name ~clock ~cwd ~account config = function
  | [] -> ()
  | thread_ids ->
    let named = String.concat ", " thread_ids in
    (* A delete that raises only leaves its threads on disk; it must not fail
       the server's root switch. Its app-server gets no TERM grace: nothing
       waits on it, and server shutdown cancels the root switch with a reason
       that is not [Posix_spawn_process_mgr.Stop_without_grace], so a grace
       would hold shutdown the way #49684 stopped turn processes from doing. *)
    let delete () =
      match
        delete_forgotten_threads ~keeper_name
          ~mgr:(Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds:0.)
          ~clock ~cwd ~account config thread_ids
      with
      | () -> ()
      | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
      | exception exn ->
        Log.Keeper.warn ~keeper_name "Codex thread delete for %s raised: %s" named
          (Printexc.to_string exn)
    in
    let fork_on_root_switch () =
      match Eio_context.get_owner_root_switch_opt () with
      | Some sw ->
        Eio.Fiber.fork ~sw (fun () -> Pool_lane.with_background delete);
        Forked_on_root_switch
      | None -> No_owner_root_switch
    in
    (match Eio_context.run_on_owner_domain fork_on_root_switch with
     | Forked_on_root_switch -> ()
     | No_owner_root_switch ->
       Log.Keeper.warn ~keeper_name
         "Codex thread delete for %s not started: no server root switch" named
     | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
     | exception exn ->
       Log.Keeper.warn ~keeper_name "Codex thread delete for %s not started: %s" named
         (Printexc.to_string exn))
;;

let reported_cache_usage_of_token_usage (usage : Runtime_codex_app_server.token_usage)
  : Agent_core.Types.reported_cache_usage
  =
  { cache_creation_input_tokens = usage.cache_write_input_tokens
  ; cache_read_input_tokens = Some usage.cached_input_tokens
  }
;;

(* The newest request: the context it occupied, in the inclusive convention
   [Runtime_observation.request_context] uses (OpenAI's input count already
   includes the cached prefix), and its output, final once the frame for
   that response arrives. A compaction estimate is the whole new history:
   its size is the occupancy, and it has no cache split and no response
   behind it. The app-server always reports request reads. Writes are
   optional and do not affect the read count. *)
let request_context_of_last_usage : Runtime_codex_app_server.last_usage -> Runtime_observation.request_context =
  function
  | Runtime_codex_app_server.Request_usage usage ->
    { input_tokens = usage.input_tokens
    ; cache = Some (reported_cache_usage_of_token_usage usage)
    ; output_tokens = Some usage.output_tokens
    ; provenance = Turn_input_provenance.Measured_request
    }
  | Runtime_codex_app_server.Context_estimate { estimated_tokens } ->
    { input_tokens = estimated_tokens
    ; cache = None
    ; output_tokens = None
    ; provenance = Turn_input_provenance.Context_estimate
    }
;;

(* OpenAI counting, as Backend_openai_parse reads the API wire: the input
   count already includes the cached prefix and the output count already
   includes reasoning, so both copy across and the cache fields fill the
   canonical record's cache slots. An unreported cache write counts as none
   for spend; {!reported_cache_usage_of_token_usage} keeps it unreported. *)
let api_usage_of_token_usage (usage : Runtime_codex_app_server.token_usage)
  : Agent_core.Types.api_usage
  =
  { input_tokens = usage.input_tokens
  ; output_tokens = usage.output_tokens
  ; cache_creation_input_tokens = Option.value usage.cache_write_input_tokens ~default:0
  ; cache_read_input_tokens = usage.cached_input_tokens
  ; cost_usd = None
  }
;;

(* Always installed so usage-window reports and the thread's usage counts are
   recorded. A turn nobody streams, traces or observes gets only those; its
   other events are ignored as before. *)
let codex_stream_callback ?on_native_tool_progress ?on_native_tool_completion ?receipts ~keeper_name ~quota_scope ~raw_trace_run ~turn_count ~on_native_action
    ~on_usage_report ~position on_event =
  (* The thread's running count, reported under the app-server turn id (the
     identity the completion hook also writes for a Codex turn) and the
     thread it counts. The app-server's own total is kept beside it; for a
     context-window fill it is the window Codex wrote in place of the count. *)
  let report_usage ~thread_id ~turn_id ~model (frame : Runtime_codex_app_server.frame_usage) =
    let count, vendor_total_tokens =
      match frame with
      | Runtime_codex_app_server.Counted { thread_total; last = _ } ->
        ( Keeper_client_usage_report.Running_count
            (Keeper_client_usage_report.counts_of_usage
               (api_usage_of_token_usage thread_total)
               ~reported:(reported_cache_usage_of_token_usage thread_total))
        , thread_total.total_tokens )
      | Runtime_codex_app_server.Context_window_filled { context_window } ->
        Keeper_client_usage_report.Count_replaced, context_window
    in
    Option.iter
      (fun report ->
         report
           { Keeper_client_usage_report.official_turn = turn_count
           ; response_id = turn_id
           ; model
           ; conversation_id = thread_id
           ; position
           ; usage_scope = Runtime_usage_scope.Conversation_cumulative
           ; count
           ; vendor_total_tokens = Some vendor_total_tokens
           })
      on_usage_report
  in
  match on_event, raw_trace_run, on_native_action, receipts, on_native_tool_completion, on_native_tool_progress with
  | None, None, None, None, None, None ->
    Some
      (function
        | Runtime_codex_app_server.Usage_windows_reported report ->
          record_usage_windows ~quota_scope report
        | Runtime_codex_app_server.Usage_reported { thread_id; turn_id; model; frame } ->
          report_usage ~thread_id ~turn_id ~model frame
        | Turn_started _ | Text_delta _ | Thinking_delta _ | Text_completed _ | Thinking_completed _ | Media_output _ | Dynamic_tool_started _ | Dynamic_tool_finished _ | Tool_delivery_closed _
        | Native_tool_started _ | Native_tool_finished _ | Native_tool_progress _ | Elicitation_cancelled _
        | Compaction_observed | Pre_tool_hook_run_finished _ | Turn_finished _ -> ())
  | _ ->
    let emit event = Option.iter (fun callback -> callback event) on_event in
    let next_tool_index = ref 1 in
    let thinking_indexes = Hashtbl.create 8 in
    let text_indexes = Hashtbl.create 8 in
    let closed_content = Hashtbl.create 8 in
    let first_text = ref true in
    let current_text = ref None in
    let last_text_index = ref None in
    let fresh_text_index () =
      if !first_text then (first_text := false; 0)
      else let index = !next_tool_index in incr next_tool_index; index
    in
    let text_index item_id =
      let key = match item_id with Some _ -> item_id | None -> !current_text in
      let index = match Hashtbl.find_opt text_indexes key with
        | Some index -> index
        | None ->
            let index = match key, Hashtbl.find_opt text_indexes None with
              | Some _, Some index when not (Hashtbl.mem closed_content index) ->
                  Hashtbl.remove text_indexes None; index
              | _ -> fresh_text_index () in
            Hashtbl.replace text_indexes key index; index in
      current_text := key;
      last_text_index := Some index;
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
    (* Each agentMessage item is one assistant message; a commentary item and
       the final answer after it are two. *)
    let text_stream = Keeper_official_client_text_stream.create ~equal:String.equal () in
    let emit_text ~index text =
      emit (Agent_core.Types.ContentBlockDelta
        { index; delta = Agent_core.Types.TextDelta text })
    in
    Some
      (function
        | Runtime_codex_app_server.Turn_started { turn_id; model } ->
          emit (Agent_core.Types.MessageStart { id = turn_id; model; usage = None })
        | Runtime_codex_app_server.Text_delta { item_id; delta } ->
          emit_text ~index:(text_index item_id)
            (Keeper_official_client_text_stream.forward text_stream ~message:item_id delta)
        | Runtime_codex_app_server.Thinking_delta { item_id; part; delta } ->
          let key = item_id, part in
          let index = match Hashtbl.find_opt thinking_indexes key with
            | Some index -> index
            | None ->
                let index = !next_tool_index in
                incr next_tool_index;
                Hashtbl.add thinking_indexes key index;
                index in
          emit (Agent_core.Types.ContentBlockDelta
            { index; delta = Agent_core.Types.ThinkingDelta delta })
        | Runtime_codex_app_server.Text_completed {item_id; source} ->
          let key = match item_id with Some _ -> item_id | None -> !current_text in
          let index = match Hashtbl.find_opt text_indexes key with
            | Some _ as found -> found
            | None when source = Runtime_codex_app_server.Adopted_anonymous_content ->
                let found = Hashtbl.find_opt text_indexes None in
                Option.iter (fun index ->
                  Hashtbl.remove text_indexes None;
                  Hashtbl.replace text_indexes key index) found;
                found
            | None -> None in
          Option.iter stop_content index;
          if key = !current_text then current_text := None;
          if key = None then Hashtbl.remove text_indexes None
        | Runtime_codex_app_server.Thinking_completed {item_id; part} ->
          Option.iter stop_content (Hashtbl.find_opt thinking_indexes (item_id, part))
        | Runtime_codex_app_server.Media_output media ->
          let index = !next_tool_index in
          incr next_tool_index;
          emit
            (Agent_core.Types.ContentBlockStart
               { index
               ; content_type = "image"
               ; tool_id = None
               ; tool_name = None
               });
          emit
            (Agent_core.Types.ContentBlockDelta
               { index
               ; delta =
                   Agent_core.Types.MediaDelta
                     { media_type = media.mime_type
                     ; source =
                         Llm_provider.Types.Base64
                           (Base64.encode_string media.data_bytes)
                     }
               });
          emit (Agent_core.Types.ContentBlockStop { index })
        | Runtime_codex_app_server.Dynamic_tool_started
            { call_id; tool_name; arguments } ->
          Keeper_official_client_text_stream.tool_row text_stream;
          let index = !next_tool_index in
          incr next_tool_index;
          Option.iter
            (fun receipts -> Keeper_official_client_tool_receipts.start receipts ~call_id ~block_index:index)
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
        | Runtime_codex_app_server.Tool_delivery_closed {pending_tool_calls} ->
          Option.iter (fun active ->
            ignore (Host.observe_raw_trace ~keeper_name ~stage:Host.Tool_finish (fun () ->
              Agent_core.Raw_trace.record_hook_invoked active
                ~hook_name:"codex_tool_delivery_closed" ~hook_decision:"retain_for_next_turn"
                ~hook_detail:(string_of_int pending_tool_calls) ()))) raw_trace_run
        | Runtime_codex_app_server.Dynamic_tool_finished { call_id } ->
          Option.iter (fun receipts -> Keeper_official_client_tool_receipts.finish receipts ~call_id) receipts;
          Option.iter
            (fun index ->
               Hashtbl.remove tool_indexes call_id;
               emit (Agent_core.Types.ContentBlockStop { index }))
            (Hashtbl.find_opt tool_indexes call_id)
        | Runtime_codex_app_server.Native_tool_started observation ->
          Option.iter
            (fun observe -> Runtime_native_tools.observe_exact_action ~official_turn:turn_count ~observe observation)
            on_native_action;
          Host.record_raw_native_tool
            ~keeper_name
            ~raw_trace_run
            ~phase:`Started
            observation;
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
        | Runtime_codex_app_server.Native_tool_progress {item_id; progress} ->
          Option.iter (fun index ->
            Option.iter (fun observe -> observe ~block_index:index ~tool_call_id:(Some item_id) progress)
              on_native_tool_progress)
            (Hashtbl.find_opt native_tool_indexes (Runtime_native_tools.Call_id item_id))
        | Runtime_codex_app_server.Native_tool_finished {observation; completion} ->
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
        | Runtime_codex_app_server.Elicitation_cancelled
            { server_name; mode = _; reason = Runtime_codex_app_server.Host_input_unavailable } ->
          Log.Keeper.info ~keeper_name
            "Codex MCP request cancelled: host input unavailable (server=%s); the user did not decline it"
            server_name
        | Runtime_codex_app_server.Usage_windows_reported report ->
          record_usage_windows ~quota_scope report
        | Runtime_codex_app_server.Usage_reported { thread_id; turn_id; model; frame } ->
          report_usage ~thread_id ~turn_id ~model frame
        | Runtime_codex_app_server.Compaction_observed ->
          Log.Keeper.info ~keeper_name "Codex context compaction completed"
        (* A Keeper turn starts no client with a hook of its own. *)
        | Runtime_codex_app_server.Pre_tool_hook_run_finished _ -> ()
        | Runtime_codex_app_server.Turn_finished { text } ->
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

(* The failed turn's [codexErrorInfo] is the provider's own classification,
   so it picks the provider error the failure route reads. A usage or session
   budget refusal is the hard quota the Claude Code runtime reports as
   [Quota_blocked]; without this, a Codex head out of weekly usage rotated as
   a generic provider failure every cycle and left no quota evidence.
   Which failures spend the account is [Runtime_codex_app_server.refused_for_spent_usage],
   the rule the one-shot CLI path reads too.
   [retry_after] stays [None]: the turn error carries no reset time. *)
let turn_failure_to_provider_error error ~detail codex_error_info =
  let provider = "codex_app_server" in
  let network kind =
    Llm_provider.Error.NetworkError
      { provider; kind; timeout_phase = None; detail }
  in
  if Runtime_codex_app_server.refused_for_spent_usage error
  then Llm_provider.Error.HardQuota { provider; retry_after = None; detail }
  else
  match codex_error_info with
  | Some Runtime_codex_app_server.Codex_error_info.Rate_limit_exceeded ->
    Llm_provider.Error.RateLimit { provider; retry_after = None; detail }
  (* An overloaded server is the provider's capacity, the class a 529 and a
     capacity refusal read as (#38290), not an outage. Both walk to the next
     candidate; the class names why in the candidate evidence. *)
  | Some Runtime_codex_app_server.Codex_error_info.Server_overloaded ->
    Llm_provider.Error.CapacityExhausted
      { scope = Llm_provider.Error.CapacityProvider
      ; affected = [ provider ]
      ; retry_after = None
      ; detail
      }
  | Some
      ( Runtime_codex_app_server.Codex_error_info.Internal_server_error
      | Runtime_codex_app_server.Codex_error_info.Response_too_many_failed_attempts _ )
    ->
    Llm_provider.Error.ProviderUnavailable { provider; detail }
  | Some
      ( Runtime_codex_app_server.Codex_error_info.Http_connection_failed _
      | Runtime_codex_app_server.Codex_error_info.Response_stream_connection_failed _ )
    ->
    network Llm_provider.Http_client.Unknown
  | Some (Runtime_codex_app_server.Codex_error_info.Response_stream_disconnected _) ->
    network Llm_provider.Http_client.End_of_file
  | Some Runtime_codex_app_server.Codex_error_info.Unauthorized ->
    Llm_provider.Error.AuthError { provider; detail }
  (* Answered above: these two are the spent-usage refusal. *)
  | Some
      ( Runtime_codex_app_server.Codex_error_info.Usage_limit_exceeded
      | Runtime_codex_app_server.Codex_error_info.Session_budget_exceeded )
  | Some
      ( Runtime_codex_app_server.Codex_error_info.Bad_request
      | Runtime_codex_app_server.Codex_error_info.Cyber_policy
      | Runtime_codex_app_server.Codex_error_info.Misalignment_policy_violation
      | Runtime_codex_app_server.Codex_error_info.Thread_rollback_failed
      | Runtime_codex_app_server.Codex_error_info.Sandbox_error
      | Runtime_codex_app_server.Codex_error_info.Other
      | Runtime_codex_app_server.Codex_error_info.Active_turn_not_steerable _
      | Runtime_codex_app_server.Codex_error_info.Unrecognized _ )
  | None ->
    Llm_provider.Error.ProviderReportedError
      { provider; error_type = Some "turn_failed"; detail }
;;

let codex_error_to_core_error = function
  | Runtime_codex_app_server.Invalid_config detail ->
    config_error ~field:"codex_app_server" detail
  | Runtime_codex_app_server.Subscription_required detail ->
    Agent_core.Error.Provider
      (Llm_provider.Error.AuthError { provider = "codex_app_server"; detail })
  | Runtime_codex_app_server.Context_window_exceeded
      { message; tool_effect_attempted = false } ->
    Agent_core.Error.Api
      (Llm_provider.Retry.ContextOverflow { message; limit = None })
  | Runtime_codex_app_server.Context_window_exceeded _ as error ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderReportedError
         { provider = "codex_app_server"
         ; error_type = Some "context_window_exceeded_after_tool_effect"
         ; detail = Runtime_codex_app_server.error_to_string error
         })
  (* Provider- and transport-side failures carry typed constructors so the
     lane rotation chain ([core_error_to_runtime_outcome] returns [None] for
     [Internal _], which short-circuits [lane_should_retry]) can judge them.
     Mirrors [claude_error_to_core_error] / [runtime_error_to_core_error]
     (antigravity). No catch-all: a new client error variant must decide
     its rotation class at compile time. *)
  | Runtime_codex_app_server.Spawn_refused refusal ->
    Keeper_provider_refusal.core_error
      (Keeper_provider_refusal.Spawn_refused
         { provider = "codex_app_server"
         ; detail = Process_eio.spawn_refusal_to_string refusal
         })
  (* The client died or its stdout reached EOF. This shared the
     [ProviderUnavailable] above until the chat pane had to tell the two
     apart and could only do it by reading the rendered sentence back
     ("Provider 'codex_app_server' unavailable: stdout closed"). The typed
     value says it instead; [Keeper_runtime_attempt.core_error_to_runtime_outcome]
     rebuilds the same provider error so rotation is unchanged. *)
  | Runtime_codex_app_server.Process_exited { detail; turn_accepted } ->
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Runtime_connection_closed
         { runtime_id = "codex_app_server"; detail; turn_accepted })
  (* [Pre_tool_hook_not_in_force] stands where an effort the account does
     not admit stands: this client did not take the turn and nothing was
     sent. No Keeper turn passes a hook yet. The change that first passes
     one reads this arm again, because [Exact_lane_failure.codex_error]
     calls the same refusal a configuration one. *)
  | (Runtime_codex_app_server.Turn_input_write_failed _
    | Runtime_codex_app_server.Reasoning_effort_admission_failed _
    | Runtime_codex_app_server.Pre_tool_hook_not_in_force _) as error ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderUnavailable
         { provider = "codex_app_server"
         ; detail = Runtime_codex_app_server.error_to_string error })
  | Runtime_codex_app_server.Protocol_error { stage; detail } ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ParseError
         { detail = Printf.sprintf "%s: %s" stage detail })
  | Runtime_codex_app_server.Rpc_error { method_; code; message; _ } as error ->
    (* The app-server refuses a turn/start whose input text exceeds its own
       character limit with invalid_params (-32602) and typed data
       (input_error_code = "input_too_large"), before any tool runs
       (turn_processor.rs, input_too_large_error). Lower it to the typed size
       refusal so the shrink ladder narrows the carried front and retries on
       the same candidate; [InputCapacity] would rotate to a candidate that
       refuses the same input. The status is the canonical payload-too-large
       signal this type names; the app-server's own code is a generic
       invalid-params, and the size fact is the typed data the parser already
       witnessed. *)
    (match Runtime_codex_app_server.input_capacity_refusal error with
     | Some _ ->
       Agent_core.Error.Api
         (Agent_core.Retry.InvalidRequest
            { message = Runtime_codex_app_server.error_to_string error
            ; reason =
                Agent_core.Retry.Request_body_refused_by_provider { status = 413 }
            })
     | None ->
       Agent_core.Error.Provider
         (Llm_provider.Error.ProviderReportedError
            { provider = "codex_app_server"
            ; error_type = Some "rpc_error"
            ; detail =
                Printf.sprintf
                  "%s%s: %s"
                  method_
                  (Option.fold ~none:"" ~some:(Printf.sprintf " (code %d)") code)
                  message
            }))
  | Runtime_codex_app_server.Unsupported_server_request method_ ->
    Agent_core.Error.Provider
      (Llm_provider.Error.UnknownVariant
         { type_name = "codex_app_server.server_request"; value = method_ })
  (* The handshake's account/read refusal. Reported as the request's own
     provider failure; the session-side consequence (the prior settlement
     stands, the claim releases as transient) is decided in
     [recovery_failure_of_client_error], not here. *)
  | Runtime_codex_app_server.Account_read_failed _ as error ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderReportedError
         { provider = "codex_app_server"
         ; error_type = Some "account_read_failed"
         ; detail = Runtime_codex_app_server.error_to_string error
         })
  (* Effectful failed turns are fenced out of same-turn retry by
     [Keeper_provider_attempt_effect] at the driver level, so this mapping
     stays purely descriptive of what the provider reported. *)
  | Runtime_codex_app_server.Turn_failed { detail; codex_error_info; _ } as error ->
    Agent_core.Error.Provider (turn_failure_to_provider_error error ~detail codex_error_info)
  | Runtime_codex_app_server.Timeout { seconds; turn_accepted = (Some false | None); _ } ->
    (* Codex producers always set [Some]; [None] is unreachable here and maps
       like [Some false] to keep the match total. *)
    Agent_core.Error.Api
      (Agent_core.Retry.Timeout
         { message =
             Printf.sprintf
               "Codex app-server did not finish an admission step within %.3fs before turn/start"
               seconds
         ; phase = None
         })
  (* Keep timeout evidence available to candidate backpressure for the next
     turn. [observe_failed_dispatch] records the ambiguous dispatch separately,
     so the driver's effect fence still forbids replay within this turn. *)
  | Runtime_codex_app_server.Timeout { seconds; turn_accepted = Some true; _ } ->
    Agent_core.Error.Api
      (Agent_core.Retry.Timeout
         { message =
             Printf.sprintf
               "Codex app-server did not finish an admission-bounded step within %.3fs \
                after turn/start was written; completion is unconfirmed"
               seconds
         ; phase = None
         })
  (* Server-reported "interrupted" turn status and host graceful shutdown:
     not a provider fault, so rotation to another runtime would re-run a turn
     that was intentionally stopped. Both stay off the rotation chain — the
     carrier is still an agent-core internal error, which
     [core_error_to_runtime_outcome] reads as [None] — and carry the stop as
     a typed value, so the chat pane reads what to draw from the value, not
     from the sentence. *)
  | Runtime_codex_app_server.Turn_interrupted ->
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Host_stopped_turn
         { runtime_id = "codex_app_server"
         ; stop = Keeper_internal_error.Runtime_reported_interrupt
         })
  | Runtime_codex_app_server.Runtime_shutting_down ->
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Host_stopped_turn
         { runtime_id = "codex_app_server"
         ; stop = Keeper_internal_error.Host_graceful_shutdown
         })
  | Runtime_codex_app_server.Stopped_by_host _ ->
    Agent_core.Error.Internal
      "Codex host stop escaped the typed checkpoint boundary"
;;

let recovery_failure_of_client_error = function
  | Runtime_codex_app_server.Reasoning_effort_admission_failed _
  (* Found before thread/start: nothing of the turn was sent. *)
  | Runtime_codex_app_server.Pre_tool_hook_not_in_force _ ->
    Keeper_official_client_session_store.Pre_dispatch_failed
  | Runtime_codex_app_server.Account_read_failed _ ->
    (* The handshake's account/read is refused before thread/resume and
       turn/start are sent: the exchange touched no session, so the prior
       settlement stands and the release path restores it. The refusal of
       the request itself still reaches its caller unchanged. *)
    Keeper_official_client_session_store.Pre_dispatch_failed
  | Runtime_codex_app_server.Spawn_refused refusal ->
    Keeper_official_client_session_store.recovery_failure_of_spawn_refusal refusal
  | Runtime_codex_app_server.Turn_interrupted
  | Runtime_codex_app_server.Runtime_shutting_down
  | Runtime_codex_app_server.Process_exited _
  | Runtime_codex_app_server.Turn_input_write_failed _
  | Runtime_codex_app_server.Timeout _ ->
    Keeper_official_client_session_store.Transport_interrupted
  | Runtime_codex_app_server.Invalid_config _
  | Runtime_codex_app_server.Protocol_error _
  | Runtime_codex_app_server.Rpc_error _
  | Runtime_codex_app_server.Unsupported_server_request _ ->
    Keeper_official_client_session_store.Protocol_failed
  | Runtime_codex_app_server.Subscription_required _
  | Runtime_codex_app_server.Turn_failed _ ->
    Keeper_official_client_session_store.Provider_rejected
  | Runtime_codex_app_server.Context_window_exceeded
      { tool_effect_attempted; _ } ->
    (* Same admission rule as the Claude Code runtime: an input the provider
       proved over capacity must not be auto-replayed next cycle. The Codex
       error carries [response_emitted] for parity but the fence deliberately
       reads only the tool-effect axis, so an observed tool effect fences and
       everything else is a floor-exhausted rejection. Adopting the second
       axis here would widen the fence; that is left as an explicit decision,
       not a silent default. *)
    Keeper_official_client_session_store.Input_rejected
      (if tool_effect_attempted
       then Keeper_official_client_session_store.Effect_fenced
       else Keeper_official_client_session_store.Bootstrap_floor_exceeded)
  | Runtime_codex_app_server.Stopped_by_host _ ->
    Keeper_official_client_session_store.Protocol_failed
;;

(* A Gate continuation may only resume the thread it was captured in. When
   that thread refuses the resume as a context overflow, the thread itself is
   taken as full: a Resume sends none of the conversation, so shrinking
   history does not change its input, and no fresh start may carry the
   continuation. The retained receipts a Resume injects can be what overflows
   instead; that case is recorded the same way (RFC
   retained-results-carrier-shrinks-to-an-address §5.4). It is recorded
   [Vendor_session_full], as in the Claude Code lane: the Gate operation fails
   for good, whether a tool effect came first stays in the record, and the
   next ordinary turn starts fresh. *)
let recovery_failure_of_attempt ~thread_mode ~gate_continuation error =
  match thread_mode, gate_continuation, error with
  | ( Runtime_codex_app_server.Resume _
    , true
    , Runtime_codex_app_server.Context_window_exceeded { tool_effect_attempted; _ } ) ->
    Keeper_official_client_session_store.Vendor_session_full
      (if tool_effect_attempted
       then Keeper_official_client_session_store.Activity_observed
       else Keeper_official_client_session_store.No_activity_observed)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Invalid_config _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Spawn_refused _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Reasoning_effort_admission_failed _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Pre_tool_hook_not_in_force _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Account_read_failed _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Turn_input_write_failed _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Protocol_error _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Rpc_error _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Subscription_required _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Unsupported_server_request _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Context_window_exceeded _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Turn_failed _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Stopped_by_host _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Turn_interrupted)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Runtime_shutting_down)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Process_exited _)
  | ((Runtime_codex_app_server.Start | Runtime_codex_app_server.Resume _), (true | false), Runtime_codex_app_server.Timeout _) ->
    recovery_failure_of_client_error error
;;

(* Codex ships its own file tools and neither it nor MASC can switch them
   off -- [permissions_profile_of_posture] says as much. Under [Native_read]
   they run in a read-only sandbox, so the model holds a working [Write] and a
   refused [apply_patch] at the same time and cannot tell them apart until one
   of them fails. The refusal it meets first is the one it reports: a keeper
   with an open write path stopped for six hours saying the workspace was
   read-only.

   This states which of the two the session refused. It is a projection of the
   configuration MASC already chose, not an instruction -- what the keeper does
   about it stays the keeper's.

   Checked against codex-cli 0.149.1 on 2026-08-25, profile ids re-read from
   0.153.2 on 2026-09-04. MASC reaches the read-only posture through its own
   named permissions profile [masc-keeper-read] ([thread/start]'s
   [permissions]), whose file-system entries are all read, not through
   [sandbox] and its [SandboxMode] vocabulary, which this client never
   sends. Under the vendor's [:read-only] a session refused a built-in patch
   with the wording this note contradicts: "patch rejected: writing is blocked
   by read-only sandbox" (openai/codex#30712, #24806); the wording under
   [masc-keeper-read] is not re-read.

   The MASC tools go on working because Codex does not apply the sandbox to
   MCP-provided tools. That is reported as a hole rather than a promise --
   openai/codex#4152, closed without an answer -- so it is the assumption to
   check first if writes start failing. If Codex closes it, [Native_read]
   leaves a keeper with no write path at all, and the posture is what has to
   change; a note about which tool to reach for would then be wrong. *)
let native_posture_note = function
  | Runtime_native_tools.Native_read ->
    Prompt_registry.render_prompt_template Prompt_names.keeper_codex_native_read []
    |> Result.map (fun note -> [ String.trim note ])
  | Runtime_native_tools.Native_full | Runtime_native_tools.Native_none -> Ok []
;;

(* A dispatched turn may have effects even if no tool/text notification made
   it back to MASC. Preserve that uncertainty before mapping its failure into
   provider evidence. Setup failures submitted no turn and remain rotatable. *)
let failed_before_turn_start = function
  | Runtime_codex_app_server.Timeout { turn_accepted = (Some false | None); _ } -> true
  (* [turn_accepted = false] on an exit is the same fence as on a time-out:
     the client died during initialize, account/read or thread/start, before
     any complete turn/start frame was written (#59302). *)
  | Runtime_codex_app_server.Process_exited { turn_accepted = false; _ } -> true
  (* The hook is checked before thread/start, so no turn/start was
     written. *)
  | Runtime_codex_app_server.Pre_tool_hook_not_in_force _ -> true
  (* A protocol or RPC failure is only pre-turn when the caller has not
     written turn/start yet; the fence at the call site ([turn_start_written])
     is what proves nothing was sent. The same failure after turn/start stays
     dispatched because that fence fails. *)
  | Runtime_codex_app_server.Protocol_error _
  | Runtime_codex_app_server.Rpc_error _ -> true
  | Runtime_codex_app_server.Timeout { turn_accepted = Some true; _ }
  | Runtime_codex_app_server.Process_exited { turn_accepted = true; _ }
  | Runtime_codex_app_server.Turn_input_write_failed _
  | Runtime_codex_app_server.Reasoning_effort_admission_failed _
  | Runtime_codex_app_server.Account_read_failed _
  | Runtime_codex_app_server.Invalid_config _
  | Runtime_codex_app_server.Spawn_refused _
  | Runtime_codex_app_server.Subscription_required _
  | Runtime_codex_app_server.Unsupported_server_request _
  | Runtime_codex_app_server.Context_window_exceeded _
  | Runtime_codex_app_server.Turn_failed _
  | Runtime_codex_app_server.Stopped_by_host _
  | Runtime_codex_app_server.Turn_interrupted
  | Runtime_codex_app_server.Runtime_shutting_down -> false
;;

let observe_failed_dispatch ~observe_transport_uncertain = function
  | Runtime_codex_app_server.Turn_input_write_failed _
  | Runtime_codex_app_server.Timeout { turn_accepted = Some true; _ }
  | Runtime_codex_app_server.Process_exited { turn_accepted = true; _ } ->
    observe_transport_uncertain ()
  | Runtime_codex_app_server.Timeout { turn_accepted = (Some false | None); _ }
  | Runtime_codex_app_server.Process_exited { turn_accepted = false; _ }
  | Runtime_codex_app_server.Reasoning_effort_admission_failed _
  | Runtime_codex_app_server.Pre_tool_hook_not_in_force _
  | Runtime_codex_app_server.Account_read_failed _
  | Runtime_codex_app_server.Invalid_config _
  | Runtime_codex_app_server.Spawn_refused _
  | Runtime_codex_app_server.Protocol_error _
  | Runtime_codex_app_server.Rpc_error _
  | Runtime_codex_app_server.Subscription_required _
  | Runtime_codex_app_server.Unsupported_server_request _
  | Runtime_codex_app_server.Context_window_exceeded _
  | Runtime_codex_app_server.Turn_failed _
  | Runtime_codex_app_server.Stopped_by_host _
  | Runtime_codex_app_server.Turn_interrupted
  | Runtime_codex_app_server.Runtime_shutting_down -> ()
;;

let run_without_lifecycle ~response_clock ~continuation_channel ~on_guidance_prepared ~on_failed_execution ~input_source ~result_scope ~media_store ~official_task_reference ~composed_context ~accepts_image_input ~on_session_settled ~on_results_ready ~turn_start_written ~on_input_never_sent ~retained_results ~minimal_anchor_only_latched ~rollover_eviction_active ~required_native_posture ~official_client_continuation ~runtime_id ~context_window ~configured_reasoning_effort ~quota_scope ~keeper_name ~keeper_turn_id
    ~pre_tool_rejects ~base_path ~goal ~goal_blocks
    ~system_prompt ~tools ~loading_plan ~initial_messages ~project_history
    ~on_transmitted_model_input ~hooks
    ~context_injector ~context ~terminal_effect_state ~event_bus ~raw_trace ~on_event
    ~observe_effect_attempted ~observe_successful_tool_completion ~observe_transport_uncertain
    ~on_tool_execution ~on_official_client_tool_boundary ~on_official_client_result_handoff ~on_native_action ~on_native_tool_completion ~on_native_tool_progress
    ~on_usage_report ~(account : Runtime_codex_app_server.authorized_account)
    ~(config : Runtime_execution.codex_app_server) =
  on_results_ready None;
  match Eio_context.get_env_opt (), Eio_context.get_clock_opt () with
  | None, _ ->
    Error
      (config_error
         ~field:"eio_env"
         "Codex app-server runtime requires the initialized Eio standard environment")
  | _, None ->
    Error
      (config_error
         ~field:"eio_clock"
         "Codex app-server runtime requires the initialized Eio clock")
  | Some env, Some clock ->
    let* git_author_environment =
      Keeper_id.Keeper_name.of_string keeper_name
      |> Result.map Host.git_author_environment
      |> Result.map_error (config_error ~field:"keeper_name")
    in
    let receipts =
      Option.map (fun notify -> Keeper_official_client_tool_receipts.create ~delivery:Keeper_official_client_tool_receipts.Immediate ~notify) on_tool_execution
    in
    let hooks = match hooks with Some hooks -> hooks | None -> Agent_core.Hooks.empty in
    let hooks =
      match receipts with
      | Some receipts -> Keeper_official_client_tool_receipts.hooks receipts hooks
      | None -> hooks
    in
    let owner_epoch = Keeper_official_client_session_store.process_epoch () in
    let* stored_session =
      Keeper_official_client_session_store.load_reconciled_for_runtime
        ~base_path
        ~keeper_name
        ~client_kind:Codex
        ~runtime_id
        ~current_owner_epoch:owner_epoch
        ~required_at:(Time_compat.now ())
    in
    let* claim_plan =
      match
        Keeper_official_client_session_store.plan_claim
          ~expected:stored_session
          ~client_kind:Codex
          ~runtime_id
      with
      | Ok plan -> Ok plan
      | Error error -> Error (Keeper_official_client_session_store.core_error_of_claim_error error)
    in
    let superseded_rejection =
      Keeper_official_client_session_store.superseded_input_rejection
        ~expected:stored_session
        ~client_kind:Codex
        ~runtime_id
    in
    let minimal_anchor_only =
      match superseded_rejection with
      | Keeper_official_client_session_store.Superseding_bootstrap_floor_exceeded ->
        rollover_eviction_active := true;
        if not !minimal_anchor_only_latched
        then (
          minimal_anchor_only_latched := true;
          Log.Keeper.info ~keeper_name
            "Codex superseding Input_rejected(Bootstrap_floor_exceeded) with minimal anchor-only fresh start runtime=%s"
            runtime_id);
        true
      | Keeper_official_client_session_store.Superseding_effect_fenced ->
        rollover_eviction_active := true;
        Log.Keeper.info ~keeper_name
          "Codex superseding Input_rejected(Effect_fenced) on next turn into fresh session runtime=%s"
          runtime_id;
        !minimal_anchor_only_latched
      | Keeper_official_client_session_store.Not_superseding_input_rejection ->
        !minimal_anchor_only_latched
    in
    let posture_source =
      Runtime_native_tools.posture_source_of_required required_native_posture
    in
    (* A [none] the program asks for is to be kept on a Codex client that was
       measured to ask first. A [none] the Keeper's TOML declares runs at
       [read] on Codex, as before. No caller passes a judgement yet, so this
       is [false] for every turn today. *)
    let none_supported =
      Runtime_execution.own_tools_closed
        (Runtime_execution.own_tools ~measured:None (Codex_app_server config))
      && (match posture_source with
          | Runtime_native_tools.Program_defined _ -> true
          | Runtime_native_tools.Declared_on_disk -> false)
    in
    (* Before the plan is read. A moved surface has to change thread_mode and
       the ordinal too, not just what the store writes, or the adapter asks the
       provider to resume a thread the store has already replaced.
       [Host.prepare_turn] returns the same list it was given -- it only
       validates forced tool choice -- so hashing the input here is the digest
       that reaches [claim]. *)
    let* native_posture =
      Host.resolve_native_posture
        ~posture_source
        ~base_path
        ~keeper_name
        ~client_label:"Codex"
        ~default:Runtime_native_tools.codex_default
        ~none_supported
    in
    (* Built-in reads do not pass masc: their writers go on the session
       record before the turn runs (RFC a-turn-that-read-others-text-asks-before-acting-outward §3.5).
       The home turns Codex's own MCP servers off, so no declared server runs. *)
    let* () =
      Keeper_tool_entry.record_native_reads ~base_path ~input_source ~declared_servers:false
        native_posture
    in
    let* posture_notes =
      native_posture_note native_posture
      |> Result.map_error (Keeper_internal_error.guidance_preparation_unavailable
          ~field:Prompt_names.keeper_codex_native_read)
    in
    let* sandbox_profile =
      match required_native_posture with
      | Some _ -> Ok None
      | None ->
        let* defaults =
          Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
            ~base_path keeper_name
          |> Result.map_error (fun error ->
            config_error ~field:"keeper.sandbox_profile"
              (Keeper_types_profile.keeper_toml_load_error_to_string error))
        in
        Ok defaults.sandbox_profile
    in
    let config_dir = Env_config_core.masc_config_dir_opt () in
    let* native_cwd =
      Keeper_native_cwd.resolve ~config_dir
        ~base_path ~keeper_name ~sandbox_profile Keeper_native_cwd.Codex_app_server
      |> Result.map_error (config_error ~field:"codex_app_server.native_workspace")
    in
    let* user_home =
      Keeper_native_cwd.codex_home ~config_dir ~base_path ~keeper_name
      |> Result.map_error (config_error ~field:"codex_app_server.native_home")
    in
    let process_cwd = Eio.Path.(Eio.Stdenv.fs env / native_cwd) in
    let* () = on_guidance_prepared () in
    let tool_surface_sha256 =
      Keeper_official_client_session_store.tool_surface_sha256
        ?account_home:(Some (Runtime_official_account.home (Runtime_account_access.account account)))
        ~native_posture
        tools
    in
    let* () = match official_client_continuation with
      | None -> Ok ()
      | Some checkpoint ->
        Keeper_official_client_session_store.validate_continuation ~checkpoint
          ~expected:stored_session ~client_kind:Codex ~runtime_id ~tool_surface_sha256
        |> Result.map_error (fun (_ : string) ->
          Keeper_official_client_session_refusal.core_error Keeper_official_client_session_refusal.Gate_continuation_unresumable) in
    let claim_plan =
      Keeper_official_client_session_store.reconcile_tool_surface
        claim_plan
        ~tool_surface_sha256
    in
    let thread_mode =
      match claim_plan.previous_settlement with
      | None -> Runtime_codex_app_server.Start
      | Some { session_id; _ } ->
        Runtime_codex_app_server.Resume { thread_id = session_id }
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
        ~model_input_projection:
          (Some (project_history ~minimal_anchor_only ~thread_mode
                   ~history_prefix:(Option.to_list historical_task_message)))
        ~hooks:(Some hooks)
    in
    let* prompt, images =
      match goal_blocks with
      | None -> Ok (goal, [])
      | Some blocks ->
        Host.text_and_images_of_blocks
          ~media_store ~runtime_label ~field:"goal_blocks" blocks
    in
    let composed_context = prepared.composed_context in
    let compose_developer_instructions developer_messages =
      (prepared.system_prompt :: posture_notes) @ developer_messages
      |> List.filter (fun piece -> String.trim piece <> "")
      |> String.concat "\n\n"
      |> String.trim
    in
    let* () = Keeper_official_task_reference.require_preserved
      ~reference:historical_task_message prepared.messages
      (* The host's own model-input projection removed the reference it was
         given: a MASC contract break, not a setting or a session state. *)
      |> Result.map_error internal_error in
    (* Preserve the declaration until the selected account admits it. The raw
       run start records this request; the admission hook records the wire
       effort after live negotiation, including on every resumed turn. *)
    let requested_reasoning_effort = prepared.reasoning_effort in
    (* A Resume sends none of the conversation: the thread holds it and
       compacts it itself. What changes per turn or per operation -- the
       context carrier, the Librarian working state and the historical task
       reference ({!Host.is_carried_on_resume}) -- goes in front of the goal,
       as the Claude Code lane sends it. A resumed Codex 0.166.0 thread with
       a restored context reference stores new [developerInstructions] in
       its configuration without appending them to the next model request.
       The standing System prompt therefore also uses the acknowledged
       Developer injection path below when its exact bytes change. Carried
       observations keep their existing current-turn placement.

       History can contain large tool results. Projecting and encoding it for
       a new session is CPU work over immutable messages; keeping it on the
       owner domain stalls HTTP, SSE and every other Keeper sharing that
       scheduler. Vendor-session frontier provenance needs only its message
       count, not an encoding or digest of the canonical conversation. *)
    let started_at = Time_compat.now () in
    let* history, context_frontier, composed_developer_instructions, system_projection =
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        let* developer_messages, history =
          project_messages ~started_at
            (match thread_mode with
             | Runtime_codex_app_server.Start -> prepared.messages
             | Runtime_codex_app_server.Resume _ ->
               (* Runtime_codex_app_server drops history on Resume. Only
                  non-carried System messages can enter developerInstructions;
                  formatting the held conversation here would allocate it again. *)
               List.filter
                 (fun (message : Agent_core.Types.message) ->
                    not (Host.is_carried_on_resume message)
                    && match message.role with
                       | Agent_core.Types.System -> true
                       | Agent_core.Types.User | Agent_core.Types.Assistant
                       | Agent_core.Types.Tool -> false)
                 prepared.messages)
        in
        let snapshot_messages =
          List.filter (fun message -> not (Host.is_composed_system_context message))
            prepared.messages in
        let context_frontier : Keeper_official_client_session_store.context_frontier =
          { message_count = List.length snapshot_messages;
            delivery = (match thread_mode with
              | Runtime_codex_app_server.Start -> Prepared_start_context
              | Runtime_codex_app_server.Resume _ -> Held_by_vendor_session);
            acknowledged_turn = None; held_context = [] } in
        (* [None] here means "send no developerInstructions": [optional_field]
           omits the member and the app-server runs the thread on Codex's own
           default instructions. The probe and fusion callers build [None] on
           purpose and do not pass through here. This composition always carries
           [prepared.system_prompt], which [Host.prepare_turn] refused when blank,
           so the joined text is never empty. A check on the joined text could
           not see a blank keeper prompt behind the posture note this lane
           appends (#33165). *)
        let composed_developer_instructions =
          compose_developer_instructions developer_messages
        in
        let system_projection = compose_developer_instructions [] in
        Ok (history, context_frontier, composed_developer_instructions, system_projection))
    in
    let previously_held = Keeper_official_client_session_store.held_context_for_resume
      claim_plan ~expected:stored_session in
    let system_plan = Keeper_codex_system_context.prepare
      ~full_system:system_projection
      ~system_prompt:prepared.system_prompt ~posture_notes
      ~assembly:composed_context
      ~previously_held:(match thread_mode with
        | Runtime_codex_app_server.Start -> None
        | Runtime_codex_app_server.Resume _ -> Some previously_held) in
    let system_receipt = system_plan.full_receipt in
    let prompt, held_context =
      match thread_mode with
      | Runtime_codex_app_server.Start ->
        Host.start_prompt prepared prompt,
        Host.start_held_context ~turn_observation:prepared.turn_observation
          ?composed_context prepared.messages
      | Runtime_codex_app_server.Resume { thread_id } ->
        let goal =
          Keeper_turn_bridge.prepend_resume_handoff
            ~input_source
            ~base_path
            ~keeper_name
            ~client_kind:Keeper_semantic_execution.Codex
            ~runtime_id
            ~session_id:thread_id
            ~goal:prompt
        in
        let delivery = Host.resume_prompt ~goal
          ~turn_observation:prepared.turn_observation ?composed_context
          ~system_observations_in_developer:system_plan.observations_in_developer
          ~held:previously_held prepared.messages in
        delivery.prompt, delivery.held_context
    in
    let held_context = Keeper_codex_system_context.with_carried_context system_plan held_context in
    let context_frontier = { context_frontier with held_context } in
    let settled_held_context = ref held_context in
    let developer_instructions = Some composed_developer_instructions in
    (* Completion Authority is current-turn User context on Start and Resume;
       it never enters the vendor's persistent developerInstructions. Other
       Start System context keeps its existing instruction surface. *)
    (* Ordinary context keeps its existing placement. Receipts that outlived
       a cancelled vendor cell enter both Start and Resume as acknowledged
       developer items, independently of the previous session's survival.
       Every attempt of the run carries the snapshot its first attempt
       loaded, in the form the run holds by then, and acknowledges that
       snapshot (RFC retained-results-carrier-shrinks-to-an-address §5.1,
       §6.1). The form is by address from the start when the run supersedes a
       size rejection, and otherwise once the capacity-refusal hook switched
       it. *)
    let* tool_outbox, retained_carrier =
      Keeper_official_client_retained_results.load
        ~keeper_name
        ~superseded:
          (Keeper_official_client_session_store.superseded_size_refusal
             ~expected:stored_session
             ~client_kind:Codex
             ~runtime_id)
        retained_results
      |> Result.map_error internal_error in
    (* Resume configuration seeds native compaction but does not update the
       current model request. The runtime ACKs the System plan's Developer
       packet before turn/start; only completed settlement retains its basis.
       A changed operation/Goal with the same exact issued base sends the
       observation snapshot, not another whole copy of the base. *)
    let developer_context =
      system_plan.developer_context
      @ Keeper_client_tool_outbox.carrier_context retained_carrier in
    let terminal_error = ref None in
    let prompt_sent_at = ref None in
    let terminal_http_failure = ref None in
    (* Reported only after the complete turn/start write. A Resume sent none of
       the conversation; the thread holds it. *)
    let report_transmitted_input () =
      turn_start_written := true;
      prompt_sent_at := Some (Mtime_clock.now ());
      match
        on_transmitted_model_input
          (match thread_mode with
           | Runtime_codex_app_server.Start -> Host.Whole_input_transmitted prepared.messages
           | Runtime_codex_app_server.Resume _ -> Host.Held_by_client_session)
      with
      | () -> ()
      | exception exn ->
        let backtrace = Printexc.get_raw_backtrace () in
        (* This callback is entered only after a complete turn/start write.
           Losing its observation cannot restore pre-dispatch retry safety. *)
        observe_transport_uncertain ();
        Printexc.raise_with_backtrace exn backtrace
    in
    (* RFC-a-keeper-built-in-tool-reads-only-its-own-folder §3.2: a Yolo
       Keeper's shell reads the system but not the server's private folders
       (the workspace's .masc and the user's MASC config directory) nor the
       account home that holds the sign-in. Its own folder and HOME lie under
       the config directory and are reopened; the profile reopens the
       workspace roots itself. On codex-cli 0.179.0 the client still runs
       with its account home refused, and the shell cannot read it. *)
    let full_shell_boundary =
      match native_posture with
      | Runtime_native_tools.Native_full ->
        Some
          { Runtime_codex_app_server.refused =
              List.map Fs_compat.realpath_lenient
                (Common.masc_dir_from_base_path ~base_path
                 :: Runtime_official_account.home (Runtime_account_access.account account)
                 :: Option.to_list config_dir)
          ; reopened = [ Fs_compat.realpath_lenient user_home ]
          }
      | Runtime_native_tools.Native_read | Runtime_native_tools.Native_none -> None
    in
    let client_config =
      { Runtime_codex_app_server.cli_path = config.cli_path
      ; isolated_home = None
      ; model = config.model
      ; context_window
      ; native = native_posture
      ; pre_tool_hook = None
      ; developer_instructions
      ; admission_timeout_s = config.timeout_s
      (* A keeper turn is a conversation, not a schema contract: nothing
         downstream parses its text against a domain schema. *)
      ; output_schema = None
      ; git_author_environment
      ; user_home = Some user_home
      ; full_shell_boundary
      }
    in
    let* (host_dynamic_tools, _) =
      Host.dynamic_tools
        ~continuation_channel
        ~result_scope:None
        ~arrived_stimuli:Host.Arrived_stimuli_disabled
        ~content_transport:Runtime_official_client_tool.Codex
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
      List.map
        (codex_dynamic_tool
           ~observe_effect_attempted
           ~observe_successful_tool_completion)
        host_dynamic_tools
    in
    (* The only size this tree reports for a turn is
       [keeper_unified_turn.ml]'s [system_and_user_bytes], which sums
       [system_prompt + world_state + user_message] and nothing else. The
       history and the tool declarations reach the provider through
       [thread/inject_items] and [thread/start]'s [dynamicTools], so a live
       keeper can report 6,971 bytes used of a 128,000 budget while the server
       answers that the context window is full (#28071). A [Start] also injects
       the whole history into the new thread, so "fresh" does not mean "empty
       context" — the mode is recorded because the injection only happens on
       that branch. Sizes are the bytes this process holds, not provider
       tokens; they bound the request, they do not price it.

       [tool_surface_bytes] counts every declared tool, including those the
       spec marks [deferLoading]. [upfront_*] is the share declared [Upfront],
       which the model has in context from the start. *)
    let upfront_tools = Runtime_official_client_tool.upfront_tools dynamic_tools in
    Log.Keeper.info
      ~keeper_name
      "%s turn composition: mode=%s prompt_bytes=%d developer_instructions_bytes=%d developer_context_bytes=%d \
       history_messages=%d history_bytes=%d tools=%d tool_surface_bytes=%d \
       upfront_tools=%d upfront_bytes=%d"
      runtime_label
      (match thread_mode with
       | Runtime_codex_app_server.Start -> "start"
       | Runtime_codex_app_server.Resume _ -> "resume")
      (String.length prompt)
      (Option.fold ~none:0 ~some:String.length client_config.developer_instructions)
      (List.fold_left (fun bytes text -> bytes + String.length text) 0 developer_context)
      (List.length history)
      (Runtime_codex_app_server.history_bytes history)
      (List.length dynamic_tools)
      (Runtime_codex_app_server.dynamic_tool_bytes dynamic_tools)
      (List.length upfront_tools)
      (Runtime_codex_app_server.dynamic_tool_bytes upfront_tools);
    let* () =
      match
        Runtime_codex_app_server.validate_turn
          ~dynamic_tools
          ~thread:(Runtime_codex_app_server.Persistent thread_mode)
          ~cwd:process_cwd
          client_config
          ~prompt
          ~images
      with
      | Ok () -> Ok ()
      | Error error -> Error (codex_error_to_core_error error)
    in
    let raw_trace_run =
      match raw_trace with
      | None -> None
      | Some sink ->
        Host.observe_raw_trace ~keeper_name ~stage:Host.Run_start (fun () ->
          Agent_core.Raw_trace.start_run
            sink
            ~agent_name:keeper_name
            ~prompt
            ?model:config.model
            ?reasoning_effort:
              (Option.map
                 Llm_provider.Reasoning_effort.to_string
                 requested_reasoning_effort)
            ())
    in
    let* (host_dynamic_tools, result_producer) =
      Host.dynamic_tools
        ~continuation_channel
        ~result_scope:(Some result_scope)
        ~base_path
        ~arrived_stimuli:(Host.arrived_stimuli_of_input_source input_source)
        ~content_transport:Runtime_official_client_tool.Codex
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
    let confirmed_tool_calls = ref [] in
    let close_delivery_frontier () =
      if Option.is_none !produced_results then
        produced_results := Option.map (fun producer ->
          Keeper_client_tool_outbox.close_delivery_frontier producer
          |> fun snapshot -> Keeper_client_tool_outbox.retain_confirmed_calls snapshot
              ~call_ids:!confirmed_tool_calls) result_producer
    in
    let dynamic_tools =
      List.map
        (codex_dynamic_tool
           ~observe_effect_attempted
           ~observe_successful_tool_completion)
        host_dynamic_tools
    in
    let* claimed_session =
      match
        Keeper_official_client_session_store.claim_with_context_frontier
          ~context_frontier:(Some context_frontier)
          ~base_path
          ~keeper_name
          ~expected:stored_session
          ~client_kind:Codex
          ~owner_epoch
          ~runtime_id
          ~tool_surface_sha256
          ~updated_at:(Time_compat.now ())
      with
      | Ok session -> Ok session
      | Error detail ->
        let error = internal_error ("Codex session claim failed: " ^ detail) in
        finish_raw_error ~keeper_name raw_trace_run error;
        Error error
    in
    let session_state = ref claimed_session in
    let visited_sessions = ref (Option.to_list stored_session @ [ claimed_session ]) in
    let set_session next =
      visited_sessions := !visited_sessions @ [ next ];
      session_state := next
    in
    let recovery_failure =
      ref Keeper_official_client_session_store.Transport_interrupted
    in
    (* Set when a thread request (thread/start, thread/resume) reaches Codex
       stdin. Setup traffic (initialize, account) is not a context
       submission, so a refusal with this unset never disturbed the vendor
       thread: the claim is reverted instead of recovered. *)
    let thread_request_transmitted = ref false in
    let update_session label transition =
      match transition !session_state with
      | Ok next ->
        set_session next;
        Ok ()
      | Error detail ->
        recovery_failure := Keeper_official_client_session_store.State_persistence_failed;
        Error (Printf.sprintf "Codex session %s failed: %s" label detail)
    in
    let require_recovery detail =
      match !session_state with
      | { Keeper_official_client_session_store.phase =
            (Ready | Settled _ | Recovery_required _)
        ; _
        } ->
        Ok ()
      | ({ Keeper_official_client_session_store.phase =
             (Start _ | Active _ | Turn_inflight _)
         ; _
         } as expected) ->
        (match
           Keeper_official_client_session_store.require_recovery
             ~base_path
             ~keeper_name
             ~expected
             ~failure:!recovery_failure
             ~detail
             ~required_at:(Time_compat.now ())
         with
         | Ok recovery ->
           set_session recovery;
           Ok ()
         | Error detail -> Error detail)
    in
    let settle_failed_claim detail =
      match
        Keeper_official_client_session_store.failure_disposition
          !recovery_failure
      with
      | Transient ->
        (match !session_state with
         | { phase = (Ready | Settled _ | Recovery_required _); _ } -> Ok ()
         | ({ phase = (Start _ | Active _ | Turn_inflight _); _ } as expected) ->
           (match
              Keeper_official_client_session_store.release_transient
                ~base_path
                ~keeper_name
                ~expected
                ~failure:!recovery_failure
                ~released_at:(Time_compat.now ())
            with
            | Ok released ->
              set_session released;
              Ok ()
            | Error detail -> Error detail))
      | Ambiguous | Fatal -> require_recovery detail
    in
    let started_at = Time_compat.now () in
    let settle_host_stop stop =
      match (!session_state).Keeper_official_client_session_store.phase with
      | Turn_inflight { session_id; turn_id = Some turn_id; _ } ->
        let projected =
          Host.host_stop_result
            ~keeper_name
            ?keeper_turn_id
            ~runtime_id
            ~model:(Option.value client_config.model ~default:runtime_id)
            ~session_id
            ~turn_id
            ~provider_turn_ordinal:turn_count
            ~turns_used:turn_count
            ~latency_ms:
              (Some (Int.of_float ((Time_compat.now () -. started_at) *. 1000.0)))
              (* A host stop ends the turn from inside a tool call, before
                 the app-server's thread/tokenUsage/updated for the response
                 that asked for it arrives. Frames of earlier responses in
                 the turn were already reported on the stream. *)
            ~request_context:None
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
        recovery_failure := Keeper_official_client_session_store.State_persistence_failed;
        (match
           (* A tool boundary does not report whether Codex compacted the
              thread. Re-send context on the next Resume rather than treating
              an unobserved copy as held. The standing System is held either
              way: a compaction re-renders it from [developerInstructions]. *)
           Keeper_official_client_session_store.settle_holding
             ~held_context:system_plan.persistent_context
             ~base_path
             ~keeper_name
             ~expected:!session_state
             ~session_id
             ~turn_id
             ~updated_at:(Time_compat.now ())
         with
         | Error detail ->
           Error (internal_error ("Codex host-stop settlement failed: " ^ detail))
         | Ok settled ->
           set_session settled;
           on_session_settled settled;
           let* result = projected in
           on_results_ready (Some (Keeper_client_tool_outbox.pending_consumption [tool_outbox]));
           Ok result)
      | Ready | Start _ | Active _ | Turn_inflight { turn_id = None; _ }
      | Recovery_required _ | Settled _ ->
        Error
          (internal_error
             "Codex host stop arrived without an acknowledged provider turn")
    in
    let settle_cancellation exn =
      let backtrace = Printexc.get_raw_backtrace () in
      recovery_failure
        := (if Keeper_owner_signals.is_owner_cancel_reason exn then
              Keeper_official_client_session_store.Owner_stopped_turn
            else Keeper_official_client_session_store.Transport_interrupted);
      let detail = "Codex turn cancelled: " ^ Printexc.to_string exn in
      (match Eio.Cancel.protect (fun () -> settle_failed_claim detail) with
       | Ok () -> ()
       | Error recovery_detail ->
         Log.Keeper.error
           ~keeper_name
           "Codex cancellation recovery persistence failed: %s"
           recovery_detail);
      (match
         Eio.Cancel.protect (fun () ->
           finish_raw_error ~keeper_name raw_trace_run (internal_error detail))
       with
       | () -> ());
      Printexc.raise_with_backtrace exn backtrace
    in
    let settle_unexpected_exception exn =
      let backtrace = Printexc.get_raw_backtrace () in
      (match Keeper_official_client_session_store.failure_disposition !recovery_failure with
       | Transient ->
         recovery_failure := Keeper_official_client_session_store.Transport_interrupted
       | Ambiguous | Fatal -> ());
      let detail = "Codex turn raised unexpected exception: " ^ Printexc.to_string exn in
      (match Eio.Cancel.protect (fun () -> settle_failed_claim detail) with
       | Ok () -> ()
       | Error recovery_detail ->
         Log.Keeper.error
           ~keeper_name
           "Codex unexpected-exception recovery persistence failed: %s"
           recovery_detail);
      (match
         Eio.Cancel.protect (fun () ->
           finish_raw_error ~keeper_name raw_trace_run (internal_error detail))
       with
       | () -> ());
      Printexc.raise_with_backtrace exn backtrace
    in
    let turn_result =
      try
        let observe_stream =
          codex_stream_callback ?receipts ?on_native_tool_completion ?on_native_tool_progress
          ~keeper_name ~quota_scope ~raw_trace_run ~turn_count ~on_native_action
          ~on_usage_report
          ~position:
            (match thread_mode with
             | Runtime_codex_app_server.Start -> Keeper_usage_resolution.Fresh
             | Runtime_codex_app_server.Resume _ -> Keeper_usage_resolution.Resumed)
          on_event
        in
        let on_stream_event event =
          (* Native actions do not carry a MASC tool producer's read-only
             contract. Keep their effects fenced, including a completed item
             whose start was not observed. *)
          (match event with
           | Runtime_codex_app_server.Native_tool_started _
           | Native_tool_finished _ -> observe_effect_attempted ()
           | Tool_delivery_closed _ -> close_delivery_frontier ()
           | Compaction_observed -> settled_held_context := system_plan.persistent_context
           | Usage_reported { frame; _ } ->
             (* The final usage keeps only the newest request. A compaction
                earlier in this turn still invalidates its other context
                receipts. *)
             (match frame with
              | Runtime_codex_app_server.Counted { last = Context_estimate _; _ }
              | Context_window_filled _ -> settled_held_context := [ system_receipt ]
              | Counted { last = Request_usage _; _ } -> ())
           | Native_tool_progress _ | Turn_started _ | Text_delta _ | Thinking_delta _ | Text_completed _ | Thinking_completed _ | Media_output _ | Dynamic_tool_started _
           | Dynamic_tool_finished _ | Elicitation_cancelled _ | Pre_tool_hook_run_finished _
           | Usage_windows_reported _ | Turn_finished _ -> ());
          Option.iter (fun observe -> observe event) observe_stream
        in
        (match
       Runtime_codex_app_server.run_turn
         ~on_protocol_result:(fun _ ->
           Keeper_official_client_attempt.Response_clock.record response_clock (Time_compat.now ()))
         ~mgr:(Posix_spawn_process_mgr.foreground_mgr ~clock
           ~grace_seconds:Process_eio.child_exit_grace_seconds)
         ~clock
         ~cwd:process_cwd
         ~dynamic_tools
         ?reasoning_effort:requested_reasoning_effort
         ~on_reasoning_effort_resolved:(fun ~model ~requested ~effective ->
           let wire effort = match effort with
             | None -> `Null
             | Some value -> `String (Llm_provider.Reasoning_effort.to_string value) in
           (match requested, effective with
            | Some asked, Some admitted when Llm_provider.Reasoning_effort.compare asked admitted <> 0 ->
              Log.Keeper.info ~keeper_name
                "Codex reasoning effort clamped to account metadata: model=%s asked=%s effective=%s"
                model (Llm_provider.Reasoning_effort.to_string asked)
                (Llm_provider.Reasoning_effort.to_string admitted)
            | _ -> ());
           Option.iter (fun active ->
             (* See Host.observe_raw_trace: it already logs trace errors without changing admission. *)
             ignore (Host.observe_raw_trace ~keeper_name ~stage:Host.Reasoning_effort (fun () ->
               Agent_core.Raw_trace.record_hook_invoked active
                 ~hook_name:"codex_reasoning_effort" ~hook_decision:"admitted"
                 ~hook_detail:(Yojson.Safe.to_string (`Assoc [
                   "model", `String model; "requested", wire requested; "effective", wire effective])) ()))) raw_trace_run)
         ~thread:(Runtime_codex_app_server.Persistent thread_mode)
         ~history
         ~developer_context
         ~on_undelivered_tool_result:
           (fun (receipt : Runtime_codex_app_server.undelivered_tool_result) ->
             (* Every later request re-reads a retained receipt until a
                completed turn acknowledges it, so it names large bytes by blob
                address, as a host receipt does. *)
             let* response = Keeper_client_tool_outbox.codex_response ~base_path
                 ~min_result_bytes:Keeper_turn_driver_try_provider.aged_result_min_bytes
                 receipt.response in
             let receipt : Keeper_client_tool_outbox.receipt =
               {thread_id=receipt.thread_id;turn_id=receipt.turn_id;call_id=receipt.call_id;
                tool_name=receipt.tool_name;
                arguments=Keeper_client_tool_outbox.Known receipt.arguments;
                response} in
             let* () =
               Keeper_client_tool_outbox.retain ~base_path ~keeper_name
                 ~origin:(Host.tool_result_origin continuation_channel) receipt in
             (* The receipt is committed even if notification cannot commit.
                Startup and the existing maintenance pulse rediscover it.
                A sessionless input runs in a disposable workspace (a base
                path and name no Keeper owns) with no Keeper heartbeat loop
                to wake. *)
             (match input_source with
              | Keeper_request_source.Sessionless _ -> ()
              | Keeper_request_source.Keeper_history _ ->
                (match Keeper_client_tool_outbox_wake.notify ~base_path ~keeper_name with
                 | Ok () -> ()
                 | Error (Keeper_client_tool_outbox_wake.Intake_shutdown_reserved operation_id) ->
                   Log.Keeper.routine ~keeper_name
                     "retained tool result notification held by shutdown operation=%s"
                     (Keeper_shutdown_types.Operation_id.to_string operation_id)
                 | Error (Keeper_client_tool_outbox_wake.Notify_failed detail) -> Log.Keeper.warn ~keeper_name
                     "retained tool result notification deferred: %s" detail
                 | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
                 | exception exn -> Log.Keeper.warn ~keeper_name
                     "retained tool result notification raised: %s" (Printexc.to_string exn)));
             Ok ())
         ~on_tool_response_confirmed:(fun ~call_id ->
           confirmed_tool_calls := call_id :: !confirmed_tool_calls)
         ~on_stream_event
         ~on_thread_ready:(fun ~thread_id ->
           update_session "active transition" (fun expected ->
             Keeper_official_client_session_store.mark_active
               ~base_path
               ~keeper_name
               ~expected
               ~session_id:thread_id
               ~updated_at:(Time_compat.now ())))
         ~on_context_submission:(fun (method_ : Runtime_codex_app_server.context_submission_method) ->
           match method_ with
           | Thread_start | Thread_resume -> thread_request_transmitted := true
           | Thread_inject_items | Turn_start | Dynamic_tool_response -> ())
         ~on_prompt_sent:report_transmitted_input
         ~on_terminal_http_failure:(fun ~status ~received_at ->
           terminal_http_failure := Some (status, received_at))
         ~on_turn_starting:(fun ~thread_id ->
           update_session "turn-starting transition" (fun expected ->
             Keeper_official_client_session_store.mark_turn_starting
               ~base_path
               ~keeper_name
               ~expected
               ~session_id:thread_id
               ~updated_at:(Time_compat.now ())))
         ~on_turn_started:(fun ~thread_id ~turn_id ->
           update_session "turn-started transition" (fun expected ->
             Keeper_official_client_session_store.mark_turn_started
               ~base_path
               ~keeper_name
               ~expected
               ~session_id:thread_id
               ~turn_id
               ~turn_count
               ~updated_at:(Time_compat.now ())))
         ~account
         client_config
         ~prompt
         ~images
     with
     | Error (Runtime_codex_app_server.Stopped_by_host stop) ->
       recovery_failure := Keeper_official_client_session_store.Host_hook_failed;
       (match stop, !terminal_error with
        | Host.Terminal_tool_boundary _, _
          when Option.is_some on_official_client_tool_boundary -> settle_host_stop stop
        | ( Host.Terminal_tool_boundary _
          , Some detail ) -> Error (internal_error detail)
        | ( Host.Terminal_tool_boundary _
          , None ) -> settle_host_stop stop)
     | Error
           ( ( Runtime_codex_app_server.Rpc_error _
             | Runtime_codex_app_server.Account_read_failed _
             | Runtime_codex_app_server.Pre_tool_hook_not_in_force _ )
             as error )
       when not !thread_request_transmitted ->
       (* Setup-stage refusal (initialize, account/read, hooks/list): no
          thread request reached the vendor, so the settled session, ordinal
          and frontier stay exactly as claimed-over. [release_transient]
          cannot restore the claim frontier, hence the byte-exact revert
          instead. The client reads hooks/list before its first thread
          request, so a hook it does not find in force is refused here.
          [Account_read_failed] joined [Rpc_error] here after #47921 split
          it into its own variant: the account/read handshake refusal is
          still a setup-stage refusal (#47715). The arm's reach is the
          [thread_request_transmitted] flag: an RPC stage added between
          account/read and the first thread request will be reverted here
          too, so a PR adding one must read this arm alongside it. *)
       observe_failed_dispatch ~observe_transport_uncertain error;
       (* No thread request was transmitted, so no turn/start can have been
          written: signal the same never-sent witness the turn-start fence
          records for a setup refusal, or the attempt still reads as
          dispatched even though the session was reverted as pre-dispatch. *)
       if not !turn_start_written then on_input_never_sent ();
       if Runtime_codex_app_server.refused_for_spent_usage error
       then
         read_usage_after_quota_refusal
           ~keeper_name ~quota_scope ~clock
           ~cwd:process_cwd
           ~account
           config;
       (match stored_session with
        | Some restore ->
          (match
             Keeper_official_client_session_store.revert_claim
               ~base_path
               ~keeper_name
               ~expected:!session_state
               ~restore
               ~reverted_at:(Time_compat.now ())
           with
           | Ok restored ->
             set_session restored;
             recovery_failure := Keeper_official_client_session_store.Pre_dispatch_failed;
             Error (codex_error_to_core_error error)
           | Error detail ->
             recovery_failure := Keeper_official_client_session_store.State_persistence_failed;
             Error
               (internal_error
                  ("Codex session revert after setup refusal failed: "
                   ^ detail
                   ^ " (original: "
                   ^ Agent_core.Error.to_string (codex_error_to_core_error error)
                   ^ ")")))
        | None ->
          recovery_failure := Keeper_official_client_session_store.Pre_dispatch_failed;
          Error (codex_error_to_core_error error))
     | Error
         (( Runtime_codex_app_server.Invalid_config _
          | Runtime_codex_app_server.Spawn_refused _
          | Runtime_codex_app_server.Reasoning_effort_admission_failed _
          | Runtime_codex_app_server.Pre_tool_hook_not_in_force _
          | Runtime_codex_app_server.Account_read_failed _
          | Runtime_codex_app_server.Turn_input_write_failed _
          | Runtime_codex_app_server.Protocol_error _
          | Runtime_codex_app_server.Rpc_error _
          | Runtime_codex_app_server.Subscription_required _
          | Runtime_codex_app_server.Unsupported_server_request _
          | Runtime_codex_app_server.Context_window_exceeded _
          | Runtime_codex_app_server.Turn_failed _
          | Runtime_codex_app_server.Turn_interrupted
          | Runtime_codex_app_server.Runtime_shutting_down
          | Runtime_codex_app_server.Process_exited _
          | Runtime_codex_app_server.Timeout _ ) as error) ->
       observe_failed_dispatch ~observe_transport_uncertain error;
       (* An admission step timed out or the app-server exited, and no
          turn/start was written, so a retained review may move to its next
          slot (#59302). *)
       if failed_before_turn_start error && not !turn_start_written
       then on_input_never_sent ();
       if Runtime_codex_app_server.refused_for_spent_usage error
       then
         read_usage_after_quota_refusal
           ~keeper_name ~quota_scope ~clock
           ~cwd:process_cwd
           ~account
           config;
       recovery_failure :=
         recovery_failure_of_attempt ~thread_mode
           ~gate_continuation:(Option.is_some official_client_continuation) error;
       (match !prompt_sent_at, !terminal_http_failure with
        | Some sent, Some (status, received) ->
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
              ~error:(Some (Printf.sprintf "Codex reported HTTP %d" status));
            on_failed_execution
              (Runtime_observation.runtime_observation_of_capture ~selected_model:None
                 ~capture ~attempt_details_source:"codex_http_error"
                 ~agent_core_internal_runtime_allowed:false ())
        | None, _ | Some _, None -> ());
       Error (codex_error_to_core_error error)
     | Ok turn ->
       (* A zero-pending terminal does not emit Tool_delivery_closed. Freeze
          its confirmed writes here; an earlier in-flight terminal has already
          frozen its own frontier, excluding later results. *)
       close_delivery_frontier ();
       recovery_failure := Keeper_official_client_session_store.Protocol_failed;
       let expected_resumed =
         match thread_mode with
         | Runtime_codex_app_server.Start -> false
         | Runtime_codex_app_server.Resume _ -> true
       in
       let* () =
         if Bool.equal expected_resumed turn.resumed
         then Ok ()
         else
           Error
             (internal_error
                "Codex app-server reported a thread mode different from the requested session plan")
       in
       recovery_failure := Keeper_official_client_session_store.Host_hook_failed;
       let* () =
         match !terminal_error with
         | None -> Ok ()
         | Some detail -> Error (internal_error detail)
       in
       let latency_ms = Int.of_float ((Time_compat.now () -. started_at) *. 1000.0) in
       (* The spend is the thread's running count, resolved against the
          previous count of the same thread; a repeated frame adds nothing.
          The newest request's [last] rides apart as the context it
          occupied, the way the Claude Code lane keeps its request context.
          A turn whose count a context-window fill replaced has no one count
          that measures it, so it reports no spend rather than the count
          that restarted from zero. *)
       let spend, reported_cache_usage, request_context =
         match turn.usage with
         | Some (Runtime_codex_app_server.Thread_count { last; thread_total }) ->
           ( Some (api_usage_of_token_usage thread_total)
           , Some (reported_cache_usage_of_token_usage thread_total)
           , Some (request_context_of_last_usage last) )
         | Some Runtime_codex_app_server.Thread_count_replaced | None -> None, None, None
       in
       let media_blocks =
         List.map
           (fun (media : Runtime_codex_app_server.media_output) ->
              Agent_core.Types.Image
                { media_type = media.mime_type
                ; source =
                    Llm_provider.Types.Base64
                      (Base64.encode_string media.data_bytes)
                })
           turn.media_outputs
       in
       let text_blocks =
         if String.equal turn.text "" && media_blocks <> []
         then []
         else [ Agent_core.Types.Text turn.text ]
       in
       let response =
         { Agent_core.Types.id = turn.turn_id
         ; model = turn.model
         ; unreadable_tool_uses = []
         ; stop_reason = EndTurn
         ; content = text_blocks @ media_blocks
         ; usage = spend
         ; telemetry =
             Some
               { Agent_core.Types.default_inference_telemetry with
                 request_latency_ms = Some latency_ms
               ; canonical_model_id = Some turn.model
               ; reported_cache_usage
               }
         }
       in
       let* () =
         Host.invoke_turn_completion_hooks
           ~runtime_label
           ~keeper_name
           ~turn_count
           ~hooks
           response
       in
       recovery_failure := Keeper_official_client_session_store.State_persistence_failed;
       let* () =
         match
           Keeper_official_client_session_store.settle_holding
             ~held_context:!settled_held_context
             ~base_path
             ~keeper_name
             ~expected:!session_state
             ~session_id:turn.thread_id
             ~turn_id:turn.turn_id
             ~updated_at:(Time_compat.now ())
         with
         | Ok settled ->
           set_session settled;
           on_session_settled settled;
           Ok ()
         | Error detail ->
           Error (internal_error ("Codex session settlement failed: " ^ detail))
       in
       let stop_reason : Runtime_agent.stop_reason =
         Completed { provider_turn_ordinal = turn_count }
       in
       on_results_ready (Some (Keeper_client_tool_outbox.pending_consumption
         (tool_outbox :: Option.to_list !produced_results)));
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
           ~attempt_details_source:"codex_app_server"
           ~agent_core_internal_runtime_allowed:false
           ~usage_scope:
             (match spend with
              | Some _ -> Runtime_usage_scope.Conversation_cumulative
              | None -> Runtime_usage_scope.Usage_scope_unavailable)
           ?request_context
           ?reported_context_window:turn.model_context_window
           ()
       in
       Ok
         { Runtime_agent.response
         ; checkpoint = None
         ; session_id = turn.thread_id
         ; session_resumed = Some turn.resumed
         ; turns = turn_count
         ; trace_ref = None
         ; run_validation = None
         ; runtime_observation = Some runtime_observation
         ; cooperative_boundary = None
         ; stop_reason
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
    let outcome =
      match turn_result with
      | Ok result -> Ok (finish_raw_success ~keeper_name raw_trace_run result)
      | Error original_error ->
        let original_detail = Agent_core.Error.to_string original_error in
        let final_error =
          match Eio.Cancel.protect (fun () -> settle_failed_claim original_detail) with
          | Ok () -> original_error
          | Error recovery_detail ->
            internal_error
              (Printf.sprintf
                 "Codex turn failed and recovery state persistence also failed: original=%s recovery=%s"
                 original_detail
                 recovery_detail)
        in
        Eio.Cancel.protect (fun () ->
          finish_raw_error ~keeper_name raw_trace_run final_error);
        Error final_error
    in
    (* After the store settled, so a refused delete cannot change the turn:
       the store no longer names these threads and no run resumes them. *)
    delete_forgotten_threads_after_turn ~keeper_name ~clock ~cwd:process_cwd ~account
      client_config
      (forgotten_threads ~keeper_name ~visited:!visited_sessions ~final:!session_state);
    outcome
;;


(* Same rule as the
   Claude Code runtime: the same-run shrink retry is the one re-entry an
   input rejection admits. [on_shrink_retry] fires only after the sequence
   verified the typed observation-free overflow and the strictly smaller
   next capacity, so consuming the just-written
   [Input_rejected] recovery with the applicable explicit resolution
   cannot bypass the fence. A failed resolution is not retried here; the next
   attempt's claim surfaces the refusal instead. A Gate continuation never
   gets here ([same_run_retry_authorized] in [run]), so the retry is always a
   fresh start. *)
let resolve_input_rejected_for_shrink_retry ~base_path ~keeper_name ~runtime_id
  ()
  =
  match Keeper_official_client_session_store.load_for_runtime ~base_path ~keeper_name ~client_kind:Codex ~runtime_id with
  | Error _ -> ()
  | Ok
      ( Some
          ( { Keeper_official_client_session_store.phase = Recovery_required
                            { failure = Input_rejected Bootstrap_floor_exceeded
                            ; recovery_id
                            ; _
                            }
            ; runtime_id = stored_runtime_id
            ; _
            } as expected ) )
    when String.equal stored_runtime_id runtime_id ->
    (match
       Keeper_official_client_session_store.resolve_recovery
         ~base_path
         ~keeper_name
         ~expected
         ~recovery_id
         ~resolution:Keeper_official_client_session_store.Restart_fresh
         ~resolved_by:"context-overflow-shrink-retry"
         ~resolved_at:(Time_compat.now ())
     with
     | Ok _ -> ()
     | Error _ -> ())
  | Ok None
  | Ok
      (Some
        { Keeper_official_client_session_store.phase =
            ( Ready | Start _ | Active _ | Turn_inflight _ | Settled _ )
        ; _
        })
  | Ok
      (Some
        { Keeper_official_client_session_store.phase =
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
(* Uncertainty cannot erase stronger evidence from an earlier attempt. The
   compare-and-set also preserves an effect observed concurrently. *)
let run ?continuation_channel ?(on_guidance_prepared = fun () -> Ok ()) ~input_source ~media_store ?argument_source ?on_memory_capacity_refusal ?official_task_reference ?composed_context ~accepts_image_input ?required_native_posture ?official_client_continuation ~runtime_id ~context_window ~configured_reasoning_effort ~keeper_name ?keeper_turn_id ~pre_tool_rejects ~base_path ~outbox_viewer ~read_retained_media ~goal ~goal_blocks
    ~system_prompt ~tools ?(loading_plan = Keeper_official_client_host.All_on_demand) ~initial_messages ~model_input_projection
    ~on_transmitted_model_input ~hooks
    ~context_injector ~context
    ?(terminal_effect_state = fun () -> Keeper_tools_agent_core.Terminal_effect_open)
    ?on_model_input_window_observation
    ?carried_front_seed
    ?librarian_front
    ?on_carried_front
    ~turn_start
    ~history_front
    ?on_official_client_tool_boundary
    ?on_tool_execution
    ?(on_official_client_result_handoff = fun ~invocation:_ ~content:_ -> ())
    ?on_native_tool_progress
    ?on_native_tool_completion
    ?on_native_action
    ?on_usage_report
    ~event_bus ~raw_trace ~on_event ~(account : Runtime_codex_app_server.authorized_account)
    ~(config : Runtime_execution.codex_app_server) () =
  let first_message = Keeper_turn_history.front_first_message history_front in
  let quota_scope =
    Runtime_quota_window.scope_of_codex_home
      (Some (Runtime_official_account.home (Runtime_account_access.account account)))
  in
  let successful_tool_completion = Atomic.make No_successful_tool_completion in
  let observe_successful_tool_completion () =
    Atomic.set successful_tool_completion Successful_tool_completion
  in
  let observed_next_shrink_capacity_bytes = ref None in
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
  let measure_message_bytes = measure_model_input_message_bytes in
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
  let outcome =
    Keeper_official_client_attempt.run ~event_bus ~keeper_name
      (fun ~result_scope
           { Keeper_official_client_attempt.on_session_settled; on_results_ready;
             on_failed_execution; effect_cell; response_clock; on_input_never_sent } ->
      (* Set once a complete turn/start is written. It spans the capacity
         retries of this attempt. *)
      let turn_start_written = ref false in
      let observe_effect_attempted () =
        Keeper_official_client_attempt.Effect_cell.attempted effect_cell
      in
      let observe_transport_uncertain () =
        Keeper_official_client_attempt.Effect_cell.unobserved effect_cell
      in
      Keeper_context_overflow.retry
        ~on_memory_capacity_refusal
        ~on_memory_retry:(fun () ->
          resolve_input_rejected_for_shrink_retry ~base_path ~keeper_name ~runtime_id ())
      ~starting_capacity:unbounded_model_input_capacity_bytes
      (* A continuation always resumes its original thread, and shrinking
         history does not change a Resume's input. The retry would be a fresh
         start, carrying the range of its capacity and the retained-result
         carrier in the form the capacity-refusal hook left it; a continuation
         forbids that fresh start. Its overflow ends the turn on the typed
         error instead ([recovery_failure_of_attempt]). *)
      ~same_run_retry_authorized:(fun () ->
        (match input_source with
         | Keeper_request_source.Sessionless _ -> false
         | Keeper_request_source.Keeper_history _ -> true)
        && Option.is_none official_client_continuation
        && Keeper_provider_attempt_effect.allows_same_turn_retry
             (Keeper_official_client_attempt.Effect_cell.read effect_cell))
      ~shrink_capacity:(fun ~capacity ~default_capacity:_ ->
        Option.value
          !observed_next_shrink_capacity_bytes
          ~default:capacity)
      (* This runtime shrinks to the size the provider itself named
         ([observed_next_shrink_capacity_bytes]), not to a fraction of a
         request-body cap. There is no
         local account that could rule the next size out, so the provider's
         own target stands. *)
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
            "Codex typed context overflow or input refusal; shrinking provider-bound history: attempt=%d previous_capacity_bytes=%d capacity_bytes=%d"
            shrink_attempt
            previous_capacity_bytes
            capacity_bytes)
      ~attempt:(fun ~capacity:capacity_bytes ->
        Keeper_official_client_attempt.Response_clock.restart response_clock;
        (* A read in an abandoned attempt cannot certify a tool-only answer
           from the next one. Effect evidence remains cumulative. *)
        Atomic.set successful_tool_completion No_successful_tool_completion;
        run_without_lifecycle ~response_clock ~continuation_channel ~on_guidance_prepared ~on_failed_execution ~input_source ~result_scope ~media_store ~official_task_reference ~composed_context ~accepts_image_input ~on_session_settled ~on_results_ready ~turn_start_written ~on_input_never_sent ~retained_results ~minimal_anchor_only_latched ~rollover_eviction_active ~official_client_continuation ~context_window
          ~configured_reasoning_effort
          ~required_native_posture
          ~runtime_id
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
          (* A Resume still projects: the per-turn context it sends in front
             of the goal is placed by this projection. It reports no window
             and no carried front, though -- the range it measures is not
             what a Resume sends, and both records are only for a range the
             lane sent. As on the Claude Code lane. *)
          ~project_history:(fun ~minimal_anchor_only ~thread_mode ~history_prefix ~tools ->
            let argument_projection = match thread_mode with
              | Runtime_codex_app_server.Start ->
                Option.bind argument_source (fun source ->
                  Host.argument_projection source ~tools ~history_prefix)
              | Runtime_codex_app_server.Resume _ -> None in
            let observed callback =
              match thread_mode with
              | Runtime_codex_app_server.Start -> callback
              | Runtime_codex_app_server.Resume _ -> None
            in
            carried_model_input_projection ~input_source
              ?argument_projection
              ~rollover_anchor:!rollover_anchor
              ~commit_evicted_prefix
              ~minimal_anchor_only
              ~thread_mode
              ~measure_message_bytes
              ~capacity_bytes
              ~observed_next_shrink_capacity_bytes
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
              model_input_projection)
          (* Reported inside the attempt rather than from the projection. The
             attempt knows [thread_mode], and that is what decides whether the
             projection is injected into the thread or dropped. A lane that
             reports nothing wrote every Codex turn's input attribution as
             zero (masc#32995); a lane that reports the projection on a resume
             attributes history the thread already holds. *)
          ~on_transmitted_model_input
          ~hooks
          ~context_injector
          ~context
          ~terminal_effect_state
        ~on_tool_execution ~on_official_client_tool_boundary ~on_official_client_result_handoff ~on_native_action ~on_native_tool_completion ~on_native_tool_progress
          ~on_usage_report
          ~event_bus
          ~raw_trace
          ~on_event
          ~observe_effect_attempted
          ~observe_successful_tool_completion
        ~observe_transport_uncertain
          ~account
          ~config)
      ())
  in
  { outcome; successful_tool_completion = Atomic.get successful_tool_completion }
;;

module For_testing = struct
  let observe_failed_dispatch = observe_failed_dispatch
  let observe_stream_native_action ~turn_count ~observe event =
    match
      codex_stream_callback
        ~keeper_name:"test"
        ~quota_scope:(Runtime_quota_window.scope_of_codex_home None)
        ~raw_trace_run:None
        ~turn_count
        ~on_native_action:(Some observe)
        ~on_usage_report:None
        ~position:Keeper_usage_resolution.Fresh
        None
    with
    | Some callback -> callback event
    | None -> invalid_arg "native observer did not install Codex stream callback"
  ;;
  let native_posture_note = native_posture_note
  let codex_error_to_core_error = codex_error_to_core_error
  let recovery_failure_of_client_error = recovery_failure_of_client_error
  let recovery_failure_of_attempt = recovery_failure_of_attempt
  let carried_projection ~input_source ~capacity_bytes ?carried_front_seed ?librarian_front
        ?on_carried_front ~turn_start ?on_model_input_window_observation
        ~keeper_name ~runtime_id messages =
    carried_model_input_projection ~input_source
      ~thread_mode:Runtime_codex_app_server.Start
      ~measure_message_bytes:measure_model_input_message_bytes
      ~capacity_bytes
      ~observed_next_shrink_capacity_bytes:(ref None)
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
end

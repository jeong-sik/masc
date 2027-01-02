open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_term
open Result.Syntax

(* GraphQL answers these with a value of its own where REST answers with a
   status. They become that status here, so both follow one retry policy. *)

let refused status body = Error (Msg.Http_error { status; body; api_error = None })

let artifact answer =
  Result.bind answer (function
    | Wire_artifacts.Artifact_loaded value -> Ok value
    | Wire_artifacts.Artifact_store_unavailable body -> refused 503 body)

let candle_ledger = function
  | Wire_candle.Candle_ledger_ready ledger -> Ok ledger
  | Wire_candle.Candle_ledger_unavailable { reason } ->
      refused 503 ("candle ledger unavailable: " ^ reason)

let preset_detail = function
  | Wire_presets.Preset_detail_found detail -> Ok detail
  | Wire_presets.Preset_detail_not_found { name } ->
      refused 404 (Printf.sprintf "preset %S not found" name)
  | Wire_presets.Preset_detail_unavailable { name; reason } ->
      refused 503 (Printf.sprintf "preset %S unavailable: %s" name reason)

let lane_run_detail = function
  | Wire_lane_runs.Lane_run_detail_found detail -> Ok detail
  | Wire_lane_runs.Lane_run_detail_changed { run_id } ->
      refused 503 (Printf.sprintf "lane run %S changed during payload read" run_id)
  | Wire_lane_runs.Lane_run_detail_not_found { run_id } ->
      refused 404 (Printf.sprintf "lane run %S not found" run_id)
  | Wire_lane_runs.Lane_run_detail_ambiguous { run_id; reason } ->
      refused 409 (Printf.sprintf "lane run %S ambiguous: %s" run_id reason)

let sandbox_logs = function
  | Wire_keeper_metrics.Sandbox_logs_ready logs -> Ok logs
  | Wire_keeper_metrics.Sandbox_logs_not_found message -> refused 404 message
  | Wire_keeper_metrics.Sandbox_logs_meta_read_failed message ->
      refused 503 message
  | Wire_keeper_metrics.Sandbox_logs_backend_failed message ->
      refused 502 message

let memory_activity = function
  | Wire_keeper_memory.Memory_activity_ready activity -> Ok activity
  | Wire_keeper_memory.Memory_activity_read_error read_error ->
      refused 500 ("journal read failed: " ^ read_error)

let memory_journal = function
  | Wire_keeper_memory_journal.Memory_journal_ready journal -> Ok journal
  | Wire_keeper_memory_journal.Memory_journal_read_error read_error ->
      refused 500 ("journal read failed: " ^ read_error)

let lane_addons_answer = function
  | Wire_lane_addons.Lane_addons_ready snap -> Ok snap
  | Wire_lane_addons.Lane_addons_unavailable detail -> refused 503 detail

let lane_addon_declaration_answer = function
  | Wire_lane_addons.Declaration_ready doc -> Ok doc
  | Wire_lane_addons.Declaration_error { code; message } ->
      let status =
        match code with
        | Wire_lane_addons.Decl_invalid_request
        | Wire_lane_addons.Decl_invalid_declaration ->
            400
        | Wire_lane_addons.Decl_not_found -> 404
        | Wire_lane_addons.Decl_revision_conflict -> 409
        | Wire_lane_addons.Decl_io_error -> 500
      in
      refused status message

let global_search_read = function
  | Wire_global_search.Search_ready res -> Ok res
  | Wire_global_search.Search_refused { kind = Error_forbidden; message } ->
      refused 403 message
  | Wire_global_search.Search_refused { kind = Error_invalid_query; message } ->
      refused 400 message
  | Wire_global_search.Search_refused { kind = Error_server_transient; message } ->
      refused 503 message

let reliability_scorecard_read = function
  | Wire_reliability_scorecard.Scorecard_ready sc -> Ok sc
  | Wire_reliability_scorecard.Scorecard_refused
      { kind = Error_forbidden; message } ->
      refused 403 message
  | Wire_reliability_scorecard.Scorecard_refused
      { kind = Error_invalid_request; message } ->
      refused 400 message
  | Wire_reliability_scorecard.Scorecard_refused
      { kind = Error_unavailable; message } ->
      refused 503 message

let causal_waterfall_read = function
  | Wire_causal_waterfall.Waterfall_ready wf -> Ok wf
  | Wire_causal_waterfall.Waterfall_refused
      { kind = Error_forbidden; message } ->
      refused 403 message
  | Wire_causal_waterfall.Waterfall_refused
      { kind = Error_invalid_request; message } ->
      refused 400 message
  | Wire_causal_waterfall.Waterfall_refused
      { kind = Error_unavailable; message } ->
      refused 503 message

let provider_input_manifest_answer = function
  | Wire_turn_records.Provider_input_manifest_ready manifest -> Ok manifest
  | Wire_turn_records.Provider_input_manifest_not_found detail ->
      refused 404 detail
  | Wire_turn_records.Provider_input_manifest_unavailable detail ->
      refused 503 detail

let provider_input_part_answer ~part = function
  | Wire_turn_records.Provider_input_part_ready content ->
      if Wire_turn_records.equal_provider_input_part part content.part then
        Ok content
      else Error (Msg.Decode_error "provider input part differs from selection")
  | Wire_turn_records.Provider_input_part_invalid_index detail ->
      refused 400 detail
  | Wire_turn_records.Provider_input_part_not_found detail ->
      refused 404 detail
  | Wire_turn_records.Provider_input_part_unavailable detail ->
      refused 503 detail

let cache_outcome_answer = function
  | Wire_turn_records.Cache_outcome_ready reading -> Ok reading
  | Wire_turn_records.Cache_outcome_error { code; message } ->
      let status =
        match code with
        | Wire_turn_records.Cache_outcome_unknown_keeper -> 404
        | Wire_turn_records.Cache_outcome_meta_unavailable
        | Wire_turn_records.Cache_outcome_ledger_unreadable ->
            503
      in
      refused status message

let turn_transcript_answer = function
  | Wire_turn_records.Turn_transcript_ready transcript -> Ok transcript
  | Wire_turn_records.Turn_transcript_unavailable detail -> refused 503 detail
(* An answer about something else than what was asked cannot be read. *)
let about asked ~otherwise decode json =
  let* value = decode json in
  if asked value then Ok value else Error otherwise

(* The reducer holds a reservation until this read is answered, also when the
   read raises. *)
let failure_as_error read =
  match read () with
  | result -> result
  | exception ((Eio.Cancel.Cancelled _ | Io_domain.Closed) as ex) -> raise ex
  | exception ex -> Error (Msg.Transport (Health.Other_io (Printexc.to_string ex)))

let max_scene_pixels = 320 * 320

let picture t ~path ~decode =
  let* bytes =
    Http_client.get_attachment_bytes ~io:t.Executor_state.io ~clock:t.Executor_state.clock
      (Executor_state.current_endpoint t) ~path
    |> Result.map_error Executor_http.msg_error_of_http
  in
  Eio_unix.run_in_systhread (fun () -> decode bytes)
  |> Result.map_error (fun reason -> Msg.Decode_error reason)

(* A server that refuses the credential is asked again without one. When its
   answer names the ways to sign in, this machine's own login replaces the
   credential that was refused or missing. *)
let health t ~timeout_sec ~path ~epoch =
  Executor_credential.refresh_discovered_credential t;
  let endpoint = Executor_state.current_endpoint t in
  let credential_refused = ref false in
  let result =
    Executor_credential.fetch_health_with_anon_fallback endpoint ~fetch:(fun endpoint ->
        let answer =
          Executor_http.fetch_startup_probe ~timeout_sec t endpoint ~path
            ~decode:Wire_common.decode_server_health
        in
        (match answer with
        | Error err
          when Http_client.has_credential endpoint
               && Executor_credential.http_credential_rejected err ->
            credential_refused := true
        | Ok _ | Error _ -> ());
        answer)
  in
  (match result with
  | Ok { auth_methods; _ } ->
      (* The whoami that follows a health answer asks whether a session found
         in the file works, and signs in when not. *)
      if
        Account_connection.note_auth_methods t.Executor_state.account ~epoch
          ~stream_epoch:(Atomic.get t.Executor_state.stream_epoch)
          auth_methods
        && (!credential_refused || not (Http_client.has_credential endpoint))
        && not
             (Executor_credential.use_session_signed_in_elsewhere t
                ~refused:endpoint.credential)
      then ignore (Executor_credential.refresh_local_session_via_login t : (unit, string) result)
  | Error _ -> ());
  result

(* A session that ended is replaced by the one another terminal, or masc login,
   saved since. The key makes one more only when that one is refused too. *)
let whoami t ~timeout_sec ~path =
  let read endpoint =
    Executor_http.fetch_startup_probe ~timeout_sec t endpoint ~path
      ~decode:Wire_common.decode_auth_whoami
  in
  let refused : (Wire_common.auth_whoami, Msg.startup_probe_error) result -> bool = function
    | Error { error = Msg.Http_error { status = 401; _ }; _ } -> true
    | Ok _
    | Error
        {
          error =
            ( Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
            | Msg.Decode_error _ );
          _;
        } ->
        false
  in
  let endpoint = Executor_state.current_endpoint t in
  let first = read endpoint in
  let answer =
    if
      refused first
      && Executor_credential.use_session_signed_in_elsewhere t ~refused:endpoint.credential
    then read (Executor_state.current_endpoint t)
    else first
  in
  if
    refused answer && Result.is_ok (Executor_credential.refresh_local_session_via_login t)
  then read (Executor_state.current_endpoint t)
  else answer

(* A move to the end assigns a new sequence between pages. Each operation is
   given once, at its last observed position. *)
let once_each newest_first =
  List.fold_left
    (fun (seen, ordered) (row : Wire_chat_operations.chat_operation) ->
      let id = Keeper_chat_operation.Operation_id.to_string row.id in
      if Fleet_state.String_set.mem id seen then (seen, ordered)
      else (Fleet_state.String_set.add id seen, row :: ordered))
    (Fleet_state.String_set.empty, [])
    newest_first
  |> snd

(* Reads the queue page by page and shows what it has after each one. The
   batch that runs comes with the first page. *)
let chat_queue t ~timeout_sec ~keeper ~partial =
  let endpoint = Executor_state.current_endpoint t in
  let read_page after running_batch =
    let decode json =
      let* page = Wire_chat_operations.decode_chat_queue ~after json in
      let+ running_batch =
        if Option.is_none after then Wire_chat_operations.decode_running_chat_batch json
        else Ok running_batch
      in
      (page, running_batch)
    in
    let* raw =
      Http_client.get_raw ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~timeout_sec
        endpoint
        ~path:(Wire_chat_operations.chat_queue_path ~keeper ~after)
      |> Result.map_error Executor_http.msg_error_of_http
    in
    Executor_http.decode_raw_json t ~decode raw
  in
  let rec read after newest_first running_batch =
    let ended running_batch result = (once_each newest_first, running_batch, result) in
    if Atomic.get t.Executor_state.closed then
      ended running_batch (Error (Msg.Transport (Health.Other_io "executor closed")))
    else
      match read_page after running_batch with
      | Error err -> ended running_batch (Error err)
      | Ok ([], running_batch) -> ended running_batch (Ok ())
      | Ok (page, running_batch) ->
          let newest_first = List.rev_append page newest_first in
          partial (once_each newest_first) running_batch;
          (* The decoder checked that every sequence advances the requested
             cursor. Yield to other work and observe cancellation between pages. *)
          Eio.Fiber.yield ();
          read (Some (List.hd newest_first).sequence) newest_first running_batch
  in
  read None [] None

(* Keep the GET and every private operator read on the same account. Only
   the completed record reaches the study window under the GET's epoch. *)
let study t ~epoch ~path ~timeout_sec query =
  let endpoint = Executor_state.current_endpoint t in
  let connected () =
    if Atomic.get t.Executor_state.closed then Error (Msg.Transport (Health.Other_io "executor closed"))
    else if Epoch.equal epoch (Atomic.get t.Executor_state.stream_epoch)
            && endpoint = Executor_state.current_endpoint t then Ok ()
    else Error (Msg.Transport (Health.Protocol_error "study connection changed"))
  in
  let pages (target : Wire_study.target) ~summary ~waits first =
    let instance_id = target.study.instance_id in
    let buffer = Buffer.create 0 in
    let rec read cursor =
      let* () = connected () in
      let mode = Wire_lane_addons.Operator_invoke (Wire_study_pages.arguments cursor) in
      let req = Cmd.Post_lane_addon_operator { instance_id; expected_incarnation = instance_id; mode } in
      let body = Yojson.Safe.to_string (Cmd.post_request_body req) in
      let* raw =
        Executor_http.post_raw_for ~wait:(Cmd.wait_for_post req) t ~body endpoint
          ~path:(Cmd.post_request_path req)
        |> Result.map_error Executor_http.msg_error_of_http in
      let* () = connected () in
      let decode json =
        let* chunk = Wire_study_pages.decode cursor json in
        Buffer.add_string buffer chunk.data;
        Ok chunk.next in
      let* next = Executor_http.decode_raw_json t ~decode raw in
      match next with
      | Some next -> Eio.Fiber.yield (); read next
      | None ->
          Executor_http.run_cpu_if_large t ~name:"tui_study_decode" ~bytes:(Buffer.length buffer)
            (fun () -> Wire_study.decode_pages target ~summary ~waits (Buffer.contents buffer))
          |> Result.map_error (fun reason -> Msg.Decode_error reason)
    in
    read first
  in
  let* () = connected () in
  let result =
    let* initial = Executor_http.fetch_and_decode_get_with_endpoint ~timeout_sec t endpoint
        ~path ~decode:(Wire_study.decode query) in
    match initial with
    | Complete reply -> Ok reply
    | Pages { target; summary; cursor; waits } -> pages target ~summary ~waits cursor
  in
  let* () = connected () in
  result

(* One arm per request, in the order of {!Cmd.get_request}. *)
let answer t ~epoch ~path ~requested_at ~show (req : Cmd.get_request) : Msg.t =
  let timeout_sec = Cmd.timeout_sec_for_get req in
  let observed_at = Clock.Mono.now () in
  let read decode = Executor_http.fetch_and_decode_get ~timeout_sec t ~path ~decode in
  let reply reply : Msg.t = Http_reply { epoch; reply } in
  match req with
  | Get_health -> Server_health_result { epoch; result = health t ~timeout_sec ~path ~epoch }
  | Get_auth_whoami -> reply (Reply_auth_whoami (whoami t ~timeout_sec ~path))
  | Get_auth_provider_accounts generation ->
      reply
        (Reply_auth_provider_accounts
           (generation, read Wire_account.decode_provider_accounts_snapshot))
  | Get_auth_integrations generation ->
      reply
        (Reply_auth_integrations
           (generation, read Wire_account.decode_person_integrations_snapshot))
  | Get_auth_keepers ->
      reply (Reply_auth_keepers (read Wire_personal_keepers.decode_keepers_list))
  | Get_auth_keeper_conversation { keeper_id; conversation_id } ->
      let result =
        read
          (Wire_personal_keepers.decode_conversation ~expected_keeper_id:keeper_id
             ?requested_conversation_id:conversation_id)
      in
      reply (Reply_auth_keeper_conversation { keeper_id; conversation_id; result })
  | Get_dashboard_shell ->
      reply
        (Reply_dashboard_shell
           (read (Wire_dashboard_shell.decode_dashboard_shell ~observed_at)))
  | Get_keepers_roster ->
      let result = read (Wire_keepers_roster.decode_keepers_roster_snapshot ~observed_at) in
      reply (Reply_keepers_roster { started_at = requested_at; result })
  | Get_keeper_row { keeper; observer_instance_id } ->
      let result =
        read
          (Wire_keepers_roster.decode_named_roster_row ~keeper ~observer_instance_id ~observed_at)
      in
      let started_at = requested_at in
      reply (Reply_keeper_row { keeper; observer_instance_id; started_at; result })
  | Get_keeper_turns ->
      let decode json =
        let+ rows = Wire_keeper_turns.decode_keeper_turns json in
        (rows, Wire_keeper_turns.keeper_turns_observer_instance_id json)
      in
      let result = failure_as_error (fun () -> read decode) in
      reply (Reply_keeper_turns { started_at = requested_at; result })
  | Get_keeper_turn_records { keeper; _ } ->
      let result = read Wire_turn_context_fill.decode_keeper_turn_records in
      reply (Reply_keeper_turn_records { keeper; result })
  | Get_chat_history { keeper; _ } ->
      let result = read Wire_chat_history.decode_chat_history_page in
      reply (Reply_chat_history { keeper; result })
  | Get_chat_queue { keeper } ->
      let queue operations running_batch result =
        reply (Reply_chat_queue { keeper; requested_at; operations; running_batch; result })
      in
      let operations, running_batch, result =
        chat_queue t ~timeout_sec ~keeper ~partial:(fun operations running_batch ->
            show (queue operations running_batch None))
      in
      queue operations running_batch (Some result)
  | Get_chat_status { keeper; operation_id } ->
      (* Preserve each exact observation until the reducer has consumed it.
         A delayed queued read cannot replace a running or terminal one. *)
      let asked (row : Wire_chat_operations.chat_operation) =
        String.equal (Keeper_chat_operation.Operation_id.to_string row.id) operation_id
      in
      Wire_chat_operations.decode_chat_operation
      |> about asked ~otherwise:"chat operation returned a different id"
      |> read
      |> Msg.chat_status_reply ~keeper ~operation_id ~requested_at
      |> reply
  | Get_chat_operation_events { keeper; operation_id; from } ->
      let result = read (Wire_chat_journal.decode_page ~operation_id) in
      reply (Reply_chat_operation_events { keeper; operation_id; from; result })
  | Get_planning ->
      let planning =
        Planning_reads.fetch_planning_with_tasks
          ~fetch_goals:(fun () ->
            Planning_reads.fetch_planning_graphql ~timeout_sec t ~epoch ~path)
          ~fetch_tasks:(fun () -> Planning_reads.fetch_planning_tasks ~timeout_sec t ~epoch)
      in
      reply (Reply_planning planning)
  | Get_verifications { view; generation; offset; _ } ->
      let result = read (Wire_verification.decode_verification_snapshot ~view ~offset) in
      reply (Reply_verifications { view; generation; result })
  | Get_schedules _ -> reply (Reply_schedules (read Wire_schedules.decode_schedules_snapshot))
  | Get_schedule_page query ->
      reply (Reply_schedule_page (query, read Wire_schedules.decode_schedule_page))
  | Get_schedule_history query ->
      reply
        (Reply_schedule_history
           (query, read (Wire_schedules.decode_schedule_history query)))
  | Get_asks generation ->
      reply (Reply_asks (generation, read Wire_approvals.decode_asks_snapshot))
  | Get_tool_approvals generation ->
      reply (Reply_tool_approvals (generation, read Wire_approvals.decode_tool_approvals))
  | Get_gate_pending -> reply (Reply_gate_snapshot (read Wire_gate.decode_gate_snapshot))
  | Get_shop_receipts { target; generation; before_seq } ->
      let result = read (Wire_wardrobe.decode_receipts ?before_seq target) in
      reply (Reply_shop_receipts { target; generation; before_seq; result })
  | Get_memory_scene request ->
      reply (Reply_memory_scene (request, read Wire_wardrobe.decode_scene))
  | Get_memory_scene_image (request, revision) ->
      let decode = Png_decode.decode_rgba ~max_pixels:max_scene_pixels in
      reply (Reply_memory_scene_image (request, revision, picture t ~path ~decode))
  | Get_machine_screen subscription ->
      let decode = Wire_machine_stream.decode_screen in
      reply (Reply_machine_screen (subscription, picture t ~path ~decode))
  | Get_keeper_items { target; generation } ->
      let result = read (Wire_wardrobe.decode target) in
      reply (Reply_keeper_items { target; generation; result })
  | Get_candle_ledger _ ->
      let ledger = Result.bind (read Wire_candle.decode_candle_ledger_read) candle_ledger in
      reply (Reply_candle_ledger ledger)
  | Get_board_feed { filter } ->
      let result = read (Wire_board.decode_board_feed ~observed_at) in
      reply (Reply_board_feed { filter; result })
  | Get_board_hearths -> reply (Reply_board_hearths (read Wire_board.decode_board_hearths))
  | Get_board_thread { post_id } ->
      let result = read (Wire_board.decode_board_thread ~observed_at) in
      reply (Reply_board_thread { post_id; result })
  | Get_wiki_index -> reply (Reply_wiki_index (read Wire_wiki.decode_wiki_index))
  | Get_wiki_page { page } ->
      reply (Reply_wiki_page { page; result = read Wire_wiki.decode_wiki_page })
  | Get_wiki_log _ -> reply (Reply_wiki_log (read Wire_wiki.decode_wiki_log))
  | Get_wiki_search _ -> reply (Reply_wiki_search (read Wire_wiki.decode_wiki_search))
  | Get_wiki_lint -> reply (Reply_wiki_lint (read Wire_wiki.decode_wiki_lint))
  | Get_artifacts { generation } ->
      let result = artifact (read Wire_artifacts.decode_artifacts_list_read) in
      reply (Reply_artifacts { generation; result })
  | Get_artifact_detail { id; _ } ->
      let result = artifact (read Wire_artifacts.decode_published_artifact_detail_read) in
      reply (Reply_artifact_detail { id; requested_at; result })
  | Get_artifact_checks ->
      reply (Reply_artifact_checks (read Wire_artifacts.decode_artifact_checks))
  | Get_world_memory -> reply (Reply_world_memory (read Wire_world_memory.decode_world_memory))
  | Get_memory_diff { keeper; window } ->
      let decode =
        match keeper with
        | Some _ -> Wire_memory_diff.decode_keeper_memory_diff
        | None -> Wire_memory_diff.decode_world_memory_diff
      in
      reply (Reply_memory_diff { keeper; window; result = read decode })
  | Get_keeper_memory_os_internals { keeper } ->
      let result = read Wire_keeper_memory_journal.decode_memory_os_internals in
      reply (Reply_keeper_memory_os_internals { keeper; result })
  | Get_keeper_memory_facts { keeper } ->
      let result = read Wire_keeper_memory.decode_keeper_memory_facts in
      reply (Reply_keeper_memory_facts { keeper; result })
  | Get_keeper_memory_activity { keeper; limit } ->
      let result =
        Result.bind
          (read (Wire_keeper_memory.decode_keeper_memory_activity ~limit))
          memory_activity
      in
      reply (Reply_keeper_memory_activity { keeper; result })
  | Get_keeper_memory_health { keeper = None } ->
      reply
        (Reply_keeper_memory_health
           (read Wire_keeper_memory_health.decode_keeper_memory_health_fleet))
  | Get_keeper_memory_health { keeper = Some keeper } ->
      let result = read Wire_keeper_memory_health.decode_keeper_memory_health_single in
      reply (Reply_memory_health_keeper { keeper; result })
  | Get_keeper_context_turn_records { keeper; turn_ref; _ } ->
      let asked (page : Wire_turn_records.turn_records_page) =
        String.equal page.keeper keeper
        && (match turn_ref, page.entries with
            | None, _ -> true
            | Some requested, [item] ->
                String.equal (Ids.Turn_ref.to_string item.record.turn_ref) requested
            | Some _, ([] | _ :: _ :: _) -> false)
      in
      let result = Wire_turn_records.decode_turn_records
        |> about asked ~otherwise:"turn records differ from request" |> read in
      reply (Reply_keeper_context_turn_records { keeper; result })
  | Get_keeper_provider_input { keeper; turn_ref } ->
      let result =
        Result.bind
          (read
             (Wire_turn_records.decode_provider_input_manifest_read ~keeper
                ~turn_ref))
          provider_input_manifest_answer
      in
      reply (Reply_keeper_provider_input { keeper; turn_ref; result })
  | Get_keeper_provider_input_part { keeper; turn_ref; part } ->
      let result =
        Result.bind
          (read
             (Wire_turn_records.decode_provider_input_part_read ~keeper
                ~turn_ref))
          (provider_input_part_answer ~part)
      in
      reply (Reply_keeper_provider_input_part { keeper; turn_ref; part; result })
  | Get_keeper_cache_outcome { keeper; turn_ref } ->
      let result =
        Result.bind
          (read (Wire_turn_records.decode_cache_outcome_read ~keeper ~turn_ref))
          cache_outcome_answer
      in
      reply (Reply_keeper_cache_outcome { keeper; turn_ref; result })
  | Get_keeper_next_request { keeper } ->
      let asked (forecast : Wire_turn_forecast.next_request_forecast) =
        String.equal forecast.keeper keeper in
      let result = Wire_turn_forecast.decode_next_request_forecast
        |> about asked ~otherwise:"next request belongs to another Keeper" |> read in
      reply (Reply_keeper_next_request { keeper; result })
  | Get_keeper_prompt_captures { keeper; generation; _ } ->
      let asked (index : Wire_prompt_capture.prompt_capture_index) =
        String.equal index.pci_keeper keeper
      in
      let result =
        Wire_prompt_capture.decode_prompt_capture_index
        |> about asked ~otherwise:"prompt capture index owner differs from request"
        |> read
      in
      reply (Reply_keeper_prompt_captures { keeper; generation; result })
  | Get_keeper_prompt_capture { keeper; turn_ref; generation } ->
      let asked (capture : Wire_prompt_capture.prompt_capture) =
        String.equal capture.pc_keeper keeper && String.equal capture.pc_turn_ref turn_ref in
      let result = Wire_prompt_capture.decode_prompt_capture
        |> about asked ~otherwise:"prompt capture differs from request" |> read in
      reply (Reply_keeper_prompt_capture { keeper; turn_ref; generation; result })
  | Get_keeper_prompt_diff { keeper; from_ref; to_ref; generation } ->
      let asked (diff : Wire_prompt_capture.prompt_diff) =
        String.equal diff.pd_keeper keeper && String.equal diff.pd_from_turn_ref from_ref
        && String.equal diff.pd_to_turn_ref to_ref in
      let result = Wire_prompt_capture.decode_prompt_diff
        |> about asked ~otherwise:"prompt comparison differs from request" |> read in
      reply (Reply_keeper_prompt_diff { keeper; from_ref; to_ref; generation; result })
  | Get_keeper_turn_transcript { keeper; turn_ref } ->
      let result =
        Result.bind
          (read
             (Wire_turn_records.decode_turn_transcript_read ~keeper ~turn_ref))
          turn_transcript_answer
      in
      reply (Reply_keeper_turn_transcript { keeper; turn_ref; result })
  | Get_keeper_tool_stats { keeper; _ } ->
      let result = read Wire_keeper_tool_calls.decode_keeper_tool_stats in
      reply (Reply_keeper_tool_stats { keeper; result })
  | Get_keeper_tool_calls { keeper; turn_ref; execution_ids; _ } ->
      let decode =
        match Wire_keeper_tool_calls.tool_call_lookup_ids execution_ids with
        | Some _ -> Wire_keeper_tool_calls.decode_keeper_tool_call_lookup ~keeper
        | None -> Wire_keeper_tool_calls.decode_keeper_tool_calls
      in
      reply (Reply_keeper_tool_calls { keeper; turn_ref; result = read decode })
  | Get_keeper_tool_result { keeper; execution_id; _ } ->
      let result = read Wire_keeper_tool_calls.decode_tool_result in
      reply (Reply_keeper_tool_result { keeper; execution_id; result })
  | Get_keeper_costs _ ->
      reply
        (Reply_keeper_costs
           (read (Wire_keeper_costs.decode_keeper_costs_window ~observed_at)))
  | Get_efficiency ->
      reply
        (Reply_efficiency
           (read (Wire_keeper_efficiency.decode_efficiency_month ~observed_at)))
  | Get_models_metrics _ ->
      reply
        (Reply_models_metrics
           (read (Wire_model_metrics.decode_models_metrics_query ~observed_at)))
  | Get_runtime_metrics ->
      reply
        (Reply_runtime_metrics
           (read (Wire_runtime_metrics.decode_runtime_metrics ~observed_at)))
  | Get_runtime_resolved ->
      reply (Reply_runtime_resolved (read Wire_runtime_resolved.decode_runtime_resolved))
  | Get_reliability_scorecard ->
      let result =
        Result.bind
          (read Wire_reliability_scorecard.decode_reliability_scorecard_read)
          reliability_scorecard_read
      in
      reply (Reply_reliability_scorecard result)
  | Get_model_key_settings { attempt; before } ->
      reply (Reply_model_key_settings { attempt; before; result = read Wire_models_read.decode })
  | Get_model_settings generation ->
      reply (Reply_model_settings (generation, read Wire_models_read.decode))
  | Get_model_connections ->
      reply (Reply_model_connections (read Wire_model_connections.decode))
  | Get_model_login { attempt; started } ->
      let result = read (Wire_model_login.decode_state ~started) in
      reply (Reply_model_login_state { attempt; login = started.login_id; result })
  | Get_runtime_accounts ->
      let now_unix = Eio.Time.now t.Executor_state.clock in
      reply
        (Reply_runtime_accounts
           (read (Wire_account_usage.decode_provider_usage_windows_at ~now_unix)))
  | Get_setup_inventory ->
      reply (Reply_setup_inventory (read Wire_setup_inventory.decode_setup_inventory))
  | Get_setup_login_status { login_id } ->
      let result = read (Wire_setup_login.decode_setup_login_receipt ~scope:Personal) in
      reply (Reply_setup_login_receipt { origin = Login_status { login_id }; result })
  | Get_exact_lane_runs _ ->
      reply (Reply_exact_lane_runs (read Wire_lane_runs.decode_exact_lane_runs))
  | Get_patchbay_runs ->
      reply (Reply_patchbay_runs (read Wire_patchbay_runs.decode_patchbay_runs))
  | Get_tool_series query ->
      let result = read (Tool_usage.decode query) in
      reply (Reply_tool_series { query; started_at = requested_at; result })
  | Get_tools_catalog { keeper } ->
      let result = read (Wire_tool_catalog.decode_tools_dashboard ~observed_at) in
      reply (Reply_tools_dashboard { keeper; started_at = requested_at; result })
  | Get_skills -> reply (Reply_skills (read Wire_skills.decode_skills_snapshot))
  | Get_connectors generation ->
      let result = read Wire_connectors.decode_connectors in
      reply (Reply_connectors { generation; result })
  | Get_browser_lane -> reply (Reply_browser_lane (read Wire_browser_lane.decode_browser_lane))
  | Get_lane_addons ->
      let result =
        Result.bind (read Wire_lane_addons.decode_lane_addons_read)
          lane_addons_answer
      in
      reply (Reply_lane_addons result)
  | Get_addon_history ->
      let result =
        Result.bind (read Wire_lane_addons.decode_lane_addons_read)
          lane_addons_answer
      in
      reply (Reply_addon_history result)
  | Get_addon_impact target ->
      let result = read (Wire_addon_impact.decode_installation target) in
      reply (Reply_addon_impact { target; started_at = requested_at; result })
  | Get_addon_logs target ->
      let result = read (Wire_addon_impact.decode_logs target) in
      reply (Reply_addon_logs { target; started_at = requested_at; result })
  | Get_study request ->
      let result = failure_as_error (fun () -> study t ~epoch ~path ~timeout_sec request.query) in
      reply (Reply_study { generation = request.generation; result })
  | Get_mcp_clients -> reply (Reply_mcp_clients (read Wire_mcp_clients.decode_mcp_clients))
  | Get_sandboxes ->
      reply (Reply_sandboxes (read (Wire_infra.decode_sandboxes_fleet_read ~observed_at)))
  | Get_keeper_sandbox { keeper } ->
      let result = read (Wire_infra.decode_keeper_sandbox_read ~observed_at) in
      reply (Reply_keeper_sandbox { keeper; result })
  | Get_repositories -> reply (Reply_repositories (read Wire_infra.decode_repositories))
  | Get_repository_detail { repo_id } ->
      let result = read (Wire_infra.decode_repository_observation ~repo_id) in
      reply (Reply_repository_detail { repo_id; result })
  | Get_repository_activity { repo_id } ->
      let result = read (Wire_infra.decode_repository_activity ~repo_id) in
      reply (Reply_repository_activity { repo_id; result })
  | Get_system_logs { level; limit = _ } ->
      let result = read Wire_infra.decode_system_log_snapshot in
      reply (Reply_system_logs { level; result })
  | Get_tui_preferences generation ->
      let result = read Wire_config.decode_tui_preferences in
      reply (Reply_tui_preferences { generation; result })
  | Get_config_schema target ->
      (* The schema body and its per-field group metadata travel in one reply,
         so a later response for the same target replaces both wholesale. *)
      let schema = read Wire_config.decode_config_schema_with_meta in
      let meta = Result.fold schema ~ok:snd ~error:(fun _ -> []) in
      reply (Reply_config_schema { target; meta; result = Result.map fst schema })
  | Get_harness_correction { notes_hash; submission_id } ->
      reply (Reply_harness_correction { notes_hash; submission_id;
        result = read (Wire_verification.decode_latest_harness_judgment ~notes_hash) })
  | Get_harness_health ->
      show (reply (Reply_harness_health_started observed_at));
      reply (Reply_harness_health (read Wire_verification.decode_harness_health))
  | Get_verification_evidence { verification_id; _ } ->
      let result = read Wire_verification.decode_verification_evidence in
      reply (Reply_verification_evidence { verification_id; result })
  | Get_verification_summary ->
      reply (Reply_verification_summary (read Wire_verification.decode_verification_summary))
  | Get_verification_rocq { generation } ->
      let result = read Wire_verification.decode_verification_rocq in
      reply (Reply_verification_rocq { generation; result })
  | Get_activity_events ->
      reply (Reply_activity_events (read Wire_infra.decode_activity_events_page))
  | Get_keeper_runtime_trace { keeper; _ } ->
      let result = read Wire_infra.decode_runtime_trace in
      reply (Reply_keeper_runtime_trace { keeper; result })
  | Get_keeper_metrics { keeper } ->
      let result = read Wire_keeper_metrics.decode_keeper_metrics in
      reply (Reply_keeper_metrics { keeper; result })
  | Get_keeper_sandbox_logs { keeper; tail } ->
      let result =
        Result.bind
          (read
             (Wire_keeper_metrics.decode_keeper_sandbox_logs_read ~keeper ?tail))
          sandbox_logs
      in
      reply (Reply_keeper_sandbox_logs { keeper; result })
  | Get_workspace_children { scope; dir } ->
      let result = read Wire_infra.decode_workspace_children in
      reply (Reply_workspace_children { scope; dir; result })
  | Get_workspace_files { scope } ->
      reply (Reply_workspace_files { scope; result = read Wire_infra.decode_workspace_files })
  | Get_workspace_search { scope; query; generation } ->
      let result = read Wire_infra.decode_workspace_search in
      reply (Reply_workspace_search { scope; query; generation; result })
  | Get_global_search { scope; query; generation; _ } ->
      let result =
        Result.bind (read Wire_global_search.decode_global_search_read) global_search_read
      in
      reply (Reply_global_search { scope; query; generation; result })
  | Get_workspace_file { scope; path = fpath } ->
      let result = read (Wire_infra.decode_workspace_file ~path:fpath) in
      reply (Reply_workspace_file { scope; path = fpath; result })
  | Get_git_branches { scope } ->
      reply (Reply_git_branches { scope; result = read Wire_infra.decode_git_branches })
  | Get_git_worktrees { scope } ->
      reply (Reply_git_worktrees { scope; result = read Wire_infra.decode_git_worktrees })
  | Get_git_status { scope } ->
      reply (Reply_git_status { scope; result = read Wire_infra.decode_git_status })
  | Get_git_blame { scope; path = fpath } ->
      reply (Reply_git_blame { scope; path = fpath; result = read Wire_infra.decode_git_blame })
  | Get_lsp_question attempt ->
      let decoder =
        match attempt.request with
        | Wire_infra.Lsp_at _ | Wire_infra.Lsp_outline _ ->
            Wire_infra.decode_lsp_answer
        | Wire_infra.Lsp_symbol_lookup _ ->
            Wire_infra.decode_symbol_lookup_answer
      in
      reply (Reply_lsp_question { attempt; result = read decoder })
  | Get_git_log { scope; path = fpath } ->
      reply (Reply_git_log { scope; path = fpath; result = read Wire_infra.decode_git_log })
  | Get_git_diff { scope; path = fpath } ->
      reply (Reply_git_diff { scope; path = fpath; result = read Wire_infra.decode_git_diff })
  | Get_workspace_memory_ledger ->
      reply
        (Reply_workspace_memory_ledger
           (read Wire_workspace_memory.decode_workspace_memory_ledger))
  | Get_workspace_memory_context ->
      reply
        (Reply_workspace_memory_context
           (read Wire_workspace_memory.decode_workspace_memory_context))
  | Get_keeper_memory_journal { keeper; limit } ->
      let result =
        Result.bind
          (read
             (Wire_keeper_memory_journal.decode_keeper_memory_journal ?limit
                ~expect_activity:true))
          memory_journal
      in
      reply (Reply_keeper_memory_journal { keeper; result })
  | Get_oauth_providers ->
      reply (Reply_oauth_providers (read Wire_keeper_oauth.decode_oauth_providers))
  | Get_oauth_attached_tools { keeper } ->
      let result = read
        (about (fun (snap : Wire_keeper_oauth.oauth_attached_tools_snapshot) ->
            String.equal snap.keeper keeper) ~otherwise:"OAuth tools belong to a different Keeper"
           Wire_keeper_oauth.decode_oauth_attached_tools) in
      reply (Reply_oauth_attached_tools { keeper; result })
  | Get_oauth_attempt_status { keeper; provider; attempt_id } ->
      let result = read Wire_keeper_oauth.decode_oauth_attempt_status in
      reply (Reply_oauth_attempt_status { keeper; provider; attempt_id; result })
  | Get_keeper_personal_memory { keeper; generation } ->
      let answer = Personal_memory_requests.personal_memory_read ~timeout_sec t ~keeper in
      reply (Reply_personal_memory { keeper; generation; answer })
  | Get_github_identity { keeper } ->
      let result = read Wire_keeper_oauth.decode_github_identity in
      reply (Reply_github_identity { keeper; result })
  | Get_addon_package_catalog ->
      reply
        (Reply_addon_package_catalog
           (read Wire_lane_addon_packages.decode_addon_package_catalog))
  | Get_addon_package_preview { manifest_path } ->
      let result = read Wire_lane_addon_packages.decode_addon_package_preview in
      reply (Reply_addon_package_preview { manifest_path; result })
  | Get_connector_names { connector; scope } ->
      let asked (page : Wire_connectors.connector_names_page) =
        String.equal page.connector_id connector
      in
      let result =
        Wire_connectors.decode_connector_names_page ~scope
        |> about asked ~otherwise:"connector name response does not match the requested connector"
        |> read
      in
      reply (Reply_connector_names { connector; scope; result })
  | Get_keeper_turn_flow { keeper; trace_id; turn_id; turn_ref; generation; _ } ->
      let result = read (Wire_turn_records.decode_turn_flow ~keeper ~trace_id ~turn_id) in
      reply (Reply_keeper_turn_flow { generation; keeper; turn_ref; result })
  | Get_causal_waterfall { keeper; turn_ref; generation; _ } ->
      let result =
        Result.bind
          (read Wire_causal_waterfall.decode_causal_waterfall_read)
          causal_waterfall_read
      in
      reply (Reply_causal_waterfall { keeper; turn_ref; generation; result })
  | Get_keeper_checkpoints { keeper } ->
      let result = read Wire_keeper_checkpoints.decode_keeper_checkpoints in
      reply (Reply_keeper_checkpoints { keeper; result })
  | Get_keeper_operator_note { keeper; modal_prefill_id } ->
      let result = read (Wire_keeper_control.decode_keeper_operator_note ~keeper) in
      reply (Reply_keeper_operator_note_loaded { keeper; modal_prefill_id; requested_at; result })
  | Get_tool_approval_modes ->
      reply (Reply_tool_approval_modes (read Wire_gate.decode_tool_approval_modes))
  | Get_late_approval_attempts ->
      reply (Reply_late_approval_attempts (read Wire_gate.decode_late_approval_attempts))
  | Get_tool_quality _ ->
      reply (Reply_tool_quality (read Wire_tool_quality.decode_tool_quality))
  | Get_gate_tool_events _ ->
      reply (Reply_gate_tool_events (read Wire_gate.decode_gate_tool_events))
  | Get_keeper_waiting_inventory { keeper } ->
      let result = read Wire_keeper_waiting.decode_keeper_waiting_inventory in
      reply (Reply_keeper_waiting_inventory { keeper; result })
  | Get_keeper_board_attention_status { keeper } ->
      let result = read Wire_board_attention.decode_board_attention_status in
      reply (Reply_keeper_board_attention_status { keeper; result })
  | Get_keeper_git_checkouts { keeper; generation } ->
      let result = read Wire_keeper_git_changes.decode_work_folders in
      reply (Reply_keeper_git_checkouts { keeper; generation; result })
  | Get_keeper_git_changes { keeper; folder; generation } ->
      let result = read Wire_keeper_git_changes.decode_folder_changes in
      reply (Reply_keeper_git_changes { keeper; folder; generation; result })
  | Get_skill_editor_sources ->
      reply (Reply_skill_editor_sources (read Wire_skills.decode_skill_editor_sources))
  | Get_async_requests ->
      reply (Reply_async_requests (read Wire_async_requests.decode_async_requests))
  | Get_prompts -> reply (Reply_prompts (read Wire_prompts.decode_prompts_catalog))
  | Get_presets -> reply (Reply_presets (read Wire_presets.decode_presets_listing))
  | Get_preset_show { name } ->
      let result = Result.bind (read Wire_presets.decode_preset_detail_read) preset_detail in
      reply (Reply_preset_detail { name; result })
  | Get_exact_lane_run_detail { run_id } ->
      let result =
        Result.bind (read Wire_lane_runs.decode_exact_lane_run_detail_read) lane_run_detail
      in
      reply (Reply_exact_lane_run_detail { run_id; result })
  | Get_goal_confirmation { goal_id; node_id; read_id } ->
      let result = read (Wire_goal_confirmation.decode_standing ~node_id) in
      reply (Reply_goal_confirmation { goal_id; read_id; result })
  | Get_lane_addon_declaration { source_path; read_id } ->
      let result =
        Result.bind (read Wire_lane_addons.decode_addon_declaration_read)
          lane_addon_declaration_answer
      in
      reply (Reply_lane_addon_declaration { source_path; read_id; result })
  | Get_lane_addon_action_status { instance_id; request_id; submission_id } ->
      let result = read (Wire_lane_addons.decode_addon_action_receipt ~instance_id ~request_id) in
      reply (Reply_lane_addon_action_receipt { instance_id; request_id; submission_id; operation = `Lookup; result })
  | Get_lane_addon_slice _ ->
      reply (Reply_lane_addon_slice (read Wire_lane_addons.decode_addon_slice))
  | Get_lane_addon_asks _ ->
      reply (Reply_lane_addon_asks (read Wire_lane_addons.decode_lane_addon_asks))

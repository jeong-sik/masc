open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_term

(* The artifact API represents the same store outage as HTTP 503 on REST
   and as an Unavailable result on GraphQL. Preserve its retry policy. *)
let artifact_read_result = function
  | Error err -> Error err
  | Ok (Wire_artifacts.Artifact_loaded value) -> Ok value
  | Ok (Wire_artifacts.Artifact_store_unavailable body) ->
      Error (Msg.Http_error { status = 503; body; api_error = None })

let candle_ledger_read_result = function
  | Error err -> Error err
  | Ok (Wire_candle.Candle_ledger_ready ledger) -> Ok ledger
  | Ok (Wire_candle.Candle_ledger_unavailable { reason }) ->
      Error
        (Msg.Http_error
           {
             status = 503;
             body = "candle ledger unavailable: " ^ reason;
             api_error = None;
           })
let preset_detail_read_result = function
  | Error err -> Error err
  | Ok (Wire_runtime.Preset_detail_found detail) -> Ok detail
  | Ok (Wire_runtime.Preset_detail_not_found { name }) ->
      Error
        (Msg.Http_error
           {
             status = 404;
             body = Printf.sprintf "preset %S not found" name;
             api_error = None;
           })
  | Ok (Wire_runtime.Preset_detail_unavailable { name; reason }) ->
      Error
        (Msg.Http_error
           {
             status = 503;
             body = Printf.sprintf "preset %S unavailable: %s" name reason;
             api_error = None;
           })

let lane_run_detail_read_result = function
  | Error err -> Error err
  | Ok (Wire_runtime.Lane_run_detail_found detail) -> Ok detail
  | Ok (Wire_runtime.Lane_run_detail_changed { run_id }) ->
      Error
        (Msg.Http_error
           {
             status = 503;
             body = Printf.sprintf "lane run %S changed during payload read" run_id;
             api_error = None;
           })
  | Ok (Wire_runtime.Lane_run_detail_not_found { run_id }) ->
      Error
        (Msg.Http_error
           {
             status = 404;
             body = Printf.sprintf "lane run %S not found" run_id;
             api_error = None;
           })
  | Ok (Wire_runtime.Lane_run_detail_ambiguous { run_id; reason }) ->
      Error
        (Msg.Http_error
           {
             status = 409;
             body = Printf.sprintf "lane run %S ambiguous: %s" run_id reason;
             api_error = None;
           })

let read_chat_queue ~timeout_sec t ~keeper ~partial =
  let endpoint = Atomic.get t.Executor_state.endpoint in
  (* A move to the end assigns a new sequence between pages. Emit each
     operation at its last observed position. *)
  let rows acc =
    List.fold_left
      (fun (seen, ordered) (row : Wire_fleet.chat_operation) ->
         let id = Keeper_chat_operation.Operation_id.to_string row.id in
         if Fleet_state.String_set.mem id seen then seen, ordered
         else Fleet_state.String_set.add id seen, row :: ordered)
      (Fleet_state.String_set.empty, []) acc |> snd
  in
  let rec read after acc running_batch =
    if Atomic.get t.Executor_state.closed then
      rows acc, running_batch, Error (Msg.Transport (Health.Other_io "executor closed"))
    else
      let path = Wire_fleet.chat_queue_path ~keeper ~after in
      let decode json =
        Result.bind (Wire_fleet.decode_chat_queue ~after json) (fun page ->
          if Option.is_none after then
            Result.map (fun batch -> (page, batch)) (Wire_fleet.decode_running_chat_batch json)
          else Ok (page, running_batch))
      in
      let page = match Http_client.get_raw ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~timeout_sec endpoint ~path with
        | Error err -> Error (Executor_http.msg_error_of_http err)
        | Ok raw -> Executor_http.decode_raw_json t ~decode raw in
      match page with
      | Error err -> rows acc, running_batch, Error err
      | Ok ([], running_batch) -> rows acc, running_batch, Ok ()
      | Ok (page, running_batch) ->
          let acc = List.rev_append page acc in
          partial (rows acc) running_batch;
          (* The decoder checked that every sequence advances the requested
             cursor. Yield to other work and observe cancellation between pages. *)
          Eio.Fiber.yield ();
          read (Some (List.hd acc).sequence) acc running_batch
  in
  read None [] None

let rec execute_get t ~epoch req =
  let path = Cmd.get_request_path req in
  let timeout_sec = Cmd.timeout_sec_for_get req in
  let fetch_and_decode_get t ~path ~decode =
    Executor_http.fetch_and_decode_get ~timeout_sec t ~path ~decode
  in
  let requested_at = Clock.Mono.now () in
  let inflight_key, snapshot_key = Executor_bus.get_request_keys ~epoch ~path ~requested_at req in
  let inflight_slot =
    match inflight_key with
    | None -> `Run_unlocked
    | Some inflight_key ->
        Stdlib.Mutex.lock t.Executor_state.in_flight_gets_mu;
        Fun.protect
          ~finally:(fun () -> Stdlib.Mutex.unlock t.Executor_state.in_flight_gets_mu)
          (fun () ->
            match Hashtbl.find_opt t.Executor_state.in_flight_gets inflight_key with
            | Some pending_ref ->
                (* Coalesce concurrent duplicates into at most one sequential
                   follow-up so post-mutation / SSE / manual refreshes are
                   never dropped while preventing duplicate GET storms. *)
                pending_ref := Some (epoch, req);
                `Coalesced
            | None ->
                let pending_ref = ref None in
                Hashtbl.add t.Executor_state.in_flight_gets inflight_key pending_ref;
                `Admitted (inflight_key, pending_ref))
  in
  match inflight_slot with
  | `Coalesced -> ()
  | `Run_unlocked | `Admitted _ ->
      let release_inflight ~capture_followup =
        match inflight_slot with
        | `Run_unlocked | `Coalesced -> None
        | `Admitted (inflight_key, pending_ref) ->
            Stdlib.Mutex.lock t.Executor_state.in_flight_gets_mu;
            Fun.protect
              ~finally:(fun () -> Stdlib.Mutex.unlock t.Executor_state.in_flight_gets_mu)
              (fun () ->
                match Hashtbl.find_opt t.Executor_state.in_flight_gets inflight_key with
                | Some slot when slot == pending_ref ->
                    let followup = if capture_followup then !slot else None in
                    Hashtbl.remove t.Executor_state.in_flight_gets inflight_key;
                    followup
                | Some _ | None -> None)
      in
      if Atomic.get t.Executor_state.closed then
        ignore
          (release_inflight ~capture_followup:false
            : (Epoch.t * Cmd.get_request) option)
      else
        try
          Executor_state.fork_safe t (fun () ->
              let completed_ok = ref false in
              let next_followup = ref None in
              Fun.protect
                ~finally:(fun () ->
                  next_followup :=
                    release_inflight ~capture_followup:!completed_ok)
                (fun () ->
                  let observed_at = Clock.Mono.now () in
                  let msg =
        match req with
        | Cmd.Get_health ->
            Executor_credential.refresh_discovered_credential t;
            let ep = Executor_credential.account_endpoint t in
            let fetch_health probe_ep =
              Executor_http.fetch_startup_probe ~timeout_sec t probe_ep
                ~path ~decode:Wire_common.decode_server_health
            in
            let auth_rejected = ref false in
            let initial =
              Executor_credential.fetch_health_with_anon_fallback ep ~fetch:(fun probe_ep ->
                  let r = fetch_health probe_ep in
                  (match r with
                  | Error err
                    when Http_client.has_credential probe_ep
                         && Executor_credential.http_credential_rejected err ->
                      auth_rejected := true
                  | Ok _ | Error _ -> ());
                  r)
            in
            let result = initial in
            (match result with
            | Ok { auth_methods; _ } ->
                if Executor_credential.apply_identity_discovery t ~epoch (Executor_state.Account_identity auth_methods)
                   && (!auth_rejected || not (Http_client.has_credential ep))
                then
                  ignore
                    (Executor_credential.refresh_local_session_via_login t
                      : (Http_client.credential, string) result)
            | Error _ -> ());
            Msg.Server_health_result { epoch; result }
        | Cmd.Get_auth_whoami ->
            let whoami () =
              Executor_http.fetch_startup_probe ~timeout_sec t (Executor_credential.account_endpoint t)
                ~path ~decode:Wire_common.decode_auth_whoami
            in
            let initial = whoami () in
            let final_result =
              match initial with
              | Error { error = Msg.Http_error { status = 401; _ }; _ } -> (
                  match Executor_credential.refresh_local_session_via_login t with
                  | Ok _ -> whoami ()
                  | Error _ -> initial)
              | Ok _
              | Error { error = (Msg.Http_error _ | Transport _ | Workspace_mismatch _ | Decode_error _); _ } ->
                  initial
            in
            let reply = Msg.Reply_auth_whoami final_result in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_auth_provider_accounts generation ->
            let reply =
              Msg.Reply_auth_provider_accounts
                (generation, fetch_and_decode_get t ~path
                   ~decode:Wire_account.decode_provider_accounts_snapshot)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_auth_integrations generation ->
            let reply =
              Msg.Reply_auth_integrations
                (generation, fetch_and_decode_get t ~path
                   ~decode:Wire_account.decode_person_integrations_snapshot)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_auth_keepers ->
            let reply =
              Msg.Reply_auth_keepers
                (fetch_and_decode_get t ~path
                   ~decode:Wire_personal_keepers.decode_keepers_list)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_auth_keeper_conversation { keeper_id; conversation_id } ->
            let reply =
              Msg.Reply_auth_keeper_conversation
                {
                  keeper_id;
                  conversation_id;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:
                        (Wire_personal_keepers.decode_conversation
                           ~expected_keeper_id:keeper_id
                           ?requested_conversation_id:conversation_id);
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_dashboard_shell ->
            let reply =
              Msg.Reply_dashboard_shell
                (fetch_and_decode_get t ~path
                   ~decode:(Wire_fleet.decode_dashboard_shell ~observed_at))
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keepers_roster ->
            let result =
              fetch_and_decode_get t ~path
                ~decode:(Wire_fleet.decode_keepers_roster_snapshot ~observed_at)
            in
            Msg.Http_reply { epoch; reply = Msg.Reply_keepers_roster { started_at = requested_at; result } }
        | Cmd.Get_keeper_row { keeper; observer_instance_id } ->
            let result = fetch_and_decode_get t ~path
                ~decode:(Wire_fleet.decode_named_roster_row ~keeper ~observer_instance_id ~observed_at) in
            Msg.Http_reply { epoch; reply = Msg.Reply_keeper_row { keeper; observer_instance_id; started_at = requested_at; result } }
        | Cmd.Get_keeper_turns ->
            (* A failed read must settle the reducer's in-flight reservation. *)
            let result =
              match fetch_and_decode_get t ~path ~decode:(fun json ->
                Result.map (fun rows -> rows, Wire_fleet.keeper_turns_observer_instance_id json)
                  (Wire_fleet.decode_keeper_turns json)) with
              | result -> result
              | exception (Eio.Cancel.Cancelled _ as ex) -> raise ex
              | exception (Io_domain.Closed as ex) -> raise ex
              | exception ex ->
                  Error (Msg.Transport (Health.Other_io (Printexc.to_string ex)))
            in
            Msg.Http_reply { epoch; reply = Msg.Reply_keeper_turns { started_at = requested_at; result } }
        | Cmd.Get_keeper_turn_records { keeper; _ } ->
            let result =
              fetch_and_decode_get t ~path
                ~decode:Wire_fleet.decode_keeper_turn_records
            in
            Msg.Http_reply
              { epoch; reply = Msg.Reply_keeper_turn_records { keeper; result } }
        | Cmd.Get_chat_queue { keeper } ->
            let reply operations running_batch result =
              Msg.Http_reply { epoch; reply = Msg.Reply_chat_queue {
                keeper; requested_at; operations; running_batch; result } } in
            let partial rows batch =
              Ui_bus.publish_snapshot t.Executor_state.bus ~key:snapshot_key (reply rows batch None) in
            let rows, batch, result = read_chat_queue ~timeout_sec t ~keeper ~partial in
            reply rows batch (Some result)
        | Cmd.Get_chat_status { keeper; operation_id } ->
            (* Preserve each exact observation until the reducer has consumed it.
               A delayed queued read cannot replace a running or terminal one. *)
            let decode json =
              match Wire_fleet.decode_chat_operation json with
              | Ok row when String.equal (Keeper_chat_operation.Operation_id.to_string row.id) operation_id -> Ok row
              | Ok _ -> Error "chat operation returned a different id"
              | Error _ as err -> err
            in
            let result = fetch_and_decode_get t ~path ~decode in
            let reply = Msg.chat_status_reply ~keeper ~operation_id ~requested_at result in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_chat_history { keeper; _ } ->
            let result =
              fetch_and_decode_get t ~path
                ~decode:Wire_fleet.decode_chat_history_page
            in
            Msg.Http_reply
              { epoch; reply = Msg.Reply_chat_history { keeper; result } }
        | Cmd.Get_chat_operation_events { keeper; operation_id; from } ->
            let result =
              fetch_and_decode_get t ~path
                ~decode:(Wire_chat_journal.decode_page ~operation_id)
            in
            Msg.Http_reply
              {
                epoch;
                reply =
                  Msg.Reply_chat_operation_events
                    { keeper; operation_id; from; result };
              }
        | Cmd.Get_planning ->
            let planning_res =
              Planning_reads.fetch_planning_with_tasks ~observed_at
                ~fetch_planning:(fun () ->
                  Planning_reads.fetch_planning_graphql ~observed_at ~timeout_sec t ~epoch
                    ~path)
                ~fetch_tasks:(fun () -> Planning_reads.fetch_planning_tasks ~timeout_sec t ~epoch)
            in
            let reply = Msg.Reply_planning planning_res in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_verifications { view; generation; _ } ->
            let result =
              fetch_and_decode_get t ~path
                ~decode:Wire_verification.decode_verification_snapshot
            in
            Msg.Http_reply { epoch; reply = Msg.Reply_verifications { view; generation; result } }
        | Cmd.Get_schedules _ ->
            let reply =
              Msg.Reply_schedules
                (fetch_and_decode_get t ~path
                   ~decode:Wire_schedules.decode_schedules_snapshot)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_schedule_page query ->
            let result = fetch_and_decode_get t ~path ~decode:Wire_schedules.decode_schedule_page in
            Msg.Http_reply { epoch; reply = Msg.Reply_schedule_page (query, result) }
        | Cmd.Get_schedule_history query ->
            let result = fetch_and_decode_get t ~path ~decode:(Wire_schedules.decode_schedule_history query) in
            Msg.Http_reply { epoch; reply = Msg.Reply_schedule_history (query, result) }
        | Cmd.Get_asks _ ->
            let reply =
              Msg.Reply_asks
                (fetch_and_decode_get t ~path
                   ~decode:Wire_approvals.decode_asks_snapshot)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_tool_approvals ->
            let reply =
              Msg.Reply_tool_approvals
                (fetch_and_decode_get t ~path
                   ~decode:Wire_approvals.decode_tool_approvals)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_gate_pending ->
            let reply =
              Msg.Reply_gate_snapshot
                (fetch_and_decode_get t ~path
                   ~decode:Wire_gate.decode_gate_snapshot)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_shop_receipts { target; generation; before_seq } ->
            let result = fetch_and_decode_get t ~path ~decode:(Wire_wardrobe.decode_receipts ?before_seq target) in
            Msg.Http_reply { epoch; reply = Msg.Reply_shop_receipts { target; generation; before_seq; result } }
        | Cmd.Get_memory_scene request ->
            let result = fetch_and_decode_get t ~path ~decode:Wire_wardrobe.decode_scene in
            Msg.Http_reply {epoch; reply = Msg.Reply_memory_scene (request, result)}
        | Cmd.Get_memory_scene_image (request, revision) ->
            let result =
              Http_client.get_attachment_bytes ~io:t.Executor_state.io ~clock:t.Executor_state.clock (Executor_state.current_endpoint t) ~path
              |> Result.map_error Executor_http.msg_error_of_http
            in
            let result = Result.bind result (fun bytes ->
              Eio_unix.run_in_systhread (fun () -> Png_decode.decode_rgba ~max_pixels:(320 * 320) bytes)
              |> Result.map_error (fun reason -> Msg.Decode_error reason)) in
            Msg.Http_reply {epoch; reply = Msg.Reply_memory_scene_image (request, revision, result)}
        | Cmd.Get_machine_screen subscription ->
            let result =
              Http_client.get_attachment_bytes ~io:t.Executor_state.io ~clock:t.Executor_state.clock (Executor_state.current_endpoint t) ~path
              |> Result.map_error Executor_http.msg_error_of_http
            in
            let result = Result.bind result (fun bytes ->
              Eio_unix.run_in_systhread (fun () -> Wire_machine_stream.decode_screen bytes)
              |> Result.map_error (fun reason -> Msg.Decode_error reason)) in
            Msg.Http_reply {epoch; reply = Msg.Reply_machine_screen (subscription, result)}
        | Cmd.Get_keeper_items { target; generation } ->
            let result = fetch_and_decode_get t ~path ~decode:(Wire_wardrobe.decode target) in
            Msg.Http_reply { epoch; reply = Msg.Reply_keeper_items { target; generation; result } }
        | Cmd.Get_candle_ledger _ ->
            let reply =
              Msg.Reply_candle_ledger
                (fetch_and_decode_get t ~path
                   ~decode:Wire_candle.decode_candle_ledger_read
                |> candle_ledger_read_result)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_board_feed _ ->
            let feed_res =
              fetch_and_decode_get t ~path ~decode:(fun json ->
                  match Wire_board.decode_board_feed ~observed_at json with
                  | Error _ as err -> err
                  | Ok feed ->
                      let meta =
                        match Wire_board.decode_board_feed_meta json with
                        | Ok m -> Some m
                        | Error _ -> None
                      in
                      Ok (feed, meta))
            in
            let reply =
              match feed_res with
              | Ok (feed, meta_opt) ->
                  (match meta_opt with
                   | Some meta ->
                       Ui_bus.publish_snapshot t.Executor_state.bus
                         ~key:(Executor_bus.Key_get (epoch, path ^ "#meta"))
                         (Msg.Http_reply
                            { epoch; reply = Msg.Reply_board_feed_meta meta })
                   | None -> ());
                  Msg.Reply_board_feed (Ok feed)
              | Error _ as err -> Msg.Reply_board_feed err
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_board_hearths ->
            let reply =
              Msg.Reply_board_hearths
                (fetch_and_decode_get t ~path
                   ~decode:Wire_board.decode_board_hearths)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_board_thread { post_id; _ } ->
            let thread_res =
              fetch_and_decode_get t ~path ~decode:(fun json ->
                  match Wire_board.decode_board_thread ~observed_at json with
                  | Error _ as err -> err
                  | Ok thread ->
                      let meta =
                        match Wire_board.decode_board_thread_meta json with
                        | Ok m -> Some m
                        | Error _ -> None
                      in
                      Ok (thread, meta))
            in
            let result =
              match thread_res with
              | Ok (thread, meta_opt) ->
                  (match meta_opt with
                   | Some meta ->
                       Ui_bus.publish_snapshot t.Executor_state.bus
                         ~key:(Executor_bus.Key_get (epoch, path ^ "#meta"))
                         (Msg.Http_reply
                            { epoch; reply = Msg.Reply_board_thread_meta meta })
                   | None -> ());
                  Ok thread
              | Error _ as err -> err
            in
            Msg.Http_reply
              { epoch; reply = Msg.Reply_board_thread { post_id; result } }
        | Cmd.Get_wiki_index ->
            let reply =
              Msg.Reply_wiki_index
                (fetch_and_decode_get t ~path
                   ~decode:Wire_wiki.decode_wiki_index)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_wiki_page { page } ->
            let result =
              fetch_and_decode_get t ~path
                ~decode:Wire_wiki.decode_wiki_page_detail
            in
            Msg.Http_reply
              { epoch; reply = Msg.Reply_wiki_page { page; result } }
        | Cmd.Get_wiki_log _ ->
            let reply =
              Msg.Reply_wiki_log
                (fetch_and_decode_get t ~path
                   ~decode:Wire_wiki.decode_wiki_log)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_wiki_search _ ->
            let reply =
              Msg.Reply_wiki_search
                (fetch_and_decode_get t ~path
                   ~decode:Wire_wiki.decode_wiki_search)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_wiki_lint ->
            let reply =
              Msg.Reply_wiki_lint
                (fetch_and_decode_get t ~path
                   ~decode:Wire_wiki.decode_wiki_lint)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_artifacts { generation } ->
            let result =
              fetch_and_decode_get t ~path ~decode:Wire_artifacts.decode_artifacts_list_read
              |> artifact_read_result
            in
            let reply = Msg.Reply_artifacts { generation; result } in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_artifact_detail { id; _ } ->
            let reply =
              Msg.Reply_artifact_detail
                {
                  id;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_artifacts.decode_published_artifact_detail_read
                      |> artifact_read_result;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_artifact_checks ->
            let reply =
              Msg.Reply_artifact_checks
                (fetch_and_decode_get t ~path
                   ~decode:Wire_artifacts.decode_artifact_checks)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_world_memory ->
            let reply =
              Msg.Reply_world_memory
                (fetch_and_decode_get t ~path
                   ~decode:Wire_world_memory.decode_world_memory)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_memory_diff { keeper; window } ->
            let reply =
              Msg.Reply_memory_diff
                {
                  keeper;
                  window;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_memory_diff.decode_memory_diff;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_memory_os_internals { keeper } ->
            let reply =
              Msg.Reply_keeper_memory_os_internals
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_keeper_memory_journal.decode_memory_os_internals;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_memory_facts { keeper } ->
            let reply =
              Msg.Reply_keeper_memory_facts
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_keeper_memory.decode_keeper_memory_facts;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_memory_activity { keeper; _ } ->
            let reply =
              Msg.Reply_keeper_memory_activity
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_keeper_memory.decode_keeper_memory_activity;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_memory_health { keeper = None } ->
            let reply =
              Msg.Reply_keeper_memory_health
                (fetch_and_decode_get t ~path
                   ~decode:Wire_keeper_memory_health.decode_keeper_memory_health_fleet)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_context_turn_records { keeper; _ } ->
            let reply =
              Msg.Reply_keeper_context_turn_records
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_turn_records.decode_turn_records;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_provider_input { keeper; turn_ref } ->
            let reply =
              Msg.Reply_keeper_provider_input
                {
                  keeper;
                  turn_ref;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_turn_records.decode_provider_input_manifest;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_provider_input_part { keeper; turn_ref; index } ->
            let reply =
              Msg.Reply_keeper_provider_input_part
                {
                  keeper;
                  turn_ref;
                  index;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_turn_records.decode_provider_input_part;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_cache_outcome { keeper; turn_ref } ->
            let reply =
              Msg.Reply_keeper_cache_outcome
                {
                  keeper;
                  turn_ref;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_turn_records.decode_cache_outcome;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_next_request { keeper } ->
            let reply =
              Msg.Reply_keeper_next_request
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_turn_forecast.decode_next_request_forecast;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_prompt_captures { keeper; _ } ->
            let reply =
              Msg.Reply_keeper_prompt_captures
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:(fun json ->
                        Result.bind (Wire_prompt_capture.decode_prompt_capture_index json) (fun index ->
                          if String.equal index.pci_keeper keeper then Ok index
                          else Error "prompt capture index owner differs from request"));
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_prompt_capture { keeper; turn_ref } ->
            let reply =
              Msg.Reply_keeper_prompt_capture
                {
                  keeper;
                  turn_ref;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_prompt_capture.decode_prompt_capture;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_prompt_diff { keeper; from_ref; to_ref } ->
            let reply =
              Msg.Reply_keeper_prompt_diff
                {
                  keeper;
                  from_ref;
                  to_ref;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_prompt_capture.decode_prompt_diff;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_turn_transcript { keeper; turn_ref } ->
            let reply =
              Msg.Reply_keeper_turn_transcript
                {
                  keeper;
                  turn_ref;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:(fun json ->
                        Result.bind (Wire_turn_records.decode_turn_transcript json) (fun tr ->
                          if String.equal tr.keeper keeper && String.equal tr.turn_ref turn_ref then Ok tr
                          else Error "turn transcript response identity differs from request"));
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_tool_stats { keeper; _ } ->
            let reply =
              Msg.Reply_keeper_tool_stats
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_keeper_tool_calls.decode_keeper_tool_stats;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_tool_calls { keeper; turn_ref; execution_ids; _ } ->
            let decode =
              match Wire_keeper_tool_calls.tool_call_lookup_ids execution_ids with
              | Some _ -> Wire_keeper_tool_calls.decode_keeper_tool_call_lookup ~keeper
              | None -> Wire_keeper_tool_calls.decode_keeper_tool_calls
            in
            let reply =
              Msg.Reply_keeper_tool_calls
                {
                  keeper;
                  turn_ref;
                  result = fetch_and_decode_get t ~path ~decode;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_tool_result { keeper; execution_id; _ } ->
            let reply =
              Msg.Reply_keeper_tool_result
                {
                  keeper;
                  execution_id;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_keeper_tool_calls.decode_tool_result;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_costs _ ->
            let reply =
              Msg.Reply_keeper_costs
                (fetch_and_decode_get t ~path
                   ~decode:(Wire_runtime.decode_keeper_costs_window ~observed_at))
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_efficiency ->
            let reply =
              Msg.Reply_efficiency
                (fetch_and_decode_get t ~path
                   ~decode:(Wire_runtime.decode_efficiency_month ~observed_at))
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_models_metrics _ ->
            let reply =
              Msg.Reply_models_metrics
                (fetch_and_decode_get t ~path
                   ~decode:(Wire_runtime.decode_models_metrics_query ~observed_at))
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_runtime_metrics ->
            let reply =
              Msg.Reply_runtime_metrics
                (fetch_and_decode_get t ~path
                   ~decode:(Wire_runtime.decode_runtime_metrics ~observed_at))
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_runtime_accounts ->
            let reply =
              Msg.Reply_runtime_accounts
                (fetch_and_decode_get t ~path
                   ~decode:
                     (Wire_runtime.decode_provider_usage_windows_at
                        ~now_unix:(Eio.Time.now t.Executor_state.clock)))
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_runtime_resolved ->
            let resolved_res =
              fetch_and_decode_get t ~path
                ~decode:Wire_runtime.decode_runtime_resolved
            in
            let reply =
              match resolved_res with
              | Ok (snap, standings) ->
                  Ui_bus.publish_snapshot t.Executor_state.bus
                    ~key:(Executor_bus.Key_get (epoch, path ^ "#standings"))
                    (Msg.Http_reply
                       { epoch; reply = Msg.Reply_runtime_standings standings });
                  Msg.Reply_runtime_resolved (Ok snap)
              | Error _ as err -> Msg.Reply_runtime_resolved err
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_runtime_config_raw ->
            let reply =
              Msg.Reply_runtime_config_raw
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_runtime_config_raw_meta)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_setup_inventory ->
            let reply =
              Msg.Reply_setup_inventory
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_setup_inventory)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_setup_login_status { owner; login_id } ->
            let reply =
              Msg.Reply_setup_login_receipt
                {
                  owner;
                  origin = Msg.Login_status { login_id };
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_runtime.decode_setup_login_receipt;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_runtime_probe _ ->
            let reply =
              Msg.Reply_runtime_probe
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_runtime_probe)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_exact_lane_runs _ ->
            let reply =
              Msg.Reply_exact_lane_runs
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_exact_lane_runs)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_tool_series query ->
            let result = fetch_and_decode_get t ~path ~decode:(Tool_usage.decode query) in
            let reply = Msg.Reply_tool_series { query; started_at = requested_at; result } in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_tools_catalog { keeper } ->
            let reply =
              Msg.Reply_tools_dashboard
                {
                  keeper;
                  started_at = requested_at;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:(Wire_runtime.decode_tools_dashboard ~observed_at);
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_skills ->
            let reply =
              Msg.Reply_skills
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_skills_snapshot)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_connectors ->
            let reply =
              Msg.Reply_connectors
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_connectors)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_browser_lane ->
            let reply =
              Msg.Reply_browser_lane
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_browser_lane)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_lane_addons ->
            let reply =
              Msg.Reply_lane_addons
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_lane_addons)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_mcp_clients ->
            let reply =
              Msg.Reply_mcp_clients
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_mcp_clients)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_sandboxes ->
            let reply =
              Msg.Reply_sandboxes
                (fetch_and_decode_get t ~path
                   ~decode:(Wire_infra.decode_sandboxes_fleet_read ~observed_at))
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_sandbox { keeper } ->
            let result =
              fetch_and_decode_get t ~path
                ~decode:(Wire_infra.decode_keeper_sandbox_read ~observed_at)
            in
            Msg.Http_reply
              { epoch; reply = Msg.Reply_keeper_sandbox { keeper; result } }
        | Cmd.Get_repositories ->
            let reply =
              Msg.Reply_repositories
                (fetch_and_decode_get t ~path
                   ~decode:Wire_infra.decode_repositories)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_repository_pulls ->
            let reply =
              Msg.Reply_repository_pulls
                (fetch_and_decode_get t ~path
                   ~decode:Wire_infra.decode_repository_pulls)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_repository_detail { repo_id } ->
            let reply =
              Msg.Reply_repository_detail
                {
                  repo_id;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_infra.decode_repository_observation;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_repository_activity { repo_id } ->
            let reply =
              Msg.Reply_repository_activity
                {
                  repo_id;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:(Wire_infra.decode_repository_activity ~repo_id);
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_system_logs _ ->
            let reply =
              Msg.Reply_system_logs
                (fetch_and_decode_get t ~path
                   ~decode:Wire_infra.decode_system_log_snapshot)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_tui_preferences ->
            let reply =
              Msg.Reply_tui_preferences
                (fetch_and_decode_get t ~path
                   ~decode:Wire_config.decode_tui_preferences)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_config_schema target ->
            (* One HTTP response is applied as one UI event: the schema body and
               its per-field group metadata travel together in a single reply,
               so a later response for the same target replaces both wholesale. *)
            let res =
              fetch_and_decode_get t ~path
                ~decode:Wire_config.decode_config_schema_with_meta
            in
            let reply =
              match res with
              | Ok (schema, meta) ->
                  Msg.Reply_config_schema { target; meta; result = Ok schema }
              | Error err ->
                  Msg.Reply_config_schema { target; meta = []; result = Error err }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_harness_health ->
            Ui_bus.publish_snapshot t.Executor_state.bus ~key:snapshot_key
              (Msg.Http_reply
                 { epoch; reply = Msg.Reply_harness_health_started observed_at });
            let reply =
              Msg.Reply_harness_health
                (fetch_and_decode_get t ~path
                   ~decode:Wire_verification.decode_harness_health)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_verification_evidence { verification_id; _ } ->
            let reply =
              Msg.Reply_verification_evidence
                {
                  verification_id;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_verification.decode_verification_evidence;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_verification_summary ->
            let reply =
              Msg.Reply_verification_summary
                (fetch_and_decode_get t ~path
                   ~decode:Wire_verification.decode_verification_summary)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_verification_rocq { generation } ->
            let result = fetch_and_decode_get t ~path ~decode:Wire_verification.decode_verification_rocq in
            Msg.Http_reply { epoch; reply = Msg.Reply_verification_rocq { generation; result } }
        | Cmd.Get_activity_events _ ->
            let reply =
              Msg.Reply_activity_events
                (fetch_and_decode_get t ~path
                   ~decode:Wire_infra.decode_activity_events_page)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_runtime_trace { keeper; _ } ->
            let reply =
              Msg.Reply_keeper_runtime_trace
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_infra.decode_runtime_trace;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_metrics { keeper } ->
            let reply =
              Msg.Reply_keeper_metrics
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_keeper_metrics.decode_keeper_metrics;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_sandbox_logs { keeper; _ } ->
            let reply =
              Msg.Reply_keeper_sandbox_logs
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_keeper_metrics.decode_keeper_sandbox_logs;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_workspace_children { scope; dir } ->
            let reply =
              Msg.Reply_workspace_children
                {
                  scope;
                  dir;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_infra.decode_workspace_children;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_workspace_files { scope } ->
            let reply =
              Msg.Reply_workspace_files
                {
                  scope;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_infra.decode_workspace_files;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_workspace_search { scope; _ } ->
            let reply =
              Msg.Reply_workspace_search
                {
                  scope;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_infra.decode_workspace_search;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_workspace_file { scope; path = fpath } ->
            let reply =
              Msg.Reply_workspace_file
                {
                  scope;
                  path = fpath;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:(Wire_infra.decode_workspace_file ~path:fpath);
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_git_branches { scope } ->
            let reply =
              Msg.Reply_git_branches
                {
                  scope;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_infra.decode_git_branches;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_git_worktrees { scope } ->
            let reply =
              Msg.Reply_git_worktrees
                {
                  scope;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_infra.decode_git_worktrees;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_git_status { scope } ->
            let reply =
              Msg.Reply_git_status
                {
                  scope;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_infra.decode_git_status;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_git_blame { scope; path = fpath } ->
            let reply =
              Msg.Reply_git_blame
                {
                  scope;
                  path = fpath;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_infra.decode_git_blame;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_lsp_question attempt ->
            let reply =
              Msg.Reply_lsp_question
                {
                  attempt;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_infra.decode_lsp_answer;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_git_log { scope; path = fpath } ->
            let reply =
              Msg.Reply_git_log
                {
                  scope;
                  path = fpath;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_infra.decode_git_log;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_git_diff { scope; path = fpath } ->
            let reply =
              Msg.Reply_git_diff
                {
                  scope;
                  path = fpath;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_infra.decode_git_diff;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_memory_health { keeper = Some keeper } ->
            let reply =
              Msg.Reply_memory_health_keeper
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_keeper_memory_health.decode_keeper_memory_health_single;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_workspace_memory_ledger ->
            let reply =
              Msg.Reply_workspace_memory_ledger
                (fetch_and_decode_get t ~path
                   ~decode:Wire_workspace_memory.decode_workspace_memory_ledger)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_workspace_memory_context ->
            let reply =
              Msg.Reply_workspace_memory_context
                (fetch_and_decode_get t ~path
                   ~decode:Wire_workspace_memory.decode_workspace_memory_context)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_memory_journal { keeper; _ } ->
            let reply =
              Msg.Reply_keeper_memory_journal
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_keeper_memory_journal.decode_keeper_memory_journal;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_oauth_providers ->
            let reply =
              Msg.Reply_oauth_providers
                (fetch_and_decode_get t ~path
                   ~decode:Wire_keeper_oauth.decode_oauth_providers)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_oauth_attached_tools { keeper } ->
            let reply =
              Msg.Reply_oauth_attached_tools
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_keeper_oauth.decode_oauth_attached_tools;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_oauth_attempt_status { keeper; provider; attempt_id } ->
            let reply =
              Msg.Reply_oauth_attempt_status
                {
                  keeper; provider; attempt_id;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_keeper_oauth.decode_oauth_attempt_status;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_personal_memory { keeper; generation } ->
            let answer = Personal_memory_requests.personal_memory_read ~timeout_sec t ~keeper ~path in
            Msg.Http_reply
              { epoch
              ; reply = Msg.Reply_personal_memory { keeper; generation; answer }
              }
        | Cmd.Get_github_identity { keeper } ->
            let reply =
              Msg.Reply_github_identity
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_keeper_oauth.decode_github_identity;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_addon_package_catalog ->
            let reply =
              Msg.Reply_addon_package_catalog
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_addon_package_catalog)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_addon_package_preview { manifest_path } ->
            let reply =
              Msg.Reply_addon_package_preview
                {
                  manifest_path;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_runtime.decode_addon_package_preview;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_connector_names { connector; scope } ->
            let decode json =
              Result.bind (Wire_runtime.decode_connector_names_page ~scope json)
                (fun page ->
                  if String.equal page.connector_id connector then Ok page
                  else Error "connector name response does not match the requested connector")
            in
            let reply =
              Msg.Reply_connector_names
                {
                  connector;
                  scope;
                  result = fetch_and_decode_get t ~path ~decode;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_turn_flow { keeper; trace_id; turn_id; turn_ref; generation; _ } ->
            let reply =
              Msg.Reply_keeper_turn_flow
                {
                  generation;
                  keeper;
                  turn_ref;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:
                        (Wire_turn_records.decode_turn_flow ~keeper ~trace_id
                           ~turn_id);
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_checkpoints { keeper } ->
            let reply =
              Msg.Reply_keeper_checkpoints
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_keeper_checkpoints.decode_keeper_checkpoints;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_operator_note { keeper; modal_prefill_id } ->
            let reply =
              Msg.Reply_keeper_operator_note_loaded
                {
                  keeper;
                  modal_prefill_id;
                  requested_at;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:(Wire_keeper_control.decode_keeper_operator_note ~keeper);
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_tool_approval_modes ->
            let reply =
              Msg.Reply_tool_approval_modes
                (fetch_and_decode_get t ~path
                   ~decode:Wire_gate.decode_tool_approval_modes)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_late_approval_attempts ->
            let reply =
              Msg.Reply_late_approval_attempts
                (fetch_and_decode_get t ~path
                   ~decode:Wire_gate.decode_late_approval_attempts)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_tool_quality _ ->
            let reply =
              Msg.Reply_tool_quality
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_tool_quality)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_gate_tool_events _ ->
            let reply =
              Msg.Reply_gate_tool_events
                (fetch_and_decode_get t ~path
                   ~decode:Wire_gate.decode_gate_tool_events)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_waiting_inventory { keeper } ->
            let reply =
              Msg.Reply_keeper_waiting_inventory
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_runtime.decode_keeper_waiting_inventory;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_keeper_board_attention_status { keeper } ->
            let reply =
              Msg.Reply_keeper_board_attention_status
                {
                  keeper;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_runtime.decode_board_attention_status;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_skill_editor_sources ->
            let reply =
              Msg.Reply_skill_editor_sources
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_skill_editor_sources)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_skill_editor_tools ->
            let reply =
              Msg.Reply_skill_editor_tools
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_skill_editor_tools)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_async_requests ->
            let reply =
              Msg.Reply_async_requests
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_async_requests)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_prompts ->
            let reply =
              Msg.Reply_prompts
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_prompts_catalog)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_presets ->
            let reply =
              Msg.Reply_presets
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_presets_listing)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_preset_show { name } ->
            let reply =
              Msg.Reply_preset_detail
                {
                  name;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_runtime.decode_preset_detail_read
                    |> preset_detail_read_result;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_runtime_params ->
            let reply =
              Msg.Reply_runtime_params
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_runtime_params)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_exact_lane_run_detail { run_id } ->
            let reply =
              Msg.Reply_exact_lane_run_detail
                {
                  run_id;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_runtime.decode_exact_lane_run_detail_read
                    |> lane_run_detail_read_result;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_verification_runs ->
            let reply =
              Msg.Reply_verification_runs
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_verification_runs)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_goal_verification_runs ->
            let reply =
              Msg.Reply_goal_verification_runs
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_goal_verification_runs)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_goal_confirmation { goal_id } ->
            let reply =
              Msg.Reply_goal_confirmation
                {
                  goal_id;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_goals.decode_goal_confirmation;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_lane_addon_declaration { source_path } ->
            let reply =
              Msg.Reply_lane_addon_declaration
                {
                  source_path;
                  result =
                    fetch_and_decode_get t ~path
                      ~decode:Wire_runtime.decode_addon_declaration_document;
                }
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_lane_addon_action_status _ ->
            let reply =
              Msg.Reply_lane_addon_action_status
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_addon_action_receipt)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_lane_addon_slice _ ->
            let reply =
              Msg.Reply_lane_addon_slice
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_addon_slice)
            in
            Msg.Http_reply { epoch; reply }
        | Cmd.Get_lane_addon_asks _ ->
            let reply =
              Msg.Reply_lane_addon_asks
                (fetch_and_decode_get t ~path
                   ~decode:Wire_runtime.decode_lane_addon_asks)
            in
            Msg.Http_reply { epoch; reply }
      in
      (* A terminal answer must follow any earlier notice that invalidated
         it. Keep both the active GET and its coalesced follow-up, even if
         they finish before one UI drain. *)
      ((match req with
        | Cmd.Get_planning
        | Cmd.Get_keeper_turns
        | Cmd.Get_tool_series _
        | Cmd.Get_keeper_operator_note { modal_prefill_id = Some _; _ } ->
            Ui_bus.publish_stream_receipt t.Executor_state.bus msg
        | _ -> Ui_bus.publish_snapshot t.Executor_state.bus ~key:snapshot_key msg)
        [@warning "-4"]);
      completed_ok := true);
      match !next_followup with
      | Some (next_epoch, next_req) when not (Atomic.get t.Executor_state.closed) ->
          execute_get t ~epoch:next_epoch next_req
      | Some _ | None -> ())
        with exn ->
          ignore
            (release_inflight ~capture_followup:false
              : (Epoch.t * Cmd.get_request) option);
          raise exn

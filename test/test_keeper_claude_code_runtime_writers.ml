open Alcotest
open Masc
open Test_keeper_claude_code_runtime_fixture

let check_usage_scope ~frames ~expected_scope ~input_tokens ~output_tokens
    ~cache_read_input_tokens () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture frames (fun cli_path ->
         match run_keeper_turn ~base_path ~cli_path ~goal:"USAGE_SCOPE" () with
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok turn ->
           (match turn.response.usage with
            | None -> fail "known CLI usage was dropped"
            | Some usage ->
              check int "inclusive input preserved" input_tokens usage.input_tokens;
              check int "output preserved" output_tokens usage.output_tokens;
              check int "cache read preserved" cache_read_input_tokens
                usage.cache_read_input_tokens;
              check int "absent cache creation remains zero" 0
                usage.cache_creation_input_tokens);
           (match turn.runtime_observation with
            | None -> fail "runtime observation was dropped"
            | Some observation ->
              check string "scope follows the usage producer" expected_scope
                (Runtime_usage_scope.to_string observation.usage_scope))))
;;

let result_with_aggregate_usage =
  {|{"type":"result","subtype":"success","is_error":false,"session_id":"__SESSION__","uuid":"turn-usage","result":"USAGE_OK","api_error_status":null,"usage":{"input_tokens":123456,"output_tokens":789,"cache_read_input_tokens":42}}|}
;;

let test_result_only_usage_keeps_client_turn_scope () =
  check_usage_scope
    ~frames:
      [ Emit (assistant ~turn_id:"usage" "USAGE_OK")
      ; Emit result_with_aggregate_usage
      ]
    ~expected_scope:"turn_total"
    ~input_tokens:123498 ~output_tokens:789 ~cache_read_input_tokens:42 ()
;;

(* A quota refusal after the model already answered once still carries the
   turn's spend on its result frame. The turn driver hands it to the Keeper's
   usage observer although the turn fails, with the inclusive input the
   ledger reads (5000 exclusive + 4000 cache read). *)
let test_refused_turn_reports_its_spend_to_the_keeper () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       let reports = ref [] in
       let on_official_client_usage_report (report : Keeper_client_usage_report.t) =
         let counts =
           match report.count with
           | Keeper_client_usage_report.Running_count counts -> counts
           | Keeper_client_usage_report.Count_replaced ->
             Alcotest.fail "a Claude Code count was reported as replaced"
         in
         reports :=
           ( report.response_id
           , report.model
           , Runtime_usage_scope.to_string report.usage_scope
           , (counts.input_tokens, counts.output_tokens)
           , (counts.cache_creation_input_tokens, counts.cache_read_input_tokens) )
           :: !reports
       in
       with_fixture
         [ Emit (assistant ~turn_id:"quota-usage" "partial answer")
         ; Emit child_tool_assistant
         ; Emit child_tool_result
         ; Emit rate_limit_rejected
         ; Emit
             {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-quota-usage","result":"not inspected","api_error_status":429,"terminal_reason":"api_error","usage":{"input_tokens":5000,"output_tokens":30,"cache_read_input_tokens":4000}}|}
         ]
         (fun cli_path ->
            (match
               run_keeper_turn ~on_official_client_usage_report ~base_path ~cli_path
                 ~goal:"QUOTA_USAGE" ()
             with
             | Error _ -> ()
             | Ok _ -> fail "quota refusal completed the turn");
            match List.rev !reports with
            (* The result frame carries no cache_creation_input_tokens, so
               the report leaves the cache write unreported (#47538). *)
            | [ ("turn-quota-usage", "claude-fixture", "turn_total", (9000, 30), (None, Some 4000)) ] -> ()
            | reports ->
              failf "expected the refused turn's total reported once, got %d reports"
                (List.length reports)))
;;

(* Claude Code 2.1.280, 2026-09-23: one client turn of two provider requests.
   The assistant frames' output counts (3, 2) are streaming snapshots; the
   result frame's 270 is what the turn spent. The spend goes to the response
   usage, the one the cost ledger reads; the second request's input goes to
   the observation's request context, the one the turn record's context
   readers read. Before this the turn was recorded as one request with
   output 2. *)
let test_real_two_request_turn_routes_spend_and_occupancy_apart () =
  let frames =
    In_channel.with_open_bin
      (Masc_test_deps.source_path
         "test/fixtures/claude_code/cc-2.1.280-two-request-turn.jsonl")
      In_channel.input_all
    |> String.split_on_char '\n'
    |> List.filter (fun line -> String.trim line <> "")
    |> List.map (fun line -> Emit line)
  in
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture frames (fun cli_path ->
         match run_keeper_turn ~base_path ~cli_path ~goal:"USAGE_SCOPE" () with
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok turn ->
           (match turn.response.usage with
            | None -> fail "the result frame's spend was dropped"
            | Some usage ->
              check int "spend output is the result frame's" 270 usage.output_tokens;
              check int "spend input is inclusive" (18 + 7734 + 40681) usage.input_tokens;
              check int "spend cache read" 40681 usage.cache_read_input_tokens;
              check int "spend cache creation" 7734 usage.cache_creation_input_tokens);
           (match turn.runtime_observation with
            | None -> fail "runtime observation was dropped"
            | Some observation ->
              check string "spend is a client-turn total" "turn_total"
                (Runtime_usage_scope.to_string observation.usage_scope);
              (match observation.request_context with
               | None -> fail "the newest request's occupancy was dropped"
               | Some context ->
                 check int "occupancy is the second request's inclusive input"
                   (8 + 2747 + 22834) context.input_tokens;
                 (match context.cache with
                  | None -> fail "the request's cache split was dropped"
                  | Some cache ->
                    check (option int) "occupancy cache read" (Some 22834) cache.cache_read_input_tokens;
                    check (option int) "occupancy cache creation" (Some 2747)
                      cache.cache_creation_input_tokens)))))
;;

(* An assistant frame reported usage but the result frame carried none: the
   turn's spend is not observed, so the response carries no usage and the
   scope is unavailable. The assistant frame's output (20 here) is a streaming
   snapshot and must not stand in for it. The request's occupancy still
   travels. *)
let test_assistant_usage_without_result_usage_keeps_spend_unavailable () =
  let counted_assistant =
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-counted","message":{"id":"msg-counted","role":"assistant","model":"claude-fixture","content":[{"type":"text","text":"USAGE_OK"}],"usage":{"input_tokens":200,"output_tokens":20,"cache_read_input_tokens":5}}}|}
  in
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ Emit counted_assistant; Emit (result ~turn_id:"turn-no-usage" "USAGE_OK") ]
         (fun cli_path ->
            match run_keeper_turn ~base_path ~cli_path ~goal:"USAGE_SCOPE" () with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok turn ->
              check bool "spend is not observed" true (Option.is_none turn.response.usage);
              (match turn.runtime_observation with
               | None -> fail "runtime observation was dropped"
               | Some observation ->
                 check string "spend scope is unavailable" "unavailable"
                   (Runtime_usage_scope.to_string observation.usage_scope);
                 (match observation.request_context with
                  | None -> fail "the request's occupancy was dropped"
                  | Some context ->
                    check int "occupancy is the request's inclusive input" 205
                      context.input_tokens;
                    check (option (pair (option int) (option int)))
                      "an assistant frame can report a read without a write"
                      (Some (Some 5, None))
                      (Option.map
                         (fun (cache : Runtime_observation.request_cache) ->
                           cache.cache_read_input_tokens, cache.cache_creation_input_tokens)
                         context.cache)))))
;;

let test_request_cache_presence () =
  let observe read write =
    Keeper_claude_code_runtime.For_testing.request_context_of_request_input
      { input_tokens = 20
      ; cache_creation_input_tokens = Option.value write ~default:0
      ; cache_read_input_tokens = Option.value read ~default:0
      ; reported_cache_creation_input_tokens = write
      ; reported_cache_read_input_tokens = read
      }
  in
  List.iter
    (fun (read, write, inclusive) ->
       let context = match observe read write with
         | Some context -> context
         | None -> fail "a valid request lost its input"
       in
       check int "inclusive input is counted once" inclusive context.input_tokens;
       check (option (pair (option int) (option int))) "keep each reported field"
         (Some (read, write))
         (Option.map (fun (cache : Runtime_observation.request_cache) ->
              cache.cache_read_input_tokens, cache.cache_creation_input_tokens) context.cache))
    [ Some 5, None, 25; None, Some 3, 23; Some 0, Some 0, 20; Some 5, Some 3, 28 ];
  (match observe None None with
   | Some context -> check bool "neither reported" true (Option.is_none context.cache)
   | None -> fail "missing cache fields do not erase ordinary input");
  check bool "overflow cannot supply a request occupancy" true
    (Option.is_none (observe (Some max_int) None));
  check bool "negative creation cannot supply a request occupancy" true
    (Option.is_none (observe (Some 20) (Some (-1))))
;;

let test_child_tool_metadata_does_not_replace_root_observation () =
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture
      [Emit parent_tool_assistant; Emit child_tool_assistant; Emit child_tool_result;
       Emit result_with_aggregate_usage]
      (fun cli_path ->
        match run_keeper_turn ~base_path ~cli_path ~goal:"CHILD_METADATA" () with
        | Error error -> fail (Agent_core.Error.to_string error)
        | Ok turn ->
            check string "Keeper response model belongs to the root" "claude-fixture"
              turn.response.model;
            (match turn.runtime_observation with
             | Some {request_context=Some context; opening_request=Some (Runtime_observation.Client_request first); _} ->
                 check int "root opening uses inclusive input once" 205 first.input_tokens;
                 check (option int) "child cache cannot replace the opening"
                   (Some 5) (Option.bind first.cache (fun c -> c.cache_read_input_tokens));
                 check int "Keeper root occupancy excludes child input and cache" 205
                   context.input_tokens
             | _ -> fail "root request context was dropped")))
;;

(* The heartbeat hands every cycle a batch of settled approvals, empty when
   none settled. An empty batch resumes nothing, so a cycle over an empty
   conversation starts a clean writer record. *)
let test_a_first_cycle_starts_a_clean_writer_record () =
  let session ~base_path ~keeper_name =
    let config = Workspace.default_config base_path in
    match Keeper_meta_store.read_meta config keeper_name with
    | Ok (Some meta) ->
      Keeper_context_core.create_session
        ~session_id:
          (Keeper_id.Trace_id.to_string meta.Keeper_meta_contract.runtime.trace_id)
        ~base_dir:(Keeper_types_support.session_base_dir_ config)
    | Ok None -> fail "the Keeper meta is gone"
    | Error detail -> fail detail
  in
  run_refused_autonomous_cycle
    ~seed:(fun ~base_path ~keeper_name ->
      match
        Keeper_context_core.save_agent_core_checkpoint_classified
          ~keeper_name
          ~session:(session ~base_path ~keeper_name)
          ~agent_name:keeper_name
          ~ctx:(Keeper_context_core.create ~eio:true ~system_prompt:"No turn ran yet.")
      with
      | Ok (_ : Agent_core.Checkpoint.t * Keeper_checkpoint_store.save_agent_core_outcome) ->
        ()
      | Error error ->
        fail
          (Keeper_context_core.checkpoint_write_error_to_string
             ~persistence_error_to_string:Fun.id
             error))
    [ Emit (rate_limit_event ~status:"rejected" (an_hour_from_now ())); Emit quota_result ]
    (fun ~base_path ~keeper_name cycle ->
       (match cycle with
        | Ok (Keeper_unified_turn.Turn_rested _) -> ()
        | Ok _ -> fail "the refused cycle did not rest"
        | Error failure ->
          fail (Agent_core.Error.to_string failure.Keeper_unified_turn.error));
       match
         Keeper_session_record.read_lines (Keeper_session_record.place ~base_path ~keeper_name)
       with
       | Ok ((_, Ok Keeper_session_record.Started) :: _) -> ()
       | Ok _ -> fail "the first cycle did not start a clean writer record"
       | Error detail -> fail detail)
;;

(* A turn of the conversation a clear has ended. *)
let ended_turn absolute_turn = Ids.Turn_ref.make ~trace_id:"trace-before-the-clear" ~absolute_turn

let nowhere = Keeper_continuation_channel.unrouted "fixture"

let a_settled_approval ~config:(_ : Workspace.config) ~meta:(_ : Keeper_meta_contract.keeper_meta) =
  ( []
  , Keeper_hitl_resolution_batch.singleton
      { Keeper_event_queue.approval_id = "asked-in-the-ended-conversation"
      ; decision = Keeper_event_queue.Hitl_approved
      ; channel = nowhere
      } )
;;

let a_finished_fork ~config:(_ : Workspace.config) ~(meta : Keeper_meta_contract.keeper_meta) =
  let completion : Keeper_event_queue.fork_completion =
    { fk_id = String.make 64 'a'; fk_receipt = String.make 64 'b'; fk_channel = nowhere }
  in
  ( [ Keeper_world_observation.pending_board_event_of_fork ~keeper_name:meta.name ~arrived_at:1.
        ~made_in:[ Some (ended_turn 3) ] completion ~pocket:(`Assoc [])
    ]
  , Keeper_hitl_resolution_batch.empty )
;;

let an_answered_question ~config:(_ : Workspace.config) ~(meta : Keeper_meta_contract.keeper_meta) =
  let question =
    Result.get_ok
      (Keeper_ask.question ~question_id:"which-day" ~header:"day" ~prompt:"Which day?"
         ~choices:[] ~mode:Keeper_ask.Single
         ~free_text:(Keeper_ask.Free_text_allowed { hint = None }))
  in
  let ask =
    Result.get_ok
      (Keeper_ask.ask ~ask_id:"ask-1" ~keeper_name:meta.name ~questions:[ question ]
         ~source_turn_ref:(ended_turn 3) ~continuation:nowhere ~asked_at:1. ())
  in
  let answers =
    Result.get_ok
      (Keeper_ask.parse_answers ~ask
         ~submissions:[ question.question_id, Keeper_ask.Wrote "Monday" ])
  in
  ( [ Keeper_world_observation.pending_board_event_of_ask_answer ~meta ~ask ~answers
        ~responder:
          { Keeper_ask.surface = Surface_ref.Dashboard { session_id = None }
          ; actor_id = None
          ; display_name = None
          }
        ~answered_at:2.
    ]
  , Keeper_hitl_resolution_batch.empty )
;;

let a_due_schedule ~config ~(meta : Keeper_meta_contract.keeper_meta) =
  let itself : Schedule_domain.actor =
    { id = meta.name; kind = Schedule_domain.Automated_actor; display_name = None }
  in
  let message = "Look at the build again." in
  let request =
    match
      Schedule_service.create config ~now:1. ~runner_tick_sec:1. ~schedule_id:"look-again"
        ~requested_at:1.
        ~written_in:{ keeper_name = meta.name; turn_ref = Some (ended_turn 3) }
        ~requested_by:itself ~scheduled_by:itself ~due_at:2.
        ~payload:
          (`Assoc
             [ "kind", `String Schedule_supported_kinds.keeper_wake
             ; ( "body"
               , `Assoc [ "keeper_name", `String meta.name; "message", `String message ] )
             ])
        ~source:Schedule_domain.Automated_request ()
    with
    | Ok request -> request
    | Error error -> fail (Schedule_service.service_error_to_string error)
  in
  ( [ Keeper_world_observation.pending_board_event_of_scheduled_wake
        ~post_id:"look-again-occurrence" ~arrived_at:2.
        { occurrence_id = "look-again-occurrence"
        ; schedule_instance_id = request.schedule_instance_id
        ; schedule_id = request.schedule_id
        ; due_at = request.due_at
        ; payload_digest = Schedule_domain.payload_digest request.payload
        ; title = Some "Look again"
        ; message
        ; result_delivery = None
        }
    ]
  , Keeper_hitl_resolution_batch.empty )
;;

let guest_account = "300000000000000003"

(* The guest asks this Keeper for something and no turn answers. *)
let a_guest_asks ~base_path ~keeper_name =
  Keeper_chat_store.append_user_message ~base_dir:base_path ~keeper_name
    ~content:("@" ^ keeper_name ^ " is the build done?")
    ~surface:
      (Surface_ref.Discord
         { guild_id = Some "100000000000000001"
         ; channel_id = "200000000000000002"
         ; channel_name = None
         ; parent_channel_id = None
         ; thread_id = None
         })
    ~speaker:
      { Keeper_chat_store.speaker_id = Some guest_account
      ; speaker_name = None
      ; speaker_authority = Keeper_chat_store.External
      }
    ()
;;

(* The Keeper asks itself for something and no turn answers. *)
let it_asks_itself ~base_path ~keeper_name =
  Keeper_chat_store.append_user_message ~base_dir:base_path ~keeper_name
    ~content:("@" ^ keeper_name ^ " look at the build again")
    ~surface:Surface_ref.Agent
    ~speaker:
      { Keeper_chat_store.speaker_id = Some keeper_name
      ; speaker_name = None
      ; speaker_authority = Keeper_chat_store.Keeper
      }
    ()
;;

(* A guest wrote in a conversation that a clear ended and left nothing of.
   This Keeper's own model wrote each of the texts a turn [takes_up] there,
   after it read the guest, and a line of [chat] is still owed an answer. The
   turn that shows one names the guest again before it builds its prompt, and
   a turn that shows none names nobody. *)
let test_text_of_an_ended_conversation
      ?(chat = fun ~base_path:_ ~keeper_name:_ -> ())
      ~names_the_guest
      takes_up
      ()
  =
  let ok = function
    | Ok value -> value
    | Error detail -> fail detail
  in
  let guest = Outside_text_laws.Discord_account guest_account in
  run_refused_autonomous_cycle
    ~seed:(fun ~base_path ~keeper_name ->
      let place = Keeper_session_record.place ~base_path ~keeper_name in
      Masc_test_deps.start_session_record place;
      ok (Keeper_session_record.enter place [ guest ]);
      chat ~base_path ~keeper_name;
      let chat_end =
        ok (Keeper_chat_store.open_transcript ~base_dir:base_path ~keeper_name)
        |> Option.fold ~none:0 ~some:(fun (transcript : Keeper_chat_store.transcript) ->
          transcript.rows_end)
      in
      Masc_test_deps.clear_session_record place ~next_turn:(ended_turn 4) ~chat_end)
    ~takes_up
    [ Emit (rate_limit_event ~status:"rejected" (an_hour_from_now ())); Emit quota_result ]
    (fun ~base_path ~keeper_name
         (_ : (Keeper_unified_turn.turn_success, Keeper_unified_turn.turn_failure) result) ->
       match
         Keeper_session_record.record (Keeper_session_record.place ~base_path ~keeper_name)
       with
       | Outside_text_laws.Recorded writers ->
         check bool "the guest is on the record" names_the_guest (List.mem guest writers)
       | Outside_text_laws.Unrecorded -> fail "the record did not read")
;;

let suites =
  [ ( "usage scope"
    , [ test_case "result-only usage keeps client-turn scope" `Quick
            test_result_only_usage_keeps_client_turn_scope
      ; test_case "refused turn reports its spend to the Keeper" `Quick
            test_refused_turn_reports_its_spend_to_the_keeper
      ; test_case "real two-request turn routes spend and occupancy apart" `Quick
            test_real_two_request_turn_routes_spend_and_occupancy_apart
      ; test_case "assistant usage without result usage keeps spend unavailable" `Quick
            test_assistant_usage_without_result_usage_keeps_spend_unavailable
      ; test_case "Claude request cache fields are independent" `Quick
            test_request_cache_presence
      ; test_case "child tool metadata does not replace the root observation" `Quick
            test_child_tool_metadata_does_not_replace_root_observation
      ] )
  ; ( "who wrote"
    , [ test_case "a first cycle starts a clean writer record" `Quick
            test_a_first_cycle_starts_a_clean_writer_record
      ; test_case "a turn that takes nothing up names nobody of an ended conversation" `Quick
            (test_text_of_an_ended_conversation ~names_the_guest:false takes_nothing_up)
      ; test_case "a settled approval names the writers of the conversation that asked" `Quick
            (test_text_of_an_ended_conversation ~names_the_guest:true a_settled_approval)
      ; test_case "a finished fork names the writers of the conversation that started it" `Quick
            (test_text_of_an_ended_conversation ~names_the_guest:true a_finished_fork)
      ; test_case "an answered question names the writers of the conversation that asked" `Quick
            (test_text_of_an_ended_conversation ~names_the_guest:true an_answered_question)
      ; test_case "a due schedule names the writers of the conversation that made it" `Quick
            (test_text_of_an_ended_conversation ~names_the_guest:true a_due_schedule)
      ; test_case "a line nobody answered names who wrote it" `Quick
            (test_text_of_an_ended_conversation ~chat:a_guest_asks ~names_the_guest:true
               takes_nothing_up)
      ; test_case "a line the Keeper sent to itself names whom it had read" `Quick
            (test_text_of_an_ended_conversation ~chat:it_asks_itself ~names_the_guest:true
               takes_nothing_up)
      ] )
  ]

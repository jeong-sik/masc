open Alcotest
open Test_keeper_tool_dispatch_runtime_fixture

module KTE = Masc.Keeper_tool_execution

module KTD = Masc.Keeper_tool_descriptor

(* [Masc.Keeper_tool_call_log.read_recent] answers [Error Index_unavailable]
   when the read index cannot be read (audit F397); here the rows are the
   subject, so that failure fails the case. *)
let tool_call_rows ?keeper_name ?n () =
  match Masc.Keeper_tool_call_log.read_recent ?keeper_name ?n () with
  | Ok rows -> rows
  | Error (Masc.Keeper_tool_call_log.Index_unavailable detail) -> Alcotest.fail detail

module Workspace = Masc.Workspace
module Publication_availability =
  Masc.Keeper_publication_recovery_availability
module Recovery_test = Fs_compat_test_support.Publication_recovery_for_testing
module Capability_write_test = Fs_compat_test_support.Capability_write_for_testing

let check_publication_write_rejected label result =
  check string (label ^ " outcome") "failure" (outcome_label result.KTE.disposition);
  (match result.disposition with
   | Tool_result.Failed Tool_result.Runtime_failure -> ()
   | Tool_result.Failed failure_class ->
     failf
       "%s wrong failure class: %s"
       label
       (Tool_result.tool_failure_class_to_string failure_class)
   | Tool_result.Completed () -> fail (label ^ " unexpectedly succeeded")
   | Tool_result.Deferred () -> fail (label ^ " unexpectedly deferred"));
  check string
    (label ^ " concise message")
    "publication recovery registry is still initializing"
    result.raw_output;
  let json =
    match result.data with
    | Some data -> data
    | None -> fail (label ^ " omitted typed failure data")
  in
  check string
    (label ^ " typed error")
    "publication_recovery_unavailable"
    Yojson.Safe.Util.(member "error" json |> to_string);
  check string
    (label ^ " exact state")
    "initializing"
    Yojson.Safe.Util.(member "state" json |> to_string);
  check string
    (label ^ " stable category")
    "registry_initializing"
    Yojson.Safe.Util.(member "category" json |> to_string);
  check bool
    (label ^ " write not executed")
    false
    Yojson.Safe.Util.(member "write_executed" json |> to_bool);
  check bool
    (label ^ " keeper remains active")
    true
    Yojson.Safe.Util.(member "keeper_active" json |> to_bool)
;;

let check_publication_recovery_failure
      ~label
      ~expected_message
      ~state
      ~category
      ~sentinels
      ~target
      result
  =
  check string (label ^ " outcome") "failure" (outcome_label result.KTE.disposition);
  (match result.disposition with
   | Tool_result.Failed Tool_result.Runtime_failure -> ()
   | Tool_result.Failed failure_class ->
     failf
       "%s returned wrong failure class: %s"
       label
       (Tool_result.tool_failure_class_to_string failure_class)
   | Tool_result.Completed () -> fail (label ^ " unexpectedly wrote a file")
   | Tool_result.Deferred () -> fail (label ^ " unexpectedly deferred"));
  check string (label ^ " stable message") expected_message result.raw_output;
  let data =
    match result.data with
    | Some data -> data
    | None -> fail (label ^ " omitted typed failure data")
  in
  check string
    (label ^ " typed error")
    "publication_recovery_unavailable"
    Yojson.Safe.Util.(member "error" data |> to_string);
  check string
    (label ^ " data failure class")
    "runtime_failure"
    Yojson.Safe.Util.(member "failure_class" data |> to_string);
  check string
    (label ^ " state")
    state
    Yojson.Safe.Util.(member "state" data |> to_string);
  check string
    (label ^ " category")
    category
    Yojson.Safe.Util.(member "category" data |> to_string);
  check bool
    (label ^ " write not executed")
    false
    Yojson.Safe.Util.(member "write_executed" data |> to_bool);
  check bool
    (label ^ " keeper remains active")
    true
    Yojson.Safe.Util.(member "keeper_active" data |> to_bool);
  let public_output = result.raw_output ^ Yojson.Safe.to_string data in
  List.iter
    (fun (sentinel_label, sentinel) ->
       check bool
         (label ^ " " ^ sentinel_label ^ " is absent from tool output")
         false
         (String_util.contains_substring public_output sentinel))
    sentinels;
  check bool (label ^ " created no file") false (Sys.file_exists target)
;;

let test_initializing_recovery_isolates_only_publication_writes () =
  with_exec_fixture
    ~require_sandbox:true
    ~always_allow:true
    "keeper_tool_dispatch_recovery_initializing"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work ->
       let provider_reads = Atomic.make 0 in
       let publication_recovery =
         { Publication_availability.provider =
             (fun () ->
                Atomic.incr provider_reads;
                Publication_availability.Initializing)
         ; keeper_name = meta.name
         }
       in
       let existing_path = playground_file ~config ~meta "existing.txt" in
       let untouched = "original bytes" in
       write_file existing_path untouched;
       let execute ~name ~input =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name
           ~input
           ()
       in
       (* [mode] belongs to the handler-shape Write input, which only the
          descriptor entry accepts; a model-name call takes the Write schema. *)
       let write_descriptor =
         match KTD.find_public "Write" with
         | Some descriptor -> descriptor
         | None -> fail "Write descriptor missing"
       in
       let execute_write_handler_input ~input =
         execute_descriptor_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~descriptor:write_descriptor
           ~input
           ()
       in
       let lane_result = execute ~name:"keeper_lane_status" ~input:(`Assoc []) in
       check string
         "non-file tool continues"
         "success"
         (outcome_label lane_result.disposition);
       let read_result =
         execute
           ~name:"Read"
           ~input:(`Assoc [ "file_path", `String existing_path ])
       in
       check string
         "read continues"
         "success"
         (outcome_label read_result.disposition);
       check int
         "non-file and read-only tools perform no recovery acquisition"
         0
         (Atomic.get provider_reads);
       let append_existing =
         execute_write_handler_input
           ~input:
             (`Assoc
                [ "path", `String existing_path
                ; "mode", `String "append"
                ; "content", `String " + appended"
                ])
       in
       check string
         "append to an existing file remains recovery-independent"
         "success"
         (outcome_label append_existing.disposition);
       check string
         "append publishes exact bytes while recovery initializes"
         (untouched ^ " + appended")
         (read_file existing_path);
       let append_created_path =
         playground_file ~config ~meta "append-created.txt"
       in
       let append_created =
         execute_write_handler_input
           ~input:
             (`Assoc
                [ "path", `String append_created_path
                ; "mode", `String "append"
                ; "content", `String "created by append"
                ])
       in
       check_publication_write_rejected "append-create" append_created;
       check bool "append-create publishes nothing without recovery" false
         (Sys.file_exists append_created_path);
       check int
         "only append-create acquires publication recovery"
         1
         (Atomic.get provider_reads);
       let still_live = execute ~name:"keeper_lane_status" ~input:(`Assoc []) in
       check string "non-publication tools continue after create refusal" "success"
         (outcome_label still_live.disposition);
       let invalid_write =
         execute
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String ""
                ; "content", `String "must not be published"
                ])
       in
       check string
         "invalid Write is rejected"
         "failure"
         (outcome_label invalid_write.disposition);
       check int "invalid Write performs no additional recovery acquisition" 1
         (Atomic.get provider_reads);
       let write_path = playground_file ~config ~meta "must-not-exist.txt" in
       let write_result =
         execute
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String write_path
                ; "content", `String "must not be published"
                ])
       in
       check_publication_write_rejected "Write" write_result;
       check int "Write reads provider exactly once" 2 (Atomic.get provider_reads);
       check bool "Write created no file" false (Sys.file_exists write_path);
       let edit_result =
         execute
           ~name:"Edit"
           ~input:
             (`Assoc
                [ "file_path", `String existing_path
                ; "old_string", `String (untouched ^ " + appended")
                ; "new_string", `String "mutated"
                ])
       in
       check_publication_write_rejected "Edit" edit_result;
       check int "Edit reads provider exactly once" 3 (Atomic.get provider_reads);
       check string "Edit preserved exact bytes" (untouched ^ " + appended")
         (read_file existing_path))
;;

let test_identical_keeper_invocations_join_across_production_boundaries () =
  with_exec_fixture
    ~bind_eio_context:true
    "keeper_tool_observation_exact_invocation"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let net =
         match Eio_context.get_net_opt () with
         | Some net -> net
         | None -> fail "test Eio net missing"
       in
       Masc.Keeper_tool_call_log.reset_for_testing ();
       Masc.Keeper_execution_join.For_testing.clear ();
       Masc.Keeper_tool_call_log.init ~base_path:config.base_path ();
       Masc.Keeper_chat_store.append_user_message
         ~base_dir:config.base_path
         ~keeper_name:meta.name
         ~content:
           (String.make
              (Masc.Tool_bridge.default_externalize_threshold_bytes + 1)
              'x')
         ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
         ();
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       Fun.protect
         ~finally:(fun () ->
           Masc.Keeper_execution_join.For_testing.clear ();
           Masc.Keeper_tool_call_log.reset_for_testing ();
           bundle.cleanup ())
         (fun () ->
            let trace_id = "keeper-tool-observation-exact-invocation" in
            let turn_ctx_cell = Masc.Keeper_tool_call_log.create_turn_ctx_cell () in
            Masc.Keeper_tool_call_log.set_turn_context
              ~cell:turn_ctx_cell
              ~agent_name:meta.name
              ~trace_id
              ~turn:0
              ~keeper_turn_id:1
              ();
            let callback_saw_committed_row = ref true in
            let ready_callbacks : (string * int * int * string) list ref = ref [] in
            let hooks =
              Masc.Keeper_hooks_agent_core.make_hooks
                ~config
                ~meta_ref:(ref meta)
                ~turn_ctx_cell
                ~trace_id
                ~keeper_turn_id:1
                ~on_tool_result_ready:
                  (fun ~tool_call_id ~turn ~planned_index ~execution_id ~is_error:_ ->
                     let execution_id = Ids.Execution_id.to_string execution_id in
                     let committed =
                       tool_call_rows
                         ~keeper_name:meta.name
                         ~n:8
                         ()
                       |> List.exists (function
                         | `Assoc fields ->
                           (match List.assoc_opt "execution_id" fields with
                            | Some (`String stored) -> String.equal stored execution_id
                            | _ -> false)
                         | _ -> false)
                     in
                     if not committed then callback_saw_committed_row := false;
                     ready_callbacks :=
                       (tool_call_id, turn, planned_index, execution_id)
                       :: !ready_callbacks)
                ()
            in
            let event_bus = Agent_core.Event_bus.create () in
            let subscription =
              Agent_core.Event_bus.subscribe
                ~config:
                  (Agent_core.Event_bus.subscription_config
                     ~capacity:8
                     ~overflow:Agent_core.Event_bus.Drop_oldest
                   |> Result.get_ok)
                event_bus
            in
            let agent =
              Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
                ~net
                ~config:
                  { (Agent_core.Types.default_config ~model:"test-model") with
                    name = meta.name
                  }
                ~tools:bundle.tools
                ~options:{ Agent_core.Agent.default_options with hooks }
                ()
            in
            let execute_identical_occurrence () =
              let options = Agent_core.Agent.options agent in
              match
                Agent_core.Agent_tools.execute_tools
                  ~context:(Agent_core.Agent.context agent)
                  ~tools:
                    (Agent_core.Tool_set.to_list (Agent_core.Agent.tools agent))
                  ~hooks:options.hooks
                  ?tool_approval:options.tool_approval
                  ~event_bus:(Some event_bus)
                  ~tracer:options.tracer
                  ~agent_name:meta.name
                  ~turn_count:0
                  ~usage:(Agent_core.Agent.state agent).usage
                  [ Llm_provider.Types.ToolUse
                      { id = ""
                      ; name = "keeper_surface_read"
                      ; input =
                          `Assoc
                            [ "surface", `String "dashboard"
                            ; "limit", `Int 1
                            ]
                      }
                  ]
              with
              | Ok
                  { Agent_core.Agent_tools.completed_results = [ result ]
                  ; completion = Agent_core.Agent_tools.Continue_after_batch
                  } ->
                result
              | Ok _ -> fail "identical Keeper invocation returned an unexpected report"
              | Error _ -> fail "identical Keeper invocation failed"
            in
            (* Both calls deliberately have the same provider id, turn, planned
               index, tool and input. Their heap identity is the only occurrence
               discriminator, and neither completion is bridged until both hooks
               have registered their joins. *)
            let first = execute_identical_occurrence () in
            let second = execute_identical_occurrence () in
            check bool
              "production dispatch creates distinct invocation objects"
              false
              (first.invocation == second.invocation);
            check string
              "provider ids are structurally identical"
              (Agent_core.Tool_contract.Invocation.tool_use_id first.invocation)
              (Agent_core.Tool_contract.Invocation.tool_use_id second.invocation);
            check int
              "turns are structurally identical"
              (Agent_core.Tool_contract.Invocation.turn first.invocation)
              (Agent_core.Tool_contract.Invocation.turn second.invocation);
            check int
              "planned indices are structurally identical"
              (Agent_core.Tool_contract.Invocation.planned_index first.invocation)
              (Agent_core.Tool_contract.Invocation.planned_index second.invocation);
            check bool
              "schedules are structurally identical"
              true
              (Agent_core.Tool_contract.Invocation.schedule first.invocation
               = Agent_core.Tool_contract.Invocation.schedule second.invocation);
            check bool
              "completion contracts are structurally identical"
              true
              (Agent_core.Tool_contract.Invocation.completion first.invocation
               = Agent_core.Tool_contract.Invocation.completion second.invocation);
            let original_result_bytes =
              List.map
                (fun (result : Agent_core.Agent_tools.tool_execution_result) ->
                   match Tool_output.decode_from_agent_core result.content with
                   | Tool_output.Decoded reference ->
                     let original =
                       fetch_artifact_exn
                         ~base_path:config.base_path
                         reference
                     in
                     check bool
                       "externalized result is smaller than its original payload"
                       true
                       (String.length result.content < String.length original);
                     String.length original
                   | Tool_output.Not_marker ->
                     fail "production Keeper result was not externalized"
                   | Tool_output.Invalid_marker { detail } ->
                     failf "production Keeper result has invalid marker: %s" detail)
                [ first; second ]
            in
            let expected_original_bytes =
              match original_result_bytes with
              | [ first_bytes; second_bytes ] ->
                check int
                  "identical reads externalize the same original byte count"
                  first_bytes
                  second_bytes;
                first_bytes
              | _ -> fail "expected original byte counts for two Keeper results"
            in
            let completion_json =
              Agent_core.Event_bus.drain subscription
              |> List.filter_map (fun (event : Agent_core.Event_bus.event) ->
                match event.payload with
                | Agent_core.Event_bus.ToolCompleted _ ->
                  Masc.Keeper_event_bridge.native_event_to_json event
                | _ -> None)
            in
            check int
              "both production completions reach the bridge"
              2
              (List.length completion_json);
            let string_member key = function
              | `Assoc fields ->
                (match List.assoc_opt key fields with
                 | Some (`String value) -> Some value
                 | _ -> None)
              | _ -> None
            in
            let event_execution_ids =
              List.map
                (fun json ->
                   match
                     Option.bind
                       (match json with
                        | `Assoc fields -> List.assoc_opt "payload" fields
                        | _ -> None)
                       (string_member "execution_id")
                   with
                   | Some execution_id -> execution_id
                   | None -> fail "bridged Keeper completion has no execution_id")
                completion_json
            in
            check int
              "each occurrence keeps a distinct execution id"
              2
              (List.length (List.sort_uniq String.compare event_execution_ids));
            let log_rows =
              tool_call_rows
                ~keeper_name:meta.name
                ~n:2
                ()
            in
            check int "both calls reach the durable tool log" 2 (List.length log_rows);
            let log_execution_ids =
              List.map
                (fun row ->
                   match string_member "execution_id" row with
                   | Some execution_id -> execution_id
                   | None -> fail "durable Keeper tool row has no execution_id")
                log_rows
            in
            let ready_callbacks = List.rev !ready_callbacks in
            check bool
              "result-ready callbacks observe their committed rows"
              true
              !callback_saw_committed_row;
            check int
              "one result-ready callback per execution"
              2
              (List.length ready_callbacks);
            List.iter
              (fun (tool_call_id, turn, planned_index, _) ->
                 check string "callback preserves opaque provider id" "" tool_call_id;
                 check int "callback preserves Agent Core turn" 0 turn;
                 check int "callback preserves planned index" 0 planned_index)
              ready_callbacks;
            let callback_execution_ids =
              List.map (fun (_, _, _, execution_id) -> execution_id) ready_callbacks
            in
            check
              (list string)
              "callback and durable-log joins agree"
              (List.sort String.compare log_execution_ids)
              (List.sort String.compare callback_execution_ids);
            check
              (list string)
              "event and durable-log joins agree"
              (List.sort String.compare log_execution_ids)
              (List.sort String.compare event_execution_ids);
            List.iter
              (fun row ->
                 match row with
                 | `Assoc fields ->
                   (match List.assoc_opt "result_bytes" fields with
                    | Some (`Int bytes) ->
                      check int
                        "handler original-byte observation reaches durable row"
                        expected_original_bytes
                        bytes
                    | _ -> fail "durable Keeper tool row has no result_bytes")
                 | _ -> fail "durable Keeper tool row is not an object")
              log_rows;
            check int
              "post hooks consume both handler observations"
              0
              (Masc.Keeper_tool_call_log.pending_truncation_count_for_testing ());
            check int
              "bridge consumes both exact joins"
              0
              (Masc.Keeper_execution_join.For_testing.size ())))
;;

let test_manual_gate_does_not_defer_internal_memory_write () =
  with_exec_fixture
    "keeper_tool_dispatch_manual_memory_write_no_gate"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail ("failed to select Manual Gate mode: " ^ detail));
       let keepers_dir =
         Config_dir_resolver.keepers_dir_for_base_path
           ~base_path:config.base_path
       in
       let result =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"keeper_memory_write"
           ~input:
             (`Assoc
                [ "title", `String "internal memory"
                ; "content", `String "persists without external Gate approval"
                ])
           ()
       in
       check string
         "Manual Gate memory write outcome"
         "success"
         (outcome_label result.KTE.disposition);
       (match
          Masc.Keeper_memory_os_current.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name
        with
        | Ok (Some { facts = [ fact ]; _ }) ->
          check string "internal write commits the exact claim"
            "**internal memory** persists without external Gate approval" fact.claim
        | Ok (Some { facts; _ }) -> failf "expected one current fact, got %d" (List.length facts)
        | Ok None -> fail "internal memory write committed no snapshot"
        | Error detail -> fail detail);
       (match
          Masc.Keeper_approval_queue.list_pending_entries_for_workspace
            ~base_path:config.base_path
        with
        | Ok [] -> ()
        | Ok entries ->
          failf
            "internal memory write unexpectedly created %d Gate approvals"
            (List.length entries)
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)))
;;

let test_publication_initialization_crash_is_redacted () =
  let exception Sensitive_initialization_crash of string in
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_recovery_crash_redaction"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work ->
       let sensitive = "private-publication-bootstrap-cause" in
       let exception_ = Sensitive_initialization_crash sensitive in
       let backtrace = Printexc.get_callstack 32 in
       let publication_recovery =
         { Publication_availability.provider =
             Publication_availability.constant
               (Publication_availability.Initialization_crashed
                  (exception_, backtrace))
         ; keeper_name = meta.name
         }
       in
       let path = playground_file ~config ~meta "crash-must-not-write.txt" in
       let result =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String path
                ; "content", `String "must not be published"
                ])
           ()
       in
       (match result.disposition with
        | Tool_result.Failed Tool_result.Runtime_failure -> ()
        | Tool_result.Failed failure_class ->
          failf
            "crashed initialization returned wrong failure class: %s"
            (Tool_result.tool_failure_class_to_string failure_class)
        | Tool_result.Completed () -> fail "crashed initialization unexpectedly wrote a file"
        | Tool_result.Deferred () -> fail "crashed initialization unexpectedly deferred");
       check string
         "crash message is concise and redacted"
         "publication recovery registry initialization crashed"
         result.raw_output;
       let data =
         match result.data with
         | Some data -> data
         | None -> fail "crashed initialization omitted typed failure data"
       in
       check
         (testable Yojson.Safe.pp Yojson.Safe.equal)
         "crash data contains only the public typed projection"
         (`Assoc
            [ "error", `String "publication_recovery_unavailable"
            ; "failure_class", `String "runtime_failure"
            ; "state", `String "initialization_crashed"
            ; "category", `String "registry_initialization_crashed"
            ; ( "detail"
              , `String "publication recovery registry initialization crashed" )
            ; "write_executed", `Bool false
            ; "keeper_active", `Bool true
            ])
         data;
       let rendered_data = Yojson.Safe.to_string data in
       let exception_text = Printexc.to_string exception_ in
       let backtrace_text = Printexc.raw_backtrace_to_string backtrace in
       check bool
         "exception payload is absent from message"
         false
         (String_util.contains_substring result.raw_output exception_text);
       check bool
         "exception payload is absent from data"
         false
         (String_util.contains_substring rendered_data exception_text);
       if backtrace_text <> ""
       then (
         check bool
           "backtrace is absent from message"
           false
           (String_util.contains_substring result.raw_output backtrace_text);
         check bool
           "backtrace is absent from data"
           false
           (String_util.contains_substring rendered_data backtrace_text));
       check bool "crashed initialization created no file" false
         (Sys.file_exists path))
;;

let test_publication_reconciliation_evidence_is_redacted () =
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_recovery_evidence_redaction"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let registry =
         match publication_recovery.provider () with
         | Publication_availability.Available registry -> registry
         | Publication_availability.Initializing
         | Publication_availability.Registry_unavailable _
         | Publication_availability.Initialization_crashed _
         | Publication_availability.Non_runtime ->
           fail "fixture did not provide its exact recovery registry"
       in
       let fs =
         match Fs_compat.get_fs_opt () with
         | Some fs -> fs
         | None -> fail "fixture did not install its Eio filesystem"
       in
       let workspace_stat =
         Eio.Path.stat ~follow:true Eio.Path.(fs / config.base_path)
       in
       let operation_id_text = "c3f1589a-e8d4-4a91-aad2-5b6bc54528a7" in
       let operation_id =
         match Uuidm.of_string operation_id_text with
         | Some operation_id -> operation_id
         | None -> fail "test operation ID is not a UUID"
       in
       let allowed_root_sentinel =
         Filename.concat config.base_path "private-allowed-root-path-sentinel"
       in
       (match
          Recovery_test.seed_prepared
            ~registry:(registry)
            ~owner:meta.name
            ~operation_id
            ~allowed_root_path:allowed_root_sentinel
            ~allowed_root_device:workspace_stat.dev
            ~allowed_root_inode:workspace_stat.ino
            ~parent_components:[]
            ~parent_device:workspace_stat.dev
            ~parent_inode:workspace_stat.ino
            ~target_leaf:"redaction-target.txt"
            ~permissions:0o600
        with
        | Ok () -> ()
       | Error error ->
          fail (Recovery_test.fixture_error_to_string error));
       (match
          Recovery_test.write_raw_record
            ~registry:(registry)
            ~owner:meta.name
            ~area:Recovery_test.Forensic
            ~record_name:operation_id_text
            ~raw:"{not-the-derived-forensic-record"
        with
        | Ok () -> ()
        | Error error ->
          fail (Recovery_test.fixture_error_to_string error));
       let target = playground_file ~config ~meta "must-not-write.txt" in
       let result =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String target
                ; "content", `String "must not be published"
                ])
           ()
       in
       check_publication_recovery_failure
         ~label:"blocked recovery"
         ~expected_message:
           "publication recovery lane is blocked by reconciliation"
         ~state:"lane_unavailable"
         ~category:"lane_reconciliation_blocked"
         ~sentinels:
           [ "allowed-root path", allowed_root_sentinel
           ; "operation ID", operation_id_text
           ]
         ~target
         result)
;;

let test_publication_registry_evidence_is_redacted () =
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_registry_evidence_redaction"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work ->
       let fs =
         match Fs_compat.get_fs_opt () with
         | Some fs -> fs
         | None -> fail "fixture did not install its Eio filesystem"
       in
       let registry_path_sentinel =
         Filename.concat
           config.base_path
           "private-registry-exception-path-sentinel"
       in
       let registry_error =
         Eio.Switch.run @@ fun sw ->
         match
           Fs_compat.Publication_recovery.open_registry
             ~sw
             ~fs
             ~registry_root:Eio.Path.(fs / registry_path_sentinel)
         with
         | Error error -> error
         | Ok _ -> fail "missing registry root unexpectedly opened"
       in
       let publication_recovery =
         { Publication_availability.provider =
             Publication_availability.constant
               (Publication_availability.Registry_unavailable registry_error)
         ; keeper_name = meta.name
         }
       in
       let target = playground_file ~config ~meta "registry-must-not-write.txt" in
       let result =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String target
                ; "content", `String "must not be published"
                ])
           ()
       in
       check_publication_recovery_failure
         ~label:"unavailable registry"
         ~expected_message:"publication recovery registry is unavailable"
         ~state:"registry_unavailable"
         ~category:"registry_unavailable"
         ~sentinels:[ "registry path evidence", registry_path_sentinel ]
         ~target
         result)
;;

let test_publication_write_rereads_live_provider_after_initialization () =
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_recovery_transition"
    (fun ~config ~meta ~publication_recovery:fixture_recovery ~ctx_work ->
       let registry =
         match fixture_recovery.provider () with
         | Publication_availability.Available registry -> registry
         | Publication_availability.Initializing
         | Publication_availability.Registry_unavailable _
         | Publication_availability.Initialization_crashed _
         | Publication_availability.Non_runtime ->
           fail "fixture did not provide its exact recovery registry"
       in
       let state = Atomic.make Publication_availability.Initializing in
       let provider_reads = Atomic.make 0 in
       let publication_recovery =
         { Publication_availability.provider =
             (fun () ->
                Atomic.incr provider_reads;
                Atomic.get state)
         ; keeper_name = meta.name
         }
       in
       let path = playground_file ~config ~meta "after-initialization.txt" in
       let execute () =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String path
                ; "content", `String "available"
                ])
           ()
       in
       let initializing = execute () in
       check_publication_write_rejected "initializing Write" initializing;
       check bool "initializing Write created no file" false (Sys.file_exists path);
       Atomic.set state (Publication_availability.Available registry);
       let available = execute () in
       check string
         "next Write uses available provider"
         "success"
         (outcome_label available.disposition);
       check string "next Write published exact bytes" "available" (read_file path);
       check int "provider was reread once for each Write" 2
         (Atomic.get provider_reads);
       let edit =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Edit"
           ~input:
             (`Assoc
                [ "file_path", `String path
                ; "old_string", `String "available"
                ; "new_string", `String "edited"
                ])
           ()
       in
       check string
         "next Edit uses available provider"
         "success"
         (outcome_label edit.disposition);
       check string "next Edit published exact bytes" "edited" (read_file path);
       check int "Edit performs exactly one additional provider read" 3
         (Atomic.get provider_reads))
;;

let test_publication_write_cancellation_releases_exact_lane () =
  let exception Cancel_write in
  let dir = temp_dir "keeper_tool_dispatch_recovery_cancel" in
  let registry_dir = Filename.concat dir "recovery" in
  let workspace_dir = Filename.concat dir "workspace" in
  Unix.mkdir registry_dir 0o755;
  Unix.mkdir workspace_dir 0o755;
  let target_path = Filename.concat workspace_dir "target.txt" in
  write_file target_path "old";
  Fun.protect
    ~finally:(fun () -> cleanup_dir dir)
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Eio.Switch.run @@ fun sw ->
       let fs = Eio.Stdenv.fs env in
       let registry_root = Eio.Path.(fs / registry_dir) in
       let registry =
         match
           Fs_compat.Publication_recovery.open_registry
             ~sw
             ~fs
             ~registry_root
         with
         | Ok registry -> registry
         | Error error ->
           fail
             (Fs_compat.Publication_recovery.registry_error_to_string error)
       in
       (match Fs_compat.Publication_recovery.discover_owners registry with
        | Ok [] -> ()
        | Ok _ -> fail "fresh recovery registry contained an owner"
        | Error error ->
          fail
            (Fs_compat.Publication_recovery.discovery_error_to_string
               error));
       let keeper_name = "publication-write-cancel" in
       let provider_reads = Atomic.make 0 in
       let publication_recovery =
         { Publication_availability.provider =
             (fun () ->
                Atomic.incr provider_reads;
                Publication_availability.Available registry)
         ; keeper_name
         }
       in
       let parent = Eio.Path.(fs / workspace_dir) in
       let parent_stat = Eio.Path.stat ~follow:true parent in
       let recovery_target =
         match
           Fs_compat.capability_publication_target
             ~allowed_root_path:workspace_dir
             ~allowed_root_device:parent_stat.dev
             ~allowed_root_inode:parent_stat.ino
             ~parent_components:[]
             ~target_leaf:"target.txt"
             ~permissions:0o644
         with
         | Ok target -> target
         | Error error ->
           fail
             (Fs_compat.capability_publication_target_error_to_string error)
       in
       let cancellation_hook_observed = Atomic.make false in
       (match
          Publication_availability.with_access
            publication_recovery
            (fun publication_recovery_access ->
               Eio.Cancel.sub (fun cancellation_context ->
                 Capability_write_test.replace_capability_file
                   ~before_stage:(function
                     | Fs_compat.Acquire_mutation_lease ->
                       Atomic.set cancellation_hook_observed true;
                       Eio.Cancel.cancel cancellation_context Cancel_write;
                       Eio.Fiber.check ()
                     | _ -> ())
                   ~recovery:publication_recovery_access
                   ~parent
                   ~target:recovery_target
                   "cancelled"))
        with
        | exception Eio.Cancel.Cancelled Cancel_write ->
          ()
        | exception exn ->
          fail ("wrong cancellation evidence: " ^ Printexc.to_string exn)
        | Error unavailable ->
          fail
            (Publication_availability.unavailable_to_string unavailable)
        | Ok
            (Fs_compat.Publication_recovery.Lane_released
              (Error error)) ->
          fail (Fs_compat.capability_write_error_to_string error)
        | Ok
            (Fs_compat.Publication_recovery.Lane_released (Ok ()))
        | Ok (Fs_compat.Publication_recovery.Lane_release_failed _) ->
          fail "cancelled publication write returned normally");
       check bool "cancellation occurred inside the real store borrow" true
         (Atomic.get cancellation_hook_observed);
       check int "cancelled write reads provider exactly once" 1
         (Atomic.get provider_reads);
       check string "cancelled write preserves target" "old" (read_file target_path);
       (match
          Publication_availability.with_access
            publication_recovery
            (fun publication_recovery_access ->
               Fs_compat.replace_capability_file
                 ~recovery:publication_recovery_access
                 ~parent
                 ~target:recovery_target
                 "recovered")
        with
        | Ok
            (Fs_compat.Publication_recovery.Lane_released (Ok ())) ->
          ()
        | Ok
            (Fs_compat.Publication_recovery.Lane_released
              (Error error)) ->
          fail (Fs_compat.capability_write_error_to_string error)
        | Ok (Fs_compat.Publication_recovery.Lane_release_failed _) ->
          fail "successful publication failed to release its lane"
        | Error unavailable ->
          fail
            (Publication_availability.unavailable_to_string unavailable));
       check int "next write reacquires the same owner exactly once" 2
         (Atomic.get provider_reads);
       check string "next write succeeds after cancellation cleanup" "recovered"
         (read_file target_path))
;;

let test_real_publication_release_failure_preserves_effect_truth () =
  let exception Injected_release_failure of string in
  let exception Injected_write_failure of string in
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_release_failure_effect_truth"
    (fun ~config ~meta ~publication_recovery:fixture_recovery ~ctx_work ->
       let registry =
         match fixture_recovery.provider () with
         | Publication_availability.Available registry -> registry
         | Publication_availability.Initializing
         | Publication_availability.Registry_unavailable _
         | Publication_availability.Initialization_crashed _
         | Publication_availability.Non_runtime ->
           fail "fixture did not provide its exact recovery registry"
       in
       let provider_reads = Atomic.make 0 in
       let publication_recovery =
         { Publication_availability.provider =
             (fun () ->
                Atomic.incr provider_reads;
                Publication_availability.Available registry)
         ; keeper_name = meta.name
         }
       in
       let target = playground_file ~config ~meta "release-effect.txt" in
       let execute_at target content =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String target
                ; "content", `String content
                ])
           ()
       in
       let execute content = execute_at target content in
       let warmup = execute "warmup" in
       check string "warmup Write succeeds" "success"
         (outcome_label warmup.disposition);
       let release_fault =
         match
           Recovery_test.lane_scope_release_fault
             ~owner:meta.name
             ~exception_:
               (Injected_release_failure
                  "private-release-failure-evidence")
         with
         | Ok fault -> fault
         | Error error ->
           fail (Recovery_test.validation_error_to_string error)
       in
       let committed =
         Recovery_test.with_lane_scope_release_fault release_fault (fun () ->
           execute "committed")
       in
       (match committed.disposition with
        | Tool_result.Failed Tool_result.Runtime_failure -> ()
        | Tool_result.Failed failure_class ->
          failf
            "cleanup failure received wrong class: %s"
            (Tool_result.tool_failure_class_to_string failure_class)
        | Tool_result.Completed () -> fail "cleanup failure was reported as success"
        | Tool_result.Deferred () -> fail "cleanup failure was reported as deferred");
       check string
         "committed effect and cleanup failure are both explicit"
         "filesystem publication committed, but publication recovery lane cleanup failed"
         committed.raw_output;
       let committed_data =
         match committed.data with
         | Some data -> data
         | None -> fail "cleanup failure omitted typed data"
       in
       check
         (testable Yojson.Safe.pp Yojson.Safe.equal)
         "committed cleanup failure has the exact typed public projection"
         (`Assoc
            [ "error", `String "publication_recovery_cleanup_failed"
            ; "failure_class", `String "runtime_failure"
            ; "state", `String "lane_release_failed"
            ; ( "detail"
              , `String
                  "publication recovery lane cleanup failed after the publication callback returned" )
            ; "write_executed", `Bool true
            ; "keeper_active", `Bool true
            ; ( "publication_result"
              , `Assoc [ "outcome", `String "success" ] )
            ])
         committed_data;
       check string "committed bytes reached the real target" "committed"
         (read_file target);
       let recovered = execute "recovered" in
       check string "same Keeper lane recovers on the next Write" "success"
         (outcome_label recovered.disposition);
       check string "recovered Write publishes exact bytes" "recovered"
         (read_file target);
       let write_fault =
         Recovery_test.replace_dispatch_fault
           ~stage:Recovery_test.Before_parent_sync
           ~exception_:
             (Injected_write_failure "private-write-failure-evidence")
       in
       let failed_after_replace =
         Recovery_test.with_lane_scope_release_fault release_fault (fun () ->
           Recovery_test.with_replace_dispatch_fault write_fault (fun () ->
             execute "replaced-before-failure"))
       in
       (match failed_after_replace.disposition with
        | Tool_result.Failed Tool_result.Runtime_failure -> ()
        | Tool_result.Failed failure_class ->
          failf
            "post-replace cleanup failure received wrong class: %s"
            (Tool_result.tool_failure_class_to_string failure_class)
        | Tool_result.Completed () -> fail "post-replace cleanup failure was reported as success"
        | Tool_result.Deferred () -> fail "post-replace cleanup failure was reported as deferred");
       check string
         "post-replace callback and cleanup failures remain explicit"
         "filesystem publication produced an observable filesystem effect before the publication callback and recovery lane cleanup both failed"
         failed_after_replace.raw_output;
       let failed_after_replace_data =
         match failed_after_replace.data with
         | Some data -> data
         | None -> fail "post-replace cleanup failure omitted typed data"
       in
       check
         (testable Yojson.Safe.pp Yojson.Safe.equal)
         "post-replace cleanup failure preserves exact typed effect truth"
         (`Assoc
            [ "error", `String "publication_recovery_cleanup_failed"
            ; "failure_class", `String "runtime_failure"
            ; "state", `String "lane_release_failed"
            ; ( "detail"
              , `String
                  "publication recovery lane cleanup failed after the publication callback returned" )
            ; "write_executed", `Bool true
            ; "keeper_active", `Bool true
            ; ( "publication_result"
              , `Assoc
                  [ "outcome", `String "failure"
                  ; "failure_class", `String "runtime_failure"
                  ; "filesystem_target_effect", `String "target_replaced"
                  ; "filesystem_created_parent_effects", `List []
                  ] )
            ])
         failed_after_replace_data;
       check string
         "post-replace failure retains the bytes observed on disk"
         "replaced-before-failure"
         (read_file target);
       let recovered_after_callback_failure =
         execute "recovered-after-callback-failure"
       in
       check string
         "same Keeper lane recovers after callback and cleanup failure"
         "success"
         (outcome_label recovered_after_callback_failure.disposition);
       let unknown_fault =
         Recovery_test.remove_staging_payload_before_publish ()
       in
       let unknown_target_effect =
         Recovery_test.with_lane_scope_release_fault release_fault (fun () ->
           Recovery_test.with_replace_dispatch_fault unknown_fault (fun () ->
             execute "must-not-replace-existing-target"))
       in
       check string
         "unknown target effect is not guessed as executed or unchanged"
         "filesystem publication callback and publication recovery lane cleanup both failed"
         unknown_target_effect.raw_output;
       let unknown_target_effect_data =
         match unknown_target_effect.data with
         | Some data -> data
         | None -> fail "unknown-target cleanup failure omitted typed data"
       in
       check
         (testable Yojson.Safe.pp Yojson.Safe.equal)
         "unknown target effect remains indeterminate in the public projection"
         (`Assoc
            [ "error", `String "publication_recovery_cleanup_failed"
            ; "failure_class", `String "runtime_failure"
            ; "state", `String "lane_release_failed"
            ; ( "detail"
              , `String
                  "publication recovery lane cleanup failed after the publication callback returned" )
            ; "write_executed", `Null
            ; "keeper_active", `Bool true
            ; ( "publication_result"
              , `Assoc
                  [ "outcome", `String "failure"
                  ; "failure_class", `String "runtime_failure"
                  ; "filesystem_target_effect", `String "target_state_unknown"
                  ; "filesystem_created_parent_effects", `List []
                  ] )
            ])
         unknown_target_effect_data;
       check string
         "failed real rename preserves the prior target bytes"
         "recovered-after-callback-failure"
         (read_file target);
       let recovered_after_unknown = execute "recovered-after-unknown" in
       check string
         "same Keeper lane recovers after indeterminate target observation"
         "success"
         (outcome_label recovered_after_unknown.disposition);
       let created_parent =
         playground_file ~config ~meta "created-parent-effect"
       in
       let nested_target = Filename.concat created_parent "child.txt" in
       let unchanged_fault =
         Recovery_test.replace_dispatch_fault
           ~stage:Recovery_test.Before_publish_replace
           ~exception_:
             (Injected_write_failure "private-before-publish-evidence")
       in
       let parent_effect =
         Recovery_test.with_lane_scope_release_fault release_fault (fun () ->
           Recovery_test.with_replace_dispatch_fault unchanged_fault (fun () ->
             execute_at nested_target "must-not-reach-target"))
       in
       check string
         "created parent remains an observed effect when target is unchanged"
         "filesystem publication produced an observable filesystem effect before the publication callback and recovery lane cleanup both failed"
         parent_effect.raw_output;
       let parent_effect_data =
         match parent_effect.data with
         | Some data -> data
         | None -> fail "created-parent cleanup failure omitted typed data"
       in
       check
         (testable Yojson.Safe.pp Yojson.Safe.equal)
         "created-parent effect joins with the unchanged target effect"
         (`Assoc
            [ "error", `String "publication_recovery_cleanup_failed"
            ; "failure_class", `String "runtime_failure"
            ; "state", `String "lane_release_failed"
            ; ( "detail"
              , `String
                  "publication recovery lane cleanup failed after the publication callback returned" )
            ; "write_executed", `Bool true
            ; "keeper_active", `Bool true
            ; ( "publication_result"
              , `Assoc
                  [ "outcome", `String "failure"
                  ; "failure_class", `String "runtime_failure"
                  ; "filesystem_target_effect", `String "target_unchanged"
                  ; ( "filesystem_created_parent_effects"
                    , `List
                        [ `Assoc
                            [ ( "target_effect"
                              , `String "directory_created_requested_mode" )
                            ; "child_sync", `String "succeeded"
                            ; "parent_sync", `String "succeeded"
                            ]
                        ] )
                  ] )
            ])
         parent_effect_data;
       check bool "created parent remains on disk" true
         (Sys.file_exists created_parent && Sys.is_directory created_parent);
       check bool "failed pre-publish target remains absent" false
         (Sys.file_exists nested_target);
       check int "each real Write reads the provider exactly once" 8
         (Atomic.get provider_reads))
;;

let test_real_directory_release_failure_preserves_effect_truth () =
  let exception Injected_release_failure of string in
  let exception Injected_directory_failure of string in
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_directory_release_effect_truth"
    (fun ~config ~meta ~publication_recovery:fixture_recovery ~ctx_work ->
       let registry =
         match fixture_recovery.provider () with
         | Publication_availability.Available registry -> registry
         | Publication_availability.Initializing
         | Publication_availability.Registry_unavailable _
         | Publication_availability.Initialization_crashed _
         | Publication_availability.Non_runtime ->
           fail "fixture did not provide its exact recovery registry"
       in
       let provider_reads = Atomic.make 0 in
       let publication_recovery =
         { Publication_availability.provider =
             (fun () ->
                Atomic.incr provider_reads;
                Publication_availability.Available registry)
         ; keeper_name = meta.name
         }
       in
       let execute target content =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String target
                ; "content", `String content
                ])
           ()
       in
       let warmup_target = playground_file ~config ~meta "lane-warmup.txt" in
       let warmup = execute warmup_target "warmup" in
       check string "directory matrix warmup succeeds" "success"
         (outcome_label warmup.disposition);
       let release_fault =
         match
           Recovery_test.lane_scope_release_fault
             ~owner:meta.name
             ~exception_:
               (Injected_release_failure
                  "private-directory-release-failure-evidence")
         with
         | Ok fault -> fault
         | Error error ->
           fail (Recovery_test.validation_error_to_string error)
       in
       let run_case
             ~label
             ~stage
             ~expected_message
             ~expected_target_effect
             ~expected_write_executed
             ~expected_directory_exists
         =
         let parent = playground_file ~config ~meta label in
         let target = Filename.concat parent "child.txt" in
         let fault =
           Masc.Keeper_tool_filesystem_runtime.For_testing
           .created_directory_fault
             ~stage
             ~exception_:(Injected_directory_failure label)
         in
         let result =
           Recovery_test.with_lane_scope_release_fault release_fault (fun () ->
             Masc.Keeper_tool_filesystem_runtime.For_testing
             .with_created_directory_fault
               fault
               (fun () -> execute target "must-not-reach-target"))
         in
         (match result.disposition with
          | Tool_result.Failed Tool_result.Runtime_failure -> ()
          | Tool_result.Failed failure_class ->
            failf
              "%s returned wrong failure class: %s"
              label
              (Tool_result.tool_failure_class_to_string failure_class)
          | Tool_result.Completed () -> failf "%s unexpectedly succeeded" label
          | Tool_result.Deferred () -> failf "%s unexpectedly deferred" label);
         check string (label ^ " message") expected_message result.raw_output;
         let data =
           match result.data with
           | Some data -> data
           | None -> failf "%s omitted typed data" label
         in
         check
           (testable Yojson.Safe.pp Yojson.Safe.equal)
           (label ^ " exact typed projection")
           (`Assoc
              [ "error", `String "publication_recovery_cleanup_failed"
              ; "failure_class", `String "runtime_failure"
              ; "state", `String "lane_release_failed"
              ; ( "detail"
                , `String
                    "publication recovery lane cleanup failed after the publication callback returned" )
              ; "write_executed", expected_write_executed
              ; "keeper_active", `Bool true
              ; ( "publication_result"
                , `Assoc
                    [ "outcome", `String "failure"
                    ; "failure_class", `String "runtime_failure"
                    ; ( "filesystem_directory_target_effect"
                      , `String expected_target_effect )
                    ; "filesystem_created_parent_effects", `List []
                    ] )
              ])
           data;
         check bool (label ^ " directory state") expected_directory_exists
           (Sys.file_exists parent && Sys.is_directory parent);
         check bool (label ^ " target remains absent") false
           (Sys.file_exists target)
       in
       let recover_lane content =
         let result = execute warmup_target content in
         check string "same Keeper lane recovers between directory cases"
           "success"
           (outcome_label result.disposition)
       in
       run_case
         ~label:"directory-unchanged"
         ~stage:
           Masc.Keeper_tool_filesystem_runtime.For_testing
           .Before_create_directory
         ~expected_message:
           "filesystem publication left the target unchanged, but publication recovery lane cleanup failed"
         ~expected_target_effect:"directory_unchanged"
         ~expected_write_executed:(`Bool false)
         ~expected_directory_exists:false;
       recover_lane "recovered-after-directory-unchanged";
       run_case
         ~label:"directory-state-unknown"
         ~stage:
           Masc.Keeper_tool_filesystem_runtime.For_testing
           .Before_inspect_created_directory
         ~expected_message:
           "filesystem publication callback and publication recovery lane cleanup both failed"
         ~expected_target_effect:"directory_state_unknown"
         ~expected_write_executed:`Null
         ~expected_directory_exists:true;
       recover_lane "recovered-after-directory-unknown";
       run_case
         ~label:"directory-created-validated"
         ~stage:
           Masc.Keeper_tool_filesystem_runtime.For_testing
           .Before_apply_directory_permissions
         ~expected_message:
           "filesystem publication produced an observable filesystem effect before the publication callback and recovery lane cleanup both failed"
         ~expected_target_effect:"directory_created_validated"
         ~expected_write_executed:(`Bool true)
         ~expected_directory_exists:true;
       check int "each directory matrix Write reads the provider exactly once" 6
         (Atomic.get provider_reads))
;;

let test_native_filesystem_approval_preserves_producer_boundary () =
  with_exec_fixture "native-filesystem-approval-boundary"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      (match Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual with
       | Ok _ -> () | Error detail -> fail detail);
      let invoke name input =
        (match Masc.Keeper_tool_approval_policy.verdict_for ~identity_tool_index:Masc.Keeper_identity_tool_index.empty
           ~tool_name:name ~input with
         | Masc.Keeper_tool_approval_policy.Run -> ()
         | Masc.Keeper_tool_approval_policy.Ask _ -> fail "duplicate native approval intercepted filesystem call");
        execute_call_on_full_surface ~config ~meta ~publication_recovery
          ~ctx_work ~name ~input () in
      let target = playground_file ~config ~meta "result.txt" in
      let write = invoke "Write" (`Assoc ["file_path", `String target; "content", `String "first"]) in
      check string "confined write authorized by producer" "success" (outcome_label write.disposition);
      let edit = invoke "Edit" (`Assoc ["file_path", `String target;
        "old_string", `String "first"; "new_string", `String "second"]) in
      check string "confined edit authorized by producer" "success" (outcome_label edit.disposition);
      check string "actual file changed" "second" (Fs_compat.load_file target);
      let outside = Filename.concat config.Workspace.base_path "operator-owned.txt" in
      let denied = invoke "Write" (`Assoc ["file_path", `String outside; "content", `String "unauthorized"]) in
      check string "native delegation never bypasses confinement" "failure" (outcome_label denied.disposition);
      check bool "external file untouched" false (Sys.file_exists outside);
      (* The external filesystem effect authority still durably defers requests
         in Manual mode; allowing the native hook does not grant that authority. *)
      match Masc.Keeper_gate.decide ~keeper_always_allow:false
        { keeper_name = meta.Masc.Keeper_meta_contract.name
        ; operation = Masc.Keeper_gate.filesystem_write_gate_operation
        ; effect_kind = Outside_text_laws.Persists
        ; input = `Assoc ["path", `String outside]
        ; call_summary = Some "test external filesystem authorization"
        ; sandbox_profile = None; base_path = config.base_path
        ; causal_context = None; task_id = None; continuation_channel = None } with
      | Masc.Keeper_gate.Deferred { approval_id; _ } ->
          check bool "durable approval identity exists" true (String.length approval_id > 0)
      | Masc.Keeper_gate.Allow _ -> fail "Manual Gate authorized an unapproved external effect"
      | Masc.Keeper_gate.Refused _ -> fail "a tool cable stopped the call"
      | Masc.Keeper_gate.Unavailable reason -> fail (Masc.Keeper_gate.unavailable_reason_to_string reason))
;;

let test_edit_manifest_through_model_projection () =
  List.iter (fun fail_manifest ->
    with_exec_fixture ~always_allow:true "edit-model-manifest"
      (fun ~config ~meta ~publication_recovery ~ctx_work ->
        let bundle = Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
          ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
          ~config ~meta ~publication_recovery ~ctx_snapshot:ctx_work () in
        Fun.protect ~finally:bundle.cleanup @@ fun () ->
        let edit = List.find (fun (tool : Agent_core.Tool.t) -> String.equal tool.schema.name "Edit") bundle.tools in
        let target = playground_file ~config ~meta "manifest-edit.txt" in
        Fs_compat.save_file target "before\n";
        let store = Tool_blob_store.create ~base_path:config.base_path in
        let root = Tool_blob_store.root_dir store in
        let saved_root = root ^ ".fixture-saved" in
        let blocked = ref false in
        let invoke () = Agent_core.Tool.execute
          ~invocation:(composition_invocation ~completion:Agent_core.Tool_contract.Continue_after_success)
          edit (`Assoc ["file_path", `String target;
            "old_string", `String "before"; "new_string", `String "after"]) in
        let result = Fun.protect ~finally:(fun () ->
          if !blocked then (Unix.unlink root; Unix.rename saved_root root))
          (fun () ->
            if fail_manifest then
              Masc.Keeper_tool_filesystem_runtime.For_testing.with_before_result_manifest
                (fun () ->
                  check string "file applied before manifest failure" "after\n" (Fs_compat.load_file target);
                  Unix.rename root saved_root;
                  Fs_compat.save_file root "manifest storage blocked";
                  blocked := true)
                invoke
            else invoke ()) in
        check string "edit happened exactly once" "after\n" (Fs_compat.load_file target);
        let refs = match fail_manifest, result with
          | false, Ok output ->
            (match Tool_output.decode_from_agent_core output.Agent_core.Types.content with
             | Tool_output.Decoded reference ->
               check string "model receives durable manifest" Tool_output.artifact_manifest_mime reference.mime
             | _ -> fail "successful Edit omitted durable manifest");
            let payload = structured_tool_output_exn ~base_path:config.base_path output.content in
            Tool_output.normalized_artifact_refs_in_json payload
          | true, Error error ->
            let payload = Yojson.Safe.from_string error.Agent_core.Types.message in
            check string "known applied effect reaches model error" "proven_post_effect"
              Yojson.Safe.Util.(member "effect_disposition" payload |> to_string);
            check bool "failure injection reached the manifest store" true !blocked;
            (match bundle.terminal_effect_state () with
             | Masc.Keeper_tools_agent_core.Terminal_effect_failed failure ->
               check bool "terminal boundary retains applied effect" true
                 (failure.effect_disposition = Tool_result.Proven_post_effect)
             | _ -> fail "post-effect manifest failure lost terminal evidence");
            Tool_output.normalized_artifact_refs_in_json payload
          | false, Error error -> fail error.Agent_core.Types.message
          | true, Ok _ -> fail "manifest storage failure was disguised as success" in
        check int "both snapshot handles retained" 2 (List.length refs);
        let bytes = List.map (fetch_artifact_exn ~base_path:config.base_path) refs in
        check (slist string String.compare) "snapshots retain exact before and after"
          ["before\n"; "after\n"] bytes)) [false; true]

;;

let test_peer_artifact_materializes_exact_binary () =
  with_exec_fixture ~process:true "peer-artifact" (fun ~config ~meta ~publication_recovery ~ctx_work ->
    Masc_test_deps.write_sandbox_image_catalog ~base_path:config.Masc.Workspace.base_path
      [ "base", "alpine:peer-fixture" ];
    let sender_id = Keeper_id.Uid.generate () and peer_id = Keeper_id.Uid.generate () in
    let sender = { meta with sandbox_profile = Keeper_types_profile_sandbox.Docker;
      sandbox_image = Some "base"; keeper_id = Some sender_id } in
    let peer = { sender with name = "receiving-peer"; keeper_id = Some peer_id } in
    (* The materialize write lands in the peer's own playground bind, which the
       sandbox creates when the peer registers; this fixture builds the peer
       inline, so it owns creating that root the same way. *)
    Fs_compat.mkdir_p (Masc.Keeper_sandbox.host_root_abs_of_meta ~config peer);
    let recovery = { publication_recovery with Publication_availability.keeper_name = peer.name } in
    let bytes = Base64.decode_exn "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    let chunk = "/masc-work/receiving-peer/image\000\255" in
    let limit = Common.max_process_capture_head_bytes + Common.max_process_capture_tail_bytes in
    let bytes = bytes ^ String.concat "" (List.init (limit / String.length chunk + 1) (fun _ -> chunk)) in
    let store = Tool_blob_store.create ~base_path:config.base_path in
    let source_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config sender in
    Fs_compat.mkdir_p source_root;
    let source = Filename.concat source_root "generated.png" in
    Fs_compat.save_file source bytes;
    let sender_croot = Masc.Keeper_sandbox.container_root sender.name in
    let sender_host_root = Unix.realpath source_root in
    let peer_croot = Masc.Keeper_sandbox.container_root peer.name in
    let peer_host_root = Unix.realpath (Masc.Keeper_sandbox.host_root_abs_of_meta ~config peer) in
    let docker = Filename.concat config.base_path "docker" in
    let script = Sandbox_read_fixture.confined_file ~image:"alpine:peer-fixture"
      ~mounts:[sender_croot, sender_host_root; peer_croot, peer_host_root] in
    Fs_compat.save_file docker script; Unix.chmod docker 0o755;
    let previous_path = Sys.getenv "PATH" in
    let previous_fake = Sys.getenv_opt "MASC_TEST_FAKE_DOCKER_PATH" in
    Unix.putenv "PATH" (config.base_path ^ ":" ^ previous_path);
    Unix.putenv "MASC_TEST_FAKE_DOCKER_PATH" docker;
    Fun.protect ~finally:(fun () ->
      Unix.putenv "PATH" previous_path;
      Unix.putenv "MASC_TEST_FAKE_DOCKER_PATH" (Option.value ~default:"" previous_fake)) (fun () ->
    let bundle = Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
        ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
        ~config ~meta:sender ~publication_recovery ~ctx_snapshot:ctx_work () in
    Fun.protect ~finally:bundle.cleanup @@ fun () ->
    let transfer = List.find (fun (tool : Agent_core.Tool.t) ->
        String.equal tool.schema.name "keeper_artifact_transfer") bundle.tools in
    let export () = Agent_core.Tool.execute
        ~invocation:(composition_invocation ~completion:Agent_core.Tool_contract.Continue_after_success)
        transfer (`Assoc ["action", `String "export"; "path", `String "generated.png"]) in
    let exported = match export () with
      | Ok output -> output | Error error -> fail error.Agent_core.Types.message in
    (* The export names the file by sha256 alone, so the model reads the
       result inline instead of through a result manifest. *)
    (match Tool_output.decode_from_agent_core exported.content with
     | Tool_output.Not_marker -> ()
     | Tool_output.Decoded _ | Tool_output.Invalid_marker _ ->
       fail "a sha256-only export result was replaced by a marker");
    let exported_json = Yojson.Safe.Util.member "artifact"
        (structured_tool_output_exn ~base_path:config.base_path exported.content) in
    let validate_input name args =
      let schema = match Masc.Keeper_tool_descriptor.descriptors_for_internal name with
        | [descriptor] -> descriptor.input_schema
        | _ -> fail ("canonical descriptor is missing: " ^ name) in
      match Masc.Tool_input_validation.validate_args ~schema ~name ~args () with
      | Ok forwarded -> forwarded
      | Error result -> fail (Tool_result.message result) in
    let delegate_args artifact =
      `Assoc ["target", `String peer.name;
              "prompt", `String "Reuse this PNG"; "artifacts", `List [artifact]] in
    let delegate_input = validate_input "masc_keeper_delegate" (delegate_args exported_json) in
    let open Yojson.Safe.Util in
    List.iter (fun artifact ->
      match Masc.Keeper_invocation_contract.request_of_json (delegate_args artifact) with
      | Ok _ -> fail "malformed exported reference was accepted"
      | Error (Masc.Keeper_invocation_contract.Invalid_wire_value { field; _ }) ->
        check string "rejection identifies the artifact item" "artifacts[0]" field
      | Error error ->
        fail ("malformed reference was refused for another reason: "
              ^ Masc.Keeper_invocation_contract.request_error_to_string error))
      [ `Assoc ["artifact", exported_json];
        `String (String.uppercase_ascii (to_string exported_json)) ];
    let request = match Masc.Keeper_invocation_contract.request_of_json
        delegate_input with
      | Ok request -> request | Error _ -> fail "typed artifact delegation rejected" in
    let reference = match Masc.Keeper_invocation_contract.artifacts request with
      | [reference] -> reference | _ -> fail "delegation lost reference" in
    check string "model-visible export names the complete binary"
      (Agent_core_sha256.hex bytes)
      (Agent_core_sha256.to_hex (reference :> Agent_core_sha256.t));
    let write args = Masc.Keeper_tool_filesystem_runtime.handle_file_write_with_outcome
        ~turn_sandbox_factory:None ~config ~meta:peer ~publication_recovery:recovery ~args () in
    let invoke path = Masc.Keeper_peer_artifact.handle ~config ~meta:peer
        ~turn_sandbox_factory:None ~write ~args:(validate_input "keeper_artifact_transfer"
          (`Assoc ["action", `String "materialize"; "path", `String path;
                   "artifact", Masc.Keeper_peer_artifact_ref.to_json reference])) in
    let recipient_bundle = Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
        ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
        ~config ~meta:peer ~publication_recovery:recovery ~ctx_snapshot:ctx_work () in
    Fun.protect ~finally:recipient_bundle.cleanup @@ fun () ->
    let recipient_transfer = List.find (fun (tool : Agent_core.Tool.t) ->
        String.equal tool.schema.name "keeper_artifact_transfer") recipient_bundle.tools in
    let receive () = Agent_core.Tool.execute
        ~invocation:(composition_invocation ~completion:Agent_core.Tool_contract.Continue_after_success)
        recipient_transfer (`Assoc ["action", `String "materialize"; "path", `String "received.png";
          "artifact", exported_json]) in
    (match receive () with
     | Ok _ -> () | Error error -> fail error.Agent_core.Types.message);
    let path = Filename.concat (Masc.Keeper_sandbox.host_root_abs_of_meta ~config peer) "received.png" in
    check string "binary exact" bytes (Fs_compat.load_file path);
    let repeat = match receive () with
      | Ok output -> structured_tool_output_exn ~base_path:config.base_path output.content
      | Error error -> fail error.Agent_core.Types.message in
    check bool "repeat is verified through actual model bridge" true (repeat |> member "verified" |> to_bool);
    check bool "repeat does not invoke writer" false (repeat |> member "write_attempted" |> to_bool);
    check bool "repeat receipt keeps the delegated artifact" true (Yojson.Safe.equal (member "artifact" repeat) exported_json);
    check string "recipient still has exact bytes" bytes (Fs_compat.load_file path);
    check bool "escape refused" true ((invoke "../outside.png").disposition <> Tool_result.Completed ());
    let room name = match Masc.Keeper_host_exchange.prepare ~base_path:config.base_path ~keeper:name with
      | Ok room -> Masc.Keeper_host_exchange.host_directory room
      | Error why -> fail (Masc.Keeper_host_exchange.error_message why) in
    let inbound name = Filename.concat (Filename.concat (room name) "to-keeper") "track.bin" in
    let secret = "only the receiving keeper\000\255" in
    Fs_compat.save_file (inbound sender.name) "another keeper's file";
    Fs_compat.save_file (inbound peer.name) secret;
    let call args = match Agent_core.Tool.execute
        ~invocation:(composition_invocation ~completion:Agent_core.Tool_contract.Continue_after_success)
        recipient_transfer args with
      | Ok output -> structured_tool_output_exn ~base_path:config.base_path output.content
      | Error error -> fail error.Agent_core.Types.message in
    let listed = call (`Assoc ["action", `String "host_list"]) in
    check (list string) "only this Keeper's incoming files" ["track.bin"]
      (listed |> member "files" |> to_list |> List.map (fun entry -> entry |> member "name" |> to_string));
    ignore (call (`Assoc ["action", `String "from_host"; "name", `String "track.bin";
                         "path", `String "received-private.bin"]));
    let received = Filename.concat peer_host_root "received-private.bin" in
    check string "selected Keeper receives its own complete bytes" secret (Fs_compat.load_file received);
    let deliver () = call (`Assoc ["action", `String "to_host"; "name", `String "answer.bin";
                                  "path", `String "received-private.bin"]) in
    ignore (deliver ()); ignore (deliver ());
    let answer = Filename.concat (Filename.concat (room peer.name) "from-keeper") "answer.bin" in
    check string "host can reopen the exact answer" secret (Fs_compat.load_file answer);
    check bool "other Keeper's outgoing directory is independent" false
      (Sys.file_exists (Filename.concat (Filename.concat (room sender.name) "from-keeper") "answer.bin"));
    check bool "private file absent from peer blob store" true
      (Tool_blob_store.fetch store ~sha256:(Agent_core_sha256.digest_string secret) = Ok None);
    (* The same transfer tool reaches an operator-selected folder on the
       host. The Docker fixture above knows only the two sandbox trees. *)
    let shared = Filename.concat config.base_path "Shared" in
    Fs_compat.mkdir_p (Filename.concat shared "renders");
    let grant name uid access =
      Masc.Keeper_storage.{ keeper = Result.get_ok (Keeper_id.Keeper_name.of_string name); uid; access }
    in
    (match Masc.Keeper_storage.set ~base_path:config.base_path ~name:"studio" ~path:shared
             ~grants:[grant peer.name peer_id Read_write; grant sender.name sender_id Read] with
     | Ok () -> ()
     | Error reason -> fail (Masc.Keeper_storage.error_message reason));
    let storage = ["storage", `String "studio"; "directory", `String "renders"] in
    let listing = call (`Assoc ["action", `String "storage_list"]) in
    check bool "writer sees only alias and access" true
      (Yojson.Safe.equal (listing |> member "storages")
         (`List [`Assoc ["name", `String "studio"; "access", `String "read_write"]]));
    let sent = call (`Assoc (storage @ ["action", `String "to_storage";
                         "path", `String "received-private.bin"; "name", `String "take.bin"])) in
    let by_reader fields = Agent_core.Tool.execute
        ~invocation:(composition_invocation ~completion:Agent_core.Tool_contract.Continue_after_success)
        transfer (`Assoc (storage @ fields)) in
    let available = match by_reader ["action", `String "storage_files"] with
      | Ok output -> structured_tool_output_exn ~base_path:config.base_path output.content
      | Error error -> fail error.Agent_core.Types.message in
    check (list string) "reader browses the shared folder" ["take.bin"]
      (available |> member "files" |> to_list |> List.map (fun entry -> entry |> member "name" |> to_string));
    let fetch digest = by_reader ["action", `String "from_storage"; "path", `String "shared.bin";
                                   "name", `String "take.bin"; "sha256", digest] in
    let target = Filename.concat source_root "shared.bin" in
    check bool "mismatched digest refused" true (Result.is_error (fetch (`String (String.make 64 '0'))));
    check bool "invalid transfer never reached sandbox writer" false (Sys.file_exists target);
    (match fetch (member "sha256" sent) with
     | Ok _ -> ()
     | Error error -> fail error.Agent_core.Types.message);
    check string "reader received exact shared bytes" secret (Fs_compat.load_file target);
    check bool "reader cannot publish" true
      (Result.is_error (by_reader ["action", `String "to_storage"; "path", `String "shared.bin"]));
    check bool "no peer blob from shared folder" true
      (Tool_blob_store.fetch store ~sha256:(Agent_core_sha256.digest_string secret) = Ok None);
    let sha256 = Agent_core_sha256.to_hex (reference :> Agent_core_sha256.t) in
    let blob = Filename.concat (Filename.concat (Tool_blob_store.root_dir store) (String.sub sha256 0 2)) sha256 in
    Fs_compat.save_file blob "corrupted";
    check bool "corrupt reference refused" true ((invoke "corrupt.png").disposition <> Tool_result.Completed ())))

let test_peer_delegate_schema_reaches_model_wires () =
  with_exec_fixture "peer-delegate-schema" (fun ~config ~meta ~publication_recovery ~ctx_work ->
    let descriptor = match Masc.Keeper_tool_descriptor.descriptors_for_internal "masc_keeper_delegate" with
      | [descriptor] -> descriptor | _ -> fail "canonical delegate descriptor is missing" in
    let expected = descriptor.input_schema in
    let member = Yojson.Safe.Util.member in
    let properties = member "properties" expected in
    check string "artifact items are sha256 strings in the declared tool contract" "string"
      (properties |> member "artifacts" |> member "items" |> member "type" |> Yojson.Safe.Util.to_string);
    (* [target] is the receiving Keeper's name, a JSON string with no fields. *)
    let target_is_keeper_name schema =
      let target = schema |> member "properties" |> member "target" in
      member "type" target = `String "string" && member "properties" target = `Null in
    check bool "target is declared as the Keeper name string" true
      (target_is_keeper_name expected);
    let bundle = Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
        ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
        ~config ~meta ~publication_recovery ~ctx_snapshot:ctx_work () in
    Fun.protect ~finally:bundle.cleanup @@ fun () ->
    let bundled = List.find (fun (tool : Agent_core.Tool.t) ->
        String.equal tool.schema.name "masc_keeper_delegate") bundle.tools in
    let plain = Masc.Tool_bridge.agent_core_tool_of_masc
        ~descriptor:(Agent_core.Tool.ordinary_descriptor Agent_core.Tool_contract.Serial)
        ~name:"masc_keeper_delegate" ~description:descriptor.description ~input_schema:expected
        (fun input -> Tool_result.make_ok ~tool_name:"masc_keeper_delegate" ~start_time:(Tool_timing.start ()) ~data:input ()) |> Result.get_ok in
    let erased = Agent_core.Tool.create ~name:plain.schema.name
        ~description:plain.schema.description ~parameters:plain.schema.parameters
        (fun _ -> Ok { Agent_core.Types.content = "unused"; content_blocks = None; _meta = None }) in
    let fingerprint tool = Masc.Keeper_official_client_session_store.tool_surface_sha256
        ~native_posture:Runtime_native_tools.Native_read [tool] |> Agent_core_sha256.to_hex in
    check bool "client session identity detects lost nested artifact contract" true
      (fingerprint plain <> fingerprint erased);
    check string "same delegate contract has one client session identity"
      (fingerprint plain) (fingerprint bundled);
    List.iter (fun (label, tool) ->
      let check_schema boundary observed =
        check bool (label ^ " retains full delegate schema at " ^ boundary) true
          (Yojson.Safe.equal expected observed);
        check bool (label ^ " declares target as the Keeper name string at " ^ boundary) true
          (target_is_keeper_name observed) in
      check_schema "Agent Core tool" (member "input_schema" (Agent_core.Tool.schema_to_json tool));
      let provider = Llm_provider.Provider_config.make
          ~kind:Llm_provider.Provider_config.OpenAI_compat ~model_id:"delegate-schema-fixture"
          ~base_url:"https://fixture.invalid"
          ~model_capabilities_override:Llm_provider.Capabilities.openai_compat_chat_capabilities () in
      let request = Llm_provider.Backend_openai.build_request ~config:provider
          ~messages:[Llm_provider.Types.user_msg "Delegate the exported file"]
          ~tools:[Agent_core.Tool.schema_to_json tool] () |> Yojson.Safe.from_string in
      let api_tool = request |> member "tools" |> Yojson.Safe.Util.to_list |> List.hd in
      check_schema "OpenAI request" (api_tool |> member "function" |> member "parameters");
      let dynamic = Masc.Keeper_official_client_host.dynamic_tools ~continuation_channel:None ~result_scope:None
          ~arrived_stimuli:Masc.Keeper_official_client_host.Arrived_stimuli_disabled
          ~content_transport:Runtime_official_client_tool.Codex
          ~accepts_image_input:true
          ~tool_approval:None ~runtime_label:"schema-fixture" ~keeper_name:meta.name
          ~turn_count:1 ~tools:[tool] ~loading_plan:Masc.Keeper_official_client_host.All_on_demand ~hooks:Agent_core.Hooks.empty
          ~event_bus:None ~context_injector:None
          ~context:(Some (Agent_core.Context.create_sync ()))
          ~terminal_effect_state:bundle.terminal_effect_state
          ~terminal_error:(ref None) ~pre_tool_rejects:(ref []) ~raw_trace_run:None () in
      match dynamic with
      | Ok ([dynamic], _) -> check_schema "official-client dynamic definition" dynamic.input_schema
      | Ok _ -> fail "expected one official-client delegate definition"
      | Error error -> fail (Agent_core.Error.to_string error))
      ["actual Keeper bundle", bundled; "plain MASC bridge", plain])

let test_binary_write_reference_survives_replay () =
  with_exec_fixture "binary-write-reference" (fun ~config ~meta ~publication_recovery ~ctx_work:_ ->
    let bytes = Base64.decode_exn "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    let store = Tool_blob_store.create ~base_path:config.base_path in
    let reference = Tool_blob_store.put_durable store ~bytes ~mime:"image/png" in
    let target = playground_file ~config ~meta "received.png" in
    let input = `Assoc (["requested_target", `String target;
       "effect", `Assoc ["operation", `String "atomic_replace_entry"]]
       @ Masc.Keeper_write_content.fields (Masc.Keeper_write_content.Artifact reference)) in
    let encoded = Yojson.Safe.to_string input in
    check bool "binary never enters approval JSON" false (String_util.contains_substring encoded bytes);
    let persisted = Filename.concat config.base_path "approved-write.json" in
    (match Fs_compat.save_file_atomic persisted encoded with Ok () -> () | Error detail -> fail detail);
    let replay_args = match Masc.Keeper_tool_filesystem_runtime.replay_args_of_gate_input
        (Yojson.Safe.from_string (Fs_compat.load_file persisted)) with
      | Ok args -> args | Error detail -> fail detail in
    let invoke () = Masc.Keeper_tool_filesystem_runtime.handle_file_write_with_outcome
        ~turn_sandbox_factory:None ~config ~meta ~publication_recovery ~args:replay_args () in
    (match Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual with
     | Ok _ -> () | Error detail -> fail detail);
    let approval_id = match Masc.Keeper_gate.decide ~keeper_always_allow:false
        {keeper_name=meta.name; operation=Masc.Keeper_gate.filesystem_write_gate_operation;
         effect_kind=Outside_text_laws.Persists;
         input; call_summary=Some "binary artifact replay"; sandbox_profile=None;
         base_path=config.base_path; causal_context=None; task_id=None; continuation_channel=None} with
      | Masc.Keeper_gate.Deferred {approval_id; _} -> approval_id
      | Masc.Keeper_gate.Allow _ -> fail "binary approval unexpectedly allowed"
      | Masc.Keeper_gate.Refused _ -> fail "a tool cable stopped the call"
      | Masc.Keeper_gate.Unavailable reason -> fail (Masc.Keeper_gate.unavailable_reason_to_string reason) in
    check bool "deferred file absent" false (Sys.file_exists target);
    Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
    (match Masc.Keeper_approval_queue.install_persistence ~base_path:config.base_path with
     | Ok _ -> () | Error e -> fail (Masc.Keeper_approval_queue_result.install_error_to_string e));
    (match Masc.Keeper_approval_queue.resolve_with_policy ~base_path:config.base_path ~id:approval_id
       ~decision:Keeper_approval_queue_rules_types.Decision.Approve
       ~source:Keeper_approval_queue_rules_types.Auto_judge () with
     | Ok _ -> () | Error e -> fail (Masc.Keeper_approval_queue.resolve_error_to_string e));
    let resolution : Keeper_event_queue.hitl_resolution = {approval_id;
      decision=Keeper_event_queue.Hitl_approved;
      channel=Keeper_continuation_channel.unrouted "binary replay test"} in
    let grant = match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
      | Some grant -> grant | None -> fail "missing approved grant" in
    (match Masc.Keeper_gate_replay.replay_approved_effect ~config ~meta ~publication_recovery
       ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
       ~release_post:no_answer_cable
       ~grant ~approval_id () with
     | Masc.Keeper_gate_replay.Applied _ -> ()
     | outcome -> fail (Masc.Keeper_gate_replay.outcome_to_string outcome));
    check string "recipient PNG bytes exact" bytes (Fs_compat.load_file target);
    let sha256 = Agent_core_sha256.to_hex reference.sha256 in
    let blob = Filename.concat (Filename.concat (Tool_blob_store.root_dir store)
       (String.sub sha256 0 2)) sha256 in
    Fs_compat.save_file blob "corrupt";
    check bool "replay fails on corrupt content" true ((invoke ()).disposition <> Tool_result.Completed ());
    check string "corrupt replay leaves recipient intact" bytes (Fs_compat.load_file target))
;;

(* F016: the content_artifact branch of [Keeper_write_content.of_args] matched
   the literal string "overwrite" while the no-content branch already asked
   [Keeper_tool_write_mode.of_args]. Two readers of one member disagreed: the
   typed parser lowercases before matching and reports an unknown or
   non-string mode through [rejection_message], the literal arm accepted only
   the exact spelling and answered every other input with one hand-written
   sentence. This proves the artifact branch now gives the parser's verdict:
   "Overwrite" decodes to Overwrite, an unknown spelling and a non-string
   member both carry the parser's rejection text (byte-identical to what the
   no-content branch says for the same input), and a real but wrong mode names
   itself. On origin/main the first check gets an Error and the rejection
   texts differ, so this test fails there. *)
let test_write_content_artifact_mode_uses_typed_parser () =
  let reference = match Tool_output.make_artifact_ref
      ~sha256:(Result.get_ok (Agent_core_sha256.of_hex (String.make 64 'b')))
      ~bytes:4 ~preview:"" ~mime:"image/png" with
    | Ok reference -> reference
    | Error error -> fail (Tool_output.make_error_to_string error) in
  let artifact_args mode = `Assoc (("mode", mode)
      :: Masc.Keeper_write_content.fields (Masc.Keeper_write_content.Artifact reference)) in
  let invalid_detail label = function
    | Error (Masc.Keeper_write_content.Invalid detail) -> detail
    | Error (Masc.Keeper_write_content.Unavailable detail) -> fail (label ^ ": unexpected Unavailable " ^ detail)
    | Ok (Masc.Keeper_write_content.Artifact _) -> fail (label ^ ": unexpectedly accepted the artifact")
    | Ok (Masc.Keeper_write_content.Text _) -> fail (label ^ ": unexpectedly decoded text")
    | Ok Masc.Keeper_write_content.Patch_input -> fail (label ^ ": unexpectedly decoded patch input") in
  (match Masc.Keeper_write_content.of_args (artifact_args (`String "Overwrite")) with
   | Ok (Masc.Keeper_write_content.Artifact decoded) ->
     check bool "case-folded overwrite keeps the same reference" true (decoded = reference)
   | other -> fail ("case-folded overwrite: " ^ invalid_detail "case-folded overwrite" other));
  List.iter (fun (label, mode) ->
      let artifact_verdict = invalid_detail label (Masc.Keeper_write_content.of_args (artifact_args mode)) in
      let no_content_verdict = invalid_detail label
          (Masc.Keeper_write_content.of_args (`Assoc ["mode", mode])) in
      check string (label ^ ": artifact branch repeats the typed parser rejection")
        no_content_verdict artifact_verdict;
      check string (label ^ ": rejection is the parser's own text")
        (Masc.Keeper_tool_write_mode.rejection_message
           (match mode with `String raw -> raw | other -> Yojson.Safe.to_string other))
        artifact_verdict)
    ["unknown spelling", `String "apend"; "non-string mode", `List [`String "overwrite"]];
  let append_verdict = invalid_detail "append"
      (Masc.Keeper_write_content.of_args (artifact_args (`String "append"))) in
  check bool "append with an artifact names the mode it saw" true
    (String_util.contains_substring append_verdict "\"append\"");
  check bool "append with an artifact is not the unknown-mode rejection" false
    (String.equal append_verdict (Masc.Keeper_tool_write_mode.rejection_message "append"))
;;

let suites =
  [ ( "peer_artifacts"
    , [ test_case "materializes exact binary through recipient write" `Quick test_peer_artifact_materializes_exact_binary
      ] )
  ; ( "peer_delegate_schema"
    , [ test_case "nested artifact and target schemas reach API and official clients" `Quick test_peer_delegate_schema_reaches_model_wires
      ] )
  ; ( "binary_write"
    , [ test_case "reference persists and replays exact bytes" `Quick test_binary_write_reference_survives_replay
      ; test_case "artifact mode is judged by the typed write-mode parser" `Quick test_write_content_artifact_mode_uses_typed_parser
      ] )
  ; ( "publication writes"
    , [ test_case "initializing recovery isolates only publication writes" `Quick
        test_initializing_recovery_isolates_only_publication_writes
      ; test_case "identical Keeper invocations join across production boundaries" `Quick
        test_identical_keeper_invocations_join_across_production_boundaries
      ; test_case "native filesystem approval preserves producer boundary" `Quick
        test_native_filesystem_approval_preserves_producer_boundary
      ; test_case "Edit manifest survives complete model projection" `Quick
        test_edit_manifest_through_model_projection
      ; test_case "Manual Gate does not defer internal memory write" `Quick
        test_manual_gate_does_not_defer_internal_memory_write
      ; test_case "initialization crash is redacted from tool output" `Quick
        test_publication_initialization_crash_is_redacted
      ; test_case "reconciliation evidence is redacted from tool output" `Quick
        test_publication_reconciliation_evidence_is_redacted
      ; test_case "registry evidence is redacted from tool output" `Quick
        test_publication_registry_evidence_is_redacted
      ; test_case "publication Write rereads provider after initialization" `Quick
        test_publication_write_rereads_live_provider_after_initialization
      ; test_case "publication Write cancellation releases exact lane" `Quick
        test_publication_write_cancellation_releases_exact_lane
      ; test_case "committed publication preserves cleanup failure truth" `Quick
        test_real_publication_release_failure_preserves_effect_truth
      ; test_case "directory publication preserves cleanup failure truth" `Quick
        test_real_directory_release_failure_preserves_effect_truth
      ] )
  ]

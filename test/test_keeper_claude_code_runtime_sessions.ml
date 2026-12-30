open Alcotest
open Masc
open Test_keeper_claude_code_runtime_fixture

let compact_boundary =
  {|{"type":"system","subtype":"compact_boundary","session_id":"__SESSION__","uuid":"compact-1","compact_metadata":{"trigger":"auto","pre_tokens":1}}|}
;;

let checkpoint_with_messages
      (messages : Agent_core.Types.message list)
  : Agent_core.Checkpoint.t
  =
  { provider_binding = None; version = Agent_core.Checkpoint.checkpoint_version
  ; session_id = "agent_core-session"
  ; agent_name = "agent_core-agent"
  ; model = "agent_core-model"
  ; system_prompt = None
  ; messages
  ; usage = Agent_core.Types.empty_usage
  ; turn_count = 1
  ; created_at = 1.0
  ; tools = []
  ; tool_choice = None
  ; disable_parallel_tool_use = false
  ; temperature = None
  ; top_p = None
  ; top_k = None
  ; min_p = None
  ; enable_thinking = None
  ; preserve_thinking = None
  ; response_format = Off
  ; reasoning_effort = None
  ; cache_system_prompt = false
  ; context = Agent_core.Context.create ()
  ; pending_input = None
  ; working_context = None
  }
;;

let test_agent_core_checkpoint_starts_official_client_turn () =
  let base_path = temp_workspace () in
  let prompt_marker = Filename.concat base_path "checkpoint-prompt.json" in
  let manifests = ref [] in
  let checkpoint_history : Agent_core.Types.message list =
    [ { origin = Llm_provider.Types.Conversation;  role = Assistant
      ; content =
          [ ToolUse
              { id = "agent_core-tool-call"
              ; name = "agent_core_tool"
              ; input = `Assoc []
              }
          ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; Agent_core.Types.tool_result_msg
        ~tool_use_id:"agent_core-tool-call"
        ~content:"agent_core tool result"
        ()
    ]
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         ~prompt_marker
         [ Emit (assistant ~turn_id:"turn-checkpoint-1" "MASC_CLAUDE_CHECKPOINT")
         ; Emit (result ~turn_id:"turn-checkpoint-1" "MASC_CLAUDE_CHECKPOINT")
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~initial_messages:checkpoint_history
                ~agent_core_checkpoint:(checkpoint_with_messages checkpoint_history)
                ~runtime_manifest_context:
                  { Keeper_runtime_manifest.manifest_keeper_name =
                      "claude-fixture"
                  ; manifest_trace_id = "claude-fixture-trace"
                  ; manifest_keeper_turn_id = Some 1
                  }
                ~runtime_manifest_append:(fun manifest ->
                  manifests := manifest :: !manifests)
                ~base_path
                ~cli_path
                ~goal:"CHECKPOINT_GOAL"
                ()
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok turn ->
              check string
                "checkpoint response"
                "MASC_CLAUDE_CHECKPOINT"
                (keeper_response_text turn));
       let input = open_in_bin prompt_marker in
       let raw =
         Fun.protect ~finally:(fun () -> close_in input) (fun () -> input_line input)
       in
       let projected =
         content_of_wire_message raw |> Yojson.Safe.from_string
       in
       let open Yojson.Safe.Util in
       check string
         "typed initial-turn schema"
         "masc.claude-code.initial-turn.v2"
         (projected |> member "schema" |> to_string);
       check bool
         "the session start time is RFC 3339"
         true
         (projected
          |> member "session_started_at"
          |> to_string
          |> Time_codec.parse_rfc3339
          |> Result.is_ok);
       check string
         "current goal"
         "CHECKPOINT_GOAL"
         (projected |> member "current_goal" |> to_string);
       check int
         "canonical history length"
         2
         (projected |> member "history" |> to_list |> List.length);
       let routed_rows_with_status status =
         List.filter
           (fun (manifest : Keeper_runtime_manifest.t) ->
             manifest.event = Keeper_runtime_manifest.Runtime_routed
             && String.equal manifest.status status)
           !manifests
       in
       (match routed_rows_with_status "fresh_session" with
        | [] -> ()
        | _ :: _ ->
          fail "the retired fresh_session manifest row must not reappear");
       match routed_rows_with_status "checkpoint_not_replayed" with
       | [ manifest ] ->
         let decision =
           Keeper_runtime_manifest.public_projection_of_decision
             manifest.decision
         in
         check string
           "checkpoint routing action"
           "official_client_checkpoint_not_replayed"
           (decision |> member "routing_action" |> to_string);
         check string
           "checkpoint routing reason"
           "official_client_session_store_owns_resume"
           (decision |> member "routing_reason" |> to_string)
       | [] -> fail "checkpoint_not_replayed manifest row was not observable"
       | _ :: _ :: _ -> fail "expected exactly one checkpoint_not_replayed row")
;;

(* A runtime without tool support gets no masc tool, and still an empty,
   strict MCP set: otherwise the client loads the servers and claude.ai
   connectors of its account into the turn. *)
let declared_figma_url = "https://mcp.figma.com/mcp"

let declared_figma_toml =
  Printf.sprintf "\n[keeper.tools.mcp_servers]\nfigma = %S\n" declared_figma_url
;;

(* RFC-a-keeper-built-in-tool-reads-only-its-own-folder §3.1: the client
   starts in the Keeper's own folder, never in the base path, so its read
   boundary ([blockReadsOutsideWorkingDirectories]) leaves the base path out. *)
let test_turn_runs_in_the_keeper_folder_outside_the_base_path () =
  let base_path = temp_workspace () in
  let cwd_marker = Filename.concat base_path "client-cwd" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         ~cwd_marker
         [ Emit (assistant ~turn_id:"turn-cwd" "MASC_CLAUDE_CWD")
         ; Emit (result ~turn_id:"turn-cwd" "MASC_CLAUDE_CWD")
         ]
         (fun cli_path ->
           match run_keeper_turn ~base_path ~cli_path ~goal:"CWD" () with
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok _ ->
             let expected =
               match
                 Keeper_native_cwd.resolve
                   ~config_dir:(Env_config_core.masc_config_dir_opt ())
                   ~base_path
                   ~keeper_name:"claude-fixture"
                   Keeper_native_cwd.Claude_code
               with
               | Ok folder -> Unix.realpath folder
               | Error detail -> fail detail
             in
             let cwd = String.trim (In_channel.with_open_bin cwd_marker In_channel.input_all) in
             check string "the client starts in the Keeper folder" expected cwd;
             let base = Unix.realpath base_path in
             check bool "the Keeper folder lies outside the base path" false
               (String.equal cwd base || String.starts_with ~prefix:(base ^ "/") cwd)))
;;

(* A person installs the client while the server runs, or takes it away and
   installs it somewhere else. The settings are not read again. *)
let test_a_turn_starts_the_client_where_it_is_now () =
  let answer ~was_here =
    let base_path = temp_workspace () in
    let computer = temp_workspace () in
    let vendor_folder = Filename.concat computer ".local/bin" in
    let other_folder = Filename.concat computer "bin" in
    List.iter Fs_compat.mkdir_p [ vendor_folder; other_folder ];
    let claude folder = Filename.concat folder "claude" in
    Fun.protect
      ~finally:(fun () -> List.iter cleanup_tree [ base_path; computer ])
      (fun () ->
         with_fixture
           [ Emit (assistant ~turn_id:"turn-installed" "MASC_CLAUDE_INSTALLED")
           ; Emit (result ~turn_id:"turn-installed" "MASC_CLAUDE_INSTALLED")
           ]
           (fun stand_in ->
             if was_here then Unix.link stand_in (claude other_folder);
             let after_settings () =
               if was_here
               then Unix.rename (claude other_folder) (claude vendor_folder)
               else Unix.link stand_in (claude vendor_folder)
             in
             let set = Masc_test_deps.with_process_env in
             set "HOME" (Some computer)
             @@ fun () ->
             set "PATH" (Some (other_folder ^ ":/usr/bin:/bin"))
             @@ fun () ->
             match
               run_keeper_turn ~after_settings ~base_path ~cli_path:"claude" ~goal:"INSTALLED" ()
             with
             | Error error -> fail (Agent_core.Error.to_string error)
             | Ok turn -> keeper_response_text turn))
  in
  check string "one that was not here when the settings were read" "MASC_CLAUDE_INSTALLED"
    (answer ~was_here:false);
  check string "one that was somewhere else then" "MASC_CLAUDE_INSTALLED"
    (answer ~was_here:true)
;;

(* A server the Keeper declares is launched next to masc's own, with its tools
   and the resource reader allowed. *)
let test_declared_mcp_server_joins_the_launch () =
  let base_path = temp_workspace () in
  let argv_marker = Filename.concat base_path "declared-mcp-argv.jsonl" in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Probe"
      ~parameters:[]
      (fun _ ->
        Ok { Agent_core.Types.content = "ok"; content_blocks = None; _meta = None })
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         ~argv_marker
         [ Emit (assistant ~turn_id:"turn-declared-mcp" "MASC_CLAUDE_DECLARED")
         ; Emit (result ~turn_id:"turn-declared-mcp" "MASC_CLAUDE_DECLARED")
         ]
         (fun cli_path ->
           match
             run_keeper_turn
               ~tools:[ tool ]
               ~keeper_toml_tail:declared_figma_toml
               ~base_path
               ~cli_path
               ~goal:"DECLARED"
               ()
           with
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok _ ->
             let argv =
               match In_channel.with_open_bin argv_marker In_channel.input_lines with
               | [ line ] ->
                 Yojson.Safe.from_string line
                 |> Yojson.Safe.Util.to_list
                 |> List.map Yojson.Safe.Util.to_string
               | lines -> failf "expected one turn launch, saw %d" (List.length lines)
             in
             let rec flag key = function
               | name :: value :: _ when String.equal name key -> value
               | _ :: rest -> flag key rest
               | [] -> failf "launch has no %s" key
             in
             let listed key = String.split_on_char ',' (flag key argv) in
             check bool "resource reader is available" true
               (List.mem "ReadMcpResourceTool" (listed "--tools"));
             check bool "the server's tools are allowed" true
               (List.mem "mcp__figma__*" (listed "--allowedTools"));
             check bool "the resource reader is allowed" true
               (List.mem "ReadMcpResourceTool" (listed "--allowedTools"));
             let servers =
               flag "--mcp-config" argv
               |> Yojson.Safe.from_string
               |> Yojson.Safe.Util.member "mcpServers"
             in
             check bool "the declared server is an HTTP server at its URL" true
               (Yojson.Safe.equal
                  (`Assoc [ "type", `String "http"; "url", `String declared_figma_url ])
                  (Yojson.Safe.Util.member "figma" servers));
             check bool "masc's own server stays" true
               (Yojson.Safe.Util.member "masc" servers <> `Null)))
;;

(* A sessionless input is not the Keeper's own turn: a declared server stays
   out of its launch. *)
let test_sessionless_input_launches_no_declared_server () =
  let base_path = temp_workspace () in
  let argv_marker = Filename.concat base_path "sessionless-mcp-argv.jsonl" in
  (* With a masc tool the Keeper history input would launch the server, so the
     input kind alone keeps it out here. *)
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Probe"
      ~parameters:[]
      (fun _ ->
        Ok { Agent_core.Types.content = "ok"; content_blocks = None; _meta = None })
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         ~argv_marker
         [ Emit (assistant ~turn_id:"turn-no-declared" "MASC_CLAUDE_NO_DECLARED")
         ; Emit (result ~turn_id:"turn-no-declared" "MASC_CLAUDE_NO_DECLARED")
         ]
         (fun cli_path ->
           match
             run_keeper_turn
               ~tools:[ tool ]
               ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review)
               ~keeper_toml_tail:declared_figma_toml
               ~base_path
               ~cli_path
               ~goal:"NO_DECLARED"
               ()
           with
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok _ ->
             let launched =
               In_channel.with_open_bin argv_marker In_channel.input_all
             in
             check bool "no declared server in the launch" false
               (Astring.String.is_infix ~affix:"mcp.figma.com" launched)))
;;

(* A sessionless input keeps no transcript in the account home and is never
   resumed. The runs share a base path, name and runtime: the Keeper history
   run resumes nothing because it is first, and each sessionless run finds
   its session settled in the store and still starts, unsaved, where a
   Keeper history input would resume. *)
let test_sessionless_input_starts_unsaved_and_never_resumes () =
  let base_path = temp_workspace () in
  let argv_marker = Filename.concat base_path "sessionless-argv.jsonl" in
  let sessionless = Masc.Keeper_request_source.(Sessionless Completion_review) in
  let history =
    Masc.Keeper_request_source.Keeper_history
      { trace_id = fixture_trace_with_no_completed_turn }
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         ~argv_marker
         [ Emit (assistant ~turn_id:"turn-unsaved" "MASC_CLAUDE_UNSAVED")
         ; Emit (result ~turn_id:"turn-unsaved" "MASC_CLAUDE_UNSAVED")
         ]
         (fun cli_path ->
           let run input_source =
             let observed = ref None in
             let on_runtime_observation (o : Runtime_observation.runtime_observation) =
               observed := o.client_session
             in
             match run_keeper_turn ~input_source ~on_runtime_observation
                     ~base_path ~cli_path ~goal:"UNSAVED" () with
             | Error error -> fail (Agent_core.Error.to_string error)
             | Ok turn ->
               check string "response" "MASC_CLAUDE_UNSAVED" (keeper_response_text turn);
               let mode = if input_source = history then Runtime_prompt_delivery.Start
                          else Runtime_prompt_delivery.Start_unsaved in
               check bool "the completed attempt distinguishes a temporary conversation" true
                 (!observed = Some (Runtime_observation.Claude_code_session { mode; compacted = false }))
           in
           List.iter run [ history; sessionless; sessionless ];
           let launches =
             In_channel.with_open_bin argv_marker In_channel.input_lines
             |> List.map (fun line ->
               Yojson.Safe.from_string line
               |> Yojson.Safe.Util.to_list
               |> List.map Yojson.Safe.Util.to_string)
           in
           let resumes argv = List.exists (String.starts_with ~prefix:"--resume") argv in
           match launches with
           | [ first; second; third ] ->
             check bool "a Keeper history start saves its session" false
               (List.mem "--no-session-persistence" first);
             List.iter
               (fun (label, argv) ->
                  check bool (label ^ " saves no session") true
                    (List.mem "--no-session-persistence" argv);
                  check bool (label ^ " resumes nothing") false (resumes argv))
               [ "a sessionless run after a saved session", second
               ; "a sessionless run after an unsaved session", third
               ]
           | launches -> failf "expected three turn launches, saw %d" (List.length launches)))
;;

(* A sessionless run between two Keeper history runs on one base path and
   name settles nothing: the second history run resumes the session the
   first one saved, never the one the client did not save. *)
let test_a_sessionless_run_leaves_the_saved_session_to_resume () =
  let base_path = temp_workspace () in
  let argv_marker = Filename.concat base_path "between-argv.jsonl" in
  let sessionless = Masc.Keeper_request_source.(Sessionless Completion_review) in
  let history =
    Masc.Keeper_request_source.Keeper_history
      { trace_id = fixture_trace_with_no_completed_turn }
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         ~argv_marker
         [ Emit (assistant ~turn_id:"turn-between" "MASC_CLAUDE_BETWEEN")
         ; Emit (result ~turn_id:"turn-between" "MASC_CLAUDE_BETWEEN")
         ]
         (fun cli_path ->
           let run input_source =
             match run_keeper_turn ~input_source ~base_path ~cli_path ~goal:"BETWEEN" () with
             | Error error -> fail (Agent_core.Error.to_string error)
             | Ok turn ->
               check string "response" "MASC_CLAUDE_BETWEEN" (keeper_response_text turn)
           in
           List.iter run [ history; sessionless; history ];
           let launches =
             In_channel.with_open_bin argv_marker In_channel.input_lines
             |> List.map (fun line ->
               Yojson.Safe.from_string line
               |> Yojson.Safe.Util.to_list
               |> List.map Yojson.Safe.Util.to_string)
           in
           let session_of ~prefix argv =
             List.find_map
               (fun arg ->
                  if String.starts_with ~prefix arg
                  then
                    Some
                      (String.sub arg (String.length prefix)
                         (String.length arg - String.length prefix))
                  else None)
               argv
           in
           match launches with
           | [ first; second; third ] ->
             let saved = session_of ~prefix:"--session-id=" first in
             let unsaved = session_of ~prefix:"--session-id=" second in
             check bool "the first history run names its session" true (Option.is_some saved);
             check bool "the sessionless run starts a session of its own" false
               (Option.equal String.equal saved unsaved);
             check (option string) "the second history run resumes the saved session" saved
               (session_of ~prefix:"--resume=" third)
           | launches -> failf "expected three turn launches, saw %d" (List.length launches)))
;;

(* The owner stops a sessionless run: a transient failure. It ends as the
   run's success does, with the binding the claim found, so the next Keeper
   history run resumes the session the first one saved. *)
let test_a_stopped_sessionless_run_leaves_the_saved_session_to_resume () =
  let base_path = temp_workspace () in
  let argv_marker = Filename.concat base_path "stopped-argv.jsonl" in
  let history =
    Masc.Keeper_request_source.Keeper_history
      { trace_id = fixture_trace_with_no_completed_turn }
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         ~argv_marker
         [ Emit (assistant ~turn_id:"turn-stopped" "MASC_CLAUDE_STOPPED")
         ; Emit (result ~turn_id:"turn-stopped" "MASC_CLAUDE_STOPPED")
         ]
         (fun cli_path ->
           let run_history () =
             match run_keeper_turn ~input_source:history ~base_path ~cli_path ~goal:"STOPPED" () with
             | Error error -> fail (Agent_core.Error.to_string error)
             | Ok (_ : Runtime_agent.run_result) -> ()
           in
           run_history ();
           let before = load_state base_path in
           (match
              run_keeper_turn
                ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review)
                ~base_path
                ~cli_path
                ~goal:"STOPPED"
                ~on_event:(function
                  | Agent_core.Types.MessageStop -> raise Keeper_registry_types.Operator_interrupt
                  | _ -> ())
                ()
            with
            | exception exn when Keeper_registry_types.is_operator_interrupt exn -> ()
            | exception exn -> fail (Printexc.to_string exn)
            | Ok _ | Error _ -> fail "the owner's stop was converted to a run result");
           check bool "the stopped run leaves the binding it found" true
             ({ (load_state base_path) with updated_at = before.updated_at } = before);
           run_history ();
           let launches =
             In_channel.with_open_bin argv_marker In_channel.input_lines
             |> List.map (fun line ->
               Yojson.Safe.from_string line
               |> Yojson.Safe.Util.to_list
               |> List.map Yojson.Safe.Util.to_string)
           in
           let session_of ~prefix argv =
             List.find_map
               (fun arg ->
                  if String.starts_with ~prefix arg
                  then
                    Some
                      (String.sub arg (String.length prefix)
                         (String.length arg - String.length prefix))
                  else None)
               argv
           in
           match launches with
           | [ first; stopped; third ] ->
             let saved = session_of ~prefix:"--session-id=" first in
             check bool "the first history run names its session" true (Option.is_some saved);
             check bool "the stopped run was unsaved" true
               (List.mem "--no-session-persistence" stopped);
             check (option string) "the next history run resumes the saved session" saved
               (session_of ~prefix:"--resume=" third)
           | launches -> failf "expected three turn launches, saw %d" (List.length launches)))
;;

let test_post_effect_transport_enters_recovery () =
  let base_path = temp_workspace () in
  let call_count = ref 0 in
  let marker_param : Agent_core.Types.tool_param =
    { name = "marker"
    ; description = "Fixture marker"
    ; param_type = String
    ; required = true
    }
  in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Record one deterministic fixture effect"
      ~parameters:[ marker_param ]
      (fun _input ->
        incr call_count;
        Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ Emit_and_read mcp_initialize
         (* This notification still has a Claude control request ID, so read
            its control acknowledgement before the tool-list/call replies. *)
         ; Emit_and_read mcp_initialized_notification
         ; Emit_and_read mcp_list
         (* Receiving the actual tool reply orders the disconnect after the
            effect. Closing stdin before emitting the call races the pending
            control replies and can interrupt before the tool ever executes. *)
         ; Emit_and_read mcp_call
         ; Close_transport
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~tools:[ tool ]
                ~base_path
                ~cli_path
                ~goal:"USE_TOOL_ONCE"
                ()
            with
            | Error error ->
              (* Since #28178 the provider-attempt effect fence wraps the
                 provider error once an effect was attempted, so the caller no
                 longer sees the raw [ProviderUnavailable]. The recovery phase
                 asserted below is what this test is named for and is
                 unchanged; here we only pin that the failure is the fence and
                 that it forbids same-turn retry. *)
              (match Keeper_internal_error.classify_masc_internal_error error with
               | Some
                   (Keeper_internal_error.Provider_attempt_effect_fenced
                      { effect_disposition; _ }) ->
                 check
                   string
                   "the fence records the tool the client ran before the transport broke"
                   "effect_attempted"
                   (Keeper_provider_attempt_effect.to_string effect_disposition);
                 check
                   bool
                   "post-effect failure is fenced against same-turn retry"
                   false
                   (Keeper_provider_attempt_effect.allows_same_turn_retry
                      effect_disposition)
               | _ -> fail (Agent_core.Error.to_string error))
            | Ok _ -> fail "post-effect response failure completed the Keeper turn");
       check int "tool effect count" 1 !call_count;
       let state = load_state base_path in
       match state.phase with
       | Recovery_required { failure = Transport_interrupted; _ } -> ()
       | _ -> fail "post-effect transport failure released the durable claim")
;;

let test_operator_interrupt_preserves_previous_native_settlement () =
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture
      [ Emit (assistant ~turn_id:"original-turn" "ORIGINAL_OK")
      ; Emit (result ~turn_id:"original-turn" "ORIGINAL_OK") ]
      (fun cli_path ->
        match run_keeper_turn ~base_path ~cli_path ~goal:"ORIGINAL" () with
        | Ok _ -> ()
        | Error error -> fail (Agent_core.Error.to_string error));
    let original = load_state base_path in
    let observed : Keeper_semantic_execution.official_client_checkpoint =
      match original.phase with
      | Settled { session_id; turn_id } ->
        { client_kind = original.client_kind; runtime_id = original.runtime_id;
          session_id; turn_id; tool_surface_sha256 = original.tool_surface_sha256;
          frame = Keeper_repetition_snapshot.empty }
      | Ready | Start _ | Active _ | Turn_inflight _ | Recovery_required _ ->
        fail "original native turn did not settle" in
    let observed_terminal_event = ref false in
    with_fixture
      [ Emit (assistant ~turn_id:"interrupted-turn" "INTERRUPTED")
      ; Emit (result ~turn_id:"interrupted-turn" "INTERRUPTED") ]
      (fun cli_path ->
        match run_keeper_turn ~base_path ~cli_path ~goal:"NEWER"
          ~on_event:(function
            | Agent_core.Types.MessageStop ->
              observed_terminal_event := true;
              raise Keeper_registry_types.Operator_interrupt
            | _ -> ()) () with
        | exception exn when Keeper_registry_types.is_operator_interrupt exn -> ()
        | exception exn -> fail (Printexc.to_string exn)
        | Ok _ | Error _ -> fail "operator interrupt was converted to a provider result");
    check bool "native terminal callback was reached" true !observed_terminal_event;
    let restored = load_state base_path in
    check bool "operator interruption restores prior settlement" true
      (restored.phase = original.phase);
    (match restored.last_transient_release with
     | Some release ->
       check bool "typed owner stop was recorded" true
         (release.failure = Owner_stopped_turn)
     | None -> fail "owner stop release evidence was not persisted");
    let resumed =
      Keeper_direct_checkpoint_continuation.For_testing.prepare_official_resume
        ~observed ~expected:(Some restored) |> Result.get_ok in
    check string "previous checkpoint remains resumable" observed.turn_id resumed.turn_id)
;;

(* The first turn of a conversation runs two calls. The model answers after the
   first result, and the stop comes right after the second one is sent. *)
let test_a_stopped_first_turn_is_resumed_without_the_results_it_read () =
  let base_path = temp_workspace () in
  let partial event = Yojson.Safe.to_string (`Assoc ["type", `String "stream_event";
    "session_id", `String "__SESSION__"; "parent_tool_use_id", `Null; "event", event]) in
  let begins id = Emit (partial (`Assoc ["type", `String "message_start";
    "message", `Assoc ["id", `String id; "model", `String "claude-fixture"]])) in
  let opens index kind = Emit (partial (`Assoc ["type", `String "content_block_start";
    "index", `Int index; "content_block", `Assoc ["type", `String kind; kind, `String ""]])) in
  let stops index = Emit (partial (`Assoc ["type", `String "content_block_stop"; "index", `Int index])) in
  let writes ~message_id index text =
    [ opens index "text"
    ; Emit (partial (`Assoc ["type", `String "content_block_delta"; "index", `Int index;
        "delta", `Assoc ["type", `String "text_delta"; "text", `String text]]))
    ; Emit (response_text ~turn_id:"stopped" ~message_id text)
    ; stops index ] in
  let prompt_marker = Filename.concat base_path "resumed-prompt.json" in
  let argv_marker = Filename.concat base_path "resumed-argv.jsonl" in
  let calls = ref 0 in
  let tool = Agent_core.Tool.create ~name:"masc_probe" ~description:"Record one effect"
    ~parameters:[{Agent_core.Types.name="marker";description="marker";param_type=String;required=true}]
    (fun _ ->
      incr calls;
      Ok {Agent_core.Types.content=Printf.sprintf "PROBE_RESULT_%d" !calls;
          content_blocks=None;_meta=None}) in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture
      ([ Emit_and_read mcp_initialize; Emit_and_read mcp_initialized_notification
       ; Emit_and_read mcp_list
       ; begins "asks-first" ]
       @ writes ~message_id:"asks-first" 0 "LOOKING"
       @ [ Emit_and_read (mcp_call_with_id "1")
         (* The second response opens with thinking the client leaves empty,
            calls the tool, and writes on after that call has its result. *)
         ; begins "asks-second"; opens 0 "thinking"; stops 0
         ; Emit_and_read (mcp_call_with_id "2") ]
       @ writes ~message_id:"asks-second" 2 "LOOKING AGAIN"
       @ [ Emit (result ~turn_id:"stopped" "LOOKING AGAIN") ])
      (fun cli_path ->
        match run_keeper_turn ~tools:[tool] ~base_path ~cli_path ~goal:"FIRST_GOAL"
          ~on_event:(function
            | Agent_core.Types.MessageStop -> raise Keeper_registry_types.Operator_interrupt
            | _ -> ()) () with
        | exception exn when Keeper_registry_types.is_operator_interrupt exn -> ()
        | exception exn -> fail (Printexc.to_string exn)
        | Ok _ | Error _ -> fail "the stop did not come out");
    check int "both calls ran" 2 !calls;
    let session_id =
      match (load_state base_path).phase with
      | Settled { session_id; turn_id = _ } -> session_id
      | Ready | Start _ | Active _ | Turn_inflight _ | Recovery_required _ ->
        fail "the stopped turn did not leave its conversation" in
    with_fixture ~prompt_marker ~argv_marker
      [ Emit (assistant ~turn_id:"resumed" "DONE"); Emit (result ~turn_id:"resumed" "DONE") ]
      (fun cli_path ->
        match run_keeper_turn ~tools:[tool] ~base_path ~cli_path ~goal:"SECOND_GOAL" () with
        | Ok turn -> check string "the same conversation" session_id turn.session_id
        | Error error -> fail (Agent_core.Error.to_string error));
    let argv = In_channel.with_open_bin argv_marker In_channel.input_all in
    check bool "the client resumed it" true
      (String_util.contains_substring argv ("--resume=" ^ session_id));
    let prompt =
      content_of_wire_message (In_channel.with_open_bin prompt_marker In_channel.input_all) in
    check bool "the result the model had not answered after goes out again" true
      (String_util.contains_substring prompt "PROBE_RESULT_2");
    check bool "the result it had read does not" false
      (String_util.contains_substring prompt "PROBE_RESULT_1"))
;;

let test_blank_completion_completes_and_keeps_session () =
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture
      [Emit (assistant ~turn_id:"blank" ""); Emit (result ~turn_id:"blank" "")]
      (fun cli_path ->
        (match run_keeper_turn ~base_path ~cli_path ~goal:"Reply to this request"
            ~accept:Keeper_tooling.Response.accepts_response () with
         | Ok _ -> ()
         | Error error ->
           fail ("a blank completion did not complete the turn: "
                 ^ Agent_core.Error.to_string error));
        let module Store = Keeper_official_client_session_store in
        let binding = load_state base_path in
        let settled_session = match binding.phase with
          | Store.Settled {session_id; turn_id = "blank"} -> session_id
          | _ -> fail "blank response was misclassified as protocol recovery" in
        match Store.plan_claim ~expected:(Some binding) ~client_kind:Claude_code
                ~runtime_id:"claude.claude-fixture" with
        | Ok {previous_settlement = Some previous; _} ->
            check string "next turn resumes the completed session"
              settled_session previous.session_id
        | _ -> fail "next turn would abandon the resumable session"));
  List.iter (fun result_field ->
    let base_path = temp_workspace () in
    Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
      let fields = result ~turn_id:"missing" "" |> Yojson.Safe.from_string
        |> Yojson.Safe.Util.to_assoc |> List.remove_assoc "result" in
      let terminal = Yojson.Safe.to_string (`Assoc (fields @ result_field)) in
      with_fixture [Emit (assistant ~turn_id:"missing" ""); Emit terminal]
        (fun cli_path ->
          check bool "missing or malformed result still fails" true
            (Result.is_error (run_keeper_turn ~base_path ~cli_path ~goal:"Reply" ()));
          match (load_state base_path).phase with
          | Recovery_required {failure = Protocol_failed; _} -> ()
          | _ -> fail "missing or malformed completion lost its protocol classification")))
    [[]; ["result", `Null]; ["result", `Int 7]]
;;

let test_keeper_settles_and_resumes () =
  let effect_count = ref 0 in
  let tool = Agent_core.Tool.create ~name:"masc_probe" ~description:"Record one effect"
    ~parameters:[{Agent_core.Types.name="marker";description="marker";param_type=String;required=true}]
    (fun _ -> incr effect_count;
      Ok {Agent_core.Types.content="completed official effect";content_blocks=None;_meta=None}) in
  let base_path = temp_workspace () in
  let system_marker = Filename.concat base_path "resume-system.txt" in
  let native_history = [message User "Native correction after the official turn";
    Agent_core.Types.make_message ~role:Tool [Agent_core.Types.ToolResult
      {tool_use_id="native-call";content="completed native effect";outcome=Tool_succeeded;
       json=Some (`Assoc ["receipt",`String "native-proof"]);content_blocks=None}]] in
  let prompt_marker = Filename.concat base_path "resume-prompt.json" in
  let start_system_marker = Filename.concat base_path "start-system.txt" in
  (* The two messages the host composes for each turn: the per-turn context
     carrier and the Librarian working state. *)
  let carrier : Agent_core.Types.message =
    { origin = Llm_provider.Types.System_context;  role = System
    ; content = [ Text "MASC_TURN_CONTEXT memory revision 903" ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  let working_state : Agent_core.Types.message =
    { origin = Llm_provider.Types.Agent_instruction;  role = System
    ; content = [ Text "MASC_WORKING_STATE two asks answered" ]
    ; name = None
    ; tool_call_id = None
    ; metadata = Runtime_model_input_tail_window.working_state_metadata
    }
  in
  let rendered (message : Agent_core.Types.message) =
    Keeper_official_client_host.history_role_label message.role
    ^ Keeper_official_client_host.encode_history_message message
  in
  let has_canonical_snapshot wire =
    String_util.contains_substring wire "masc.official-client-canonical-context.v1"
  in
  (* What each turn reported about its own model input. The start/resume split
     the rest of this test pins on the wire has to be the same split the
     record carries, or the metrics row describes a request that was not
     sent. *)
  let reports = ref [] in
  let on_request_attribution ~runtime_id:_ ~tools:_ ~transmitted =
    reports := transmitted :: !reports
  in
  let reported_input () =
    match !reports with
    | [ latest ] -> latest
    | other ->
      fail
        (Printf.sprintf
           "expected exactly one input report for the turn, got %d"
           (List.length other))
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         ~system_marker:start_system_marker
         [ Emit_and_read mcp_initialize; Emit_and_read mcp_initialized_notification;
           Emit_and_read mcp_list; Emit_and_read mcp_call;
           Emit (assistant ~turn_id:"turn-1" "MASC_CLAUDE_FIRST")
         ; Emit (result ~turn_id:"turn-1" "MASC_CLAUDE_FIRST")
         ]
         (fun cli_path ->
           match
             run_keeper_turn
               ~tools:[tool]
               ~initial_messages:
                 [ message User "earlier user"; message Assistant "earlier assistant"
                 ; carrier ]
               ~base_path
               ~cli_path
               ~goal:"FIRST_GOAL"
               ~on_request_attribution
               ()
           with
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok turn ->
             check string
               "first response"
               "MASC_CLAUDE_FIRST"
               (keeper_response_text turn);
             check int "first turn" 1 turn.turns);
       (* A start renders the whole prepared list into the prompt, so the
          record may attribute it. *)
       (match reported_input () with
        | Keeper_official_client_host.Whole_input_transmitted messages ->
          check bool
            "a started conversation reports the history it rendered"
            true
            (List.length messages > 0)
        | Keeper_official_client_host.Held_by_client_session ->
          fail "a started conversation reported nothing to attribute");
       (* A start still writes the composed context into the system prompt
          the client records for the session. *)
       let start_system_wire =
         In_channel.with_open_bin start_system_marker In_channel.input_all
       in
       check bool "a start's system prompt carries the turn context" true
         (String_util.contains_substring start_system_wire
            (Keeper_official_client_host.encode_history_message carrier));
       check bool "a start's system prompt carries no canonical snapshot" false
         (has_canonical_snapshot start_system_wire);
       (match (load_state base_path).context_frontier with
        | Some { delivery = Prepared_start_context; _ } -> ()
        | Some _ | None -> fail "a start did not record its prepared context");
       reports := [];
       let first = load_state base_path in
       let session_id =
         match first.phase with
         | Settled { session_id; turn_id = "turn-1" } -> session_id
         | _ -> fail "first Claude Code turn did not settle"
       in
       with_fixture
         ~prompt_marker ~system_marker
         [ Emit (assistant ~turn_id:"turn-2" "MASC_CLAUDE_SECOND")
         ; Emit (result ~turn_id:"turn-2" "MASC_CLAUDE_SECOND")
         ]
         (fun cli_path ->
           match
             run_keeper_turn
               ~tools:[tool]
               ~initial_messages:(carrier :: working_state :: native_history)
               ~system_prompt:"Updated core instructions"
               ~base_path
               ~cli_path
               ~goal:"SECOND_GOAL"
               ~on_request_attribution
               ()
           with
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok turn ->
             check string "session identity" session_id turn.session_id;
             check int "resumed turn" 2 turn.turns;
             check string
               "second response"
               "MASC_CLAUDE_SECOND"
               (keeper_response_text turn));
       let input = open_in_bin prompt_marker in
       let raw =
         Fun.protect ~finally:(fun () -> close_in input) (fun () -> input_line input)
       in
       (* Claude Code resumes with the system prompt it recorded at the
          session's first launch, so what changed since the session last held
          it rides in front of the resume prompt and the conversation the
          session holds is not sent again. The start put the unchanged turn
          context in the session, so only the new working state goes. *)
       let resume_prompt = content_of_wire_message raw in
       check string "resume prompt carries only the context the session lacks"
         (rendered working_state ^ "\n\nSECOND_GOAL") resume_prompt;
       check bool "resume prompt does not replay the conversation" false
         (String_util.contains_substring resume_prompt "Native correction");
       let system_wire = In_channel.with_open_bin system_marker In_channel.input_all in
       let scoped_path = In_channel.with_open_bin (system_marker ^ ".path") In_channel.input_all in
       check bool "replacement context file removed after child settles" false (Sys.file_exists scoped_path);
       check bool "core instructions lead the resume system prompt" true
         (String.starts_with ~prefix:"Updated core instructions" system_wire);
       check bool "resume system prompt carries no canonical snapshot" false
         (has_canonical_snapshot system_wire);
       check bool "resume system prompt carries no conversation" false
         (String_util.contains_substring system_wire "Native correction");
       check bool "resume system prompt carries no composed context" false
         (String_util.contains_substring system_wire "MASC_TURN_CONTEXT"
          || String_util.contains_substring system_wire "MASC_WORKING_STATE");
       (match reported_input () with
        | Keeper_official_client_host.Held_by_client_session -> ()
        | Keeper_official_client_host.Whole_input_transmitted _ ->
          fail "a resume reported the conversation the vendor session holds as sent");
       check int "resumed context does not repeat official tool effect" 1 !effect_count;
       let second = load_state base_path in
       let held_contexts (state : Keeper_official_client_session_store.t) =
         match state.context_frontier with
         | Some { held_context; _ } ->
           List.map
             (fun (held : Keeper_official_client_session_store.held_context) ->
                held.context)
             held_context
         | None -> fail "no context frontier"
       in
       (match second.context_frontier with
        | Some {acknowledged_turn=Some receipt;delivery=Held_by_vendor_session;message_count;_} ->
          check string "frontier bound to resumed vendor turn" "turn-2" receipt.turn_id;
          check int "frontier counts the canonical history, not the composed context"
            (List.length native_history) message_count
        | Some _ | None -> fail "a resume did not record that the vendor session holds the context");
       check bool "the session holds exactly the turn context and working state" true
         (List.sort Stdlib.compare (held_contexts second)
          = List.sort Stdlib.compare
            [ Keeper_official_client_session_store.Context_carrier
            ; Keeper_official_client_session_store.Librarian_working_state
            ]);
       check int "durable cumulative turns" 2 second.turn_count;
       (match second.phase with
        | Settled { session_id = settled_session; turn_id = "turn-2" } ->
          check string "settled session" session_id settled_session
        | _ -> fail "resumed Claude Code turn did not settle");
       (* Nothing changed, so the third turn sends the goal alone. The client
          compacts the conversation during it, so the copies it held are a
          summary afterwards and the settlement records that it holds none. *)
       with_fixture
         ~prompt_marker
         [ Emit compact_boundary
         ; Emit (assistant ~turn_id:"turn-3" "MASC_CLAUDE_THIRD")
         ; Emit (result ~turn_id:"turn-3" "MASC_CLAUDE_THIRD")
         ]
         (fun cli_path ->
           match
             run_keeper_turn
               ~tools:[tool]
               ~initial_messages:(carrier :: working_state :: native_history)
               ~system_prompt:"Updated core instructions"
               ~base_path
               ~cli_path
               ~goal:"THIRD_GOAL"
               ()
           with
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok turn -> check string "third turn session" session_id turn.session_id);
       let third_prompt =
         let input = open_in_bin prompt_marker in
         Fun.protect ~finally:(fun () -> close_in input) (fun () ->
           content_of_wire_message (input_line input))
       in
       check string "an unchanged context is not sent again" "THIRD_GOAL" third_prompt;
       check bool "a compacted session holds no carried context" true
         (held_contexts (load_state base_path) = []))
;;

(* Claude Code takes a changed tool list in a running conversation, so the
   Keeper goes on in it. *)
let test_a_changed_tool_list_keeps_the_conversation () =
  let base_path = temp_workspace () in
  let tool ?(description = "Return a fixture marker") name =
    Agent_core.Tool.create ~name ~description ~parameters:[]
      (fun _ ->
        Ok { Agent_core.Types.content = "unused"; content_blocks = None; _meta = None })
  in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture
      [ Emit (assistant ~turn_id:"turn" "ANSWER")
      ; Emit (result ~turn_id:"turn" "ANSWER")
      ]
      (fun cli_path ->
        let session tools =
          match run_keeper_turn ~tools ~base_path ~cli_path ~goal:"GO" () with
          | Ok turn -> turn.session_id
          | Error error -> fail (Agent_core.Error.to_string error)
        in
        let first = session [ tool "probe_a" ] in
        List.iter
          (fun (label, tools) -> check string label first (session tools))
          [ "a tool came", [ tool "probe_a"; tool "probe_b" ]
          ; "a tool went", [ tool "probe_b" ]
          ; "a text changed", [ tool ~description:"Another text" "probe_b" ]
          ]))
;;

(* The historical task reference only exists on a resume of the operation's
   own vendor session, so it has to ride in the resume prompt too: the system
   prompt file it used to land in is not what a resumed session reads. *)
let test_resume_prompt_carries_the_task_reference () =
  let reference : Agent_core.Types.message =
    { (Agent_core.Types.system_msg "MASC_TASK_REFERENCE") with
      metadata = [ "masc_official_historical_task", `String "v1" ] }
  in
  let carrier : Agent_core.Types.message =
    { origin = Llm_provider.Types.System_context;  role = System
    ; content = [ Text "MASC_TURN_CONTEXT" ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  check bool "the reference is recognised" true
    (Keeper_official_task_reference.is_reference reference);
  let rendered (message : Agent_core.Types.message) =
    Keeper_official_client_host.history_role_label message.role
    ^ Keeper_official_client_host.encode_history_message message
  in
  check string "reference, then turn context, then the goal; history left out"
    (rendered reference ^ "\n\n" ^ rendered carrier ^ "\n\nGOAL")
    (Keeper_official_client_host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:[]
       [ reference; message User "held by the vendor session"; carrier ])
      .prompt
;;

(* A resumed session stores every prompt it is sent. With the carrier's typed
   blocks named, a block goes out only when the session does not hold the
   same bytes, the ones sent together read as one carrier, and an operator
   note goes out every time it is composed. *)
let test_resume_prompt_sends_only_changed_blocks () =
  let blocks texts =
    [ Prompt_block_id.Memory_os_recall, List.nth texts 0
    ; Prompt_block_id.Dynamic_context, List.nth texts 1
    ; Prompt_block_id.Temporal_summary, List.nth texts 2
    ; Prompt_block_id.Operator_note, List.nth texts 3
    ; Prompt_block_id.Librarian_working_context, List.nth texts 4
    ]
  in
  let turn texts =
    let blocks = blocks texts in
    let assembled = String.concat "\n\n" (List.map snd blocks) in
    let carrier : Agent_core.Types.message =
      { origin = Llm_provider.Types.System_context;  role = System
      ; content = [ Text assembled ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    in
    ( Some
        (Keeper_context_assembly.assemble ~dynamic_context_partition:None ~existing_extra_system_context:None ~blocks)
    , [ message User "held by the vendor session"; carrier ] )
  in
  let rendered_blocks texts =
    Keeper_official_client_host.history_role_label Agent_core.Types.System
    ^ Keeper_official_client_host.encode_history_message
        ({ origin = Llm_provider.Types.System_context;  role = System
         ; content = [ Text (String.concat "\n\n" texts) ]
         ; name = None
         ; tool_call_id = None
         ; metadata = []
         }
         : Agent_core.Types.message)
  in
  let composed_context, messages = turn [ "MEMORY"; "DYNAMIC"; "CLOCK 1"; "NOTE"; "LIBRARIAN 1" ] in
  let held = Keeper_official_client_host.start_held_context ~turn_observation:None ?composed_context messages in
  check int "a start holds every block except the note" 4 (List.length held);
  let composed_context, messages = turn [ "MEMORY"; "DYNAMIC"; "CLOCK 1"; "NOTE"; "LIBRARIAN 2" ] in
  let librarian_delivery =
    Keeper_official_client_host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held ?composed_context messages
  in
  check string "a Librarian revision does not replay unchanged ordinary Recall"
    (rendered_blocks [ "NOTE"; "LIBRARIAN 2" ] ^ "\n\nGOAL")
    librarian_delivery.prompt;
  let composed_context, messages = turn [ "MEMORY"; "DYNAMIC"; "CLOCK 2"; "NOTE"; "LIBRARIAN 1" ] in
  let delivery =
    Keeper_official_client_host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held ?composed_context messages
  in
  check string "the changed clock and the note go; held blocks stay out"
    (rendered_blocks [ "CLOCK 2"; "NOTE" ] ^ "\n\nGOAL")
    delivery.prompt;
  let composed_context, messages = turn [ "MEMORY 2"; "DYNAMIC"; "CLOCK 2"; "NOTE"; "LIBRARIAN 1" ] in
  check string "the session now holds the clock it was sent"
    (rendered_blocks [ "MEMORY 2"; "NOTE" ] ^ "\n\nGOAL")
    (Keeper_official_client_host.resume_prompt ~turn_observation:None
       ~goal:"GOAL" ~held:delivery.held_context ?composed_context messages)
      .prompt;
  let _, messages = turn [ "MEMORY 2"; "DYNAMIC"; "CLOCK 2"; "NOTE"; "LIBRARIAN 1" ] in
  check bool "a carrier its assembly does not name is carried whole" true
    (String_util.contains_substring
       (Keeper_official_client_host.resume_prompt ~turn_observation:None
          ~goal:"GOAL" ~held:delivery.held_context messages)
         .prompt
       "DYNAMIC")
;;

(* A turn that sends the whole carrier supersedes the block digests the
   session held: its latest copy of every block is inside that carrier. When
   the next turn composes the earlier blocks again, none of them is held. *)
let test_whole_carrier_supersedes_held_blocks () =
  let blocks texts =
    [ Prompt_block_id.Memory_os_recall, List.nth texts 0
    ; Prompt_block_id.Dynamic_context, List.nth texts 1
    ]
  in
  let carrier_of assembled : Agent_core.Types.message =
    { origin = Llm_provider.Types.System_context;  role = System
    ; content = [ Text assembled ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  let turn texts =
    let blocks = blocks texts in
    let assembled = String.concat "\n\n" (List.map snd blocks) in
    ( Some
        (Keeper_context_assembly.assemble ~dynamic_context_partition:None ~existing_extra_system_context:None ~blocks)
    , [ message User "held by the vendor session"; carrier_of assembled ] )
  in
  let rendered texts =
    Keeper_official_client_host.history_role_label Agent_core.Types.System
    ^ Keeper_official_client_host.encode_history_message
        (carrier_of (String.concat "\n\n" texts))
  in
  let composed_context, messages = turn [ "RECALL A"; "DYNAMIC" ] in
  let held = Keeper_official_client_host.start_held_context ~turn_observation:None ?composed_context messages in
  (* The assembly is not named, so the carrier goes whole. *)
  let _, messages = turn [ "RECALL B"; "DYNAMIC" ] in
  let whole =
    Keeper_official_client_host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held messages
  in
  check string "the unnamed carrier is sent whole"
    (rendered [ "RECALL B"; "DYNAMIC" ] ^ "\n\nGOAL")
    whole.prompt;
  let composed_context, messages = turn [ "RECALL A"; "DYNAMIC" ] in
  check string "every block goes again after the whole carrier"
    (rendered [ "RECALL A"; "DYNAMIC" ] ^ "\n\nGOAL")
    (Keeper_official_client_host.resume_prompt ~turn_observation:None
       ~goal:"GOAL" ~held:whole.held_context ?composed_context messages)
      .prompt
;;

let assembly_hooks assembly =
  let module A = Keeper_context_assembly in
  {Agent_core.Hooks.empty with before_turn_params=Some (function
    | Agent_core.Hooks.BeforeTurnParams {current_params;_} ->
      Agent_core.Hooks.AdjustParams {current_params with
        extra_system_context=assembly.A.extra_system_context;
        system_prompt_override=A.system_prompt_override
          ~previous:current_params.system_prompt_override assembly}
    | BeforeTurn _ | AfterTurn _ | AfterRestoredTurn _ | PreToolUse _ | PostToolUse _ | PostToolUseFailure _
    | OnStop _ | OnError _ | OnToolError _ -> Agent_core.Hooks.Continue)}
;;

(* Compare the observed delivery with the actual two inputs to the client.
   A compaction during the second turn invalidates the next holding and
   cannot retroactively change what was sent on the second. *)
let test_recall_across_compaction () =
  let module D = Runtime_prompt_delivery in
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    let marker = "ORIGINAL-MEMORY-ITEM" in
    let assembly =
      Keeper_context_assembly.assemble ~dynamic_context_partition:None
        ~existing_extra_system_context:None ~blocks:[ Prompt_block_id.Memory_os_recall, marker ]
    in
    let send turn_id ~compact =
      let path part = Filename.concat base_path (turn_id ^ part) in
      let system_marker = path ".system" and prompt_marker = path ".input" in
      let events =
        (if compact then [ Emit compact_boundary ] else [])
        @ [ Emit (assistant ~turn_id "ANSWER"); Emit (result ~turn_id "ANSWER") ]
      in
      with_fixture ~system_marker ~prompt_marker events (fun cli_path ->
        let attempt =
          run_direct_attempt ~hooks:(assembly_hooks assembly)
            ~librarian_front:Keeper_turn_continuity.No_read_end
            ~composed_context:(fun () -> Some assembly)
            ~system_prompt:"BASE" ~base_path ~cli_path ~goal:"OWNER" ~tools:[] ()
        in
        match attempt.result with
        | Error error -> fail (Agent_core.Error.to_string error)
        | Ok result ->
          let receipt =
            match (Option.get result.runtime_observation).client_session with
            | Some (Claude_code_session delivery) -> delivery
            | Some (Codex_resume _ | Codex_start _ | Acp_session _) | None -> fail "no Claude Code delivery"
          in
          let system = In_channel.with_open_bin system_marker In_channel.input_all in
          let user = In_channel.with_open_bin prompt_marker input_line |> content_of_wire_message in
          check bool "only the turn with a boundary recorded one" compact receipt.compacted;
          let carries text = String_util.contains_substring text marker in
          receipt.mode, carries system, carries user)
    in
    (match send "first" ~compact:false with
     | D.Start, true, false -> ()
     | _ -> fail "the start must put the new memory in System");
    let resume turn_id ~compact expected =
      match send turn_id ~compact with
      | D.Resume blocks, false, sent ->
        check bool "User transmission and memory decision agree" true
          (List.assoc_opt Prompt_block_id.Memory_os_recall blocks = Some expected
           && sent = (expected = D.Whole))
      | _ -> fail "expected a resume without memory in the System file"
    in
    resume "second" ~compact:true D.Held;
    resume "third" ~compact:false D.Whole)
;;

(* Capture the actual first-launch System file and stdin User packet at the
   official process boundary. The fixture CLI does not model vendor System
   retention: avoiding the standing event is proved by the submitted bytes. *)
let test_start_authority_is_user_context_not_standing_system () =
  let module A = Keeper_context_assembly in
  let module Host = Keeper_official_client_host in
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    let librarian_front = Keeper_turn_continuity.No_read_end in
    let goal_text = "GOAL revision-current measurement=1/4" in
    let first_event = "Approved task-first vrf-first human_operator operator-first" in
    let new_event = "Rejected task-other vrf-new human_operator operator-second" in
    List.iteri (fun index event ->
      let system_marker = Filename.concat base_path (Printf.sprintf "authority-system-%d" index) in
      let prompt_marker = Filename.concat base_path (Printf.sprintf "authority-input-%d" index) in
      let assembly = A.assemble ~dynamic_context_partition:None ~existing_extra_system_context:None
          ~blocks:(Option.to_list
            (Option.map (fun text -> Prompt_block_id.Completion_authority, text) event))
        |> A.with_system_observations ~base_text:"BASE" ~observations:[A.Active_goals goal_text] in
      let reads = ref 0 in
      let hooks = assembly_hooks assembly in
      with_fixture ~system_marker ~prompt_marker
        [Emit (assistant ~turn_id:(string_of_int index) "ANSWER");
         Emit (result ~turn_id:(string_of_int index) "ANSWER")]
        (fun cli_path ->
          let attempt = run_direct_attempt ~hooks ~librarian_front
            ~composed_context:(fun () -> incr reads; Some assembly)
            ~system_prompt:"BASE" ~base_path ~cli_path ~goal:"OWNER" ~tools:[] () in
          (match attempt.result with
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok _ -> ());
          match Option.bind attempt.settled_session (fun state -> state.Keeper_official_client_session_store.context_frontier) with
          | Some frontier -> check bool "first Start then held Resume" (index > 0)
              (frontier.delivery = Keeper_official_client_session_store.Held_by_vendor_session)
          | None -> fail "actual adapter did not settle an input frontier");
      check int "actual adapter shares one post-hook issuer snapshot" 1 !reads;
      let system = In_channel.with_open_bin system_marker In_channel.input_all in
      let raw = In_channel.with_open_bin prompt_marker input_line in
      let user = content_of_wire_message raw in
      let standing = "BASE\n\n" ^ goal_text in
      check string "complete System is the standing prompt and excludes authority"
        standing system;
      let expected = match event with
        | None -> "OWNER"
        | Some text ->
          "SYSTEM:\n" ^ Host.encode_history_message
            { Agent_core.Types.origin = System_context; role = System; content = [ Text text ]
            ; name = None; tool_call_id = None; metadata = [] }
          ^ "\n\nOWNER" in
      check string "current event delivered once; absent event sends owner only" expected user;
      if index > 1 then check bool "later owner cannot borrow first approval keys" false
        (String_util.contains_substring user first_event))
      [Some first_event; Some first_event; None; Some new_event])
;;

(* Take the same account, one-shot protocol and received prompt that a
   System One order uses. Nothing in the fixture speaks a decision API. *)
let test_decision_order_asks_the_official_client () =
  let module Decisions = System_one_config in
  let module Client = System_one_client in
  let base_path = temp_workspace () in
  let prompt_marker = Filename.concat base_path "decision-prompt.json" in
  let config_path = Filename.concat base_path "runtime.toml" in
  let saved = Runtime_config_commit.For_testing.snapshot () in
  let startup = Runtime_startup_state.get () in
  Fun.protect ~finally:(fun () ->
    ignore (Runtime_exact_output_registry.unpublish ());
    Runtime_config_commit.For_testing.restore saved;
    Runtime_startup_state.set startup;
    cleanup_tree base_path) @@ fun () ->
  let turn_id = "decision-1" in
  let choice = {|{"review":"faithful"}|} in
  with_fixture ~prompt_marker [ Emit (assistant ~turn_id choice); Emit (result ~turn_id choice) ]
  @@ fun cli_path ->
  let text = Printf.sprintf {|
[providers.claude]
protocol = "claude-code"
command = %S
max-concurrent = 1
%s
[system_one]
order = "main"
context_review = true
|} cli_path (order_toml ~reasoning_effort:None ~model:"claude-fixture") in
  Fs_compat.save_file config_path text;
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  Eio_context.with_test_env ~net:(Eio.Stdenv.net env) ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
  @@ fun () ->
  Eio_context.set_env env;
  Runtime_account_access.For_testing.with_published (Host_tool { base_path }) @@ fun () ->
  Prompt_defaults.init ();
  (match Runtime.init_default ~config_path with Error detail -> fail detail | Ok () -> ());
  Server_runtime_bootstrap.publish_exact_output_registry ();
  let destinations =
    Decisions.lane_destinations ~account_request:Runtime_account_access.Operator_call
      (Decisions.current ()) Context_review
    |> require_ok Decisions.unavailable_reason_to_string
  in
  let question = System_one_types.Choice
      { instructions = "Does the summary keep the original request?"
      ; criteria = [ "faithful", None; "needs_revision", None ] } in
  let state = `Assoc [ "source_id", `String "chosen-42" ] in
  let received =
    Client.evaluate ~clock ~destinations ~state ~questions:[ "review", question ] ()
    |> require_ok Client.failure_to_string
  in
  let prompt = Fs_compat.load_file prompt_marker |> content_of_wire_message in
  check bool "the official client received this decision's input" true
    (String_util.contains_substring prompt "chosen-42");
  check string "the receipt identifies the exact submitted client prompt"
    (Agent_core_sha256.hex prompt) received.request_body_sha256;
  check string "the registered model answered" "claude-fixture" received.response.model;
  match received.response.answers with
  | [ "review", System_one_types.Model_choice "faithful" ] -> ()
  | _ -> fail "the label returned by the official client was not the decision"
;;

(* After a size refusal the previous proposal can give way to its reference.
   Observe both actual requests on the CLI. *)
let test_fork_capacity_reprojection_reaches_cli_input () =
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    let hooks, on_memory_capacity_refusal = Fork_history_retry_fixture.create () in
    let first_system_marker = Filename.concat base_path "memory-first-system" in
    let second_system_marker = Filename.concat base_path "memory-second-system" in
    let first_prompt_marker = Filename.concat base_path "memory-first-input" in
    let second_prompt_marker = Filename.concat base_path "memory-second-input" in
    with_fixture_sequence ~first_system_marker ~second_system_marker
      ~first_prompt_marker ~second_prompt_marker
      [Emit blocking_limit_diagnostic;Emit blocking_limit_result]
      [Emit (assistant ~turn_id:"memory-recovered" "RECOVERED");
       Emit (result ~turn_id:"memory-recovered" "RECOVERED")]
      (fun cli_path ->
        let attempt = run_direct_attempt ~hooks
            ~on_memory_capacity_refusal
            ~base_path ~cli_path ~goal:"MEMORY_CAPACITY_GOAL" ~tools:[] () in
        match attempt.result with
        | Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error));
    let read path = In_channel.with_open_bin path In_channel.input_all in
    (* Start transmits composed context through --system-prompt-file.
       Stdin carries the current goal. *)
    let first = read first_system_marker and second = read second_system_marker in
    let second_input = read second_prompt_marker in
    check bool "the CLI received a strictly smaller system context" true (String.length second < String.length first);
    check bool "the first CLI request carries the previous proposal" true
      (String_util.contains_substring first Fork_history_retry_fixture.original);
    check bool "only the reference survives alongside the current proposal" true
      (String_util.contains_substring second Fork_history_retry_fixture.reduced);
    check bool "the retired text does not survive on retry" false
      (String_util.contains_substring second Fork_history_retry_fixture.previous);
    check bool "the user's goal survives the reduction" true
      (String_util.contains_substring second_input "MEMORY_CAPACITY_GOAL"))
;;

let test_provider_terminal_after_repeated_reads_keeps_root_context () =
  let base_path = temp_workspace () in
  let calls = ref 0 in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         ([Emit parent_tool_assistant; Emit child_tool_assistant; Emit child_tool_result]
          @ repeated_read_frames
          @ [Emit (result ~turn_id:"turn-read-complete" "READS_COMPLETE")]) (fun cli_path ->
         let attempt =
           run_direct_attempt
             ~base_path
             ~cli_path
             ~goal:"REPEAT_TOOL"
             ~tools:[ repeated_tool ~on_call:(fun () -> incr calls) () ]
             ()
         in
         (match attempt.result with
          | Error error -> fail (Agent_core.Error.to_string error)
          | Ok result ->
            (match result.runtime_observation with
             | Some {request_context=Some context; _} ->
                 check int "terminal retains observed root occupancy after child activity" 205
                   context.input_tokens
             | _ -> fail "terminal dropped observed root request context");
            (match result.stop_reason with
             | Runtime_agent.Completed _ -> ()
             | _ -> fail "actual provider terminal did not complete the read turn"));
         check int "each same read executes before the explicit terminal" 3 !calls;
         match
           (load_state ~keeper_name:"claude-pre-dispatch" base_path).phase
         with
         | Settled { turn_id; _ } ->
           check
             string
             "durable turn identity comes from the actual provider terminal"
             "turn-read-complete"
             turn_id
         | _ -> fail "provider terminal did not settle durable state"))
;;

let test_typed_terminal_stop_records_pre_result_turn_identity () =
  let base_path = temp_workspace () in
  (* This state is the fixture's explicit terminal-producer port. No external
     effect or durable stimulus is manufactured by this test. The real Host
     consumes its typed deferral and must settle before a vendor result UUID. *)
  let producer_state = ref Keeper_tools_agent_core.Terminal_effect_open in
  let calls = ref 0 in
  let terminal_tool = Agent_core.Tool.create
    ~descriptor:(Agent_core.Tool.terminal_descriptor
      Agent_core.Tool_contract.Proven_pre_effect)
    ~name:"masc_probe" ~description:"Defer at the fixture terminal boundary"
    ~parameters:[{Agent_core.Types.name="marker";description="Fixture marker";
      param_type=String;required=true}]
    (fun _ ->
      incr calls;
      producer_state := Keeper_tools_agent_core.Deferred_tool_result;
      Ok {Agent_core.Types.content="FIXTURE_DEFERRED";content_blocks=None;_meta=None})
  in
  let terminal_fixture =
    [ Emit parent_tool_assistant; Emit child_tool_assistant; Emit child_tool_result
    ; Emit_and_read mcp_initialize; Emit_and_read mcp_initialized_notification
    ; Emit_and_read mcp_list; Emit_and_read (mcp_call_with_id "terminal-1") ]
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture terminal_fixture (fun cli_path ->
         let attempt =
           run_direct_attempt
             ~terminal_effect_state:(fun () -> !producer_state)
             ~base_path ~cli_path ~goal:"TYPED_TERMINAL" ~tools:[terminal_tool] ()
         in
         (match attempt.result with
          | Error error -> fail (Agent_core.Error.to_string error)
          | Ok result ->
            check int "one explicitly terminal invocation reaches the Host" 1 !calls;
            (match result.runtime_observation with
             | Some {request_context=Some context;_} ->
               check int "host stop retains root occupancy after child activity"
                 205 context.input_tokens
             | _ -> fail "host stop dropped root request context");
            (match result.stop_reason with
             | Runtime_agent.Yielded_to_durable_stimulus _ -> ()
             | Runtime_agent.Completed _
             | Rolled_over _
             | InputRequired _ ->
               fail "typed terminal deferral did not settle the host boundary"));
         match (load_state ~keeper_name:"claude-pre-dispatch" base_path).phase with
         | Settled {session_id;turn_id;_} ->
           check string "deterministic pre-result turn identity"
             (Keeper_claude_code_runtime.For_testing.host_stop_turn_identity
                ~session_id ~turn_count:1) turn_id
         | _ -> fail "typed terminal boundary did not settle durable state"))
;;

let test_post_tool_hook_failure_survives_provider_terminal () =
  let base_path = temp_workspace () in
  let hooks =
    { Agent_core.Hooks.empty with
      post_tool_use =
        Some
          (fun _ ->
             raise (Failure "post-tool fixture terminal failure"))
    }
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         (repeated_read_frames
          @ [Emit (assistant ~turn_id:"turn-hook-complete" "READS_COMPLETE");
             Emit (result ~turn_id:"turn-hook-complete" "READS_COMPLETE")])
         (fun cli_path ->
         let attempt =
           run_direct_attempt
             ~hooks
             ~base_path
             ~cli_path
             ~goal:"REPEAT_FAILED_HOOK"
             ~tools:[ repeated_tool () ]
             ()
         in
         match attempt.result with
         | Ok _ -> fail "provider terminal hid the terminal hook failure"
         | Error error ->
           check bool
             "terminal hook detail survives"
             true
             (String_util.contains_substring
                (Agent_core.Error.to_string error)
                "post-tool fixture terminal failure")))
;;

let test_actual_start_demotes_arguments_but_resume_keeps_them_held () =
  let module F = Argument_start_fixture in
  List.iter (fun enabled ->
    let base_path = temp_workspace () in
    Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
      let before = F.snapshot () in
      let reader = F.reader base_path in
      let tools = if enabled then [reader] else [] in
      let first_prompt_marker = Filename.concat base_path "argument-start.json" in
      let second_prompt_marker = Filename.concat base_path "argument-resume.json" in
      let lines turn = [Emit (assistant ~turn_id:turn "ARGUMENT_OK");
                        Emit (result ~turn_id:turn "ARGUMENT_OK")] in
      with_fixture_sequence ~first_prompt_marker ~second_prompt_marker
        (lines "argument-turn-1") (lines "argument-turn-2") (fun cli_path ->
          let transmissions = ref [] in
          let run seed =
            let attempt = run_direct_attempt ~base_path ~cli_path ~goal:"Continue the work"
              ~tools ?argument_source:(F.source ~base_path ~keeper_name:"claude-pre-dispatch" seed)
              ~initial_messages:F.history ~turn_start:(F.boundary seed)
              ~librarian_front:F.librarian_front
              ~on_transmitted_model_input:(fun input -> transmissions:=input :: !transmissions) () in
            match attempt.result with
            | Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error) in
          run F.seed;
          let envelopes = In_channel.with_open_bin first_prompt_marker In_channel.input_all
            |> content_of_wire_message |> Yojson.Safe.from_string
            |> Yojson.Safe.Util.member "history" |> Yojson.Safe.Util.to_list in
          F.check_start ~enabled ~reader envelopes;
          F.check_resume_did_not_store base_path;
          (* Same raw history, but its last closed cycle is now completed.
             A fresh memo would store this distinct SHA if Resume projected it. *)
          run F.history;
          (match List.rev !transmissions with
           | [Keeper_official_client_host.Whole_input_transmitted _;
              Keeper_official_client_host.Held_by_client_session] -> ()
           | _ -> fail "expected one Start and one client-held Resume");
          let resumed = In_channel.with_open_bin second_prompt_marker In_channel.input_all
            |> content_of_wire_message in
          check bool "Resume does not resend the historical argument" false
            (String_util.contains_substring resumed (Yojson.Safe.to_string F.old_input));
          F.check_resume_did_not_store base_path;
          check bool "raw checkpoint source remains unchanged" true (F.snapshot ()=before))))
    [true;false]
;;

(* P0-5: Claude Code Resume overflow rollover must fire Restart_fresh even when
   local checkpoint history has 0 atoms, and commit a Keeper_compaction anchor
   on rollover whenever evicted history exists. *)
let test_p0_5_resume_overflow_zero_atoms_and_anchor_commit () =
  let run_case ~label ~initial_messages ~expect_anchor =
    let base_path = temp_workspace () in
    Fun.protect
      ~finally:(fun () -> cleanup_tree base_path)
      (fun () ->
         let turn1 =
           [ Emit (assistant ~turn_id:"turn-1" "SETTLED_TURN_ONE")
           ; Emit (result ~turn_id:"turn-1" "SETTLED_TURN_ONE")
           ]
         in
         let turn2_resume_overflow =
           [ Emit blocking_limit_diagnostic
           ; Emit blocking_limit_result
           ]
         in
         let turn2_fresh_retry =
           [ Emit (assistant ~turn_id:"turn-2-fresh" "RECOVERED_FRESH_ROLLOVER")
           ; Emit (result ~turn_id:"turn-2-fresh" "RECOVERED_FRESH_ROLLOVER")
           ]
         in
         with_fixture_sequence
           ~later_lines:[ turn2_fresh_retry ]
           turn1
           turn2_resume_overflow
           (fun cli_path ->
              let attempt1 =
                run_direct_attempt
                  ~base_path ~cli_path ~initial_messages ~goal:"TURN_1" ~tools:[] ()
              in
              (match attempt1.result with
               | Ok _ -> ()
               | Error err -> fail (label ^ " turn 1 failed: " ^ Agent_core.Error.to_string err));
              let attempt2 =
                run_direct_attempt
                  ~base_path ~cli_path ~initial_messages ~goal:"TURN_2_AFTER_RESUME_OVERFLOW" ~tools:[] ()
              in
              (match attempt2.result with
               | Ok run_result ->
                 check string (label ^ ": rolled-over fresh start succeeded")
                   "RECOVERED_FRESH_ROLLOVER" (keeper_response_text run_result)
               | Error err ->
                 fail (label ^ " turn 2 failed instead of rolling over fresh: "
                       ^ Agent_core.Error.to_string err));
              (match attempt2.settled_session with
               | Some settled ->
                 check int (label ^ ": fresh rolled-over session settled at turn 1")
                   1 settled.turn_count
               | None -> fail (label ^ ": rolled-over turn did not settle a fresh session"));
              let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
              match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:"claude-pre-dispatch" with
              | Ok anchor ->
                check bool (label ^ ": compaction anchor presence matches evicted history")
                  expect_anchor (Option.is_some anchor)
              | Error err -> fail (Keeper_compaction.store_error_to_string err)))
  in
  run_case ~label:"zero-atom resume overflow" ~initial_messages:[] ~expect_anchor:false;
  (* When Resume overflows and the fresh Start keeps 100% of local history (dropped_atoms = 0),
     no compaction anchor may be committed over non-evicted messages. *)
  run_case
    ~label:"history resume overflow with 0 dropped atoms commits no anchor"
    ~initial_messages:
      [ message User "old user 1"
      ; message Assistant "old assistant 1"
      ; message User "old user 2"
      ; message Assistant "old assistant 2"
      ]
    ~expect_anchor:false;
  (* Real Start eviction (dropped_atoms > 0) commits an anchor covering ONLY the evicted
     prefix, never the kept tail turns. *)
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       let big_history =
         List.init 8 (fun idx ->
           message
             (if idx mod 2 = 0 then User else Assistant)
             (Printf.sprintf "claude-evict-%02d:%s" idx (String.make 2048 'q')))
       in
       let transmitted = ref [] in
       with_fixture_sequence
         [ Emit blocking_limit_diagnostic; Emit blocking_limit_result ]
         [ Emit (assistant ~turn_id:"turn-shrunk-evict" "SHRUNK_EVICT_OK")
         ; Emit (result ~turn_id:"turn-shrunk-evict" "SHRUNK_EVICT_OK")
         ]
         (fun cli_path ->
            let attempt =
              run_direct_attempt
                ~base_path
                ~cli_path
                ~initial_messages:big_history
                ~on_transmitted_model_input:(fun t -> transmitted := t :: !transmitted)
                ~goal:"SHRINK_START_EVICTION"
                ~tools:[]
                ()
            in
            (match attempt.result with
             | Ok run_result ->
               check string "shrunk Start answered" "SHRUNK_EVICT_OK"
                 (keeper_response_text run_result)
             | Error err -> fail ("shrunk Start failed: " ^ Agent_core.Error.to_string err));
            let kept_atoms =
              match !transmitted with
              | Keeper_official_client_host.Whole_input_transmitted msgs :: _ ->
                let non_preamble =
                  List.filter
                    (fun m -> not (Runtime_model_input_tail_window.is_synthetic_preamble m))
                    msgs
                in
                check bool "shrunk Start attaches compaction anchor" true
                  (List.exists Runtime_model_input_tail_window.is_compaction_anchor msgs);
                snd (Runtime_model_input_tail_window.annotate non_preamble)
              | _ -> fail "expected Whole_input_transmitted for shrunk Start"
            in
            let dropped_atoms = 8 - kept_atoms in
            check bool "real eviction dropped strictly between 1 and 7 atoms" true
              (dropped_atoms > 0 && dropped_atoms < 8);
            let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
            match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:"claude-pre-dispatch" with
            | Ok (Some anchor) ->
              check bool
                (Printf.sprintf "coverage (%s) ends at the last evicted atom (leading/%d)"
                   (Keeper_compaction_atom.coverage_to_string anchor.coverage)
                   (dropped_atoms - 1))
                true
                (anchor.coverage.through
                 = Some (Keeper_compaction_atom.Through_leading (dropped_atoms - 1)));
              let anchor_text =
                Agent_core.Types.text_of_message (Keeper_compaction.anchor_to_message anchor)
              in
              check bool "evicted anchor summary excludes kept tail turn 07" false
                (String_util.contains_substring anchor_text "claude-evict-07")
            | Ok None -> fail "expected compaction anchor on real Start eviction"
            | Error err -> fail (Keeper_compaction.store_error_to_string err)))
;;

(* #210 #3: Superseding Input_rejected(Bootstrap_floor_exceeded) must latch
   minimal_anchor_only across on_memory_retry so Attempt 2 never reverts to
   sending full history after session.json is reset to Ready. *)
let test_p0_4_minimal_anchor_only_latched_across_memory_retry () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       let module Store = Keeper_official_client_session_store in
       let keeper_name = "claude-pre-dispatch" in
       let runtime_id = "claude.claude-fixture" in
       let now = Time_compat.now () in
       Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None keeper_name;
       let () =
         Eio_main.run (fun env ->
           Fs_compat.set_fs env#fs;
           let sha256 = Agent_core_sha256.digest_string "seed-sha" in
           let claimed =
             match
               Store.claim
                 ~base_path ~keeper_name ~expected:None ~client_kind:Claude_code
                 ~owner_epoch:(Store.process_epoch ()) ~runtime_id ~tool_surface_sha256:sha256
                 ~updated_at:now
             with
             | Ok c -> c
             | Error detail -> fail ("Store.claim failed: " ^ detail)
           in
           let _recovery =
             match
               Store.require_recovery
                 ~base_path ~keeper_name ~expected:claimed
                 ~failure:(Store.Input_rejected Store.Bootstrap_floor_exceeded)
                 ~detail:"prior bootstrap floor exceeded"
                 ~required_at:now
             with
             | Ok r -> r
             | Error detail -> fail ("Store.require_recovery failed: " ^ detail)
           in
           ())
       in
       let history =
         [ message User "history-atom-0"
         ; message Assistant "history-atom-1"
         ; message User "history-atom-2"
         ; message Assistant "history-atom-3"
         ]
       in
       let transmitted = ref [] in
       let reprojected_calls = ref 0 in
       with_fixture_sequence
         [ Emit blocking_limit_diagnostic; Emit blocking_limit_result ]
         [ Emit (assistant ~turn_id:"turn-minimal-ok" "MINIMAL_RETRY_OK")
         ; Emit (result ~turn_id:"turn-minimal-ok" "MINIMAL_RETRY_OK")
         ]
         (fun cli_path ->
            let attempt =
              run_direct_attempt
                ~base_path
                ~cli_path
                ~initial_messages:history
                ~on_memory_capacity_refusal:(fun ~refusal:_ ->
                  incr reprojected_calls;
                  if !reprojected_calls = 1
                  then Ok Keeper_memory_delivery_reprojection.Reprojected
                  else Ok Keeper_memory_delivery_reprojection.Unchanged)
                ~on_transmitted_model_input:(fun t -> transmitted := t :: !transmitted)
                ~goal:"RECOVER_MINIMAL_LATCHED"
                ~tools:[]
                ()
            in
            (match attempt.result with
             | Ok run_result ->
               check string "latched minimal_anchor_only retry succeeded"
                 "MINIMAL_RETRY_OK" (keeper_response_text run_result)
             | Error err -> fail ("latched minimal retry failed: " ^ Agent_core.Error.to_string err));
            check int "memory reprojection fired once" 1 !reprojected_calls;
            let transmissions = List.rev !transmitted in
            check int "two Start transmissions observed (initial + memory retry)" 2
              (List.length transmissions);
            List.iteri
              (fun idx report ->
                 match report with
                 | Keeper_official_client_host.Whole_input_transmitted msgs ->
                   let _, atoms = Runtime_model_input_tail_window.annotate msgs in
                   check int
                     (Printf.sprintf "attempt %d transmits 0 history atoms (minimal_anchor_only latched)" (idx + 1))
                     0 atoms;
                   check bool
                     (Printf.sprintf "attempt %d carries compaction anchor" (idx + 1))
                     true
                     (List.exists Runtime_model_input_tail_window.is_compaction_anchor msgs)
                 | Keeper_official_client_host.Held_by_client_session ->
                   fail "expected Whole_input_transmitted on minimal_anchor_only fresh Start")
              transmissions;
            let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
            match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:keeper_name with
            | Ok (Some anchor) ->
              check int "compaction anchor committed strictly once (not duplicated on memory retry)"
                1 anchor.epoch_id;
              check bool
                (Printf.sprintf "anchor (%s) covers all 4 evicted history atoms (leading/3)"
                   (Keeper_compaction_atom.coverage_to_string anchor.coverage))
                true
                (anchor.coverage.through = Some (Keeper_compaction_atom.Through_leading 3))
            | Ok None -> fail "expected committed compaction anchor"
            | Error err -> fail (Keeper_compaction.store_error_to_string err)))
;;

(* P1-3: Official CLI size refusal in Keeper_turn_driver invokes
   on_refused_model_input when Whole_input_transmitted was observed. *)
let test_p1_3_official_client_size_refusal_records_refused_model_input () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       let refused = ref [] in
       with_fixture [ Emit blocking_limit_diagnostic; Emit blocking_limit_result ]
         (fun cli_path ->
            let res =
              run_keeper_turn
                ~base_path
                ~cli_path
                ~initial_messages:[ message User "seed-u"; message Assistant "seed-a" ]
                ~on_refused_model_input:(fun r -> refused := r :: !refused)
                ~goal:"SIZE_REFUSAL_OBSERVATION"
                ()
            in
            (match res with
             | Error (Agent_core.Error.Api (Llm_provider.Retry.ContextOverflow _)) -> ()
             | Error err -> fail ("expected ContextOverflow, got " ^ Agent_core.Error.to_string err)
             | Ok _ -> fail "blocking_limit fixture unexpectedly succeeded");
            match !refused with
            | [ obs ] ->
              check string "refused observation names official runtime"
                "claude.claude-fixture" obs.Turn_record.runtime_profile;
              check bool "refused observation records Durable_shape" true
                (obs.Turn_record.window.measurement = Turn_record.Durable_shape);
              check bool "refused observation records Model_error_not_retryable" true
                (obs.Turn_record.refusal = Turn_record.Model_error_not_retryable)
            | list ->
              failf "expected exactly 1 refused_model_input observation, got %d"
                (List.length list)))
;;

(* P0-7: A non-cancellation exception raised after Session_store.claim must
   still give the claim up under Eio.Cancel.protect so session.json moves
   to Recovery_required instead of sticking in Start/Active and permanently
   bricking the keeper on Claim_held_by_current_epoch. *)
let test_p0_7_claude_post_claim_exception_settles_session () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       let keeper_name = "claude-pre-dispatch" in
       let runtime_id = "claude.claude-fixture" in
       let raised = ref false in
       with_fixture
         [ Emit (assistant ~turn_id:"turn-post-claim" "RECOVERED_AFTER_EXN")
         ; Emit (result ~turn_id:"turn-post-claim" "RECOVERED_AFTER_EXN")
         ]
         (fun cli_path ->
            (try
               ignore
                 (run_direct_attempt
                    ~base_path
                    ~cli_path
                    ~initial_messages:[ message User "prior" ]
                    ~on_transmitted_model_input:(fun _ -> raise Eio.Time.Timeout)
                    ~goal:"TRIGGER_POST_CLAIM_EXN"
                    ~tools:[]
                    ())
             with
             | Eio.Time.Timeout -> raised := true);
            check bool "post-claim Eio.Time.Timeout propagated" true !raised;
            let loaded =
              Eio_main.run (fun env ->
                Fs_compat.set_fs env#fs;
                Keeper_official_client_session_store.load_for_runtime
                  ~base_path ~keeper_name ~client_kind:Claude_code ~runtime_id)
            in
            (match loaded with
             | Ok
                 (Some
                    { Keeper_official_client_session_store.phase =
                        Recovery_required { failure = Transport_interrupted; _ }
                    ; _
                    }) -> ()
             | Ok (Some _) ->
               fail "expected Recovery_required(Transport_interrupted), session was left stuck"
             | Ok None -> fail "expected Recovery_required session record, got None"
             | Error err ->
               fail ("session store load failed: "
                     ^ Keeper_official_client_session_store.read_error_to_string err));
            let next_attempt =
              run_direct_attempt
                ~base_path
                ~cli_path
                ~initial_messages:[ message User "prior" ]
                ~goal:"SUBSEQUENT_TURN_UNBRICKED"
                ~tools:[]
                ()
            in
            match next_attempt.result with
            | Ok run_result ->
              check string "subsequent turn succeeds without Claim_held_by_current_epoch"
                "RECOVERED_AFTER_EXN" (keeper_response_text run_result)
            | Error err ->
              fail ("subsequent turn was bricked after post-claim exception: "
                    ^ Agent_core.Error.to_string err)))
;;

(* #245 #1: Under Superseding_bootstrap_floor_exceeded (minimal_anchor_only = true),
   windowed contains no Librarian working_state_message because start_range_projection
   is skipped. Keeper_rollover_anchor.attach must check whether windowed actually
   contains a working state (is_working_state) rather than raw input librarian_front,
   so mature Keepers still commit and attach a compaction anchor over evicted atoms. *)
let test_p0_4_minimal_anchor_only_commits_anchor_despite_librarian_front () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       let module Store = Keeper_official_client_session_store in
       let keeper_name = "claude-pre-dispatch" in
       let runtime_id = "claude.claude-fixture" in
       let now = Time_compat.now () in
       Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None keeper_name;
       let () =
         Eio_main.run (fun env ->
           Fs_compat.set_fs env#fs;
           let sha256 = Agent_core_sha256.digest_string "seed-sha-librarian" in
           let claimed =
             match
               Store.claim
                 ~base_path ~keeper_name ~expected:None ~client_kind:Claude_code
                 ~owner_epoch:(Store.process_epoch ()) ~runtime_id ~tool_surface_sha256:sha256
                 ~updated_at:now
             with
             | Ok c -> c
             | Error detail -> fail ("Store.claim failed: " ^ detail)
           in
           match
             Store.require_recovery
               ~base_path ~keeper_name ~expected:claimed
               ~failure:(Store.Input_rejected Store.Bootstrap_floor_exceeded)
               ~detail:"prior bootstrap floor exceeded"
               ~required_at:now
           with
           | Ok _ -> ()
           | Error detail -> fail ("Store.require_recovery failed: " ^ detail))
       in
       let history =
         [ message User "history-atom-0"
         ; message Assistant "history-atom-1"
         ; message User "history-atom-2"
         ; message Assistant "history-atom-3"
         ]
       in
       let librarian_front =
         Keeper_turn_continuity.Covered
           { Keeper_turn_continuity.end_atom = 1
           ; working_state = Some "summary"
           }
       in
       let transmitted = ref [] in
       with_fixture
         [ Emit (assistant ~turn_id:"turn-minimal-lib" "MINIMAL_LIB_OK")
         ; Emit (result ~turn_id:"turn-minimal-lib" "MINIMAL_LIB_OK")
         ]
         (fun cli_path ->
            let attempt =
              run_direct_attempt
                ~base_path
                ~cli_path
                ~initial_messages:history
                ~librarian_front
                ~on_transmitted_model_input:(fun t -> transmitted := t :: !transmitted)
                ~goal:"RECOVER_MINIMAL_WITH_LIBRARIAN"
                ~tools:[]
                ()
            in
            (match attempt.result with
             | Ok run_result ->
               check string "minimal_anchor_only with librarian_front succeeded"
                 "MINIMAL_LIB_OK" (keeper_response_text run_result)
             | Error err -> fail ("minimal_anchor_only turn failed: " ^ Agent_core.Error.to_string err));
            (match !transmitted with
             | [ Keeper_official_client_host.Whole_input_transmitted msgs ] ->
               let _, atoms = Runtime_model_input_tail_window.annotate msgs in
               check int "transmits 0 history atoms under minimal_anchor_only" 0 atoms;
               check bool "no working_state message was projected under minimal_anchor_only" false
                 (List.exists Runtime_model_input_tail_window.is_working_state msgs);
               check bool "compaction anchor IS attached despite raw librarian_front" true
                 (List.exists Runtime_model_input_tail_window.is_compaction_anchor msgs)
             | _ -> fail "expected single Whole_input_transmitted for minimal_anchor_only Start");
            let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
            match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:keeper_name with
            | Ok (Some anchor) ->
              check bool
                (Printf.sprintf "anchor (%s) covers all 4 evicted history atoms (leading/3)"
                   (Keeper_compaction_atom.coverage_to_string anchor.coverage))
                true
                (anchor.coverage.through = Some (Keeper_compaction_atom.Through_leading 3))
            | Ok None -> fail "expected committed compaction anchor despite raw librarian_front"
            | Error err -> fail (Keeper_compaction.store_error_to_string err)))
;;

let suites =
  [ ( "immortal_circulation_f1"
    , [ test_case "P0-5 resume overflow rolls over fresh with 0 atoms and commits anchor on eviction"
            `Quick test_p0_5_resume_overflow_zero_atoms_and_anchor_commit
      ; test_case "P0-4 minimal_anchor_only stays latched across on_memory_retry"
            `Quick test_p0_4_minimal_anchor_only_latched_across_memory_retry
      ; test_case "P0-4 minimal_anchor_only commits and attaches anchor despite raw librarian_front"
            `Quick test_p0_4_minimal_anchor_only_commits_anchor_despite_librarian_front
      ; test_case "P1-3 official client size refusal invokes on_refused_model_input"
            `Quick test_p1_3_official_client_size_refusal_records_refused_model_input
      ; test_case "P0-7 post-claim non-cancellation exception settles session instead of bricking"
            `Quick test_p0_7_claude_post_claim_exception_settles_session
      ] )
  ; ( "sessions and resume"
    , [ test_case "actual Start authority User and later absent/changed Resume" `Quick
            test_start_authority_is_user_context_not_standing_system
      ; test_case "actual argument Start and held Resume" `Quick test_actual_start_demotes_arguments_but_resume_keeps_them_held
      ; test_case "settles and resumes" `Quick test_keeper_settles_and_resumes
      ; test_case "recall before and after a client compaction" `Quick test_recall_across_compaction
      ; test_case "a changed tool list keeps the conversation" `Quick
            test_a_changed_tool_list_keeps_the_conversation
      ; test_case "blank completion completes and keeps the session" `Quick
            test_blank_completion_completes_and_keeps_session
      ; test_case "resume prompt carries the task reference" `Quick
            test_resume_prompt_carries_the_task_reference
      ; test_case "resume prompt sends only changed blocks" `Quick
            test_resume_prompt_sends_only_changed_blocks
      ; test_case "a whole carrier supersedes held blocks" `Quick
            test_whole_carrier_supersedes_held_blocks
      ; test_case
            "Agent Core checkpoint starts official-client turn"
            `Quick
            test_agent_core_checkpoint_starts_official_client_turn
      ; test_case
            "the turn runs in the Keeper folder outside the base path"
            `Quick
            test_turn_runs_in_the_keeper_folder_outside_the_base_path
      ; test_case
            "a turn starts the client where it is now"
            `Quick
            test_a_turn_starts_the_client_where_it_is_now
      ; test_case
            "a declared MCP server joins the launch"
            `Quick
            test_declared_mcp_server_joins_the_launch
      ; test_case
            "a sessionless input launches no declared server"
            `Quick
            test_sessionless_input_launches_no_declared_server
      ; test_case
            "a sessionless input starts unsaved and never resumes"
            `Quick
            test_sessionless_input_starts_unsaved_and_never_resumes
      ; test_case
            "a sessionless run leaves the saved session to resume"
            `Quick
            test_a_sessionless_run_leaves_the_saved_session_to_resume
      ; test_case
            "a stopped sessionless run leaves the saved session to resume"
            `Quick
            test_a_stopped_sessionless_run_leaves_the_saved_session_to_resume
      ; test_case
            "post-effect transport enters recovery"
            `Quick
            test_post_effect_transport_enters_recovery
      ; test_case "operator interruption preserves previous native settlement" `Quick
            test_operator_interrupt_preserves_previous_native_settlement
      ; test_case "a stopped first turn is resumed without the results it read" `Quick
          test_a_stopped_first_turn_is_resumed_without_the_results_it_read
      ; test_case "a decision order asks an official client without a decision key" `Quick
            test_decision_order_asks_the_official_client
      ; test_case "fork reprojection reaches the real CLI fixture input" `Quick
            test_fork_capacity_reprojection_reaches_cli_input
      ; test_case
            "explicit provider terminal follows repeated reads"
            `Quick
            test_provider_terminal_after_repeated_reads_keeps_root_context
      ; test_case
            "typed terminal stop records pre-result turn identity"
            `Quick
            test_typed_terminal_stop_records_pre_result_turn_identity
      ; test_case
            "post-tool hook failure survives provider terminal"
            `Quick
            test_post_tool_hook_failure_survives_provider_terminal
      ] )
  ]

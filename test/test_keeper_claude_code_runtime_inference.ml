open Alcotest
open Masc
open Test_keeper_claude_code_runtime_fixture

(* The model half of the fixture's runtime id: a step's effort is part of it. *)
let claude_model_id ?(model = "claude-fixture") reasoning_effort =
  match reasoning_effort with
  | None -> model
  | Some effort -> model ^ "-" ^ Llm_provider.Reasoning_effort.to_string effort
;;

let test_selected_claude_inference_survives_catalog_reload
    ?(remove_runtime = false) ?hook_effort
    ?(http_accepted = [Llm_provider.Reasoning_effort.None_; Minimal; Low; Medium; High; XHigh; Max; Ultra])
    ~selected ~replacement ~expected_effort ~expected_thinking () =
  let base_path = temp_workspace () in
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () ->
    (Llm_provider.Catalog_snapshot.publish previous_catalog);
    cleanup_tree base_path) @@ fun () ->
  let marker = Filename.concat base_path "selected-argv.jsonl" in
  let selected_id = "claude." ^ claude_model_id selected in
  let replacement_model = if remove_runtime then "replacement" else "claude-fixture" in
  let replacement_id = "claude." ^ claude_model_id ~model:replacement_model replacement in
  let install_http_catalog () =
    let source = Printf.sprintf {|[[models]]
model_id = "claude-fixture"
supports_reasoning = true
accepted_reasoning_efforts = [%s]
|} (String.concat ", " (List.map (fun effort ->
        Printf.sprintf "%S" (Llm_provider.Reasoning_effort.to_string effort)) http_accepted)) in
    let catalog = Llm_provider.Model_catalog.of_toml_string
        ~source:"Claude selected-declaration fixture" source |> require_ok Fun.id in
    (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog))));
    match Llm_provider.Capabilities.for_model_id "claude-fixture" with
    | Some caps -> check bool "the controlled HTTP ladder is actually loaded" true
        (caps.accepted_reasoning_efforts=Some http_accepted)
    | None -> fail "controlled HTTP capability row was not loaded" in
  with_fixture ~argv_marker:marker
    [Emit (assistant ~turn_id:"selected" "CLAUDE_SELECTED_INTENT");
     Emit (result ~turn_id:"selected-result" "CLAUDE_SELECTED_INTENT")]
    (fun cli_path ->
      let replacement_path = Filename.concat base_path "replacement.toml" in
      Out_channel.with_open_bin replacement_path (fun out -> output_string out
        (runtime_toml ~reasoning_effort:replacement ~model:replacement_model cli_path));
      let attempts = ref 0 in
      let on_runtime_attempt (attempt : Keeper_turn_driver.runtime_attempt) =
        incr attempts;
        check string "the callback follows selection of this runtime" selected_id attempt.runtime_id;
        Runtime.init_default ~config_path:replacement_path |> require_ok Fun.id;
        check bool "the live declaration really changed" true
          (Option.is_some (Runtime.get_runtime_by_id replacement_id)
           && Runtime.reasoning_effort_of_runtime_id replacement_id = replacement);
        (* An effort is part of the runtime's id, so another effort is another runtime. *)
        check bool "the selected runtime is absent from the new catalog"
          (not (String.equal selected_id replacement_id))
          (Option.is_none (Runtime.get_runtime_by_id selected_id));
        install_http_catalog () in
      let hooks = Option.map (fun effort ->
        {Agent_core.Hooks.empty with before_turn_params=Some (function
           | Agent_core.Hooks.BeforeTurnParams {current_params; _} ->
             Agent_core.Hooks.AdjustParams {current_params with reasoning_effort=effort}
           | _ -> Agent_core.Hooks.Continue)}) hook_effort in
      let invocations () =
        In_channel.with_open_bin marker In_channel.input_lines
        |> List.map (fun line -> Yojson.Safe.from_string line
          |> Yojson.Safe.Util.to_list |> List.map Yojson.Safe.Util.to_string) in
      let rec flag key = function
        | name :: value :: _ when String.equal name key -> Some value
        | _ :: rest -> flag key rest
        | [] -> None in
      let check_args argv =
        check (option string) "the selected effort reaches the native CLI" expected_effort
          (flag "--effort" argv);
        check (option string) "explicit none is distinct from no thinking option" expected_thinking
          (flag "--thinking" argv) in
      let send () =
        let answer = run_keeper_turn ~base_path ~cli_path ~goal:"Return the selected intent marker."
            ~reasoning_effort:selected ?hooks
            ~on_runtime_attempt () |> require_ok Agent_core.Error.to_string in
        check string "the actual native turn completed" "CLAUDE_SELECTED_INTENT"
          (keeper_response_text answer) in
      send ();
      (match invocations () with [argv] -> check_args argv
       | _ -> fail "expected exactly one fresh native invocation");
      send ();
      check int "two selected public candidates" 2 !attempts;
      match invocations () with
      | [fresh; resumed] ->
        check_args fresh; check_args resumed;
        check bool "first native process starts a fresh session" true
          (List.exists (String.starts_with ~prefix:"--session-id=") fresh);
        check bool "second native process resumes the same Keeper session" true
          (List.exists (String.starts_with ~prefix:"--resume=") resumed)
      | _ -> fail "expected one fresh and one resumed native invocation")
;;

(* A start seed begins where the last completed turn's range did, whichever
   runtime measured it: this lane cuts from the keeper's checkpoint history
   like every Agent Core candidate, so the same position names the same atoms
   (RFC keeper-context-window-in-tokens §10.4). The declared ceiling keeps its
   own cut and the later of the two positions wins, so a ceiling never widens
   a seeded range and a seed never widens the ceiling's. *)
let start_seed_history () =
  let message role text : Agent_core.Types.message =
    { origin = Llm_provider.Types.Conversation;  role; content = [ Text text ]; name = None; tool_call_id = None; metadata = [] }
  in
  List.concat
    (List.init 60 (fun i ->
       [ message Agent_core.Types.User (Printf.sprintf "ask %02d" i)
       ; message Agent_core.Types.Assistant (Printf.sprintf "answer %02d" i)
       ]))
;;

let encoded = List.map Keeper_official_client_host.encode_history_message

(* The Memory writer's read end at [end_atom], with the working state it
   committed. *)
let read_end_through ~end_atom ~working_state =
  Keeper_turn_continuity.Covered { Keeper_turn_continuity.end_atom; working_state = Some working_state }
;;

let text_of (message : Agent_core.Types.message) =
  match message.content with
  | [ Agent_core.Types.Text text ] -> text
  | _ -> ""
;;

(* The writer's read end reaches the list this lane sends: the read end as
   the start, and a working state carried in place of the atoms before it. *)
let test_the_librarian_front_reaches_the_list () =
  let messages = start_seed_history () in
  let seen_front = ref None in
  let project librarian_front =
    Keeper_claude_code_runtime.For_testing.start_seed_projection ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "alpha" })
      ~capacity_bytes:Keeper_claude_code_runtime.For_testing.unbounded_capacity_bytes
      ~librarian_front
      ~on_carried_front:(fun front ~transmitted_bytes ~place ->
        seen_front := Some (front, transmitted_bytes, place))
      ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
      ~keeper_name:"alpha"
      ~runtime_id:"claude_code.claude-sonnet-5"
      messages
  in
  (match project (Keeper_turn_continuity.Covered { Keeper_turn_continuity.end_atom = 100; working_state = None }) with
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok carried ->
     check (list string) "the range starts at the read position"
       (encoded (List.filteri (fun i _ -> i >= 100) messages))
       (encoded carried));
  (match !seen_front with
   | Some (Keeper_official_client_host.Covered { end_atom = 100 }, bytes, place) ->
     check bool "the front is reported with the range's bytes" true (bytes > 0);
     check int "the request sends from the message the writer read up to" 100
       place.Keeper_request_start.message
   | Some _ -> fail "the reported front is not the read end"
   | None -> fail "the composition reported no front");
  let state = "Fifty asks answered so far." in
  match project (read_end_through ~end_atom:100 ~working_state:state) with
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok carried ->
     (match carried with
      | working :: rest ->
        check string "the working state leads the list"
          (Keeper_turn_continuity.working_state_text state)
          (text_of working);
        check (list string) "and the atoms it covers are not sent"
          (encoded (List.filteri (fun i _ -> i >= 100) messages))
          (encoded rest)
      | [] -> fail "nothing was composed")
;;

let working_state_not_carried ~reason =
  Otel_metric_store.metric_value_or_zero
    Keeper_metrics.(to_string WorkingStateNotCarried)
    ~labels:
      [ "keeper", "alpha"; "runtime", "claude_code.claude-sonnet-5"; "reason", reason ]
    ()
;;

(* A range the ceiling already fits goes out as it was cut. When the cut
   lands on an assistant turn the range opens with the omission preamble,
   and a window handed that list must charge the preamble once: it is the
   message the window itself would put back, not an atom of the range.
   Charged twice, a range that fit loses atoms at its front, and the reading
   names a later front that the next turn's seed then holds. *)
(* The live warning this pins: a Claude Code request that carried a working
   state and the turn's own context carrier failed the composition check as a
   repeated carrier, because both wore the carrier's tag. *)
let test_a_working_state_beside_the_turn_carrier_passes_the_composition_check () =
  let messages = start_seed_history () in
  let measure = Keeper_official_client_host.measure_message_bytes in
  let state = "Fifty asks answered so far." in
  let capacity_bytes =
    List.fold_left (fun total message -> total + measure message) 0 messages * 2
  in
  match
    Keeper_claude_code_runtime.For_testing.start_seed_projection ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "alpha" })
      ~capacity_bytes
      ~librarian_front:(read_end_through ~end_atom:100 ~working_state:state)
      ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
      ~keeper_name:"alpha"
      ~runtime_id:"claude_code.claude-sonnet-5"
      messages
  with
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok sent ->
    let working_state = Keeper_turn_continuity.working_state_text state in
    check int "the working state is sent" 1
      (List.length (List.filter (fun m -> String.equal (text_of m) working_state) sent));
    let carrier : Agent_core.Types.message =
      { origin = Llm_provider.Types.System_context;  role = System
      ; content = [ Text "turn context" ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    in
    (match
       Keeper_agent_prompt_metrics.provider_content_of_transmitted
         ~outside_context_present:false
         ~prompt_context_present:true
         ~messages:(sent @ [ carrier ])
     with
     | Ok retained ->
       check int "only the carrier is removed" (List.length sent) (List.length retained)
     | Error _ -> fail "the working state was read as a second carrier")
;;

(* A ceiling that holds the working state and the whole range sends both. *)
let test_a_working_state_that_displaces_nothing_goes () =
  let messages = start_seed_history () in
  let measure = Keeper_official_client_host.measure_message_bytes in
  let state = "Fifty asks answered so far." in
  let working_state = Keeper_turn_continuity.working_state_text state in
  let pinned : Agent_core.Types.message =
    { origin = Llm_provider.Types.Agent_instruction;  role = System
    ; content = [ Text working_state ]
    ; name = None
    ; tool_call_id = None
    ; metadata = Runtime_model_input_tail_window.working_state_metadata
    }
  in
  (* Exactly the working state, preamble and twenty atoms from 100. *)
  let capacity_bytes =
    (match
       Runtime_model_input_tail_window.minimum_capacity_bytes
         (Runtime_model_input_tail_window.measure_history
            ~measure_message_bytes:measure (pinned :: messages))
     with
     | Some bytes -> bytes
     | None -> fail "the fixture history has no shrinkable atom")
    + List.fold_left
        (fun total message -> total + measure message)
        0
        (List.filteri (fun i _ -> i >= 100) messages)
  in
  let before = working_state_not_carried ~reason:"displaces_atoms" in
  match
    Keeper_claude_code_runtime.For_testing.start_seed_projection ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "alpha" })
      ~capacity_bytes
      ~librarian_front:(read_end_through ~end_atom:100 ~working_state:state)
      ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
      ~keeper_name:"alpha"
      ~runtime_id:"claude_code.claude-sonnet-5"
      messages
  with
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok sent ->
    check int "the working state goes, once" 1
      (List.length (List.filter (fun m -> String.equal (text_of m) working_state) sent));
    check (list string) "with every atom it abuts"
      (encoded (List.filteri (fun i _ -> i >= 100) messages))
      (encoded
         (List.filter
            (fun (m : Agent_core.Types.message) ->
               (not (Runtime_model_input_tail_window.is_synthetic_preamble m))
               && m.role <> Agent_core.Types.System)
            sent));
    check (float 0.) "and nothing is counted as left out" before
      (working_state_not_carried ~reason:"displaces_atoms")
;;

let test_original_outbox_result_is_delivered_on_start_and_resume () =
  let base_path = temp_workspace () in
  let keeper_name = "claude-fixture" in
  let store f = Eio_main.run (fun env ->
    Fs_compat.set_fs env#fs;
    Fun.protect ~finally:Fs_compat.clear_fs f) in
  let get = function Ok value -> value | Error detail -> fail detail in
  let retain turn_id value = store (fun () ->
    Keeper_client_tool_outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path ~keeper_name
      {thread_id="original-codex-session";turn_id;call_id="original-call";
       tool_name="Execute";arguments=Keeper_client_tool_outbox.Known (`String "original-effect-no-replay");response=`String value}
    |> get) in
  let count () = store (fun () -> Keeper_client_tool_outbox.load ~base_path ~keeper_name ~viewer:Keeper_client_tool_outbox.Every_receipt
    |> get |> Keeper_client_tool_outbox.receipt_ids |> List.length) in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    let system_path = Filename.concat base_path "outbox-start.txt"
    and start_prompt_path = Filename.concat base_path "outbox-start.json"
    and resume_system_path = Filename.concat base_path "outbox-resume.txt"
    and prompt_path = Filename.concat base_path "outbox-resume.json" in
    let transmissions = ref [] in
    let on_request_attribution ~runtime_id:_ ~tools:_ ~transmitted =
      transmissions := transmitted :: !transmissions in
    with_fixture_sequence ~first_system_marker:system_path
      ~second_system_marker:resume_system_path
      ~first_prompt_marker:start_prompt_path ~second_prompt_marker:prompt_path
      [Emit (assistant ~turn_id:"outbox-start" "read original result");
       Emit (result ~turn_id:"outbox-start" "read original result")]
      [Emit (assistant ~turn_id:"outbox-resume" "read newer original result");
       Emit (result ~turn_id:"outbox-resume" "read newer original result")]
      (fun cli_path ->
        let run goal = match run_keeper_turn ~base_path ~cli_path ~goal ~on_request_attribution () with
          | Ok result -> result | Error error -> fail (Agent_core.Error.to_string error) in
        retain "original-1" "ORIGINAL_RESULT_FOR_CLAUDE_START";
        let first = run "Use the original result" in
        let start_carries path =
          String_util.contains_substring (In_channel.with_open_bin path In_channel.input_all)
            "ORIGINAL_RESULT_FOR_CLAUDE_START" in
        check bool "Claude Start receives original cross-runtime result in its prompt" true
          (start_carries start_prompt_path);
        (* Claude Code compacts the conversation, never the system prompt. *)
        check bool "the Start's system prompt holds no retained result" false
          (start_carries system_path);
        check int "completed Start acknowledges the original result" 0 (count ());
        retain "original-2" "ORIGINAL_RESULT_FOR_CLAUDE_RESUME";
        let second = run "Use the newer original result" in
        check bool "the same vendor session consumes the newer result" true
          (first.session_id = second.session_id);
        (match List.rev !transmissions with
         | [Keeper_official_client_host.Whole_input_transmitted _;
            Keeper_official_client_host.Held_by_client_session] -> ()
         | _ -> fail "original result must pass through an actual Start and held Resume");
        check bool "Claude Resume receives exact newer original result" true
          (String_util.contains_substring (In_channel.with_open_bin prompt_path In_channel.input_all)
             "ORIGINAL_RESULT_FOR_CLAUDE_RESUME");
        (* The client reads this file again once it compacts the conversation. *)
        let resume_system = In_channel.with_open_bin resume_system_path In_channel.input_all in
        check bool "the Resume's system file counts the result that waited" true
          (String_util.contains_substring resume_system
             "when this system prompt was written: 1.");
        check bool "the Resume's system file holds no retained result" false
          (String_util.contains_substring resume_system "ORIGINAL_RESULT_FOR_CLAUDE_RESUME");
        check int "completed Resume acknowledges only its loaded result" 0 (count ())))
;;

let test_rejecting_keeper_accept_preserves_loaded_and_new_originals () =
  let base_path = temp_workspace () in
  let keeper_name = "claude-fixture" in
  let effects = ref 0 and accept_calls = ref 0 in
  let store f = Eio_main.run (fun env ->
    Fs_compat.set_fs env#fs;
    Fun.protect ~finally:Fs_compat.clear_fs f) in
  let get = function Ok value -> value | Error detail -> fail detail in
  let pending () = store (fun () ->
    Keeper_client_tool_outbox.load ~base_path ~keeper_name ~viewer:Keeper_client_tool_outbox.Every_receipt |> get) in
  let tool = Agent_core.Tool.create ~name:"masc_probe" ~description:"Complete one original effect"
    ~parameters:[{Agent_core.Types.name="marker";description="Fixture marker";param_type=String;required=true}]
    (fun _ -> incr effects;
      Ok {Agent_core.Types.content="MASC_TOOL_RESULT";content_blocks=None;_meta=None}) in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    store (fun () -> Keeper_client_tool_outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path ~keeper_name
      {thread_id="previous-thread";turn_id="previous-turn";call_id="previous-call";
       tool_name="Execute";arguments=Keeper_client_tool_outbox.Known (`String "no-effect-replay");
       response=`String "PREVIOUS_ORIGINAL_RESULT"} |> get);
    with_fixture_sequence
      [Emit_and_read mcp_initialize; Emit_and_read mcp_initialized_notification;
       Emit_and_read mcp_list; Emit_and_read mcp_call;
       Emit (assistant ~turn_id:"rejected-after-tool" "TOOL_EXECUTED");
       Emit (result ~turn_id:"rejected-after-tool" "TOOL_EXECUTED")]
      [Emit (assistant ~turn_id:"accepted-originals" "USED_ORIGINAL_RESULTS");
       Emit (result ~turn_id:"accepted-originals" "USED_ORIGINAL_RESULTS")]
      (fun cli_path ->
        let rejected = run_keeper_turn ~tools:[tool] ~base_path ~cli_path
          ~goal:"Use the earlier result and complete one independent tool"
          ~accept:(fun _ -> incr accept_calls;false) () in
        check bool "the real routed Keeper rejects its caller acceptance predicate" true
          (Result.is_error rejected);
        check int "caller acceptance actually ran" 1 !accept_calls;
        check int "the fixture effect ran exactly once before rejection" 1 !effects;
        let originals = pending () in
        check int "both previously loaded and newly written originals survive actual rejection" 2
          (List.length (Keeper_client_tool_outbox.receipt_ids originals));
        let context = String.concat "" (Keeper_client_tool_outbox.developer_context originals) in
        List.iter (fun bytes -> check bool "original data survives caller rejection" true
          (String_util.contains_substring context bytes))
          ["PREVIOUS_ORIGINAL_RESULT";"MASC_TOOL_RESULT"];
        (match run_keeper_turn ~tools:[tool] ~base_path ~cli_path
          ~goal:"Continue from the exact original results"
          ~accept:(fun _ -> incr accept_calls;true) () with
         | Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error));
        check int "later acceptance runs without replaying the original tool" 1 !effects;
        check int "the accepted later consumer ACKs the exact original set" 0
          (List.length (Keeper_client_tool_outbox.receipt_ids (pending ())))))
;;

(* Receipts the address-form tests retain: six 4 KB results whose labels show
   whether a request carried them inline. *)
module Retained_overflow = struct
  let keeper_name = "claude-fixture"

  let label index = Printf.sprintf "RETAINED-%d-" index

  let store f = Eio_main.run (fun env ->
    Fs_compat.set_fs env#fs;
    Fun.protect ~finally:Fs_compat.clear_fs f)

  let get = function Ok value -> value | Error detail -> fail detail

  let indices = List.init 6 Fun.id

  let retain base_path = store (fun () -> List.iter (fun index ->
    Keeper_client_tool_outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path ~keeper_name
      {thread_id="overflow-thread";turn_id="overflow-turn";
       call_id=Printf.sprintf "overflow-call-%d" index;tool_name="Read";
       arguments=Keeper_client_tool_outbox.Known (`String "no-effect-replay");
       response=`String (label index ^ String.make 4096 'r')} |> get) indices)

  let pending base_path = store (fun () ->
    Keeper_client_tool_outbox.load ~base_path ~keeper_name ~viewer:Keeper_client_tool_outbox.Every_receipt |> get)

  (* The text an Inline request carries, and the address the switch names. *)
  let inline base_path =
    String.concat "\n\n" (Keeper_client_tool_outbox.developer_context (pending base_path))

  let held base_path sha256 = store (fun () ->
    match Tool_blob_store.fetch (Tool_blob_store.create ~base_path) ~sha256 with
    | Ok held -> held
    | Error error -> fail (Tool_blob_store.fetch_error_to_string error))

  let carries_each text = List.for_all (fun index ->
    String_util.contains_substring text (label index)) indices

  let carries_none text = not (List.exists (fun index ->
    String_util.contains_substring text (label index)) indices)

  let read path = In_channel.with_open_bin path In_channel.input_all
end

(* A Start's prompt holds the bundle once, ahead of the history envelope, and
   its system prompt holds none of it (RFC
   retained-results-carrier-shrinks-to-an-address 5.6). *)
let test_a_start_sends_retained_results_once_ahead_of_its_history () =
  let module R = Retained_overflow in
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    R.retain base_path;
    let system_marker = Filename.concat base_path "carrier-history-system"
    and prompt_marker = Filename.concat base_path "carrier-history-input" in
    with_fixture ~system_marker ~prompt_marker
      [Emit (assistant ~turn_id:"carrier-history" "CONTINUED");
       Emit (result ~turn_id:"carrier-history" "CONTINUED")]
      (fun cli_path ->
        match run_keeper_turn ~initial_messages:[Agent_core.Types.user_msg "EARLIER_MESSAGE"]
                ~base_path ~cli_path ~goal:"Continue from the retained results" () with
        | Ok _ -> ()
        | Error error -> fail (Agent_core.Error.to_string error));
    let sent = content_of_wire_message (String.trim (R.read prompt_marker)) in
    List.iter (fun index ->
      check int ("the prompt holds receipt " ^ string_of_int index ^ " once") 2
        (List.length (Astring.String.cuts ~sep:(R.label index) sent))) R.indices;
    (match Astring.String.cut ~sep:"\n\n{\"schema\":\"masc.claude-code.initial-turn.v2\"" sent with
     | None -> fail "the Start sent no history envelope after the retained results"
     | Some (before, envelope) ->
       check bool "every receipt is ahead of the history" true (R.carries_each before);
       check bool "the history envelope holds no receipt" true (R.carries_none envelope);
       check bool "the history envelope holds the earlier message" true
         (String_util.contains_substring envelope "EARLIER_MESSAGE"));
    let system = R.read system_marker in
    check bool "the system prompt holds no receipt" true (R.carries_none system);
    check bool "the system prompt counts the results that waited" true
      (String_util.contains_substring system "when this system prompt was written: 6."
       && String_util.contains_substring system "do not repeat a completed effect"))
;;

(* #49634: retained receipts outgrew the window and every request was refused.
   The first typed overflow switches the run's carrier to the address form and
   the run sends again at the same capacity; the Completed turn acknowledges
   every receipt the run loaded. *)
let test_retained_receipts_go_by_address_after_an_overflow () =
  let module R = Retained_overflow in
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    R.retain base_path;
    let inline = R.inline base_path in
    let sha256 = Agent_core_sha256.digest_string inline in
    let first_prompt_marker = Filename.concat base_path "carrier-first-input"
    and second_prompt_marker = Filename.concat base_path "carrier-second-input" in
    with_fixture_sequence ~first_prompt_marker ~second_prompt_marker
      [Emit blocking_limit_diagnostic;Emit blocking_limit_result]
      [Emit (assistant ~turn_id:"carrier-recovered" "RECOVERED");
       Emit (result ~turn_id:"carrier-recovered" "RECOVERED")]
      (fun cli_path ->
        match run_keeper_turn ~base_path ~cli_path ~goal:"Continue from the retained results" () with
        | Ok _ -> ()
        | Error error -> fail (Agent_core.Error.to_string error));
    let first = R.read first_prompt_marker and second = R.read second_prompt_marker in
    check bool "the refused Start carried every receipt inline" true (R.carries_each first);
    check bool "the retry carries no receipt inline" true (R.carries_none second);
    check bool "the retry's prompt is strictly smaller" true
      (String.length second < String.length first);
    check bool "the retry names the blob of the inline text" true
      (String_util.contains_substring second (Agent_core_sha256.to_hex sha256));
    check (option string) "the blob holds the inline text" (Some inline) (R.held base_path sha256);
    check bool "a run offered no reader says it cannot read the receipts" true
      (String_util.contains_substring second "cannot read the receipts");
    check int "the completed retry acknowledges every loaded receipt" 0
      (List.length (Keeper_client_tool_outbox.receipt_ids (R.pending base_path))))
;;

(* A Resume refused on the retained receipts goes again as a fresh Start
   ([on_memory_retry] resolves the refusal to [Restart_fresh]), and that
   Start carries the address form. *)
let test_resume_overflow_restarts_with_the_address_form () =
  let module R = Retained_overflow in
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    let resumed_prompt = Filename.concat base_path "carrier-resume-input" in
    let inline = ref "" in
    with_fixture_sequence ~second_prompt_marker:resumed_prompt
      ~later_lines:[[Emit (assistant ~turn_id:"carrier-restarted" "RESTARTED");
                     Emit (result ~turn_id:"carrier-restarted" "RESTARTED")]]
      [Emit (assistant ~turn_id:"before-receipts" "STARTED");
       Emit (result ~turn_id:"before-receipts" "STARTED")]
      [Emit blocking_limit_diagnostic;Emit blocking_limit_result]
      (fun cli_path ->
        let turn goal = match run_keeper_turn ~base_path ~cli_path ~goal () with
          | Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error) in
        turn "Start before any receipt";
        R.retain base_path;
        inline := R.inline base_path;
        turn "Resume with the retained receipts");
    check bool "the refused Resume carried every receipt inline" true
      (R.carries_each (R.read resumed_prompt));
    let sha256 = Agent_core_sha256.digest_string !inline in
    check (option string) "the fresh Start switched to the blob of the inline text" (Some !inline)
      (R.held base_path sha256);
    check int "the completed Start acknowledges every loaded receipt" 0
      (List.length (Keeper_client_tool_outbox.receipt_ids (R.pending base_path))))
;;

(* The invocation after a refused Resume: a fresh session, not the refused
   one, and its prompt carries the address form. *)
let test_resume_overflow_restart_is_a_fresh_start_by_address () =
  let module R = Retained_overflow in
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    let resumed_prompt = Filename.concat base_path "carrier-resume-input" in
    let restarted_prompt = Filename.concat base_path "carrier-restart-input" in
    let restarted_argv = Filename.concat base_path "carrier-restart-argv" in
    let inline = ref "" in
    with_fixture_sequence ~second_prompt_marker:resumed_prompt
      ~third_prompt_marker:restarted_prompt ~third_argv_marker:restarted_argv
      ~later_lines:[[Emit (assistant ~turn_id:"carrier-restarted" "RESTARTED");
                     Emit (result ~turn_id:"carrier-restarted" "RESTARTED")]]
      [Emit (assistant ~turn_id:"before-receipts" "STARTED");
       Emit (result ~turn_id:"before-receipts" "STARTED")]
      [Emit blocking_limit_diagnostic;Emit blocking_limit_result]
      (fun cli_path ->
        let turn goal = match run_keeper_turn ~base_path ~cli_path ~goal () with
          | Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error) in
        turn "Start before any receipt";
        R.retain base_path;
        inline := R.inline base_path;
        turn "Resume with the retained receipts");
    let sha256 = Agent_core_sha256.hex !inline in
    let restarted = R.read restarted_prompt and argv = R.read restarted_argv in
    check bool "the refused Resume carried every receipt inline" true
      (R.carries_each (R.read resumed_prompt));
    check bool "the restart opens a fresh session" true
      (String_util.contains_substring argv "--session-id=");
    check bool "the restart does not resume the refused session" false
      (String_util.contains_substring argv "--resume=");
    check bool "the restart carries no receipt inline" true (R.carries_none restarted);
    check bool "the restart names the blob of the inline text" true
      (String_util.contains_substring restarted sha256);
    check int "the completed restart acknowledges every loaded receipt" 0
      (List.length (Keeper_client_tool_outbox.receipt_ids (R.pending base_path))))
;;

(* The Start that takes the place of a session refused for its size. That run
   could not send again, so no hook switched its carrier and only the session
   record tells the next run of the refusal: its first request carries the
   address form (RFC retained-results-carrier-shrinks-to-an-address 5.5). *)
let superseding_start_carries_the_address_form ~failure ~detail =
  let module R = Retained_overflow in
  let module Store = Keeper_official_client_session_store in
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None R.keeper_name;
    let now = Time_compat.now () in
    R.store (fun () ->
      let claimed =
        R.get
          (Store.claim ~base_path ~keeper_name:R.keeper_name ~expected:None
             ~client_kind:Store.Claude_code ~owner_epoch:(Store.process_epoch ())
             ~runtime_id:"claude.claude-fixture"
             ~tool_surface_sha256:(Agent_core_sha256.digest_string "refused-surface")
             ~updated_at:now)
      in
      match
        Store.require_recovery ~base_path ~keeper_name:R.keeper_name ~expected:claimed
          ~failure ~detail ~required_at:now
      with
      | Ok _ -> ()
      | Error detail -> fail detail);
    R.retain base_path;
    let inline = R.inline base_path in
    let sha256 = Agent_core_sha256.digest_string inline in
    let prompt_marker = Filename.concat base_path "carrier-superseding-input" in
    with_fixture ~prompt_marker
      [Emit (assistant ~turn_id:"carrier-superseded" "SUPERSEDED");
       Emit (result ~turn_id:"carrier-superseded" "SUPERSEDED")]
      (fun cli_path ->
        match run_keeper_turn ~base_path ~cli_path ~goal:"Continue after the refused session" () with
        | Ok _ -> ()
        | Error error -> fail (Agent_core.Error.to_string error));
    let started = R.read prompt_marker in
    check bool "the superseding Start carries no receipt inline" true (R.carries_none started);
    check bool "the superseding Start names the blob of the inline text" true
      (String_util.contains_substring started (Agent_core_sha256.to_hex sha256));
    check (option string) "the blob holds the inline text" (Some inline) (R.held base_path sha256);
    check int "the completed Start acknowledges every loaded receipt" 0
      (List.length (Keeper_client_tool_outbox.receipt_ids (R.pending base_path))))
;;

let test_a_start_superseding_a_fenced_size_refusal_carries_the_address_form () =
  superseding_start_carries_the_address_form
    ~failure:Keeper_official_client_session_store.(Input_rejected Effect_fenced)
    ~detail:"the turn overflowed after a tool effect"
;;

(* A Gate continuation's resume refused as a context overflow is recorded
   [Vendor_session_full], and the receipts in its resume prompt can be what
   overflowed. *)
let test_a_start_superseding_a_full_gate_session_carries_the_address_form () =
  superseding_start_carries_the_address_form
    ~failure:Keeper_official_client_session_store.(Vendor_session_full Activity_observed)
    ~detail:"the Gate continuation's resume overflowed"
;;

(* A floor refusal came before any effect: its hook had run and had nothing
   left to shorten. The run that takes its place starts from the anchor
   alone, and the receipts the refused run kept still go by address. *)
let test_a_start_superseding_a_floor_refusal_carries_the_address_form () =
  superseding_start_carries_the_address_form
    ~failure:Keeper_official_client_session_store.(Input_rejected Bootstrap_floor_exceeded)
    ~detail:"the smallest request the run could send overflowed"
;;

(* A run that offers keeper_artifact_read names it in the address form. *)
let test_address_form_names_the_offered_reader () =
  let module R = Retained_overflow in
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    R.retain base_path;
    let second_prompt_marker = Filename.concat base_path "carrier-reader-input" in
    with_fixture_sequence ~second_prompt_marker
      [Emit blocking_limit_diagnostic;Emit blocking_limit_result]
      [Emit (assistant ~turn_id:"carrier-read" "READ");
       Emit (result ~turn_id:"carrier-read" "READ")]
      (fun cli_path ->
        match run_keeper_turn ~tools:[Argument_start_fixture.reader base_path]
                ~base_path ~cli_path ~goal:"Continue from the retained results" () with
        | Ok _ -> ()
        | Error error -> fail (Agent_core.Error.to_string error));
    let second = R.read second_prompt_marker in
    check bool "the retry carries no receipt inline" true (R.carries_none second);
    check bool "the address form names the offered reader" true
      (String_util.contains_substring second
         ("read the receipts with " ^ Keeper_runtime_schemas_toml.artifact_read.name));
    check bool "a run offered the reader does not say it cannot read" false
      (String_util.contains_substring second "cannot read the receipts"))
;;

let suites =
  [ ( "native effort authority",
        List.map (fun (name, selected, expected_effort, expected_thinking) ->
          test_case name `Quick
            (test_selected_claude_inference_survives_catalog_reload ~http_accepted:[Low]
               ~selected ~replacement:selected ~expected_effort ~expected_thinking))
          ["Keeper omission ignores a colliding HTTP ladder", None, None, None;
           "Keeper explicit none ignores a colliding HTTP ladder", Some None_, None, Some "disabled";
           "Keeper low ignores a colliding HTTP ladder", Some Low, Some "low", None;
           "Keeper medium ignores a colliding HTTP ladder", Some Medium, Some "medium", None;
           "Keeper high ignores a colliding HTTP ladder", Some High, Some "high", None;
           "Keeper xhigh ignores a colliding HTTP ladder", Some XHigh, Some "xhigh", None;
           "Keeper max ignores a colliding HTTP ladder", Some Max, Some "max", None]
        @ [test_case "Keeper hook override ignores a colliding HTTP ladder" `Quick
             (test_selected_claude_inference_survives_catalog_reload ~http_accepted:[Low]
                ~hook_effort:(Some Ultra) ~selected:(Some High) ~replacement:(Some High)
                ~expected_effort:(Some "max") ~expected_thinking:None);
           test_case "Keeper hook clear leaves native effort absent" `Quick
             (test_selected_claude_inference_survives_catalog_reload ~http_accepted:[Low]
                ~hook_effort:None ~selected:(Some High) ~replacement:(Some High)
                ~expected_effort:None ~expected_thinking:None)])
  ; ( "selected inference"
    , [ test_case "selected high survives a replacement low" `Quick
            (test_selected_claude_inference_survives_catalog_reload
               ~selected:(Some High) ~replacement:(Some Low) ~expected_effort:(Some "high") ~expected_thinking:None)
      ; test_case "selected high survives removing the effort declaration" `Quick
            (test_selected_claude_inference_survives_catalog_reload
               ~selected:(Some High) ~replacement:None ~expected_effort:(Some "high") ~expected_thinking:None)
      ; test_case "selected absence survives adding a live low" `Quick
            (test_selected_claude_inference_survives_catalog_reload
               ~selected:None ~replacement:(Some Low) ~expected_effort:None ~expected_thinking:None)
      ; test_case "selected explicit none survives a replacement low" `Quick
            (test_selected_claude_inference_survives_catalog_reload
               ~selected:(Some None_) ~replacement:(Some Low) ~expected_effort:None ~expected_thinking:(Some "disabled"))
      ; test_case "selected high survives removing its runtime" `Quick
            (test_selected_claude_inference_survives_catalog_reload ~remove_runtime:true
               ~selected:(Some High) ~replacement:(Some Low) ~expected_effort:(Some "high") ~expected_thinking:None)
      ; test_case "a hook overrides selected high with native max" `Quick
            (test_selected_claude_inference_survives_catalog_reload ~hook_effort:(Some Ultra)
               ~selected:(Some High) ~replacement:(Some Low) ~expected_effort:(Some "max") ~expected_thinking:None)
      ; test_case "a hook clears the selected effort" `Quick
            (test_selected_claude_inference_survives_catalog_reload ~hook_effort:None
               ~selected:(Some High) ~replacement:(Some Low) ~expected_effort:None ~expected_thinking:None)
      ] )
  ; ( "async result outbox"
    , [ test_case "original result is delivered on Start and Resume" `Quick
           test_original_outbox_result_is_delivered_on_start_and_resume
      ; test_case "real Keeper acceptance rejection preserves loaded and new originals" `Quick
           test_rejecting_keeper_accept_preserves_loaded_and_new_originals
      ; test_case "a Start sends retained results once ahead of its history" `Quick
           test_a_start_sends_retained_results_once_ahead_of_its_history
      ; test_case "retained receipts go by address after an overflow" `Quick
           test_retained_receipts_go_by_address_after_an_overflow
      ; test_case "a Resume overflow restarts with the address form" `Quick
           test_resume_overflow_restarts_with_the_address_form
      ; test_case "the restart after a Resume overflow is a fresh Start by address" `Quick
           test_resume_overflow_restart_is_a_fresh_start_by_address
      ; test_case "a Start superseding a fenced size refusal carries the address form" `Quick
           test_a_start_superseding_a_fenced_size_refusal_carries_the_address_form
      ; test_case "a Start superseding a full Gate session carries the address form" `Quick
           test_a_start_superseding_a_full_gate_session_carries_the_address_form
      ; test_case "a Start superseding a floor refusal carries the address form" `Quick
           test_a_start_superseding_a_floor_refusal_carries_the_address_form
      ; test_case "the address form names the offered reader" `Quick
           test_address_form_names_the_offered_reader
      ] )
  ; ( "start seed"
    , [ test_case
            "the Librarian front reaches the list"
            `Quick
            test_the_librarian_front_reaches_the_list
      ; test_case
            "a working state that displaces nothing goes"
            `Quick
            test_a_working_state_that_displaces_nothing_goes
      ; test_case
            "a working state beside the turn carrier passes the composition check"
            `Quick
            test_a_working_state_beside_the_turn_carrier_passes_the_composition_check
      ] )
  ]

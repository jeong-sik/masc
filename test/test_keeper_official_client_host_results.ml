open Alcotest
open Masc
open Test_keeper_official_client_host_fixture

module Host = Keeper_official_client_host

(* What the operator's window currently says. The store takes the window as an
   argument -- it is reachable from a raw Domain, where reading a setting
   raises -- so every caller names it. These cases are not about the window and
   pass what production passes. *)
let history_retained () =
  File_setting.(read checkpoint_history_retained)

(* Stateful input can have an identical URL receipt after every action. *)
let test_repeated_browser_input_remains_deliverable () =
  let shift_enter = `Assoc ["action", `String "press_key"; "key", `String "Enter";
    "modifiers", `List [`String "Shift"]] in
  let text value = `Assoc ["action", `String "type_text"; "text", `String value] in
  let editing = [text "line one"; shift_enter; text "line two"; shift_enter;
    text "line three"; shift_enter; text "line four"] in
  let movement = List.init 6 (fun _ -> `Assoc ["action", `String "press_key";
    "key", `String "ArrowDown"]) in
  List.iter (fun runtime_label ->
    List.iter (fun with_boundary ->
      List.iter (fun inputs -> with_active_raw_trace (fun ~path:_ ~active ->
        let executed = ref [] in
        let scope, _, target = prepare_direct_execution () in
        let on_tool_boundary = if with_boundary then
            Some (fun ~tool_name -> Masc.Keeper_agent_run.For_testing.official_client_tool_boundary
              ~repetition_execution:(Some scope) ~tool_name) else None in
        let tool, terminal_error = one_dynamic_tool ~active ~runtime_label ~name:"BrowserInteract"
          ?on_tool_boundary
          (fun input -> executed := input :: !executed;
            Masc.Keeper_repetition_scope.Execution.observe scope ~target scoped_observation;
            Ok {Agent_core.Types.content = "{\"tabId\":4,\"url\":\"https://example.test/editor\"}";
                content_blocks = None; _meta = None}) in
        List.iteri (fun i input ->
          let result = tool.call ~call_id:(Printf.sprintf "editor-%d" i) input in
          check bool "each input succeeds" true result.success;
          check bool "repeated receipt never invents a stop" true (Option.is_none result.abort_turn)) inputs;
        check bool "all intended inputs executed in order" true (List.rev !executed = inputs);
        check (option string) "no fabricated terminal error" None !terminal_error)) [editing; movement])
      [false; true]) ["Codex"; "Claude Code"; "Antigravity"]
;;

let image_result ~receipt ~media_type ~data _ =
  Ok { Agent_core.Types.content = receipt
     ; content_blocks =
         Some [ Llm_provider.Types.Image { media_type; source = Base64 data } ]
     ; _meta = None }
;;

let test_image_result_is_refused_when_the_model_takes_no_image () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let tool, _terminal_error = one_dynamic_tool
      ~accepts_image_input:false
      ~active
      (image_result ~receipt:"screenshot receipt" ~media_type:"image/png" ~data:"aW1n")
    in
    let result = tool.call ~call_id:"vision-denied" (`Assoc []) in
    check bool "an image a text-only model cannot read is not a success"
      false result.success;
    check string "the refusal names the cause and keeps the receipt"
      "official-client tool result cannot deliver image content to a runtime \
       whose model does not accept image input\nscreenshot receipt"
      result.content)
;;

let test_image_result_reaches_a_model_that_accepts_images () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let tool, _terminal_error = one_dynamic_tool
      ~accepts_image_input:true
      ~active
      (image_result ~receipt:"screenshot receipt" ~media_type:"image/png" ~data:"aW1n")
    in
    let result = tool.call ~call_id:"vision-allowed" (`Assoc []) in
    check bool "a vision model still receives the image" true result.success;
    check string "the receipt is untouched" "screenshot receipt" result.content)
;;

let png_pixels =
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="

let test_image_result_stores_an_artifact_handle_for_a_text_only_model () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let base_path = Filename.temp_dir "official-image-store-" "" in
    Fun.protect
      ~finally:(fun () ->
        Fs_compat.remove_tree base_path)
      (fun () ->
        let tool, _terminal_error = one_dynamic_tool
          ~accepts_image_input:false
          ~base_path
          ~active
          (image_result ~receipt:"screenshot receipt" ~media_type:"image/png" ~data:png_pixels)
        in
        let result = tool.call ~call_id:"vision-stored" (`Assoc []) in
        check bool "a stored image keeps the applied tool effect a success" true result.success;
        check string "the producer receipt is untouched" "screenshot receipt" result.content;
        match result.content_blocks with
        | Some [ Llm_provider.Types.Text placeholder ] ->
          let prefix = "[image artifact:" in
          check bool "the placeholder names an artifact handle"
            (String.length placeholder > String.length prefix
             && String.sub placeholder 0 (String.length prefix) = prefix)
            true;
          let start = String.length prefix in
          let stop =
            match String.index_from_opt placeholder start ' ' with
            | Some stop -> stop
            | None -> fail "the placeholder has no handle terminator"
          in
          let handle = String.sub placeholder start (stop - start) in
          check int "the artifact handle is 64 characters" 64 (String.length handle);
          let dir =
            Filename.concat
              (Keeper_vision_tool.vision_keepers_dir ~base_path ())
              ("keeper-raw-authority" ^ ".vision")
          in
          (match
             Keeper_vision_tool.load_artifact ~dir
               (Multimodal.Vision_artifact_store.of_string handle)
           with
           | Error error ->
             fail
               ("the stored artifact does not load: "
                ^ Multimodal.Vision_artifact_store.load_error_to_string error)
           | Ok bytes ->
             check string "the stored pixels are the delivered image"
               (Base64.decode_exn png_pixels) bytes)
        | _ -> fail "the image block was not replaced by an artifact placeholder"))
;;

let test_a_url_image_result_is_still_refused_for_a_text_only_model () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let tool, _terminal_error = one_dynamic_tool
      ~accepts_image_input:false
      ~active
      (fun _ ->
        Ok { Agent_core.Types.content = "url receipt"
           ; content_blocks =
               Some [ Llm_provider.Types.Image
                        { media_type = "image/png"
                        ; source = Llm_provider.Types.Url "https://fixture.invalid/x.png" } ]
           ; _meta = None })
    in
    let result = tool.call ~call_id:"vision-url" (`Assoc []) in
    check bool "a url image a text-only model cannot read is not a success" false result.success;
    check string "the refusal names the cause and keeps the receipt"
      "official-client tool result cannot deliver image content to a runtime \
       whose model does not accept image input\nurl receipt"
      result.content)
;;

let test_dispatched_image_capability_survives_runtime_replacement () =
  List.iter (fun enabled -> with_active_raw_trace (fun ~path:_ ~active ->
    let saved = Runtime_config_commit.For_testing.snapshot () in
    let config_path = Filename.temp_file "official-image-capability-" ".toml" in
    Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved; Unix.unlink config_path) (fun () ->
      let load enabled =
        Out_channel.with_open_bin config_path (fun out -> Printf.fprintf out {|[providers.official]
protocol = "claude-code"
command = "/bin/true"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "claude-code", model = "image" }]
[runtime.services.claude-code.models.image]
max-context = 400000
[runtime.services.claude-code.models.image.capabilities]
supports-image-input = %b
|} enabled);
        (match Runtime.init_default ~config_path with Ok () -> () | Error detail -> fail detail);
        match Runtime.get_runtime_by_id "official.image" with Some runtime -> runtime | None -> fail "image fixture not materialized" in
      let dispatched = load enabled in
        let replacement = load (not enabled) in
        check bool "replacement independently changes capability" (not enabled)
          (Runtime_agent.runtime_accepts_image_input ~runtime:replacement);
        let tool, _ = one_dynamic_tool
          ~accepts_image_input:(Runtime_agent.runtime_accepts_image_input ~runtime:dispatched)
          ~active (image_result ~receipt:"original runtime receipt" ~media_type:"image/png" ~data:"aW1n") in
        let result = tool.call ~call_id:"frozen-image-capability" (`Assoc []) in
        check bool "actual tool delivery follows dispatched runtime, not same-ID replacement" enabled result.success))) [true;false]
;;

let test_codex_tool_result_image_media_type_is_checked_before_settling () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let tool, _terminal_error = one_dynamic_tool
      ~active
      (image_result ~receipt:"diagram receipt" ~media_type:"image/svg+xml"
         ~data:"PHN2Zz48L3N2Zz4=")
    in
    let result = tool.call ~call_id:"svg" (`Assoc []) in
    check bool "a media type the app-server refuses is not a success"
      false result.success;
    let has needle =
      let content = result.content in
      let n = String.length needle and h = String.length content in
      let rec scan i = i + n <= h && (String.sub content i n = needle || scan (i + 1)) in
      scan 0
    in
    check bool "the refusal names the media type and the accepted set" true
      (has "image/svg+xml" && has "image/png" && has "diagram receipt"))
;;

let test_codex_tool_result_image_data_is_checked_before_settling () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let tool, _terminal_error = one_dynamic_tool ~active
      (image_result ~receipt:"empty receipt" ~media_type:"image/png" ~data:"   ")
    in
    check bool "an image carrying no bytes is not a success" false
      (tool.call ~call_id:"empty-image" (`Assoc [])).success)
;;

(* The projector sends the blocks and never [content] when blocks are present,
   so a flat receipt that varies -- a timestamp, an elapsed duration -- used to
   change the fingerprint and let a model repeat an identical call forever. *)
let test_identical_structured_results_remain_deliverable () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let calls = ref 0 in
    let tool, _terminal_error = one_dynamic_tool ~active (fun _ ->
      incr calls;
      Ok { Agent_core.Types.content = Printf.sprintf "elapsed %dms" !calls
         ; content_blocks = Some [ Llm_provider.Types.Text "the same structured answer" ]
         ; _meta = None })
    in
    let call index = tool.call ~call_id:(Printf.sprintf "repeat-%d" index) (`Assoc []) in
    check bool "the first call is not a repeat" true
      (Option.is_none (call 1).abort_turn);
    check bool "one exact retry may be deliberate" true
      (Option.is_none (call 2).abort_turn);
    let third = call 3 in
    check bool "identical structured answer remains deliverable" true (Option.is_none third.abort_turn);
    check bool "structured answer is preserved" true
      (third.content_blocks = Some [Llm_provider.Types.Text "the same structured answer"]))
;;

let test_text_only_results_remain_deliverable () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let calls = ref 0 in
    let tool, _terminal_error = one_dynamic_tool ~active (fun _ ->
      incr calls;
      Ok { Agent_core.Types.content = Printf.sprintf "reading %d" !calls
         ; content_blocks = None
         ; _meta = None })
    in
    let call index = tool.call ~call_id:(Printf.sprintf "text-%d" index) (`Assoc []) in
    check bool "distinct text results remain deliverable" true
      (List.for_all (fun index -> Option.is_none (call index).abort_turn) [ 1; 2; 3 ]))
;;

let reject_detail = "Your call to \"effect\": errors (fix these and call again)"

let test_pre_tool_reject_is_recorded () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let pre_tool_rejects = ref [] in
    let hooks =
      { Agent_core.Hooks.empty with
        pre_tool_use = Some (fun _ -> Agent_core.Hooks.Block reject_detail)
      }
    in
    let executions = ref 0 in
    let tool, _terminal_error =
      one_dynamic_tool ~hooks ~pre_tool_rejects ~active (fun _input ->
        incr executions;
        Ok { Agent_core.Types.content = "never"; content_blocks = None; _meta = None })
    in
    let result = tool.call ~call_id:"call-reject-1" (`Assoc [ "k", `String "v" ]) in
    check bool "reject surfaces as a failed tool result" false result.success;
    check string "corrective text goes back to the CLI" reject_detail result.content;
    check int "the tool body never ran" 0 !executions;
    match !pre_tool_rejects with
    | [ reject ] ->
      check string "call id" "call-reject-1" reject.Host.call_id;
      check string "tool name" "effect" reject.Host.tool_name;
      check string "detail" reject_detail reject.Host.detail;
      check string "input" {|{"k":"v"}|} (Yojson.Safe.to_string reject.Host.input)
    | rejects ->
      fail (Printf.sprintf "expected one recorded reject, got %d" (List.length rejects)))
;;

(* One settlement for one decision.

   This host used to reach its own verdict for every pre_tool_use decision,
   and disagreed with AGENT_CORE's tool loop in two places: a hook that failed
   came back as an ordinary tool failure rather than a turn-level reject, and
   ElicitToolApproval was refused outright rather than offered to a
   caller-supplied approval callback. A keeper therefore got a different
   answer to the same hook depending on which runtime it was bound to. *)

let approval_tool ~active ?tool_approval ~executions () =
  let hooks =
    { Agent_core.Hooks.empty with
      pre_tool_use =
        Some
          (fun event ->
            (match event with
             | Agent_core.Hooks.PreToolUse {usage; _} ->
               check bool "official host has no aggregate observation" true
                 (Option.is_none usage)
             | _ -> fail "expected pre-tool hook");
            Agent_core.Hooks.ElicitToolApproval
              { question = "run the effect?"; because = "policy: effectful tool" })
    }
  in
  one_dynamic_tool ~hooks ?tool_approval ~active (fun _input ->
    incr executions;
    Ok { Agent_core.Types.content = "ran"; content_blocks = None; _meta = None })

let test_approved_tool_runs () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let executions = ref 0 in
    let asked = ref [] in
    let tool_approval (request : Agent_core.Hooks.tool_approval_request) =
      asked := request.prompt.question :: !asked;
      Agent_core.Hooks.Approved
    in
    let tool, terminal_error =
      approval_tool ~active ~tool_approval ~executions ()
    in
    let result = tool.call ~call_id:"call-approve" (`Assoc []) in
    check bool "an approved call runs" true result.success;
    check int "and runs exactly once" 1 !executions;
    check (list string) "the callback saw the hook's question"
      [ "run the effect?" ] !asked;
    check (option string) "nothing terminal happened" None !terminal_error)

let test_denied_tool_is_a_repairable_failure_not_a_dead_turn () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let executions = ref 0 in
    let tool, terminal_error =
      approval_tool ~active
        ~tool_approval:(fun _ -> Agent_core.Hooks.Denied)
        ~executions ()
    in
    let result = tool.call ~call_id:"call-deny" (`Assoc []) in
    check bool "a denied call fails" false result.success;
    check int "the tool body never ran" 0 !executions;
    (* Denial goes back to the model as a tool failure it can act on, the way
       a Block does. Killing the turn would leave the keeper unable to say
       anything about being refused. *)
    check (option string) "the turn is not killed" None !terminal_error)

let test_approval_without_a_callback_is_rejected_not_admitted () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let executions = ref 0 in
    let tool, terminal_error =
      approval_tool ~active ~executions ()
    in
    let result = tool.call ~call_id:"call-no-callback" (`Assoc []) in
    check bool "the call fails" false result.success;
    check int "the tool body never ran" 0 !executions;
    (* Fail closed: a host with nowhere to ask must not decide on the
       operator's behalf. *)
    check bool "and the turn records why it stopped" true
      (Option.is_some !terminal_error))

let test_a_failed_hook_is_a_turn_level_reject () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let hooks =
      { Agent_core.Hooks.empty with
        pre_tool_use =
          Some
            (fun _ ->
              Agent_core.Hooks.HookFailed
                { stage = Agent_core.Hooks.Pre_tool_use
                ; detail = "hook raised"
                })
      }
    in
    let executions = ref 0 in
    let tool, terminal_error =
      one_dynamic_tool ~hooks ~active (fun _input ->
        incr executions;
        Ok { Agent_core.Types.content = "never"; content_blocks = None; _meta = None })
    in
    let result = tool.call ~call_id:"call-hook-failed" (`Assoc []) in
    check bool "the call fails" false result.success;
    check int "the tool body never ran" 0 !executions;
    (* A hook that failed is not something the model can repair by calling
       differently, so it stops the turn rather than reading as one bad call.
       This host used to return it as an ordinary tool failure. *)
    check bool "the turn records why it stopped" true
      (Option.is_some !terminal_error))

let persistence_checkpoint ~session_id =
  Agent_core.Checkpoint.
    { provider_binding = None; version = checkpoint_version
    ; session_id
    ; agent_name = "reject-persistence"
    ; model = "test-model"
    ; system_prompt = None
    ; messages = [ Agent_core.Types.text_message Agent_core.Types.User "seed" ]
    ; usage = Agent_core.Types.empty_usage
    ; turn_count = 3
    ; created_at = 1_700_000_000.0
    ; tools = []
    ; tool_choice = None
    ; disable_parallel_tool_use = false
    ; temperature = None
    ; top_p = None
    ; top_k = None
    ; min_p = None
    ; enable_thinking = None
    ; preserve_thinking = None
    ; response_format = Agent_core.Types.Off
    ; reasoning_effort = None
    ; cache_system_prompt = false
    ; context = Agent_core.Context.create_sync ()
    ; pending_input = None
    ; working_context = None
    }
;;

let reject ~call_id ~detail =
  { Host.call_id; tool_name = "keeper_broadcast"; input = `Assoc []; detail }
;;

let test_persist_appends_roundtrips_in_call_order () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let session_dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "reject-persist-%06x" (Random.bits ()))
  in
  Fs_compat.mkdir_p session_dir;
  let session_id = "trace-reject-persist" in
  (match
     Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
       ~history_retained:(history_retained ())
       ~session_dir
       (persistence_checkpoint ~session_id)
   with
   | Ok _ -> ()
   | Error detail -> fail ("seed checkpoint save failed: " ^ detail));
  (* The host records rejects newest-first; this list is exactly the
     ref shape a dead turn hands over. *)
  let rejects =
    [ reject ~call_id:"call-2" ~detail:"second correction"
    ; reject ~call_id:"call-1" ~detail:"first correction"
    ]
  in
  (match Host.persist_pre_tool_rejects ~keeper_name:"reject-keeper" ~session_dir ~session_id rejects with
   | Ok persisted -> check int "two rejects persisted" 2 persisted
   | Error detail -> fail ("persist failed: " ^ detail));
  match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id with
  | Error _ -> fail "checkpoint reload failed"
  | Ok checkpoint ->
    check int "seed + two round-trips" 5 (List.length checkpoint.messages);
    (match List.filteri (fun i _ -> i >= 1) checkpoint.messages with
     | [ use_1; result_1; use_2; result_2 ] ->
       let tool_use label (message : Agent_core.Types.message) expected_id =
         match message.content with
         | [ Agent_core.Types.ToolUse { id; name; _ } ] ->
           check string (label ^ " id") expected_id id;
           check string (label ^ " name") "keeper_broadcast" name
         | _ -> fail (label ^ " is not a single ToolUse block")
       in
       let tool_result
             label
             (message : Agent_core.Types.message)
             expected_id
             expected_detail
         =
         match message.content with
         | [ Agent_core.Types.ToolResult { tool_use_id; content; outcome; _ } ] ->
           check string (label ^ " tool_use_id") expected_id tool_use_id;
           check string (label ^ " content") expected_detail content;
           (match outcome with
            | Agent_core.Types.Tool_failed
                { failure_kind = Agent_core.Types.Validation_error
                ; error_class = Some Agent_core.Types.Deterministic
                } -> ()
            | _ ->
              fail (label ^ " outcome is not the deterministic validation failure"))
         | _ -> fail (label ^ " is not a single ToolResult block")
       in
       tool_use "first round-trip use" use_1 "call-1";
       tool_result "first round-trip result" result_1 "call-1" "first correction";
       tool_use "second round-trip use" use_2 "call-2";
       tool_result "second round-trip result" result_2 "call-2" "second correction"
     | _ -> fail "appended message window has the wrong shape")
;;

(* The last closed turn ended on a call. [answered]: its result was stored
   after that turn, so the open messages start with a result whose call is in
   the closed ones. Otherwise the call is still open. *)
let test_persist_after_a_turn_that_ended_on_a_call ~answered () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let keeper_name = "reject-keeper" in
  let session_dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "reject-persist-call-%06x" (Random.bits ()))
  in
  Fs_compat.mkdir_p session_dir;
  let session_id = "trace-reject-after-call" in
  let call =
    Agent_core.Types.make_message ~role:Agent_core.Types.Assistant
      [ Agent_core.Types.ToolUse { id = "call-0"; name = "keeper_broadcast"; input = `Assoc [] } ]
  in
  let result : Agent_core.Types.message =
    { (Agent_core.Types.make_message ~role:Agent_core.Types.Tool
         [ Agent_core.Types.ToolResult
             { tool_use_id = "call-0"
             ; content = "sent"
             ; outcome = Agent_core.Types.Tool_succeeded
             ; json = None
             ; content_blocks = None
             }
         ])
      with
      tool_call_id = Some "call-0"
    }
  in
  let load () =
    match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id with
    | Ok checkpoint -> checkpoint
    | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
  in
  Closed_turns_fixture.save ~keeper_name ~session_dir ~session_id
    (List.take 3 (Closed_turns_fixture.exchanges ~session_id 2) @ [ call ])
    [ 2; 4 ];
  if answered
  then (
    let stored = load () in
    match
      Keeper_checkpoint_store.save_agent_core_for_keeper ~keeper_name ~session_dir
        ~history_retained:(history_retained ())
        ~boundary:Agent_core.Checkpoint_objects.Turn_continues
        { stored with messages = stored.messages @ [ result ] }
    with
    | Ok (_ : Keeper_checkpoint_store.save_agent_core_outcome) -> ()
    | Error detail -> fail ("the result was not stored: " ^ detail));
  (match
     Host.persist_pre_tool_rejects ~keeper_name ~session_dir ~session_id
       [ reject ~call_id:"call-1" ~detail:"the correction" ]
   with
   | Ok persisted -> check int "the reject persisted" 1 persisted
   | Error detail -> fail ("persist failed: " ^ detail));
  let shown (message : Agent_core.Types.message) =
    match message.content with
    | [ Agent_core.Types.Text text ] -> text
    | [ Agent_core.Types.ToolUse { id; _ } ] -> "calls " ^ id
    | [ Agent_core.Types.ToolResult { tool_use_id; content; _ } ] ->
      Printf.sprintf "%s: %s" tool_use_id content
    | _ -> fail "a fixture message holds one block"
  in
  check (list string) "every call has its result, and the correction comes last"
    [ "saved question 1"
    ; "saved answer 1"
    ; "saved question 2"
    ; "calls call-0"
    ; "call-0: " ^ (if answered then "sent" else Keeper_transcript_unit.interrupted_tool_result_content)
    ; "calls call-1"
    ; "call-1: the correction"
    ]
    (List.map shown (load ()).messages)
;;

let test_persist_skips_when_no_checkpoint_exists () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let session_dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "reject-persist-empty-%06x" (Random.bits ()))
  in
  Fs_compat.mkdir_p session_dir;
  match
    Host.persist_pre_tool_rejects
      ~keeper_name:"reject-keeper"
      ~session_dir
      ~session_id:"trace-absent"
      [ reject ~call_id:"call-x" ~detail:"lost" ]
  with
  | Ok persisted ->
    check int "no replay exists to correct, so nothing persists" 0 persisted
  | Error detail -> fail ("missing checkpoint must not be an error: " ^ detail)
;;

(* A result bound is declared only for a tool the bundle bounded, with that
   bound. A tool the bundle named no bound for declares nothing, so the
   client keeps its own threshold. *)
let test_result_bound_follows_the_bundle_bounds () =
  let bound plan name =
    match Host.result_bound_of_plan plan name with
    | Runtime_official_client_tool.Bounded_bytes bytes -> Some bytes
    | Runtime_official_client_tool.Unbounded -> None
  in
  let declared =
    Host.declared_plan
      ~on_demand:[ "unbounded__search" ]
      ~result_bounds:[ "keeper_task_done", 16384 ]
  in
  check (option int) "no declaration bounds nothing" None
    (bound Host.All_on_demand "keeper_task_done");
  check (option int) "a bounded tool declares its bound" (Some 16384)
    (bound declared "keeper_task_done");
  check (option int) "a tool with no bound in the plan declares none" None
    (bound declared "unbounded__search")
;;

let effect_cell_at (reading : Keeper_provider_attempt_effect.t) =
  let module Cell = Keeper_official_client_attempt.Effect_cell in
  let cell = Cell.create () in
  (match reading with
   | Keeper_provider_attempt_effect.No_effect_observed -> ()
   | Keeper_provider_attempt_effect.Observation_unavailable -> Cell.unobserved cell
   | Keeper_provider_attempt_effect.Effect_attempted -> Cell.attempted cell);
  cell
;;

let check_effect_moves label move cases =
  List.iter
    (fun (before, expected) ->
       let cell = effect_cell_at before in
       move cell;
       move cell;
       check string
         (Printf.sprintf "%s from %s" label (Keeper_provider_attempt_effect.to_string before))
         (Keeper_provider_attempt_effect.to_string expected)
         (Keeper_provider_attempt_effect.to_string
            (Keeper_official_client_attempt.Effect_cell.read cell)))
    cases
;;

let test_uncertainty_keeps_a_stronger_effect_reading () =
  check_effect_moves "unobserved" Keeper_official_client_attempt.Effect_cell.unobserved
    Keeper_provider_attempt_effect.
      [ No_effect_observed, Observation_unavailable
      ; Observation_unavailable, Observation_unavailable
      ; Effect_attempted, Effect_attempted ]
;;

let test_a_quiet_record_clears_only_uncertainty () =
  check_effect_moves "quiet" Keeper_official_client_attempt.Effect_cell.quiet
    Keeper_provider_attempt_effect.
      [ No_effect_observed, No_effect_observed
      ; Observation_unavailable, No_effect_observed
      ; Effect_attempted, Effect_attempted ]
;;

let test_an_attempted_effect_replaces_every_reading () =
  check_effect_moves "attempted" Keeper_official_client_attempt.Effect_cell.attempted
    Keeper_provider_attempt_effect.
      [ No_effect_observed, Effect_attempted
      ; Observation_unavailable, Effect_attempted
      ; Effect_attempted, Effect_attempted ]
;;

let test_shown_text_outlasts_a_quiet_record () =
  let module Cell = Keeper_official_client_attempt.Effect_cell in
  check_effect_moves "text shown, then quiet"
    (fun cell -> Cell.text_shown cell; Cell.quiet cell)
    Keeper_provider_attempt_effect.
      [ No_effect_observed, Observation_unavailable
      ; Observation_unavailable, Observation_unavailable
      ; Effect_attempted, Effect_attempted ]
;;

(* A turn starts again with less history when nothing of it can happen twice,
   its input is the Keeper's own history and no client session holds it. *)
let test_what_lets_a_turn_start_again_with_less () =
  let module Cell = Keeper_official_client_attempt.Effect_cell in
  let keepers_own = Keeper_request_source.Keeper_history { trace_id = "own-history" } in
  let case label expected ?(input_source = keepers_own) ?continuation report =
    let cell = Cell.create () in
    report cell;
    check bool label expected
      (Keeper_official_client_attempt.may_start_smaller
         ~input_source ~official_client_continuation:continuation cell)
  in
  case "nothing was reported" true ignore;
  case "the client compacted its own context" true (fun cell ->
    Cell.own_call cell ~call_id:"compaction";
    Cell.session_work cell ~call_id:"compaction");
  case "the client ran a call that nothing explains" false (fun cell ->
    Cell.own_call cell ~call_id:"unknown");
  case "a reader was shown text" false Cell.text_shown;
  case "the caller made the input" false
    ~input_source:Keeper_request_source.(Sessionless Completion_review) ignore;
  case "the turn goes on in a session of the client" false ~continuation:() ignore
;;

let suites =
  [ ( "tool results"
    , [ test_case "image result refused when the model takes no image" `Quick
            test_image_result_is_refused_when_the_model_takes_no_image
      ; test_case "image result reaches a model that accepts images" `Quick
            test_image_result_reaches_a_model_that_accepts_images
      ; test_case "image result stores an artifact handle for a text-only model" `Quick
            test_image_result_stores_an_artifact_handle_for_a_text_only_model
      ; test_case "a url image result is still refused for a text-only model" `Quick
            test_a_url_image_result_is_still_refused_for_a_text_only_model
      ; test_case "dispatched image capability survives same-ID runtime replacement" `Quick
            test_dispatched_image_capability_survives_runtime_replacement
      ; test_case "codex tool-result image media type checked before settling" `Quick
            test_codex_tool_result_image_media_type_is_checked_before_settling
      ; test_case "codex tool-result image data checked before settling" `Quick
            test_codex_tool_result_image_data_is_checked_before_settling
      ; test_case "identical structured results remain deliverable" `Quick
            test_identical_structured_results_remain_deliverable
      ; test_case "text-only results remain deliverable" `Quick
            test_text_only_results_remain_deliverable
      ; test_case "repeated editor input settles through the shared host" `Quick
            test_repeated_browser_input_remains_deliverable
      ; test_case
            "the result bound follows the bundle bounds"
            `Quick
            test_result_bound_follows_the_bundle_bounds
      ] )
  ; ( "pre_tool_use settles through one gate"
    , [ test_case
            "an approved call runs"
            `Quick
            test_approved_tool_runs
      ; test_case
            "a denied call fails without killing the turn"
            `Quick
            test_denied_tool_is_a_repairable_failure_not_a_dead_turn
      ; test_case
            "approval with no callback is rejected, not admitted"
            `Quick
            test_approval_without_a_callback_is_rejected_not_admitted
      ; test_case
            "a failed hook stops the turn"
            `Quick
            test_a_failed_hook_is_a_turn_level_reject
      ] )
  ; ( "reject round-trip persistence"
    , [ test_case
            "pre_tool_use Block is recorded with its call identity"
            `Quick
            test_pre_tool_reject_is_recorded
      ; test_case
            "dead-turn rejects append to the checkpoint in call order"
            `Quick
            test_persist_appends_roundtrips_in_call_order
      ; test_case
            "dead-turn rejects follow a result whose call is in a closed turn"
            `Quick
            (test_persist_after_a_turn_that_ended_on_a_call ~answered:true)
      ; test_case
            "dead-turn rejects close a call that got no result"
            `Quick
            (test_persist_after_a_turn_that_ended_on_a_call ~answered:false)
      ; test_case
            "missing checkpoint skips persistence"
            `Quick
            test_persist_skips_when_no_checkpoint_exists
      ] )
  ; ( "attempt effect cell"
    , [ test_case
            "uncertainty keeps a stronger effect reading"
            `Quick
            test_uncertainty_keeps_a_stronger_effect_reading
      ; test_case
            "a quiet record clears only uncertainty"
            `Quick
            test_a_quiet_record_clears_only_uncertainty
      ; test_case
            "an attempted effect replaces every reading"
            `Quick
            test_an_attempted_effect_replaces_every_reading
      ; test_case
            "shown text outlasts a quiet record"
            `Quick
            test_shown_text_outlasts_a_quiet_record
      ; test_case
            "what lets a turn start again with less history"
            `Quick
            test_what_lets_a_turn_start_again_with_less
      ] )
  ]

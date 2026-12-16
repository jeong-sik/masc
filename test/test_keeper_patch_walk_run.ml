(** One run of a patch walk (RFC a-patch-cable-runs-a-named-keeper-walk §3.4,
    §3.6; §6 layer 1): the tools it is given, the prompt, the owner and input
    that pair, the pool that makes a run wait, the run base that is removed,
    and how a refusal ends. The model run is a stand-in; the isolated base and
    the pool are the real ones. Real files in temporary directories. No
    network. The Gate decision over each lookup is in
    test_keeper_patch_walk_tools, and the model run over a lane is in
    test_keeper_patch_walk_lane. *)

open Alcotest
open Masc

module Laws = Patch_walk_laws
module Run = Keeper_patch_walk_run
module Ending = Keeper_patch_walk_ending

let host_name = "walk-host"
let patch_id = "patch-a"

let with_temp_dir prefix f =
  let dir = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

let slug text =
  match Patchbay_first_class.validate_slug text with
  | Ok slug -> slug
  | Error detail -> failf "slug %S refused: %s" text detail
;;

let walk ?(tools = [ Laws.Web_search ]) ?(instructions = "WALK INSTRUCTIONS") () =
  { Patchbay_walks.id = slug "lookup"; keeper = host_name; tools; instructions }
;;

let host = Run.For_testing.host ~name:host_name ~runtime_id:"fixture.runtime"
    ~persona:"HOST PERSONA" ~keeper_always_allow:false

let runs_dir ~base_path =
  List.fold_left Filename.concat (Common.masc_dir_from_base_path ~base_path)
    [ "patchbay"; "walk-runs" ]
;;

let entries dir = if Sys.file_exists dir then Array.to_list (Sys.readdir dir) else []

let outcome_label : string Laws.outcome -> string = function
  | Laws.Answered text -> "answered " ^ text
  | Laws.Answered_reviewed text -> "answered_reviewed " ^ text
  | Laws.Blocked (_ : Laws.block_reason) -> "blocked"
  | Laws.Failed Laws.Runtime_refused -> "failed runtime_refused"
  | Laws.Failed Laws.Walk_error -> "failed walk_error"
  | Laws.Failed
      ( Laws.Review_runtime_refused | Laws.Review_error | Laws.Review_no_verdict
      | Laws.Review_many_verdicts ) -> "failed review"
;;

let run_case ?(walk = walk ()) ?(event = "EVENT TEXT") ?(record = ignore)
    ?(read_host = fun () -> host) ~drive ~pool ~base_path () =
  match
    Run.For_testing.run ~drive ~pool ~base_path ~config_dir:None ~patch_id ~host:read_host walk ~event
      ~record_tool_call:record
  with
  | Ok finished -> finished
  | Error Run.Review_not_run -> fail "a layer 1 walk asked for a review"
;;

let answering text ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ = Ok (Some text)

(* Only the declared lookups, named by the Patchbay codec, reach the run. A
   walk that declares none gets none. *)
let test_only_declared_tools () =
  with_temp_dir "patch-walk-tools-" (fun base_path ->
    Eio_main.run (fun _env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let offered declared =
        let seen = ref [] in
        let drive ~workspace:_ ~system_prompt:_ ~goal:_ ~tools =
          seen := List.map (fun (tool : Agent_core.Tool.t) -> tool.Agent_core.Tool.schema.name) tools;
          Ok (Some "done")
        in
        ignore (run_case ~walk:(walk ~tools:declared ()) ~drive ~pool ~base_path ());
        !seen
      in
      check (list string) "the declared lookup, by its codec name"
        (List.map Patchbay_walks.walk_tool_name (Laws.run_tools [ Laws.Web_search ]))
        (offered [ Laws.Web_search ]);
      check (list string) "the codec name is the host's own search tool" [ "masc_web_search" ]
        (offered [ Laws.Web_search ]);
      check (list string) "no declared lookup, no tool" [] (offered [])))
;;

(* The walk's instructions come first, then the host's persona; the event is
   the user message and never part of the system prompt. *)
let test_system_prompt_order () =
  check string "instructions, then persona"
    "WALK INSTRUCTIONS\n\n<persona>\nHOST PERSONA\n</persona>"
    (Run.system_prompt ~instructions:"WALK INSTRUCTIONS" ~persona:"HOST PERSONA");
  check string "a blank persona is left out" "WALK INSTRUCTIONS"
    (Run.system_prompt ~instructions:"WALK INSTRUCTIONS" ~persona:"  ");
  with_temp_dir "patch-walk-prompt-" (fun base_path ->
    Eio_main.run (fun _env ->
      let seen = ref ("", "") in
      let drive ~workspace:_ ~system_prompt ~goal ~tools:_ =
        seen := (system_prompt, goal);
        Ok (Some "done")
      in
      ignore (run_case ~drive ~pool:(Run.For_testing.pool ~max_concurrent:1) ~base_path ());
      let system_prompt, goal = !seen in
      check string "the run gets that system prompt"
        "WALK INSTRUCTIONS\n\n<persona>\nHOST PERSONA\n</persona>" system_prompt;
      check string "the event is the user message" "EVENT TEXT" goal))
;;

(* A patch walk takes only its own input, and its input goes to no other
   owner. *)
let test_owner_and_input_pair () =
  let owner =
    Keeper_turn_driver.For_testing.patch_walk_owner ~patch_id ~walk_id:(slug "lookup")
      ~host:host_name
  in
  let pairs walk_owner input =
    Result.is_ok (Keeper_turn_driver.For_testing.walk_input_pairing walk_owner input)
  in
  let open Keeper_request_source in
  check bool "a patch walk takes its event" true (pairs owner (Sessionless Patch_walk));
  List.iter
    (fun input -> check bool "a patch walk takes nothing else" false (pairs owner input))
    [ Sessionless Fork_snapshot; Sessionless Slack_guest; Sessionless Completion_review;
      Keeper_history { trace_id = "trace-1" } ];
  check bool "a one-shot walk does not take a patch walk's event" false
    (pairs Keeper_turn_driver.One_shot_walk (Sessionless Patch_walk));
  (* A patch walk stays on its host's own assignment, as a guest walk does. *)
  match Keeper_turn_driver.spill_of_walk_owner owner with
  | Runtime.Own_assignment_only -> ()
  | Runtime.Operator_keeper_spill -> fail "a patch walk spilled into the spare lane"
;;

(* With one slot, a second run waits for the first to end, and then runs. Its
   host is read only then, so it starts on what the host is at that time. *)
let test_a_full_pool_waits () =
  with_temp_dir "patch-walk-pool-" (fun base_path ->
    Eio_main.run (fun _env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let first_started, set_first_started = Eio.Promise.create () in
      let release_first, set_release_first = Eio.Promise.create () in
      let second_started = ref false in
      let host_read = ref false in
      let read_host () =
        host_read := true;
        host
      in
      let first ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
        Eio.Promise.resolve set_first_started ();
        Eio.Promise.await release_first;
        Ok (Some "first")
      in
      let second ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
        second_started := true;
        Ok (Some "second")
      in
      Eio.Switch.run (fun sw ->
        let a = Eio.Fiber.fork_promise ~sw (fun () -> run_case ~drive:first ~pool ~base_path ()) in
        Eio.Promise.await first_started;
        let b = Eio.Fiber.fork_promise ~sw (fun () ->
          run_case ~read_host ~drive:second ~pool ~base_path ()) in
        for _ = 1 to 20 do Eio.Fiber.yield () done;
        check bool "the second run has not started" false !second_started;
        check bool "the second run has not read its host" false !host_read;
        check bool "the second run has not ended" true (Option.is_none (Eio.Promise.peek b));
        Eio.Promise.resolve set_release_first ();
        let a = Eio.Promise.await_exn a and b = Eio.Promise.await_exn b in
        check string "the first answered" "answered first" (outcome_label a.Run.outcome);
        check string "the second answered after waiting" "answered second"
          (outcome_label b.Run.outcome))))
;;

(* The run's base exists while the model runs and is gone after, whether the
   run answered or raised; a raise gives its pool slot back. *)
let test_the_run_base_is_removed () =
  with_temp_dir "patch-walk-base-" (fun base_path ->
    Eio_main.run (fun env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let during = ref None in
      let drive ~workspace ~system_prompt:_ ~goal:_ ~tools:_ =
        let path = Keeper_isolated_walk.canonical_walk_base workspace in
        during := Some (path, Sys.file_exists path);
        Ok (Some "done")
      in
      let finished = run_case ~drive ~pool ~base_path () in
      (match !during with
       | Some (path, existed) ->
         check bool "the base existed during the run" true existed;
         check bool "the base is gone after" false (Sys.file_exists path)
       | None -> fail "the model run did not start");
      check bool "the clean-up succeeded" true (Result.is_ok finished.Run.cleanup);
      check (list string) "no run base is left" [] (entries (runs_dir ~base_path));
      let raising ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ = failwith "model run raised" in
      (match run_case ~drive:raising ~pool ~base_path () with
       | (_ : Run.finished) -> fail "the raise was swallowed"
       | exception Failure _ -> ());
      check (list string) "no run base is left after a raise" [] (entries (runs_dir ~base_path));
      let again =
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
          run_case ~drive:(answering "again") ~pool ~base_path ())
      in
      check string "the slot came back" "answered again" (outcome_label again.Run.outcome)))
;;

let required_tools_error reason =
  Keeper_required_tools.to_core_error { Keeper_required_tools.runtime_id = "lane.candidate"; reason }
;;

let native_none_refused =
  required_tools_error Keeper_required_tools.Native_tools_cannot_be_disabled
;;

(* The failure of a lane whose candidates ended with [attempts], returning the
   last one's error. *)
let lane_failure ?(held = []) attempts =
  { Keeper_turn_driver.error = List.nth attempts (List.length attempts - 1)
  ; attempt_errors = attempts
  ; held
  }
;;

let ending_label failure =
  match Ending.of_failure failure with
  | Laws.Walk_refused -> "refused"
  | Laws.Walk_crashed -> "crashed"
  | Laws.Walk_answer (_ : string) -> "answer"
;;

(* A walk is refused only when every candidate refused it. One that failed
   some other way, or still waits for its provider, could have run the walk,
   whatever the last candidate said. *)
let test_only_a_whole_lane_of_refusals_is_a_refusal () =
  let down = Agent_core.Error.Internal "provider down" in
  let sessions_at_home =
    Keeper_official_client_session_refusal.(core_error Guest_sessions_in_server_home)
  in
  check string "every candidate refused" "refused"
    (ending_label (lane_failure [ sessions_at_home; native_none_refused ]));
  check string "one was down before the last refused" "crashed"
    (ending_label (lane_failure [ down; native_none_refused ]));
  check string "the last was down after one refused" "crashed"
    (ending_label (lane_failure [ native_none_refused; down ]));
  check string "one still waits for its provider" "crashed"
    (ending_label
       (lane_failure
          ~held:[ { Keeper_runtime_walk_evidence.runtime_id = "busy.model"; until = 1.0 } ]
          [ native_none_refused ]))
;;

(* Which error of one candidate is a refusal, and how each ends the run:
   [Failed Runtime_refused] for a refusal, a walk error for any other. *)
let test_refusals_end_as_runtime_refused () =
  let ends error = ending_label (lane_failure [ error ]) in
  check string "native tools that cannot be turned off" "refused" (ends native_none_refused);
  check string "a model that carries no tools" "refused"
    (ends (required_tools_error Keeper_required_tools.Model_tools_disabled));
  check string "a binding that carries no tools" "refused"
    (ends (required_tools_error Keeper_required_tools.Binding_tools_unsupported));
  check string "a run given no tools" "crashed"
    (ends (required_tools_error Keeper_required_tools.No_tools_supplied));
  check string "sessions kept in the server's home" "refused"
    (ends
       Keeper_official_client_session_refusal.(core_error Guest_sessions_in_server_home));
  let undecided =
    [ Keeper_account_refusal.Authorization_zone_uncertain
    ; Keeper_account_refusal.Authorization_not_bootstrapped
    ]
  in
  List.iter
    (fun refusal ->
       let expected =
         if List.exists (Keeper_account_refusal.equal refusal) undecided then "crashed"
         else "refused"
       in
       check string (Keeper_account_refusal.to_string refusal) expected
         (ends (Keeper_account_refusal.core_error refusal)))
    Keeper_account_refusal.all;
  check string "any other error" "crashed" (ends (Agent_core.Error.Internal "boom"));
  with_temp_dir "patch-walk-refused-" (fun base_path ->
    Eio_main.run (fun _env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let outcome drive = outcome_label (run_case ~drive ~pool ~base_path ()).Run.outcome in
      let refusing ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
        Error (lane_failure [ native_none_refused ])
      in
      check string "every candidate refused" "failed runtime_refused" (outcome refusing);
      let failing ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
        Error (lane_failure [ Agent_core.Error.Internal "boom" ])
      in
      check string "a failed request" "failed walk_error" (outcome failing);
      let unfinished ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ = Ok None in
      check string "no complete answer" "failed walk_error" (outcome unfinished);
      check string "an answer" "answered ANSWER" (outcome (answering "ANSWER"));
      check (list string) "no run base is left" [] (entries (runs_dir ~base_path))))
;;

let () =
  run "keeper_patch_walk_run"
    [ ( "run"
      , [ test_case "only declared tools" `Quick test_only_declared_tools
        ; test_case "system prompt order" `Quick test_system_prompt_order
        ; test_case "owner and input pair" `Quick test_owner_and_input_pair
        ; test_case "a full pool waits" `Quick test_a_full_pool_waits
        ; test_case "the run base is removed" `Quick test_the_run_base_is_removed
        ; test_case "only a whole lane of refusals is a refusal" `Quick
            test_only_a_whole_lane_of_refusals_is_a_refusal
        ; test_case "refusals end as runtime_refused" `Quick test_refusals_end_as_runtime_refused
        ] )
    ]
;;

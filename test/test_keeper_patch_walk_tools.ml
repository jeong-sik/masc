(** The lookups of a patch walk (RFC a-patch-cable-runs-a-named-keeper-walk
    §3.3): every answer the host Keeper's Gate can give is decided in one
    place, an ask runs on the walk's declaration without an approval row or a
    Keeper tool-call log row, and a Gate that cannot answer refuses only that
    call. The Gate is the real one, on a workspace in a temporary directory;
    the search engine is a stand-in. No network. *)

open Alcotest
open Masc

module Laws = Patch_walk_laws
module Tools = Keeper_patch_walk_tools
module Gate = Keeper_gate

let host_name = "walk-host"

let with_temp_dir prefix f =
  let dir = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

(* A stand-in search that counts its calls. *)
let counting_search () =
  let calls = ref 0 in
  let search ~tool_name ~start_time (_ : Yojson.Safe.t) =
    incr calls;
    Tool_result.make_ok ~tool_name ~start_time ~data:(`String "RESULTS") ()
  in
  calls, search
;;

let context ~base_path ~record =
  { Tools.workspace_base = base_path; host = host_name; keeper_always_allow = false
  ; record_tool_call = record }
;;

let query = `Assoc [ "query", `String "weather" ]

(* Every answer the Gate can give is decided in one place. *)
let test_every_gate_answer_is_decided () =
  let decided standing =
    match Tools.decide standing with
    | Tools.Run (Tools.Gate_allowed _) -> "gate_allowed"
    | Tools.Run (Tools.Walk_declaration _) -> "walk_declaration"
    | Tools.Refuse (_ : Gate.unavailable_reason) -> "refuse"
  in
  let runs_as expected standing = check string expected expected (decided standing) in
  runs_as "gate_allowed" (Gate.Would_allow Gate.Workspace_always_allow);
  runs_as "gate_allowed" (Gate.Would_allow Gate.Keeper_always_allow);
  List.iter (fun reason -> runs_as "walk_declaration" (Gate.Would_ask reason))
    [ Gate.Human_requested; Gate.Judge_requested; Gate.Auto_judge_unavailable "judge down";
      Gate.Mode_state_invalid "unreadable"; Gate.Already_asked;
      Gate.Cable_handover Keeper_approval_queue_rules_types.Patches_unread ];
  runs_as "refuse"
    (Gate.Would_be_unavailable
       (Gate.Queue_storage_unavailable
          { Keeper_approval_queue_result.path = "/nowhere"; reason = "unwritable" }));
  runs_as "refuse" (Gate.Would_be_unavailable (Gate.Approval_grant_consumption_in_progress "a-1"))
;;

(* A Manual workspace would ask a person. The walk's declaration stands for
   that approval: the search runs, no approval row waits under the host, and
   the Keeper tool-call log gets nothing. The call goes to the caller. *)
let test_an_ask_runs_without_an_approval_or_a_keeper_log () =
  with_temp_dir "patch-walk-gate-ask-" (fun base_path ->
    Eio_main.run (fun _env ->
      Keeper_tool_call_log.init ~base_path ();
      let config = Workspace.default_config base_path in
      (match Keeper_gate_mode.set config ~actor:"test" Keeper_gate_mode.Manual with
       | Ok (_ : Keeper_gate_mode.change) -> ()
       | Error detail -> fail detail);
      let recorded = ref [] in
      let calls, search = counting_search () in
      let result =
        Tools.For_testing.handler ~web_search:search
          (context ~base_path ~record:(fun call -> recorded := call :: !recorded))
          Laws.Web_search query
      in
      check bool "the search ran" true (Tool_result.is_success result);
      check int "the engine was asked once" 1 !calls;
      (match !recorded with
       | [ { Tools.tool = Laws.Web_search; input; decision = Tools.Run (Tools.Walk_declaration Gate.Human_requested); result = _ } ] ->
         check bool "the call records what the model sent" true (Yojson.Safe.equal input query)
       | _ -> fail "expected one call that ran on the walk's declaration");
      (match Keeper_approval_queue.pending_count_for_keeper_in_workspace ~base_path ~keeper_name:host_name with
       | Ok count -> check int "no approval waits under the host" 0 count
       | Error error -> fail (Keeper_approval_queue_result.storage_error_to_string error));
      (match Keeper_tool_call_log.current_log_path () with
       | Some path -> check bool "the Keeper tool-call log gets no row" false (Sys.file_exists path)
       | None -> fail "the tool-call log store was not initialized")))
;;

(* A Gate that allows by itself runs the search under that authority. *)
let test_an_allow_runs_under_the_gates_authority () =
  with_temp_dir "patch-walk-gate-allow-" (fun base_path ->
    Eio_main.run (fun _env ->
      let config = Workspace.default_config base_path in
      (match Keeper_gate_mode.set config ~actor:"test" Keeper_gate_mode.Always_allow with
       | Ok (_ : Keeper_gate_mode.change) -> ()
       | Error detail -> fail detail);
      let recorded = ref [] in
      let calls, search = counting_search () in
      ignore
        (Tools.For_testing.handler ~web_search:search
           (context ~base_path ~record:(fun call -> recorded := call :: !recorded))
           Laws.Web_search query);
      check int "the engine was asked once" 1 !calls;
      match !recorded with
      | [ { Tools.decision = Tools.Run (Tools.Gate_allowed Gate.Workspace_always_allow); _ } ] -> ()
      | _ -> fail "expected one call the workspace mode allowed"))
;;

(* A Gate that cannot answer refuses that call before any effect. The tool
   answers with a failure instead of raising, so the walk goes on, and the
   next call is asked again. *)
let test_an_unavailable_gate_refuses_only_that_call () =
  with_temp_dir "patch-walk-gate-refuse-" (fun base_path ->
    Eio_main.run (fun _env ->
      let recorded = ref [] in
      let record call = recorded := call :: !recorded in
      let calls, search = counting_search () in
      (* An empty base path has no canonical form, so the Gate cannot
         answer. *)
      let refused =
        Tools.For_testing.handler ~web_search:search (context ~base_path:"" ~record)
          Laws.Web_search query
      in
      check bool "the refused call failed" false (Tool_result.is_success refused);
      check bool "as a dependency that was not there" true
        (Tool_result.failure_class refused = Some Tool_result.Dependency_unavailable);
      check int "the engine was not asked" 0 !calls;
      (match !recorded with
       | [ { Tools.decision = Tools.Refuse (_ : Gate.unavailable_reason); _ } ] -> ()
       | _ -> fail "expected one refused call");
      let config = Workspace.default_config base_path in
      (match Keeper_gate_mode.set config ~actor:"test" Keeper_gate_mode.Always_allow with
       | Ok (_ : Keeper_gate_mode.change) -> ()
       | Error detail -> fail detail);
      let next = Tools.For_testing.handler ~web_search:search (context ~base_path ~record) Laws.Web_search query in
      check bool "the next call runs" true (Tool_result.is_success next);
      check int "two calls recorded" 2 (List.length !recorded)))
;;

let () =
  run "keeper_patch_walk_tools"
    [ ( "gate"
      , [ test_case "every Gate answer is decided" `Quick test_every_gate_answer_is_decided
        ; test_case "an ask runs without an approval or a Keeper log" `Quick
            test_an_ask_runs_without_an_approval_or_a_keeper_log
        ; test_case "an allow runs under the Gate's authority" `Quick
            test_an_allow_runs_under_the_gates_authority
        ; test_case "an unavailable Gate refuses only that call" `Quick
            test_an_unavailable_gate_refuses_only_that_call
        ] )
    ]
;;

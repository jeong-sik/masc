(* A run in the apps of this Mac waits for an answer on every way into the tool, whatever the rules of the Keeper and
   the approval mode of the chat say. The worker is played: it says what a call stands for. *)

open Alcotest
open Masc
module Accounts = Masc_test_rbac_fixture
module Call = Lane_addon_call_context
module Gate = Keeper_tool_approval_gate
module Hooks = Agent_core.Hooks
module Late = Keeper_late_approval
module Laws = Outside_text_laws
module Mode = Keeper_tool_approval_mode
module Outside = Keeper_outside_text
module Queue = Keeper_approval_queue
module Queue_result = Keeper_approval_queue_result
module Queue_rules = Keeper_approval_queue_rules_types
module Registry = Keeper_tool_approval_registry

let keeper_name = "luna"
let ok = function Ok value -> value | Error detail -> fail detail
let look = "mac_look"
let run = "mac_run"

(* -- An installation. -- *)

type worker = { mutable says : (Call.explained, string) result; mutable ended : bool }

let package = Printf.sprintf {|id = "apps"
revision = "fixture-1"
title = "Apps"
image = "fixture/image"
command = ["worker"]
contributions = ["observe"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
[world.tools]
invocation = "host_context"
callers = "keeper_with_mac_apps"
export = [%S, %S]
read_tools = [%S]
|} look run look

let backend worker : Lane_addon_runtime.For_testing.backend =
  let engine = Lane_addon_lifecycle.Docker_engine "fixture-engine" in
  let released id = Ok (Lane_addon_lifecycle.Released { engine; container_id = Some id }) in
  let tools = List.map (fun name -> Mcp_protocol.Mcp_types.make_tool ~name ()) [ look; run ] in
  let connection id : Lane_addon_runtime.For_testing.connection =
    { observe = (fun ~binding:_ ~sources:_ -> Ok { Lane_addon_types.rows = []; coverage = [] })
    ; exported_tools = (fun () -> tools)
    ; call_exported_tool =
        (fun ~on_result:_ ~on_dispatch:_ ~authorize:_ ~principal:_ ~model:_ ~name:_ ~arguments:_ ->
           Error (Call.Transport_error "these tests end before a call is made"))
    ; explain =
        (fun ~principal:_ ~name:_ ~arguments:_ ->
           match worker.says with
           | Ok explained -> Ok (Some explained)
           | Error why -> Error (Call.Host_refusal (Rejected why)))
    ; action_schema = (fun () -> None)
    ; operator_schema = (fun () -> None)
    ; observation_effect = (fun _ -> Call.Reads_only)
    ; call_operator = (fun ~admit:_ ~arguments:_ -> Error Lane_addon_worker_protocol.Operator_unavailable)
    ; act = (fun ~arguments:_ -> Error "this worker has no action")
    ; stop = (fun () -> worker.ended <- true; released id)
    ; await_exit = (fun () -> Eio.Fiber.await_cancel ())
    ; resource = Lane_addon_lifecycle.Container_resource id
    ; resolved_image =
        Result.to_option
          (Lane_addon_engine.image_of_inspect Lane_addon_types.Docker ("sha256:" ^ String.make 64 'a'))
    ; host = None
    ; browser = None
    }
  in
  { start =
      (fun ~sw:_ ~state_owner:_ ~instance_id ~installation_id:_ ~package:_ ~binding:_ ~on_authority
        ~is_live_instance:_ ~on_created ->
         let connection = connection instance_id in
         ignore (on_authority (Lane_addon_lifecycle.Container_authority { runtime = Lane_addon_types.Docker; engine }));
         on_created connection;
         Ok connection)
  ; acquire =
      (fun ~access:_ ~store:_ ~package:_ ~resolve_machine_output:_ ~resolve_lane_output:_
        ~read_browser_document:_ ~binding:_ -> Ok (`List []))
  ; recover_stop = (fun ~state_owner:_ ~instance_id ~authority:_ ~resource:_ -> released instance_id)
  ; package_ready = (fun ~package:_ -> Ok ())
  ; condition_met = (fun ~runtime:_ _ -> true)
  ; sweep = (fun ~runtime:_ ~is_live_instance:_ -> Ok [])
  }
;;

type apps =
  { clock : float Eio.Time.clock_ty Eio.Resource.t
  ; base_path : string
  ; worker : worker
  ; turn : Outside.t
  ; tools : Keeper_identity_tool_index.t
  ; manager : Outside_text_writer.identity
  }

let with_apps ?(mode = Keeper_gate_mode.Auto_judge) test =
  Eio_main.run @@ fun env ->
  let before = Fs_compat.get_fs_opt () in
  Fun.protect ~finally:(fun () ->
    match before with None -> Fs_compat.clear_fs () | Some fs -> Fs_compat.set_fs fs)
  @@ fun () ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Time.with_timeout_exn clock 15. @@ fun () ->
  Accounts.with_fixture ~operator_keepers:[ keeper_name ] @@ fun (installation : Accounts.t) ->
  let base_path = installation.base_path in
  let config = Workspace.default_config base_path in
  ignore (ok (Keeper_gate_mode.set config ~actor:"test" mode));
  let meta =
    ok (Masc_test_deps.meta_of_json_fixture
          (`Assoc [ "name", `String keeper_name; "trace_id", `String "apps-trace" ]))
  in
  ok (Keeper_meta_store.replace_snapshot config meta);
  Masc_test_deps.start_session_record (Keeper_tool_entry.place ~config ~meta);
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state @@ fun () ->
  Queue.For_testing.reset_runtime_state ();
  ignore (Queue.install_persistence ~base_path |> Result.map_error Queue_result.install_error_to_string |> ok);
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock ~mono_clock:(Eio.Stdenv.mono_clock env)
  @@ fun () ->
  Lane_addon_runtime.For_testing.reset ();
  Lane_addon_instance.install_mac_apps_switch (fun ~base_path:_ ~keeper_name:_ -> true);
  let worker = { says = Error "no test has said what this call stands for"; ended = false } in
  Lane_addon_runtime.For_testing.with_backend (backend worker) @@ fun () ->
  let write path text = Fs_compat.mkdir_p (Filename.dirname path); Fs_compat.save_file path text in
  let manifest = Filename.concat base_path "packages/apps/lane.toml" in
  write manifest package;
  let directory = Lane_addon_declaration_files.configuration_directory config in
  let declare ~enabled =
    write (Filename.concat directory "apps.toml") (Printf.sprintf {|id = "apps"
operator_authority = true
enabled = %b
run_id = "this-mac"
manifest_path = %S
[binding]
sources = []
|} enabled (Unix.realpath manifest));
    ok (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory)
  in
  let rec await it_is = if not (it_is ()) then (Eio.Time.sleep clock 0.001; await it_is) in
  let exports () = (Keeper_lane_addon_runtime.snapshot ~config ~keeper_name).exports in
  declare ~enabled:true;
  await (fun () -> List.length (exports ()) = 2);
  let tools =
    Keeper_identity_tool_index.of_tools []
      ~descriptors:(List.map Keeper_lane_addon_descriptor.create (exports ()))
  in
  let turn =
    Outside.create ~config ~meta ~stimuli:[] ~continuation:None ~principal:Laws.Nobody
      ~config_root:(Config_dir_resolver.resolve_for_base_path ~base_path).config_root.path
      ~chat_writer:(lazy (Keeper_chat_writer.of_route ~keeper_name None)) ~asked_for:(Fun.const Laws.Nobody)
  in
  test { clock; base_path; worker; turn; tools; manager = Laws.Masc_person installation.admin_user_id };
  declare ~enabled:false;
  await (fun () -> worker.ended)
;;

(* -- The ways into a tool. -- *)

(* What a Keeper's runtime asks before it makes a call. *)
type way = apps -> on_review:(Outside.review -> Hooks.hook_decision) -> (Hooks.hook -> unit) -> unit

let without_a_chat : way = fun apps ~on_review test ->
  test (Outside.before_call apps.turn ~identity_tool_index:apps.tools ~on_review)
;;

let in_a_chat stance : way = fun { base_path; clock; turn; tools; _ } ~on_review test ->
  let stances = Mode.shared () in
  let set stance = ignore (ok (Mode.set stances ~base_path ~keeper_name ~actor:"test" stance)) in
  let before = Mode.resolve stances ~keeper_name in
  Fun.protect ~finally:(fun () -> set before) @@ fun () ->
  set stance;
  let nobody_is_asked _ = fail "the chat asked somebody" in
  let gate =
    Gate.create ~occurrence_for:(Fun.const None) ~origin:Gate.Non_slack
      ~registry:(Registry.create ()) ~late_approvals:(Late.create ())
      ~publish:nobody_is_asked ~redact_text:Fun.id ~clock ~base_path ~keeper_name
      ~timeout_sec:(fun () -> Some 1.)
  in
  let gate =
    Gate.attach gate turn ~identity_tool_index:tools ~on_review:(fun ~live review ->
      Option.iter nobody_is_asked live;
      on_review review)
  in
  test (gate.pre_tool_use ~identity_tool_index:tools)
;;

let invocation () =
  Agent_core.Tool_contract.Invocation.create ~tool_use_id:"call" ~turn:1
    ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1
              ; execution_mode = Agent_core.Tool_contract.Serial }
    ~completion:Agent_core.Tool_contract.Continue_after_success
;;

type outcome = Runs | Waits of string | Refused of string

let call apps (way : way) ?grant tool_name input =
  let waits = ref None and outcome = ref None in
  let on_review review =
    Outside.gate review ~cycle_grants:(Option.to_list grant)
      ~causal_context:
        (Some { Keeper_gate.turn_id = Some 1; origin = Keeper_approval_origin.unavailable; snapshot = (fun () -> `Assoc []) })
      ~on_deferred:(fun ~approval_id -> waits := approval_id) ()
  in
  way apps ~on_review (fun hook ->
    let decision = hook (Hooks.PreToolUse { invocation = invocation (); tool_name; input; usage = None }) in
    outcome := Some (match decision, !waits with
      | Continue, None -> Runs
      | Block _, Some id -> Waits id
      | Block why, None -> Refused why
      | Continue, Some _ -> fail "a call that waits runs"
      | (AdjustParams _ | ElicitInput _ | ElicitToolApproval _ | HookFailed _ | Nudge _), _ ->
        fail "the call neither runs nor waits"));
  Option.get !outcome
;;

(* How a run ends in a chat that asks a person and waits for a moment, and the question that the chat put. *)
let ask_in_the_chat { base_path; clock; turn; tools; _ } ~late_approvals input =
  let question = ref None in
  let publish = function
    | Keeper_chat_events.Tool_approval_requested { approval_id; tool_call_id; _ } ->
      question := Some (approval_id, tool_call_id)
    | _ -> ()
  in
  let gate =
    Gate.create ~occurrence_for:(Fun.const None) ~origin:Gate.Non_slack ~registry:(Registry.create ()) ~late_approvals
      ~publish ~redact_text:Fun.id ~clock ~base_path ~keeper_name ~timeout_sec:(fun () -> Some 0.02)
  in
  let gate =
    Gate.attach gate turn ~identity_tool_index:tools ~on_review:(fun ~live review ->
      Outside.gate review ?live ~causal_context:None
        ~on_deferred:(fun ~approval_id:_ -> fail "the question left the chat") ())
  in
  let invocation = invocation () in
  match
    gate.pre_tool_use ~identity_tool_index:tools
      (Hooks.PreToolUse { invocation; tool_name = run; input; usage = None })
  with
  | ElicitToolApproval prompt ->
    let ending = gate.tool_approval { prompt; invocation; tool_name = run; input } in
    ending, Option.get !question
  | _ -> fail "the chat asks nobody"
;;

(* -- One call, and what it stands for. -- *)

let click words : Yojson.Safe.t =
  `Assoc [ "window", `Int 1; "steps", `List [ `Assoc [ "kind", `String "click"; "element", words ] ] ]
;;

let stands_for ?(title = "Bread") element =
  Ok { Call.in_words = click (`String element); window = Some { app = "Notes"; title } }
;;

let runs label outcome = check bool label true (outcome = Runs)
let waits label = function
  | Waits id -> id
  | Runs -> fail (label ^ ": it runs")
  | Refused why -> fail (label ^ ": " ^ why)
;;

let entry apps id =
  match Queue.get_pending_entry_for_workspace ~base_path:apps.base_path ~id
        |> Result.map_error Queue_result.storage_error_to_string |> ok with
  | Some entry -> entry
  | None -> fail "nothing waits under this approval"
;;

let approve apps id =
  ignore (Queue.resolve_with_policy ~base_path:apps.base_path ~id ~decision:Queue_rules.Decision.Approve
            ~source:Queue_rules.Auto_judge ~created_by:"auto_judge:run" ()
          |> Result.map_error Queue.resolve_error_to_string |> ok);
  Option.get (Keeper_gate.cycle_grant_of_resolution
                { approval_id = id; channel = ok (Keeper_continuation_channel.keeper ~keeper_name)
                ; decision = Hitl_approved })
;;

let test_the_judge_answers_first way () =
  with_apps @@ fun apps ->
  let call ?grant tool = call apps way ?grant tool in
  runs "nobody is asked about a look" (call look (`Assoc [ "window", `Int 1 ]));
  let press ?grant () = call ?grant run (click (`Int 12)) in
  apps.worker.says <- stands_for {|[12] button "Delete"|};
  let first = waits "a run" (press ()) in
  let asked = entry apps first in
  let member = Yojson.Safe.Util.member in
  let json = testable Yojson.Safe.pp Yojson.Safe.equal in
  check bool "the judge is asked" true
    (Keeper_gate.scoped_review_operation Keeper_gate.Judge_first = asked.tool_name);
  check json "it reads what the numbers stand for" (click (`String {|[12] button "Delete"|}))
    (Yojson.Safe.from_string (Yojson.Safe.Util.to_string (member "arguments" asked.input)));
  check (option json) "and which window it is"
    (Some (`Assoc [ "place", `String "mac_app"; "app", `String "Notes"; "window", `String "Bread" ]))
    (Option.map (member "destination") asked.request_context);
  (* A window gets another title as its app goes on. *)
  apps.worker.says <- stands_for ~title:"Rye" {|[12] button "Delete"|};
  runs "the approved call" (press ~grant:(approve apps first) ());
  let second = waits "the same call once more" (press ()) in
  let grant = approve apps second in
  apps.worker.says <- stands_for {|[12] button "Send"|};
  let third = waits "a number that stands for something else by now" (press ~grant ()) in
  check bool "it is a question of its own" true (third <> second)
;;

let test_a_call_that_cannot_be_made_asks_nobody way () =
  with_apps @@ fun apps ->
  let why = "no list has given you an element 12 of this app" in
  apps.worker.says <- Error why;
  (match call apps way run (click (`Int 12)) with
   | Refused said -> check bool "the Keeper reads why" true (String_util.contains_substring said why)
   | Runs | Waits _ -> fail "the worker had refused it");
  check int "nothing waits" 0
    (List.length (Queue.list_pending_entries_for_workspace ~base_path:apps.base_path
                  |> Result.map_error Queue_result.storage_error_to_string |> ok))
;;

let test_a_person_answers_where_no_judge_does () =
  with_apps ~mode:Keeper_gate_mode.Manual @@ fun apps ->
  apps.worker.says <- stands_for {|[12] button "Delete"|};
  let asked = entry apps (waits "a run" (call apps without_a_chat run (click (`Int 12)))) in
  check bool "a person is asked" true
    (Keeper_gate.scoped_review_operation Keeper_gate.Person_only = asked.tool_name)
;;

let test_a_late_answer_is_for_what_was_read () =
  with_apps ~mode:Keeper_gate_mode.Manual @@ fun apps ->
  let late_approvals = Late.create () in
  let press () = ask_in_the_chat apps ~late_approvals (click (`Int 12)) in
  let ends label expected = check bool label true (fst (press ()) = expected) in
  apps.worker.says <- stands_for {|[12] button "Delete"|};
  let ending, (approval_id, tool_call_id) = press () in
  check bool "nobody answers in time" true (ending = Hooks.Timed_out);
  check bool "a person says yes after that" true
    (Late.remember_late late_approvals ~base_path:apps.base_path ~keeper_name ~approval_id ~tool_call_id
       ~actor:"manager" ~reviewer:apps.manager Registry.Approve ()
     = Late.Remembered { tool_name = run });
  apps.worker.says <- stands_for {|[12] button "Send"|};
  ends "a number that stands for something else by now is a new question" Hooks.Timed_out;
  apps.worker.says <- stands_for ~title:"Rye" {|[12] button "Delete"|};
  ends "what the person read runs" Hooks.Approved;
  ends "and only once" Hooks.Timed_out
;;

let () =
  let on_every_way name test =
    List.map (fun (way, through) -> test_case (Printf.sprintf "%s, %s" name way) `Quick (test through))
      [ "without a chat", without_a_chat; "in a chat", in_a_chat Mode.Auto
      ; "in a chat that approves by itself", in_a_chat Mode.Yolo ]
  in
  Alcotest.run "mac_apps_approval"
    [ "a run", on_every_way "the judge answers first" test_the_judge_answers_first
               @ on_every_way "a call that cannot be made asks nobody" test_a_call_that_cannot_be_made_asks_nobody
               @ [ test_case "a person answers where no judge does" `Quick test_a_person_answers_where_no_judge_does
                 ; test_case "a late answer is for what the person read" `Quick
                     test_a_late_answer_is_for_what_was_read ] ]
;;

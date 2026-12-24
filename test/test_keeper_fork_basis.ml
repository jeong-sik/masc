(** Live Owner and workspace authorities. Progress of the parent turn is
    deliberately independent of revisions of the task and its Goals. *)
open Masc

let keeper = "speaker"
let trace = "fork-evidence"
let require = function Ok v -> v | Error detail -> Alcotest.fail detail
let check name = Alcotest.(check bool) name true
let goal revision : Goal_store.goal =
  let ts = Masc_domain.now_iso () in
  { id="goal-programme"; title="programme"; criterion_revision=revision
  ; measure=Goal_measure_fixture.measure; procedure="read the programme"; due_date=None
  ; priority=1; phase=Goal_phase.Executing; last_review_note=None; last_review_at=None
  ; created_at=ts; updated_at=ts }
;;

let exercise env sw base_path =
  let module Owners = Keeper_owner_registry in
  let owner result = Result.map_error Owners.command_error_to_string result |> require in
  Masc_test_deps.ensure_rng_initialized ();
  Masc_test_deps.init_eio_clock env;
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some keeper));
  let uid = Keeper_id.Uid.generate () |> Keeper_id.Uid.to_string in
  let meta = require (Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name", `String keeper; "keeper_id", `String uid; "trace_id", `String trace])) in
  ignore (Keeper_registry.For_testing.register ~base_path keeper meta);
  Eio.Switch.on_release sw Keeper_registry.For_testing.clear;
  ignore (Owners.install_from_store ~sw ~operation_runner:None config
          |> Result.map_error Owners.install_error_to_string |> require);
  ignore (owner (Owners.create_meta ~base_path meta) |> Option.get);
  let assign task =
    let task_id = Option.map (fun name -> Keeper_id.Task_id.of_string name |> require) task in
    ignore (owner (Owners.apply_meta ~base_path ~keeper_name:keeper
      (Set_current_task {task_id;updated_at=Masc_domain.now_iso ()}))) in
  let add title =
    match Workspace.add_task_with_result config ~title ~priority:1 ~description:"review" with
    | Error e -> Alcotest.fail (Workspace.add_task_error_to_string e)
    | Ok item -> item.task_id in
  let snapshot task =
    let input : Keeper_fork.input =
      {keeper;trace;task;parent="turn";basis=None;persona="host";route="fixture";
       subject="opening";context="evidence";
       source=Thought {turn="turn";call="first";resource=None;channel=None}} in
    Keeper_fork_basis.capture ~config input in
  let id = add "opening" in
  let same () = snapshot (Some id) in
  check "unassigned and unknown are distinct" (Option.is_some (snapshot None) && same () = None);
  let assign_work () = assign (Some id) in
  assign_work ();
  check "a missing source task is not the owner's assigned task" (snapshot None = None);
  check "a projected id without active ownership is insufficient" (same () = None);
  ignore (Workspace.claim_task_r config ~agent_name:keeper ~task_id:id ()
    |> Result.map_error Masc_domain.masc_error_to_string |> require);
  let initial = same () in
  check "task is readable" (Option.is_some initial);
  let observation_token = Keeper_turn_observation_token.fresh () in
  Keeper_registry.mark_turn_started ~base_path ~turn_id:1 ~observation_token
    ~wake:Keeper_registry.Proactive_tick keeper;
  Keeper_registry.record_turn_tool_inflight ~base_path ~observation_token keeper ~count:(fun () -> 2);
  check "tool progress does not edit the task" (same () = initial);
  Keeper_registry.mark_turn_finished ~base_path ~observation_token keeper;
  ignore (add "unrelated");
  check "turn completion and unrelated backlog changes retain the evidence" (same () = initial);
  let publish goals =
    Goal_store.write_state config
      {pending_events=[];measurement_revision_bound=None;version=1;updated_at=Masc_domain.now_iso ();
       goals} in
  let write revision = publish [goal revision] in
  let first = goal "first" in
  publish [first];
  check "unlinked Goal" (same () = initial);
  Workspace_goal_index.write_goal_task_links config ["goal-programme",[id]];
  let linked = same () in
  check "link changes the basis" (Option.is_some linked && linked <> initial);
  let module Membership = Workspace_goal_membership in
  List.iter (fun lock ->
    let held, notify = Eio.Promise.create () in
    let release, unlock = Eio.Promise.create () in
    Eio.Fiber.both
      (fun () ->
        match Workspace_utils.try_with_file_lock config (lock config) (fun () ->
          Eio.Promise.resolve notify ();
          Eio.Promise.await release)
        with
        | Lock_acquired () -> ()
        | Lock_contended | Lock_unavailable _ -> Alcotest.fail "fixture lease failed")
      (fun () ->
        Eio.Promise.await held;
        let contested = same () in
        Eio.Promise.resolve unlock ();
        check "no evidence during an overlapping write" (contested = None));
    check "evidence after release" (same () = linked))
    [Membership.goals_path; Membership.backlog_lock_path; Membership.goal_task_links_lock_path];
  List.iter (fun alias ->
    publish [first; {(goal "other") with id=alias}];
    check "no first-match resolution of duplicate or padded Goals" (same () = None))
    [first.id; " " ^ first.id];
  publish [first];
  let path = Workspace_goal_index.goal_task_links_path config in
  let original = In_channel.with_open_bin path In_channel.input_all in
  let set text = Out_channel.with_open_bin path (fun out -> Out_channel.output_string out text) in
  let row goal task = Printf.sprintf {|{"goal_id":"%s","task_ids":["%s"]}|} goal task in
  List.iter (fun malformed ->
    set malformed;
    ignore (Workspace_goal_index.read_goal_task_links_r config);
    check "ambiguous link source cannot certify the basis" (same () = None);
    set original;
    check "restoring the same authoritative bytes recovers evidence" (same () = linked))
    [ Printf.sprintf {|{"links":[%s],"links":[]}|} (row first.id id)
    ; Printf.sprintf {|{"links":[%s]}|} (row (" " ^ first.id) id)
    ; Printf.sprintf {|{"links":[%s]}|} (row first.id (id ^ " "))
    ; Printf.sprintf {|{"links":[{"goal_id":"%s","goal_id":"x","task_ids":["%s"]}]}|} first.id id
    ; Printf.sprintf {|{"links":[{"goal_id":"%s","task_ids":["%s"],"task_ids":[]}]}|} first.id id ];
  write "second";
  let edited = same () in
  check "Goal revision changes the basis" (Option.is_some edited && edited <> linked);
  let backlog = Workspace_backlog.read_backlog_r config |> require in
  let tasks = List.map (fun (t:Masc_domain.task) ->
    if t.id=id then {t with title="revised brief"} else t) backlog.tasks in
  Workspace.write_backlog config {backlog with tasks};
  check "edited Task under the same id" (Option.is_some (same ()) && same () <> edited);
  Workspace_goal_index.write_goal_task_links config ["goal-unavailable",[id]];
  check "an unavailable linked Goal cannot certify a result" (same () = None);
  assign None;
  check "a task release invalidates the previous assignment" (same () = None)
;;

let test () =
  let root = Filename.temp_dir "fork-basis-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    Eio_main.run (fun env -> Eio.Switch.run (fun sw -> exercise env sw root)))
;;

let () =
  Alcotest.run "fork evidence" ["live", [
    Alcotest.test_case "actual tasks, linked goals and turn progress" `Quick test]]
;;

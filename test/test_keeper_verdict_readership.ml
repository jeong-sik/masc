(** A verdict can reach a model before the next turn through a tool
    result or the working context. Exercise both readers on real stores. *)
open Alcotest
open Masc

module D = Masc_domain
module Q = Keeper_event_queue
module S = Keeper_event_queue_state
module Context = Keeper_librarian_context
module Readership = Keeper_librarian_context_readership

let keeper_name = "verdict-reader"
let authority = D.Human_operator {operator_id = "reviewer"}
let ok = function Ok value -> value | Error detail -> fail detail
let checked = function Ok value -> value | Error error -> fail (D.masc_error_to_string error)

let with_workspace f =
  Masc_test_deps.ensure_rng_initialized ();
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let base_path = Filename.temp_dir "keeper-verdict-readership-" "" in
  Fs_compat.set_fs env#fs;
  Eio.Switch.on_release sw (fun () ->
    Keeper_registry.For_testing.clear ();
    Fs_compat.clear_fs ();
    Masc_test_deps.cleanup_test_workspace base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some keeper_name));
  let meta = ok (Masc_test_deps.meta_of_json_fixture (`Assoc ["name",`String keeper_name])) in
  ignore (Keeper_registry.For_testing.register ~base_path keeper_name meta);
  ok (Keeper_meta_store.replace_snapshot config meta);
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.mkdir_p keepers_dir;
  Out_channel.with_open_text (Filename.concat keepers_dir (keeper_name ^ ".toml"))
    (fun oc -> output_string oc
      "[keeper]\ninstructions = \"Read the current verdict.\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n");
  f ~base_path ~keepers_dir config

let enqueue ~base_path stimulus =
  ok (Keeper_registry_event_queue.enqueue_durable_result ~base_path keeper_name stimulus)

let pending ~base_path =
  ok (Keeper_registry_event_queue.pending_selections_result ~base_path keeper_name)

let preview config =
  ok (Keeper_arrived_stimuli_reader.read ~config ~keeper_name ())

let ids selections = List.map (fun (s : S.pending_selection) -> s.source.post_id) selections

let approval task producer : Q.stimulus =
  let row : Q.task_outcome =
    {to_task_id=task; to_verification_id="verification-" ^ task;
     to_producer=producer; to_authority=authority} in
  {post_id=Q.task_outcome_post_id row; payload=Task_outcome row;
   urgency=Low; arrived_at=2.}

let pocket id sources : Context.pocket =
  {id; merge_contexts=[]; sources=List.map (fun (s : Context.source) -> s.reference) sources;
   context=id; next_steps=[]; completeness=Current}

let test_damaged_clock_siblings () =
  with_workspace @@ fun ~base_path ~keepers_dir config ->
  let healthy = approval "task-normal" keeper_name in
  let bad_arrival : Q.stimulus =
    {post_id="broken-arrival"; payload=Bootstrap; urgency=Normal; arrived_at=Float.nan} in
  let bad_schedule : Q.stimulus =
    {post_id="broken-due"; urgency=Normal; arrived_at=1.;
     payload=Schedule_due {occurrence_id="broken-due"; schedule_instance_id="instance";
       schedule_id="schedule"; due_at=Float.infinity; title=None; message="wake";
       payload_digest="digest"; result_delivery=None; patchbay=None}} in
  ok (Keeper_event_queue_persistence.update_result ~base_path ~keeper_name
        (fun queue -> List.fold_left Q.enqueue queue [bad_arrival; healthy; bad_schedule]));
  let before = ids (pending ~base_path) in
  check int "all three sources are persisted" 3 (List.length before);
  check (list string) "only healthy events enter the preview" [healthy.post_id] (ids (preview config));
  let capture = Keeper_librarian_context_io.capture ~base_path ~keepers_dir ~keeper_name in
  check int "healthy event still reaches context" 1 (List.length capture.sources);
  ignore (Yojson.Safe.to_string (Context.prompt_json capture));
  check (list string) "the queue is unchanged" before (ids (pending ~base_path))

let test_old_approval () =
  with_workspace @@ fun ~base_path ~keepers_dir config ->
  let legacy = approval "task-old" (" " ^ keeper_name) in
  let transferred = approval "task-valid" "other-producer" in
  enqueue ~base_path legacy;
  enqueue ~base_path transferred;
  let before = pending ~base_path in
  let source row = Context.source_of_event
      (List.find (fun (s : S.pending_selection) -> s.source = row) before) in
  let old = source legacy and valid = source transferred in
  let saved = ok (Context.commit ~keepers_dir ~keeper_id:keeper_name ~expected_version:None
      ~sources:[old;valid] [pocket "old" [old]; pocket "valid" [valid]]) in
  check (list string) "tool preview can show the transferred approval"
    [transferred.post_id] (ids (preview config));
  let input = Keeper_librarian_context_io.capture ~base_path ~keepers_dir ~keeper_name in
  check bool "only the transferred event is captured" true (input.sources = [valid]);
  let visible (s : Context.snapshot) =
    check (list (list string)) "only the independent sources"
      [[valid.reference]] (List.map (fun (p : Context.pocket) -> p.sources) s.pockets) in
  visible (Option.get input.previous);
  let reader = Readership.reader ~base_path ~keeper_name in
  let mixed = {saved with pockets=pocket "both" [old;valid] :: saved.pockets} in
  visible (fst (Readership.shown reader mixed));
  check bool "no queue change" true (pending ~base_path = before);
  check bool "no context rewrite" true
    (ok (Context.read ~keepers_dir ~keeper_id:keeper_name) = Some saved)

let test_superseded_rejection () =
  with_workspace @@ fun ~base_path ~keepers_dir config ->
  let task_id = "task-001" and verification_id = "old-review" in
  let reason = "need a new revision" in
  ignore (Workspace.add_task config ~title:"first" ~priority:1 ~description:"submitted");
  let backlog = ok (Workspace_backlog.read_backlog_r config) in
  let tasks = List.map (fun (task : D.task) ->
    {task with task_status=D.AwaitingVerification
      {assignee=keeper_name; started_at="2026-09-09T00:00:00Z";
       submitted_at=D.now_iso (); verification_id}}) backlog.tasks in
  Workspace.write_backlog config {backlog with tasks};
  ignore (checked (Workspace.commit_verdict_r config ~authority ~task_id ~verification_id
    ~verdict:(D.Verdict_rejected {reason}) ()));
  let rejection : Q.completion_authority_rejection =
    {car_task_id=task_id; car_verification_id=verification_id; car_authority=authority;
     car_reason=reason} in
  let source : Q.stimulus =
    {payload=Completion_authority_rejected rejection; arrived_at=1.; urgency=Immediate;
     post_id=Q.completion_authority_rejection_post_id rejection} in
  enqueue ~base_path source;
  let before = preview config in
  let round = Keeper_arrived_stimuli.next_round ~run_started_at:0. ~shown:[] before in
  check bool "a current human rejection can steer the run" true
    (match round.listed with [r] -> r.mode = Steer | _ -> false);
  let event = Context.source_of_event (List.hd before) in
  let saved = ok (Context.commit ~keepers_dir ~keeper_id:keeper_name ~expected_version:None
      ~sources:[event] [pocket "revision" [event]]) in
  let shown () = Readership.shown (Readership.reader ~base_path ~keeper_name) saved in
  check int "current pocket" 1 (List.length (fst (shown ())).pockets);
  let path = Workspace_backlog.backlog_path config in
  let bytes = In_channel.with_open_bin path In_channel.input_all in
  let capture () = Keeper_librarian_context_io.capture ~base_path ~keepers_dir ~keeper_name in
  let initial = capture () in
  ok (Fs_compat.save_file_atomic path "{broken");
  check (list string) "no authority from a recovery mirror" [] (ids (preview config));
  let damaged = capture () in
  check bool "failed reads cannot retire working context" true
    (List.length damaged.unavailable > List.length initial.unavailable &&
     damaged.sources = [] && (Option.get damaged.previous).pockets = []);
  ok (Fs_compat.save_file_atomic path bytes);
  check (list string) "repair restores the exact source" [source.post_id] (ids (preview config));
  ignore (checked (Workspace.transition_task_r config ~agent_name:keeper_name ~task_id
    ~action:D.Submit_for_verification
    ~prepare_verification_request:(fun ~task ~assignee ~verification_id ~claim:_ ->
      Verification.create_request ~base_path ~request_id:verification_id
        ~task_id:task.D.id ~output:(`Assoc []) ~criteria:[] ~worker:assignee ()
      |> Result.map (fun _ -> ()))
    ~notes:"note:review the revised evidence" ()));
  check (list string) "superseded rejection cannot steer" [] (ids (preview config));
  check bool "retired source leaves recall" true ((fst (shown ())).pockets = []);
  let retired = capture () in
  check bool "a known withdrawal permits context progress" true
    (retired.sources=[] && retired.unavailable=initial.unavailable && retired.withheld<>[]);
  check bool "the heartbeat still owns settlement" true (pending ~base_path = before)

let () =
  run "verdict readership"
    ["model inputs",
     [test_case "original spelling and transfer" `Quick test_old_approval
     ;test_case "damaged event clocks leave healthy model inputs available" `Quick test_damaged_clock_siblings
     ;test_case "current, unavailable and superseded rejection" `Quick test_superseded_rejection]]

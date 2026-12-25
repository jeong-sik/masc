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

let test_clock value () =
  with_workspace @@ fun ~base_path ~keepers_dir config ->
  let valid = approval "task-finite" keeper_name in
  let bootstrap : Q.stimulus = {post_id="next"; urgency=Low; arrived_at=4.; payload=Bootstrap} in
  let damaged = {bootstrap with post_id="bad-arrival"; arrived_at=value} in
  let occurrence_id = "bad-schedule" in
  let schedule : Q.stimulus =
    {post_id=occurrence_id; urgency=Low; arrived_at=3.;
     payload=Schedule_due {occurrence_id; schedule_instance_id="instance"; schedule_id="schedule";
       due_at=value; title=None; message="wake"; payload_digest="digest";
       result_delivery=None}} in
  let signal : Q.board_stimulus =
    {kind=Post_created; author="alice"; title="clock"; content="text"; hearth=None;
     updated_at=Some value; audience=Audience_discoverable} in
  let board = {bootstrap with post_id="bad-board"; payload=Board_signal signal} in
  let attention = {bootstrap with post_id="bad-attention";
      payload=Board_attention {candidate_id="candidate"; signal; admission=Judged_relevant}} in
  List.iter (enqueue ~base_path) [valid; schedule; damaged; board; attention; bootstrap];
  Keeper_event_queue_persistence.For_testing.reset_snapshot_cache_for_testing ();
  let before = pending ~base_path in
  let input = Keeper_librarian_context_io.capture ~base_path ~keepers_dir ~keeper_name in
  let prompt = Context.prompt_json input |> Yojson.Safe.to_string |> Yojson.Safe.from_string in
  let visible = [valid.post_id; bootstrap.post_id] in
  let posted = Yojson.Safe.Util.(prompt |> member "sources" |> to_list
      |> List.map (fun row -> row |> member "content" |> member "post_id" |> to_string)) in
  check (list string) "healthy prompt sources in queue order" visible posted;
  check (list string) "each damaged row is identified before display"
    (List.init 4 (fun _ -> "Nonfinite event timestamp")) input.withheld;
  check (list string) "same healthy sources visible in tools" visible (ids (preview config));
  let all = List.map Context.source_of_event before in
  let independent, mixed = List.partition (fun (s : Context.source) ->
      match Context.stimulus_of_source s with
      | Some (Ok row) -> String.equal row.post_id bootstrap.post_id
      | _ -> false) all in
  let standalone = pocket "valid" independent in
  let saved : Context.snapshot =
    {generation="prior"; revision=1; execution_basis=None; sources=all;
     pockets=[pocket "mixed" mixed; standalone]} in
  let file = Context.path ~keepers_dir ~keeper_id:keeper_name in
  let bytes = Context.snapshot_json saved |> Yojson.Safe.pretty_to_string in
  ok (Fs_compat.save_file_atomic file bytes);
  let loaded = ok (Context.read ~keepers_dir ~keeper_id:keeper_name) |> Option.get in
  let shown, _ = Readership.shown (Readership.reader ~base_path ~keeper_name) loaded in
  check bool "recall withholds only mixed text" true (shown.pockets = [standalone]);
  let reopened = Keeper_librarian_context_io.capture ~base_path ~keepers_dir ~keeper_name in
  ignore (Context.prompt_json reopened |> Yojson.Safe.to_string);
  check bool "capture reopens the same independent pocket" true
    ((Option.get reopened.previous).pockets = [standalone]);
  check string "retained bytes unchanged" bytes (In_channel.with_open_bin file In_channel.input_all);
  check int "legacy queue has six entries" 6 (List.length before);
  check int "observers never ACK or rewrite input" 0 (Stdlib.compare before (pending ~base_path))

let test_board_times () =
  let board : Q.board_stimulus =
    { kind = Post_updated {content_updated_at=1.}; updated_at=Some 1.
    ; author="alice"; title="clock"; content="text"; hearth=None; audience=Audience_discoverable } in
  let readable signal =
    Keeper_event_queue_time.finite
      {post_id="clock"; urgency=Low; arrived_at=3.;
       payload=Board_attention {candidate_id="candidate"; signal; admission=Judged_relevant}} in
  check bool "a finite Board update is readable" true (readable board);
  check bool "nested update time" false (readable {board with updated_at=Some Float.nan});
  check bool "post edit time" false
    (readable {board with kind=Post_updated {content_updated_at=Float.infinity}})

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

let with_rejection f =
  with_workspace @@ fun ~base_path ~keepers_dir config ->
  let task_id = "task-001" and verification_id = "old-review" in
  let reason = "need a new revision" in
  ignore (Masc_test_deps.add_task config ~title:"first" ~priority:1 ~description:"submitted");
  let backlog = ok (Workspace_backlog.read_backlog_r config) in
  let tasks = List.map (fun (task : D.task) ->
    {task with task_status=D.AwaitingVerification
      {assignee=keeper_name; started_at="2026-09-09T00:00:00Z";
       submitted_at=D.now_iso (); verification_id}}) backlog.tasks in
  Workspace.write_backlog config {backlog with tasks};
  ignore (checked (Workspace.commit_verdict_r config ~authority ~task_id ~verification_id
    ~verdict:(D.Verdict_rejected { reason; flaws = None }) ()));
  let rejection : Q.completion_authority_rejection =
    {car_task_id=task_id; car_verification_id=verification_id; car_authority=authority;
     car_reason=reason} in
  let source : Q.stimulus =
    {payload=Completion_authority_rejected rejection; arrived_at=1.; urgency=Immediate;
     post_id=Q.completion_authority_rejection_post_id rejection} in
  enqueue ~base_path source;
  let resubmit () =
    ignore (checked (Workspace.transition_task_r config ~agent_name:keeper_name ~task_id
      ~action:D.Submit_for_verification
      ~prepare_verification_request:(fun ~task_id ~assignee ~verification_id ~claim:_ ->
        Ok (fun ~task:_ ->
          Verification.create_request ~base_path ~request_id:verification_id
            ~task_id ~output:(`Assoc []) ~criteria:[] ~worker:assignee ()
          |> Result.map (fun _ -> ())))
      ~notes:"note:review the revised evidence" ()))
  in
  f ~base_path ~keepers_dir ~source ~resubmit config

let test_superseded_rejection () =
  with_rejection @@ fun ~base_path ~keepers_dir ~source ~resubmit config ->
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
  resubmit ();
  check (list string) "superseded rejection cannot steer" [] (ids (preview config));
  check bool "retired source leaves recall" true ((fst (shown ())).pockets = []);
  let retired = capture () in
  check bool "a known withdrawal permits context progress" true
    (retired.sources=[] && retired.unavailable=initial.unavailable && retired.withheld<>[]);
  check bool "the heartbeat still owns settlement" true (pending ~base_path = before)

let test_acknowledged_mixed_rejection () =
  let module Outbox = Workspace_task_rejection_outbox in
  let module Pass = Keeper_working_context_pass in
  with_rejection @@ fun ~base_path ~keepers_dir ~source ~resubmit config ->
  let other = approval "task-unrelated" keeper_name in
  enqueue ~base_path other;
  let queue = pending ~base_path in
  let capture () = Keeper_librarian_context_io.capture ~base_path ~keepers_dir ~keeper_name in
  let references (input : Context.input) =
    List.map (fun (s : Context.source) -> s.reference) input.sources |> List.sort String.compare in
  let initial = capture () in
  check int "current rejection and independent outcome" 2 (List.length initial.sources);
  let commit = Context.commit ~keepers_dir ~keeper_id:keeper_name in
  let saved = ok (commit ~expected_version:None ~sources:initial.sources
    [pocket "both" initial.sources]) in
  let version = Context.version saved in
  let item = match ok (Outbox.pending config) with
    | [item] -> item
    | _ -> fail "one rejection must be pending publication" in
  check bool "the queued rejection moves to delivered" true
    (ok (Outbox.acknowledge config ~item ~delivery:Queued) = Acknowledged);
  let delivered = capture () in
  check (list string) "moving the relation preserves both sources"
    (references initial) (references delivered);
  check int "the same mixed pocket remains current" 1
    (List.length (Option.get delivered.previous).pockets);
  let needed = Pass.needed ~keepers_dir ~keeper_name in
  check bool "the receipt alone starts no new pass" false (needed delivered);
  resubmit ();
  let retired = capture () in
  let survivor = List.find (fun (s : S.pending_selection) -> s.source.post_id = other.post_id)
    queue |> Context.source_of_event in
  check (list string) "only the unrelated result remains" [survivor.reference]
    (references retired);
  let previous = Option.get retired.previous in
  check bool "no mixed summary can survive supersession" true (previous.pockets = []);
  check bool "no version change can explain this loss" true (version = Context.version previous);
  Pass.remember ~keepers_dir ~keeper_name retired version;
  check bool "the gap alone needs a fresh pass" true (needed (capture ()));
  let repaired = ok (commit ~expected_version:(Some version) ~sources:retired.sources
    [pocket "independent" retired.sources]) in
  Pass.remember ~keepers_dir ~keeper_name retired (Context.version repaired);
  check bool "rebuilt coverage is quiet" false (needed (capture ()));
  check bool "the rejected event was never taken by the reader" true
    (List.mem source.post_id (ids queue) && pending ~base_path = queue)

let () =
  run "verdict readership"
    ["model inputs",
     [test_case "NaN times" `Quick (test_clock Float.nan)
     ;test_case "positive infinity" `Quick (test_clock Float.infinity)
     ;test_case "negative infinity" `Quick (test_clock Float.neg_infinity)
     ;test_case "Board edit and attention timestamps" `Quick test_board_times
     ;test_case "original spelling and transfer" `Quick test_old_approval
     ;test_case "current, unavailable and superseded rejection" `Quick test_superseded_rejection
     ;test_case "a queued receipt survives until supersession" `Quick test_acknowledged_mixed_rejection]]

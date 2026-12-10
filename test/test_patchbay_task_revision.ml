(** A Task's revision digest follows what each transition says.

    After a rejection a Keeper sent [keeper_task_done] again with a new result
    and no notes, and the cable from [out.task_submitted] to the reviewers did
    not fire. The digest held only the two statuses and the notes, so both
    submissions left the same Sample & Hold value.

    The first three tests drive the real transition path into an installed
    patchbay runtime, and the fourth hands moves to its observer directly. A
    [wake = "carry"] cable leaves one receipt per delivery and none when
    Sample & Hold holds the event back, so the receipt count says which
    moves passed. The last one reads the details JSON, which the task log
    and the audit log write. *)

module Patchbay_runtime = Masc.Patchbay_runtime
module Workspace = Masc.Workspace
module D = Masc_domain

let producer = "worker-1"
let second_producer = "worker-2"

let temp_dir () =
  let dir = Filename.temp_file "test_patchbay_task_revision_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let rec remove_tree path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Array.iter
        (fun name -> remove_tree (Filename.concat path name))
        (Sys.readdir path);
      Unix.rmdir path
    end
    else Unix.unlink path

let rec mkdir_p path =
  if path = "" || path = "/" || path = "." || Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_raw path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let patch_toml =
  "[patch]\nname = \"Task revisions\"\ndescription = \"\"\nenabled = true\n\
   operator_authority = false\n\n\
   [[cables]]\nid = \"c-submitted\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
   to = \"keeper:watcher.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
   exclude_actor = false\n\n\
   [[cables]]\nid = \"c-claimed\"\nfrom = \"domain:tasks.out.task_claimed\"\n\
   to = \"keeper:claimwatch.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
   exclude_actor = false\n"

(* [install] chains the transition hook once per process; every test reaches
   the runtime through that one chain, with its own workspace. *)
let with_installed_runtime f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Time_compat.set_clock (Eio.Stdenv.clock env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      try remove_tree base_path with Unix.Unix_error _ | Sys_error _ -> ())
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      let config_root =
        Config_dir_resolver.config_root_path_for_base_path ~base_path
      in
      write_raw
        (Filename.concat (Filename.concat config_root "patches") "revisions.toml")
        patch_toml;
      Patchbay_runtime.register_active_config config;
      Patchbay_runtime.install ();
      f ~config_root ~config)

let receipts ~config_root ~keeper_name =
  match Patchbay_runtime.carry_file_path ~config_root ~keeper_name with
  | Error detail -> Alcotest.fail detail
  | Ok path when not (Sys.file_exists path) -> []
  | Ok path -> (
      match
        Yojson.Safe.from_string (In_channel.with_open_bin path In_channel.input_all)
      with
      | `Assoc fields -> (
          match List.assoc_opt "items" fields with
          | Some (`List items) -> items
          | Some _ | None -> Alcotest.failf "%s: no items array" path)
      | _ -> Alcotest.failf "%s: not a JSON object" path)

let receipt_digest = function
  | `Assoc fields -> (
      match List.assoc_opt "revision_digest" fields with
      | Some (`String digest) -> digest
      | Some _ | None -> Alcotest.fail "a receipt without revision_digest")
  | _ -> Alcotest.fail "a receipt that is not a JSON object"

let add_task config =
  match
    Workspace.add_task_with_result config ~title:"Parser handles empty input"
      ~priority:2 ~description:"Make the parser accept an empty file"
  with
  | Ok created -> created.task_id
  | Error error ->
      Alcotest.failf "add task: %s" (Workspace.add_task_error_to_string error)

(* No verification store is configured here, and the request it would keep is
   not what these tests read. *)
let no_verification_store ~task:_ ~assignee:_ ~verification_id:_ ~claim:_ =
  Ok ()

let check_ok label = function
  | Ok (_ : string) -> ()
  | Error error -> Alcotest.failf "%s: %s" label (D.masc_error_to_string error)

let transition config ~agent_name ~task_id ~action ?notes ?handoff_context () =
  Workspace.transition_task_r config ~agent_name ~task_id ~action
    ~prepare_verification_request:no_verification_store ?notes ?handoff_context
    ()

(* What [keeper_task_done] sends: the result as the summary, the evidence
   refs, and a fresh [updated_at] on every call. *)
let submission ~result ~evidence_refs ~updated_at : D.task_handoff_context =
  {
    summary = result;
    reason = None;
    next_step = None;
    failure_mode = None;
    evidence_refs;
    updated_at = Some updated_at;
    updated_by = Some producer;
  }

let pending_verification_id config ~task_id =
  match
    List.find_opt
      (fun (task : D.task) -> String.equal task.id task_id)
      (Workspace.get_tasks_raw config)
  with
  | Some { task_status = D.AwaitingVerification { verification_id; _ }; _ } ->
      verification_id
  | Some task ->
      Alcotest.failf "expected a submission awaiting a verdict, got %s"
        (D.task_status_to_string task.task_status)
  | None -> Alcotest.failf "no Task %s" task_id

let reject config ~task_id =
  let verification_id = pending_verification_id config ~task_id in
  match
    Workspace.commit_verdict_r config ~task_id ~verification_id
      ~authority:(D.Human_operator { operator_id = "operator-reviewer" })
      ~verdict:(D.Verdict_rejected { reason = "the run does not cover blank input" })
      ()
  with
  | Ok _ -> ()
  | Error error -> Alcotest.failf "reject: %s" (D.masc_error_to_string error)

let first_run = "artifact:runs/parser-1.txt"
let second_run = "artifact:runs/parser-2.txt"

let test_resubmission_digest_follows_result_evidence_and_notes () =
  with_installed_runtime @@ fun ~config_root ~config ->
  let task_id = add_task config in
  check_ok "claim" (transition config ~agent_name:producer ~task_id ~action:D.Claim ());
  check_ok "start" (transition config ~agent_name:producer ~task_id ~action:D.Start ());
  let submit label ?notes ~result ~evidence_refs ~updated_at () =
    check_ok label
      (transition config ~agent_name:producer ~task_id
         ~action:D.Submit_for_verification ?notes
         ~handoff_context:(submission ~result ~evidence_refs ~updated_at)
         ())
  in
  let delivered () =
    List.length (receipts ~config_root ~keeper_name:"watcher")
  in
  submit "first submission" ~result:"Parser accepts an empty file"
    ~evidence_refs:[ first_run ] ~updated_at:"2026-12-09T01:00:00Z" ();
  Alcotest.(check int) "the first submission reaches the cable" 1 (delivered ());
  reject config ~task_id;
  submit "new result" ~result:"Parser accepts an empty or blank file"
    ~evidence_refs:[ first_run ] ~updated_at:"2026-12-09T02:00:00Z" ();
  Alcotest.(check int)
    "a resubmission that changes only the result reaches the cable again" 2
    (delivered ());
  let rejected_id = pending_verification_id config ~task_id in
  reject config ~task_id;
  submit "same submission" ~result:"Parser accepts an empty or blank file"
    ~evidence_refs:[ first_run ] ~updated_at:"2026-12-09T03:00:00Z" ();
  Alcotest.(check bool)
    "the identical resubmission still opens a new verification" false
    (String.equal rejected_id (pending_verification_id config ~task_id));
  Alcotest.(check int)
    "an identical resubmission is held back, though its time and verification \
     id are new"
    2 (delivered ());
  reject config ~task_id;
  submit "new evidence" ~result:"Parser accepts an empty or blank file"
    ~evidence_refs:[ first_run; second_run ] ~updated_at:"2026-12-09T04:00:00Z"
    ();
  Alcotest.(check int)
    "a resubmission that changes only the evidence reaches the cable again" 3
    (delivered ());
  reject config ~task_id;
  submit "same evidence in another order"
    ~result:"Parser accepts an empty or blank file"
    ~evidence_refs:[ second_run; first_run; second_run ]
    ~updated_at:"2026-12-09T05:00:00Z" ();
  Alcotest.(check int)
    "the same evidence refs in another order and repeated are held back" 3
    (delivered ());
  reject config ~task_id;
  submit "new notes" ~notes:"Ran again on a clean checkout"
    ~result:"Parser accepts an empty or blank file"
    ~evidence_refs:[ first_run; second_run ] ~updated_at:"2026-12-09T06:00:00Z"
    ();
  Alcotest.(check int)
    "a resubmission that changes only the notes reaches the cable again" 4
    (delivered ());
  let digests =
    List.map receipt_digest (receipts ~config_root ~keeper_name:"watcher")
  in
  Alcotest.(check int)
    "every delivered submission carries its own revision digest" 4
    (List.length (List.sort_uniq String.compare digests))

(* The digest leaves out where the Task came from. A Keeper that sends the
   same submission again while the first still waits for a verdict moves the
   Task from [AwaitingVerification] instead of [InProgress], and has said
   nothing new. *)
let test_a_waiting_submission_sent_again_unchanged_is_held_back () =
  with_installed_runtime @@ fun ~config_root ~config ->
  let task_id = add_task config in
  check_ok "claim" (transition config ~agent_name:producer ~task_id ~action:D.Claim ());
  check_ok "start" (transition config ~agent_name:producer ~task_id ~action:D.Start ());
  let submit label ~updated_at =
    check_ok label
      (transition config ~agent_name:producer ~task_id
         ~action:D.Submit_for_verification
         ~handoff_context:
           (submission ~result:"Parser accepts an empty file"
              ~evidence_refs:[ first_run ] ~updated_at)
         ())
  in
  let delivered () =
    List.length (receipts ~config_root ~keeper_name:"watcher")
  in
  submit "first submission" ~updated_at:"2026-12-09T01:00:00Z";
  Alcotest.(check int) "the first submission reaches the cable" 1 (delivered ());
  let waiting_id = pending_verification_id config ~task_id in
  submit "the same submission while the first waits"
    ~updated_at:"2026-12-09T02:00:00Z";
  Alcotest.(check bool)
    "the second submission replaces the waiting verification" false
    (String.equal waiting_id (pending_verification_id config ~task_id));
  Alcotest.(check int)
    "the same submission sent again while the first waits is held back" 1
    (delivered ())

let test_claim_digest_follows_who_claimed () =
  with_installed_runtime @@ fun ~config_root ~config ->
  let task_id = add_task config in
  let delivered () =
    List.length (receipts ~config_root ~keeper_name:"claimwatch")
  in
  check_ok "first claim"
    (transition config ~agent_name:producer ~task_id ~action:D.Claim ());
  Alcotest.(check int) "the first claim reaches the cable" 1 (delivered ());
  check_ok "release"
    (transition config ~agent_name:producer ~task_id ~action:D.Release ());
  check_ok "claim by another Keeper"
    (transition config ~agent_name:second_producer ~task_id ~action:D.Claim ());
  Alcotest.(check int)
    "a claim by another Keeper after a release reaches the cable again" 2
    (delivered ());
  check_ok "second release"
    (transition config ~agent_name:second_producer ~task_id ~action:D.Release ());
  check_ok "same Keeper claims again"
    (transition config ~agent_name:second_producer ~task_id ~action:D.Claim ());
  Alcotest.(check int)
    "the same Keeper claiming the same Task again is held back" 2 (delivered ())

let contains ~needle haystack =
  let needle_length = String.length needle in
  let rec from index =
    index + needle_length <= String.length haystack
    && (String.equal (String.sub haystack index needle_length) needle
        || from (index + 1))
  in
  needle_length > 0 && from 0

(* The details also go to the task log and the audit log, so they carry a
   digest of the handoff and never its text, its evidence refs or the
   verification id. *)
let test_details_carry_a_digest_not_the_handoff () =
  let started_at = "2026-12-09T00:00:00Z" in
  let verification_id = "verification-under-test" in
  let result = "Ran the suite on a clean checkout, 12 of 12 passed" in
  let evidence_ref = "artifact://runs/clean_checkout.log" in
  let details handoff =
    Workspace_task_observation.details_json
      (Workspace_hooks.Task_moved
         {
           task_id = "task-001";
           agent_name = producer;
           action = D.Submit_for_verification;
           from_status = D.InProgress { assignee = producer; started_at };
           to_status =
             D.AwaitingVerification
               {
                 assignee = producer;
                 started_at;
                 submitted_at = "2026-12-09T00:01:00Z";
                 verification_id;
               };
           notes = None;
           reason = None;
           handoff;
           duration_ms = None;
           authority = None;
         })
  in
  let handoff =
    submission ~result ~evidence_refs:[ evidence_ref ]
      ~updated_at:"2026-12-09T00:01:00Z"
  in
  let written = details (Some handoff) in
  let text = Yojson.Safe.to_string written in
  Alcotest.(check bool) "no result text" false (contains ~needle:result text);
  Alcotest.(check bool) "no evidence ref" false
    (contains ~needle:evidence_ref text);
  Alcotest.(check bool) "no verification id" false
    (contains ~needle:verification_id text);
  let has_digest = function
    | `Assoc fields -> List.mem_assoc "handoff_digest" fields
    | _ -> Alcotest.fail "the details are a JSON object"
  in
  Alcotest.(check bool) "a written handoff is named by its digest" true
    (has_digest written);
  Alcotest.(check bool) "no handoff, no digest" false (has_digest (details None))

(* The digest is made from the move itself. Where the Task came from and how
   long its phase took are not part of what it says; its notes and the
   verdict's authority are. Each move goes to the installed observer as the
   backlog hands it over. *)
let test_a_move_says_the_same_from_any_status_or_duration () =
  with_installed_runtime @@ fun ~config_root ~config ->
  let started_at = "2026-12-09T00:00:00Z" in
  let move ~from_status ?notes ?duration_ms ?authority () =
    Workspace_hooks.Task_moved
      {
        task_id = "task-typed";
        agent_name = producer;
        action = D.Submit_for_verification;
        from_status;
        to_status =
          D.AwaitingVerification
            {
              assignee = producer;
              started_at;
              submitted_at = "2026-12-09T00:01:00Z";
              verification_id = "verification-under-test";
            };
        notes;
        reason = None;
        handoff = None;
        duration_ms;
        authority;
      }
  in
  let observe observation =
    (Atomic.get Workspace_hooks.observe_task_fn) config observation
  in
  let delivered () =
    List.length (receipts ~config_root ~keeper_name:"watcher")
  in
  observe
    (move ~from_status:(D.InProgress { assignee = producer; started_at })
       ~notes:"ship" ());
  Alcotest.(check int) "the first move reaches the cable" 1 (delivered ());
  observe (move ~from_status:D.Todo ~notes:"ship" ~duration_ms:7 ());
  Alcotest.(check int) "another status and duration say the same thing" 1
    (delivered ());
  observe
    (move ~from_status:(D.InProgress { assignee = producer; started_at })
       ~notes:"ship it" ());
  Alcotest.(check int) "other notes say something else" 2 (delivered ());
  observe
    (move ~from_status:(D.InProgress { assignee = producer; started_at })
       ~notes:"ship it"
       ~authority:(D.System_llm_agent { agent_run_id = "judge-1" })
       ());
  Alcotest.(check int) "an authority says something else" 3 (delivered ())

let () =
  Alcotest.run "patchbay_task_revision"
    [
      ( "task revision digest",
        [
          Alcotest.test_case
            "a resubmission is new when its result, evidence or notes change"
            `Quick test_resubmission_digest_follows_result_evidence_and_notes;
          Alcotest.test_case
            "a waiting submission sent again unchanged is held back" `Quick
            test_a_waiting_submission_sent_again_unchanged_is_held_back;
          Alcotest.test_case "a claim is new when another Keeper claims" `Quick
            test_claim_digest_follows_who_claimed;
          Alcotest.test_case
            "a move says the same from any status or duration" `Quick
            test_a_move_says_the_same_from_any_status_or_duration;
          Alcotest.test_case "the details name the handoff by its digest"
            `Quick test_details_carry_a_digest_not_the_handoff;
        ] );
    ]

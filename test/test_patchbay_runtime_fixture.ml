module Patchbay_group_rosters = Masc.Patchbay_group_rosters

module Patchbay_routing = Masc.Patchbay_routing
module Patchbay_kept_sources = Masc.Patchbay_kept_sources
module Patchbay_runtime = Masc.Patchbay_runtime
module Workspace = Masc.Workspace

let temp_dir () =
  let dir = Filename.temp_file "test_patchbay_runtime_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with _ -> ()

let rec mkdir_p path =
  if path = "" || path = "/" || path = "." then ()
  else if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_raw path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let read_raw path =
  In_channel.with_open_bin path In_channel.input_all

(* The Keepers the cables of this file deliver to. A cable delivers only to a
   declared Keeper, so each is declared in every workspace. A test that puts
   one in a group writes its own declaration over this one. *)
let receivers =
  [ "alpha"; "beta"; "gamma"; "watcher"; "lead"; "reviewer"; "coordinator"
  ; "planner"; "toolwatch"; "asyncwatch"; "builder-a"; "builder-b"; "rev-a"
  ; "rev-b"; "worker-a"; "worker-b"; "approver"; "auditor" ]

let with_workspace_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  (* A fiber that finds the backlog lock held sleeps before it tries again.
     With no clock in the Eio context, as here, that sleep is
     Time_compat.sleep, which fails when no clock is set. *)
  Time_compat.set_clock (Eio.Stdenv.clock env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Time_compat.clear_clock ();
      cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      List.iter
        (fun name ->
          Masc_test_deps.declare_fixture_keeper ~base_path
            ~sandbox_profile:None name)
        receivers;
      let config_root =
        Config_dir_resolver.config_root_path_for_base_path ~base_path
      in
      f ~env ~base_path ~config_root ~config)

let with_workspace f =
  with_workspace_env (fun ~env:_ ~base_path ~config_root ~config -> f ~base_path ~config_root ~config)

(* A submission as a backlog commit reports it to the Task observer. *)
let submitted_move ?notes ?duration_ms ~agent_name ~task_id () =
  let started_at = "2026-12-08T00:00:00Z" in
  Workspace_hooks.Task_moved
    {
      task_id;
      agent_name;
      action = Masc_domain.Submit_for_verification;
      from_status = Masc_domain.InProgress { assignee = agent_name; started_at };
      to_status =
        Masc_domain.AwaitingVerification
          {
            assignee = agent_name;
            started_at;
            submitted_at = started_at;
            verification_id = "ver-" ^ task_id;
          };
      notes;
      reason = None;
      handoff = None;
      duration_ms;
      authority = None;
    }

(* Writes the outbox row of [observation] and records the move under the
   backlog lock, as a task tool's commit does, and the move is observed once
   the lock is released. The Task itself is left as it is: a test that
   publishes a move by another agent keeps the owner it set up. A routing
   pass removing a row never writes the backlog between this read and this
   write. *)
let publish_committed_move config observation () =
  match
    Workspace_task_observation.with_backlog_lock config (fun ~record ->
        let backlog = Workspace_backlog.read_backlog config in
        let committed, after_primary_commit =
          Workspace_task_observation.stage_source config backlog observation
        in
        match
          Workspace_backlog.write_backlog_result ?after_primary_commit config
            committed
        with
        | Ok _ -> Ok (record observation)
        | Error msg -> Alcotest.failf "write_backlog_result: %s" msg)
  with
  | Ok () -> ()
  | Error err ->
      Alcotest.failf "with_backlog_lock: %s"
        (Masc_domain.masc_error_to_string err)

(* The patchbay rows waiting in [keeper_name]'s event queue: each one's event
   id, urgency and sentence. *)
let queued_events ~(config : Workspace.config) keeper_name =
  Masc_test_deps.queued_patchbay_events ~base_path:config.base_path
    ~keeper_name
  |> List.map (fun (event_id, urgency, sentence) ->
         (event_id, Keeper_event_queue.urgency_to_string urgency, sentence))

let check_rows label expected rows =
  Alcotest.(check (list (triple string string string))) label expected rows

(* The same rows by event id, each with its sentence and with the words that
   came beside it. *)
let check_told label expected ~base_path keeper_name =
  let told =
    match
      Masc.Keeper_registry_event_queue.snapshot_result ~base_path keeper_name
    with
    | Error detail -> Alcotest.fail detail
    | Ok queue ->
        List.filter_map
          (fun stimulus ->
            Option.map
              (fun (event : Keeper_event_queue.patchbay_event) ->
                ( event.pe_event_id
                , (event.pe_sentence, Option.bind event.pe_outcome Keeper_event_queue.work_outcome_text) ))
              (Keeper_event_queue.patchbay_event stimulus))
          (Keeper_event_queue.to_list queue)
  in
  Alcotest.(check (list (pair string (pair string (option string)))))
    label expected
    (List.sort compare told)

(* Where the passage record is kept. *)
let passage_record_dir (config : Workspace.config) =
  Filename.concat (Workspace.masc_dir config) "patchbay-passages"

(* A running Keeper as the registry holds one, so a wake has a fiber flag and
   a tick deadline to land on. *)
let register_running ~(config : Workspace.config) name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
         [ ("name", `String name); ("trace_id", `String ("trace-" ^ name)) ])
  with
  | Error detail -> Alcotest.failf "keeper meta for %s: %s" name detail
  | Ok meta ->
      ignore
        (Masc.Keeper_registry.For_testing.register
           ~base_path:config.base_path name meta
          : Masc.Keeper_registry.registry_entry)

(* Keeper delivery: whatever its wake, a cable leaves one row in the receiving
   Keeper's event queue (stages RFC §7.7). *)

let carry_cable ~id ~from ~to_ =
  Printf.sprintf
    "[[cables]]\nid = \"%s\"\nfrom = \"%s\"\nto = \"%s\"\nwake = \"carry\"\n\
     when = \"any\"\nexclude_actor = false\n"
    id from to_

let write_carry_patch ~config_root ~name cables =
  write_raw
    (Filename.concat (Filename.concat config_root "patches") (name ^ ".toml"))
    ("[patch]\nname = \"" ^ name
   ^ "\"\ndescription = \"\"\nenabled = true\noperator_authority = false\n\n"
    ^ String.concat "\n" cables)

let task_carry_cable =
  carry_cable ~id:"c-carry" ~from:"domain:tasks.out.task_submitted"
    ~to_:"keeper:gamma.in.inbox"

let task_submitted ~event_id ~task_id : Patchbay_signal.trigger_envelope =
  {
    event_id;
    source = Patchbay_first_class.Mod_tasks;
    subject_key = task_id;
    fact = Patchbay_signal.Task_submitted;
    refs =
      [
        {
          Patchbay_first_class.kind = Patchbay_first_class.Task_ref;
          id = task_id;
          revision_digest = "rev-1";
        };
      ];
    actor = Some "submitter";
  }

let emit ~config ~now envelope =
  let (_ : Patchbay_engine.dispatched_effect list) =
    Patchbay_routing.emit_trigger ~config ~now envelope
  in
  ()

(* Runs [f] with the runtime installed for [config] under an Eio root switch,
   as the server runs it. Routing runs on fibers of that switch after the
   caller's next pause, and this returns only once they have ended, so a test
   reads what was delivered after it returns. Puts back the Eio context, and
   the hooks as [install] left them: the runtime stays installed for the rest
   of this executable. *)
let with_installed_runtime ~config f =
  let eio_snap = Eio_context.snapshot_state () in
  let saved_task = ref None in
  let saved_created = ref None in
  let saved_verdict = ref None in
  Fun.protect
    ~finally:(fun () ->
      Eio_context.restore_state eio_snap;
      Option.iter
        (Atomic.set Workspace_hooks.observe_task_fn)
        !saved_task;
      Option.iter
        (Atomic.set Workspace_hooks.observe_task_created_fn)
        !saved_created;
      Option.iter
        (Atomic.set Workspace_hooks.verification_notify_verdict_fn)
        !saved_verdict)
    (fun () ->
      Patchbay_runtime.register_active_config config;
      Patchbay_runtime.install ();
      saved_task := Some (Atomic.get Workspace_hooks.observe_task_fn);
      saved_created := Some (Atomic.get Workspace_hooks.observe_task_created_fn);
      saved_verdict :=
        Some (Atomic.get Workspace_hooks.verification_notify_verdict_fn);
      Eio.Switch.run (fun sw ->
          Eio_context.set_switch sw;
          f ()))

(* Routing times for these tests. *)
let t0 = 1_700_000_100.0

let task_moved result =
  result
  |> Result.map_error Masc_domain.masc_error_to_string
  |> Result.get_ok |> ignore

(* [producer] submits [task_id], which it holds in progress, for
   verification, through the backlog's own writes. Returns the verification
   it opened. *)
let resubmit ?reason ?handoff_context config ~producer ~task_id =
  task_moved
    (Workspace_task.transition_task_r config ~task_id ~agent_name:producer
       ~action:Masc_domain.Submit_for_verification
       ~notes:"note:committed-output" ?reason ?handoff_context
       ~prepare_verification_request:
         (Masc.Verification_protocol.prepare_submit_request ~config)
       ());
  match
    Workspace_backlog.find_task_in_backlog_opt
      (Workspace_backlog.read_backlog config)
      task_id
  with
  | Some { task_status = Masc_domain.AwaitingVerification row; _ } ->
      row.verification_id
  | Some
      { task_status = Todo | Claimed _ | InProgress _ | Done _ | Cancelled _; _ }
  | None ->
      Alcotest.fail "the Task did not enter verification"

(* [producer] claims [task_id], starts it and submits it for verification.
   Returns the verification it opened. *)
let submit_for_review ?handoff_context config ~producer ~task_id =
  task_moved
    (Workspace_task.claim_task_r config ~agent_name:producer ~task_id
       ~auto_start:true ());
  resubmit ?handoff_context config ~producer ~task_id

(* The verdict on [task_id], committed as the completion authority commits
   it. *)
let decide_task config ~task_id ~verification_id ~verdict =
  Workspace_task.commit_verdict_r config ~task_id ~verification_id ~verdict
    ~authority:(Masc_domain.System_llm_agent { agent_run_id = "judge-9" })
    ~notes:"shipped" ()
  |> Result.map_error Masc_domain.masc_error_to_string
  |> Result.get_ok |> ignore

module FC = Patchbay_first_class

let query_verification_history ?limit ~config ~task_id verification_id =
  let page = match limit with None -> [] | Some n -> [ "limit", `Int n ] in
  match
    Masc.Task.Tool.dispatch ~read_review:Masc.Verifier_review_publication.read_confirmed
      { config; agent_name = "reviewer"; sw = None }
      ~name:"masc_task_history"
      ~args:(`Assoc (("task_id", `String task_id) :: ("verification_id", verification_id) :: page))
  with
  | Some result -> result
  | None -> Alcotest.fail "task history tool is not routed"

let verification_page ?limit ~config ~task_id verification_id =
  let result = query_verification_history ?limit ~config ~task_id (`String verification_id) in
  if not (Tool_result.is_success result) then Alcotest.fail (Tool_result.message result);
  Tool_result.data result

let exact_verification_history ~config ~task_id verification_id =
  let open Yojson.Safe.Util in
  verification_page ~config ~task_id verification_id |> member "changes" |> to_list

let check_verification_summary ~task_id ~expected ~matched verification_id data =
  let open Yojson.Safe.Util in
  let summary = member "verification" data in
  let check key value =
    Alcotest.(check string) key value (summary |> member key |> to_string)
  in
  check "task_id" task_id;
  check "verification_id" verification_id;
  check "state" expected;
  Alcotest.(check bool) "no history body requested" true (member "changes" data = `List []);
  Alcotest.(check int) "only this version's changes were omitted" matched
    (member "older_changes" data |> to_int);
  summary

let verification_summary ~config ~task_id ~expected ~matched verification_id =
  verification_page ~limit:0 ~config ~task_id verification_id
  |> check_verification_summary ~task_id ~expected ~matched verification_id

let slug raw =
  match FC.validate_slug raw with
  | Ok slug -> slug
  | Error reason -> Alcotest.fail reason

let create_one ?created_by config title =
  match
    Workspace.add_task_with_result ?created_by config ~title ~priority:2
      ~description:""
  with
  | Ok created -> created.Workspace.task_id
  | Error err ->
      Alcotest.failf "add_task_with_result: %s"
        (Workspace.add_task_error_to_string err)

(* The Keepers of [candidates] holding a patchbay row, once per row, sorted. *)
let woken_keepers ~config candidates =
  List.concat_map
    (fun keeper_name ->
      List.map
        (fun (_event_id, _urgency, _sentence) -> keeper_name)
        (queued_events ~config keeper_name))
    candidates
  |> List.sort String.compare

(* The passage record: one line for what the patchbay did with an event on a
   cable. *)

(* Every line of the passage record, oldest first. *)
let passage_lines ~(config : Workspace.config) =
  let record = passage_record_dir config in
  let sorted_names dir =
    if Sys.file_exists dir then
      List.sort String.compare (Array.to_list (Sys.readdir dir))
    else []
  in
  List.concat_map
    (fun month ->
      let month_dir = Filename.concat record month in
      if not (Sys.is_directory month_dir) then []
      else
        List.concat_map
          (fun day_file ->
            if not (Filename.check_suffix day_file ".jsonl") then []
            else
              String.split_on_char '\n'
                (read_raw (Filename.concat month_dir day_file))
              |> List.filter (fun line -> not (String.equal line ""))
              |> List.map (fun line ->
                     match
                       Patchbay_passage.of_yojson (Yojson.Safe.from_string line)
                     with
                     | Ok passage -> passage
                     | Error detail ->
                         Alcotest.failf "a passage line was not read: %s" detail))
          (sorted_names month_dir))
    (sorted_names record)

(* The patchbay rows [keeper_name]'s queue holds: each one's row id and event
   id. *)
let queued_row_ids ~(config : Workspace.config) keeper_name =
  match
    Keeper_event_queue_persistence.load_result ~base_path:config.base_path
      ~keeper_name
  with
  | Error detail ->
      Alcotest.failf "the event queue of %s: %s" keeper_name detail
  | Ok queue ->
      List.filter_map
        (fun (stimulus : Keeper_event_queue.stimulus) ->
          Option.map
            (fun (event : Keeper_event_queue.patchbay_event) ->
              (stimulus.post_id, event.pe_event_id))
            (Keeper_event_queue.patchbay_event stimulus))
        (Keeper_event_queue.to_list queue)

(* A JSON answer, equal whatever the order of an object's fields. *)
let json =
  Alcotest.testable
    (fun ppf value -> Format.pp_print_string ppf (Yojson.Safe.to_string value))
    Yojson.Safe.equal

(* What Query.patchbay answers for each cable of the one patch, by cable id,
   with [waiting] as the fields asked of the rows still in a queue. *)
let queried_cables_with ~waiting ~config =
  let response =
    Masc_test_graphql.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false
      ~query:
        ({|{ patchbay {
              passageRecord { readError unreadableLineCount unreadQueues }
              patches { cables {
                id lastSubjectKey lastFiredAt
                passage {
                  undelivered { reason count }
                  waiting { |}
        ^ waiting ^ {| }
                } } } } }|})
      ()
  in
  (match response.status with
  | `OK -> ()
  | `Bad_request -> Alcotest.failf "Query.patchbay was refused: %s" response.body);
  let open Yojson.Safe.Util in
  let patchbay =
    match Yojson.Safe.from_string response.body |> member "data" with
    | `Assoc _ as data -> member "patchbay" data
    | _ -> Alcotest.failf "Query.patchbay answered no data: %s" response.body
  in
  Alcotest.check json "the record was read whole"
    (Yojson.Safe.from_string
       {|{"readError":null,"unreadableLineCount":0,"unreadQueues":[]}|})
    (member "passageRecord" patchbay);
  match to_list (member "patches" patchbay) with
  | [ patch ] ->
      List.map
        (fun cable -> (to_string (member "id" cable), cable))
        (to_list (member "cables" patch))
  | patches -> Alcotest.failf "expected one patch, got %d" (List.length patches)

let queried_cables ~config = queried_cables_with ~waiting:"rowCount" ~config

(* A source that keeps its row hands the same event over again after a pass
   that did not finish. The member that took it the first time holds a row
   that opens a turn, so it is busy by then, and its standing alone would
   hand the event to the other member. The group hands it to the member that
   has it: one row, in one queue. *)
let test_group_replay stage () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let members = [ "rev-a"; "rev-b" ] in
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  List.iter
    (fun name ->
      write_raw
        (Filename.concat keepers_dir (name ^ ".toml"))
        (Printf.sprintf
           "[keeper]\nname = \"%s\"\ngroup = \"reviewers\"\ninstructions = \"review\"\n"
           name))
    members;
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "hand-over.toml")
    "[patch]\nname = \"Hand Over\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-review\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"group:reviewers.in.dispatch_one\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ())
    (fun () ->
      List.iter (register_running ~config) members;
      let event = task_submitted ~event_id:"ev-kept" ~task_id:"task-kept" in
      let route () =
        ignore
          (Patchbay_routing.emit_trigger ~config ~now:t0 event
            : Patchbay_engine.dispatched_effect list)
      in
      let holders () =
        List.filter
          (fun name ->
            match queued_events ~config name with
            | [] -> false
            | _ :: _ -> true)
          members
      in
      route ();
      let first =
        match holders () with
        | [ name ] -> name
        | names ->
            Alcotest.failf "expected one member to hold the row, got %d"
              (List.length names)
      in
      Alcotest.(check bool) "the row it holds makes that member busy" true
        (match Patchbay_group_rosters.keeper_status ~base_path first with
        | Patchbay_engine.Member_busy -> true
        | Patchbay_engine.Member_idle | Patchbay_engine.Member_stopped -> false);
      let other = List.find (fun name -> not (String.equal name first)) members in
      let replay () =
        Patchbay_kept_sources.emit_kept ~config ~now:(t0 +. 86400.) ~happened_at:t0 event
      in
      let ok = function Ok value -> value | Error detail -> Alcotest.fail detail in
      let module Queue = Keeper_event_queue_persistence in
      let module State = Keeper_event_queue_state in
      let state () = ok (Queue.load_state_result ~base_path ~keeper_name:first) in
      let restart () =
        Masc.Keeper_registry.For_testing.clear ();
        register_running ~config other
      in
      let no_second () =
        Alcotest.(check int) "no second member takes the same event" 0
          (List.length (queued_events ~config other))
      in
      (match stage with
       | `Queued -> ()
       | `Unread | `Unread_declaration | `Mismatched_name -> restart ()
       | `Outbox | `Ledger | `Unread_after_ledger ->
         let selection = List.hd (State.pending_selections (state ())) in
         ignore (ok (Queue.terminalize_pending_turn_completed_result ~base_path
           ~keeper_name:first ~applied_at:(t0 +. 3.) ~selection ()));
         restart ();
         Alcotest.(check int) "no pending row after the turn" 0 (List.length (holders ()));
         let outbox = State.transition_outbox (state ()) in
         Alcotest.(check int) "receipt awaits ledger publication" 1 (List.length outbox);
         if stage <> `Outbox then (
           let expected_transition_id = (List.hd outbox).receipt.transition_id in
           ok (Masc.Keeper_reaction_ledger.project_event_queue_transition_outbox_result
             ~base_path ~keeper_name:first ~expected_transition_id);
           Alcotest.(check int) "the ledger now owns the receipt" 0
             (List.length (State.transition_outbox (state ())))));
      (match stage with
       | `Queued | `Outbox | `Ledger -> ()
       | `Unread_declaration | `Mismatched_name ->
         let path = Filename.concat keepers_dir (first ^ ".toml") in
         let contents = In_channel.with_open_bin path In_channel.input_all in
         write_raw path
           (if stage = `Mismatched_name
            then "[keeper]\nname=\"alias-x\"\ngroup=\"reviewers\"\ninstructions=\"review\"\n"
            else "[keeper\n");
         Fun.protect ~finally:(fun () -> write_raw path contents) (fun () ->
           let result = replay () in
           no_second ();
           match result with
           | Error (`Receiver_refused _) -> ()
           | Ok _ | Error (`Server_stopping | `Patches_unread _) ->
             Alcotest.fail "keep the source until the holder's declaration is readable")
       | `Unread | `Unread_after_ledger ->
         write_carry_patch ~config_root ~name:"independent" [task_carry_cable];
         let path = Filename.concat
           (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) first)
           Queue.snapshot_filename in
         let backup = path ^ ".saved" in
         Unix.rename path backup;
         Unix.mkdir path 0o700;
         Fun.protect ~finally:(fun () -> Unix.rmdir path; Unix.rename backup path)
           (fun () ->
             let result = replay () in
             no_second ();
             Alcotest.(check int) "the other cable can deliver" 1
               (List.length (queued_events ~config "gamma"));
             Alcotest.(check bool) "this cable records a refusal" true
               (List.exists (fun (line : Patchbay_passage.t) ->
                    String.equal line.cable_id "c-review" &&
                    match line.outcome with
                    | Patchbay_passage.Refused _ -> true
                    | Delivered _ | Already_held _ | Not_delivered _ -> false)
                  (passage_lines ~config));
             match result with
             | Error (`Receiver_refused _) -> ()
             | _ -> Alcotest.fail "the producer must keep an unread delivery"));
      Alcotest.(check bool) "a readable receipt settles the pass" true
        (Result.is_ok (replay ()));
      no_second ();
      Alcotest.(check (list string)) "the original queue membership is unchanged"
        (match stage with
         | `Outbox | `Ledger | `Unread_after_ledger -> []
         | `Queued | `Unread | `Unread_declaration | `Mismatched_name -> [first])
        (holders ()))

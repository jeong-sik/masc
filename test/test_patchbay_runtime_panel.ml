open Test_patchbay_runtime_fixture

module Patchbay_keeper_delivery = Masc.Patchbay_keeper_delivery

module Workspace = Masc.Workspace

module S = Patchbay_signal
module FC = Patchbay_first_class

let panel_text ~instructions ~receiver =
  Printf.sprintf {|[patch]
name = "Task review"
enabled = true
operator_authority = true

[[utilities]]
id = "input"
kind = "panel_input"
preset = "council"

[[utilities]]
id = "reader"
kind = "model"
preset = "council"
order = "read"
instructions = %S

[[utilities]]
id = "writer"
kind = "model"
preset = "council"
instructions = "Weigh the reviews."

[[utilities]]
id = "output"
kind = "panel_output"
preset = "council"

[[cables]]
id = "c-panel"
from = "domain:tasks.out.task_submitted"
to = "panel:council.in.deliberate"

[[cables]]
id = "read"
from = "utility:input.out.fire"
to = "utility:reader.in.trigger"

[[cables]]
id = "weigh"
from = "utility:reader.out.fire"
to = "utility:writer.in.trigger"

[[cables]]
id = "done"
from = "utility:writer.out.fire"
to = "utility:output.in.trigger"

[[cables]]
id = "tell"
from = "panel:council.out.settled"
to = "keeper:%s.in.inbox"
wake = "carry"
|} instructions receiver

let panel_patch ~id text =
  match Patchbay_toml.parse_toml ~id text with
  | Ok doc -> doc
  | Error error -> Alcotest.fail (Patchbay_toml.parse_error_to_string error)

let panel_wiring () =
  let doc = panel_patch ~id:"p" (panel_text ~instructions:"Find faults." ~receiver:"alpha") in
  Patchbay_panel_wiring.of_patch ~utilities:doc.utilities ~cables:doc.cables ~preset:(slug "council")

(* What deliberations are computed with here: each one answers "ship it". The
   first value is what they were asked, newest first. *)
let answering_ground ?(on_plan = ignore) ?(fork = fun work -> work ())
    ?(writer=Ok "ship it") () =
  let module Host = Masc.Patchbay_panel_host in
  let usage : Panel_types.usage = Panel_types.reported_usage ~input:1 ~output:1 in
  let asked = ref [] in
  let ground () =
    Ok
      { Host.fork; default_order = Some "default-at-dispatch"
      ; compute =
          (fun ~plan
               (request : Patchbay_panel_receipt.patchbay_panel_invocation) ->
            on_plan plan;
            asked := request :: !asked;
            let model ~id ~model:(spec:Panel_seat_graph.model) ~prompt =
              let answer =
                match id with
                | "reader" ->
                    Alcotest.(check string) "the input reached the first call" request.prompt prompt;
                    Ok "reviewed"
                | "writer" ->
                    Alcotest.(check string) "follow-up received the upstream answer" "reviewed" prompt;
                    writer
                | _ -> Alcotest.fail "unexpected model"
              in
              let outcome = match answer with
                | Ok text -> Panel_types.Answered {model=id; answer=text; usage}
                | Error reason -> Panel_types.Failed {failed_model=id; reason; usage} in
              { Masc.Panel_model_call.outcome
              ; traces = []
              ; route = { seat = Panel_seat id; route = spec.order;
                          answered_by = (if Result.is_ok answer then Some "runtime" else None);
                          failed_attempts = [] }
              }
            in
            let compare ~id:_ ~model:_ ~question:_ ~missing:_ ~input_order:_ ~answers:_ ~priors:_ =
              Alcotest.fail "there is no comparison in this patch" in
            Masc.Panel_orchestrator.evaluate ~calls:{model; compare}
              ~plan ~question:request.prompt)
      }
  in
  (asked, ground)

(* A cable into [panel:<preset>.in.deliberate] runs one deliberation for one
   event. The deliberation is given the Task the event points at, its
   evidence is stored under the request id, and the signal it publishes
   carries one pointer to that evidence and what it concluded. The same event
   again starts nothing, and an event that points at nothing asks for no
   deliberation. *)
let test_a_cable_runs_one_deliberation_for_one_event () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let module Host = Masc.Patchbay_panel_host in
  let task_id = create_one config "Ship the importer" in
  let asked, ground = answering_ground () in
  let published = ref [] in
  let emit ~patch_id ~happened_at:(_ : float) ~outcome envelope =
    Alcotest.(check string) "the panel belongs to this patch" "p" patch_id;
    published := (outcome, envelope) :: !published;
    Ok ()
  in
  let preset =
    match FC.validate_slug "council" with
    | Ok slug -> slug
    | Error detail -> Alcotest.fail detail
  in
  let envelope : S.trigger_envelope =
    { event_id = "ev-1"
    ; source = FC.Mod_tasks
    ; subject_key = task_id
    ; fact = S.Task_submitted
    ; refs =
        [ { FC.kind = FC.Task_ref; id = task_id; revision_digest = "rev-1" } ]
    ; actor = None
    }
  in
  let dispatch ~ground envelope =
    Host.dispatch_deliberate ~ground ~config ~emit
      ~headline:"The Task was submitted." ~patch_id:"p" ~cable_id:"c" ~wiring:(panel_wiring ()) envelope
  in
  let request_id =
    match dispatch ~ground envelope with
    | Patchbay_passage.Delivered { row_id = Some request_id } -> request_id
    | Patchbay_passage.Delivered { row_id = None }
    | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
    | Patchbay_passage.Not_delivered _ ->
        Alcotest.fail "the first event starts a deliberation"
  in
  (match !asked with
  | [ request ] ->
      Alcotest.(check string) "the run is the request" request_id request.run_id;
      Alcotest.(check bool)
        "the prompt holds the Task as it is" true
        (List.mem
           (Printf.sprintf "Task %s: Ship the importer" task_id)
           (String.split_on_char '\n' request.prompt))
  | [] | _ :: _ :: _ -> Alcotest.fail "one deliberation ran");
  (match !published with
  | [ ( outcome
      , { S.source = FC.Mod_panel from
        ; fact = S.Panel_settled
        ; refs = [ ({ FC.kind = FC.Panel_run_ref; _ } as pointer) ]
        ; subject_key
        ; event_id = _
        ; actor = None
        } )
    ] ->
      Alcotest.(check string) "the signal carries what it concluded" "ship it"
        outcome;
      Alcotest.(check bool) "from the preset" true (FC.equal_slug preset from);
      Alcotest.(check string) "about the Task" task_id subject_key;
      Alcotest.(check string) "the pointer names the run" request_id pointer.id;
      (match
         Panel_evidence_store.read_terminal
           ~masc_dir:(Workspace.masc_dir config)
           ~run_id:pointer.id ~expected_digest:pointer.revision_digest ()
       with
      | Ok (_ : Panel_evidence_store.stored_evidence) -> ()
      | Error detail -> Alcotest.fail detail)
  | _ -> Alcotest.fail "out.settled was published once, with one pointer");
  (match dispatch ~ground envelope with
  | Patchbay_passage.Already_held { row_id } ->
      Alcotest.(check string) "the same request" request_id row_id
  | Patchbay_passage.Delivered _ | Patchbay_passage.Refused _
  | Patchbay_passage.Not_delivered _ ->
      Alcotest.fail "the same event starts nothing");
  Alcotest.(check int) "no second deliberation" 1 (List.length !asked);
  Alcotest.(check int) "no second signal" 1 (List.length !published);
  match
    dispatch
      ~ground:(fun () -> Alcotest.fail "an event with no pointer asks for no run")
      { envelope with event_id = "ev-2"; refs = [] }
  with
  | Patchbay_passage.Not_delivered Patchbay_passage.No_pointer -> ()
  | Patchbay_passage.Not_delivered _ | Patchbay_passage.Delivered _
  | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _ ->
      Alcotest.fail "an event that points at nothing is not delivered"

let test_only_public_output_crosses_an_external_cable () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let module Host = Masc.Patchbay_panel_host in
  let module ES = Panel_evidence_store in
  let module Brief = Masc.Patchbay_panel_brief in
  let task_id = create_one config "private question" in
  let case event_id writer fact expected =
    let _, ground = answering_ground ~writer () in
    let start : S.trigger_envelope =
      {event_id; source=FC.Mod_tasks; subject_key=task_id; fact=S.Task_submitted;
       refs=[{FC.kind=FC.Task_ref; id=task_id; revision_digest=event_id}]; actor=None} in
    let sent = ref [] in
    let emit ~patch_id:_ ~happened_at:(_ : float) ~outcome envelope =
      sent := (outcome,envelope) :: !sent;
      Ok () in
    (match Host.dispatch_deliberate ~ground ~config ~emit ~headline:"Private"
           ~patch_id:"p" ~cable_id:"in" ~wiring:(panel_wiring ()) start with
     | Patchbay_passage.Delivered _ -> ()
     | _ -> Alcotest.fail "the first execution must be admitted");
    match !sent with
    | [outcome, ({S.refs=[pointer]; _} as event)] ->
        Alcotest.(check bool) "port follows the selected output" true (fact=event.fact);
        Alcotest.(check string) "recipient gets only the public result" expected outcome;
        (match Brief.read ~config ~headline:"Next" ~event pointer [] with
         | Ok prompt -> Alcotest.(check string) "no private input or error flows into another run"
                          ("Next\n\n" ^ expected) prompt
         | Error _ -> Alcotest.fail "the next flow can read the output");
        let wrong_port = if fact = S.Panel_settled then S.Panel_degraded else S.Panel_settled in
        List.iter (fun other ->
          match Brief.read ~config ~headline:"Next" ~event:other pointer [] with
          | Error {cause=Brief.Record_unreadable; _} -> ()
          | _ -> Alcotest.fail "another event may not claim these bytes")
          [ {event with subject_key="other"}; {event with fact=wrong_port};
            {event with event_id="unrelated"}; {event with source=FC.Mod_panel (slug "other")};
            {event with refs=[pointer;pointer]} ];
        (match ES.read_terminal ~masc_dir:(Workspace.masc_dir config) ~run_id:pointer.id
                 ~expected_digest:pointer.revision_digest () with
         | Ok {record={body=ES.Run_evidence evidence; _}; _} ->
             Alcotest.(check (option int)) "both calls remain accounted for" (Some 2)
               evidence.panel_usage.total_attempts;
             Alcotest.(check int) "keep the two routes internally" 2 (List.length evidence.seat_routes)
         | _ -> Alcotest.fail "the receipt must name a complete execution record")
    | _ -> Alcotest.fail "the output names exactly one run" in
  case "one" (Ok "ship it") S.Panel_settled "ship it";
  case "two" (Error (Panel_types.Provider_error "private diagnostics")) S.Panel_degraded
    "Degraded: model_call_failed cause=provider_error"

(* Editing a saved copy after dispatch changes the next question only. A
   failed delivery uses the original patch id when it is offered again. *)
let test_panel_snapshot_and_replay () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let module Host = Masc.Patchbay_panel_host in
  let module Engine = Patchbay_engine in
  let task_id = create_one config "A panel question" in
  let file id = Filename.concat (Filename.concat config_root "patches") (id ^ ".toml") in
  let put id receiver instructions = write_raw (file id) (panel_text ~instructions ~receiver) in
  put "left" "alpha" "Original review";
  put "right" "beta" "A different review";
  let effects event_id =
    let patch = panel_patch ~id:"left" (read_raw (file "left")) in
    Engine.step_trigger ~patches:[patch] ~rosters:[]
      ~eval_gate:(fun ~assuming:_ _ -> Engine.Gate_opens)
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      { event_id; source = FC.Mod_tasks; subject_key = task_id; fact = S.Task_submitted;
        refs = [{ FC.kind = FC.Task_ref; id = task_id; revision_digest = event_id }]; actor = None }
  in
  let pending = Queue.create () in
  let seen = ref [] in
  let on_plan (plan : Panel_seat_graph.plan) =
    let calls = List.concat plan.waves
      |> List.filter_map (fun (step:Panel_seat_graph.step) ->
        match step.kind with
        | Model spec -> Some spec
        | Input | Output | Collect _ | Compare _ -> None)
    in
    match calls with
    | [first; second] -> seen := (first.order, first.instructions, second.order) :: !seen
    | _ -> Alcotest.fail "expected the two connected calls"
  in
  let _, ground = answering_ground ~on_plan ~fork:(fun work -> Queue.add work pending) () in
  let dispatch ~emit event =
    match effects event with
    | [Engine.Trigger_panel_deliberate {patch_id; cable_id; wiring; envelope; _}] ->
        (match Host.dispatch_deliberate ~ground ~config ~emit ~headline:"Question"
                 ~patch_id ~cable_id ~wiring envelope with
         | Patchbay_passage.Delivered _ -> ()
         | _ -> Alcotest.fail "the panel should start")
    | _ -> Alcotest.fail "one input cable starts this panel"
  in
  let emit = Patchbay_routing.emit_for_panel ~config in
  dispatch ~emit "first";
  write_raw (file "left") "[invalid";
  Queue.take pending ();
  Host.publish_owed ~config ~emit;
  check_rows "the rejected origin receives no result" [] (queued_events ~config "alpha");
  check_rows "another patch cannot receive the rejected origin's result"
    [] (queued_events ~config "beta");
  put "left" "alpha" "Revised review";
  Host.publish_owed ~config ~emit;
  Alcotest.(check int) "the original patch receives the replay" 1
    (List.length (queued_events ~config "alpha"));
  dispatch ~emit "next";
  Queue.take pending ();
  Alcotest.(check (list (triple string string string))) "each call uses its captured seats"
    [ "read", "Original review", "default-at-dispatch";
      "read", "Revised review", "default-at-dispatch" ]
    (List.rev !seen);
  Alcotest.(check int) "one answer for each question" 2
    (List.length (queued_events ~config "alpha"));
  check_rows "the other patch has the same panel name but receives neither answer"
    [] (queued_events ~config "beta")

(* Recovery closes a run interrupted by a restart. A rejected patch can
   be repaired, while a switched-off or deleted patch has no listener. *)
let test_recovery_keeps_the_end_of_a_rejected_patch () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let module FR = Patchbay_panel_receipt in
  let module Host = Masc.Patchbay_panel_host in
  let masc_dir = Workspace.masc_dir config in
  let emit = Patchbay_routing.emit_for_panel ~config in
  let put id text =
    write_raw (Filename.concat (Filename.concat config_root "patches") (id ^ ".toml")) text
  in
  let start patch_id =
    match FR.acquire_dispatch ~masc_dir ~patch_id ~cable_id:"c-panel"
            ~preset_slug:"council" ~subject_key:"task" ~event_id:"submitted" with
    | Ok (FR.Admit_new_dispatch r) -> r.request_id
    | Ok (FR.Skip_already_emitted _ | FR.Needs_signal_reemit _ | FR.Interrupted_during_prior_run _) ->
        Alcotest.fail "an independent run must start in each patch"
    | Error why -> Alcotest.fail why
  in
  let pending request_id =
    match FR.read_receipt ~masc_dir ~request_id with
    | Ok (Some receipt) ->
        (match receipt.phase with
         | FR.Terminal_pending_emit {port = FR.Emit_degraded; _} -> true
         | FR.Emitted {port = FR.Emit_degraded; _} -> false
         | FR.Dispatched
         | FR.Terminal_pending_emit {port = FR.Emit_settled; _}
         | FR.Emitted {port = FR.Emit_settled; _} ->
             Alcotest.fail "recovery must record an interrupted outcome")
    | Ok None -> Alcotest.fail "the receipt disappeared"
    | Error why -> Alcotest.fail why
  in
  let review = panel_text ~instructions:"Summarize." ~receiver:"alpha" ^ {|
[[cables]]
id = "interrupted"
from = "panel:council.out.degraded"
to = "keeper:alpha.in.inbox"
wake = "carry"
|} in
  let patch = panel_patch ~id:"off" review in
  let rejected = start "repair" in
  let off = start "off" in
  let deleted = start "gone" in
  put "repair" {|[patch]
name = "Review"
operator_authority = true
[[cables]]
id = "c-panel"
from = "domain:tasks.out.task_submitted"
to = "panel:council.in.deliberate"
|};
  put "off" (Patchbay_toml.to_toml_string { patch with enabled = false });
  Host.recover ~config ~emit;
  Alcotest.(check bool) "missing seats keep the interrupted signal" true (pending rejected);
  Alcotest.(check bool) "turning the patch off withdraws its listener" false (pending off);
  Alcotest.(check bool) "deleting the patch withdraws its listener" false (pending deleted);
  put "repair" (review ^ {|
[[cables]]
id = "bad"
from = "domain:tasks.out.task_submitted"
to = "walk:absent.in.run"
|});
  Host.publish_owed ~config ~emit;
  Alcotest.(check bool) "a refused graph still owes the signal" true (pending rejected);
  check_rows "no recipient before repair" [] (queued_events ~config "alpha");
  put "unrelated" "[patch";
  List.iter (fun id -> put id review) ["repair"; "off"; "gone"];
  Host.publish_owed ~config ~emit;
  Alcotest.(check bool) "only the original repair is needed" false (pending rejected);
  Host.publish_owed ~config ~emit;
  Alcotest.(check int) "one signal after repair, with no revival of withdrawn listeners" 1
    (List.length (queued_events ~config "alpha"))

(* A deliberation of a check run's end reads the run in the record of check
   runs: the sentence the Keeper that started it was told, and the files it
   checked. A run the record does not hold gives it nothing to judge, so none
   is asked. *)
let test_a_deliberation_of_a_check_end_reads_its_run () =
  with_workspace @@ fun ~base_path ~config_root:_ ~config ->
  let module Record = Masc.Keeper_check_run_record in
  let module Service = Masc.Keeper_check_run_service in
  let or_fail = function
    | Ok value -> value
    | Error detail -> Alcotest.fail detail
  in
  (* A process installs the service of check runs once. No other test here
     does. *)
  let record =
    match
      Service.boot ~base_path ~on_change:ignore
        ~publish_end:(fun
            ~happened_at:(_ : float) (_ : Patchbay_producer.check_finish) ->
          Ok ())
    with
    | Ok service -> Service.record service
    | Error `Already_installed ->
        Alcotest.fail "a service of check runs was already installed"
  in
  let task_id = create_one config "The page" in
  let run = Masc.Keeper_check_box_run.fresh_run_id () in
  let run_id = Masc.Keeper_check_box_run.run_id_to_string run in
  or_fail
    (Record.register record ~run_id:run ~started_at:1.
       { keeper = "builder-a"
       ; group = slug "page-desk"
       ; check = slug "page"
       ; definition_sha256 = String.make 64 'b'
       ; runner = "web-checker"
       ; place =
           { host = "checker.example"; user = "masc"; port = 22; run_root = "/srv/run" }
       ; timeout_sec = 10
       ; task = task_id
       ; artifacts = [ "site/a.css"; "site/index.html" ]
       ; deliverable_sha256 = String.make 64 'c'
       ; channel =
           or_fail (Keeper_continuation_channel.dashboard ~thread_id:"thread-1")
       });
  or_fail
    (Record.complete record ~run_id (fun (_ : Record.completion option) ->
         { ended_at = 2.
         ; outcome =
             Judged
               { verdict = Stopped (By_check "key in page")
               ; status = Unix.WEXITED 0
               }
         ; cleanup = Removed
         ; notice = Queued
         ; signal = Unrouted
         }));
  let asked, ground = answering_ground () in
  let ended = ref [] in
  let emit ~patch_id:_ ~happened_at:(_ : float) ~outcome (envelope : S.trigger_envelope) =
    ended := (envelope.fact, outcome) :: !ended;
    Ok ()
  in
  let deliberate ~event_id ~check_run =
    match
      Masc.Patchbay_panel_host.dispatch_deliberate ~ground ~config ~emit
        ~headline:"The check stopped." ~patch_id:"p" ~cable_id:"c"
        ~wiring:(panel_wiring ())
        { event_id
        ; source = FC.Mod_group (slug "page-desk")
        ; subject_key = task_id
        ; fact = S.Check_ended { check = slug "page"; ending = Stopped_by_check }
        ; refs =
            [ { FC.kind = FC.Check_ref; id = check_run; revision_digest = "rev" } ]
        ; actor = Some "builder-a"
        }
    with
    | Patchbay_passage.Delivered _ -> ()
    | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
    | Patchbay_passage.Not_delivered _ ->
        Alcotest.failf "no deliberation was started for %s" event_id
  in
  deliberate ~event_id:"ev-held" ~check_run:run_id;
  Alcotest.(check (list string)) "it is asked about the run as it ended"
    [ Printf.sprintf
        "The check stopped.\n\n\
         Check page of group page-desk on %s (run %s) stopped, for a reason \
         that fixing the work will not mend: key in page.\n\
         It checked: site/a.css, site/index.html"
        task_id run_id
    ]
    (List.map
       (fun (request : Patchbay_panel_receipt.patchbay_panel_invocation) ->
         request.prompt)
       !asked);
  deliberate ~event_id:"ev-unheld" ~check_run:"a-run-no-one-started";
  Alcotest.(check int) "a run the record does not hold is not judged" 1
    (List.length !asked);
  match !ended with
  | [ (S.Panel_degraded, reason); (S.Panel_settled, "ship it") ] ->
      (* The text a Keeper is told has the kind of the pointer, not its id. *)
      Alcotest.(check string) "and the deliberation says what it could not read"
        "Degraded: ref_resolution_failed ref_kind=check" reason
  | ended ->
      Alcotest.failf "%d deliberations ended, or not as expected"
        (List.length ended)

(* The Keeper a cable tells of a deliberation's end is told what the
   deliberation concluded, in a field of the row: the host that published the
   end read it ([Patchbay_panel_host.emit]). The sentence stays one
   sentence, which is what a list of waiting rows shows. *)
let test_a_deliberation_end_tells_the_keeper_its_outcome () =
  with_workspace @@ fun ~base_path ~config_root:_ ~config ->
  let tell ~event_id fact ~outcome =
    let envelope : S.trigger_envelope =
      { event_id
      ; source = FC.Mod_tasks
      ; subject_key = "task-42"
      ; fact
      ; refs =
          [ { FC.kind = FC.Panel_run_ref; id = "run-1"; revision_digest = "d" }
          ]
      ; actor = None
      }
    in
    match
      Patchbay_keeper_delivery.deliver_to_keeper ~config ~now:t0 ~outcome
        ~keeper_name:"gamma" ~wake:FC.Wake_carry ~cable_id:"c-told"
        ~operator_authority:false envelope
    with
    | Patchbay_passage.Delivered _ -> ()
    | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
    | Patchbay_passage.Not_delivered _ ->
        Alcotest.failf "%s was not queued" event_id
  in
  tell ~event_id:"ev-settled" S.Panel_settled ~outcome:"ship it";
  tell ~event_id:"ev-degraded" S.Panel_degraded
    ~outcome:"Degraded: interrupted_unknown_outcome";
  let module Q = Keeper_event_queue in
  let events = told_events ~base_path "gamma" in
  let check event_id status text =
    match List.filter (fun (e : Q.patchbay_event) -> String.equal e.pe_event_id event_id) events with
    | [ { pe_outcome = Some (Q.Deliberation result); _ } ] ->
        Alcotest.(check string) "subject" "task-42" result.subject;
        Alcotest.(check bool) "status" true (result.status = status);
        Alcotest.(check (option string)) "outcome" (Some text) result.text
    | _ -> Alcotest.failf "no unique deliberation for %s" event_id
  in
  check "ev-degraded" Q.Degraded "Degraded: interrupted_unknown_outcome";
  check "ev-settled" Q.Settled "ship it"

(* A panel deliberation refusal is recorded on the passage record and does not
   hold the Task outbox head, so a later Task row for an unrelated Keeper still
   arrives. Each step is read after its block has ended, once the routing
   fiber has run. *)
let test_a_panel_refusal_does_not_stall_later_task_rows () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_raw
    (Filename.concat (Filename.concat config_root "patches")
       "panel-refusal.toml")
    (panel_text ~instructions:"Review the task." ~receiver:"alpha"
     ^ {|
[[cables]]
id = "c-watch"
from = "domain:tasks.out.task_created"
to = "keeper:watcher.in.inbox"
wake = "carry"
|});
  let outbox_head () =
    Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs
  in
  with_installed_runtime ~config (fun () ->
      publish_committed_move config
        (submitted_move ~agent_name:"worker-1" ~task_id:"task-panel-fail" ())
        ());
  Alcotest.(check bool)
    "a panel refusal is recorded as Refused on the passage record" true
    (List.exists
       (fun (line : Patchbay_passage.t) ->
         String.equal line.cable_id "c-panel"
         &&
         match line.outcome with
         | Patchbay_passage.Refused _ -> true
         | Patchbay_passage.Delivered _ | Patchbay_passage.Already_held _
         | Patchbay_passage.Not_delivered _ ->
             false)
       (passage_lines ~config));
  Alcotest.(check bool)
    "a panel refusal does not leave the Task outbox row stuck at the head"
    true
    (Option.is_none (outbox_head ()));
  with_installed_runtime ~config (fun () ->
      let (_ : string) = create_one config "after panel refusal" in
      ());
  Alcotest.(check int)
    "a later Task event for an unrelated Keeper still arrives" 1
    (List.length (queued_events ~config "watcher"));
  Alcotest.(check bool)
    "the outbox drains cleanly after the later Task event" true
    (Option.is_none (outbox_head ()))

let test_delayed_deliberation_reads_the_archived_task () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let task_id = create_one config "Check the tide" in
  let verification_id = submit_for_review config ~producer:"builder" ~task_id in
  let event = task_submitted ~event_id:"ev-delayed" ~task_id in
  let pending = ref None in
  let asked, ground = answering_ground ~fork:(fun start -> pending := Some start) () in
  let endings = ref [] in
  let emit ~patch_id:_ ~happened_at:_ ~outcome:_ (signal : S.trigger_envelope) =
    endings := (signal.subject_key, signal.fact) :: !endings;
    Ok ()
  in
  let dispatch () =
    Masc.Patchbay_panel_host.dispatch_deliberate ~ground ~config ~emit
      ~headline:"The Task was submitted." ~patch_id:"p" ~cable_id:"c"
      ~wiring:(panel_wiring ()) event
  in
  (match dispatch () with
   | Patchbay_passage.Delivered { row_id = Some _ } -> ()
   | Delivered { row_id = None } | Already_held _ | Refused _ | Not_delivered _ ->
       Alcotest.fail "the delayed request was not admitted");
  decide_task config ~task_id ~verification_id ~verdict:Masc_domain.Verdict_approved;
  (* Move the completed Task beyond the retention window before the fork runs. *)
  let backlog = Workspace_backlog.read_backlog config in
  let age (task : Masc_domain.task) =
    match task.task_status with
    | Done done_task when task.id = task_id ->
        { task with task_status = Done { done_task with completed_at = "2000-01-02T00:00:00Z" } }
    | Done _ | Todo | Claimed _ | InProgress _ | AwaitingVerification _ | Cancelled _ -> task
  in
  Workspace.write_backlog config { backlog with tasks = List.map age backlog.tasks };
  ignore (Workspace.archive_terminal_tasks config ~days:1 ());
  let archived =
    match Workspace.read_task_inspection_r config ~task_id with
    | Ok (Workspace.Inspected_task { task; location = Task_archive }) -> task
    | Ok (Inspected_task { location = Task_backlog; _ } | Task_deletion_recorded _ | Task_unobserved) ->
        Alcotest.fail "the completed Task was not archived"
    | Error detail -> Alcotest.fail detail
  in
  ignore (create_one config "Different live Task");
  (match !pending with
   | Some start -> start ()
   | None -> Alcotest.fail "no deliberation was scheduled");
  (match !asked, !endings with
   | [ request ], [ (subject, S.Panel_settled) ] ->
       Alcotest.(check string) "published about the archived Task" task_id subject;
       let lines = String.split_on_char '\n' request.prompt in
       Alcotest.(check bool) "the panel reads the original Task" true
         (List.mem (Printf.sprintf "Task %s: %s" task_id archived.title) lines);
       Alcotest.(check bool) "the panel reads its completed state" true
         (List.mem ("Status: " ^ Masc_domain.task_status_to_string archived.task_status) lines)
   | _ -> Alcotest.fail "expected one question and its settled answer");
  match dispatch () with
  | Patchbay_passage.Already_held _ -> ()
  | Delivered _ | Refused _ | Not_delivered _ ->
      Alcotest.fail "the same event must not start a second deliberation"

let test_missing_and_unreadable_task_pointers () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let module Brief = Masc.Patchbay_panel_brief in
  let task_id = create_one config "Withdrawn question" in
  let event = task_submitted ~event_id:"ev-gone" ~task_id in
  let read_cause () =
    match event.refs with
    | [] -> Alcotest.fail "missing Task pointer"
    | first :: rest ->
        match Brief.read ~config ~headline:"Review" ~event first rest with
        | Ok _ -> Alcotest.fail "an unread Task gave the panel a prompt"
        | Error { pointer; cause } ->
            Alcotest.(check string) "the exact missing Task" task_id pointer.id;
            cause
  in
  (match Workspace.delete_task_r config ~task_id with
   | Ok Workspace.Task_deleted -> ()
   | Ok (Task_already_absent | Task_delete_cleanup_failed _) -> Alcotest.fail "Task was not deleted"
   | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error));
  Alcotest.(check bool) "the Task was deleted" true (read_cause () = Brief.Record_absent);
  write_raw (Workspace_utils_paths_backend.archive_path config) "{";
  Alcotest.(check bool) "cannot inspect the archive" true
    (read_cause () = Brief.Record_unreadable)

(* Hold the actual Task outbox until a later verdict has already landed. *)
let test_a_panel_receives_only_the_rejection_named_by_the_verdict () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let module Input = Patchbay_task_input in
  let module Producer = Patchbay_producer in
  let contract : Masc_domain.task_contract =
    { completion_contract = [ "Keep the rows"; "Show \"no results\" when empty" ]
    ; required_evidence = [ "Import report" ]
    ; inspect_gate_evidence = [ "internal inspection" ]
    ; verify_gate_evidence = [ "internal verification" ] }
  in
  let reject task_id verification_id id =
    let flaws = Rejection_flaws.of_list [ { id; description = "fix " ^ id } ]
      |> Result.map_error Rejection_flaws.refusal_to_string |> Result.get_ok
    in
    decide_task config ~task_id ~verification_id
      ~verdict:(Masc_domain.Verdict_rejected { reason = "review " ^ id; flaws = Some flaws })
  in
  let plain_reason = "Check the last page.\nIt says \"pending\"." in
  let producer = "builder-a" in
  let patches = Filename.concat config_root "patches" in
  write_raw patches "temporarily unreadable rack";
  let first, second, plain =
    with_installed_runtime ~config (fun () ->
        let created =
          Workspace.add_task_with_result config ~contract ~title:"Check the import"
            ~priority:2 ~description:"Inspect the results"
          |> Result.map_error Workspace.add_task_error_to_string |> Result.get_ok
        in
        let task_id = created.Workspace.task_id in
        let first = submit_for_review config ~producer ~task_id in
        reject task_id first "missing-row";
        let second = resubmit config ~producer ~task_id in
        reject task_id second "empty-view";
        let plain = resubmit config ~producer ~task_id in
        task_moved
          (Workspace_task.commit_verdict_r config ~task_id ~verification_id:plain
             ~authority:(Masc_domain.System_llm_agent { agent_run_id = "judge-9" })
             ~evidence_reads:(`Assoc [ "reason", `String "private evaluator notes" ])
             ~verdict:(Masc_domain.Verdict_rejected { reason = plain_reason; flaws = None }) ());
        first, second, plain)
  in
  let pending = ref None in
  let asked, ground = answering_ground ~fork:(fun start -> pending := Some start) () in
  let emit ~patch_id:_ ~happened_at:_ ~outcome:_ (_ : S.trigger_envelope) = Ok () in
  let events = ref [] in
  let accept (row : Input.committed) =
    let input = row.input in
    let rejection = Input.rejection row |> Result.get_ok in
    let event =
      Producer.of_task_work ~event_id:input.event_id ~task_id:input.task_id
        ~work:input.work ~goals:(Producer.Goals_linked [])
        ~submission_verification_id:input.submission_verification_id
        ~revision_digest:input.revision_digest ~actor:input.actor
      |> Producer.envelope
    in
    events := (event, rejection) :: !events;
    if String.equal input.event_id plain then (
      let _, inconsistent =
        Input.record ~sequence:1 { input with actor = Some "another judge" } Input.empty
      in
      Alcotest.(check bool) "an inconsistent source cannot supply the reason" true
        (Result.is_error (Input.rejection inconsistent));
      match Masc.Patchbay_panel_host.dispatch_deliberate ~ground ~config ~emit
              ~headline:"Review" ?rejection ~patch_id:"p" ~cable_id:"c"
              ~wiring:(panel_wiring ()) event with
      | Patchbay_passage.Delivered { row_id = Some _ } -> ()
      | Delivered { row_id = None } | Already_held _ | Refused _ | Not_delivered _ ->
          Alcotest.fail "the plain rejection was not admitted");
    Ok ()
  in
  (match Workspace_patchbay_task_outbox.drain config ~accept with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  let review_json prompt =
    let rec review = function
      | "Task review" :: json :: _ -> Yojson.Safe.from_string json
      | _ :: tail -> review tail
      | [] -> Alcotest.fail "the question omits the review criteria"
    in
    review (String.split_on_char '\n' prompt)
  in
  let facts ((event : S.trigger_envelope), rejection) =
    let first, rest = match event.refs with
      | [] -> Alcotest.fail "no Task pointer"
      | first :: rest -> first, rest
    in
    let prompt =
      match Masc.Patchbay_panel_brief.read ~config ~headline:"Review" ~event ?rejection first rest with
      | Ok text -> text
      | Error unread -> Alcotest.fail (Masc.Patchbay_panel_brief.cause_to_string unread.cause)
    in
    review_json prompt
  in
  let find matches =
    match List.find_opt (fun (event, _) -> matches event) !events with
    | Some event -> event
    | None -> Alcotest.fail "no matching Task outbox event"
  in
  let submitted = find (fun event -> event.fact = S.Task_submitted) in
  let criteria = facts submitted in
  let open Yojson.Safe.Util in
  Alcotest.(check bool) "a submission has no reason" true (Option.is_none (snd submitted));
  Alcotest.(check (list string)) "only the two public criteria lists"
    [ "completion_contract"; "required_evidence" ]
    (List.sort String.compare (keys criteria));
  let list_field name = criteria |> member name |> to_list |> List.map to_string in
  Alcotest.(check (list string)) "completion criteria" contract.completion_contract
    (list_field "completion_contract");
  Alcotest.(check (list string)) "evidence requirements" contract.required_evidence
    (list_field "required_evidence");
  let check_verdict verification_id expected =
    let event, source = find (fun item -> item.event_id = verification_id) in
    let rejection = facts (event, source) |> member "rejection" in
    Alcotest.(check string) "the exact verification" verification_id
      (rejection |> member "verification_id" |> to_string);
    Alcotest.(check string) "the original reason" ("review " ^ expected)
      (rejection |> member "reason" |> to_string);
    let flaws = rejection |> member "flaws" |> Rejection_flaws.of_yojson
      |> Result.get_ok |> Rejection_flaws.to_list in
    Alcotest.(check (list (pair string string))) "only its own flaws"
      [ expected, "fix " ^ expected ]
      (List.map (fun (flaw : Rejection_flaws.flaw) -> flaw.id, flaw.description) flaws);
    let other = { event with subject_key = "another-task" } in
    Alcotest.(check bool) "a different subject receives no rejection" true
      (member "rejection" (facts (other, source)) = `Null);
    let _, later = find (fun item -> item.event_id = plain) in
    Alcotest.(check bool) "a later verdict cannot supply an earlier reason" true
      (facts (event, later) |> member "rejection" |> member "reason" = `Null)
  in
  check_verdict first "missing-row";
  check_verdict second "empty-view";
  (* The outbox has released the source by the time the panel starts. *)
  (match !pending with
   | Some start -> start ()
   | None -> Alcotest.fail "no deliberation was scheduled");
  match !asked with
  | [ request ] ->
      let rejection = review_json request.prompt |> member "rejection" in
      Alcotest.(check (list string)) "plain verdict has no flaws or evaluator reads"
        [ "reason"; "verification_id" ] (List.sort String.compare (keys rejection));
      Alcotest.(check string) "plain verification" plain
        (rejection |> member "verification_id" |> to_string);
      Alcotest.(check string) "the public reason survives the fork" plain_reason
        (rejection |> member "reason" |> to_string)
  | [] | _ :: _ -> Alcotest.fail "expected one deliberation"

let suites =
  [ ( "panel"
    , [ Alcotest.test_case "a cable runs one deliberation for one event"
            `Quick test_a_cable_runs_one_deliberation_for_one_event
      ; Alcotest.test_case "only the selected output crosses to a follow-up"
          `Quick test_only_public_output_crosses_an_external_cable
      ; Alcotest.test_case "a delayed panel reads the archived Task once"
          `Quick test_delayed_deliberation_reads_the_archived_task
      ; Alcotest.test_case "each verdict selects its own reason and flaws after resubmission"
          `Quick test_a_panel_receives_only_the_rejection_named_by_the_verdict
      ; Alcotest.test_case "a deleted Task and an archive read failure give different causes"
          `Quick test_missing_and_unreadable_task_pointers
      ; Alcotest.test_case "edits and receipt replay stay with one panel"
          `Quick test_panel_snapshot_and_replay
      ; Alcotest.test_case "a rejected patch keeps its signal until repaired after restart"
          `Quick test_recovery_keeps_the_end_of_a_rejected_patch
      ; Alcotest.test_case
            "a deliberation of a check run's end reads the run" `Quick
            test_a_deliberation_of_a_check_end_reads_its_run
      ; Alcotest.test_case
            "a deliberation's end tells the Keeper its outcome" `Quick
            test_a_deliberation_end_tells_the_keeper_its_outcome
      ; Alcotest.test_case
            "a panel refusal does not stall later Task rows for other Keepers"
            `Quick test_a_panel_refusal_does_not_stall_later_task_rows
      ] )
  ]

open Masc
module Step = Keeper_cleanup_step
module Status = Keeper_cleanup_status

let step =
  Alcotest.testable
    (fun ppf candidate ->
      Format.pp_print_string
        ppf
        (match candidate with
         | Step.Guest_builds -> "guest builds"
         | Step.Remote_workspace -> "remote workspace"))
    Step.equal
;;

let test_step_follows_profile_and_backend () =
  let module P = Keeper_types_profile in
  let module B = Keeper_microvm_backend in
  List.iter
    (fun (label, sandbox_profile, microvm_backend, expected) ->
      Alcotest.(check (list step))
        label
        expected
        (List.filter
           (fun candidate -> Step.applies_to candidate ~sandbox_profile ~microvm_backend)
           Step.all))
    [ "microvm on Apple Container", P.Micro_vm, Some B.Apple_container, [ Step.Guest_builds ]
    ; "microvm on microsandbox", P.Micro_vm, Some B.Microsandbox, []
    ; "microvm on nerdctl kata", P.Micro_vm, Some B.Nerdctl_kata, []
    ; "microvm with no backend", P.Micro_vm, None, []
    ; "docker", P.Docker, None, []
    ; "docker with a leftover backend", P.Docker, Some B.Apple_container, []
    ; "remote_ssh", P.Remote_ssh, None, [ Step.Remote_workspace ]
    ; ( "remote_ssh with a leftover backend"
      , P.Remote_ssh
      , Some B.Apple_container
      , [ Step.Remote_workspace ] )
    ]
;;

let builds cleaned failed = Status.Guest_builds (Status.Reclaimed { Status.cleaned; failed })

let workspace =
  Status.Remote_workspace
    (Status.Reclaimed
       { Status.removed = 3; skipped = 4; failed = 0; freed_kib = -5; available_kib = 600 })
;;

let row (t : Status.t) ~keeper wanted =
  List.find_opt
    (fun (candidate : Status.row) ->
      String.equal candidate.keeper keeper && Step.equal (Status.step candidate.attempt) wanted)
    t.rows
;;

let time = Alcotest.(option (float 0.))

let test_latest_attempt_replaces_the_row_and_keeps_the_last_success () =
  let busy = Status.Guest_builds (Status.Deferred "turn busy") in
  let t =
    Status.empty
    |> Status.record_attempt ~keeper:"polisher" ~finished_at:10. (builds 2 1)
    |> Status.record_attempt ~keeper:"polisher" ~finished_at:20. busy
    |> Status.record_attempt ~keeper:"reviewer" ~finished_at:21. workspace
    |> Status.record_attempt
         ~keeper:"fresh"
         ~finished_at:22.
         (Status.Guest_builds (Status.Failed "exit=1"))
  in
  Alcotest.(check int) "one row per Keeper and step" 3 (List.length t.rows);
  (match row t ~keeper:"polisher" Step.Guest_builds with
   | None -> Alcotest.fail "polisher row missing"
   | Some (found : Status.row) ->
     Alcotest.(check bool) "the latest attempt is the row" true (found.attempt = busy);
     Alcotest.(check (float 0.)) "with its own time" 20. found.finished_at;
     Alcotest.check time "beside the last run to the end" (Some 10.) found.reclaimed_at);
  (match row t ~keeper:"reviewer" Step.Remote_workspace with
   | None -> Alcotest.fail "reviewer row missing"
   | Some (found : Status.row) ->
     Alcotest.check time "a run to the end is its own last success" (Some 21.) found.reclaimed_at);
  match row t ~keeper:"fresh" Step.Guest_builds with
  | None -> Alcotest.fail "fresh row missing"
  | Some (found : Status.row) ->
    Alcotest.check time "a step that never ran to the end has none" None found.reclaimed_at
;;

(* One Owner of every kind a pass can meet, and two unreadable ones so their
   order shows. *)
let owners =
  [ Status.Unnamed
  ; Status.Named ("alice", Status.Excluded Status.Not_the_operators)
  ; Status.Named ("no-meta", Status.Excluded Status.Without_meta)
  ; Status.Named ("broken-a", Status.Excluded (Status.Unreadable "toml: line 3"))
  ; Status.Named ("docker", Status.Excluded Status.No_step)
  ; Status.Named ("off", Status.Excluded Status.Switched_off)
  ; Status.Named ("guest", Status.Scheduled [ Step.Guest_builds ])
  ; Status.Named ("remote", Status.Scheduled [ Step.Remote_workspace ])
  ; Status.Named ("slow", Status.Still_running [ Step.Remote_workspace ])
  ; Status.Named ("broken-b", Status.Excluded (Status.Unreadable "identity mismatch"))
  ]
;;

let conclude ~enabled owners =
  Status.conclude_pass ~started_at:30. ~enabled owners
;;

let every _ = true

let switches (pass : Status.pass) =
  List.map
    (fun ({ step; enabled; selected } : Status.step_pass) -> step, enabled, selected)
    pass.steps
;;

let accounted (pass : Status.pass) =
  pass.not_the_operators
  + pass.without_meta
  + List.length pass.unreadable
  + pass.no_step
  + pass.switched_off
  + pass.scheduled
  + List.length pass.still_running
;;

let test_pass_counts_every_owner_once () =
  let pass, _ = conclude ~enabled:every owners in
  Alcotest.(check int) "Owners looked at" 10 pass.owners;
  Alcotest.(check int) "a person's Keeper" 1 pass.not_the_operators;
  Alcotest.(check int) "the unnamed Owner and the one with no stored meta" 2 pass.without_meta;
  Alcotest.(check (list (pair string string)))
    "unreadable Keepers keep their reasons, in the order met"
    [ "broken-a", "toml: line 3"; "broken-b", "identity mismatch" ]
    (List.map (fun ({ keeper; reason } : Status.unreadable) -> keeper, reason) pass.unreadable);
  Alcotest.(check int) "no step" 1 pass.no_step;
  Alcotest.(check int) "switched off" 1 pass.switched_off;
  Alcotest.(check int) "scheduled" 2 pass.scheduled;
  Alcotest.(check (list string)) "still running" [ "slow" ] pass.still_running;
  Alcotest.(check int) "every Owner is in exactly one count" pass.owners (accounted pass);
  Alcotest.(check (list (triple step bool int)))
    "each step: its switch and the Keepers it was chosen for"
    [ Step.Guest_builds, true, 1; Step.Remote_workspace, true, 2 ]
    (switches pass);
  let nobody, _ = conclude ~enabled:every [] in
  Alcotest.(check (pair int int)) "a pass over no Owner" (0, 0) (nobody.owners, accounted nobody)
;;

let test_pass_reports_each_switch () =
  let pass, _ =
    conclude
      ~enabled:(Step.equal Step.Guest_builds)
      [ Status.Named ("off", Status.Excluded Status.Switched_off) ]
  in
  Alcotest.(check (list (triple step bool int)))
    "a switched-off step stays in the summary"
    [ Step.Guest_builds, true, 0; Step.Remote_workspace, false, 0 ]
    (switches pass)
;;

let test_pass_keeps_only_the_rows_it_chose () =
  let before =
    Status.empty
    |> Status.record_attempt ~keeper:"guest" ~finished_at:10. (builds 0 0)
    |> Status.record_attempt ~keeper:"slow" ~finished_at:11. workspace
       (* This pass chose another step for [remote]. *)
    |> Status.record_attempt ~keeper:"remote" ~finished_at:12. (builds 1 0)
       (* The pass did not meet [left]. *)
    |> Status.record_attempt ~keeper:"left" ~finished_at:13. workspace
    |> Status.record_attempt ~keeper:"off" ~finished_at:14. workspace
  in
  let pass, record = conclude ~enabled:every owners in
  let after = record ~is_running:every before in
  Alcotest.(check bool) "the pass is recorded" true (after.pass = Some pass);
  Alcotest.(check (list (pair string step)))
    "only a Keeper and step the pass chose keeps its row"
    [ "guest", Step.Guest_builds; "slow", Step.Remote_workspace ]
    (List.sort
       compare
       (List.map (fun (found : Status.row) -> found.keeper, Status.step found.attempt) after.rows))
;;

(* The published list says who is still running, not who was when the pass
   met them. *)
let test_an_attempt_that_ended_leaves_the_list () =
  let two =
    [ Status.Named ("slow", Status.Still_running [ Step.Remote_workspace ])
    ; Status.Named ("slower", Status.Still_running [ Step.Remote_workspace ])
    ]
  in
  let pass, record = conclude ~enabled:every two in
  let waiting (t : Status.t) =
    Option.map (fun (found : Status.pass) -> found.still_running) t.pass
  in
  let names = Alcotest.(option (list string)) in
  Alcotest.(check (list string)) "the pass met both" [ "slow"; "slower" ] pass.still_running;
  Alcotest.check names "one ended before the pass was recorded" (Some [ "slower" ])
    (waiting (record ~is_running:(String.equal "slower") Status.empty));
  Alcotest.check names "one ended after it" (Some [ "slower" ])
    (waiting (Status.attempt_ended ~keeper:"slow" (record ~is_running:every Status.empty)))
;;

let json = Alcotest.testable (Yojson.Safe.pretty_print ~std:true) Yojson.Safe.equal

(* A pass and one row of every outcome. *)
let published =
  let pass, _ = conclude ~enabled:every owners in
  { Status.pass = Some pass
  ; rows =
      [ { Status.keeper = "a"; attempt = builds 2 1; finished_at = 10.5; reclaimed_at = Some 10.5 }
      ; { Status.keeper = "b"
        ; attempt = Status.Guest_builds (Status.Deferred "turn busy")
        ; finished_at = 11.
        ; reclaimed_at = Some 3.
        }
      ; { Status.keeper = "c"
        ; attempt = Status.Guest_builds Status.Not_running
        ; finished_at = 12.
        ; reclaimed_at = None
        }
      ; { Status.keeper = "d"; attempt = workspace; finished_at = 14.; reclaimed_at = Some 14. }
      ; { Status.keeper = "e"
        ; attempt = Status.Remote_workspace (Status.Failed "exit=1: traceback")
        ; finished_at = 15.
        ; reclaimed_at = None
        }
      ]
  }
;;

(* What [Query.keeperCleanup] answers for it: the rows that ask for a look
   first, and a count only where the step takes one. *)
let test_the_query_answers_the_published_value () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Status.Published.change (fun (_ : Status.t) -> published);
  Eio.Switch.on_release sw (fun () -> Status.Published.change (fun (_ : Status.t) -> Status.empty));
  let config = Workspace.default_config (Filename.temp_dir "keeper-cleanup-query" "") in
  let answer =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false
      ~query:
        {|{ keeperCleanup {
              pass {
                startedAt owners scheduled
                stillRunning unreadable { keeper reason } steps { step enabled selected }
              }
              results {
                keeper step outcome reason needsLook removed notRemoved kept
                freedBytes availableBytes finishedAt reclaimedAt
              }
            } }|}
      ()
  in
  Alcotest.check
    json
    "the published value"
    (Yojson.Safe.from_string
       {|{ "data": { "keeperCleanup": {
  "pass": {
    "startedAt": 30.0,
    "owners": 10,
    "scheduled": 2,
    "stillRunning": [ "slow" ],
    "unreadable": [
      { "keeper": "broken-a", "reason": "toml: line 3" },
      { "keeper": "broken-b", "reason": "identity mismatch" }
    ],
    "steps": [
      { "step": "GUEST_BUILDS", "enabled": true, "selected": 1 },
      { "step": "REMOTE_WORKSPACE", "enabled": true, "selected": 2 }
    ]
  },
  "results": [
    { "keeper": "a", "step": "GUEST_BUILDS", "outcome": "RECLAIMED", "reason": null,
      "needsLook": true, "removed": 2, "notRemoved": 1, "kept": null, "freedBytes": null,
      "availableBytes": null, "finishedAt": 10.5, "reclaimedAt": 10.5 },
    { "keeper": "e", "step": "REMOTE_WORKSPACE", "outcome": "FAILED",
      "reason": "exit=1: traceback", "needsLook": true, "removed": null, "notRemoved": null,
      "kept": null, "freedBytes": null, "availableBytes": null, "finishedAt": 15.0,
      "reclaimedAt": null },
    { "keeper": "b", "step": "GUEST_BUILDS", "outcome": "DEFERRED", "reason": "turn busy",
      "needsLook": false, "removed": null, "notRemoved": null, "kept": null,
      "freedBytes": null, "availableBytes": null, "finishedAt": 11.0, "reclaimedAt": 3.0 },
    { "keeper": "c", "step": "GUEST_BUILDS", "outcome": "NOT_RUNNING", "reason": null,
      "needsLook": false, "removed": null, "notRemoved": null, "kept": null,
      "freedBytes": null, "availableBytes": null, "finishedAt": 12.0, "reclaimedAt": null },
    { "keeper": "d", "step": "REMOTE_WORKSPACE", "outcome": "RECLAIMED", "reason": null,
      "needsLook": false, "removed": 3, "notRemoved": 0, "kept": 4, "freedBytes": "-5120",
      "availableBytes": "614400", "finishedAt": 14.0, "reclaimedAt": 14.0 }
  ]
} } }|})
    (Yojson.Safe.from_string answer.body)
;;

let test_needs_look () =
  List.iter
    (fun (label, attempt, expected) ->
      Alcotest.(check bool) label expected (Status.needs_look attempt))
    [ "a guest step that failed"
    , Status.Guest_builds (Status.Failed "exit=1")
    , true
    ; ( "a workspace step that failed"
      , Status.Remote_workspace (Status.Failed "ssh: timeout")
      , true )
    ; "builds it could not clean", builds 2 1, true
    ; ( "entries it could not remove"
      , Status.Remote_workspace
          (Status.Reclaimed
             { Status.removed = 3; skipped = 4; failed = 2; freed_kib = 0; available_kib = 600 })
      , true )
    ; "a guest run that left nothing", builds 2 0, false
    ; "a guest run that found nothing", builds 0 0, false
    ; "a workspace run that left nothing", workspace, false
    ; "a busy Keeper", Status.Guest_builds (Status.Deferred "turn busy"), false
    ; "a stopped guest", Status.Guest_builds Status.Not_running, false
    ; "a busy endpoint", Status.Remote_workspace (Status.Deferred "busy"), false
    ; "a stopped endpoint", Status.Remote_workspace Status.Not_running, false
    ]
;;

let () =
  Alcotest.run
    "Keeper cleanup steps and results"
    [ ( "steps"
      , [ Alcotest.test_case
            "A step follows the declared profile and backend"
            `Quick
            test_step_follows_profile_and_backend
        ] )
    ; ( "results"
      , [ Alcotest.test_case
            "The latest attempt replaces the row and keeps the last success"
            `Quick
            test_latest_attempt_replaces_the_row_and_keeps_the_last_success
        ; Alcotest.test_case
            "A pass counts every Owner once"
            `Quick
            test_pass_counts_every_owner_once
        ; Alcotest.test_case "A pass reports each switch" `Quick test_pass_reports_each_switch
        ; Alcotest.test_case
            "A pass keeps only the rows it chose"
            `Quick
            test_pass_keeps_only_the_rows_it_chose
        ; Alcotest.test_case
            "An attempt that ended leaves the list"
            `Quick
            test_an_attempt_that_ended_leaves_the_list
        ; Alcotest.test_case "Which attempts ask for a look" `Quick test_needs_look
        ] )
    ; ( "query"
      , [ Alcotest.test_case
            "The query answers the published value"
            `Quick
            test_the_query_answers_the_published_value
        ] )
    ]
;;

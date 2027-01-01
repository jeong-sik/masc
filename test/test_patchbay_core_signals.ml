open Test_patchbay_core_fixture

let test_signal_allows_group_feedback_cycle () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let cables =
    [
      make_cable ~id:"submit"
        ~from_owner:(Patchbay_first_class.Mod_group builders)
        ~from_port:Patchbay_first_class.Out_task_submitted
        ~to_target:(Patchbay_first_class.Mod_group reviewers)
        ~to_port:Patchbay_first_class.In_group_dispatch_one
        ~filter:(Patchbay_signal.Filter_has_ref Patchbay_first_class.Task_ref) ();
      make_cable ~id:"reject"
        ~from_owner:(Patchbay_first_class.Mod_group reviewers)
        ~from_port:Patchbay_first_class.Out_verdict_rejected
        ~to_target:(Patchbay_first_class.Mod_group builders)
        ~to_port:Patchbay_first_class.In_group_route_owner
        ~filter:
          (Patchbay_signal.Filter_verdict Patchbay_signal.Verdict_rejected) ();
    ]
  in
  match Patchbay_producer.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables with
  | Ok () -> ()
  | Error errs ->
      let msg =
        errs |> List.map Patchbay_signal.validation_error_to_string
        |> String.concat "; "
      in
      Alcotest.failf "expected feedback cycle to be allowed, got: %s" msg

let test_signal_rejects_utility_combinational_cycle () =
  let utilities : (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list =
    [
      (must_id "u1", `Gate Patchbay_signal.Gate_approval_clear);
      (must_id "u2", `Gate Patchbay_signal.Gate_approval_clear);
    ]
  in
  let cables =
    [
      make_cable ~id:"c1"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "u1"))
        ~from_port:Patchbay_first_class.Out_utility_fire
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "u2"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
      make_cable ~id:"c2"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "u2"))
        ~from_port:Patchbay_first_class.Out_utility_fire
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "u1"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
    ]
  in
  match Patchbay_producer.validate_graph ~patch_id:"p" ~utilities ~walks:[] ~cables with
  | Ok () -> Alcotest.fail "expected combinational cycle to be rejected"
  | Error errs ->
      let has_cycle =
        List.exists
          (function
            | Patchbay_signal.Turnless_cycle
                (Patchbay_first_class.Combinational_utility_cycle
                  {
                    patch_ids = [ "p" ];
                    path = [ "utility:u1"; "utility:u2"; "utility:u1" ];
                  }) ->
                true
            | _ -> false)
          errs
      in
      Alcotest.(check bool) "exact cycle path reported" true has_cycle

let test_signal_rejects_bad_branches_quorum_and_refs () =
  let planners = must_id "planners" in
  let utilities : (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list =
    [
      (must_id "sw", `Switch [ ("ok", Patchbay_signal.Filter_any) ]);
    ]
  in
  let cables =
    [
      make_cable ~id:"bad-branch"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "sw"))
        ~from_port:(Patchbay_first_class.Out_switch_branch "nope")
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox ();
      make_cable ~id:"bad-quorum"
        ~from_owner:Patchbay_first_class.Mod_tasks
        ~from_port:Patchbay_first_class.Out_task_submitted
        ~to_target:(Patchbay_first_class.Mod_group planners)
        ~to_port:(Patchbay_first_class.In_group_quorum 0) ();
      make_cable ~id:"bad-ref"
        ~from_owner:
          (Patchbay_first_class.Mod_addon
             { run_id = "run1"; installation_id = "wkbl" })
        ~from_port:(Patchbay_first_class.Out_addon_output "boxscore")
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox
        ~filter:(Patchbay_signal.Filter_has_ref Patchbay_first_class.Task_ref) ();
    ]
  in
  match Patchbay_producer.validate_graph ~patch_id:"p" ~utilities ~walks:[] ~cables with
  | Ok () -> Alcotest.fail "expected validation errors"
  | Error errs ->
      let exists_err pred = List.exists pred errs in
      Alcotest.(check bool)
        "undeclared switch branch" true
        (exists_err (function
          | Patchbay_signal.Invalid_jack
              {
                cable_id = "bad-branch";
                error = Patchbay_first_class.Undeclared_switch_branch { branch = "nope"; _ };
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "invalid quorum" true
        (exists_err (function
          | Patchbay_signal.Invalid_jack
              {
                cable_id = "bad-quorum";
                error = Patchbay_first_class.Invalid_quorum { required = 0 };
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "filter ref never produced" true
        (exists_err (function
          | Patchbay_signal.Filter_ref_never_produced
              { cable_id = "bad-ref"; required = Patchbay_first_class.Task_ref; _ }
            ->
              true
          | _ -> false))

let test_signal_rejects_a_filter_ref_the_source_never_produces () =
  List.iter (fun raw ->
    Alcotest.(check bool) "a group filter requires a valid slug" true
      (Result.is_error (Patchbay_toml.parse_filter raw)))
    ["group_goals:"; "group_goals:two words"; "group_goals:one,two"];
  let accepts from filter =
    Result.is_ok (Patchbay_toml.parse_toml ~id:"receive"
      (Printf.sprintf {|[patch]
name = "Receive"
[[cables]]
id = "selected"
from = "%s"
to = "keeper:lead.in.inbox"
when = "%s"
|} from filter)) in
  Alcotest.(check bool) "the all port of a Goal producer is eligible" true
    (accepts "domain:goals.out.all" "group_goals:team");
  Alcotest.(check bool) "the same port on a Board has no Goal pointer" false
    (accepts "domain:board.out.all" "group_goals:team");
  Alcotest.(check bool) "the previously valid port contract still reads" true
    (accepts "keeper:alice.out.turn_closed" "goal:existing");
  let cables =
    [
      make_cable ~id:"bad-ref"
        ~from_owner:
          (Patchbay_first_class.Mod_addon
             { run_id = "run1"; installation_id = "wkbl" })
        ~from_port:(Patchbay_first_class.Out_addon_output "boxscore")
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox
        ~filter:(Patchbay_signal.Filter_has_ref Patchbay_first_class.Task_ref) ();
      make_cable ~id:"bad-group"
        ~from_owner:(Patchbay_first_class.Mod_keeper "alice")
        ~from_port:Patchbay_first_class.Out_turn_closed
        ~to_target:(Patchbay_first_class.Mod_keeper "bob")
        ~to_port:Patchbay_first_class.In_keeper_inbox
        ~filter:(Patchbay_signal.Filter_group_goals (must_id "team")) ();
    ]
  in
  match Patchbay_producer.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables with
  | Ok () -> Alcotest.fail "expected validation errors"
  | Error errs ->
      Alcotest.(check bool)
        "filter ref never produced" true
        (List.exists
           (function
             | Patchbay_signal.Filter_ref_never_produced
                 { cable_id = "bad-ref"; required = Patchbay_first_class.Task_ref; _ }
               ->
                 true
             | _ -> false)
           errs);
      Alcotest.(check bool) "a group selector also requires Goal references" true
        (List.exists (function
           | Patchbay_signal.Filter_ref_never_produced
               { cable_id = "bad-group"; required = Patchbay_first_class.Goal_ref; _ } -> true
           | _ -> false) errs)

(* An add-on's exact request can hold a quiz's answer key. Only the cable drawn
   from that request's own jack hears it: neither [out.all] nor the announced
   output of the same name does. *)
let test_an_exact_request_is_heard_on_its_own_jack_alone () =
  let addon =
    Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "quiz" }
  in
  let fact = Patchbay_signal.Addon_exact_requested { output_id = "grade" } in
  List.iter
    (fun (label, port, heard) ->
      Alcotest.(check bool) label heard
        (Patchbay_signal.out_port_matches_fact port fact))
    [
      ("its own jack", Patchbay_first_class.Out_addon_exact "grade", true);
      ("another exact output", Patchbay_first_class.Out_addon_exact "author", false);
      ("the announced output", Patchbay_first_class.Out_addon_output "grade", false);
      ("out.all", Patchbay_first_class.Out_all, false);
    ];
  let saved from_port =
    Patchbay_producer.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[]
      ~cables:
        [
          make_cable ~id:"ask" ~from_owner:addon ~from_port
            ~to_target:(Patchbay_first_class.Mod_keeper "alice")
            ~to_port:Patchbay_first_class.In_keeper_inbox
            ~filter:
              (Patchbay_signal.Filter_has_ref
                 Patchbay_first_class.Exact_request_ref)
            ();
        ]
  in
  Alcotest.(check bool) "its own jack brings the request's pointer" true
    (Result.is_ok (saved (Patchbay_first_class.Out_addon_exact "grade")));
  match saved Patchbay_first_class.Out_all with
  | Ok () -> Alcotest.fail "out.all waits for a pointer it never brings"
  | Error errors ->
      Alcotest.(check bool) "out.all never brings the request's pointer" true
        (List.exists
           (function
             | Patchbay_signal.Filter_ref_never_produced
                 { required = Patchbay_first_class.Exact_request_ref; _ } ->
                 true
             | _ -> false)
           errors)

let test_signal_tool_and_bidirectional_addon_jacks () =
  let reviewers = must_id "reviewers" in
  let tool = Patchbay_first_class.Mod_tool "masc_transition" in
  let wkbl =
    Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "wkbl" }
  in
  let pub =
    Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "pub" }
  in
  Alcotest.(check string)
    "tool addr string" "tool:masc_transition"
    (Patchbay_first_class.module_addr_to_string tool);
  Alcotest.(check bool)
    "tool addr equality" true
    (Patchbay_first_class.equal_module_addr tool
       (Patchbay_first_class.Mod_tool "masc_transition"));
  Alcotest.(check bool)
    "tool addr inequality" false
    (Patchbay_first_class.equal_module_addr tool
       (Patchbay_first_class.Mod_keeper "masc_transition"));
  Alcotest.(check string)
    "out tool called" "called"
    (Patchbay_first_class.out_port_to_string Patchbay_first_class.Out_tool_called);
  Alcotest.(check string)
    "out tool succeeded" "succeeded"
    (Patchbay_first_class.out_port_to_string Patchbay_first_class.Out_tool_succeeded);
  Alcotest.(check string)
    "out tool failed" "failed"
    (Patchbay_first_class.out_port_to_string Patchbay_first_class.Out_tool_failed);
  Alcotest.(check string)
    "out addon action_completed" "action_completed:publish_card"
    (Patchbay_first_class.out_port_to_string
       (Patchbay_first_class.Out_addon_action_completed "publish_card"));
  Alcotest.(check bool)
    "addon output 'all' distinct from Out_all" false
    (Patchbay_first_class.equal_out_port
       (Patchbay_first_class.Out_addon_output "all")
       Patchbay_first_class.Out_all);
  Alcotest.(check bool)
    "addon output distinct from action_completed" false
    (Patchbay_first_class.equal_out_port
       (Patchbay_first_class.Out_addon_output "action_completed:x")
       (Patchbay_first_class.Out_addon_action_completed "x"));
  Alcotest.(check string)
    "in addon refresh" "refresh"
    (Patchbay_first_class.in_port_to_string Patchbay_first_class.In_addon_refresh);
  Alcotest.(check string)
    "in addon act" "act:publish_card"
    (Patchbay_first_class.in_port_to_string
       (Patchbay_first_class.In_addon_act "publish_card"));
  Alcotest.(check bool)
    "equal In_addon_act" true
    (Patchbay_first_class.equal_in_port
       (Patchbay_first_class.In_addon_act "publish_card")
       (Patchbay_first_class.In_addon_act "publish_card"));
  let expected_ref_count = List.length Patchbay_first_class.all_payload_ref_kinds in
  List.iter
    (fun port ->
      Alcotest.(check int)
        ("produced_ref_kinds for " ^ Patchbay_first_class.out_port_to_string port)
        expected_ref_count
        (List.length (Patchbay_first_class.produced_ref_kinds port)))
    [
      Patchbay_first_class.Out_tool_called;
      Patchbay_first_class.Out_tool_succeeded;
      Patchbay_first_class.Out_tool_failed;
      Patchbay_first_class.Out_addon_action_completed "publish_card";
    ];
  List.iter
    (fun port ->
      Alcotest.(check bool)
        ("no required ref for " ^ Patchbay_first_class.in_port_to_string port)
        true
        (match Patchbay_first_class.required_refs_of_in_port port with
        | Patchbay_first_class.Req_any -> true
        | Patchbay_first_class.Req_all_of _ | Patchbay_first_class.Req_at_least_one_of _ -> false))
    [
      Patchbay_first_class.In_addon_refresh;
      Patchbay_first_class.In_addon_act "publish_card";
    ];
  let mk_env source fact : Patchbay_signal.trigger_envelope =
    {
      event_id = "ev";
      source;
      subject_key = "s1";
      fact;
      refs = [];
      actor = None;
    }
  in
  let f_called = Patchbay_signal.Tool_called { tool_name = "masc_transition" } in
  let f_ok = Patchbay_signal.Tool_succeeded { tool_name = "masc_transition" } in
  let f_fail = Patchbay_signal.Tool_failed { tool_name = "masc_transition" } in
  let f_act =
    Patchbay_signal.Addon_action_completed { action_id = "publish_card" }
  in
  Alcotest.(check bool)
    "Out_tool_called matches Tool_called" true
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_tool_called
       f_called);
  Alcotest.(check bool)
    "Out_tool_called rejects Tool_succeeded" false
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_tool_called f_ok);
  Alcotest.(check bool)
    "Out_tool_succeeded matches Tool_succeeded" true
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_tool_succeeded
       f_ok);
  Alcotest.(check bool)
    "Out_tool_failed matches Tool_failed" true
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_tool_failed f_fail);
  Alcotest.(check bool)
    "Out_addon_action_completed matches same id" true
    (Patchbay_signal.out_port_matches_fact
       (Patchbay_first_class.Out_addon_action_completed "publish_card")
       f_act);
  Alcotest.(check bool)
    "Out_addon_action_completed rejects other id" false
    (Patchbay_signal.out_port_matches_fact
       (Patchbay_first_class.Out_addon_action_completed "other")
       f_act);
  Alcotest.(check bool)
    "Out_all matches Tool_succeeded" true
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_all f_ok);
  (* A guest's message and its answer leave their Keeper on the guest path
     alone. *)
  List.iter
    (fun (label, jack, fact) ->
      Alcotest.(check (pair bool bool))
        (label ^ " is heard on its own jack and not on Out_all")
        (true, false)
        ( Patchbay_signal.out_port_matches_fact jack fact,
          Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_all fact ))
    [
      ( "a guest's message",
        Patchbay_first_class.Out_connector_message,
        Patchbay_signal.Connector_message Guest );
      ( "an answer to a guest",
        Patchbay_first_class.Out_connector_answer { review = None },
        Patchbay_signal.Connector_answer Guest );
      ( "an answer to a guest that a walk reviews",
        Patchbay_first_class.Out_connector_answer
          { review = Some (Result.get_ok (Patchbay_first_class.validate_slug "check")) },
        Patchbay_signal.Connector_answer Guest );
      ( "a tool call that a judge reads",
        Patchbay_first_class.Out_tool_input
          { judge = Some (Result.get_ok (Patchbay_first_class.validate_slug "check")) },
        Patchbay_signal.Tool_input { tool_name = "Execute"; does = Runs_code } );
    ];
  let tool_filter = Patchbay_signal.Filter_tool_name "masc_transition" in
  Alcotest.(check bool)
    "Filter_tool_name matches Tool_called" true
    (Patchbay_signal.filter_matches_envelope tool_filter (mk_env tool f_called));
  Alcotest.(check bool)
    "Filter_tool_name matches Tool_succeeded" true
    (Patchbay_signal.filter_matches_envelope tool_filter (mk_env tool f_ok));
  Alcotest.(check bool)
    "Filter_tool_name matches Tool_failed" true
    (Patchbay_signal.filter_matches_envelope tool_filter (mk_env tool f_fail));
  Alcotest.(check bool)
    "Filter_tool_name rejects Addon_action_completed" false
    (Patchbay_signal.filter_matches_envelope tool_filter (mk_env pub f_act));
  Alcotest.(check bool)
    "Filter_tool_name rejects different tool" false
    (Patchbay_signal.filter_matches_envelope
       (Patchbay_signal.Filter_tool_name "other_tool")
       (mk_env tool f_ok));
  (* An add-on whose completed action runs the same action again passes no
     Keeper turn: the cycle is refused. *)
  let turnless_addon_cables =
    [
      make_cable ~id:"addon-back-to-addon" ~from_owner:pub
        ~from_port:(Patchbay_first_class.Out_addon_action_completed "publish_card")
        ~to_target:pub
        ~to_port:(Patchbay_first_class.In_addon_act "publish_card") ();
    ]
  in
  (match
     Patchbay_producer.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables:turnless_addon_cables
   with
  | Ok () -> Alcotest.fail "expected turnless addon -> addon cycle to fail"
  | Error errs ->
      Alcotest.(check bool)
        "reports Turnless_async_cycle" true
        (List.exists
           (function
             | Patchbay_signal.Turnless_cycle (Patchbay_first_class.Turnless_async_cycle _) ->
                 true
             | _ -> false)
           errs));
  (* Valid graph: addon -> group -> addon passes a group's turn *)
  let valid_cables =
    [
      make_cable ~id:"tool-refresh" ~from_owner:tool
        ~from_port:Patchbay_first_class.Out_tool_succeeded ~to_target:wkbl
        ~to_port:Patchbay_first_class.In_addon_refresh ~filter:tool_filter ();
      make_cable ~id:"tool-failed-all" ~from_owner:tool
        ~from_port:Patchbay_first_class.Out_tool_failed
        ~to_target:(Patchbay_first_class.Mod_group reviewers)
        ~to_port:Patchbay_first_class.In_group_dispatch_one ();
      make_cable ~id:"addon-to-group" ~from_owner:pub
        ~from_port:(Patchbay_first_class.Out_addon_action_completed "publish_card")
        ~to_target:(Patchbay_first_class.Mod_group reviewers)
        ~to_port:Patchbay_first_class.In_group_dispatch_one ();
      make_cable ~id:"group-back-to-addon"
        ~from_owner:(Patchbay_first_class.Mod_group reviewers)
        ~from_port:Patchbay_first_class.Out_turn_closed ~to_target:pub
        ~to_port:(Patchbay_first_class.In_addon_act "publish_card") ();
    ]
  in
  (match Patchbay_producer.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables:valid_cables with
  | Ok () -> ()
  | Error errs ->
      let msg =
        errs |> List.map Patchbay_signal.validation_error_to_string
        |> String.concat "; "
      in
      Alcotest.failf "expected addon -> group -> addon cycle valid, got: %s" msg);
  (* Invalid cases: blank tool, bad tool out port, tool as target, blank addon action_id, bad addon in port *)
  let invalid_cables =
    [
      make_cable ~id:"blank-tool"
        ~from_owner:(Patchbay_first_class.Mod_tool "  ")
        ~from_port:Patchbay_first_class.Out_tool_called ~to_target:wkbl
        ~to_port:Patchbay_first_class.In_addon_refresh ();
      make_cable ~id:"bad-tool-out" ~from_owner:tool
        ~from_port:Patchbay_first_class.Out_task_submitted ~to_target:wkbl
        ~to_port:Patchbay_first_class.In_addon_refresh ();
      make_cable ~id:"tool-as-target"
        ~from_owner:Patchbay_first_class.Mod_tasks
        ~from_port:Patchbay_first_class.Out_task_submitted ~to_target:tool
        ~to_port:Patchbay_first_class.In_addon_refresh ();
      make_cable ~id:"blank-addon-act-in" ~from_owner:tool
        ~from_port:Patchbay_first_class.Out_tool_succeeded ~to_target:pub
        ~to_port:(Patchbay_first_class.In_addon_act " ") ();
      make_cable ~id:"blank-addon-act-out" ~from_owner:pub
        ~from_port:(Patchbay_first_class.Out_addon_action_completed "")
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox ();
      make_cable ~id:"bad-addon-in" ~from_owner:tool
        ~from_port:Patchbay_first_class.Out_tool_succeeded ~to_target:pub
        ~to_port:Patchbay_first_class.In_keeper_inbox ();
      make_cable ~id:"reserved-addon-all" ~from_owner:pub
        ~from_port:(Patchbay_first_class.Out_addon_output "all")
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox ();
      make_cable ~id:"reserved-addon-act" ~from_owner:pub
        ~from_port:(Patchbay_first_class.Out_addon_output "action_completed:x")
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox ();
      make_cable ~id:"bad-domain-port"
        ~from_owner:Patchbay_first_class.Mod_tasks
        ~from_port:Patchbay_first_class.Out_verdict_approved
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox ();
      make_cable ~id:"conflicting-tool-filter" ~from_owner:tool
        ~from_port:Patchbay_first_class.Out_tool_succeeded ~to_target:wkbl
        ~to_port:Patchbay_first_class.In_addon_refresh
        ~filter:(Patchbay_signal.Filter_tool_name "other_tool") ();
    ]
  in
  (match Patchbay_producer.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables:invalid_cables with
  | Ok () -> Alcotest.fail "expected invalid tool/addon cables to fail"
  | Error errs ->
      let has pred = List.exists pred errs in
      Alcotest.(check bool)
        "blank tool rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "blank-tool"
              ; error = Patchbay_first_class.Empty_identifier _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "bad tool out rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "bad-tool-out"
              ; error = Patchbay_first_class.Incompatible_module_port _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "tool as target rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "tool-as-target"
              ; error = Patchbay_first_class.Incompatible_module_port _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "blank addon act in rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "blank-addon-act-in"
              ; error = Patchbay_first_class.Empty_identifier _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "blank addon act out rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "blank-addon-act-out"
              ; error = Patchbay_first_class.Empty_identifier _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "bad addon in rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "bad-addon-in"
              ; error = Patchbay_first_class.Incompatible_module_port _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "reserved addon output 'all' rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "reserved-addon-all"
              ; error = Patchbay_first_class.Incompatible_module_port _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "reserved addon output 'action_completed:*' rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "reserved-addon-act"
              ; error = Patchbay_first_class.Incompatible_module_port _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "domain:tasks rejects verdict_approved" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "bad-domain-port"
              ; error = Patchbay_first_class.Incompatible_module_port _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "conflicting tool filter rejected" true
        (has (function
          | Patchbay_signal.Conflicting_tool_filter
              {
                cable_id = "conflicting-tool-filter";
                source_tool = "masc_transition";
                filter_tool = "other_tool";
              } ->
              true
          | _ -> false)));
  (* Goal-scoped filters on Task submission and verdict *)
  let goal_cables =
    [
      make_cable ~id:"task-goal"
        ~from_owner:Patchbay_first_class.Mod_tasks
        ~from_port:Patchbay_first_class.Out_task_submitted
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox
        ~filter:(Patchbay_signal.Filter_goal_id "g-1") ();
      make_cable ~id:"verdict-goal"
        ~from_owner:Patchbay_first_class.Mod_verifier
        ~from_port:Patchbay_first_class.Out_verdict_approved
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox
        ~filter:(Patchbay_signal.Filter_goal_id "g-1") ();
    ]
  in
  (match Patchbay_producer.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables:goal_cables with
  | Ok () -> ()
  | Error errs ->
      Alcotest.failf "expected goal-scoped cables valid, got: %s"
        (errs |> List.map Patchbay_signal.validation_error_to_string
       |> String.concat "; "));
  (* Length-prefixed revision digest avoids ':', '@', '|' delimiter collisions *)
  let d_a =
    Patchbay_signal.envelope_revision_digest
      {
        (mk_env tool f_ok) with
        refs =
          [
            {
              kind = Patchbay_first_class.Task_ref;
              id = "a@b";
              revision_digest = "c";
            };
          ];
      }
  in
  let d_b =
    Patchbay_signal.envelope_revision_digest
      {
        (mk_env tool f_ok) with
        refs =
          [
            {
              kind = Patchbay_first_class.Task_ref;
              id = "a";
              revision_digest = "b@c";
            };
          ];
      }
  in
  Alcotest.(check bool)
    "digest distinguishes '@' boundary" false (String.equal d_a d_b);
  let d_single_pipe =
    Patchbay_signal.envelope_revision_digest
      {
        (mk_env tool f_ok) with
        refs =
          [
            {
              kind = Patchbay_first_class.Task_ref;
              id = "x";
              revision_digest = "1|task:1:y@1:2";
            };
          ];
      }
  in
  let d_two_refs =
    Patchbay_signal.envelope_revision_digest
      {
        (mk_env tool f_ok) with
        refs =
          [
            { kind = Patchbay_first_class.Task_ref; id = "x"; revision_digest = "1" };
            { kind = Patchbay_first_class.Task_ref; id = "y"; revision_digest = "2" };
          ];
      }
  in
  Alcotest.(check bool)
    "digest distinguishes '|' boundary" false
    (String.equal d_single_pipe d_two_refs)

let test_signal_union_tarjan_scc () =
  let a = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "a" } in
  let b = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "b" } in
  let c = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "c" } in
  let grp = must_id "g" in
  let union entries =
    Patchbay_first_class.validate_turnless_cycles
      (List.map
         (fun (patch_id, cables) -> Patchbay_signal.patch_edges ~patch_id cables)
         entries)
  in
  (* 1. 2-patch turnless cycle: p1: a -> b, p2: b -> a *)
  let p1_ab =
    ( "p1",
      [
        make_cable ~id:"ab" ~from_owner:a
          ~from_port:(Patchbay_first_class.Out_addon_output "x") ~to_target:b
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
  let p2_ba =
    ( "p2",
      [
        make_cable ~id:"ba" ~from_owner:b
          ~from_port:(Patchbay_first_class.Out_addon_output "y") ~to_target:a
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
  (match union [ p2_ba; p1_ab ] with
  | Ok () -> Alcotest.fail "expected 2-patch turnless cycle to fail"
  | Error [ (Patchbay_first_class.Turnless_async_cycle { patch_ids; path } as cyc) ] ->
      Alcotest.(check (list string))
        "2-patch sorted patch_ids" [ "p1"; "p2" ] patch_ids;
      Alcotest.(check (list string))
        "2-patch deterministic witness path"
        [ "addon:r/a"; "addon:r/b"; "addon:r/a" ]
        path;
      let msg = Patchbay_first_class.cycle_error_to_string cyc in
      Alcotest.(check bool)
        "message names peer 'p1'" true
        (let sub = "'p1'" in
         let sl = String.length sub and ml = String.length msg in
         let rec f i =
           if i > ml - sl then false
           else if String.equal (String.sub msg i sl) sub then true
           else f (i + 1)
         in
         ml >= sl && f 0)
  | Error other ->
      Alcotest.failf "expected 1 cycle, got %d" (List.length other));
  (* 2. 3-patch cycle: p1: a -> b, p2: b -> c, p3: c -> a *)
  let p2_3 =
    ( "p2",
      [
        make_cable ~id:"bc" ~from_owner:b
          ~from_port:(Patchbay_first_class.Out_addon_output "y") ~to_target:c
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
  let p3_3 =
    ( "p3",
      [
        make_cable ~id:"ca" ~from_owner:c
          ~from_port:(Patchbay_first_class.Out_addon_output "z") ~to_target:a
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
  (match union [ p1_ab; p2_3; p3_3 ] with
  | Ok () -> Alcotest.fail "expected 3-patch cycle to fail"
  | Error [ Patchbay_first_class.Turnless_async_cycle { patch_ids; path } ] ->
      Alcotest.(check (list string))
        "3-patch sorted patch_ids" [ "p1"; "p2"; "p3" ] patch_ids;
      Alcotest.(check (list string))
        "3-patch witness path"
        [ "addon:r/a"; "addon:r/b"; "addon:r/c"; "addon:r/a" ]
        path
  | Error other ->
      Alcotest.failf "expected 1 3-patch cycle, got %d" (List.length other));
  (* 3. Allowed cross-patch feedback through turn-bearing group *)
  let p1_grp =
    ( "p1",
      [
        make_cable ~id:"ag" ~from_owner:a
          ~from_port:(Patchbay_first_class.Out_addon_output "x")
          ~to_target:(Patchbay_first_class.Mod_group grp)
          ~to_port:Patchbay_first_class.In_group_dispatch_one ();
      ] )
  in
  let p2_grp =
    ( "p2",
      [
        make_cable ~id:"ga"
          ~from_owner:(Patchbay_first_class.Mod_group grp)
          ~from_port:Patchbay_first_class.Out_turn_closed ~to_target:a
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
  (match union [ p1_grp; p2_grp ] with
  | Ok () -> ()
  | Error errs ->
      Alcotest.failf "expected group-broken cross-patch loop Ok, got %d errs"
        (List.length errs));
  (* 4. Multi-branch single-patch cycle where earlier acyclic branch hits shared node *)
  let node id =
    Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = id }
  in
  let edge id from_id to_id =
    make_cable ~id ~from_owner:(node from_id)
      ~from_port:(Patchbay_first_class.Out_addon_output "x")
      ~to_target:(node to_id) ~to_port:Patchbay_first_class.In_addon_refresh ()
  in
  let mb_cables =
    [
      edge "m1" "a0" "shared";
      edge "m2" "shared" "sink";
      edge "m3" "shared" "loop";
      edge "m4" "loop" "shared";
    ]
  in
  match Patchbay_producer.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables:mb_cables with
  | Ok () -> Alcotest.fail "expected multi-branch cycle to be rejected"
  | Error errs ->
      Alcotest.(check bool)
        "multi-branch single-patch cycle caught" true
        (List.exists
           (function
             | Patchbay_signal.Turnless_cycle
                 (Patchbay_first_class.Turnless_async_cycle
                   {
                     patch_ids = [ "p" ];
                     path = [ "addon:r/loop"; "addon:r/shared"; "addon:r/loop" ];
                   }) ->
                 true
             | _ -> false)
           errs)

(* One fact of every constructor and every case, a verdict with and
   without its producer, and a rejection with each flaw progress. *)
let fact_samples : Patchbay_signal.trigger_fact list =
  let open Patchbay_signal in
  [

    Tool_called { tool_name = "t" };
    Tool_succeeded { tool_name = "t" };
    Tool_failed { tool_name = "t" };
    Turn_closed;
    Task_submitted;
    Task_created;
  ]
  @ List.map
      (fun moment -> Approval { moment; tool_name = "t" })
      [ Approval_requested; Approval_approved; Approval_rejected ]
  @ List.map
      (fun transition -> Task_transitioned transition)
      [ Task_claimed; Task_started; Task_done; Task_cancelled; Task_released ]
  @ List.map
      (fun phase -> Goal_phase_changed phase)
      [
        Goal_executing;
        Goal_verifying;
        Goal_awaiting_confirmation;
        Goal_completed;
        Goal_dropped;
        Goal_paused;
        Goal_blocked;
      ]
  @ [ Goal_measured; Goal_criterion_reviewed ]
  @ List.map
      (fun verdict ->
        Verification_verdict { verdict; producer = None; flaw_progress = None })
      [ Verdict_approved; Verdict_rejected ]
  @ [
      Verification_verdict
        { verdict = Verdict_approved; producer = Some "w1"; flaw_progress = None };
    ]
  @ List.map
      (fun progress ->
        Verification_verdict
          {
            verdict = Verdict_rejected;
            producer = Some "w1";
            flaw_progress = Some progress;
          })
      Flaw_progress.all
  @ [

      Addon_output_committed { output_id = "rows" };
      Addon_exact_requested { output_id = "grade" };
      Addon_action_completed { action_id = "compose" };
      Schedule_tick { keeper_name = "radio-dj"; message = "Start the show" };
      Group_all_idle;
      Board_post_published;
      Board_comment_published;
      Board_upvoted;
      Panel_settled;
      Panel_degraded;
      Walk_ended Walk_answered;
      Walk_ended (Walk_blocked Patch_walk_laws.Secret);
      Walk_ended (Walk_failed Patch_walk_laws.Walk_error);
      Walk_ended
        (Walk_failed Patch_walk_laws.(Input_too_large Size_context_overflow));
      Walk_ended (Walk_failed Patch_walk_laws.(Input_too_large Size_body_refused));
      Walk_ended (Walk_failed (Patch_walk_laws.Provider_held ()));
      Walk_ended (Walk_failed Patch_walk_laws.(Model_stopped Stop_output_limit));
      Walk_ended (Walk_failed Patch_walk_laws.(Model_stopped Stop_withheld));
      Walk_ended (Walk_failed Patch_walk_laws.(Model_stopped Stop_repeating));
      Connector_message Guest;
      Connector_answer Guest;
      Owner_mentioned { channel_id = "C0123456789" };
      Tool_input { tool_name = "Execute"; does = Runs_code };
    ]
  @
  let named step rest = Failure_progress_laws.Items (step, rest) in
  let fewer = named "render" [] and more = named "schema" [ "render" ] in
  let check = Result.get_ok (Patchbay_first_class.validate_slug "page") in
  List.map
    (fun (ending : Keeper_check_ending.Event.t) ->
      Check_ended { check; ending })
    [
      Passed;
      Failed { steps = more; progress = First };
      Failed { steps = fewer; progress = Shrunk };
      Failed { steps = fewer; progress = Unread };
      Stopped_by_check;
      Not_shrinking { previous = fewer; current = more };
      No_verdict;
      Timed_out { limit_sec = 10 };
    ]

(* A new fact constructor stops this match from compiling. Give it the next
   rank, a sample in [fact_samples], and count it in [fact_constructor_count]. *)
let fact_constructor_rank : Patchbay_signal.trigger_fact -> int = function
  | Patchbay_signal.Tool_called _ -> 0
  | Patchbay_signal.Tool_succeeded _ -> 1
  | Patchbay_signal.Tool_failed _ -> 2
  | Patchbay_signal.Turn_closed -> 3
  | Patchbay_signal.Task_submitted -> 4
  | Patchbay_signal.Task_created -> 5
  | Patchbay_signal.Task_transitioned _ -> 6
  | Patchbay_signal.Goal_phase_changed _ -> 7
  | Patchbay_signal.Goal_criterion_reviewed -> 8
  | Patchbay_signal.Verification_verdict _ -> 9
  | Patchbay_signal.Addon_output_committed _ -> 10
  | Patchbay_signal.Addon_action_completed _ -> 11
  | Patchbay_signal.Schedule_tick _ -> 12
  | Patchbay_signal.Group_all_idle -> 13
  | Patchbay_signal.Approval _ -> 14
  | Patchbay_signal.Board_post_published -> 15
  | Patchbay_signal.Board_comment_published -> 16
  | Patchbay_signal.Board_upvoted -> 17
  | Patchbay_signal.Panel_settled -> 18
  | Patchbay_signal.Panel_degraded -> 19
  | Patchbay_signal.Walk_ended _ -> 20
  | Patchbay_signal.Check_ended _ -> 21
  | Patchbay_signal.Connector_message _ -> 22
  | Patchbay_signal.Connector_answer _ -> 23
  | Patchbay_signal.Owner_mentioned _ -> 24
  | Patchbay_signal.Tool_input _ -> 25
  | Patchbay_signal.Goal_measured -> 26
  | Patchbay_signal.Addon_exact_requested _ -> 27

let fact_constructor_count = 28

let test_every_fact_constructor_has_a_sample () =
  Alcotest.(check (list int))
    "one rank per constructor, each sampled"
    (List.init fact_constructor_count Fun.id)
    (List.sort_uniq Int.compare (List.map fact_constructor_rank fact_samples))

(* Every fact reads back from the JSON it is stored as. *)
let test_every_fact_round_trips_through_json () =
  List.iter
    (fun fact ->
      let envelope = envelope_with fact in
      let label = Patchbay_signal.trigger_fact_to_string fact in
      match
        Patchbay_json.envelope_of_yojson ~ctx:label
          (Patchbay_json.envelope_to_yojson envelope)
      with
      | Ok read -> Alcotest.(check bool) label true (read = envelope)
      | Error error -> Alcotest.failf "%s was not read back: %s" label error)
    fact_samples

(* A stored envelope whose fact is [fields] is not read back. *)
let refused_fact label fields =
  let stored =
    match
      Patchbay_json.envelope_to_yojson
        (envelope_with (Patchbay_signal.Walk_ended Patchbay_signal.Walk_answered))
    with
    | `Assoc envelope ->
        `Assoc
          (List.map
             (function
               | "fact", _ -> ("fact", `Assoc fields) | field -> field)
             envelope)
    | _ -> Alcotest.fail "an envelope is stored as an object"
  in
  match Patchbay_json.envelope_of_yojson ~ctx:label stored with
  | Error (_ : string) -> ()
  | Ok _ -> Alcotest.failf "%s was read" label

(* A stored walk end names its ending, a block its reason and a failure its
   kind, each as one of the walk laws' names, and nothing that kind does not
   carry. *)
let test_a_walk_end_refuses_a_name_the_laws_do_not_have () =
  let refused = refused_fact in
  let s v = `String v in
  refused "an unknown ending" [ ("kind", s "walk_ended"); ("ending", s "skipped") ];
  refused "an unknown block reason"
    [ ("kind", s "walk_ended"); ("ending", s "blocked"); ("reason", s "rude") ];
  refused "a failure with no kind"
    [ ("kind", s "walk_ended"); ("ending", s "failed") ];
  let failed name fields =
    ("kind", s "walk_ended") :: ("ending", s "failed") :: ("failure", s name) :: fields
  in
  refused "an unknown failure" (failed "bored" []);
  refused "a size refusal with no size" (failed "input_too_large" []);
  refused "an unknown stop" (failed "model_stopped" [ ("stop", s "bored") ]);
  refused "a time beside a stated wait" (failed "provider_held" [ ("until", `Float 1.) ]);
  refused "an answer with a reason"
    [ ("kind", s "walk_ended"); ("ending", s "answered"); ("reason", s "secret") ]

(* Only a rejection names its flaws' progress, and only by one of the three
   names (RFC a-production-template-brings-qualified-desks-and-typed-checks
   D5). *)
let test_a_verdict_refuses_a_flaw_progress_it_cannot_have () =
  let s v = `String v in
  refused_fact "an approval with a flaw progress"
    [
      ("kind", s "verification_verdict");
      ("verdict", s "approved");
      ("flaw_progress", s "first");
    ];
  refused_fact "a rejection with an unknown flaw progress"
    [
      ("kind", s "verification_verdict");
      ("verdict", s "rejected");
      ("flaw_progress", s "worse");
    ];
  refused_fact "a rejection whose flaw progress is not text"
    [
      ("kind", s "verification_verdict");
      ("verdict", s "rejected");
      ("flaw_progress", `Int 2);
    ]

let suites =
  [ ( "patchbay_signal"
    , [ Alcotest.test_case "allows group feedback cycle" `Quick
            test_signal_allows_group_feedback_cycle
      ; Alcotest.test_case "rejects 0-delay utility cycle" `Quick
            test_signal_rejects_utility_combinational_cycle
      ; Alcotest.test_case "rejects bad branches, quorum, refs" `Quick
            test_signal_rejects_bad_branches_quorum_and_refs
      ; Alcotest.test_case "rejects a filter ref the source never produces"
            `Quick test_signal_rejects_a_filter_ref_the_source_never_produces
      ; Alcotest.test_case "an exact request is heard on its own jack alone"
            `Quick test_an_exact_request_is_heard_on_its_own_jack_alone
      ; Alcotest.test_case "tool and bidirectional addon jacks" `Quick
            test_signal_tool_and_bidirectional_addon_jacks
      ; Alcotest.test_case "union graph Tarjan SCC cycles" `Quick
            test_signal_union_tarjan_scc
      ] )
  ; ( "fact_codecs"
    , [ Alcotest.test_case "every fact constructor has a sample" `Quick
            test_every_fact_constructor_has_a_sample
      ; Alcotest.test_case "every fact round trips through JSON" `Quick
            test_every_fact_round_trips_through_json
      ; Alcotest.test_case
            "a walk end refuses a name the laws do not have" `Quick
            test_a_walk_end_refuses_a_name_the_laws_do_not_have
      ; Alcotest.test_case
            "a verdict refuses a flaw progress it cannot have" `Quick
            test_a_verdict_refuses_a_flaw_progress_it_cannot_have
      ] )
  ]

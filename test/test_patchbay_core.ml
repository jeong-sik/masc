let must_id raw =
  match Keeper_group_config.validate_id raw with
  | Ok id -> id
  | Error msg -> Alcotest.failf "expected valid group id '%s': %s" raw msg

let rec rm_rf path =
  match Unix.lstat path with
  | exception Unix.Unix_error (code, _, _) when code = Unix.ENOENT -> ()
  | st ->
      if st.Unix.st_kind = Unix.S_DIR then (
        Array.iter
          (fun entry -> rm_rf (Filename.concat path entry))
          (Sys.readdir path);
        Unix.rmdir path)
      else
        Unix.unlink path

let with_temp_dir fn =
  let dir = Filename.temp_dir "masc_patchbay_test_" "" in
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> fn dir)

let test_group_id_validation () =
  let valid = [ "a"; "reviewers"; "build-team-1"; "x0-y1-z2"; String.make 64 'a' ] in
  List.iter
    (fun raw ->
      match Keeper_group_config.validate_id raw with
      | Ok id ->
          Alcotest.(check string)
            "round-trip id" raw
            (Keeper_group_config.id_to_string id)
      | Error msg -> Alcotest.failf "expected valid id '%s', got: %s" raw msg)
    valid;
  let invalid =
    [
      "";
      "-lead";
      "trail-";
      "double--hyphen";
      "Upper";
      "has space";
      "under_score";
      "../escape";
      "a/b";
      "a\\b";
      String.make 65 'a';
    ]
  in
  List.iter
    (fun raw ->
      match Keeper_group_config.validate_id raw with
      | Ok _ -> Alcotest.failf "expected invalid id '%s' to be rejected" raw
      | Error _ -> ())
    invalid

let test_group_toml_round_trip () =
  let id = must_id "review-team" in
  let sample : Keeper_group_config.t =
    {
      id;
      name = "리뷰 팀";
      description = "PR with \"quotes\" and \\backslash\\";
      instructions = "줄 1\n줄 2\t탭 포함";
      goals = [ "goal-0193"; "goal-0194" ];
    }
  in
  let rendered = Keeper_group_config.to_toml_string sample in
  match Keeper_group_config.parse_toml ~id rendered with
  | Error err ->
      Alcotest.failf "round-trip failed: %s\nTOML:\n%s"
        (Keeper_group_config.read_error_to_string err)
        rendered
  | Ok parsed ->
      Alcotest.(check string)
        "id"
        (Keeper_group_config.id_to_string sample.id)
        (Keeper_group_config.id_to_string parsed.id);
      Alcotest.(check string) "name" sample.name parsed.name;
      Alcotest.(check string) "description" sample.description parsed.description;
      Alcotest.(check string)
        "instructions" sample.instructions parsed.instructions;
      Alcotest.(check (list string)) "goals" sample.goals parsed.goals

let test_group_toml_strict_rejections () =
  let id = must_id "builders" in
  let expect_schema label toml =
    match Keeper_group_config.parse_toml ~id toml with
    | Error (Keeper_group_config.Invalid_schema _) -> ()
    | Error other ->
        Alcotest.failf "%s: expected Invalid_schema, got %s" label
          (Keeper_group_config.read_error_to_string other)
    | Ok _ -> Alcotest.failf "%s: expected failure, got Ok" label
  in
  expect_schema "missing group table" "";
  expect_schema "extra top-level key" "[group]\nname = \"A\"\n[extra]\nx = 1\n";
  expect_schema "embedded id" "[group]\nid = \"builders\"\nname = \"A\"\n";
  expect_schema "unknown key" "[group]\nname = \"A\"\nextra = true\n";
  expect_schema "blank name" "[group]\nname = \"   \"\n";
  expect_schema "non-string goal" "[group]\nname = \"A\"\ngoals = [123]\n";
  expect_schema "duplicate goal"
    "[group]\nname = \"A\"\ngoals = [\"g1\", \"g1\"]\n";
  expect_schema "blank goal" "[group]\nname = \"A\"\ngoals = [\"  \"]\n";
  match Keeper_group_config.parse_toml ~id "[group\nname = \"broken\"" with
  | Error (Keeper_group_config.Invalid_toml _) -> ()
  | Error other ->
      Alcotest.failf "broken toml: expected Invalid_toml, got %s"
        (Keeper_group_config.read_error_to_string other)
  | Ok _ -> Alcotest.fail "broken toml: expected Invalid_toml, got Ok"

let test_group_membership_resolution () =
  let id_ok = must_id "builders" in
  let id_bad = must_id "corrupt" in
  let id_missing = must_id "ghost" in
  let group : Keeper_group_config.t =
    {
      id = id_ok;
      name = "Builders";
      description = "";
      instructions = "";
      goals = [];
    }
  in
  let groups = Hashtbl.create 4 in
  Hashtbl.replace groups id_ok (Ok group);
  Hashtbl.replace groups id_bad (Error (Keeper_group_config.Invalid_toml "bad"));
  (match Keeper_group_config.resolve_membership ~groups ~raw_group:None with
  | Keeper_group_config.No_group -> ()
  | _ -> Alcotest.fail "expected No_group");
  (match
     Keeper_group_config.resolve_membership ~groups ~raw_group:(Some "builders")
   with
  | Keeper_group_config.Member g ->
      Alcotest.(check string) "member name" "Builders" g.name
  | _ -> Alcotest.fail "expected Member");
  (match
     Keeper_group_config.resolve_membership ~groups ~raw_group:(Some "ghost")
   with
  | Keeper_group_config.Missing_group gid ->
      Alcotest.(check bool)
        "missing id matches" true
        (Keeper_group_config.equal_id gid id_missing)
  | _ -> Alcotest.fail "expected Missing_group");
  (match
     Keeper_group_config.resolve_membership ~groups ~raw_group:(Some "Bad Slug")
   with
  | Keeper_group_config.Invalid_group_reference raw ->
      Alcotest.(check string) "raw preserved" "Bad Slug" raw
  | _ -> Alcotest.fail "expected Invalid_group_reference");
  match
    Keeper_group_config.resolve_membership ~groups ~raw_group:(Some "corrupt")
  with
  | Keeper_group_config.Unreadable_group
      (gid, Keeper_group_config.Invalid_toml _) ->
      Alcotest.(check bool)
        "unreadable id matches" true
        (Keeper_group_config.equal_id gid id_bad)
  | _ -> Alcotest.fail "expected Unreadable_group"

let test_group_store_and_delete_guard () =
  with_temp_dir (fun config_root ->
      let id = must_id "reviewers" in
      (match Keeper_group_config.load_one ~config_root ~id with
      | Ok None -> ()
      | _ -> Alcotest.fail "expected Ok None for absent group");
      let group : Keeper_group_config.t =
        {
          id;
          name = "Reviewers";
          description = "Code review pool";
          instructions = "Cite exact lines.";
          goals = [ "goal-1" ];
        }
      in
      (match Keeper_group_config.save_atomic ~config_root group with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "save_atomic failed: %s" msg);
      let bad_path =
        Filename.concat
          (Keeper_group_config.groups_dir ~config_root)
          "Bad_Name.toml"
      in
      (match Fs_compat.save_file_atomic bad_path "[group]\nname = \"x\"\n" with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "write bad fixture failed: %s" msg);
      let scan = Keeper_group_config.scan_dir ~config_root in
      Alcotest.(check (option string)) "no dir error" None scan.dir_error;
      Alcotest.(check int) "1 valid group" 1 (List.length scan.groups);
      Alcotest.(check int) "1 invalid filename" 1 (List.length scan.invalid_files);
      (match
         Keeper_group_config.delete_group ~config_root
           ~referenced_by:[ "bob"; "alice"; "bob" ]
           ~id
       with
      | Error (Keeper_group_config.Group_has_members { members; _ }) ->
          Alcotest.(check (list string))
            "sorted unique members" [ "alice"; "bob" ] members
      | _ -> Alcotest.fail "expected Group_has_members refusal");
      (match Keeper_group_config.load_one ~config_root ~id with
      | Ok (Some loaded) ->
          Alcotest.(check string) "still persisted" "Reviewers" loaded.name
      | _ -> Alcotest.fail "group should remain after refused delete");
      (match
         Keeper_group_config.delete_group ~config_root ~referenced_by:[] ~id
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "expected delete Ok, got %s"
            (Keeper_group_config.delete_error_to_string err));
      match
        Keeper_group_config.delete_group ~config_root ~referenced_by:[] ~id
      with
      | Error (Keeper_group_config.Group_not_found _) -> ()
      | _ -> Alcotest.fail "expected Group_not_found on second delete")

let make_cable ~id ~from_owner ~from_port ~to_target ~to_port
    ?(filter = Patchbay_signal.Filter_any) () : Patchbay_signal.cable =
  {
    id;
    from_jack = { owner = from_owner; port = from_port };
    to_jack = { target = to_target; port = to_port };
    wake = Patchbay_signal.Wake_now;
    filter;
    exclude_actor = true;
    gate = None;
  }

let test_signal_allows_group_feedback_cycle () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let architects = must_id "architects" in
  let cables =
    [
      make_cable ~id:"submit"
        ~from_owner:(Patchbay_signal.Mod_group builders)
        ~from_port:Patchbay_signal.Out_task_submitted
        ~to_target:(Patchbay_signal.Mod_group reviewers)
        ~to_port:Patchbay_signal.In_group_dispatch_one
        ~filter:(Patchbay_signal.Filter_has_ref Patchbay_signal.Task_ref) ();
      make_cable ~id:"reject"
        ~from_owner:(Patchbay_signal.Mod_group reviewers)
        ~from_port:Patchbay_signal.Out_verdict_rejected
        ~to_target:(Patchbay_signal.Mod_group builders)
        ~to_port:Patchbay_signal.In_group_route_owner
        ~filter:
          (Patchbay_signal.Filter_verdict Patchbay_signal.Verdict_rejected) ();
      make_cable ~id:"stalled"
        ~from_owner:(Patchbay_signal.Mod_group builders)
        ~from_port:Patchbay_signal.Out_stalled
        ~to_target:(Patchbay_signal.Mod_group architects)
        ~to_port:Patchbay_signal.In_group_dispatch_one ();
    ]
  in
  match Patchbay_signal.validate_graph ~utilities:[] ~cables with
  | Ok () -> ()
  | Error errs ->
      let msg =
        errs |> List.map Patchbay_signal.validation_error_to_string
        |> String.concat "; "
      in
      Alcotest.failf "expected feedback cycle to be allowed, got: %s" msg

let test_signal_rejects_utility_combinational_cycle () =
  let utilities : (string * Patchbay_signal.utility_spec) list =
    [
      ("u1", `Gate Patchbay_signal.Gate_approval_clear);
      ("u2", `Gate Patchbay_signal.Gate_approval_clear);
    ]
  in
  let cables =
    [
      make_cable ~id:"c1"
        ~from_owner:(Patchbay_signal.Mod_utility "u1")
        ~from_port:Patchbay_signal.Out_utility_fire
        ~to_target:(Patchbay_signal.Mod_utility "u2")
        ~to_port:Patchbay_signal.In_utility_trigger ();
      make_cable ~id:"c2"
        ~from_owner:(Patchbay_signal.Mod_utility "u2")
        ~from_port:Patchbay_signal.Out_utility_fire
        ~to_target:(Patchbay_signal.Mod_utility "u1")
        ~to_port:Patchbay_signal.In_utility_trigger ();
    ]
  in
  match Patchbay_signal.validate_graph ~utilities ~cables with
  | Ok () -> Alcotest.fail "expected combinational cycle to be rejected"
  | Error errs ->
      let has_cycle =
        List.exists
          (function
            | Patchbay_signal.Combinational_utility_cycle [ "u1"; "u2"; "u1" ]
              ->
                true
            | _ -> false)
          errs
      in
      Alcotest.(check bool) "exact cycle path reported" true has_cycle

let test_signal_rejects_bad_slots_branches_quorum_and_refs () =
  let planners = must_id "planners" in
  let utilities : (string * Patchbay_signal.utility_spec) list =
    [
      ("join-ab", `Join [ "a"; "b" ]);
      ("sw", `Switch [ ("ok", Patchbay_signal.Filter_any) ]);
    ]
  in
  let cables =
    [
      make_cable ~id:"bad-slot"
        ~from_owner:(Patchbay_signal.Mod_domain Patchbay_signal.Domain_artifacts)
        ~from_port:Patchbay_signal.Out_artifact_published
        ~to_target:(Patchbay_signal.Mod_utility "join-ab")
        ~to_port:(Patchbay_signal.In_utility_slot "missing") ();
      make_cable ~id:"bad-branch"
        ~from_owner:(Patchbay_signal.Mod_utility "sw")
        ~from_port:(Patchbay_signal.Out_switch_branch "nope")
        ~to_target:(Patchbay_signal.Mod_keeper "alice")
        ~to_port:Patchbay_signal.In_keeper_inbox ();
      make_cable ~id:"bad-quorum"
        ~from_owner:(Patchbay_signal.Mod_utility "join-ab")
        ~from_port:Patchbay_signal.Out_utility_fire
        ~to_target:(Patchbay_signal.Mod_group planners)
        ~to_port:(Patchbay_signal.In_group_quorum 0) ();
      make_cable ~id:"bad-ref"
        ~from_owner:
          (Patchbay_signal.Mod_addon
             { run_id = "run1"; installation_id = "wkbl" })
        ~from_port:(Patchbay_signal.Out_addon_output "boxscore")
        ~to_target:(Patchbay_signal.Mod_keeper "alice")
        ~to_port:Patchbay_signal.In_keeper_inbox
        ~filter:(Patchbay_signal.Filter_has_ref Patchbay_signal.Task_ref) ();
    ]
  in
  match Patchbay_signal.validate_graph ~utilities ~cables with
  | Ok () -> Alcotest.fail "expected validation errors"
  | Error errs ->
      let exists_err pred = List.exists pred errs in
      Alcotest.(check bool)
        "undeclared join slot" true
        (exists_err (function
          | Patchbay_signal.Undeclared_join_slot
              { cable_id = "bad-slot"; slot = "missing"; _ } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "undeclared switch branch" true
        (exists_err (function
          | Patchbay_signal.Undeclared_switch_branch
              { cable_id = "bad-branch"; branch = "nope"; _ } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "invalid quorum" true
        (exists_err (function
          | Patchbay_signal.Invalid_quorum
              { cable_id = "bad-quorum"; required = 0 } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "incompatible payload ref" true
        (exists_err (function
          | Patchbay_signal.Incompatible_payload_ref
              { cable_id = "bad-ref"; required = Patchbay_signal.Task_ref; _ }
            ->
              true
          | _ -> false))

let test_signal_tool_and_bidirectional_addon_jacks () =
  let reviewers = must_id "reviewers" in
  let tool = Patchbay_signal.Mod_tool "masc_transition" in
  let wkbl =
    Patchbay_signal.Mod_addon { run_id = "run1"; installation_id = "wkbl" }
  in
  let pub =
    Patchbay_signal.Mod_addon { run_id = "run1"; installation_id = "pub" }
  in
  Alcotest.(check string)
    "tool addr string" "tool:masc_transition"
    (Patchbay_signal.module_addr_to_string tool);
  Alcotest.(check bool)
    "tool addr equality" true
    (Patchbay_signal.equal_module_addr tool
       (Patchbay_signal.Mod_tool "masc_transition"));
  Alcotest.(check bool)
    "tool addr inequality" false
    (Patchbay_signal.equal_module_addr tool
       (Patchbay_signal.Mod_keeper "masc_transition"));
  Alcotest.(check string)
    "out tool called" "called"
    (Patchbay_signal.out_port_to_string Patchbay_signal.Out_tool_called);
  Alcotest.(check string)
    "out tool succeeded" "succeeded"
    (Patchbay_signal.out_port_to_string Patchbay_signal.Out_tool_succeeded);
  Alcotest.(check string)
    "out tool failed" "failed"
    (Patchbay_signal.out_port_to_string Patchbay_signal.Out_tool_failed);
  Alcotest.(check string)
    "out addon action_completed" "action_completed:publish_card"
    (Patchbay_signal.out_port_to_string
       (Patchbay_signal.Out_addon_action_completed "publish_card"));
  Alcotest.(check bool)
    "addon output 'all' distinct from Out_trigger_all" false
    (Patchbay_signal.equal_out_port
       (Patchbay_signal.Out_addon_output "all")
       Patchbay_signal.Out_trigger_all);
  Alcotest.(check bool)
    "addon output distinct from action_completed" false
    (Patchbay_signal.equal_out_port
       (Patchbay_signal.Out_addon_output "action_completed:x")
       (Patchbay_signal.Out_addon_action_completed "x"));
  Alcotest.(check string)
    "in addon refresh" "refresh"
    (Patchbay_signal.in_port_to_string Patchbay_signal.In_addon_refresh);
  Alcotest.(check string)
    "in addon act" "act:publish_card"
    (Patchbay_signal.in_port_to_string
       (Patchbay_signal.In_addon_act "publish_card"));
  Alcotest.(check bool)
    "equal In_addon_act" true
    (Patchbay_signal.equal_in_port
       (Patchbay_signal.In_addon_act "publish_card")
       (Patchbay_signal.In_addon_act "publish_card"));
  let expected_ref_count = List.length Patchbay_signal.all_payload_ref_kinds in
  List.iter
    (fun port ->
      Alcotest.(check int)
        ("produced_ref_kinds for " ^ Patchbay_signal.out_port_to_string port)
        expected_ref_count
        (List.length (Patchbay_signal.produced_ref_kinds port)))
    [
      Patchbay_signal.Out_tool_called;
      Patchbay_signal.Out_tool_succeeded;
      Patchbay_signal.Out_tool_failed;
      Patchbay_signal.Out_addon_action_completed "publish_card";
    ];
  Alcotest.(check int)
    "required_ref_kinds In_addon_refresh" 0
    (List.length
       (Patchbay_signal.required_ref_kinds Patchbay_signal.In_addon_refresh));
  Alcotest.(check int)
    "required_ref_kinds In_addon_act" 0
    (List.length
       (Patchbay_signal.required_ref_kinds
          (Patchbay_signal.In_addon_act "publish_card")));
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
    (Patchbay_signal.out_port_matches_fact Patchbay_signal.Out_tool_called
       f_called);
  Alcotest.(check bool)
    "Out_tool_called rejects Tool_succeeded" false
    (Patchbay_signal.out_port_matches_fact Patchbay_signal.Out_tool_called f_ok);
  Alcotest.(check bool)
    "Out_tool_succeeded matches Tool_succeeded" true
    (Patchbay_signal.out_port_matches_fact Patchbay_signal.Out_tool_succeeded
       f_ok);
  Alcotest.(check bool)
    "Out_tool_failed matches Tool_failed" true
    (Patchbay_signal.out_port_matches_fact Patchbay_signal.Out_tool_failed f_fail);
  Alcotest.(check bool)
    "Out_addon_action_completed matches same id" true
    (Patchbay_signal.out_port_matches_fact
       (Patchbay_signal.Out_addon_action_completed "publish_card")
       f_act);
  Alcotest.(check bool)
    "Out_addon_action_completed rejects other id" false
    (Patchbay_signal.out_port_matches_fact
       (Patchbay_signal.Out_addon_action_completed "other")
       f_act);
  Alcotest.(check bool)
    "Out_trigger_all rejects Patch_stalled" false
    (Patchbay_signal.out_port_matches_fact Patchbay_signal.Out_trigger_all
       Patchbay_signal.Patch_stalled);
  Alcotest.(check bool)
    "Out_stalled matches Patch_stalled" true
    (Patchbay_signal.out_port_matches_fact Patchbay_signal.Out_stalled
       Patchbay_signal.Patch_stalled);
  Alcotest.(check bool)
    "Out_trigger_all matches non-stall fact" true
    (Patchbay_signal.out_port_matches_fact Patchbay_signal.Out_trigger_all f_ok);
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
  (* Turnless addon -> gate -> addon cycle is statically rejected *)
  let utilities : (string * Patchbay_signal.utility_spec) list =
    [ ("g1", `Gate Patchbay_signal.Gate_approval_clear) ]
  in
  let turnless_addon_cables =
    [
      make_cable ~id:"addon-to-gate" ~from_owner:pub
        ~from_port:(Patchbay_signal.Out_addon_action_completed "publish_card")
        ~to_target:(Patchbay_signal.Mod_utility "g1")
        ~to_port:Patchbay_signal.In_utility_trigger ();
      make_cable ~id:"gate-back-to-addon"
        ~from_owner:(Patchbay_signal.Mod_utility "g1")
        ~from_port:Patchbay_signal.Out_utility_fire ~to_target:pub
        ~to_port:(Patchbay_signal.In_addon_act "publish_card") ();
    ]
  in
  (match
     Patchbay_signal.validate_graph ~utilities ~cables:turnless_addon_cables
   with
  | Ok () -> Alcotest.fail "expected turnless addon -> gate -> addon cycle to fail"
  | Error errs ->
      Alcotest.(check bool)
        "reports Turnless_addon_cycle" true
        (List.exists
           (function
             | Patchbay_signal.Turnless_addon_cycle _ -> true
             | _ -> false)
           errs));
  (* Valid graph: addon -> group -> gate -> addon traverses turn-bearing group *)
  let valid_cables =
    [
      make_cable ~id:"tool-refresh" ~from_owner:tool
        ~from_port:Patchbay_signal.Out_tool_succeeded ~to_target:wkbl
        ~to_port:Patchbay_signal.In_addon_refresh ~filter:tool_filter ();
      make_cable ~id:"tool-failed-all" ~from_owner:tool
        ~from_port:Patchbay_signal.Out_tool_failed
        ~to_target:(Patchbay_signal.Mod_group reviewers)
        ~to_port:Patchbay_signal.In_group_dispatch_one ();
      make_cable ~id:"addon-to-group" ~from_owner:pub
        ~from_port:(Patchbay_signal.Out_addon_action_completed "publish_card")
        ~to_target:(Patchbay_signal.Mod_group reviewers)
        ~to_port:Patchbay_signal.In_group_dispatch_one ();
      make_cable ~id:"group-to-gate"
        ~from_owner:(Patchbay_signal.Mod_group reviewers)
        ~from_port:Patchbay_signal.Out_turn_closed
        ~to_target:(Patchbay_signal.Mod_utility "g1")
        ~to_port:Patchbay_signal.In_utility_trigger ();
      make_cable ~id:"gate-back-to-addon"
        ~from_owner:(Patchbay_signal.Mod_utility "g1")
        ~from_port:Patchbay_signal.Out_utility_fire ~to_target:pub
        ~to_port:(Patchbay_signal.In_addon_act "publish_card") ();
    ]
  in
  (match Patchbay_signal.validate_graph ~utilities ~cables:valid_cables with
  | Ok () -> ()
  | Error errs ->
      let msg =
        errs |> List.map Patchbay_signal.validation_error_to_string
        |> String.concat "; "
      in
      Alcotest.failf "expected addon -> group -> gate -> addon cycle valid, got: %s" msg);
  (* Invalid cases: blank tool, bad tool out port, tool as target, blank addon action_id, bad addon in port *)
  let invalid_cables =
    [
      make_cable ~id:"blank-tool"
        ~from_owner:(Patchbay_signal.Mod_tool "  ")
        ~from_port:Patchbay_signal.Out_tool_called ~to_target:wkbl
        ~to_port:Patchbay_signal.In_addon_refresh ();
      make_cable ~id:"bad-tool-out" ~from_owner:tool
        ~from_port:Patchbay_signal.Out_task_submitted ~to_target:wkbl
        ~to_port:Patchbay_signal.In_addon_refresh ();
      make_cable ~id:"tool-as-target"
        ~from_owner:(Patchbay_signal.Mod_domain Patchbay_signal.Domain_tasks)
        ~from_port:Patchbay_signal.Out_task_submitted ~to_target:tool
        ~to_port:Patchbay_signal.In_addon_refresh ();
      make_cable ~id:"blank-addon-act-in" ~from_owner:tool
        ~from_port:Patchbay_signal.Out_tool_succeeded ~to_target:pub
        ~to_port:(Patchbay_signal.In_addon_act " ") ();
      make_cable ~id:"blank-addon-act-out" ~from_owner:pub
        ~from_port:(Patchbay_signal.Out_addon_action_completed "")
        ~to_target:(Patchbay_signal.Mod_keeper "alice")
        ~to_port:Patchbay_signal.In_keeper_inbox ();
      make_cable ~id:"bad-addon-in" ~from_owner:tool
        ~from_port:Patchbay_signal.Out_tool_succeeded ~to_target:pub
        ~to_port:Patchbay_signal.In_keeper_inbox ();
      make_cable ~id:"reserved-addon-all" ~from_owner:pub
        ~from_port:(Patchbay_signal.Out_addon_output "all")
        ~to_target:(Patchbay_signal.Mod_keeper "alice")
        ~to_port:Patchbay_signal.In_keeper_inbox ();
      make_cable ~id:"reserved-addon-act" ~from_owner:pub
        ~from_port:(Patchbay_signal.Out_addon_output "action_completed:x")
        ~to_target:(Patchbay_signal.Mod_keeper "alice")
        ~to_port:Patchbay_signal.In_keeper_inbox ();
      make_cable ~id:"bad-domain-port"
        ~from_owner:(Patchbay_signal.Mod_domain Patchbay_signal.Domain_tasks)
        ~from_port:Patchbay_signal.Out_verdict_approved
        ~to_target:(Patchbay_signal.Mod_keeper "alice")
        ~to_port:Patchbay_signal.In_keeper_inbox ();
      make_cable ~id:"conflicting-tool-filter" ~from_owner:tool
        ~from_port:Patchbay_signal.Out_tool_succeeded ~to_target:wkbl
        ~to_port:Patchbay_signal.In_addon_refresh
        ~filter:(Patchbay_signal.Filter_tool_name "other_tool") ();
    ]
  in
  (match Patchbay_signal.validate_graph ~utilities:[] ~cables:invalid_cables with
  | Ok () -> Alcotest.fail "expected invalid tool/addon cables to fail"
  | Error errs ->
      let has pred = List.exists pred errs in
      Alcotest.(check bool)
        "blank tool rejected" true
        (has (function
          | Patchbay_signal.Empty_port_identifier
              { cable_id = "blank-tool"; _ } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "bad tool out rejected" true
        (has (function
          | Patchbay_signal.Incompatible_module_port
              { cable_id = "bad-tool-out"; _ } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "tool as target rejected" true
        (has (function
          | Patchbay_signal.Incompatible_module_port
              { cable_id = "tool-as-target"; _ } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "blank addon act in rejected" true
        (has (function
          | Patchbay_signal.Empty_port_identifier
              { cable_id = "blank-addon-act-in"; _ } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "blank addon act out rejected" true
        (has (function
          | Patchbay_signal.Empty_port_identifier
              { cable_id = "blank-addon-act-out"; _ } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "bad addon in rejected" true
        (has (function
          | Patchbay_signal.Incompatible_module_port
              { cable_id = "bad-addon-in"; _ } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "reserved addon output 'all' rejected" true
        (has (function
          | Patchbay_signal.Incompatible_module_port
              { cable_id = "reserved-addon-all"; _ } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "reserved addon output 'action_completed:*' rejected" true
        (has (function
          | Patchbay_signal.Incompatible_module_port
              { cable_id = "reserved-addon-act"; _ } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "domain:tasks rejects verdict_approved" true
        (has (function
          | Patchbay_signal.Incompatible_module_port
              { cable_id = "bad-domain-port"; _ } ->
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
  (* Goal-scoped filter allowed on Out_task_submitted and Out_artifact_published *)
  let goal_cables =
    [
      make_cable ~id:"task-goal"
        ~from_owner:(Patchbay_signal.Mod_domain Patchbay_signal.Domain_tasks)
        ~from_port:Patchbay_signal.Out_task_submitted
        ~to_target:(Patchbay_signal.Mod_keeper "alice")
        ~to_port:Patchbay_signal.In_keeper_inbox
        ~filter:(Patchbay_signal.Filter_goal_id "g-1") ();
      make_cable ~id:"art-goal"
        ~from_owner:(Patchbay_signal.Mod_domain Patchbay_signal.Domain_artifacts)
        ~from_port:Patchbay_signal.Out_artifact_published
        ~to_target:(Patchbay_signal.Mod_keeper "alice")
        ~to_port:Patchbay_signal.In_keeper_inbox
        ~filter:(Patchbay_signal.Filter_goal_id "g-1") ();
    ]
  in
  (match Patchbay_signal.validate_graph ~utilities:[] ~cables:goal_cables with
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
              kind = Patchbay_signal.Task_ref;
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
              kind = Patchbay_signal.Task_ref;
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
              kind = Patchbay_signal.Task_ref;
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
            { kind = Patchbay_signal.Task_ref; id = "x"; revision_digest = "1" };
            { kind = Patchbay_signal.Task_ref; id = "y"; revision_digest = "2" };
          ];
      }
  in
  Alcotest.(check bool)
    "digest distinguishes '|' boundary" false
    (String.equal d_single_pipe d_two_refs)

let test_signal_union_tarjan_scc () =
  let a = Patchbay_signal.Mod_addon { run_id = "r"; installation_id = "a" } in
  let b = Patchbay_signal.Mod_addon { run_id = "r"; installation_id = "b" } in
  let c = Patchbay_signal.Mod_addon { run_id = "r"; installation_id = "c" } in
  let grp = must_id "g" in
  let gate_spec = `Gate Patchbay_signal.Gate_approval_clear in
  (* 1. 2-patch turnless cycle: p1: a -> b, p2: b -> a *)
  let p1_ab =
    ( "p1",
      [],
      [
        make_cable ~id:"ab" ~from_owner:a
          ~from_port:(Patchbay_signal.Out_addon_output "x") ~to_target:b
          ~to_port:Patchbay_signal.In_addon_refresh ();
      ] )
  in
  let p2_ba =
    ( "p2",
      [],
      [
        make_cable ~id:"ba" ~from_owner:b
          ~from_port:(Patchbay_signal.Out_addon_output "y") ~to_target:a
          ~to_port:Patchbay_signal.In_addon_refresh ();
      ] )
  in
  (match Patchbay_signal.validate_patch_union [ p2_ba; p1_ab ] with
  | Ok () -> Alcotest.fail "expected 2-patch turnless cycle to fail"
  | Error [ cyc ] ->
      Alcotest.(check (list string))
        "2-patch sorted patch_ids" [ "p1"; "p2" ] cyc.patch_ids;
      Alcotest.(check (list string))
        "2-patch deterministic witness path"
        [ "addon:r/a"; "addon:r/b"; "addon:r/a" ]
        cyc.path;
      let msg =
        Patchbay_signal.cross_patch_cycle_to_string ~for_patch_id:"p2" cyc
      in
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
  (* 2. 3-patch cycle via utility: p1: a -> util -> b, p2: b -> c, p3: c -> a *)
  let p1_3 =
    ( "p1",
      [ ("u", gate_spec) ],
      [
        make_cable ~id:"au" ~from_owner:a
          ~from_port:(Patchbay_signal.Out_addon_output "x")
          ~to_target:(Patchbay_signal.Mod_utility "u")
          ~to_port:Patchbay_signal.In_utility_trigger ();
        make_cable ~id:"ub"
          ~from_owner:(Patchbay_signal.Mod_utility "u")
          ~from_port:Patchbay_signal.Out_utility_fire ~to_target:b
          ~to_port:Patchbay_signal.In_addon_refresh ();
      ] )
  in
  let p2_3 =
    ( "p2",
      [],
      [
        make_cable ~id:"bc" ~from_owner:b
          ~from_port:(Patchbay_signal.Out_addon_output "y") ~to_target:c
          ~to_port:Patchbay_signal.In_addon_refresh ();
      ] )
  in
  let p3_3 =
    ( "p3",
      [],
      [
        make_cable ~id:"ca" ~from_owner:c
          ~from_port:(Patchbay_signal.Out_addon_output "z") ~to_target:a
          ~to_port:Patchbay_signal.In_addon_refresh ();
      ] )
  in
  (match Patchbay_signal.validate_patch_union [ p1_3; p2_3; p3_3 ] with
  | Ok () -> Alcotest.fail "expected 3-patch cycle to fail"
  | Error [ cyc ] ->
      Alcotest.(check (list string))
        "3-patch sorted patch_ids" [ "p1"; "p2"; "p3" ] cyc.patch_ids;
      Alcotest.(check (list string))
        "3-patch witness path scopes utility by patch_id"
        [ "utility:p1/u"; "addon:r/b"; "addon:r/c"; "addon:r/a"; "utility:p1/u" ]
        cyc.path
  | Error other ->
      Alcotest.failf "expected 1 3-patch cycle, got %d" (List.length other));
  (* 3. Allowed cross-patch feedback through turn-bearing group *)
  let p1_grp =
    ( "p1",
      [],
      [
        make_cable ~id:"ag" ~from_owner:a
          ~from_port:(Patchbay_signal.Out_addon_output "x")
          ~to_target:(Patchbay_signal.Mod_group grp)
          ~to_port:Patchbay_signal.In_group_dispatch_one ();
      ] )
  in
  let p2_grp =
    ( "p2",
      [],
      [
        make_cable ~id:"ga"
          ~from_owner:(Patchbay_signal.Mod_group grp)
          ~from_port:Patchbay_signal.Out_turn_closed ~to_target:a
          ~to_port:Patchbay_signal.In_addon_refresh ();
      ] )
  in
  (match Patchbay_signal.validate_patch_union [ p1_grp; p2_grp ] with
  | Ok () -> ()
  | Error errs ->
      Alcotest.failf "expected group-broken cross-patch loop Ok, got %d errs"
        (List.length errs));
  (* 4. Same-named utility:u1 in p1 and p2 do NOT collide across patches *)
  let p1_u =
    ( "p1",
      [ ("u1", gate_spec) ],
      [
        make_cable ~id:"a-u1" ~from_owner:a
          ~from_port:(Patchbay_signal.Out_addon_output "x")
          ~to_target:(Patchbay_signal.Mod_utility "u1")
          ~to_port:Patchbay_signal.In_utility_trigger ();
      ] )
  in
  let p2_u =
    ( "p2",
      [ ("u1", gate_spec) ],
      [
        make_cable ~id:"u1-a"
          ~from_owner:(Patchbay_signal.Mod_utility "u1")
          ~from_port:Patchbay_signal.Out_utility_fire ~to_target:a
          ~to_port:Patchbay_signal.In_addon_refresh ();
      ] )
  in
  (match Patchbay_signal.validate_patch_union [ p1_u; p2_u ] with
  | Ok () -> ()
  | Error _ ->
      Alcotest.fail "same-named utilities in distinct patches must not collide");
  (* 5. Multi-branch single-patch cycle where earlier acyclic branch hits shared node *)
  let mb_utils =
    [ ("a0", gate_spec); ("shared", gate_spec); ("sink", gate_spec); ("loop", gate_spec) ]
  in
  let mb_cables =
    [
      make_cable ~id:"m1"
        ~from_owner:(Patchbay_signal.Mod_utility "a0")
        ~from_port:Patchbay_signal.Out_utility_fire
        ~to_target:(Patchbay_signal.Mod_utility "shared")
        ~to_port:Patchbay_signal.In_utility_trigger ();
      make_cable ~id:"m2"
        ~from_owner:(Patchbay_signal.Mod_utility "shared")
        ~from_port:Patchbay_signal.Out_utility_fire
        ~to_target:(Patchbay_signal.Mod_utility "sink")
        ~to_port:Patchbay_signal.In_utility_trigger ();
      make_cable ~id:"m3"
        ~from_owner:(Patchbay_signal.Mod_utility "shared")
        ~from_port:Patchbay_signal.Out_utility_fire
        ~to_target:(Patchbay_signal.Mod_utility "loop")
        ~to_port:Patchbay_signal.In_utility_trigger ();
      make_cable ~id:"m4"
        ~from_owner:(Patchbay_signal.Mod_utility "loop")
        ~from_port:Patchbay_signal.Out_utility_fire
        ~to_target:(Patchbay_signal.Mod_utility "shared")
        ~to_port:Patchbay_signal.In_utility_trigger ();
    ]
  in
  match Patchbay_signal.validate_graph ~utilities:mb_utils ~cables:mb_cables with
  | Ok () -> Alcotest.fail "expected multi-branch utility cycle to be rejected"
  | Error errs ->
      Alcotest.(check bool)
        "multi-branch single-patch cycle caught" true
        (List.exists
           (function
             | Patchbay_signal.Combinational_utility_cycle
                 [ "loop"; "shared"; "loop" ] ->
                 true
             | _ -> false)
           errs)

let () =
  Alcotest.run "patchbay_core"
    [
      ( "keeper_group_config",
        [
          Alcotest.test_case "id validation" `Quick test_group_id_validation;
          Alcotest.test_case "toml round-trip" `Quick test_group_toml_round_trip;
          Alcotest.test_case "toml strict rejections" `Quick
            test_group_toml_strict_rejections;
          Alcotest.test_case "membership resolution 5 cases" `Quick
            test_group_membership_resolution;
          Alcotest.test_case "store and delete guard" `Quick
            test_group_store_and_delete_guard;
        ] );
      ( "patchbay_signal",
        [
          Alcotest.test_case "allows group feedback cycle" `Quick
            test_signal_allows_group_feedback_cycle;
          Alcotest.test_case "rejects 0-delay utility cycle" `Quick
            test_signal_rejects_utility_combinational_cycle;
          Alcotest.test_case "rejects bad slots, branches, quorum, refs" `Quick
            test_signal_rejects_bad_slots_branches_quorum_and_refs;
          Alcotest.test_case "tool and bidirectional addon jacks" `Quick
            test_signal_tool_and_bidirectional_addon_jacks;
          Alcotest.test_case "union graph Tarjan SCC cycles" `Quick
            test_signal_union_tarjan_scc;
        ] );
    ]

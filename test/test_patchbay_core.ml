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
      Alcotest.(check int)
        "load_all matches scan" 1
        (List.length (Keeper_group_config.load_all ~config_root));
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
        ] );
    ]

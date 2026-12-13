let must_id raw =
  match Patchbay_first_class.validate_slug raw with
  | Ok id -> id
  | Error msg -> Alcotest.failf "expected valid group id '%s': %s" raw msg

let must_addr raw =
  match Patchbay_first_class.parse_module_addr raw with
  | Ok addr -> addr
  | Error msg -> Alcotest.failf "module address %S: %s" raw msg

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
  let valid = [ "a"; "reviewers"; "build-group-1"; "x0-y1-z2"; String.make 64 'a' ] in
  List.iter
    (fun raw ->
      match Patchbay_first_class.validate_slug raw with
      | Ok id ->
          Alcotest.(check string)
            "round-trip id" raw
            (Patchbay_first_class.slug_to_string id)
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
      match Patchbay_first_class.validate_slug raw with
      | Ok _ -> Alcotest.failf "expected invalid id '%s' to be rejected" raw
      | Error _ -> ())
    invalid

let test_group_toml_round_trip () =
  let id = must_id "review-group" in
  let sample : Keeper_group_config.t =
    {
      id;
      name = "리뷰 그룹";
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
        (Patchbay_first_class.slug_to_string sample.id)
        (Patchbay_first_class.slug_to_string parsed.id);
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
        (Patchbay_first_class.equal_slug gid id_missing)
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
        (Patchbay_first_class.equal_slug gid id_bad)
  | _ -> Alcotest.fail "expected Unreadable_group"

(* One Keeper's membership read from the file its [keeper.group] names: the
   same five states [resolve_membership] gives over a scanned table. *)
let test_group_membership_loaded_for_one_keeper () =
  with_temp_dir (fun config_root ->
      let id = must_id "builders" in
      let group : Keeper_group_config.t =
        {
          id;
          name = "Builders";
          description = "";
          instructions = "Take the task the signal names.";
          goals = [];
        }
      in
      (match Keeper_group_config.save_atomic ~config_root group with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "save_atomic failed: %s" msg);
      let broken =
        Keeper_group_config.group_file_path ~config_root ~id:(must_id "corrupt")
      in
      Out_channel.with_open_bin broken (fun oc ->
          output_string oc "[group\nname = \"broken\"");
      let load raw_group =
        Keeper_group_config.load_membership ~config_root ~raw_group
      in
      (match load None with
      | Keeper_group_config.No_group -> ()
      | _ -> Alcotest.fail "expected No_group");
      (match load (Some "builders") with
      | Keeper_group_config.Member g ->
          Alcotest.(check string)
            "instructions" "Take the task the signal names."
            g.Keeper_group_config.instructions
      | _ -> Alcotest.fail "expected Member");
      (match load (Some "ghost") with
      | Keeper_group_config.Missing_group gid ->
          Alcotest.(check string)
            "missing id" "ghost"
            (Patchbay_first_class.slug_to_string gid)
      | _ -> Alcotest.fail "expected Missing_group");
      (match load (Some "Bad Slug") with
      | Keeper_group_config.Invalid_group_reference raw ->
          Alcotest.(check string) "stored text" "Bad Slug" raw
      | _ -> Alcotest.fail "expected Invalid_group_reference");
      match load (Some "corrupt") with
      | Keeper_group_config.Unreadable_group
          (gid, Keeper_group_config.Invalid_toml _) ->
          Alcotest.(check string)
            "unreadable id" "corrupt"
            (Patchbay_first_class.slug_to_string gid)
      | _ -> Alcotest.fail "expected Unreadable_group with Invalid_toml")

(* Every write that stores a [keeper.group] goes through
   [resolve_stored_group], so what it admits is exactly what
   [resolve_membership] later reads as a member. *)
let test_stored_group_resolves_only_to_a_group_file () =
  with_temp_dir (fun config_root ->
      let reviewers = must_id "reviewers" in
      let group : Keeper_group_config.t =
        { id = reviewers; name = "Reviewers"; description = ""; instructions = ""; goals = [] }
      in
      (match Keeper_group_config.save_atomic ~config_root group with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "save_atomic failed: %s" msg);
      (match Keeper_group_config.resolve_stored_group ~config_root "reviewers" with
      | Ok gid ->
          Alcotest.(check bool) "resolved id is the group file's id" true
            (Patchbay_first_class.equal_slug gid reviewers)
      | Error error ->
          Alcotest.failf "a group with a group file was refused: %s"
            (Keeper_group_config.stored_group_error_to_string error));
      (match Keeper_group_config.resolve_stored_group ~config_root "ghost" with
      | Error (Keeper_group_config.No_group_file gid) ->
          Alcotest.(check bool) "missing id is the stored text" true
            (Patchbay_first_class.equal_slug gid (must_id "ghost"))
      | _ -> Alcotest.fail "expected No_group_file");
      (match Keeper_group_config.resolve_stored_group ~config_root "Reviewers" with
      | Error (Keeper_group_config.Not_a_group_id _) -> ()
      | _ -> Alcotest.fail "expected Not_a_group_id");
      let broken_path =
        Filename.concat (Keeper_group_config.groups_dir ~config_root) "broken.toml"
      in
      (match Fs_compat.save_file_atomic broken_path "[group\nname = \"broken\"" with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "write broken fixture failed: %s" msg);
      match Keeper_group_config.resolve_stored_group ~config_root "broken" with
      | Error
          ( Keeper_group_config.Unreadable_group_file
              (_, Keeper_group_config.Invalid_toml _) ) -> ()
      | _ -> Alcotest.fail "expected Unreadable_group_file")

let test_group_create_preserves_existing_file () =
  with_temp_dir (fun config_root ->
      let id = must_id "builders" in
      let group : Keeper_group_config.t =
        { id; name = "Builders"; description = ""; instructions = "Keep this.";
          goals = [ "goal-1" ] }
      in
      let path = Keeper_group_config.group_file_path ~config_root ~id in
      let create = Keeper_group_config.create_atomic ~config_root in
      let proposed = { group with instructions = ""; goals = [] } in
      let refuse () =
        let before = Fs_compat.load_file path in
        (match create proposed with
         | Ok () -> Alcotest.fail "creation replaced an existing group"
         | Error (Keeper_group_config.Created_sync_failed msg) -> Alcotest.fail msg
         | Error (Keeper_group_config.Write_refused _) -> ());
        Alcotest.(check string) "existing bytes preserved" before (Fs_compat.load_file path)
      in
      (match create group with
       | Ok () -> ()
       | Error (Keeper_group_config.Created_sync_failed msg | Write_refused msg) ->
           Alcotest.fail msg);
      refuse ();
      Fs_compat.save_file path "[group\n";
      refuse ();
      (match Keeper_group_config.save_atomic ~config_root proposed with
       | Ok () -> ()
       | Error msg -> Alcotest.fail msg);
      Alcotest.(check string) "explicit edits still replace an existing group"
        (Keeper_group_config.to_toml_string proposed) (Fs_compat.load_file path))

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
    ?(filter = Patchbay_signal.Filter_any) ?(wake = Patchbay_first_class.Wake_now)
    ?(exclude_actor = true) ?(gate = None) () : Patchbay_signal.cable =
  {
    id;
    from_jack = { owner = from_owner; port = from_port };
    to_jack = { target = to_target; port = to_port };
    wake;
    filter;
    exclude_actor;
    gate;
  }

let test_signal_allows_group_feedback_cycle () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let architects = must_id "architects" in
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
      make_cable ~id:"stalled"
        ~from_owner:(Patchbay_first_class.Mod_group builders)
        ~from_port:Patchbay_first_class.Out_stalled
        ~to_target:(Patchbay_first_class.Mod_group architects)
        ~to_port:Patchbay_first_class.In_group_dispatch_one ();
    ]
  in
  match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:[] ~cables with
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
  match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities ~cables with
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

let test_signal_rejects_bad_slots_branches_quorum_and_refs () =
  let planners = must_id "planners" in
  let utilities : (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list =
    [
      (must_id "join-ab", `Join [ "a"; "b" ]);
      (must_id "sw", `Switch [ ("ok", Patchbay_signal.Filter_any) ]);
    ]
  in
  let cables =
    [
      make_cable ~id:"bad-slot"
        ~from_owner:Patchbay_first_class.Mod_tasks
        ~from_port:Patchbay_first_class.Out_task_submitted
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "join-ab"))
        ~to_port:(Patchbay_first_class.In_utility_slot "missing") ();
      make_cable ~id:"bad-branch"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "sw"))
        ~from_port:(Patchbay_first_class.Out_switch_branch "nope")
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox ();
      make_cable ~id:"bad-quorum"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "join-ab"))
        ~from_port:Patchbay_first_class.Out_utility_fire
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
  match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities ~cables with
  | Ok () -> Alcotest.fail "expected validation errors"
  | Error errs ->
      let exists_err pred = List.exists pred errs in
      Alcotest.(check bool)
        "undeclared join slot" true
        (exists_err (function
          | Patchbay_signal.Invalid_jack
              {
                cable_id = "bad-slot";
                error = Patchbay_first_class.Undeclared_join_slot { slot = "missing"; _ };
              } ->
              true
          | _ -> false));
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
    { causes = [];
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
    "Out_all rejects Patch_stalled" false
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_all
       (Patchbay_signal.Patch_stalled None));
  Alcotest.(check bool)
    "Out_stalled matches Patch_stalled" true
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_stalled
       (Patchbay_signal.Patch_stalled None));
  Alcotest.(check bool)
    "Out_all matches non-stall fact" true
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_all f_ok);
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
  let utilities : (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list =
    [ (must_id "g1", `Gate Patchbay_signal.Gate_approval_clear) ]
  in
  let turnless_addon_cables =
    [
      make_cable ~id:"addon-to-gate" ~from_owner:pub
        ~from_port:(Patchbay_first_class.Out_addon_action_completed "publish_card")
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "g1"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
      make_cable ~id:"gate-back-to-addon"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "g1"))
        ~from_port:Patchbay_first_class.Out_utility_fire ~to_target:pub
        ~to_port:(Patchbay_first_class.In_addon_act "publish_card") ();
    ]
  in
  (match
     Patchbay_signal.validate_graph ~patch_id:"p" ~utilities ~cables:turnless_addon_cables
   with
  | Ok () -> Alcotest.fail "expected turnless addon -> gate -> addon cycle to fail"
  | Error errs ->
      Alcotest.(check bool)
        "reports Turnless_async_cycle" true
        (List.exists
           (function
             | Patchbay_signal.Turnless_cycle (Patchbay_first_class.Turnless_async_cycle _) ->
                 true
             | _ -> false)
           errs));
  (* Valid graph: addon -> group -> gate -> addon traverses turn-bearing group *)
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
      make_cable ~id:"group-to-gate"
        ~from_owner:(Patchbay_first_class.Mod_group reviewers)
        ~from_port:Patchbay_first_class.Out_turn_closed
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "g1"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
      make_cable ~id:"gate-back-to-addon"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "g1"))
        ~from_port:Patchbay_first_class.Out_utility_fire ~to_target:pub
        ~to_port:(Patchbay_first_class.In_addon_act "publish_card") ();
    ]
  in
  (match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities ~cables:valid_cables with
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
  (match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:[] ~cables:invalid_cables with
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
  (match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:[] ~cables:goal_cables with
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
  let gate_spec = `Gate Patchbay_signal.Gate_approval_clear in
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
  (* 2. 3-patch cycle via utility: p1: a -> util -> b, p2: b -> c, p3: c -> a *)
  let p1_3 =
    ( "p1",
      [
        make_cable ~id:"au" ~from_owner:a
          ~from_port:(Patchbay_first_class.Out_addon_output "x")
          ~to_target:(Patchbay_first_class.Mod_utility (must_id "u"))
          ~to_port:Patchbay_first_class.In_utility_trigger ();
        make_cable ~id:"ub"
          ~from_owner:(Patchbay_first_class.Mod_utility (must_id "u"))
          ~from_port:Patchbay_first_class.Out_utility_fire ~to_target:b
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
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
  (match union [ p1_3; p2_3; p3_3 ] with
  | Ok () -> Alcotest.fail "expected 3-patch cycle to fail"
  | Error [ Patchbay_first_class.Turnless_async_cycle { patch_ids; path } ] ->
      Alcotest.(check (list string))
        "3-patch sorted patch_ids" [ "p1"; "p2"; "p3" ] patch_ids;
      Alcotest.(check (list string))
        "3-patch witness path scopes utility by patch_id"
        [ "addon:r/a"; "utility:p1/u"; "addon:r/b"; "addon:r/c"; "addon:r/a" ]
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
  (* 4. Same-named utility:u1 in p1 and p2 do NOT collide across patches *)
  let p1_u =
    ( "p1",
      [
        make_cable ~id:"a-u1" ~from_owner:a
          ~from_port:(Patchbay_first_class.Out_addon_output "x")
          ~to_target:(Patchbay_first_class.Mod_utility (must_id "u1"))
          ~to_port:Patchbay_first_class.In_utility_trigger ();
      ] )
  in
  let p2_u =
    ( "p2",
      [
        make_cable ~id:"u1-a"
          ~from_owner:(Patchbay_first_class.Mod_utility (must_id "u1"))
          ~from_port:Patchbay_first_class.Out_utility_fire ~to_target:a
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
  (match union [ p1_u; p2_u ] with
  | Ok () -> ()
  | Error _ ->
      Alcotest.fail "same-named utilities in distinct patches must not collide");
  (* 5. Multi-branch single-patch cycle where earlier acyclic branch hits shared node *)
  let mb_utils =
    [
      (must_id "a0", gate_spec);
      (must_id "shared", gate_spec);
      (must_id "sink", gate_spec);
      (must_id "loop", gate_spec);
    ]
  in
  let mb_cables =
    [
      make_cable ~id:"m1"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "a0"))
        ~from_port:Patchbay_first_class.Out_utility_fire
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "shared"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
      make_cable ~id:"m2"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "shared"))
        ~from_port:Patchbay_first_class.Out_utility_fire
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "sink"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
      make_cable ~id:"m3"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "shared"))
        ~from_port:Patchbay_first_class.Out_utility_fire
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "loop"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
      make_cable ~id:"m4"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "loop"))
        ~from_port:Patchbay_first_class.Out_utility_fire
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "shared"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
    ]
  in
  match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:mb_utils ~cables:mb_cables with
  | Ok () -> Alcotest.fail "expected multi-branch utility cycle to be rejected"
  | Error errs ->
      Alcotest.(check bool)
        "multi-branch single-patch cycle caught" true
        (List.exists
           (function
             | Patchbay_signal.Turnless_cycle
                 (Patchbay_first_class.Combinational_utility_cycle
                   {
                     patch_ids = [ "p" ];
                     path = [ "utility:loop"; "utility:shared"; "utility:loop" ];
                   }) ->
                 true
             | _ -> false)
           errs)

(* --- Layer 2: Patchbay_toml tests --- *)

let must_parse_patch ~id toml =
  match Patchbay_toml.parse_toml ~id toml with
  | Ok doc -> doc
  | Error err ->
      Alcotest.failf "expected valid patch '%s', got %s" id
        (Patchbay_toml.parse_error_to_string err)

let test_patchbay_toml_round_trip () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let planners = must_id "planners" in
  let nested_gate =
    Patchbay_signal.Gate_all
      [
        Patchbay_signal.Gate_approval_clear;
        Patchbay_signal.Gate_not (Patchbay_signal.Gate_group_has_idle builders);
        Patchbay_signal.Gate_goal_phase_is
          { goal_id = "g1"; phase = Patchbay_signal.Goal_executing };
      ]
  in
  let doc : Patchbay_toml.patch_doc =
    {
      id = "build-review-loop";
      name = "빌드-리뷰 루프";
      description = "Full round-trip with \"quotes\"\nand newline";
      enabled = true;
      operator_authority = true;
      archetype = None;
      cover = None;
      mounted =
        [
          must_addr "tool:hourly";
          must_addr "goal:g-42";
          must_addr "utility:release-join";
        ];
      bays =
        [
          {
            id = must_id "intake";
            title = "입구 \"quoted\"";
            modules = [ must_addr "group:builders"; must_addr "domain:tasks" ];
          };
          {
            id = must_id "review";
            title = "review";
            modules =
              [ must_addr "group:reviewers"; must_addr "utility:review-gate" ];
          };
        ];
      utilities =
        [
          (must_id "release-join", `Join [ "build"; "qa"; "docs" ]);
          (must_id "review-gate", `Gate nested_gate);
          ( must_id "verdict-sw",
            `Switch
              [
                ( "ok",
                  Patchbay_signal.Filter_verdict
                    Patchbay_signal.Verdict_approved );
                ( "fix",
                  Patchbay_signal.Filter_verdict
                    Patchbay_signal.Verdict_rejected );
              ] );
        ];
      cables =
        [
          make_cable ~id:"submit-to-review"
            ~from_owner:(Patchbay_first_class.Mod_group builders)
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_group reviewers)
            ~to_port:Patchbay_first_class.In_group_dispatch_one
            ~wake:Patchbay_first_class.Wake_now
            ~filter:(Patchbay_signal.Filter_has_ref Patchbay_first_class.Task_ref)
            ~exclude_actor:true ();
          make_cable ~id:"reject-to-owner"
            ~from_owner:(Patchbay_first_class.Mod_group reviewers)
            ~from_port:Patchbay_first_class.Out_verdict_rejected
            ~to_target:(Patchbay_first_class.Mod_group builders)
            ~to_port:Patchbay_first_class.In_group_route_owner
            ~wake:Patchbay_first_class.Wake_now
            ~filter:
              (Patchbay_signal.Filter_verdict Patchbay_signal.Verdict_rejected)
            ~exclude_actor:true ();
          make_cable ~id:"addon-to-alice"
            ~from_owner:
              (Patchbay_first_class.Mod_addon
                 { run_id = "run1"; installation_id = "wkbl" })
            ~from_port:(Patchbay_first_class.Out_addon_output "boxscore")
            ~to_target:(Patchbay_first_class.Mod_keeper "alice")
            ~to_port:Patchbay_first_class.In_keeper_inbox
            ~wake:Patchbay_first_class.Wake_carry ~exclude_actor:false ();
          make_cable ~id:"domain-to-broadcast"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_group builders)
            ~to_port:Patchbay_first_class.In_group_broadcast
            ~wake:Patchbay_first_class.Wake_at_tick ~exclude_actor:false
            ~gate:(Some Patchbay_signal.Gate_approval_clear) ();
          make_cable ~id:"join-to-planners"
            ~from_owner:(Patchbay_first_class.Mod_utility (must_id "release-join"))
            ~from_port:Patchbay_first_class.Out_utility_fire
            ~to_target:(Patchbay_first_class.Mod_group planners)
            ~to_port:(Patchbay_first_class.In_group_quorum 3)
            ~wake:Patchbay_first_class.Wake_at_tick ~exclude_actor:false ();
          make_cable ~id:"sw-ok-to-slot"
            ~from_owner:(Patchbay_first_class.Mod_utility (must_id "verdict-sw"))
            ~from_port:(Patchbay_first_class.Out_switch_branch "ok")
            ~to_target:(Patchbay_first_class.Mod_utility (must_id "release-join"))
            ~to_port:(Patchbay_first_class.In_utility_slot "qa")
            ~exclude_actor:false ();
        ];
      inserts =
        [
          {
            id = "schema-guard";
            target_scope = `Group builders;
            point =
              Patchbay_signal.Before_tool
                { tool_filter = Some "masc_transition" };
            handler_addon =
              Some
                {
                  run_id = "run1";
                  installation_id = "policy-worker";
                  tool_name = "check_transition";
                };
            gate = Some Patchbay_signal.Gate_approval_clear;
          };
        ];
    }
  in
  let rendered = Patchbay_toml.to_toml_string doc in
  let reparsed = must_parse_patch ~id:"build-review-loop" rendered in
  let rerendered = Patchbay_toml.to_toml_string reparsed in
  Alcotest.(check string) "canonical toml stable" rendered rerendered;
  Alcotest.(check (list string))
    "mounted kept in order"
    [ "tool:hourly"; "goal:g-42"; "utility:release-join" ]
    (List.map Patchbay_first_class.module_addr_to_string reparsed.mounted);
  Alcotest.(check (list (triple string string (list string))))
    "bays kept in order"
    [
      ("intake", "입구 \"quoted\"", [ "group:builders"; "domain:tasks" ]);
      ("review", "review", [ "group:reviewers"; "utility:review-gate" ]);
    ]
    (List.map
       (fun (bay : Patchbay_bay_layout.bay_pin) ->
         ( Patchbay_first_class.slug_to_string bay.id,
           bay.title,
           List.map Patchbay_first_class.module_addr_to_string bay.modules ))
       reparsed.bays);
  Alcotest.(check int) "utilities count" 3 (List.length reparsed.utilities);
  Alcotest.(check int) "cables count" 6 (List.length reparsed.cables);
  Alcotest.(check int) "inserts count" 1 (List.length reparsed.inserts)

let test_scan_refuses_persisted_unproduced_jacks () =
  with_temp_dir (fun config_root ->
    Fs_compat.mkdir_p (Patchbay_toml.patches_dir ~config_root);
    let write id source =
      let toml = Printf.sprintf
          "[patch]\nname = %S\n[[cables]]\nid = \"input\"\nfrom = %S\nto = \"keeper:reader.in.inbox\"\n" id source in
      Out_channel.with_open_bin (Patchbay_toml.patch_file_path ~config_root ~id)
        (fun file -> output_string file toml) in
    let retired = [
      "schedule-failed", "schedule:hours.out.failed";
      "connector", "connector:slack.out.message_received";
      "artifacts", "domain:artifacts.out.artifact_published";
      "candle", "domain:candle.out.payout_recorded";
      "keeper-artifact", "keeper:reporter.out.artifact_published";
      "group-artifact", "group:desk.out.artifact_published" ] in
    write "submitted" "domain:tasks.out.task_submitted";
    write "scheduled" "schedule:hours.out.tick";
    List.iter (fun (id, source) -> write id source) retired;
    let scan = Patchbay_toml.scan_dir ~config_root in
    Alcotest.(check (list string)) "the produced jacks load" ["scheduled"; "submitted"]
      (List.sort String.compare
        (List.map (fun (patch : Patchbay_toml.patch_doc) -> patch.id) scan.active_patches));
    Alcotest.(check (list string)) "each refused endpoint identifies its saved patch"
      (List.sort String.compare (List.map fst retired))
      (List.sort String.compare (List.map (fun (row : Patchbay_toml.refused_patch) ->
         Alcotest.(check bool) "an invalid endpoint is a schema refusal" true
           (row.reason = Patchbay_toml.Refused_invalid_schema);
         row.id_or_file) scan.refused_patches)))

let test_patchbay_toml_strict_rejections () =
  let expect_schema label toml =
    match Patchbay_toml.parse_toml ~id:"p1" toml with
    | Error (Patchbay_toml.Invalid_schema _) -> ()
    | Error other ->
        Alcotest.failf "%s: expected Invalid_schema, got %s" label
          (Patchbay_toml.parse_error_to_string other)
    | Ok _ -> Alcotest.failf "%s: expected failure, got Ok" label
  in
  expect_schema "unknown top-level key" "[patch]\nname = \"x\"\n[foo]\na = 1\n";
  expect_schema "embedded patch id" "[patch]\nid = \"p1\"\nname = \"x\"\n";
  expect_schema "unknown patch key" "[patch]\nname = \"x\"\nextra = 1\n";
  expect_schema "mounted is not an array"
    "[patch]\nname = \"x\"\nmounted = \"keeper:a\"\n";
  expect_schema "mounted address does not parse"
    "[patch]\nname = \"x\"\nmounted = [\"nowhere:a\"]\n";
  expect_schema "mounted names a module twice"
    "[patch]\nname = \"x\"\nmounted = [\"keeper:a\", \"keeper:a\"]\n";
  expect_schema "mounted places an undeclared utility"
    "[patch]\nname = \"x\"\nmounted = [\"utility:nope\"]\n";
  expect_schema "unknown bay key"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b\"\nmodules = [\"keeper:a\"]\nwidth = 2\n";
  expect_schema "bay without modules"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b\"\nmodules = []\n";
  expect_schema "bay id is not a slug"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"Bay One\"\nmodules = [\"keeper:a\"]\n";
  expect_schema "two bays share an id"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b\"\nmodules = [\"keeper:a\"]\n[[bays]]\nid = \"b\"\nmodules = [\"keeper:b\"]\n";
  expect_schema "a module pinned in two bays"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b1\"\nmodules = [\"keeper:a\"]\n[[bays]]\nid = \"b2\"\nmodules = [\"keeper:a\"]\n";
  expect_schema "a bay places an undeclared utility"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b\"\nmodules = [\"utility:nope\"]\n";
  expect_schema "bays is a plain table"
    "[patch]\nname = \"x\"\n[bays]\nid = \"b\"\n";
  (* The keys a patch already had stay readable next to the new ones. *)
  (match
     Patchbay_toml.parse_toml ~id:"p1"
       "[patch]\nname = \"x\"\narchetype = \"pipeline\"\ncover = \"it-studio\"\nmounted = [\"keeper:a\"]\n[[bays]]\nid = \"b\"\nmodules = [\"keeper:b\"]\n"
   with
  | Ok doc ->
      Alcotest.(check int) "mounted next to archetype and cover" 1
        (List.length doc.mounted);
      Alcotest.(check int) "bays next to archetype and cover" 1
        (List.length doc.bays)
  | Error err ->
      Alcotest.failf "archetype, cover, mounted and bays together: %s"
        (Patchbay_toml.parse_error_to_string err));
  expect_schema "unknown cable key"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"keeper:a.in.inbox\"\nbogus = 1\n";
  expect_schema "unknown utility key"
    "[patch]\nname = \"x\"\n[[utilities]]\nid = \"u\"\nkind = \"join\"\nslots = [\"a\"]\ngate = \"true\"\n";
  expect_schema "inserts without operator_authority"
    "[patch]\nname = \"x\"\noperator_authority = false\n[[inserts]]\nid = \"g\"\nscope = \"all\"\npoint = \"before_turn\"\ngate = \"approval_clear\"\n";
  expect_schema "insert missing addon and gate"
    "[patch]\nname = \"x\"\noperator_authority = true\n[[inserts]]\nid = \"g\"\nscope = \"all\"\npoint = \"before_turn\"\n";
  expect_schema "duplicate insert id"
    "[patch]\nname = \"x\"\noperator_authority = true\n[[inserts]]\nid = \"g\"\nscope = \"all\"\npoint = \"before_turn\"\ngate = \"true\"\n[[inserts]]\nid = \"g\"\nscope = \"all\"\npoint = \"before_transition\"\ngate = \"true\"\n";
  expect_schema "bad jack prefix"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"unknown:x.out.all\"\nto = \"keeper:a.in.inbox\"\n";
  expect_schema "bad quorum zero"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.all\"\nto = \"group:g.in.quorum:0\"\n";
  expect_schema "unknown wake mode"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.all\"\nto = \"keeper:a.in.inbox\"\nwake = \"later\"\n"

(* The text of a refused save, for a failure message. *)
let save_error_text = function
  | Patchbay_toml.Save_rejected msg -> msg
  | Patchbay_toml.Save_unproduced_cables errs ->
      errs
      |> List.map Patchbay_toml.unproduced_cable_to_string
      |> String.concat "; "
  | Patchbay_toml.Save_storage_failed { detail; step = _ } -> detail

let test_patchbay_two_tier_authority () =
  let base_doc : Patchbay_toml.patch_doc =
    {
      id = "group-patch";
      name = "Group patch";
      description = "";
      enabled = true;
      operator_authority = false;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:"c1"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "alice")
            ~to_port:Patchbay_first_class.In_keeper_inbox ();
        ];
      inserts = [];
    }
  in
  let guard_insert : Patchbay_signal.insert_binding =
    {
      id = "ins-1";
      target_scope = `All_keepers;
      point = Patchbay_signal.Before_turn;
      handler_addon = None;
      gate = Some Patchbay_signal.Gate_approval_clear;
    }
  in
  let protected_doc =
    { base_doc with operator_authority = true; inserts = [ guard_insert ] }
  in
  let keeper = Patchbay_toml.Keeper "alice" in
  let op = Patchbay_toml.Operator in
  (match
     Patchbay_toml.authorize_write ~caller:keeper ~existing:None
       ~candidate:base_doc
   with
  | Ok () -> ()
  | Error e ->
      Alcotest.failf "keeper should save ordinary patch: %s"
        (Patchbay_toml.auth_error_to_string e));
  (match
     Patchbay_toml.authorize_write ~caller:keeper ~existing:None
       ~candidate:{ base_doc with operator_authority = true }
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not set operator_authority = true");
  (match
     Patchbay_toml.authorize_write ~caller:keeper ~existing:None
       ~candidate:{ base_doc with inserts = [ guard_insert ] }
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not wire [[inserts]]");
  (match
     Patchbay_toml.authorize_write ~caller:op ~existing:None
       ~candidate:{ base_doc with inserts = [ guard_insert ] }
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ ->
      Alcotest.fail
        "even operator must set operator_authority = true when adding [[inserts]]");
  (match
     Patchbay_toml.authorize_write ~caller:op ~existing:None
       ~candidate:protected_doc
   with
  | Ok () -> ()
  | Error e ->
      Alcotest.failf
        "authorize_write lets the operator write a protected insert patch \
         (save_atomic still refuses its [[inserts]], #58026): %s"
        (Patchbay_toml.auth_error_to_string e));
  (match
     Patchbay_toml.authorize_write ~caller:keeper
       ~existing:(Some protected_doc)
       ~candidate:{ base_doc with enabled = false }
   with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not disable/overwrite operator patch");
  (match Patchbay_toml.authorize_delete ~caller:keeper ~existing:protected_doc with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not delete operator patch");
  (match Patchbay_toml.authorize_delete ~caller:keeper ~existing:base_doc with
  | Ok () -> ()
  | Error e ->
      Alcotest.failf "keeper should delete unprotected patch: %s"
        (Patchbay_toml.auth_error_to_string e));
  let act_cable =
    make_cable ~id:"act-1"
      ~from_owner:Patchbay_first_class.Mod_verifier
      ~from_port:Patchbay_first_class.Out_verdict_approved
      ~to_target:
        (Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "pub" })
      ~to_port:(Patchbay_first_class.In_addon_act "publish_card") ()
  in
  let unauth_act_doc = { base_doc with cables = [ act_cable ] } in
  let auth_act_doc =
    { base_doc with operator_authority = true; cables = [ act_cable ] }
  in
  Alcotest.(check bool)
    "base doc has no addon act cable" false
    (Patchbay_toml.has_operator_authority_cable base_doc);
  Alcotest.(check bool)
    "act doc has addon act cable" true
    (Patchbay_toml.has_operator_authority_cable auth_act_doc);
  (match
     Patchbay_toml.authorize_write ~caller:keeper ~existing:None
       ~candidate:unauth_act_doc
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not wire in.act without operator_authority");
  (match
     Patchbay_toml.authorize_write ~caller:keeper ~existing:None
       ~candidate:auth_act_doc
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not wire in.act with operator_authority");
  (match
     Patchbay_toml.authorize_write ~caller:op ~existing:None
       ~candidate:unauth_act_doc
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ ->
      Alcotest.fail
        "operator must set operator_authority = true when adding in.act");
  (match
     Patchbay_toml.authorize_write ~caller:op ~existing:None
       ~candidate:auth_act_doc
   with
  | Ok () -> ()
  | Error e ->
      Alcotest.failf "operator should save in.act patch with authority: %s"
        (Patchbay_toml.auth_error_to_string e));
  (match
     Patchbay_toml.authorize_write ~caller:keeper ~existing:(Some auth_act_doc)
       ~candidate:{ base_doc with enabled = false }
   with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not modify existing in.act patch");
  (match
     Patchbay_toml.authorize_write ~caller:keeper
       ~existing:(Some unauth_act_doc)
       ~candidate:{ base_doc with enabled = false }
   with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "is_protected must guard existing in.act even when flag false");
  (match Patchbay_toml.authorize_delete ~caller:keeper ~existing:auth_act_doc with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not delete existing in.act patch");
  (match Patchbay_toml.authorize_delete ~caller:keeper ~existing:unauth_act_doc with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not delete unflagged in.act patch");
  with_temp_dir (fun config_root ->
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:keeper ~existing:None
           base_doc
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save_atomic failed: %s"
            (save_error_text err));
      let path =
        Patchbay_toml.patch_file_path ~config_root ~id:"group-patch"
      in
      let loaded = must_parse_patch ~id:"group-patch" (Fs_compat.load_file path) in
      Alcotest.(check string) "loaded name" "Group patch" loaded.name)

(* --- Layer 2: Patchbay_engine end-to-end tests --- *)

let task_ref id rev : Patchbay_first_class.payload_ref =
  { kind = Patchbay_first_class.Task_ref; id; revision_digest = rev }

let verification_ref id rev : Patchbay_first_class.payload_ref =
  { kind = Patchbay_first_class.Verification_ref; id; revision_digest = rev }

let woke_keepers effects =
  List.filter_map
    (function
      | Patchbay_engine.Wake_keeper { keeper_name; _ } -> Some keeper_name
      | _ -> None)
    effects

let test_engine_dispatch_one_exclude_actor_and_work_stealing () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let patch =
    must_parse_patch ~id:"review-dispatch"
      {|
[patch]
name = "Dispatch review"

[[cables]]
id = "submit-to-review"
from = "group:builders.out.task_submitted"
to = "group:reviewers.in.dispatch_one"
wake = "now"
when = "has_ref:task"
exclude_actor = true
|}
  in
  let patches = [ patch ] in
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  (* Author "r1" is idle in reviewers but excluded -> picks "r2" *)
  let rosters_idle : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members =
          [
            ("r1", Patchbay_engine.Member_idle);
            ("r2", Patchbay_engine.Member_idle);
            ("r3", Patchbay_engine.Member_idle);
          ];
      };
    ]
  in
  let env1 : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "e1";
      source = Patchbay_first_class.Mod_group builders;
      subject_key = "task-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "task-1" "rev1" ];
      actor = Some "r1";
    }
  in
  let st1, fx1 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject Patchbay_engine.empty_state env1
  in
  Alcotest.(check (list string))
    "excludes author r1 and picks r2" [ "r2" ] (woke_keepers fx1);
  (* Next task with author None round-robins past cursor *)
  let env2 : Patchbay_signal.trigger_envelope =
    {
      env1 with
      event_id = "e2";
      subject_key = "task-2";
      refs = [ task_ref "task-2" "rev1" ];
      actor = Some "r1";
    }
  in
  let st2, fx2 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject st1 env2
  in
  Alcotest.(check (list string)) "round-robin picks r3" [ "r3" ] (woke_keepers fx2);
  (* All eligible reviewers busy -> enqueued into durable group_inboxes *)
  let rosters_busy : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members =
          [
            ("r1", Patchbay_engine.Member_idle);
            ("r2", Patchbay_engine.Member_busy);
            ("r3", Patchbay_engine.Member_busy);
          ];
      };
    ]
  in
  let env3 : Patchbay_signal.trigger_envelope =
    {
      env1 with
      event_id = "e3";
      subject_key = "task-3";
      refs = [ task_ref "task-3" "rev1" ];
      actor = Some "r1";
    }
  in
  let st3, fx3 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_busy
      ~owner_of_subject st2 env3
  in
  (match fx3 with
  | [ Patchbay_engine.Enqueued_group_inbox item ] ->
      Alcotest.(check string) "queued patch_id" "review-dispatch" item.patch_id;
      Alcotest.(check string) "queued task-3" "task-3" item.envelope.subject_key;
      Alcotest.(check (option string))
        "exclude_actor preserved" (Some "r1") item.exclude_actor
  | _ -> Alcotest.fail "expected single Enqueued_group_inbox");
  Alcotest.(check int)
    "inbox depth 1" 1
    (List.length (Patchbay_engine.group_inbox st3 ~group_id:reviewers));
  (* Durable group_inboxes + group_rr_cursor JSON round-trip *)
  let st3_json = Patchbay_engine.state_to_yojson st3 in
  let st3 =
    match Patchbay_engine.state_of_yojson st3_json with
    | Ok restored ->
        Alcotest.(check string)
          "inbox+cursor JSON stable"
          (Yojson.Safe.to_string st3_json)
          (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored));
        restored
    | Error msg -> Alcotest.failf "inbox state_of_yojson failed: %s" msg
  in
  let rec replace_receiver name (json : Yojson.Safe.t) =
    match json with
    | `Assoc fields -> `Assoc (List.map (fun (key, value) ->
        key, if String.equal key "to_jack" then `String name else replace_receiver name value) fields)
    | `List rows -> `List (List.map (replace_receiver name) rows)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> json
  in
  let refuses label target json =
    Alcotest.(check bool) label true
      (Result.is_error (Patchbay_engine.state_of_yojson (replace_receiver target json))) in
  refuses "the original input must address this queue"
    "group:others.in.dispatch_one" st3_json;
  let staged, _ = Patchbay_engine.stage_deliveries ~now:1. ~due_for:(fun _ -> Some 1.) st1 fx1 in
  let wire = Patchbay_engine.state_to_yojson staged in
  Alcotest.(check bool) "a selected group member survives restoration" true
    (Result.is_ok (Patchbay_engine.state_of_yojson wire));
  refuses "another direct recipient cannot claim a group's receipt" "keeper:other.in.inbox" wire;
  refuses "an Add-on jack cannot describe a Keeper delivery" "addon:ops/notify.in.refresh" wire;
  (* Excluded author r1 turning idle must NOT steal own review *)
  let st3b, drained_author =
    Patchbay_engine.drain_group_on_member_idle ~group_id:reviewers
      ~keeper_name:"r1" st3
  in
  Alcotest.(check bool) "author gets None" true (Option.is_none drained_author);
  (* Eligible r3 finishing first steals task-3 *)
  let st4, drained_r3 =
    Patchbay_engine.drain_group_on_member_idle ~group_id:reviewers
      ~keeper_name:"r3" st3b
  in
  (match drained_r3 with
  | Some
      (Patchbay_engine.Wake_keeper
        { keeper_name = "r3"; cable_id = "submit-to-review"; envelope; endpoints; _ }) ->
      Alcotest.(check (option (pair string string))) "the saved group cable is independent of its chosen Keeper"
        (Some ("group:builders.out.task_submitted", "group:reviewers.in.dispatch_one"))
        (Option.map (fun (source,target) ->
           Patchbay_first_class.out_jack_to_string source, Patchbay_first_class.in_jack_to_string target) endpoints);
      Alcotest.(check string) "stole task-3" "task-3" envelope.subject_key
  | _ -> Alcotest.fail "expected Wake_keeper for r3");
  Alcotest.(check int)
    "inbox drained to 0" 0
    (List.length (Patchbay_engine.group_inbox st4 ~group_id:reviewers))

let test_engine_route_owner_broadcast_and_quorum () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let planners = must_id "planners" in
  let patch =
    must_parse_patch ~id:"poly-jacks"
      {|
[patch]
name = "Polyphonic jacks"

[[cables]]
id = "reject-to-owner"
from = "group:reviewers.out.verdict_rejected"
to = "group:builders.in.route_owner"
wake = "now"
when = "verdict:rejected"
exclude_actor = true

[[cables]]
id = "bcast"
from = "domain:tasks.out.task_created"
to = "group:builders.in.broadcast"
wake = "at_tick"
exclude_actor = true

[[cables]]
id = "quorum-2"
from = "domain:tasks.out.task_submitted"
to = "group:planners.in.quorum:2"
wake = "now"
exclude_actor = true
|}
  in
  let patches = [ patch ] in
  let eval_gate _ = true in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = builders;
        members =
          [
            ("b1", Patchbay_engine.Member_idle);
            ("b2", Patchbay_engine.Member_busy);
          ];
      };
      {
        group_id = planners;
        members =
          [
            ("p1", Patchbay_engine.Member_idle);
            ("p2", Patchbay_engine.Member_busy);
            ("p3", Patchbay_engine.Member_idle);
          ];
      };
    ]
  in
  (* Sticky route_owner picks b2 even though b2 is busy *)
  let rej_env : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "r1";
      source = Patchbay_first_class.Mod_group reviewers;
      subject_key = "task-9";
      fact =
        Patchbay_signal.Verification_verdict
          { verdict = Patchbay_signal.Verdict_rejected; producer = None };
      refs = [ verification_ref "v1" "vr1" ];
      actor = Some "rev-a";
    }
  in
  let st1, fx_owner =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> Some "b2")
      Patchbay_engine.empty_state rej_env
  in
  Alcotest.(check (list string)) "sticky owner b2" [ "b2" ] (woke_keepers fx_owner);
  (* Missing owner falls back to dispatch_one (picks idle b1) *)
  let rej_env2 = { rej_env with event_id = "r2"; subject_key = "task-10" } in
  let st2, fx_fb =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> Some "outsider")
      st1 rej_env2
  in
  Alcotest.(check (list string)) "fallback idle b1" [ "b1" ] (woke_keepers fx_fb);
  (* Broadcast excludes actor b1 *)
  let bcast_env : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "bc1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "g-1";
      fact = Patchbay_signal.Task_created;
      refs = [ task_ref "a1" "ar1" ];
      actor = Some "b1";
    }
  in
  let st3, fx_bc =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      st2 bcast_env
  in
  Alcotest.(check (list string)) "broadcast excludes b1" [ "b2" ] (woke_keepers fx_bc);
  (* Quorum:2 picks 2 idle planners p1, p3 *)
  let q_env : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "q1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "qt-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "qt-1" "rev1" ];
      actor = None;
    }
  in
  let st4, fx_q =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      st3 q_env
  in
  Alcotest.(check (list string))
    "quorum prefers idle p1, p3" [ "p1"; "p3" ] (woke_keepers fx_q);
  (* Quorum:2 understaffed when roster has only 1 eligible member *)
  let small_roster : Patchbay_engine.group_roster list =
    [ { group_id = planners; members = [ ("p1", Patchbay_engine.Member_idle) ] } ]
  in
  let q_env2 = { q_env with event_id = "q2"; subject_key = "qt-2" } in
  let st5, fx_under =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:small_roster
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      st4 q_env2
  in
  (match fx_under with
  | [
      Patchbay_engine.Quorum_understaffed
        { required = 2; eligible = 1; cable_id = "quorum-2"; _ };
    ] ->
      ()
  | _ -> Alcotest.fail "expected Quorum_understaffed");
  Alcotest.(check (option string))
    "understaffed does not record sample_hold digest" None
    (Patchbay_engine.last_sample_hold_digest st5 ~patch_id:"poly-jacks"
       ~cable_id:"quorum-2" ~subject_key:"qt-2");
  (* Duplicate roster entries are deduplicated before quorum sizing *)
  let dup_roster : Patchbay_engine.group_roster list =
    [
      {
        group_id = planners;
        members =
          [
            ("p1", Patchbay_engine.Member_idle);
            ("p1", Patchbay_engine.Member_idle);
          ];
      };
    ]
  in
  let _, fx_dup =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:dup_roster
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      st5 { q_env with event_id = "q3"; subject_key = "qt-1" }
  in
  match fx_dup with
  | [
      Patchbay_engine.Quorum_understaffed
        { required = 2; eligible = 1; cable_id = "quorum-2"; _ };
    ] ->
      ()
  | _ ->
      Alcotest.fail
        "expected duplicate roster entry to deduplicate and report Quorum_understaffed before S&H"

let test_engine_sample_and_hold () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let architects = must_id "architects" in
  let patch =
    must_parse_patch ~id:"feedback-loop"
      {|
[patch]
name = "Build-review feedback with stall escalation"

[[cables]]
id = "submit-to-review"
from = "group:builders.out.task_submitted"
to = "group:reviewers.in.dispatch_one"
wake = "now"
when = "has_ref:task"
exclude_actor = true

[[cables]]
id = "stalled-to-architects"
from = "group:reviewers.out.stalled"
to = "group:architects.in.dispatch_one"
wake = "now"
when = "any"
exclude_actor = false
|}
  in
  let patches = [ patch ] in
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members = [ ("rev-1", Patchbay_engine.Member_idle) ];
      };
      {
        group_id = architects;
        members = [ ("arch-1", Patchbay_engine.Member_idle) ];
      };
    ]
  in
  let submit_d1 : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "s1";
      source = Patchbay_first_class.Mod_group builders;
      subject_key = "t1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "t1" "d1" ];
      actor = Some "bob";
    }
  in
  (* 1. Initial submit d1 wakes rev-1 *)
  let st1, fx1 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters ~owner_of_subject
      Patchbay_engine.empty_state submit_d1
  in
  Alcotest.(check (list string)) "initial submit wakes rev-1" [ "rev-1" ]
    (woke_keepers fx1);
  (* 2. Re-submitting UNCHANGED d1 suppresses rev-1 and auto-routes Out_stalled -> arch-1 *)
  let st2, fx2 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters ~owner_of_subject
      st1 { submit_d1 with event_id = "s2" }
  in
  Alcotest.(check (list string))
    "duplicate d1 escalates to arch-1 instead of rev-1" [ "arch-1" ]
    (woke_keepers fx2);
  let emitted_stalled =
    List.exists
      (function
        | Patchbay_engine.Emit_derived_trigger
            { fact = Patchbay_signal.Patch_stalled _; _ } ->
            true
        | _ -> false)
      fx2
  in
  Alcotest.(check bool) "emitted Patch_stalled" true emitted_stalled;
  (* 3. Submitting NEW revision d2 advances and wakes rev-1 *)
  let st3, fx3 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters ~owner_of_subject
      st2 { submit_d1 with event_id = "s3"; refs = [ task_ref "t1" "d2" ] }
  in
  Alcotest.(check (list string)) "new rev d2 wakes rev-1" [ "rev-1" ]
    (woke_keepers fx3);
  let encoded = Patchbay_engine.state_to_yojson st2 in
  let restored = match Patchbay_engine.state_of_yojson encoded with
    | Ok state -> state | Error detail -> Alcotest.fail detail in
  let _, repeated = Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters ~owner_of_subject
    restored { submit_d1 with event_id = "after-restart" } in
  Alcotest.(check int) "a held value emits one escape across restart" 0 (List.length repeated);
  ignore st3

(* Follow the exact wake receipt the engine issued and reopen it through its
   durable codec before constructing the consuming turn. *)
let admitted_wake keeper effects =
  let wakes = List.filter_map (function
    | Patchbay_engine.Wake_keeper wake -> Some wake
    | _ -> None) effects in
  match wakes with
  | [wake] ->
      Alcotest.(check string) "concrete active recipient" keeper wake.keeper_name;
      let wire = Patchbay_engine.wake_receipt_to_yojson (Patchbay_engine.receipt_of_wake wake) in
      let receipt = match Patchbay_engine.wake_receipt_of_yojson wire with
        | Ok r -> r | Error detail -> Alcotest.fail detail in
      Patchbay_engine.admitted_causes ~keeper_name:keeper ~active:true receipt
  | _ -> Alcotest.failf "expected one wake for %s, saw %d" keeper (List.length wakes)

let feedback_stalls effects =
  List.filter_map (function
    | Patchbay_engine.Emit_derived_trigger { fact = Patchbay_signal.Patch_stalled _; source; _ } ->
        Some (Patchbay_first_class.module_addr_to_string source)
    | _ -> None) effects

let close_event keeper id causes =
  let env = Patchbay_producer.envelope (Keeper_turn_closed { event_id = id; keeper_name = keeper }) in
  { env with causes }

let test_causal_direct_loop () =
  let patch = must_parse_patch ~id:"pair" {|
[patch]
name = "pair"
[[cables]]
id = "a-b"
from = "keeper:a.out.turn_closed"
to = "keeper:b.in.inbox"
[[cables]]
id = "b-a"
from = "keeper:b.out.turn_closed"
to = "keeper:a.in.inbox"
|} in
  let step = Patchbay_engine.step_trigger ~patches:[patch] ~rosters:[]
      ~eval_gate:(fun _ -> true) ~owner_of_subject:(fun ~subject_key:_ -> None) in
  let state, first = step Patchbay_engine.empty_state (close_event "a" "start" []) in
  let state, second = step state (close_event "b" "b-turn" (admitted_wake "b" first)) in
  let causes = admitted_wake "a" second in
  let state, held = step state (close_event "a" "a-turn" causes) in
  Alcotest.(check (list string)) "no further wake" [] (woke_keepers held);
  Alcotest.(check (list string)) "B's own stalled output" ["keeper:b"] (feedback_stalls held);
  let state = match Patchbay_engine.state_of_yojson (Patchbay_engine.state_to_yojson state) with
    | Ok state -> state | Error reason -> Alcotest.fail reason in
  let state, repeated = step state (close_event "a" "another-close-id" causes) in
  Alcotest.(check int) "held cause stays quiet across restart" 0 (List.length repeated);
  let submission = Patchbay_producer.envelope
    (Task_moved {event_id = "submission"; task_id = "t1"; goal_ids = [];
                 move = Submitted; revision_digest = "changed-content"; actor = Some "a"}) in
  let productive = Patchbay_engine.roots_of_event submission in
  let _, forwarded = step state (close_event "a" "a-with-output" (productive @ causes)) in
  ignore (admitted_wake "b" forwarded);
  Alcotest.(check (list string)) "a new committed revision crosses the same cable"
    [] (feedback_stalls forwarded)

(* A report may use a real asynchronous receiver. Its answer is new
   evidence but cannot announce the very same stall back to that receiver. *)
let test_stall_feedback_through_fusion () =
  let module E = Patchbay_engine in
  let module S = Patchbay_signal in
  let patch = must_parse_patch ~id:"feedback" {|[patch]
name="Degraded result and its stall report"
operator_authority=true
[[cables]]
id="return"
from="fusion:review.out.degraded"
to="keeper:worker.in.inbox"
wake="now"
exclude_actor=false
[[cables]]
id="report"
from="keeper:worker.out.stalled"
to="fusion:review.in.deliberate"
[[cables]]
id="watch"
from="keeper:worker.out.stalled"
to="keeper:monitor.in.inbox"
wake="carry"
|} in
  let step = E.step_trigger ~patches:[patch] ~rosters:[] ~eval_gate:(fun _ -> true)
    ~owner_of_subject:(fun ~subject_key:_ -> None) in
  let degraded id parents =
    let event_id = "terminal-" ^ id in
    let revision_digest = "evidence-" ^ id in
    Patchbay_producer.envelope (Fusion_finished {
      event_id; preset=must_id "review"; result=Fusion_degraded;
      output_ref={kind=Fusion_run_ref;id;revision_digest};
      subject_key="run/webhook:received";
      subject_ref=Some {kind=Addon_output_ref;id="run/webhook:received";revision_digest="receipt-a"};
      causes=S.derived_output_causes ~parents ~event_id ~revision_digest }) in
  let st, initial = step E.empty_state (degraded "initial" []) in
  let parents = admitted_wake "worker" initial in
  let st, held = step st (degraded "after-close" parents) in
  Alcotest.(check (list string)) "the monitor receives one report" ["monitor"] (woke_keepers held);
  let report = match List.filter_map (function
    | E.Trigger_fusion_deliberate {envelope;_} -> Some envelope
    | _ -> None) held with
    | [event] -> event
    | _ -> Alcotest.fail "the report must reach its Fusion receiver once" in
  let read = function Ok v -> v | Error reason -> Alcotest.fail reason in
  let st = E.state_of_yojson (E.state_to_yojson st) |> read in
  let report = E.envelope_of_yojson ~ctx:"report" (E.envelope_to_yojson report) |> read in
  Alcotest.(check bool) "the saved stall retains its private subject separately from the result" true
    (E.subject_pointer report = Some {kind=Addon_output_ref;id="run/webhook:received";revision_digest="receipt-a"}
     && List.length report.refs = 1);
  let predecessors = report.causes in
  let reply = degraded "answer-to-report" predecessors in
  let st, stopped = step st reply in
  Alcotest.(check int) "a new receipt cannot reopen the same report" 0 (List.length stopped);
  let changed = Patchbay_producer.envelope (Task_moved {
      event_id="new-task";task_id="task-b";move=Submitted;goal_ids=[];
      revision_digest="new-revision"; actor=Some "worker"}) in
  let st, independent = step st (degraded "productive" (reply.causes @ E.roots_of_event changed)) in
  let parents = admitted_wake "worker" independent in
  let _, held_again = step st (degraded "another-close" parents) in
  Alcotest.(check (list string)) "a different input is allowed its own stall" ["keeper:worker"]
    (feedback_stalls held_again)

let test_code_publications_reserve_each_real_recipient () =
  let module E = Patchbay_engine in
  let patch = must_parse_patch ~id:"code-output" {|
[patch]
name = "Code output fan-out"
[[utilities]]
id = "through"
kind = "gate"
gate = "approval_clear"
[[cables]]
id = "tool"
from = "tool:inspect.out.succeeded"
to = "utility:through.in.trigger"
[[cables]]
id = "close"
from = "keeper:maker.out.turn_closed"
to = "utility:through.in.trigger"
[[cables]]
id = "same"
from = "utility:through.out.fire"
to = "keeper:shared.in.inbox"
[[cables]]
id = "idle"
from = "group:makers.out.all_idle"
to = "utility:through.in.trigger"
[[cables]]
id = "idle-only"
from = "group:makers.out.all_idle"
to = "keeper:idle-auditor.in.inbox"
[[cables]]
id = "close-only"
from = "keeper:maker.out.turn_closed"
to = "keeper:auditor.in.inbox"
|} in
  let scope = "maker-turn" in
  let committed : Patchbay_signal.causal_root =
    {root_event_id="actual-code"; revision_digest="tree-change"; visits=[]} in
  let admitted = E.roots_of_event
      (Patchbay_producer.envelope (Task_moved {event_id="task-input"; task_id="work";
         goal_ids=[]; move=Submitted; revision_digest="new"; actor=Some "producer"})) in
  let causes = committed :: admitted in
  let tool id =
    let env = Patchbay_producer.envelope
      (Tool_settled {event_id=id; tool_name="inspect"; outcome=Succeeded; actor=Some "maker"}) in
    {env with causes} in
  let route_next st =
    let source = Option.get (E.first_ready_source st) in
    let st = Option.get (E.take_source st source.sequence) in
    let st, effects = E.step_trigger ~patches:[patch] ~eval_gate:(fun _ -> true)
        ~rosters:[] ~owner_of_subject:(fun ~subject_key:_ -> None) st source.envelope in
    let st, deliveries = E.stage_deliveries ~now:1. ~due_for:(fun _ -> Some 1.) st effects in
    st, deliveries, List.sort String.compare (woke_keepers effects) in
  let route st env = route_next (E.enqueue_source ~code_turn_ref:scope st ~now:1. ~owner:(E.Owner_at_event None) env) in
  let reopen st = Result.get_ok (E.state_of_yojson (E.state_to_yojson st)) in
  let ack st rows = List.fold_left (fun st (row:E.pending_delivery) -> E.settle_delivery st ~id:row.id None) st rows in
  let st, first, receivers = route E.empty_state (tool "first") in
  Alcotest.(check (list string)) "a new code revision reaches the shared cable" ["shared"] receivers;
  let new_revision = {committed with revision_digest="next-tree"} in
  let _, _, received = route (reopen st) {(tool "next") with causes=new_revision :: admitted} in
  Alcotest.(check (list string)) "a genuinely different output crosses the shared cable" ["shared"] received;
  let st, _, duplicates = route (reopen st) (tool "same-code-before-ack") in
  Alcotest.(check (list string)) "a pending wake already owns its actual recipient" [] duplicates;
  let st = ack st first |> reopen in
  let close = close_event "maker" scope causes in
  let group = Patchbay_first_class.validate_slug "makers" |> Result.get_ok in
  let check : E.group_idle_check = {close_id=scope; keeper="maker"; group} in
  let st = E.enqueue_idle_check st check ~now:1. ~order:E.Independent_source
      ~required_board:[] ~required_measurements:[] ~code_turn_ref:(Some scope) close in
  let st, final, receivers = route st close in
  Alcotest.(check (list string)) "after ack and restart a distinct close cable still reaches its recipient"
    ["auditor"] receivers;
  let st = ack st final |> reopen in
  let expected = List.hd (E.pending_idle_checks st) in
  let roster = Some {E.group_id=group;members=["maker",E.Member_idle]} in
  let st, wake = E.decide_idle_check st ~expected ~roster ~complete:true in
  Alcotest.(check bool) "empty group had no inbox item to deliver" true (wake=None);
  let st, again = E.decide_idle_check (reopen st) ~expected ~roster ~complete:true in
  Alcotest.(check bool) "replaying a stale idle decision cannot stage a second effect" true (again=None);
  let st, idle, receivers = route_next st in
  Alcotest.(check (list string)) "idle remembers the earlier shared reservation and can reach its own subscriber"
    ["idle-auditor"] receivers;
  let clean = ack st idle |> reopen |> E.state_to_yojson in
  let turns = match clean with `Assoc fields -> List.assoc "code_turns" fields | _ -> assert false in
  Alcotest.(check bool) "the completed invocation releases its receipt map" true (turns = `List [])


let test_causal_dispatch_one () =
  let patch = must_parse_patch ~id:"workers" {|
[patch]
name = "shared tool"
[[cables]]
id = "read-workers"
from = "tool:inspect.out.succeeded"
to = "group:workers.in.dispatch_one"
exclude_actor = false
|} in
  let gid = must_id "workers" in
  let roster alice bob = [{Patchbay_engine.group_id = gid; members = ["a", alice; "b", bob]}] in
  let step roster = Patchbay_engine.step_trigger ~patches:[patch] ~rosters:roster
      ~eval_gate:(fun _ -> true) ~owner_of_subject:(fun ~subject_key:_ -> None) in
  let call actor id causes =
    let event = Patchbay_producer.envelope
      (Tool_settled {event_id = id; tool_name = "inspect"; outcome = Succeeded; actor = Some actor}) in
    {event with causes} in
  let open Patchbay_engine in
  let both = roster Member_idle Member_idle in
  let historical owner revision =
    roots_of_event (Patchbay_producer.envelope (Task_moved {event_id = owner; task_id = owner;
      goal_ids = []; move = Submitted; revision_digest = revision; actor = Some owner})) in
  let state, _ = step both empty_state (call "a" "older-a" (historical "a" "first")) in
  let state, _ = step both state (call "b" "older-b" (historical "b" "different")) in
  let state, first = step both state (call "a" "external" []) in
  let from_a = admitted_wake "a" first in
  let quorum = {patch with cables = List.map (fun (cable : Patchbay_signal.cable) ->
    {cable with to_jack = {cable.to_jack with port = Patchbay_first_class.In_group_quorum 2}}) patch.cables} in
  let _, quorum_effects = Patchbay_engine.step_trigger ~patches:[quorum] ~rosters:both
      ~eval_gate:(fun _ -> true) ~owner_of_subject:(fun ~subject_key:_ -> None) state
      (call "a" "same-root-quorum" from_a) in
  Alcotest.(check (list string)) "a two-person quorum never delivers a partial new round"
    [] (woke_keepers quorum_effects);
  Alcotest.(check (list string)) "the causal hold on quorum is visible at the group"
    ["group:workers"] (feedback_stalls quorum_effects);
  let pending, effects = step (roster Member_idle Member_busy) state (call "a" "wait" from_a) in
  Alcotest.(check (list string)) "an already visited idle Keeper cannot steal the work" [] (woke_keepers effects);
  let pending, stolen = drain_group_on_member_idle ~group_id:gid ~keeper_name:"a" pending in
  Alcotest.(check bool) "queued event waits for the eligible member" true (Option.is_none stolen);
  let survivors = [{group_id = gid; members = ["a", Member_idle]}] in
  let reconcile ~rosters ~unreadable_members observed current =
    reconcile_group_inboxes ~observed ~rosters ~unreadable_members ~now:2. current in
  let queued st = List.length (group_inbox st ~group_id:gid) in
  Alcotest.(check int) "an empty group can still acquire a recipient" 1
    (queued (reconcile ~rosters:[{group_id=gid; members=[]}] ~unreadable_members:[] pending pending));
  Alcotest.(check int) "an unreadable eligible declaration is preserved" 1
    (queued (reconcile ~rosters:survivors ~unreadable_members:["b"] pending pending));
  let later, _ = step (roster Member_busy Member_busy) pending (call "b" "unrelated" []) in
  let later = reconcile ~rosters:survivors ~unreadable_members:[] pending later in
  Alcotest.(check int) "another pending input remains available" 1 (queued later);
  let _, ready_for_a = drain_group_on_member_idle ~group_id:gid ~keeper_name:"a" later in
  ignore (admitted_wake "a" (Option.to_list ready_for_a));
  let retired = reconcile ~rosters:survivors ~unreadable_members:[] pending pending in
  Alcotest.(check int) "the departed last eligible member leaves no undrainable entry" 0 (queued retired);
  let persisted = Result.get_ok (state_of_yojson (state_to_yojson retired)) in
  let persisted = reconcile ~rosters:survivors ~unreadable_members:[] persisted persisted in
  let stall = Option.get (first_source persisted) in
  Alcotest.(check bool) "durable stall belongs to the actual group" true
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_stalled stall.envelope.fact
     && stall.envelope.source = Patchbay_first_class.Mod_group gid);
  let after = Option.get (take_source persisted stall.sequence) in
  let idle = Option.get (first_source after) in
  Alcotest.(check bool) "retiring the last pending input releases all_idle with its roots" true
    (idle.envelope.fact = Patchbay_signal.Group_all_idle && idle.envelope.causes <> []);
  Alcotest.(check bool) "reconciliation emits each edge once" true
    (Option.is_none (first_source (Option.get (take_source after idle.sequence))));
  let _, ready = drain_group_on_member_idle ~group_id:gid ~keeper_name:"b" pending in
  ignore (admitted_wake "b" (Option.to_list ready));
  let state, second = step both state (call "a" "first-tool" from_a) in
  let from_b = admitted_wake "b" second in
  let state, held = step both state (call "b" "next-tool" from_b) in
  Alcotest.(check (list string)) "two historical values cannot fuel the loop" [] (woke_keepers held);
  Alcotest.(check (list string)) "the group announces once" ["group:workers"] (feedback_stalls held);
  let state, still_held = step both state (call "a" "fresh-tool-id" from_b) in
  Alcotest.(check int) "changing actor or tool event id adds no work" 0 (List.length still_held);
  let _, fresh = step both state (call "b" "real-change" (historical "b" "new-content")) in
  Alcotest.(check int) "new content reaches a member" 1 (List.length (woke_keepers fresh))

(* Real producers choose the task id as their subject. Interleave a second
   Task and a Goal whose id is literally the first Task's id. Only slots for
   the same typed work can release the barrier, also after reopening state. *)
let test_join_business_identity () =
  let cable id src dst =
    Printf.sprintf "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=\"now\"\n" id src dst
  in
  let patch = must_parse_patch ~id:"work-join"
    ({|[patch]
name="Work Join"
[[utilities]]
id="review"
kind="join"
slots=["submitted","approved"]
|} ^ String.concat "\n" [
     cable "submitted" "domain:tasks.out.task_submitted" "utility:review.in.slot:submitted";
     cable "approved" "domain:verifier.out.verdict_approved" "utility:review.in.slot:approved";
     cable "goal" "goal:shared.out.executing" "utility:review.in.slot:approved";
     cable "closed" "keeper:same.out.turn_closed" "utility:review.in.slot:submitted";
     cable "tool" "tool:same.out.succeeded" "utility:review.in.slot:approved";
     cable "release" "utility:review.out.fire" "keeper:reviewer.in.inbox";
   ]) in
  let step state event =
    Patchbay_engine.step_trigger ~patches:[patch] ~rosters:[] ~eval_gate:(fun _ -> true)
      ~owner_of_subject:(fun ~subject_key:_ -> None) state (Patchbay_producer.envelope event)
  in
  let submit task_id = Patchbay_producer.Task_moved
      { event_id = task_id ^ "-s"; task_id; move = Submitted; goal_ids = ["shared"];
        revision_digest = task_id ^ "-r"; actor = Some "maker" } in
  let verdict task_id = Patchbay_producer.Verdict_given
      { event_id = task_id ^ "-v"; task_id; verification_id = task_id ^ "-proof";
        verdict = Verdict_approved; goal_ids = ["shared"]; producer = Some "maker";
        actor = Some "verifier" } in
  let quiet state event =
    let state, effects = step state event in
    Alcotest.(check (list string)) "unrelated or incomplete work waits" [] (woke_keepers effects);
    state in
  let released state task_id =
    let state, effects = step state (verdict task_id) in
    let refs = List.filter_map (function
        | Patchbay_engine.Wake_keeper wake ->
            Alcotest.(check string) "the released Task" task_id wake.envelope.subject_key;
            Some (List.filter_map (fun (r : Patchbay_first_class.payload_ref) ->
                if r.kind = Task_ref then Some r.revision_digest else None) wake.envelope.refs)
        | _ -> None) effects in
    Alcotest.(check (list (list string))) "one wake contains only this Task's two revisions"
      [[task_id ^ "-r"; task_id ^ "-proof"]] refs;
    state in
  let state = quiet Patchbay_engine.empty_state (submit "shared") in
  let state = quiet state (Patchbay_producer.Goal_recorded
      { event_id = "goal-event"; goal_id = "shared"; move = Phase_moved Goal_executing;
        revision_digest = "criterion"; actor = None }) in
  let state = quiet state (submit "second") in
  let reopen state = match Patchbay_engine.state_of_yojson (Patchbay_engine.state_to_yojson state) with
    | Ok state -> state | Error detail -> Alcotest.fail detail in
  let state = released (reopen state) "second" in
  let state = released (reopen state) "shared" in
  let state = quiet state (Patchbay_producer.Keeper_turn_closed { event_id="turn"; keeper_name="same" }) in
  let state = quiet (reopen state) (Patchbay_producer.Tool_settled
      { event_id="tool"; tool_name="same"; outcome=Succeeded; actor=Some "same" }) in
  Alcotest.(check (list string)) "only the Goal is still waiting"
    ["goal:shared"] (List.map (fun (_, _, subject, _) -> subject) (Patchbay_engine.active_joins state))
;;

(* An add-on act fired by a Task's submission completes under that Task: the
   completion carries the Task pointer the act's input named, so a Join that
   waits for the submission and the completion releases once. Without that
   pointer the completion fills a slot under its bare subject name, and the
   Join waits forever. *)
let test_an_act_completion_joins_its_task () =
  let cable id src dst =
    Printf.sprintf "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=\"now\"\n" id src dst
  in
  let patch = must_parse_patch ~id:"act-join"
    ({|[patch]
name="Act Join"
[[utilities]]
id="tested"
kind="join"
slots=["submitted","tested"]
|} ^ String.concat "\n" [
     cable "submitted" "domain:tasks.out.task_submitted" "utility:tested.in.slot:submitted";
     cable "tested" "addon:run1/tester.out.action_completed:test" "utility:tested.in.slot:tested";
     cable "release" "utility:tested.out.fire" "keeper:reviewer.in.inbox";
   ]) in
  let step state event =
    Patchbay_engine.step_trigger ~patches:[patch] ~rosters:[] ~eval_gate:(fun _ -> true)
      ~owner_of_subject:(fun ~subject_key:_ -> None) state event
  in
  let submitted = Patchbay_producer.envelope (Patchbay_producer.Task_moved
      { event_id = "task-7-s"; task_id = "task-7"; move = Submitted; goal_ids = [];
        revision_digest = "task-7-r"; actor = Some "maker" }) in
  let subject_ref = Patchbay_engine.subject_pointer submitted in
  Alcotest.(check (option string)) "the submission points at its Task" (Some "task:task-7")
    (Option.map (fun (pointer : Patchbay_first_class.payload_ref) ->
         Patchbay_first_class.payload_ref_kind_to_string pointer.kind ^ ":" ^ pointer.id) subject_ref);
  let completed subject_ref = Patchbay_producer.envelope (Patchbay_producer.Addon_action_completed
      { event_id = "act-done"; run_id = "run1"; installation_id = "tester"; action_id = "test";
        subject_key = "task-7";
        output_ref = { Patchbay_first_class.kind = Patchbay_first_class.Addon_output_ref;
                       id = "run1/tester:act:test"; revision_digest = "out-1" };
        subject_ref; parents = Patchbay_engine.roots_of_event submitted }) in
  let collision = "run1/tester:act:test" in
  let goal = Some {Patchbay_first_class.kind = Goal_ref; id=collision; revision_digest="criterion"} in
  let answer = { (completed goal) with subject_key=collision } in
  Alcotest.(check bool) "the original Goal can have the same ID as the new action output" true
    (Patchbay_engine.subject_pointer answer = goal);
  let state, effects = step Patchbay_engine.empty_state submitted in
  Alcotest.(check (list string)) "the submission alone waits" [] (woke_keepers effects);
  let _, unkeyed = step state (completed None) in
  Alcotest.(check (list string)) "a completion without the Task pointer fills another subject"
    [] (woke_keepers unkeyed);
  let _, effects = step state (completed subject_ref) in
  Alcotest.(check (list string)) "the completion under the same Task releases the Join once"
    ["reviewer"] (woke_keepers effects)
;;

let test_two_outputs_in_flight_on_one_port () =
  let module E = Patchbay_engine in
  let module P = Patchbay_producer in
  let module FC = Patchbay_first_class in
  let patch = must_parse_patch ~id:"hook-pairs" {|[patch]
name="Join each receipt with its answer"
[[utilities]]
id="relay"
kind="join"
slots=["answer"]
[[utilities]]
id="pair"
kind="join"
slots=["input","result"]
[[cables]]
id="open"
from="addon:run/webhook.out.received"
to="utility:pair.in.slot:input"
[[cables]]
id="reviewed"
from="fusion:review.out.degraded"
to="utility:relay.in.slot:answer"
[[cables]]
id="relayed"
from="utility:relay.out.fire"
to="utility:pair.in.slot:result"
[[cables]]
id="sent"
from="addon:run/notify.out.action_completed:send"
to="utility:pair.in.slot:result"
[[cables]]
id="read"
from="utility:pair.out.fire"
to="keeper:reader.in.inbox"
wake="now"
|} in
  let port = "run/webhook:received" in
  let input token = P.envelope (Addon_output_committed {
    event_id = "receipt-" ^ token; run_id="run"; installation_id="webhook";
    parents=None; output_id="received";
    output_ref={FC.kind=Addon_output_ref; id=port; revision_digest=token} }) in
  let a = input "a" and b = input "b" in
  let review token receipt = P.envelope (Fusion_finished {
    event_id="review-" ^ token; preset=must_id "review"; subject_key=port;
    result=Fusion_degraded; subject_ref=E.subject_pointer receipt;
    output_ref={FC.kind=Fusion_run_ref;id="review-" ^ token;revision_digest="reviewed-" ^ token};
    causes=E.roots_of_event receipt }) in
  let reviewed = review "a" a in
  let sent = P.envelope (Addon_action_completed {
    event_id="send-b"; run_id="run";installation_id="notify";action_id="send";
    subject_key=port; subject_ref=E.subject_pointer b;parents=E.roots_of_event b;
    output_ref={FC.kind=Addon_output_ref;id="run/notify:act:send";revision_digest="sent-b"} }) in
  let step state (event,expected) =
    let state, effects = E.step_trigger ~patches:[patch] ~rosters:[]
        ~eval_gate:(fun _ -> true) ~owner_of_subject:(fun ~subject_key:_ -> None)
        state event in
    let delivered = List.filter_map (function
      | E.Wake_keeper wake ->
          Some (List.map (fun (p:FC.payload_ref) -> p.revision_digest) wake.envelope.refs)
      | _ -> None) effects in
    Alcotest.(check (list (list string))) "each answer meets its original receipt" expected delivered;
    match E.state_of_yojson (E.state_to_yojson state) with
    | Ok reopened -> reopened | Error detail -> Alcotest.fail detail in
  let verify order =
    let state = List.fold_left step E.empty_state order in
    Alcotest.(check int) "neither reply is stranded" 0 (List.length (E.active_joins state)) in
  verify [a,[];b,[];reviewed,[["a";"reviewed-a"]];sent,[["b";"sent-b"]]];
  verify [reviewed,[];sent,[];b,[["b";"sent-b"]];a,[["a";"reviewed-a"]]];
  verify [reviewed,[];review "b" b,[];a,[["a";"reviewed-a"]];b,[["b";"reviewed-b"]]]

let test_join_slot_receives_each_occurrence_once () =
  let cable id source target =
    Printf.sprintf "[[cables]]\nid=%S\nfrom=%S\nto=%S\n" id source target in
  let from_keeper = "keeper:maker.out.verdict_rejected" in
  let from_group = "group:makers.out.verdict_rejected" in
  let patch = must_parse_patch ~id:"review-rounds"
    ({|[patch]
name = "Review rounds"
[[utilities]]
id = "review"
kind = "join"
slots = ["submitted", "rejected"]
[[utilities]]
id = "addresses"
kind = "join"
slots = ["member", "group"]
[[utilities]]
id = "releases"
kind = "join"
slots = ["result"]
|} ^ String.concat "\n" [
      cable "submitted" "domain:tasks.out.task_submitted" "utility:review.in.slot:submitted";
      cable "keeper-review" from_keeper "utility:review.in.slot:rejected";
      cable "group-review" from_group "utility:review.in.slot:rejected";
      cable "member" from_keeper "utility:addresses.in.slot:member";
      cable "group" from_group "utility:addresses.in.slot:group";
      cable "solo" "keeper:alternate.out.verdict_rejected" "utility:addresses.in.slot:member";
      cable "notify" "utility:review.out.fire" "keeper:reviewer.in.inbox";
      cable "review-result" "utility:review.out.fire" "utility:releases.in.slot:result";
      cable "address-result" "utility:addresses.out.fire" "utility:releases.in.slot:result";
      cable "audit" "utility:releases.out.fire" "keeper:auditor.in.inbox";
    ]) in
  let rosters : Patchbay_engine.group_roster list =
    [{ group_id = must_id "makers"; members = ["maker", Member_idle; "colleague", Member_idle] }] in
  let step label expected state event =
    let next, effects = Patchbay_engine.step_trigger ~patches:[patch] ~rosters
        ~eval_gate:(fun _ -> true) ~owner_of_subject:(fun ~subject_key:_ -> None)
        state (Patchbay_producer.envelope event) in
    let wakes = List.filter_map (function
        | Patchbay_engine.Wake_keeper wake ->
            let ids = List.map (fun (root : Patchbay_signal.causal_root) -> root.root_event_id)
                wake.envelope.causes |> List.sort String.compare in
            Some (wake.keeper_name, ids)
        | _ -> None) effects |> List.sort Stdlib.compare in
    Alcotest.(check (list (pair string (list string)))) label expected wakes;
    next in
  let submit event_id producer = Patchbay_producer.Task_moved
      {event_id; task_id="task-7"; move=Submitted; goal_ids=[]; revision_digest=event_id;
       actor=Some producer} in
  let reject event_id producer = Patchbay_producer.Verdict_given
      {event_id; task_id="task-7"; verification_id=event_id; verdict=Verdict_rejected;
       goal_ids=[]; producer=Some producer; actor=Some "verifier"} in
  let reopen state = Patchbay_engine.state_of_yojson (Patchbay_engine.state_to_yojson state)
      |> Result.get_ok in
  let state = step "the first submission waits for a verdict" []
      Patchbay_engine.empty_state (submit "s1" "maker") in
  let state = step "one rejection fills two distinct slots and both separate releases reach the auditor"
      ["auditor", ["r1"]; "auditor", ["r1"; "s1"]; "reviewer", ["r1"; "s1"]]
      state (reject "r1" "maker") in
  let state = step "resubmission cannot reuse the first rejection after restart" []
      (reopen state) (submit "s2" "colleague") in
  let state = step "the group cable alone can release the new submission with its own verdict"
      ["auditor", ["r2"; "s2"]; "reviewer", ["r2"; "s2"]] state (reject "r2" "colleague") in
  (* r2 also filled addresses.group. The next occurrence reaches member
     first, releases that round, then reaches group through its second cable. *)
  let overlapping = reject "r3" "maker" in
  let state = step "the member cable releases the waiting group verdict"
      ["auditor", ["r2"; "r3"]] state overlapping in
  let group_activity = Patchbay_engine.cable_last_activity state ~patch_id:patch.id ~cable_id:"group" in
  Alcotest.(check (option string)) "the later group cable still records its activity"
    (Some (Patchbay_signal.envelope_revision_digest (Patchbay_producer.envelope overlapping)))
    (Option.map (fun (_, digest, _) -> digest) group_activity);
  let state = step "one fresh member verdict waits after restart" []
      (reopen state) (reject "r4" "alternate") in
  ignore (step "a fresh group verdict completes the round with only its own member verdict"
      ["auditor", ["r4"; "r5"]] state (reject "r5" "colleague"))
;;


let test_direct_addon_cue () =
  let module E = Patchbay_engine in
  let module FC = Patchbay_first_class in
  let cable id source target wake =
    Printf.sprintf "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=%S\n" id source target wake
  in
  let input = "addon:show/live.out.return" and inbox = "keeper:host.in.inbox" in
  let header = "[patch]\nname=\"Show\"\n" in
  let reject source target =
    let doc = header ^ cable "direct" source target "steer" in
    match Patchbay_toml.parse_toml ~id:"show" doc with
    | Error (Patchbay_toml.Invalid_graph errors) ->
        Alcotest.(check bool) "steering needs a named output and one Keeper" true
          (List.mem (Patchbay_signal.Invalid_steer_route "direct") errors)
    | Error err -> Alcotest.fail (Patchbay_toml.parse_error_to_string err)
    | Ok _ -> Alcotest.fail "unexpected steering route"
  in
  reject "addon:show/live.out.all" inbox;
  reject "addon:show/live.out.action_completed:send" inbox;
  reject "schedule:alarm.out.tick" inbox;
  reject input "group:hosts.in.dispatch_one";
  let cue = cable "return" input inbox "steer" in
  let ordinary = cable "now" input inbox "now" in
  let model_mode clause =
    let patch = must_parse_patch ~id:"show" (header ^ clause) in
    match patch.cables with
    | [c] -> E.wake_mode_of_cable c
    | _ -> Alcotest.fail "one direct cable expected"
  in
  Alcotest.(check bool) "the model preserves the active-turn cue" false
    (model_mode cue = model_mode ordinary);
  let envelope = Patchbay_producer.envelope (Addon_output_committed {
    event_id = "cue-1"; run_id = "show"; installation_id = "live";
    parents = None; output_id = "return";
    output_ref = { FC.kind = Addon_output_ref; id = "show/live:return"; revision_digest = "break-1" } }) in
  let deliver cables =
    let patch = must_parse_patch ~id:"show" (header ^ cables) in
    let _, effects = E.step_trigger ~patches:[patch] ~eval_gate:(fun _ -> true)
        ~rosters:[] ~owner_of_subject:(fun ~subject_key:_ -> None) E.empty_state envelope in
    match effects with
    | [E.Wake_keeper wake] ->
        let json = E.wake_receipt_to_yojson (E.receipt_of_wake wake) in
        (match E.wake_receipt_of_yojson json with
         | Ok receipt -> wake.wake, receipt
         | Error err -> Alcotest.fail err)
    | _ -> Alcotest.fail "one cue should create exactly one wake"
  in
  List.iter (fun cables ->
      let _, receipt = deliver cables in
      Alcotest.(check bool) "explicit cue survives durable replay" true receipt.steer;
      Alcotest.(check string) "cue wins independently of cable order" "return" receipt.primary.ref_cable_id;
      Alcotest.(check int) "normal delivery keeps its causal visit" 1 (List.length receipt.active_via))
    [cue ^ ordinary; ordinary ^ cue];
  (* Three independently configured cables cover replacement of the
     primary after an earlier merge, including ties and passive paths.
     The declaration order deliberately differs from cable ID order. *)
  let modes = [FC.Wake_steer, 3; FC.Wake_now, 2; FC.Wake_at_tick, 1; FC.Wake_carry, 0] in
  let combinations a b c =
    let choices = ["z", a; "a", b; "m", c] in
    let primary, (mode, _) =
      List.fold_left (fun ((_, (_, prior)) as current) ((_, (_, urgency)) as incoming) ->
        if urgency > prior then incoming else current)
        ("z", a) ["a", b; "m", c]
    in
    let cables = List.map (fun (id, (mode, _)) ->
        cable id input inbox (FC.wake_mode_to_string mode)) choices in
    let chosen, receipt = deliver (String.concat "" cables) in
    Alcotest.(check string) "the selected mode survives the merge"
      (FC.wake_mode_to_string mode) (FC.wake_mode_to_string chosen);
    let secondary = List.filter (fun (id, _) -> not (String.equal id primary)) choices in
    let active = List.filter (fun (_, (m, _)) -> m <> FC.Wake_carry) secondary in
    let sorted rows = List.map fst rows |> List.sort String.compare in
    let ids rows = List.map (fun (c : E.cable_ref) -> c.ref_cable_id) rows in
    Alcotest.(check string) "first strongest cable" primary receipt.primary.ref_cable_id;
    Alcotest.(check bool) "only steer carries a cue" (mode = FC.Wake_steer) receipt.steer;
    Alcotest.(check (list string)) "each other contributor appears once"
      (sorted secondary) (ids receipt.also_via);
    Alcotest.(check (list string)) "only active contributors cause visits"
      (sorted active) (ids receipt.active_via)
  in
  List.iter (fun a -> List.iter (fun b -> List.iter (combinations a b) modes) modes) modes;
  let persisted ?(secondary="") target wake =
    let patch = must_parse_patch ~id:"show" (header ^ cable "signal" input target wake ^ secondary) in
    let rosters : E.group_roster list =
      [{group_id = must_id "hosts"; members = ["host", E.Member_busy]}] in
    let st, effects = E.step_trigger ~patches:[patch] ~eval_gate:(fun _ -> true)
        ~rosters ~owner_of_subject:(fun ~subject_key:_ -> None) E.empty_state envelope in
    let due_for (wake : E.keeper_wake) =
      if FC.equal_wake_mode wake.wake Wake_carry then None else Some 1. in
    let staged, _ = E.stage_deliveries ~now:1. ~due_for st effects in
    E.state_to_yojson staged
  in
  let rec rewrite field update (json : Yojson.Safe.t) =
    match json with
    | `List xs -> `List (List.map (rewrite field update) xs)
    | `Assoc fields -> `Assoc (List.map (fun (name, v) ->
        name, if String.equal name field then update v else rewrite field update v) fields)
    | _ -> json
  in
  let replace field value = rewrite field (fun _ -> `String value) in
  let due t = rewrite "due_at" (fun _ -> `Float t) in
  let accepts description json =
    match E.state_of_yojson (Yojson.Safe.from_string (Yojson.Safe.to_string json)) with
    | Error why -> Alcotest.failf "%s: %s" description why
    | Ok _ -> () in
  let staged = persisted inbox "steer" in
  accepts "original output is recoverable" staged;
  let refuses description json =
    Alcotest.(check bool) description true (Result.is_error (E.state_of_yojson json)) in
  refuses "a new sender cannot claim a saved cue" (replace "from_jack" "addon:show/live.out.other" staged);
  refuses "an indirect route cannot claim a saved cue" (replace "to_jack" "group:hosts.in.dispatch_one" staged);
  refuses "a different Keeper cannot claim a saved cue" (replace "to_jack" "keeper:other.in.inbox" staged);
  let immediate = persisted inbox "now" and tick = persisted inbox "at_tick" in
  let without_jacks json =
    rewrite "pending_deliveries" (function
      | `List [`Assoc fields] ->
          `List [`Assoc (List.remove_assoc "from_jack" (List.remove_assoc "to_jack" fields))]
      | _ -> Alcotest.fail "expected one pending Keeper delivery") json in
  accepts "normal wake" immediate;
  accepts "legacy non-steering rows may lack jacks" (without_jacks immediate);
  refuses "a cue needs both saved jacks" (without_jacks staged);
  refuses "a cue from another installation cannot claim the same output"
    (replace "from_jack" "addon:show/other.out.return" staged);
  refuses "a nonfinite tick is invalid" (due Float.infinity tick);
  refuses "a missing deadline cannot deliver now" (rewrite "due_at" (fun _ -> `Null) immediate);
  accepts "tick off schedules immediately" tick;
  accepts "a later tick is valid" (due 2. tick);
  let passive = persisted ~secondary:(cable "other" input inbox "carry") inbox "carry" in
  accepts "two passive contributors" passive;
  refuses "a passive receipt cannot carry a deadline" (due 1. passive);
  let inject_visit = function
    | `Assoc fields ->
        `Assoc (("active_via", List.assoc "also_via" fields) :: fields)
    | _ -> Alcotest.fail "expected delivery target" in
  refuses "steer cannot be delayed" (due 2. staged);
  refuses "now cannot be backdated" (due 0. immediate);
  refuses "tick cannot precede selection" (due 0. tick);
  refuses "a passive winner cannot have an active contributor" (rewrite "target" inject_visit passive);
  let group = persisted "group:hosts.in.dispatch_one" "now" in
  Alcotest.(check bool) "group wait recovers" true (Result.is_ok (E.state_of_yojson group));
  refuses "a waiting group member cannot acquire a steer" (replace "wake" "steer" group);
  let _, normal = deliver ordinary in
  Alcotest.(check bool) "v1 receipt remains ordinary" false normal.steer;
  let invalid = { normal with steer = true; event = close_event "host" "done" [] } in
  Alcotest.(check bool) "a turn-close cannot steer from a persisted marker" true
    (Result.is_error (E.wake_receipt_of_yojson (E.wake_receipt_to_yojson invalid)))
;;

let test_scheduled_inbox_keeps_one_routing_decision () =
  let module E = Patchbay_engine in
  let get = function Ok value -> value | Error why -> Alcotest.fail why in
  let schedule_id = "radio.am" and occurrence_id = "show-1" and keeper_name = "dj" in
  let envelope = Patchbay_producer.envelope
      (Schedule_due { schedule_id; occurrence_id; keeper_name; message = "Private show notes" }) in
  let patch = must_parse_patch ~id:"radio" {|[patch]
name="Radio"
[[cables]]
id="other"
from="schedule:.radio%2Eam.out.tick"
to="keeper:other.in.inbox"
wake="now"
[[cables]]
id="shared"
from="schedule:.radio%2Eam.out.all"
to="keeper:dj.in.inbox"
wake="carry"
[[cables]]
id="prepare"
from="schedule:.radio%2Eam.out.tick"
to="keeper:dj.in.inbox"
wake="at_tick"
|} in
  let state, effects = E.step_trigger ~patches:[patch] ~eval_gate:(fun _ -> true)
      ~rosters:[] ~owner_of_subject:(fun ~subject_key:_ -> None) E.empty_state envelope in
  let due_for (wake : E.keeper_wake) = match wake.wake with
    | Wake_steer | Wake_now -> Some 5. | Wake_at_tick -> Some 10. | Wake_carry -> None in
  let select = E.scheduled_inbox ~due_for ~needs_reply:true in
  Alcotest.(check bool) "another Keeper cannot claim the routed result" true
    (Result.is_error (select ~keeper_name:"other" effects));
  Alcotest.(check bool) "a reply needs a destination" true
    (Result.is_error (select ~keeper_name []));
  let decision, passive = get (select ~keeper_name effects) in
  Alcotest.(check int) "no second delivery outside the original schedule" 0 (List.length passive);
  let saved = E.note_schedule_routed state ~schedule_id ~occurrence_id decision in
  let encoded = Yojson.Safe.to_string (E.state_to_yojson saved) in
  Alcotest.(check bool) "no private text in the routing checkpoint" false
    (String.includes ~affix:"Private show notes" encoded);
  let restored = get (E.state_of_yojson (Yojson.Safe.from_string encoded)) in
  Alcotest.(check bool) "the next occurrence will consult the current patch" true
    (E.schedule_decision restored ~schedule_id ~occurrence_id:"show-2" = None);
  match E.schedule_decision restored ~schedule_id ~occurrence_id with
  | Some (E.Wake_scheduled_keeper route) ->
      Alcotest.(check (float 0.001)) "the Keeper's tick" 10. route.wake_at;
      Alcotest.(check string) "active cable" "prepare" route.primary_cable.ref_cable_id;
      Alcotest.(check (list string)) "other cable preserved" ["shared"]
        (List.map (fun (c:E.cable_ref) -> c.ref_cable_id) route.other_cables);
      Alcotest.(check bool) "a passive contributor is never active" true (route.active_cables = []);
      Alcotest.(check bool) "refuse an invented active cable" true
        (Result.is_error (E.schedule_wake_of_yojson
            (E.schedule_wake_to_yojson {route with active_cables = [route.primary_cable]})))
  | Some Tick_only | None -> Alcotest.fail "the committed cable was lost during reload"

let test_fusion_terminal_custody_and_join () =
  let module E = Patchbay_engine in
  let module FC = Patchbay_first_class in
  let module S = Patchbay_signal in
  let get = function Ok value -> value | Error why -> Alcotest.fail why in
  let origin = Patchbay_producer.envelope (Task_moved {event_id="task-7-s";task_id="task-7";
    move=Submitted;goal_ids=[];revision_digest="task-7-r";actor=Some "maker"}) in
  let result = Patchbay_producer.envelope (Fusion_finished {event_id="terminal-7";preset=must_id "review";
    subject_key=origin.subject_key;subject_ref=E.subject_pointer origin;result=S.Fusion_settled;
    output_ref={FC.kind=Fusion_run_ref;id="run-7";revision_digest="evidence-7"};causes=[]}) in
  let patch = must_parse_patch ~id:"terminal" {|[patch]
name="Final result"
operator_authority=true
[[cables]]
id="refresh"
from="fusion:review.out.settled"
to="addon:desk/composer.in.refresh"
|} in
  let reopen st = get (E.state_of_yojson (E.state_to_yojson st)) in
  let retained = E.retain_terminal_source E.empty_state ~now:1. result |> get |> reopen in
  let addon = Patchbay_producer.envelope (Addon_action_completed {
    event_id="pb-addon-act-" ^ String.make 64 'a';parents=[];
    run_id="desk";installation_id="composer";action_id="publish";
    subject_key=origin.subject_key;subject_ref=E.subject_pointer origin;
    output_ref={FC.kind=Addon_output_ref;id="desk/composer:act:publish";revision_digest="action-7"}}) in
  let both = E.retain_terminal_source retained ~now:2. addon |> get |> reopen in
  let fields = E.state_to_yojson both |> Yojson.Safe.Util.to_assoc in
  let family key = List.assoc key fields |> Yojson.Safe.Util.to_list in
  Alcotest.(check int) "the existing v3 Fusion section keeps its original custody" 1
    (List.length (family "fusion_sources"));
  Alcotest.(check int) "Add-on custody shares the state but retains its typed wire family" 1
    (List.length (family "addon_terminal_sources"));
  List.iter (fun (key,wrong) ->
    let changed = `Assoc ((key,`List wrong)::List.remove_assoc key fields) in
    Alcotest.(check bool) "the strict decoder refuses a terminal in the other producer's section" true
      (Result.is_error (E.state_of_yojson changed)))
    ["fusion_sources",family "addon_terminal_sources";
     "addon_terminal_sources",family "fusion_sources"];
  Alcotest.(check bool) "each family still identifies the original queued event after reopen" true
    (E.state_to_yojson both = E.state_to_yojson (reopen both));
  let missing_custody = E.state_to_yojson retained |> Yojson.Safe.Util.to_assoc
      |> List.remove_assoc "fusion_sources" in
  Alcotest.(check bool) "a queued terminal requires its producer custody" true
    (Result.is_error (E.state_of_yojson (`Assoc missing_custody)));
  let same = E.retain_terminal_source retained ~now:2. result |> get in
  Alcotest.(check bool) "reoffering unacknowledged output retains one queue entry" true
    (E.state_to_yojson same = E.state_to_yojson retained);
  (match E.retain_terminal_source retained ~now:2. {result with subject_key="other"} with
   | Error _ -> () | Ok _ -> Alcotest.fail "same terminal identity accepted different content");
  let pending = Option.get (E.first_ready_source same) in
  let st = Option.get (E.take_source same pending.sequence) in
  let st,effects = E.step_trigger ~patches:[patch] ~eval_gate:(fun _ -> true) ~rosters:[]
    ~owner_of_subject:(fun ~subject_key:_ -> None) st result in
  let st,rows = E.stage_deliveries ~now:1. ~due_for:(fun _ -> None) st effects in
  let st = E.note_terminal_source_routed st ~event:result ~deliveries:rows |> reopen in
  let original = List.hd rows in
  let st,children = E.bind_refresh_instances st ~id:original.id ["first-instance";"second-instance"] in
  let st = reopen st in
  Alcotest.(check bool) "refresh fanout does not acknowledge the terminal" false
    (E.terminal_source_ready st ~event_id:result.event_id);
  let first = List.hd children and second = List.nth children 1 in
  let st = E.settle_delivery st ~id:first.id None |> reopen in
  Alcotest.(check bool) "one receiver still owns the unacknowledged terminal" false
    (E.terminal_source_ready st ~event_id:result.event_id);
  Alcotest.(check int) "an earlier receiver ACK cannot finish its producer" 0
    (List.length (E.ready_terminal_sources ~delivery_id:first.id st));
  let st = E.settle_delivery st ~id:second.id None |> reopen in
  Alcotest.(check bool) "all actual instance ACKs finish delivery custody" true
    (E.terminal_source_ready st ~event_id:result.event_id);
  Alcotest.(check (list string)) "the last actual child ACK identifies its original producer" [result.event_id]
    (E.ready_terminal_sources ~delivery_id:second.id st |> List.map (fun (event:Patchbay_signal.trigger_envelope) -> event.event_id));
  Alcotest.(check int) "the replaced refresh reservation cannot stand in for a child ACK" 0
    (List.length (E.ready_terminal_sources ~delivery_id:original.id st));
  let joined = must_parse_patch ~id:"join-terminal" {|[patch]
name="Join result with original Task"
[[utilities]]
id="reviewed"
kind="join"
slots=["work","review"]
[[cables]]
id="work"
from="domain:tasks.out.task_submitted"
to="utility:reviewed.in.slot:work"
[[cables]]
id="review"
from="fusion:review.out.settled"
to="utility:reviewed.in.slot:review"
[[cables]]
id="read"
from="utility:reviewed.out.fire"
to="keeper:reader.in.inbox"
|} in
  let step st event = E.step_trigger ~patches:[joined] ~eval_gate:(fun _ -> true) ~rosters:[]
    ~owner_of_subject:(fun ~subject_key:_ -> None) st event in
  let st,_ = step E.empty_state origin in
  let _,effects = step (reopen st) result in
  Alcotest.(check (list string)) "Fusion preserves business correlation without republishing input payload"
    ["reader"] (woke_keepers effects);
  Alcotest.(check (list string)) "published payload is only exact Fusion evidence" ["run-7"]
    (List.map (fun (ref_:FC.payload_ref) -> ref_.id) result.refs)

let test_engine_join_gate_switch_and_json_round_trip () =
  let reviewers = must_id "reviewers" in
  let patch =
    must_parse_patch ~id:"utilities-e2e"
      {|
[patch]
name = "Join, gate, and switch"

[[utilities]]
id = "release-join"
kind = "join"
slots = ["build", "qa", "docs"]

[[utilities]]
id = "ok-gate"
kind = "gate"
gate = "approval_clear"

[[utilities]]
id = "verdict-sw"
kind = "switch"
branches = ["ok=verdict:approved", "fix=verdict:rejected"]

[[cables]]
id = "build-slot"
from = "keeper:ci-bot.out.task_submitted"
to = "utility:release-join.in.slot:build"
wake = "now"

[[cables]]
id = "qa-slot"
from = "keeper:qa-bot.out.task_submitted"
to = "utility:release-join.in.slot:qa"
wake = "now"

[[cables]]
id = "docs-slot"
from = "keeper:doc-bot.out.task_submitted"
to = "utility:release-join.in.slot:docs"
wake = "now"

[[cables]]
id = "join-out"
from = "utility:release-join.out.fire"
to = "utility:ok-gate.in.trigger"
wake = "now"

[[cables]]
id = "gate-out"
from = "utility:ok-gate.out.fire"
to = "keeper:release-mgr.in.inbox"
wake = "now"

[[cables]]
id = "verdict-in"
from = "group:reviewers.out.all"
to = "utility:verdict-sw.in.trigger"
wake = "now"

[[cables]]
id = "sw-fix"
from = "utility:verdict-sw.out.branch:fix"
to = "keeper:fixer.in.inbox"
wake = "now"
|}
  in
  let patches = [ patch ] in
  let eval_gate _ = true in
  let rosters = [] in
  let owner_of_subject ~subject_key:_ = None in
  let check_prog label st expected =
    let got =
      Patchbay_engine.join_progress ~patches st ~patch_id:"utilities-e2e"
        ~utility_id:(must_id "release-join") ~subject:(Patchbay_engine.Referenced_subject (Patchbay_first_class.Task_ref, "rel-1"))
    in
    Alcotest.(check (pair int int)) label expected got
  in
  let mk_art bot ev aid =
    { causes = [];
      Patchbay_signal.event_id = ev;
      source = Patchbay_first_class.Mod_keeper bot;
      subject_key = "rel-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref aid ("sha-" ^ aid) ];
      actor = Some bot;
    }
  in
  check_prog "initial 0/3" Patchbay_engine.empty_state (0, 3);
  let st1, fx1 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters ~owner_of_subject
      Patchbay_engine.empty_state (mk_art "ci-bot" "e1" "build-pkg")
  in
  Alcotest.(check int) "no fire at 1/3" 0 (List.length fx1);
  check_prog "after build 1/3" st1 (1, 3);
  let st2, fx2 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters ~owner_of_subject
      st1 (mk_art "qa-bot" "e2" "qa-report")
  in
  Alcotest.(check int) "no fire at 2/3" 0 (List.length fx2);
  check_prog "after qa 2/3" st2 (2, 3);
  (* Switch routes rejected verdict to fixer *)
  let st2b, fx_sw =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters ~owner_of_subject
      st2
      { causes = [];
        event_id = "v-rej";
        source = Patchbay_first_class.Mod_group reviewers;
        subject_key = "rel-1";
        fact =
          Patchbay_signal.Verification_verdict
            { verdict = Patchbay_signal.Verdict_rejected; producer = None };
        refs = [ verification_ref "v1" "vr1" ];
        actor = Some "rev-a";
      }
  in
  Alcotest.(check (list string)) "switch fix branch" [ "fixer" ]
    (woke_keepers fx_sw);
  (* JSON state round-trip while barrier is at [2/3] with sample_hold populated *)
  let json = Patchbay_engine.state_to_yojson st2b in
  let st_restored =
    match Patchbay_engine.state_of_yojson json with
    | Ok s -> s
    | Error msg -> Alcotest.failf "state_of_yojson failed: %s" msg
  in
  Alcotest.(check string)
    "canonical JSON round-trip"
    (Yojson.Safe.to_string json)
    (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson st_restored));
  check_prog "restored 2/3" st_restored (2, 3);
  (* Unknown field in JSON rejected strictly *)
  (match json with
  | `Assoc fields -> (
      match
        Patchbay_engine.state_of_yojson (`Assoc (("extra", `Bool true) :: fields))
      with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "expected unknown JSON field rejection")
  | _ -> Alcotest.fail "expected JSON object");
  (* 3rd slot completes barrier, emits bundled Barrier_released with all 3 refs, passes Gate -> release-mgr *)
  let st3, fx3 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters ~owner_of_subject
      st_restored (mk_art "doc-bot" "e3" "release-notes")
  in
  check_prog "cleared after release 0/3" st3 (0, 3);
  Alcotest.(check (list string))
    "woke release-mgr via gate" [ "release-mgr" ] (woke_keepers fx3);
  let bundled_ref_ids =
    List.find_map
      (function
        | Patchbay_engine.Emit_derived_trigger
            { fact = Patchbay_signal.Barrier_released _; refs; _ } ->
            Some (List.map (fun (r : Patchbay_first_class.payload_ref) -> r.id) refs)
        | _ -> None)
      fx3
  in
  Alcotest.(check (option (list string)))
    "bundled 3 Task refs in slot order"
    (Some [ "build-pkg"; "qa-report"; "release-notes" ])
    bundled_ref_ids

let test_patchbay_toml_tool_and_addon_jacks () =
  let raw =
    {|
[patch]
name = "Tool and bidirectional addon wiring"
operator_authority = true

[[cables]]
id = "tool-refresh"
from = "tool:masc_transition.out.succeeded"
to = "addon:run1/wkbl.in.refresh"
wake = "now"
when = "tool:masc_transition"
exclude_actor = false

[[cables]]
id = "tool-called-audit"
from = "tool:masc_transition.out.called"
to = "keeper:auditor.in.inbox"
wake = "carry"
exclude_actor = false

[[cables]]
id = "tool-failed-alert"
from = "tool:masc_transition.out.failed"
to = "keeper:oncall.in.inbox"
wake = "now"
exclude_actor = false

[[cables]]
id = "publish-card-act"
from = "domain:tasks.out.task_submitted"
to = "addon:run1/pub.in.act:publish_card"
wake = "now"
exclude_actor = false

[[cables]]
id = "action-done-review"
from = "addon:run1/pub.out.action_completed:publish_card"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = true
|}
  in
  let doc = must_parse_patch ~id:"tool-addon-wiring" raw in
  let rendered = Patchbay_toml.to_toml_string doc in
  let reparsed = must_parse_patch ~id:"tool-addon-wiring" rendered in
  Alcotest.(check string)
    "tool/addon canonical toml stable" rendered
    (Patchbay_toml.to_toml_string reparsed);
  Alcotest.(check int) "5 cables parsed" 5 (List.length reparsed.cables);
  Alcotest.(check bool)
    "has_operator_authority_cable true" true
    (Patchbay_toml.has_operator_authority_cable reparsed);
  (* Reject tool: as to_jack.target (output-only module) *)
  (match
     Patchbay_toml.parse_toml ~id:"bad-tool-target"
       "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"tool:masc_transition.in.refresh\"\n"
   with
  | Error (Patchbay_toml.Invalid_schema msg) ->
      Alcotest.(check string)
        "the refusal names the output-only module"
        "[[cables]][0].to: tool:masc_transition is output-only and has no In jacks"
        msg
  | Error other ->
      Alcotest.failf "expected Invalid_schema for a tool in jack, got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "expected tool: as to_jack.target to be rejected");
  let expect_schema label toml =
    match Patchbay_toml.parse_toml ~id:"bad-schema" toml with
    | Error (Patchbay_toml.Invalid_schema _) -> ()
    | Error other ->
        Alcotest.failf "%s: expected Invalid_schema, got %s" label
          (Patchbay_toml.parse_error_to_string other)
    | Ok _ -> Alcotest.failf "%s: expected Invalid_schema, got Ok" label
  in
  expect_schema "blank tool name"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"tool:  .out.called\"\nto = \"addon:run1/wkbl.in.refresh\"\n";
  expect_schema "invalid tool out port"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"tool:masc_transition.out.task_submitted\"\nto = \"addon:run1/wkbl.in.refresh\"\n";
  expect_schema "blank addon action_completed"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"addon:run1/pub.out.action_completed: \"\nto = \"keeper:alice.in.inbox\"\n";
  expect_schema "blank addon act"
    "[patch]\nname = \"x\"\noperator_authority = true\n[[cables]]\nid = \"c\"\nfrom = \"tool:masc_transition.out.succeeded\"\nto = \"addon:run1/pub.in.act:\"\n";
  expect_schema "in.act requires operator_authority = true"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"addon:run1/pub.in.act:publish_card\"\n";
  ignore
    (must_parse_patch ~id:"address-boundaries"
       "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"goal:release.out.one 1.out.completed\"\nto = \"keeper:dev.in.one.in.inbox\"\n");
  expect_schema "padded Goal id"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"goal:release .out.completed\"\nto = \"keeper:alice.in.inbox\"\n";
  expect_schema "tool name with '.'"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"tool:fs.read.out.succeeded\"\nto = \"keeper:alice.in.inbox\"\n";
  expect_schema "addon output_id with '.'"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"addon:run1/pub.out.report.v1\"\nto = \"keeper:alice.in.inbox\"\n";
  expect_schema "utility id that is not a slug"
    "[patch]\nname = \"x\"\n[[utilities]]\nid = \"join_a\"\nkind = \"join\"\nslots = [\"a\", \"b\"]\n";
  (* A slot or branch no jack can name is refused where it is declared. *)
  expect_schema "join slot with '.'"
    "[patch]\nname = \"x\"\n[[utilities]]\nid = \"j\"\nkind = \"join\"\nslots = [\"a.b\", \"c\"]\n";
  expect_schema "switch branch with '.'"
    "[patch]\nname = \"x\"\n[[utilities]]\nid = \"sw\"\nkind = \"switch\"\nbranches = [\"ok.x=verdict:approved\", \"fix=verdict:rejected\"]\n";
  ignore
    (must_parse_patch ~id:"plain-utilities"
       "[patch]\nname = \"x\"\n[[utilities]]\nid = \"j\"\nkind = \"join\"\nslots = [\"a\", \"b\"]\n[[utilities]]\nid = \"sw\"\nkind = \"switch\"\nbranches = [\"ok=verdict:approved\", \"fix=verdict:rejected\"]\n");
  (* in.route_owner sends to the owner of a task, so its source has to carry
     a task pointer. *)
  let route_owner_from source =
    Patchbay_toml.parse_toml ~id:"route-owner"
      (Printf.sprintf
         "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"%s\"\nto = \"group:reviewers.in.route_owner\"\n"
         source)
  in
  (match route_owner_from "group:builders.out.all_idle" with
  | Error
      (Patchbay_toml.Invalid_graph
        [
          Patchbay_signal.Invalid_jack
            {
              cable_id = "c";
              error = Patchbay_first_class.Disjoint_payload_refs _;
            };
        ]) ->
      ()
  | Error other ->
      Alcotest.failf "route_owner without a task pointer: got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ ->
      Alcotest.fail "route_owner from a source with no task pointer was accepted");
  (match route_owner_from "domain:tasks.out.task_submitted" with
  | Ok _ -> ()
  | Error err ->
      Alcotest.failf "route_owner from a task source: %s"
        (Patchbay_toml.parse_error_to_string err))

let test_engine_tool_addon_actuation_and_json_round_trip () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let architects = must_id "architects" in
  let patch =
    must_parse_patch ~id:"tool-addon-e2e"
      {|
[patch]
name = "Tools and bidirectional addon routing"
operator_authority = true

[[cables]]
id = "tool-refresh"
from = "tool:masc_transition.out.succeeded"
to = "addon:run1/wkbl.in.refresh"
wake = "now"
when = "tool:masc_transition"
exclude_actor = false

[[cables]]
id = "tool-failed-queue"
from = "tool:masc_transition.out.failed"
to = "group:reviewers.in.dispatch_one"
wake = "now"
when = "tool:masc_transition"
exclude_actor = false

[[cables]]
id = "tool-ok-queue"
from = "tool:masc_transition.out.succeeded"
to = "group:reviewers.in.dispatch_one"
wake = "carry"
when = "tool:masc_transition"
exclude_actor = false

[[cables]]
id = "builder-act-pub"
from = "group:builders.out.task_submitted"
to = "addon:run1/pub.in.act:publish_card"
wake = "now"
exclude_actor = false

[[cables]]
id = "builder-stalled-esc"
from = "group:builders.out.stalled"
to = "group:architects.in.dispatch_one"
wake = "now"
exclude_actor = false

[[cables]]
id = "pub-done-review"
from = "addon:run1/pub.out.action_completed:publish_card"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = false
|}
  in
  let patches = [ patch ] in
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  let rosters_idle : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members = [ ("rev-1", Patchbay_engine.Member_idle) ];
      };
      {
        group_id = architects;
        members = [ ("arch-1", Patchbay_engine.Member_idle) ];
      };
    ]
  in
  let rosters_busy : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members = [ ("rev-1", Patchbay_engine.Member_busy) ];
      };
      {
        group_id = architects;
        members = [ ("arch-1", Patchbay_engine.Member_idle) ];
      };
    ]
  in
  (* 1. tool:masc_transition.out.succeeded -> Trigger_addon_refresh *)
  let tool_ok_env : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "te-1";
      source = Patchbay_first_class.Mod_tool "masc_transition";
      subject_key = "task-42";
      fact = Patchbay_signal.Tool_succeeded { tool_name = "masc_transition" };
      refs = [ task_ref "task-42" "rev-1" ];
      actor = Some "bob";
    }
  in
  let st1, fx1 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_busy
      ~owner_of_subject Patchbay_engine.empty_state tool_ok_env
  in
  let has_refresh fx =
    List.exists
      (function
        | Patchbay_engine.Trigger_addon_refresh
            { run_id = "run1"; installation_id = "wkbl"; cable_id = "tool-refresh"; _ }
          ->
            true
        | _ -> false)
      fx
  in
  Alcotest.(check bool) "emits Trigger_addon_refresh" true (has_refresh fx1);
  Alcotest.(check (option string))
    "records sample_hold digest for addon refresh"
    (Some "task:7:task-42@5:rev-1")
    (Patchbay_engine.last_sample_hold_digest st1 ~patch_id:"tool-addon-e2e"
       ~cable_id:"tool-refresh" ~subject_key:"task-42");
  (* 2. Duplicate digest on tool-refresh suppresses Trigger_addon_refresh and emits Patch_stalled *)
  let st2, fx2 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_busy
      ~owner_of_subject st1 { tool_ok_env with event_id = "te-2" }
  in
  Alcotest.(check bool) "duplicate refresh suppressed" false (has_refresh fx2);
  let has_stalled fx =
    List.exists
      (function
        | Patchbay_engine.Emit_derived_trigger
            { fact = Patchbay_signal.Patch_stalled _; _ } ->
            true
        | _ -> false)
      fx
  in
  Alcotest.(check bool) "duplicate refresh emits Patch_stalled" true
    (has_stalled fx2);
  (* 3. Advancing digest re-enables Trigger_addon_refresh *)
  let st3, fx3 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject st2
      { tool_ok_env with event_id = "te-3"; refs = [ task_ref "task-42" "rev-2" ] }
  in
  Alcotest.(check bool) "new digest fires Trigger_addon_refresh" true
    (has_refresh fx3);
  (* 4. group:builders.out.task_submitted -> Trigger_addon_act + S&H out.stalled escalation *)
  let art_env : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "ae-1";
      source = Patchbay_first_class.Mod_group builders;
      subject_key = "card-7";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "card-7" "sha-1" ];
      actor = Some "bob";
    }
  in
  let st4, fx4 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject st3 art_env
  in
  let extract_acts fx =
    List.filter_map
      (function
        | Patchbay_engine.Trigger_addon_act
            {
              patch_id;
              authority;
              run_id;
              installation_id;
              action_id;
              subject_key;
              revision_digest;
              request_id;
              cable_id;
              endpoints = _;
              envelope = _;
            } ->
            Some
              ( patch_id,
                authority,
                run_id,
                installation_id,
                action_id,
                subject_key,
                revision_digest,
                request_id,
                cable_id )
        | Patchbay_engine.Wake_keeper _
        | Patchbay_engine.Enqueued_group_inbox _
        | Patchbay_engine.Emit_derived_trigger _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_fusion_deliberate _
        | Patchbay_engine.Trigger_addon_refresh _ ->
            None)
      fx
  in
  let act4_req_id =
    match extract_acts fx4 with
    | [
        ( patch_id,
          authority,
          run_id,
          installation_id,
          action_id,
          subject_key,
          revision_digest,
          request_id,
          cable_id );
      ] ->
        Alcotest.(check string) "act patch_id" "tool-addon-e2e" patch_id;
        Alcotest.(check bool) "act authority is Operator_declared" true
          (match authority with Patchbay_engine.Operator_declared -> true);
        Alcotest.(check string) "act run_id" "run1" run_id;
        Alcotest.(check string) "act installation_id" "pub" installation_id;
        Alcotest.(check string) "act action_id" "publish_card" action_id;
        Alcotest.(check string) "act cable_id" "builder-act-pub" cable_id;
        Alcotest.(check string) "act subject_key" "card-7" subject_key;
        Alcotest.(check string) "act revision_digest"
          "task:6:card-7@5:sha-1" revision_digest;
        Alcotest.(check bool) "act request_id has patchbay: prefix" true
          (String.starts_with ~prefix:"patchbay:" request_id);
        Alcotest.(check int) "act request_id sha256 hex length" (9 + 64)
          (String.length request_id);
        request_id
    | other ->
        Alcotest.failf "expected exactly 1 Trigger_addon_act, got %d"
          (List.length other)
  in
  let _, fx4_fresh =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject Patchbay_engine.empty_state
      { art_env with event_id = "ae-replay-after-restart" }
  in
  (match extract_acts fx4_fresh with
  | [ (_, _, _, _, _, _, _, fresh_req_id, _) ] ->
      Alcotest.(check string)
        "deterministic request_id across fresh states" act4_req_id fresh_req_id
  | other ->
      Alcotest.failf "expected 1 fresh Trigger_addon_act, got %d"
        (List.length other));
  let _, fx4_next_rev =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject Patchbay_engine.empty_state
      { art_env with event_id = "ae-rev2"; refs = [ task_ref "card-7" "sha-2" ] }
  in
  (match extract_acts fx4_next_rev with
  | [ (_, _, _, _, _, _, _, rev2_req_id, _) ] ->
      Alcotest.(check bool)
        "distinct request_id for distinct revision" false
        (String.equal act4_req_id rev2_req_id)
  | other ->
      Alcotest.failf "expected 1 rev2 Trigger_addon_act, got %d"
        (List.length other));
  let has_act fx = extract_acts fx <> [] in
  let st5, fx5 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject st4 { art_env with event_id = "ae-2" }
  in
  Alcotest.(check bool) "duplicate addon act suppressed" false (has_act fx5);
  Alcotest.(check (list string))
    "addon act stall escalates via out.stalled to arch-1" [ "arch-1" ]
    (woke_keepers fx5);
  (* 4b. Re-injected Patch_stalled cannot fire out.all -> in.act / in.refresh *)
  let stall_guard_patch =
    must_parse_patch ~id:"stall-reentry-guard"
      {|
[patch]
name = "Stall re-entry guard"
operator_authority = true

[[cables]]
id = "addon-all-to-act"
from = "addon:run1/wkbl.out.all"
to = "addon:run1/pub.in.act:publish_card"
wake = "now"

[[cables]]
id = "group-all-to-refresh"
from = "group:builders.out.all"
to = "addon:run1/wkbl.in.refresh"
wake = "now"

[[cables]]
id = "group-stalled-esc"
from = "group:builders.out.stalled"
to = "group:architects.in.dispatch_one"
wake = "now"
|}
  in
  let _, fx_stall_addon =
    Patchbay_engine.step_trigger ~patches:[ stall_guard_patch ] ~eval_gate
      ~rosters:rosters_idle ~owner_of_subject Patchbay_engine.empty_state
      { causes = [];
        event_id = "st-addon";
        source =
          Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "wkbl" };
        subject_key = "card-7";
        fact = Patchbay_signal.Patch_stalled None;
        refs = [ task_ref "card-7" "sha-1" ];
        actor = None;
      }
  in
  Alcotest.(check int)
    "re-injected Patch_stalled does not fire addon out.all -> in.act" 0
    (List.length fx_stall_addon);
  let _, fx_stall_group =
    Patchbay_engine.step_trigger ~patches:[ stall_guard_patch ] ~eval_gate
      ~rosters:rosters_idle ~owner_of_subject Patchbay_engine.empty_state
      { causes = [];
        event_id = "st-group";
        source = Patchbay_first_class.Mod_group builders;
        subject_key = "card-7";
        fact = Patchbay_signal.Patch_stalled None;
        refs = [ task_ref "card-7" "sha-1" ];
        actor = None;
      }
  in
  Alcotest.(check bool)
    "re-injected Patch_stalled does not fire group out.all -> in.refresh" false
    (List.exists
       (function
         | Patchbay_engine.Trigger_addon_refresh _ -> true
         | _ -> false)
       fx_stall_group);
  Alcotest.(check (list string))
    "re-injected Patch_stalled still routes to Out_stalled" [ "arch-1" ]
    (woke_keepers fx_stall_group);
  (* 5. addon:run1/pub.out.action_completed:publish_card -> group:reviewers.in.dispatch_one *)
  let act_other_env : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "ac-0";
      source =
        Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "pub" };
      subject_key = "card-7";
      fact = Patchbay_signal.Addon_action_completed { action_id = "other" };
      refs = [ task_ref "card-7" "sha-1" ];
      actor = None;
    }
  in
  let st5b, fx_other =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject st5 act_other_env
  in
  Alcotest.(check int) "other action_id ignored" 0 (List.length fx_other);
  let act_done_env =
    {
      act_other_env with
      event_id = "ac-1";
      fact =
        Patchbay_signal.Addon_action_completed { action_id = "publish_card" };
    }
  in
  let st6, fx6 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject st5b act_done_env
  in
  Alcotest.(check (list string))
    "action_completed wakes rev-1" [ "rev-1" ] (woke_keepers fx6);
  (* 6. Queue Tool_failed and Addon_action_completed envelopes into inbox for full JSON round-trip *)
  let tool_fail_env : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "tf-1";
      source = Patchbay_first_class.Mod_tool "masc_transition";
      subject_key = "task-99";
      fact = Patchbay_signal.Tool_failed { tool_name = "masc_transition" };
      refs = [ task_ref "task-99" "rev-1" ];
      actor = Some "bob";
    }
  in
  let st7, _ =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_busy
      ~owner_of_subject st6 tool_fail_env
  in
  let st8, _ =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:rosters_busy
      ~owner_of_subject st7
      {
        act_done_env with
        event_id = "ac-2";
        subject_key = "card-8";
        refs = [ task_ref "card-8" "sha-2" ];
      }
  in
  (* Inbox now holds Tool_succeeded (from st1), Tool_failed (st7), Addon_action_completed (st8) *)
  Alcotest.(check int)
    "3 queued envelopes in reviewers inbox" 3
    (List.length (Patchbay_engine.group_inbox st8 ~group_id:reviewers));
  let json = Patchbay_engine.state_to_yojson st8 in
  let restored =
    match Patchbay_engine.state_of_yojson json with
    | Ok s -> s
    | Error msg -> Alcotest.failf "tool/addon state_of_yojson failed: %s" msg
  in
  Alcotest.(check string)
    "Mod_tool + new facts canonical JSON round-trip"
    (Yojson.Safe.to_string json)
    (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored));
  (* 7. Programmatic cable targeting Mod_tool is output-only no-op in engine *)
  let tool_target_patch : Patchbay_toml.patch_doc =
    {
      id = "prog-tool-target";
      name = "Programmatic tool target";
      description = "";
      enabled = true;
      operator_authority = false;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:"noop-tool"
            ~from_owner:(Patchbay_first_class.Mod_tool "masc_transition")
            ~from_port:Patchbay_first_class.Out_tool_succeeded
            ~to_target:(Patchbay_first_class.Mod_tool "other_tool")
            ~to_port:Patchbay_first_class.In_addon_refresh ();
        ];
      inserts = [];
    }
  in
  let _, fx_noop =
    Patchbay_engine.step_trigger ~patches:[ tool_target_patch ] ~eval_gate
      ~rosters:[] ~owner_of_subject Patchbay_engine.empty_state tool_ok_env
  in
  Alcotest.(check int) "Mod_tool target is no-op" 0 (List.length fx_noop)

let test_engine_multi_patch_scoping_stall_isolation_and_strict_json () =
  (* Two enabled patches sharing identical cable/utility ids stay isolated *)
  let make_p id =
    must_parse_patch ~id
      {|
[patch]
name = "Scoped patch"

[[utilities]]
id = "j"
kind = "join"
slots = ["a", "b"]

[[cables]]
id = "c-all"
from = "keeper:alice.out.all"
to = "keeper:bob.in.inbox"
wake = "now"

[[cables]]
id = "c-join-a"
from = "keeper:alice.out.task_submitted"
to = "utility:j.in.slot:a"
wake = "now"
|}
  in
  let p1 = make_p "patch-one" in
  let p2 = make_p "patch-two" in
  let p_off = { (make_p "patch-off") with enabled = false } in
  let patches = [ p1; p2; p_off ] in
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  let env : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "e1";
      source = Patchbay_first_class.Mod_keeper "alice";
      subject_key = "s1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "a1" "r1" ];
      actor = Some "alice";
    }
  in
  let st1, fx1 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:[]
      ~owner_of_subject Patchbay_engine.empty_state env
  in
  (* Both enabled patches record join/activity independently while merging
     Wake_keeper per (keeper_name, event_id); disabled patch skipped *)
  Alcotest.(check (list string))
    "two enabled patches merge duplicate wake for (bob, e1)" [ "bob" ]
    (woke_keepers fx1);
  Alcotest.(check (pair int int))
    "patch-one join 1/2" (1, 2)
    (Patchbay_engine.join_progress ~patches st1 ~patch_id:"patch-one"
       ~utility_id:(must_id "j") ~subject:(Patchbay_engine.Referenced_subject (Patchbay_first_class.Task_ref, "s1")));
  Alcotest.(check (pair int int))
    "patch-two join 1/2" (1, 2)
    (Patchbay_engine.join_progress ~patches st1 ~patch_id:"patch-two"
       ~utility_id:(must_id "j") ~subject:(Patchbay_engine.Referenced_subject (Patchbay_first_class.Task_ref, "s1")));
  Alcotest.(check (pair int int))
    "disabled patch join returns 0/0" (0, 0)
    (Patchbay_engine.join_progress ~patches st1 ~patch_id:"patch-off"
       ~utility_id:(must_id "j") ~subject:(Patchbay_engine.Referenced_subject (Patchbay_first_class.Task_ref, "s1")));
  (* Derived Patch_stalled does NOT re-wake Out_all cable 'c-all' *)
  let _, fx_dup =
    Patchbay_engine.step_trigger ~patches:[ p1 ] ~eval_gate ~rosters:[]
      ~owner_of_subject st1 { env with event_id = "e2" }
  in
  Alcotest.(check (list string))
    "Out_all not re-woken by derived Patch_stalled" []
    (woke_keepers fx_dup);
  (* Duplicate keys and blank identifiers rejected by state_of_yojson *)
  let dup_digest_json : Yojson.Safe.t =
    `Assoc
      [
        ("version", `Int Patchbay_engine.state_version);
        ("goal_inputs", `List []);
        ("last_goal_event", `Null);
        ("task_outputs", `List []);
        ("routed_task_sequence", `Int 0);
        ("last_task_input", `Null);
        ("pending_sources", `List []);
        ("code_sources", `List []);
        ("code_turns", `List []);
        ("pending_deliveries", `List []);
        ("next_seq", `Int 1);
        ("join_arrivals", `List []);
        ( "sample_hold_digests",
          `List
            [
              `Assoc
                [
                  ("patch_id", `String "p1");
                  ("cable_id", `String "c1");
                  ("subject_key", `String "s1");
                  ("digest", `String "d1");
                ];
              `Assoc
                [
                  ("patch_id", `String "p1");
                  ("cable_id", `String "c1");
                  ("subject_key", `String "s1");
                  ("digest", `String "d2");
                ];
            ] );
        ("stall_announcements", `List []);
        ("cable_activity", `List []);
        ("group_rr_cursor", `List []);
        ("group_inboxes", `List []);
      ]
  in
  (match Patchbay_engine.state_of_yojson dup_digest_json with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected duplicate sample_hold_digests rejected");
  let blank_digest_json : Yojson.Safe.t =
    `Assoc
      [
        ("version", `Int Patchbay_engine.state_version);
        ("goal_inputs", `List []);
        ("last_goal_event", `Null);
        ("task_outputs", `List []);
        ("routed_task_sequence", `Int 0);
        ("last_task_input", `Null);
        ("pending_sources", `List []);
        ("code_sources", `List []);
        ("code_turns", `List []);
        ("pending_deliveries", `List []);
        ("next_seq", `Int 1);
        ("join_arrivals", `List []);
        ("sample_hold_digests", `List []);
        ( "stall_announcements",
          `List
            [
              `Assoc
                [
                  ("patch_id", `String "p1");
                  ("cable_id", `String "  ");
                  ("subject_key", `String "s1");
                  ("digest", `String "d1");
                ];
            ] );
        ("cable_activity", `List []);
        ("group_rr_cursor", `List []);
        ("group_inboxes", `List []);
      ]
  in
  (match Patchbay_engine.state_of_yojson blank_digest_json with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected blank cable_id in stall_announcements rejected");
  (* save_atomic validates canonical TOML round-trip before touching
     filesystem. Only the round-trip parse checks a cover, so an external
     cover URL reaches it; a blank insert id no longer does, because a patch
     with [[inserts]] is refused before the round-trip (#58026). *)
  with_temp_dir (fun config_root ->
      let bad_cover_doc : Patchbay_toml.patch_doc =
        {
          id = "bad-cover";
          name = "Bad cover";
          description = "";
          enabled = true;
          operator_authority = false;
          archetype = None;
          cover = Some "https://evil.example/x.png";
          mounted = [];
          bays = [];
          utilities = [];
          cables = [];
          inserts = [];
        }
      in
      match
        Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
          ~existing:None bad_cover_doc
      with
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            "the round-trip parse names the cover" true
            (let needle = "cover" in
             let nl = String.length needle and ml = String.length msg in
             let rec loop i =
               i + nl <= ml
               && (String.equal (String.sub msg i nl) needle || loop (i + 1))
             in
             loop 0);
          Alcotest.(check bool)
            "patches dir not created on rejected save" false
            (Sys.file_exists (Patchbay_toml.patches_dir ~config_root))
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf "an external cover came back as unproduced cables: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
          Alcotest.failf "an external cover is a rejection, not a disk failure: %s"
            msg
      | Ok () -> Alcotest.fail "expected an external cover rejected by save_atomic")

(* #58023: a disk the server cannot use is a storage failure, not a fault in
   the patch. A regular file sits where the patches directory belongs: the
   enabled save fails reading that directory for cross-patch cycles, the
   disabled save fails creating it, and each failure names its own step. *)
let test_save_atomic_storage_failure_is_not_a_rejection () =
  with_temp_dir (fun config_root ->
      (match
         Fs_compat.save_file_atomic
           (Patchbay_toml.patches_dir ~config_root)
           "not a directory"
       with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "seed a file at patches/ failed: %s" msg);
      let doc : Patchbay_toml.patch_doc =
        {
          id = "disk";
          name = "Disk";
          description = "";
          enabled = true;
          operator_authority = false;
          archetype = None;
          cover = None;
          mounted = [];
          bays = [];
          utilities = [];
          cables = [];
          inserts = [];
        }
      in
      let step_name = function
        | Patchbay_toml.Read_patches_dir -> "Read_patches_dir"
        | Patchbay_toml.Make_patches_dir -> "Make_patches_dir"
        | Patchbay_toml.Write_patch_file -> "Write_patch_file"
      in
      List.iter
        (fun (enabled, expected) ->
          match
            Patchbay_toml.save_atomic ~config_root
              ~caller:Patchbay_toml.Operator ~existing:None
              { doc with enabled }
          with
          | Error (Patchbay_toml.Save_storage_failed { step; detail = _ }) ->
              Alcotest.(check string)
                (Printf.sprintf "enabled=%b names the failed step" enabled)
                (step_name expected) (step_name step)
          | Error (Patchbay_toml.Save_rejected msg) ->
              Alcotest.failf
                "enabled=%b: a disk failure came back as a rejection: %s"
                enabled msg
          | Error (Patchbay_toml.Save_unproduced_cables errs) ->
              Alcotest.failf
                "enabled=%b: a disk failure came back as unproduced cables: %s"
                enabled
                (errs
                |> List.map Patchbay_toml.unproduced_cable_to_string
                |> String.concat "; ")
          | Ok () ->
              Alcotest.failf "enabled=%b: a save over a patches file succeeded"
                enabled)
        [
          (true, Patchbay_toml.Read_patches_dir);
          (false, Patchbay_toml.Make_patches_dir);
        ])

(* #58023: the write step itself fails. A directory sits where
   patches/<id>.toml belongs, so the atomic rename cannot replace it. The
   disabled save skips the cycle scan and reaches the write. *)
let test_save_atomic_write_failure_names_the_write_step () =
  with_temp_dir (fun config_root ->
      let path = Patchbay_toml.patch_file_path ~config_root ~id:"disk" in
      Fs_compat.mkdir_p path;
      let doc : Patchbay_toml.patch_doc =
        {
          id = "disk";
          name = "Disk";
          description = "";
          enabled = false;
          operator_authority = false;
          archetype = None;
          cover = None;
          mounted = [];
          bays = [];
          utilities = [];
          cables = [];
          inserts = [];
        }
      in
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:None doc
       with
      | Error
          (Patchbay_toml.Save_storage_failed
             { step = Patchbay_toml.Write_patch_file; detail = _ }) ->
          ()
      | Error
          (Patchbay_toml.Save_storage_failed
             { step = Patchbay_toml.(Read_patches_dir | Make_patches_dir); detail })
        ->
          Alcotest.failf "the failure should name the write step: %s" detail
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.failf "a failed write came back as a rejection: %s" msg
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf "a failed write came back as unproduced cables: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Ok () -> Alcotest.fail "a save over a directory at <id>.toml succeeded");
      Alcotest.(check bool)
        "the directory at <id>.toml is still a directory" true
        (Sys.is_directory path))

let test_cross_patch_union_save_scan_and_engine () =
  let has_sub ~sub text =
    let sl = String.length sub and tl = String.length text in
    let rec loop i =
      if i > tl - sl then false
      else if String.equal (String.sub text i sl) sub then true
      else loop (i + 1)
    in
    sl = 0 || (tl >= sl && loop 0)
  in
  let a = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "a" } in
  let b = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "b" } in
  let p1 : Patchbay_toml.patch_doc =
    {
      id = "p1";
      name = "P1 a to b";
      description = "";
      enabled = true;
      operator_authority = false;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:"ab" ~from_owner:a
            ~from_port:(Patchbay_first_class.Out_addon_output "x") ~to_target:b
            ~to_port:Patchbay_first_class.In_addon_refresh ();
        ];
      inserts = [];
    }
  in
  let p2 : Patchbay_toml.patch_doc =
    {
      id = "p2";
      name = "P2 b to a";
      description = "";
      enabled = true;
      operator_authority = false;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:"ba" ~from_owner:b
            ~from_port:(Patchbay_first_class.Out_addon_output "y") ~to_target:a
            ~to_port:Patchbay_first_class.In_addon_refresh ();
        ];
      inserts = [];
    }
  in
  let p3 : Patchbay_toml.patch_doc =
    {
      id = "p3";
      name = "P3 healthy";
      description = "";
      enabled = true;
      operator_authority = false;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:"tk"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "alice")
            ~to_port:Patchbay_first_class.In_keeper_inbox ();
        ];
      inserts = [];
    }
  in
  let keeper = Patchbay_toml.Keeper "alice" in
  with_temp_dir (fun config_root ->
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:keeper ~existing:None p1
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save p1 failed: %s"
            (save_error_text err));
      (* Enabled p2 closing cycle with p1 is refused naming 'p1' *)
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:keeper ~existing:None p2
       with
      | Ok () -> Alcotest.fail "expected cross-patch cycle save p2 to fail"
      | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
          Alcotest.failf "a cross-patch cycle is a rejection, not a disk failure: %s"
            msg
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf
            "a cross-patch cycle came back as unproduced cables: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            "save error names peer 'p1'" true (has_sub ~sub:"'p1'" msg);
          Alcotest.(check bool)
            "p2.toml not written on rejection" false
            (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"p2")));
      (* Disabled p2 skips union-graph check and succeeds *)
      let p2_disabled = { p2 with enabled = false } in
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:keeper ~existing:None
           p2_disabled
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save disabled p2 failed: %s"
            (save_error_text err));
      (* Toggling p2 enabled = false -> true is refused naming 'p1' *)
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:keeper
           ~existing:(Some p2_disabled) p2
       with
      | Ok () -> Alcotest.fail "expected re-enable p2 to fail"
      | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
          Alcotest.failf "a cross-patch cycle is a rejection, not a disk failure: %s"
            msg
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf
            "re-enable cross-patch cycle came back as unproduced cables: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            "re-enable error names peer 'p1'" true (has_sub ~sub:"'p1'" msg));
      (* Offline cyclic p1.toml + p2.toml quarantined by scan_dir; p3 stays active *)
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:keeper ~existing:None p3
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save p3 failed: %s"
            (save_error_text err));
      (match
         Fs_compat.save_file_atomic
           (Patchbay_toml.patch_file_path ~config_root ~id:"p2")
           (Patchbay_toml.to_toml_string p2)
       with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "offline write p2 failed: %s" msg);
      let scan = Patchbay_toml.scan_dir ~config_root in
      Alcotest.(check (list string))
        "scan_dir keeps only unrelated p3 active" [ "p3" ]
        (List.map (fun (d : Patchbay_toml.patch_doc) -> d.id) scan.active_patches);
      let find_refused id =
        List.find_opt
          (fun (r : Patchbay_toml.refused_patch) -> String.equal r.id_or_file id)
          scan.refused_patches
      in
      (match find_refused "p1" with
      | Some { reason = Patchbay_toml.Refused_invalid_graph; detail; _ } ->
          Alcotest.(check bool)
            "quarantined p1 names 'p2'" true (has_sub ~sub:"'p2'" detail)
      | _ -> Alcotest.fail "expected p1 quarantined with Refused_invalid_graph");
      (match find_refused "p2" with
      | Some { reason = Patchbay_toml.Refused_invalid_graph; detail; _ } ->
          Alcotest.(check bool)
            "quarantined p2 names 'p1'" true (has_sub ~sub:"'p1'" detail)
      | _ -> Alcotest.fail "expected p2 quarantined with Refused_invalid_graph"));
  (* step_trigger defense-in-depth skips cyclic p1/p2 while routing healthy p3 *)
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  let _, fx_cyc =
    Patchbay_engine.step_trigger ~patches:[ p1; p2; p3 ] ~eval_gate ~rosters:[]
      ~owner_of_subject Patchbay_engine.empty_state
      { causes = [];
        event_id = "ev-cyc";
        source = a;
        subject_key = "s1";
        fact = Patchbay_signal.Addon_output_committed { output_id = "x" };
        refs = [];
        actor = None;
      }
  in
  Alcotest.(check int)
    "step_trigger excludes cyclic p1/p2" 0 (List.length fx_cyc);
  let _, fx_ok =
    Patchbay_engine.step_trigger ~patches:[ p1; p2; p3 ] ~eval_gate ~rosters:[]
      ~owner_of_subject Patchbay_engine.empty_state
      { causes = [];
        event_id = "ev-ok";
        source = Patchbay_first_class.Mod_tasks;
        subject_key = "t1";
        fact = Patchbay_signal.Task_submitted;
        refs = [ task_ref "t1" "r1" ];
        actor = None;
      }
  in
  Alcotest.(check (list string))
    "step_trigger still routes healthy p3" [ "alice" ] (woke_keepers fx_ok);
  (* Unflagged in-memory in.act patch fails closed in step_trigger *)
  let unflagged_act : Patchbay_toml.patch_doc =
    {
      p3 with
      id = "unflagged";
      operator_authority = false;
      cables =
        [
          make_cable ~id:"bad-act"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted ~to_target:b
            ~to_port:(Patchbay_first_class.In_addon_act "do_it") ();
        ];
    }
  in
  let _, fx_unflagged =
    Patchbay_engine.step_trigger ~patches:[ unflagged_act ] ~eval_gate
      ~rosters:[] ~owner_of_subject Patchbay_engine.empty_state
      { causes = [];
        event_id = "ev-unflagged";
        source = Patchbay_first_class.Mod_tasks;
        subject_key = "t2";
        fact = Patchbay_signal.Task_submitted;
        refs = [ task_ref "t2" "r1" ];
        actor = None;
      }
  in
  Alcotest.(check int)
    "unflagged in-memory in.act emits no effect" 0 (List.length fx_unflagged);
  (* Duplicate patch.id among enabled in-memory patches fails closed *)
  let dup_a : Patchbay_toml.patch_doc =
    {
      p3 with
      id = "dup-patch";
      cables =
        [
          make_cable ~id:"dup-a-wake"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "bob")
            ~to_port:Patchbay_first_class.In_keeper_inbox ();
        ];
    }
  in
  let dup_b : Patchbay_toml.patch_doc =
    {
      p3 with
      id = "dup-patch";
      cables =
        [
          make_cable ~id:"dup-b-wake"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "carol")
            ~to_port:Patchbay_first_class.In_keeper_inbox ();
        ];
    }
  in
  let dup_env : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "ev-dup";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "t3";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "t3" "r1" ];
      actor = None;
    }
  in
  let _, fx_dup =
    Patchbay_engine.step_trigger ~patches:[ dup_a; dup_b; p3 ] ~eval_gate
      ~rosters:[] ~owner_of_subject Patchbay_engine.empty_state dup_env
  in
  Alcotest.(check (list string))
    "duplicate patch.id excluded while distinct p3 still routes" [ "alice" ]
    (woke_keepers fx_dup)

let test_engine_cable_last_activity_and_json_compat () =
  let reviewers = must_id "reviewers" in
  let activity_testable =
    Alcotest.(option (triple string string (option (float 0.0))))
  in
  let patch_a =
    must_parse_patch ~id:"act-alpha"
      {|
[patch]
name = "Activity alpha"

[[utilities]]
id = "gate-u"
kind = "gate"
gate = "approval_clear"

[[cables]]
id = "c-direct"
from = "domain:tasks.out.task_submitted"
to = "keeper:alice.in.inbox"
wake = "now"
exclude_actor = true

[[cables]]
id = "c-filtered"
from = "domain:tasks.out.task_submitted"
to = "keeper:bob.in.inbox"
when = "goal:only-g9"
wake = "now"

[[cables]]
id = "c-gated"
from = "domain:tasks.out.task_submitted"
to = "utility:gate-u.in.trigger"
wake = "now"

[[cables]]
id = "c-after-gate"
from = "utility:gate-u.out.fire"
to = "keeper:carol.in.inbox"
wake = "now"

[[cables]]
id = "c-group"
from = "domain:tasks.out.task_submitted"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = true
|}
  in
  let patch_b =
    must_parse_patch ~id:"act-beta"
      {|
[patch]
name = "Activity beta"

[[cables]]
id = "c-direct"
from = "domain:tasks.out.task_submitted"
to = "keeper:dave.in.inbox"
wake = "now"
|}
  in
  let owner_of_subject ~subject_key:_ = None in
  let env1 : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "act-e1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "task-1" "r1" ];
      actor = Some "alice";
    }
  in
  let d1 = Patchbay_signal.envelope_revision_digest env1 in
  (* 1. Closed gate + filtered-out + excluded actor do NOT record activity;
        patch_b.c-direct records None timestamp when ~now_unix is omitted. *)
  let rosters_busy : Patchbay_engine.group_roster list =
    [ { group_id = reviewers; members = [ ("rev-1", Patchbay_engine.Member_busy) ] } ]
  in
  let st1, _ =
    Patchbay_engine.step_trigger ~patches:[ patch_a; patch_b ]
      ~eval_gate:(fun _ -> false) ~rosters:rosters_busy ~owner_of_subject
      Patchbay_engine.empty_state env1
  in
  Alcotest.check activity_testable
    "excluded actor alice leaves act-alpha/c-direct None" None
    (Patchbay_engine.cable_last_activity st1 ~patch_id:"act-alpha"
       ~cable_id:"c-direct");
  Alcotest.check activity_testable
    "filtered-out cable leaves None" None
    (Patchbay_engine.cable_last_activity st1 ~patch_id:"act-alpha"
       ~cable_id:"c-filtered");
  Alcotest.check activity_testable
    "closed gate utility cable leaves None" None
    (Patchbay_engine.cable_last_activity st1 ~patch_id:"act-alpha"
       ~cable_id:"c-gated");
  Alcotest.check activity_testable
    "downstream of closed gate leaves None" None
    (Patchbay_engine.cable_last_activity st1 ~patch_id:"act-alpha"
       ~cable_id:"c-after-gate");
  Alcotest.check activity_testable
    "act-beta/c-direct scoped separately with fired_at=None"
    (Some ("task-1", d1, None))
    (Patchbay_engine.cable_last_activity st1 ~patch_id:"act-beta"
       ~cable_id:"c-direct");
  Alcotest.check activity_testable
    "enqueued group cable records activity with fired_at=None"
    (Some ("task-1", d1, None))
    (Patchbay_engine.cable_last_activity st1 ~patch_id:"act-alpha"
       ~cable_id:"c-group");
  (* 2. Open gate + non-excluded actor with ~now_unix populates fired_at *)
  let env2 : Patchbay_signal.trigger_envelope =
    { env1 with event_id = "act-e2"; actor = Some "erin" }
  in
  let st2, _ =
    Patchbay_engine.step_trigger ~patches:[ patch_a; patch_b ]
      ~eval_gate:(fun _ -> true) ~rosters:rosters_busy ~owner_of_subject
      ~now_unix:1700000100.5 st1 env2
  in
  Alcotest.check activity_testable
    "act-alpha/c-direct records Some timestamp"
    (Some ("task-1", d1, Some 1700000100.5))
    (Patchbay_engine.cable_last_activity st2 ~patch_id:"act-alpha"
       ~cable_id:"c-direct");
  Alcotest.check activity_testable
    "open gate incoming cable records timestamp"
    (Some ("task-1", d1, Some 1700000100.5))
    (Patchbay_engine.cable_last_activity st2 ~patch_id:"act-alpha"
       ~cable_id:"c-gated");
  Alcotest.check activity_testable
    "open gate outgoing cable records timestamp"
    (Some ("task-1", d1, Some 1700000100.5))
    (Patchbay_engine.cable_last_activity st2 ~patch_id:"act-alpha"
       ~cable_id:"c-after-gate");
  (* act-beta/c-direct was suppressed by Sample & Hold (same digest d1) -> keeps fired_at=None! *)
  Alcotest.check activity_testable
    "sample-hold suppressed cable keeps original activity unchanged"
    (Some ("task-1", d1, None))
    (Patchbay_engine.cable_last_activity st2 ~patch_id:"act-beta"
       ~cable_id:"c-direct");
  (* 3. Sample-hold suppression on act-alpha/c-direct at later time does NOT overwrite timestamp *)
  let st3, _ =
    Patchbay_engine.step_trigger ~patches:[ patch_a ]
      ~eval_gate:(fun _ -> true) ~rosters:rosters_busy ~owner_of_subject
      ~now_unix:1700000999.0 st2 { env2 with event_id = "act-e3" }
  in
  Alcotest.check activity_testable
    "suppressed duplicate leaves 1700000100.5 intact"
    (Some ("task-1", d1, Some 1700000100.5))
    (Patchbay_engine.cable_last_activity st3 ~patch_id:"act-alpha"
       ~cable_id:"c-direct");
  (* 4. drain_group_on_member_idle updates fired_at when ~now_unix is supplied, preserves when omitted *)
  let st4, drained_opt =
    Patchbay_engine.drain_group_on_member_idle ~group_id:reviewers
      ~keeper_name:"rev-1" ~now_unix:1700000250.25 st3
  in
  Alcotest.(check bool) "drained queued task-1" true (Option.is_some drained_opt);
  Alcotest.check activity_testable
    "drain ~now_unix updates act-alpha/c-group fired_at"
    (Some ("task-1", d1, Some 1700000250.25))
    (Patchbay_engine.cable_last_activity st4 ~patch_id:"act-alpha"
       ~cable_id:"c-group");
  (* Enqueue task-2 with timestamp 1700000300.0, then drain WITHOUT ~now_unix -> preserves 1700000300.0 *)
  let env_t2 : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "act-e4";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-2";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "task-2" "r2" ];
      actor = Some "erin";
    }
  in
  let d2 = Patchbay_signal.envelope_revision_digest env_t2 in
  let st5, _ =
    Patchbay_engine.step_trigger ~patches:[ patch_a ]
      ~eval_gate:(fun _ -> false) ~rosters:rosters_busy ~owner_of_subject
      ~now_unix:1700000300.0 st4 env_t2
  in
  let st6, drained2 =
    Patchbay_engine.drain_group_on_member_idle ~group_id:reviewers
      ~keeper_name:"rev-1" st5
  in
  Alcotest.(check bool) "drained queued task-2" true (Option.is_some drained2);
  Alcotest.check activity_testable
    "drain without ~now_unix preserves fired_at 1700000300.0"
    (Some ("task-2", d2, Some 1700000300.0))
    (Patchbay_engine.cable_last_activity st6 ~patch_id:"act-alpha"
       ~cable_id:"c-group");
  (* 5. state_to_yojson / state_of_yojson round-trip preserves cable_activity *)
  let st6_json = Patchbay_engine.state_to_yojson st6 in
  let restored =
    match Patchbay_engine.state_of_yojson st6_json with
    | Ok s -> s
    | Error msg -> Alcotest.failf "cable_activity round-trip failed: %s" msg
  in
  Alcotest.(check string)
    "canonical JSON with cable_activity stable"
    (Yojson.Safe.to_string st6_json)
    (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored));
  Alcotest.check activity_testable
    "restored act-alpha/c-group"
    (Some ("task-2", d2, Some 1700000300.0))
    (Patchbay_engine.cable_last_activity restored ~patch_id:"act-alpha"
       ~cable_id:"c-group");
  Alcotest.check activity_testable
    "restored act-beta/c-direct fired_at=None"
    (Some ("task-1", d1, None))
    (Patchbay_engine.cable_last_activity restored ~patch_id:"act-beta"
       ~cable_id:"c-direct");
  (* 6. Missing required "cable_activity" field is strictly rejected *)
  let missing_activity_json : Yojson.Safe.t =
    `Assoc
      [
        ("version", `Int Patchbay_engine.state_version);
        ("goal_inputs", `List []);
        ("last_goal_event", `Null);
        ("task_outputs", `List []);
        ("routed_task_sequence", `Int 0);
        ("last_task_input", `Null);
        ("pending_sources", `List []);
        ("code_sources", `List []);
        ("code_turns", `List []);
        ("pending_deliveries", `List []);
        ("next_seq", `Int 1);
        ("join_arrivals", `List []);
        ("sample_hold_digests", `List []);
        ("stall_announcements", `List []);
        ("group_rr_cursor", `List []);
        ("group_inboxes", `List []);
      ]
  in
  (match Patchbay_engine.state_of_yojson missing_activity_json with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected missing required cable_activity rejected");
  (* 7. Strictly reject duplicate (patch_id, cable_id) and unknown key inside cable_activity *)
  let mk_state_with_activity rows : Yojson.Safe.t =
    `Assoc
      [
        ("version", `Int Patchbay_engine.state_version);
        ("goal_inputs", `List []);
        ("last_goal_event", `Null);
        ("task_outputs", `List []);
        ("routed_task_sequence", `Int 0);
        ("last_task_input", `Null);
        ("pending_sources", `List []);
        ("code_sources", `List []);
        ("code_turns", `List []);
        ("pending_deliveries", `List []);
        ("next_seq", `Int 1);
        ("join_arrivals", `List []);
        ("sample_hold_digests", `List []);
        ("stall_announcements", `List []);
        ("cable_activity", `List rows);
        ("group_rr_cursor", `List []);
        ("group_inboxes", `List []);
      ]
  in
  let valid_row : Yojson.Safe.t =
    `Assoc
      [
        ("patch_id", `String "act-alpha");
        ("cable_id", `String "c-direct");
        ("subject_key", `String "task-1");
        ("digest", `String "d1");
        ("fired_at", `Int 1700000000);
      ]
  in
  (match Patchbay_engine.state_of_yojson (mk_state_with_activity [ valid_row ]) with
  | Ok s ->
      Alcotest.check activity_testable
        "integer JSON timestamp decoded as float"
        (Some ("task-1", "d1", Some 1700000000.0))
        (Patchbay_engine.cable_last_activity s ~patch_id:"act-alpha"
           ~cable_id:"c-direct")
  | Error msg -> Alcotest.failf "expected int fired_at accepted, got: %s" msg);
  (match
     Patchbay_engine.state_of_yojson
       (mk_state_with_activity [ valid_row; valid_row ])
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected duplicate (patch_id, cable_id) rejected");
  let unknown_key_row : Yojson.Safe.t =
    `Assoc
      [
        ("patch_id", `String "act-alpha");
        ("cable_id", `String "c-direct");
        ("subject_key", `String "task-1");
        ("digest", `String "d1");
        ("fired_at", `Null);
        ("extra", `Bool true);
      ]
  in
  match
    Patchbay_engine.state_of_yojson (mk_state_with_activity [ unknown_key_row ])
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected unknown key in cable_activity row rejected"

let test_engine_cross_patch_shared_cable_id_drain () =
  let reviewers = must_id "reviewers" in
  let activity_testable =
    Alcotest.(option (triple string string (option (float 0.0))))
  in
  let patch_a =
    must_parse_patch ~id:"patch-a"
      {|
[patch]
name = "Patch A"

[[cables]]
id = "c"
from = "domain:tasks.out.task_submitted"
to = "group:reviewers.in.dispatch_one"
wake = "now"
|}
  in
  let patch_b =
    must_parse_patch ~id:"patch-b"
      {|
[patch]
name = "Patch B"

[[cables]]
id = "c"
from = "domain:tasks.out.task_submitted"
to = "keeper:dave.in.inbox"
wake = "now"
|}
  in
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  let rosters_busy : Patchbay_engine.group_roster list =
    [ { group_id = reviewers; members = [ ("rev-1", Patchbay_engine.Member_busy) ] } ]
  in
  let env_r1 : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "ev-r1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "task-1" "r1" ];
      actor = None;
    }
  in
  let d1 = Patchbay_signal.envelope_revision_digest env_r1 in
  (* Step 1: Both patch-a and patch-b receive r1 (task-1): A queues, B dispatches to dave *)
  let st1, _ =
    Patchbay_engine.step_trigger ~patches:[ patch_a; patch_b ] ~eval_gate
      ~rosters:rosters_busy ~owner_of_subject ~now_unix:1700001000.0
      Patchbay_engine.empty_state env_r1
  in
  (* Step 2: Only patch-a receives r2 (task-1): hold(patch-a,c,task-1)=d2; inbox holds r1, r2 *)
  let env_r2 =
    { env_r1 with event_id = "ev-r2"; refs = [ task_ref "task-1" "r2" ] }
  in
  let st2, _ =
    Patchbay_engine.step_trigger ~patches:[ patch_a ] ~eval_gate
      ~rosters:rosters_busy ~owner_of_subject ~now_unix:1700001100.0 st1 env_r2
  in
  Alcotest.(check int)
    "patch-a inbox holds r1 and r2" 2
    (List.length (Patchbay_engine.group_inbox st2 ~group_id:reviewers));
  (* Step 3: drain pops r1 with t_drain -> updates patch-a/c, leaves patch-b/c untouched! *)
  let st2_json = Patchbay_engine.state_to_yojson st2 in
  let st2_restored =
    match Patchbay_engine.state_of_yojson st2_json with
    | Ok s -> s
    | Error msg -> Alcotest.failf "shared-cable state round-trip failed: %s" msg
  in
  let t_drain = 1700001500.5 in
  let st3, drained =
    Patchbay_engine.drain_group_on_member_idle ~group_id:reviewers
      ~keeper_name:"rev-1" ~now_unix:t_drain st2_restored
  in
  (match drained with
  | Some (Patchbay_engine.Wake_keeper { envelope; cable_id = "c"; _ }) ->
      Alcotest.(check string) "popped r1 first" "ev-r1" envelope.event_id
  | _ -> Alcotest.fail "expected Wake_keeper for r1");
  Alcotest.check activity_testable
    "patch-a/c updated to t_drain with d1"
    (Some ("task-1", d1, Some t_drain))
    (Patchbay_engine.cable_last_activity st3 ~patch_id:"patch-a" ~cable_id:"c");
  Alcotest.check activity_testable
    "patch-b/c untouched at 1700001000.0"
    (Some ("task-1", d1, Some 1700001000.0))
    (Patchbay_engine.cable_last_activity st3 ~patch_id:"patch-b" ~cable_id:"c");
  (* Reject blank or missing patch_id in group_inboxes JSON *)
  let bad_inbox_item ~with_patch_id : Yojson.Safe.t =
    let base_fields =
      [
        ("item_id", `String "ginbox-1");
        ("group_id", `String "reviewers");
        ( "envelope",
          `Assoc
            [
              ("event_id", `String "ev-r1");
              ("source", `String "domain:tasks");
              ("subject_key", `String "task-1");
              ("fact", `Assoc [ ("kind", `String "task_submitted") ]);
              ("refs", `List []);
              ("actor", `Null);
            ] );
        ("wake", `String "now");
        ("exclude_actor", `Null);
        ("cable_id", `String "c");
      ]
    in
    let item_fields =
      match with_patch_id with
      | None -> base_fields
      | Some pid -> ("patch_id", `String pid) :: base_fields
    in
    `Assoc
      [
        ("version", `Int Patchbay_engine.state_version);
        ("goal_inputs", `List []);
        ("last_goal_event", `Null);
        ("task_outputs", `List []);
        ("routed_task_sequence", `Int 0);
        ("last_task_input", `Null);
        ("pending_sources", `List []);
        ("code_sources", `List []);
        ("code_turns", `List []);
        ("pending_deliveries", `List []);
        ("next_seq", `Int 2);
        ("join_arrivals", `List []);
        ("sample_hold_digests", `List []);
        ("stall_announcements", `List []);
        ("cable_activity", `List []);
        ("group_rr_cursor", `List []);
        ( "group_inboxes",
          `List
            [
              `Assoc
                [
                  ("group_id", `String "reviewers");
                  ("items", `List [ `Assoc item_fields ]);
                ];
            ] );
      ]
  in
  (match Patchbay_engine.state_of_yojson (bad_inbox_item ~with_patch_id:None) with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected missing inbox item patch_id rejected");
  match
    Patchbay_engine.state_of_yojson (bad_inbox_item ~with_patch_id:(Some "  "))
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected blank inbox item patch_id rejected"

let test_patchbay_toml_archetype_and_cover () =
  (* All 4 closed-sum lane_archetype constructors round-trip *)
  List.iter
    (fun (wire, expected) ->
      match Patchbay_toml.parse_lane_archetype wire with
      | Ok parsed ->
          Alcotest.(check string)
            ("archetype wire " ^ wire) wire
            (Patchbay_toml.lane_archetype_to_string parsed);
          Alcotest.(check bool)
            ("archetype matches " ^ wire) true (parsed = expected)
      | Error msg -> Alcotest.failf "expected archetype '%s': %s" wire msg)
    [
      ("goal", Patchbay_toml.Archetype_goal);
      ("pipeline", Patchbay_toml.Archetype_pipeline);
      ("watch", Patchbay_toml.Archetype_watch);
      ("solo", Patchbay_toml.Archetype_solo);
    ];
  (* Omission round-trip: neither archetype nor cover emitted when None *)
  let minimal = must_parse_patch ~id:"plain" "[patch]\nname = \"Plain\"\n" in
  Alcotest.(check bool) "archetype absent" true (Option.is_none minimal.archetype);
  Alcotest.(check (option string)) "cover absent" None minimal.cover;
  let rendered_min = Patchbay_toml.to_toml_string minimal in
  let has_substr needle hay =
    let nlen = String.length needle in
    let hlen = String.length hay in
    let rec loop i =
      if i + nlen > hlen then
        false
      else if String.equal (String.sub hay i nlen) needle then
        true
      else
        loop (i + 1)
    in
    loop 0
  in
  Alcotest.(check bool)
    "omits archetype when None" false (has_substr "archetype =" rendered_min);
  Alcotest.(check bool)
    "omits cover when None" false (has_substr "cover =" rendered_min);
  (* Valid slugs & root-relative paths round-trip without operator_authority *)
  let valid_covers =
    [
      ("goal", "it-studio");
      ("pipeline", "publishing-house");
      ("watch", "music-studio");
      ("solo", "goal-campaign");
      ("goal", "/assets/covers/it-studio.svg");
      ("pipeline", "/img/foo..bar_1.0-x.png");
      ("solo", "/" ^ String.make 255 'a');
    ]
  in
  List.iter
    (fun (arch_s, cov_s) ->
      let raw =
        Printf.sprintf
          "[patch]\nname = \"Decorated\"\narchetype = \"%s\"\ncover = \"%s\"\n"
          arch_s cov_s
      in
      let doc = must_parse_patch ~id:"decorated" raw in
      Alcotest.(check bool)
        "operator_authority stays false" false doc.operator_authority;
      Alcotest.(check (option string))
        "archetype string" (Some arch_s)
        (Option.map Patchbay_toml.lane_archetype_to_string doc.archetype);
      Alcotest.(check (option string)) "cover preserved" (Some cov_s) doc.cover;
      let rendered = Patchbay_toml.to_toml_string doc in
      let reparsed = must_parse_patch ~id:"decorated" rendered in
      Alcotest.(check string)
        "canonical toml round-trip" rendered
        (Patchbay_toml.to_toml_string reparsed);
      match
        Patchbay_toml.authorize_write ~caller:(Patchbay_toml.Keeper "alice")
          ~existing:None ~candidate:doc
      with
      | Ok () -> ()
      | Error e ->
          Alcotest.failf "keeper should set archetype/cover: %s"
            (Patchbay_toml.auth_error_to_string e))
    valid_covers;
  (* Invalid covers and archetypes rejected with Invalid_schema *)
  let expect_schema label toml =
    match Patchbay_toml.parse_toml ~id:"bad-meta" toml with
    | Error (Patchbay_toml.Invalid_schema _) -> ()
    | Error other ->
        Alcotest.failf "%s: expected Invalid_schema, got %s" label
          (Patchbay_toml.parse_error_to_string other)
    | Ok _ -> Alcotest.failf "%s: expected Invalid_schema, got Ok" label
  in
  expect_schema "unknown archetype"
    "[patch]\nname = \"x\"\narchetype = \"daemon\"\n";
  expect_schema "blank archetype" "[patch]\nname = \"x\"\narchetype = \"\"\n";
  expect_schema "non-string archetype"
    "[patch]\nname = \"x\"\narchetype = 1\n";
  expect_schema "non-string cover" "[patch]\nname = \"x\"\ncover = true\n";
  List.iter
    (fun (label, bad_cov) ->
      let raw =
        Printf.sprintf "[patch]\nname = \"x\"\ncover = \"%s\"\n" bad_cov
      in
      expect_schema ("bad cover: " ^ label) raw)
    [
      ("relative parent", "../x");
      ("root parent", "/../x");
      ("mid parent segment", "/a/../b.png");
      ("trailing parent segment", "/a/..");
      ("protocol-relative", "//evil/a.png");
      ("mid double slash", "/a//b.png");
      ("bare root slash", "/");
      ("https scheme", "https://evil.example/x.png");
      ("http scheme", "http://evil.example/x.png");
      ("javascript scheme", "javascript:alert(1)");
      ("data scheme", "data:image/png;base64,AA");
      ("empty", "");
      ("blank whitespace", "   ");
      ("space in path", "/a b.png");
      ("query string", "/a.png?x=1");
      ("uppercase slug", "ItStudio");
      ("slug over 64", String.make 65 'a');
      ("path over 256", "/" ^ String.make 256 'a');
    ]

(* --- First-class modules through TOML, the engine and the state file --- *)

let goal_ref id rev : Patchbay_first_class.payload_ref =
  { kind = Patchbay_first_class.Goal_ref; id; revision_digest = rev }

let first_class_patch_toml ~operator_authority =
  Printf.sprintf
    {|
[patch]
name = "Done task to fusion, goal to group"
operator_authority = %b

[[cables]]
id = "done-deliberate"
from = "domain:tasks.out.task_done"
to = "fusion:joj.in.deliberate"
wake = "now"
exclude_actor = false

[[cables]]
id = "goal-group"
from = "goal:g-1.out.verifying"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = false

[[cables]]
id = "settled-group"
from = "fusion:joj.out.settled"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = false
|}
    operator_authority

(* task-4863: a group input queued over one jack pair stays with that pair
   when the same patch and cable id are rewired before it is taken. *)
let test_engine_rewired_cable_id_keeps_queued_activity_on_its_wiring () =
  let pending = must_id "pending" in
  let patch_with ~cable_id ~to_ =
    must_parse_patch ~id:"rewire"
      (Printf.sprintf
         {|
[patch]
name = "Rewire"

[[cables]]
id = "%s"
from = "domain:tasks.out.task_submitted"
to = "%s"
wake = "now"
|}
         cable_id to_)
  in
  let original = patch_with ~cable_id:"c" ~to_:"group:pending.in.dispatch_one" in
  let rewired = patch_with ~cable_id:"c" ~to_:"keeper:review.in.inbox" in
  let renamed = patch_with ~cable_id:"c-new" ~to_:"keeper:review.in.inbox" in
  let resaved = patch_with ~cable_id:"c" ~to_:"group:pending.in.dispatch_one" in
  let cable_of (patch : Patchbay_toml.patch_doc) = List.hd patch.cables in
  let reading_testable =
    Alcotest.testable
      (fun fmt (r : Patchbay_engine.cable_activity_reading) ->
        match r with
        | Activity_unrecorded -> Format.pp_print_string fmt "unrecorded"
        | Activity_on_other_wiring -> Format.pp_print_string fmt "other wiring"
        | Activity_on_wiring { subject_key; digest; fired_at } ->
            Format.fprintf fmt "on wiring (%s, %s, %s)" subject_key digest
              (match fired_at with
               | None -> "none"
               | Some ts -> Printf.sprintf "%.1f" ts))
      ( = )
  in
  let read st patch =
    Patchbay_engine.cable_activity_on_wiring st ~patch_id:"rewire"
      ~cable:(cable_of patch)
  in
  let on_wiring env ts =
    Patchbay_engine.Activity_on_wiring
      {
        subject_key = env.Patchbay_signal.subject_key;
        digest = Patchbay_signal.envelope_revision_digest env;
        fired_at = Some ts;
      }
  in
  let busy : Patchbay_engine.group_roster list =
    [ { group_id = pending; members = [ ("rev-1", Patchbay_engine.Member_busy) ] } ]
  in
  let step ~patch ~now st env =
    Patchbay_engine.step_trigger ~patches:[ patch ] ~eval_gate:(fun _ -> true)
      ~rosters:busy ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~now_unix:now st env
  in
  let submitted id task : Patchbay_signal.trigger_envelope =
    { causes = []; event_id = id; source = Patchbay_first_class.Mod_tasks;
      subject_key = task; fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref task "r1" ]; actor = None }
  in
  let old_input = submitted "ev-old" "task-old" in
  let new_input = submitted "ev-new" "task-new" in
  let queued, _ = step ~patch:original ~now:100.0 Patchbay_engine.empty_state old_input in
  Alcotest.(check int) "the original wiring queues its input" 1
    (List.length (Patchbay_engine.group_inbox queued ~group_id:pending));
  Alcotest.check reading_testable "before the take, the original wiring shows its input"
    (on_wiring old_input 100.0) (read queued original);
  Alcotest.check reading_testable "before the take, the rewired cable shows nothing"
    Activity_on_other_wiring (read queued rewired);
  Alcotest.check reading_testable "a different cable id has no record"
    Activity_unrecorded (read queued renamed);
  Alcotest.check reading_testable "saving the same wiring again keeps its record"
    (on_wiring old_input 100.0) (read queued resaved);
  let original_jacks = Some ((cable_of original).from_jack, (cable_of original).to_jack) in
  let take ?(jacks = original_jacks) st =
    match
      Patchbay_engine.drain_group_on_member_idle ~group_id:pending
        ~keeper_name:"rev-1" ~now_unix:200.0 st
    with
    | st', Some (Patchbay_engine.Wake_keeper { envelope; endpoints; keeper_name; _ }) ->
        Alcotest.(check string) "the queued input is the one taken" "ev-old"
          envelope.event_id;
        Alcotest.(check string) "it goes to the group member" "rev-1" keeper_name;
        Alcotest.(check bool) "delivery preserves the queued item's jacks" true
          (endpoints = jacks);
        st'
    | _, (Some _ | None) -> Alcotest.fail "expected the queued input to wake rev-1"
  in
  (* The input is taken before the rewired cable carries anything. *)
  let taken = take queued in
  Alcotest.check reading_testable "after the take, the rewired cable still shows nothing"
    Activity_on_other_wiring (read taken rewired);
  Alcotest.check reading_testable "after the take, the original wiring shows the take"
    (on_wiring old_input 200.0) (read taken original);
  let first_new, _ = step ~patch:rewired ~now:300.0 taken new_input in
  Alcotest.check reading_testable "the rewired cable's first dispatch is shown"
    (on_wiring new_input 300.0) (read first_new rewired);
  (* Reverse arrival: the rewired cable dispatches before the old input is taken. *)
  let new_first, _ = step ~patch:rewired ~now:300.0 queued new_input in
  Alcotest.check reading_testable "the rewired cable's dispatch is shown"
    (on_wiring new_input 300.0) (read new_first rewired);
  let late = take new_first in
  Alcotest.check reading_testable "a late old input does not replace the new record"
    (on_wiring new_input 300.0) (read late rewired);
  Alcotest.check reading_testable "and is not shown as the original wiring's activity either"
    Activity_on_other_wiring (read late original);
  let restore json =
    match Patchbay_engine.state_of_yojson json with
    | Ok st -> st
    | Error msg -> Alcotest.failf "state round-trip failed: %s" msg
  in
  (* Older state files omitted the jack pair from queued inputs and activity. *)
  let rec without_jacks (json : Yojson.Safe.t) =
    match json with
    | `Assoc fields ->
        `Assoc (List.filter_map (function
          | ("from_jack" | "to_jack"), _ -> None
          | key, value -> Some (key, without_jacks value)) fields)
    | `List rows -> `List (List.map without_jacks rows)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> json
  in
  let legacy = restore (without_jacks (Patchbay_engine.state_to_yojson queued)) in
  Alcotest.check reading_testable "a legacy take still updates unlabelled activity"
    (on_wiring old_input 200.0) (read (take ~jacks:None legacy) original);
  let rerouted, _ = step ~patch:rewired ~now:150.0 legacy new_input in
  let drained = take ~jacks:None rerouted in
  Alcotest.check reading_testable "a legacy take cannot replace known wiring"
    (on_wiring new_input 150.0) (read drained rewired);
  Alcotest.check reading_testable "the new record stays specific to its wiring"
    Activity_on_other_wiring (read drained original);
  let restored = restore (Patchbay_engine.state_to_yojson late) in
  Alcotest.check reading_testable "the recorded wiring survives a save"
    (on_wiring new_input 300.0) (read restored rewired);
  Alcotest.check reading_testable "the original wiring stays separate after a save"
    Activity_on_other_wiring (read restored original)

let test_first_class_modules_parse_route_and_persist () =
  let reviewers = must_id "reviewers" in
  let patch =
    must_parse_patch ~id:"task-fusion"
      (first_class_patch_toml ~operator_authority:true)
  in
  Alcotest.(check int) "3 cables parsed" 3 (List.length patch.cables);
  Alcotest.(check bool)
    "in.deliberate needs operator authority" true
    (Patchbay_toml.has_operator_authority_cable patch);
  let rendered = Patchbay_toml.to_toml_string patch in
  Alcotest.(check string)
    "canonical toml stable" rendered
    (Patchbay_toml.to_toml_string (must_parse_patch ~id:"task-fusion" rendered));
  (match
     Patchbay_toml.parse_toml ~id:"task-fusion"
       (first_class_patch_toml ~operator_authority:false)
   with
  | Error (Patchbay_toml.Invalid_schema _) -> ()
  | Error other ->
      Alcotest.failf "expected Invalid_schema without operator authority, got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "in.deliberate without operator authority must fail");
  (match
     Patchbay_toml.authorize_write ~caller:(Patchbay_toml.Keeper "alice")
       ~existing:None ~candidate:patch
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper _) | Ok () ->
      Alcotest.fail "a Keeper must not wire in.deliberate");
  (* A goal_phase gate reads only a known phase. *)
  (match Patchbay_toml.parse_gate "goal_phase:g-1=verifying" with
  | Ok
      (Patchbay_signal.Gate_goal_phase_is
         { goal_id = "g-1"; phase = Patchbay_signal.Goal_verifying } as gate) ->
      Alcotest.(check string)
        "gate round-trip" "goal_phase:g-1=verifying"
        (Patchbay_toml.gate_to_string gate)
  | Ok _ -> Alcotest.fail "expected Gate_goal_phase_is g-1 verifying"
  | Error msg -> Alcotest.failf "expected a goal_phase gate, got %s" msg);
  (match Patchbay_toml.parse_gate "goal_phase:g-1=active" with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an unknown goal phase must be refused");
  let patches = [ patch ] in
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  let busy : Patchbay_engine.group_roster list =
    [ { group_id = reviewers; members = [ ("rev-1", Patchbay_engine.Member_busy) ] } ]
  in
  let deliberations fx =
    List.filter_map
      (function
        | Patchbay_engine.Trigger_fusion_deliberate
            {
              patch_id;
              authority = Patchbay_engine.Operator_declared;
              preset;
              graph = _;
              endpoints = _;
              subject_key;
              revision_digest;
              envelope = _;
              cable_id;
            } ->
            Some
              ( patch_id,
                Patchbay_first_class.slug_to_string preset,
                subject_key,
                revision_digest,
                cable_id )
        | Patchbay_engine.Wake_keeper _
        | Patchbay_engine.Enqueued_group_inbox _
        | Patchbay_engine.Emit_derived_trigger _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _ ->
            None)
      fx
  in
  let task_env transition : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "te-1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-9";
      fact = Patchbay_signal.Task_transitioned transition;
      refs = [ task_ref "task-9" "rev-1" ];
      actor = Some "bob";
    }
  in
  (* A started Task does not fire out.task_done. *)
  let st0, fx0 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:busy
      ~owner_of_subject Patchbay_engine.empty_state
      (task_env Patchbay_signal.Task_started)
  in
  Alcotest.(check int) "task_started fires nothing" 0 (List.length fx0);
  let st1, fx1 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:busy
      ~owner_of_subject st0
      (task_env Patchbay_signal.Task_done)
  in
  (match deliberations fx1 with
  | [ (patch_id, preset, subject_key, revision_digest, cable_id) ] ->
      Alcotest.(check string) "deliberate patch_id" "task-fusion" patch_id;
      Alcotest.(check string) "deliberate preset" "joj" preset;
      Alcotest.(check string) "deliberate subject" "task-9" subject_key;
      Alcotest.(check string)
        "deliberate revision digest" "task:6:task-9@5:rev-1" revision_digest;
      Alcotest.(check string) "deliberate cable" "done-deliberate" cable_id
  | other ->
      Alcotest.failf "expected one Trigger_fusion_deliberate, got %d"
        (List.length other));
  (* The same revision again is held and reported as stalled. *)
  let st2, fx2 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:busy
      ~owner_of_subject st1
      { (task_env Patchbay_signal.Task_done) with event_id = "te-2" }
  in
  Alcotest.(check int)
    "same revision does not deliberate twice" 0
    (List.length (deliberations fx2));
  Alcotest.(check bool)
    "same revision reports Patch_stalled" true
    (List.exists
       (function
         | Patchbay_engine.Emit_derived_trigger
             { fact = Patchbay_signal.Patch_stalled _; _ } ->
             true
         | _ -> false)
       fx2);
  (* goal:g-1.out.verifying hears that Goal entering Verifying, not Paused. *)
  let goal_env phase : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "ge-1";
      source = Patchbay_first_class.Mod_goal (Patchbay_first_class.Specific_goal "g-1");
      subject_key = "g-1";
      fact = Patchbay_signal.Goal_phase_changed phase;
      refs = [ goal_ref "g-1" "phase-2" ];
      actor = None;
    }
  in
  let st3, fx3 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:busy
      ~owner_of_subject st2
      (goal_env Patchbay_signal.Goal_paused)
  in
  Alcotest.(check int) "paused does not fire out.verifying" 0 (List.length fx3);
  let st4, fx4 =
    Patchbay_engine.step_trigger ~patches ~eval_gate ~rosters:busy
      ~owner_of_subject st3
      (goal_env Patchbay_signal.Goal_verifying)
  in
  (match fx4 with
  | [ Patchbay_engine.Enqueued_group_inbox item ] ->
      Alcotest.(check string) "goal cable queued" "goal-group" item.cable_id
  | _ -> Alcotest.fail "expected the busy group to queue the goal signal");
  (* The state file keeps the goal address and the typed facts. *)
  let wire = Patchbay_engine.state_to_yojson st4 in
  (match Patchbay_engine.state_of_yojson wire with
  | Error msg -> Alcotest.failf "state round-trip failed: %s" msg
  | Ok restored -> (
      Alcotest.(check string)
        "state round-trip stable"
        (Yojson.Safe.to_string wire)
        (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored));
      match Patchbay_engine.group_inbox restored ~group_id:reviewers with
      | [ item ] ->
          Alcotest.(check string)
            "restored source" "goal:g-1"
            (Patchbay_first_class.module_addr_to_string item.envelope.source);
          Alcotest.(check string)
            "restored fact" "goal_phase_changed:verifying"
            (Patchbay_signal.trigger_fact_to_string item.envelope.fact)
      | other ->
          Alcotest.failf "expected one restored inbox item, got %d"
            (List.length other)));
  (* No older layout is read. *)
  let older =
    match wire with
    | `Assoc fields ->
        `Assoc
          (List.map
             (fun (key, value) ->
               if String.equal key "version" then
                 (key, `Int (Patchbay_engine.state_version - 1))
               else (key, value))
             fields)
    | other -> other
  in
  match Patchbay_engine.state_of_yojson older with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an older state version must be refused"

let test_wake_decision_table_matches_extraction () =
  let module FC = Patchbay_first_class in
  let module W = Patchbay_wake_laws in
  (* Check the extracted input contract and the exported engine classifiers.
     The engine supplies pending=false; the model's pending=true cases below
     do not assert that a real queue coalesces or consumes an input. Actual
     input-to-hold construction and receipt transitions need engine tests. *)
  let label_hold = function
    | W.No_hold -> "no_hold"
    | W.Held_same false -> "held_same(announced=false)"
    | W.Held_same true -> "held_same(announced=true)"
    | W.Held_other -> "held_other"
  in
  let label_kind = function
    | W.Turn_bearing -> "turn_bearing"
    | W.Turnless -> "turnless"
  in
  let label_wake = function
    | W.Wake_steer -> "steer"
    | W.Wake_now -> "now"
    | W.Wake_at_tick -> "at_tick"
    | W.Wake_carry -> "carry"
  in
  let label_decision = function
    | W.Deliver -> "deliver"
    | W.Coalesce -> "coalesce"
    | W.Block_announce -> "stalled"
    | W.Block_quiet -> "quiet"
  in
  let decision = Alcotest.testable
      (fun fmt value -> Format.pp_print_string fmt (label_decision value)) ( = ) in
  (* Row order follows all_holds: unseen, repeated/unannounced,
     repeated/announced, changed. Coalesce remains distinct from Deliver. *)
  let ordinary = [W.Deliver; W.Block_announce; W.Block_quiet; W.Deliver] in
  let carry = [W.Deliver; W.Block_quiet; W.Block_quiet; W.Deliver] in
  let pending = List.map (fun _ -> W.Coalesce) W.all_holds in
  let rows =
    [ W.Wake_steer, W.Turn_bearing, false, ordinary;
      W.Wake_steer, W.Turn_bearing, true, pending;
      W.Wake_now, W.Turn_bearing, false, ordinary;
      W.Wake_now, W.Turn_bearing, true, pending;
      W.Wake_at_tick, W.Turn_bearing, false, ordinary;
      W.Wake_at_tick, W.Turn_bearing, true, pending;
      W.Wake_carry, W.Turn_bearing, false, carry;
      W.Wake_carry, W.Turn_bearing, true, carry;
      W.Wake_steer, W.Turnless, false, ordinary;
      W.Wake_steer, W.Turnless, true, ordinary;
      W.Wake_now, W.Turnless, false, ordinary;
      W.Wake_now, W.Turnless, true, ordinary;
      W.Wake_at_tick, W.Turnless, false, ordinary;
      W.Wake_at_tick, W.Turnless, true, ordinary;
      W.Wake_carry, W.Turnless, false, ordinary;
      W.Wake_carry, W.Turnless, true, ordinary ]
  in
  List.iter (fun (wake, kind, pending, expected) ->
      List.iter2 (fun hold expected ->
          Alcotest.check decision
            (Printf.sprintf "%s/%s/pending=%b/%s" (label_wake wake)
               (label_kind kind) pending (label_hold hold))
            expected (W.decide wake kind pending hold)) W.all_holds expected) rows;
  Alcotest.(check int) "every wake x kind x pending x hold cell is checked"
    (List.length W.all_wake_modes * List.length W.all_target_kinds
     * List.length [false; true] * List.length W.all_holds)
    (List.fold_left (fun count (_, _, _, outcomes) -> count + List.length outcomes) 0 rows);
  List.iter (fun (wake, expected) ->
      let cable = make_cable ~id:"classifier" ~from_owner:(FC.Mod_keeper "a")
          ~from_port:FC.Out_turn_closed ~to_target:(FC.Mod_keeper "b")
          ~to_port:FC.In_keeper_inbox ~wake () in
      Alcotest.(check string) "the engine classifies the actual cable wake"
        (label_wake expected) (label_wake (Patchbay_engine.wake_mode_of_cable cable)))
    [FC.Wake_steer, W.Wake_steer; FC.Wake_now, W.Wake_now; FC.Wake_at_tick, W.Wake_at_tick; FC.Wake_carry, W.Wake_carry];
  List.iter (fun (label, target, expected) ->
      Alcotest.(check string) label (label_kind expected)
        (label_kind (Patchbay_engine.wake_target_kind target)))
    [ "keeper is turn bearing", FC.Mod_keeper "k", W.Turn_bearing;
      "group is turn bearing", FC.Mod_group (must_id "g"), W.Turn_bearing;
      "addon is turnless", FC.Mod_addon {run_id="r"; installation_id="i"}, W.Turnless;
      "fusion is turnless", FC.Mod_fusion (must_id "f"), W.Turnless ]

let test_turnless_stall_follows_the_held_revision target () =
  let module E = Patchbay_engine in
  let patch = must_parse_patch ~id:"turnless"
    (Printf.sprintf {|
[patch]
name = "Task revisions"
operator_authority = true
[[cables]]
id = "work"
from = "domain:tasks.out.task_submitted"
to = "%s"
|} target) in
  let submit state task_id revision_digest event_id =
    let input = Patchbay_producer.envelope (Task_moved
      { event_id; task_id; move = Submitted; goal_ids = []; revision_digest; actor = Some "maker" }) in
    let causes = E.roots_of_event (close_event "maker" ("turn-" ^ event_id) []) in
    E.step_trigger ~patches:[patch] ~rosters:[] ~eval_gate:(fun _ -> true)
      ~owner_of_subject:(fun ~subject_key:_ -> None) state {input with causes}
  in
  let deliver state task_id revision occurrence =
    match submit state task_id revision occurrence with
    | next, [E.Trigger_addon_refresh _] | next, [E.Trigger_fusion_deliberate _] -> next
    | _ -> Alcotest.failf "%s did not receive a new revision" target
  in
  let stall state task_id revision occurrence =
    match submit state task_id revision occurrence with
    | next, [E.Emit_derived_trigger { fact = Patchbay_signal.Patch_stalled _; _ }] -> next
    | _ -> Alcotest.failf "%s did not announce the first hold" target
  in
  let quiet state occurrence =
    let state, effects = submit state "a" "r1" occurrence in
    Alcotest.(check bool) (target ^ " keeps the repeated revision quiet") true (effects = []);
    state
  in
  let state = deliver E.empty_state "a" "r1" "a1" in
  let state = stall state "a" "r1" "a2" in
  let state = quiet state "a3" in
  let state = deliver state "b" "r1" "b1" in
  let state = stall state "b" "r1" "b2" in
  let state = Result.get_ok (E.state_of_yojson (E.state_to_yojson state)) in
  let state = quiet state "a4" in
  let state = deliver state "a" "r2" "a5" in
  ignore (stall state "a" "r2" "a6")

(* #58026: Ref-less envelopes (Turn_closed, Tool_settled, Group_all_idle,
   ref-less Barrier_released) with causal roots must hash their causal root
   identities instead of per-occurrence event_id so repeated deliveries into
   turnless targets (Mod_addon / Mod_fusion) and carry cables engage
   Sample & Hold and stall once instead of looping forever. Independent
   ref-less occurrences with causes = [] remain distinguished by event_id. *)
let test_refless_causal_digest_and_turnless_hold () =
  let module S = Patchbay_signal in
  let module P = Patchbay_producer in
  let module E = Patchbay_engine in
  let root id rev visits : S.causal_root =
    { root_event_id = id; revision_digest = rev; visits }
  in
  let visit : S.cable_visit =
    { patch_id = "p"; cable_id = "c"; recipient = S.Keeper_visit "maker" }
  in
  let r1 = root "orig-1" "rev-1" [] in
  let r1_visited = root "orig-1" "rev-1" [ visit ] in
  let r2 = root "orig-2" "rev-2" [] in
  (* 1. Digest laws: causal identity ignores event_id and visits; collision-free;
        independent causes = [] keeps per-occurrence event_id. *)
  let d1 = S.envelope_revision_digest (close_event "maker" "turn-1" [ r1 ]) in
  let d1_again =
    S.envelope_revision_digest (close_event "maker" "turn-2" [ r1_visited ])
  in
  let d2 = S.envelope_revision_digest (close_event "maker" "turn-3" [ r2 ]) in
  Alcotest.(check string)
    "same causal root ignores event_id and visits" d1 d1_again;
  Alcotest.(check bool)
    "different causal root advances digest" false (String.equal d1 d2);
  let d_indep_1 = S.envelope_revision_digest (close_event "maker" "indep-1" []) in
  let d_indep_2 = S.envelope_revision_digest (close_event "maker" "indep-2" []) in
  Alcotest.(check bool)
    "independent ref-less occurrences stay distinct" false
    (String.equal d_indep_1 d_indep_2);
  Alcotest.(check bool)
    "causal digest is distinct from independent event digest" false
    (String.equal d1 d_indep_1);
  let d_at_a =
    S.envelope_revision_digest (close_event "maker" "t1" [ root "a@b" "c" [] ])
  in
  let d_at_b =
    S.envelope_revision_digest (close_event "maker" "t2" [ root "a" "b@c" [] ])
  in
  Alcotest.(check bool)
    "causal digest distinguishes '@' boundary" false (String.equal d_at_a d_at_b);
  let d_pipe_a =
    S.envelope_revision_digest
      (close_event "maker" "t1" [ root "x" "1|cause:1:y@1:2" [] ])
  in
  let d_pipe_b =
    S.envelope_revision_digest
      (close_event "maker" "t2" [ root "x" "1" []; root "y" "2" [] ])
  in
  Alcotest.(check bool)
    "causal digest distinguishes '|' boundary" false
    (String.equal d_pipe_a d_pipe_b);
  (* 2. Turnless targets (Mod_addon in.refresh, Mod_addon in.act, Mod_fusion
        in.deliberate) hold repeated ref-less Turn_closed, Tool_settled,
        Group_all_idle, and ref-less Join Barrier_released on unchanged causes. *)
  let is_dispatch = function
    | E.Trigger_addon_refresh _ | E.Trigger_addon_act _
    | E.Trigger_fusion_deliberate _ ->
        true
    | E.Wake_keeper _ | E.Enqueued_group_inbox _ | E.Emit_derived_trigger _
    | E.Quorum_understaffed _ ->
        false
  in
  let reopen st =
    match E.state_of_yojson (E.state_to_yojson st) with
    | Ok s -> s
    | Error detail -> Alcotest.fail detail
  in
  let squad = must_id "squad" in
  let tool_event id causes =
    let env =
      P.envelope
        (P.Tool_settled
           { event_id = id; tool_name = "inspect"; outcome = P.Succeeded; actor = Some "maker" })
    in
    { env with causes }
  in
  let idle_event id causes =
    let env = P.envelope (P.Group_all_idle { event_id = id; group_id = squad }) in
    { env with causes }
  in
  let check_target (target, idle_port) =
    let patch =
      must_parse_patch ~id:"refless-turnless"
        (Printf.sprintf
           {|
[patch]
name = "Ref-less turnless hold"
operator_authority = true
[[utilities]]
id = "j"
kind = "join"
slots = ["s1", "s2"]
[[cables]]
id = "c-turn"
from = "keeper:maker.out.turn_closed"
to = "%s"
[[cables]]
id = "c-tool"
from = "tool:inspect.out.succeeded"
to = "%s"
[[cables]]
id = "c-idle"
from = "group:squad.out.%s"
to = "%s"
[[cables]]
id = "j-s1"
from = "keeper:joined.out.turn_closed"
to = "utility:j.in.slot:s1"
[[cables]]
id = "j-s2"
from = "keeper:joined.out.turn_closed"
to = "utility:j.in.slot:s2"
[[cables]]
id = "c-join"
from = "utility:j.out.fire"
to = "%s"
|}
           target target idle_port target target)
    in
    let step st env =
      E.step_trigger ~patches:[ patch ] ~rosters:[] ~eval_gate:(fun _ -> true)
        ~owner_of_subject:(fun ~subject_key:_ -> None) st env
    in
    let check_sequence ~label ~expected_stall_source ~mk =
      let st, fx1 = step E.empty_state (mk "ev-1" [ r1 ]) in
      Alcotest.(check int) (label ^ ": 1st delivers") 1
        (List.length (List.filter is_dispatch fx1));
      Alcotest.(check (list string)) (label ^ ": 1st has no stall") []
        (feedback_stalls fx1);
      let st, fx2 = step st (mk "ev-2" [ r1_visited ]) in
      Alcotest.(check int) (label ^ ": 2nd held") 0
        (List.length (List.filter is_dispatch fx2));
      Alcotest.(check (list string)) (label ^ ": 2nd stalls once")
        [ expected_stall_source ] (feedback_stalls fx2);
      let st, fx3 = step (reopen st) (mk "ev-3" [ r1_visited ]) in
      Alcotest.(check int) (label ^ ": 3rd stays quiet after restart") 0
        (List.length (List.filter is_dispatch fx3));
      Alcotest.(check (list string)) (label ^ ": 3rd emits no second stall") []
        (feedback_stalls fx3);
      let st, fx4 = step st (mk "ev-4" [ r2; r1_visited ]) in
      Alcotest.(check int) (label ^ ": new causal root delivers again") 1
        (List.length (List.filter is_dispatch fx4));
      Alcotest.(check (list string)) (label ^ ": new root has no stall") []
        (feedback_stalls fx4);
      st
    in
    ignore
      (check_sequence ~label:(target ^ " turn_closed")
         ~expected_stall_source:"keeper:maker" ~mk:(close_event "maker"));
    let st_tool =
      check_sequence ~label:(target ^ " tool_settled")
        ~expected_stall_source:"tool:inspect" ~mk:tool_event
    in
    let _, fx_indep = step st_tool (tool_event "indep-tool" []) in
    Alcotest.(check int)
      (target ^ " independent tool_settled still delivers") 1
      (List.length (List.filter is_dispatch fx_indep));
    ignore
      (check_sequence ~label:(target ^ " group_all_idle")
         ~expected_stall_source:"group:squad" ~mk:idle_event);
    ignore
      (check_sequence ~label:(target ^ " ref-less join barrier_released")
         ~expected_stall_source:"utility:j" ~mk:(close_event "joined"))
  in
  List.iter check_target
    [
      ("addon:run1/worker.in.refresh", "all_idle");
      ("addon:run1/worker.in.act:go", "all_idle");
      ("fusion:judge.in.deliberate", "all");
    ];
  (* 3. Carry cable receiving repeated ref-less causal events holds quietly
        without emitting Patch_stalled, and delivers again on new causal work. *)
  let carry_patch =
    must_parse_patch ~id:"refless-carry"
      {|
[patch]
name = "Ref-less carry hold"
[[cables]]
id = "carry-close"
from = "keeper:maker.out.turn_closed"
to = "keeper:watcher.in.inbox"
wake = "carry"
exclude_actor = false
|}
  in
  let step_carry st env =
    E.step_trigger ~patches:[ carry_patch ] ~rosters:[] ~eval_gate:(fun _ -> true)
      ~owner_of_subject:(fun ~subject_key:_ -> None) st env
  in
  let st, fx1 = step_carry E.empty_state (close_event "maker" "c1" [ r1 ]) in
  Alcotest.(check (list string)) "carry 1st delivers" [ "watcher" ]
    (woke_keepers fx1);
  let st, fx2 = step_carry st (close_event "maker" "c2" [ r1_visited ]) in
  Alcotest.(check (list string)) "carry 2nd suppressed" [] (woke_keepers fx2);
  Alcotest.(check (list string)) "carry never stalls" [] (feedback_stalls fx2);
  let _, fx3 = step_carry st (close_event "maker" "c3" [ r2 ]) in
  Alcotest.(check (list string)) "carry advances on new causal root" [ "watcher" ]
    (woke_keepers fx3)

(* Engine coverage for a repeated carry revision: no new dispatch and no
   Patch_stalled announcement. This complements the extracted decision table. *)
let test_engine_carry_repeat_is_quiet () =
  let patch =
    must_parse_patch ~id:"carry-quiet"
      {|
[patch]
name = "carry repeat stays quiet"

[[cables]]
id = "carry-inbox"
from = "group:builders.out.task_submitted"
to = "keeper:bob.in.inbox"
wake = "carry"
exclude_actor = false

[[cables]]
id = "stalled-esc"
from = "group:builders.out.stalled"
to = "keeper:arch.in.inbox"
wake = "now"
exclude_actor = false
|}
  in
  let env : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "carry-1";
      source = Patchbay_first_class.Mod_group (must_id "builders");
      subject_key = "t-carry";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "t-carry" "d1" ];
      actor = Some "carol";
    }
  in
  let st1, fx1 =
    Patchbay_engine.step_trigger ~patches:[ patch ] ~eval_gate:(fun _ -> true)
      ~rosters:[] ~owner_of_subject:(fun ~subject_key:_ -> None)
      Patchbay_engine.empty_state env
  in
  Alcotest.(check (list string))
    "a carry cable still delivers the first revision" [ "bob" ] (woke_keepers fx1);
  let st2, fx2 =
    Patchbay_engine.step_trigger ~patches:[ patch ] ~eval_gate:(fun _ -> true)
      ~rosters:[] ~owner_of_subject:(fun ~subject_key:_ -> None) st1
      { env with event_id = "carry-2" }
  in
  Alcotest.(check (list string))
    "a repeated revision on the carry cable wakes nobody" [] (woke_keepers fx2);
  Alcotest.(check bool)
    "a repeated revision on the carry cable emits no Patch_stalled" false
    (List.exists
       (function
         | Patchbay_engine.Emit_derived_trigger
             { fact = Patchbay_signal.Patch_stalled _; _ } ->
             true
         | _ -> false)
       fx2);
  Alcotest.(check int)
    "a repeated revision on the carry cable emits no effect at all" 0
    (List.length fx2);
  Alcotest.(check (option string))
    "the recorded Sample & Hold digest is unchanged by the quiet repeat"
    (Patchbay_engine.last_sample_hold_digest st1 ~patch_id:"carry-quiet"
       ~cable_id:"carry-inbox" ~subject_key:"t-carry")
    (Patchbay_engine.last_sample_hold_digest st2 ~patch_id:"carry-quiet"
       ~cable_id:"carry-inbox" ~subject_key:"t-carry");
  Alcotest.(check bool)
    "the first revision did record a Sample & Hold digest" true
    (Option.is_some
       (Patchbay_engine.last_sample_hold_digest st2 ~patch_id:"carry-quiet"
          ~cable_id:"carry-inbox" ~subject_key:"t-carry"))

let test_heard_at_address_sets_and_wake_deduplication () =
  let module FC = Patchbay_first_class in
  let builders = must_id "builders" in
  let rfc_board = must_id "rfc" in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = builders;
        members =
          [
            ("alice", Patchbay_engine.Member_idle);
            ("bob", Patchbay_engine.Member_idle);
          ];
      };
    ]
  in
  let heard_strings env =
    Patchbay_engine.heard_at ~rosters env
    |> List.map FC.module_addr_to_string
  in
  (* 1. goal:<id> -> [goal:<id>; domain:goals] *)
  Alcotest.(check (list string))
    "goal:<id> heard at goal:<id> and domain:goals"
    [ "goal:g-42"; "domain:goals" ]
    (heard_strings
       { causes = [];
         Patchbay_signal.event_id = "e-goal";
         source = FC.Mod_goal (FC.Specific_goal "g-42");
         subject_key = "g-42";
         fact = Patchbay_signal.Goal_phase_changed Patchbay_signal.Goal_verifying;
         refs = [ goal_ref "g-42" "rev-1" ];
         actor = None;
       });
  (* 2. board:<slug> -> [board:<slug>; domain:board] *)
  Alcotest.(check (list string))
    "board:<slug> heard at board:<slug> and domain:board"
    [ "board:rfc"; "domain:board" ]
    (heard_strings
       { causes = [];
         Patchbay_signal.event_id = "e-board";
         source = FC.Mod_board (FC.Sub_board rfc_board);
         subject_key = "post-1";
         fact = Patchbay_signal.Turn_closed;
         refs = [];
         actor = Some "alice";
       });
  (* 3. domain:tasks Task_submitted (grouped vs ungrouped) vs other transitions *)
  let submit_alice =
    Patchbay_producer.envelope
      (Patchbay_producer.Task_moved
         {
           event_id = "e-sub-a";
           task_id = "t-1";
           move = Patchbay_producer.Submitted;
           goal_ids = [];
           revision_digest = "rev-1";
           actor = Some "alice";
         })
  in
  Alcotest.(check (list string))
    "Task_submitted by grouped alice"
    [ "domain:tasks"; "keeper:alice"; "group:builders" ]
    (heard_strings submit_alice);
  let submit_solo =
    Patchbay_producer.envelope
      (Patchbay_producer.Task_moved
         {
           event_id = "e-sub-s";
           task_id = "t-2";
           move = Patchbay_producer.Submitted;
           goal_ids = [];
           revision_digest = "rev-1";
           actor = Some "solo";
         })
  in
  Alcotest.(check (list string))
    "Task_submitted by ungrouped solo"
    [ "domain:tasks"; "keeper:solo" ]
    (heard_strings submit_solo);
  let done_alice =
    Patchbay_producer.envelope
      (Patchbay_producer.Task_moved
         {
           event_id = "e-done";
           task_id = "t-1";
           move =
             Patchbay_producer.Transitioned Patchbay_signal.Task_done;
           goal_ids = [];
           revision_digest = "rev-2";
           actor = Some "alice";
         })
  in
  Alcotest.(check (list string))
    "Task_done stays at domain:tasks only" [ "domain:tasks" ]
    (heard_strings done_alice);
  (* 4. domain:verifier verdict with producer P keeps judge actor *)
  let verdict_env =
    Patchbay_producer.envelope
      (Patchbay_producer.Verdict_given
         {
           event_id = "e-ver";
           task_id = "t-1";
           verification_id = "ver-1";
           verdict = Patchbay_signal.Verdict_approved;
           goal_ids = [];
           producer = Some "alice";
           actor = Some "judge-rt";
         })
  in
  Alcotest.(check (option string))
    "verdict actor remains judge-rt" (Some "judge-rt") verdict_env.actor;
  Alcotest.(check (list string))
    "verdict heard at domain:verifier, keeper:alice, group:builders"
    [ "domain:verifier"; "keeper:alice"; "group:builders" ]
    (heard_strings verdict_env);
  (* 5. keeper:K Turn_closed & Patch_stalled -> [keeper:K; group:G(K)] *)
  let turn_env =
    Patchbay_producer.envelope
      (Patchbay_producer.Keeper_turn_closed
         { event_id = "e-turn"; keeper_name = "alice" })
  in
  Alcotest.(check (list string))
    "keeper turn_closed heard at keeper and group"
    [ "keeper:alice"; "group:builders" ]
    (heard_strings turn_env);
  let stalled_alice : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "e-stall";
      source = FC.Mod_keeper "alice";
      subject_key = "t-1";
      fact = Patchbay_signal.Patch_stalled None;
      refs = [];
      actor = Some "alice";
    }
  in
  Alcotest.(check (list string))
    "keeper stalled heard at keeper and group"
    [ "keeper:alice"; "group:builders" ]
    (heard_strings stalled_alice);
  (* The stronger wake keeps both cables; a held event rings at the recipient. *)
  let patch =
    must_parse_patch ~id:"heard-merge"
      {|
[patch]
name = "Heard-at and wake merge"

[[cables]]
id = "c-keeper-carry"
from = "keeper:alice.out.task_submitted"
to = "keeper:watcher.in.inbox"
wake = "carry"

[[cables]]
id = "c-group-now"
from = "group:builders.out.all"
to = "keeper:watcher.in.inbox"
wake = "now"

[[cables]]
id = "c-group-verdict"
from = "group:builders.out.verdict_approved"
to = "keeper:lead.in.inbox"
wake = "at_tick"

[[cables]]
id = "c-stall-esc"
from = "keeper:watcher.out.stalled"
to = "keeper:arch.in.inbox"
wake = "now"
|}
  in
  let st1, fx1 =
    Patchbay_engine.step_trigger ~patches:[ patch ] ~eval_gate:(fun _ -> true)
      ~rosters ~owner_of_subject:(fun ~subject_key:_ -> None)
      Patchbay_engine.empty_state submit_alice
  in
  let watcher_wakes =
    List.filter_map
      (function
        | Patchbay_engine.Wake_keeper { keeper_name; wake; cable_id; _ }
          when String.equal keeper_name "watcher" ->
            Some (FC.wake_mode_to_string wake, cable_id)
        | _ -> None)
      fx1
  in
  Alcotest.(check (list (pair string string)))
    "merged single Wake_now for (watcher, e-sub-a)"
    [ ("now", "c-group-now") ]
    watcher_wakes;
  (* Duplicate submit_alice stalls c-keeper-carry (owner keeper:alice), whose
     The blocked watcher's stalled cable wakes the architect. *)
  let st2, fx2 =
    Patchbay_engine.step_trigger ~patches:[ patch ] ~eval_gate:(fun _ -> true)
      ~rosters ~owner_of_subject:(fun ~subject_key:_ -> None) st1
      { submit_alice with event_id = "e-sub-a-dup" }
  in
  Alcotest.(check (list string))
    "the blocked target rings keeper:watcher.out.stalled"
    [ "arch" ] (woke_keepers fx2);
  (* The verdict is heard at group:builders (producer=alice), so both the
     group out.all cable (-> watcher) and out.verdict_approved (-> lead) ring. *)
  let _, fx3 =
    Patchbay_engine.step_trigger ~patches:[ patch ] ~eval_gate:(fun _ -> true)
      ~rosters ~owner_of_subject:(fun ~subject_key:_ -> None) st2 verdict_env
  in
  Alcotest.(check (list string))
    "verdict producer fires group:builders.out.verdict_approved"
    [ "watcher"; "lead" ]
    (woke_keepers fx3);
  (* JSON round-trip with producer on queued verdict envelope *)
  let busy_rosters : Patchbay_engine.group_roster list =
    [ { group_id = builders; members = [ ("bob", Patchbay_engine.Member_busy) ] } ]
  in
  let q_patch =
    must_parse_patch ~id:"q-verdict"
      "[patch]\nname = \"Q\"\n[[cables]]\nid = \"qv\"\nfrom = \"domain:verifier.out.verdict_approved\"\nto = \"group:builders.in.dispatch_one\"\nexclude_actor = false\n"
  in
  let st_q, _ =
    Patchbay_engine.step_trigger ~patches:[ q_patch ]
      ~eval_gate:(fun _ -> true) ~rosters:busy_rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      Patchbay_engine.empty_state verdict_env
  in
  let wire = Patchbay_engine.state_to_yojson st_q in
  match Patchbay_engine.state_of_yojson wire with
  | Error msg -> Alcotest.failf "verdict producer JSON round-trip failed: %s" msg
  | Ok restored ->
      Alcotest.(check string)
        "verdict producer JSON canonical round-trip"
        (Yojson.Safe.to_string wire)
        (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored))

(* #58026: nothing runs [[inserts]] until RFC-a-patch-cable Stage 3, so the
   one writer of patch files refuses a patch that declares them, even from an
   Operator. A file that already holds one still parses and loads. *)
let test_save_atomic_refuses_inserts_until_they_run () =
  let hook : Patchbay_signal.insert_binding =
    {
      id = "guard";
      target_scope = `All_keepers;
      point = Patchbay_signal.Before_turn;
      handler_addon = None;
      gate = Some Patchbay_signal.Gate_approval_clear;
    }
  in
  let hooked : Patchbay_toml.patch_doc =
    {
      id = "hooked";
      name = "Hooked";
      description = "";
      enabled = true;
      operator_authority = true;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables = [];
      inserts = [ hook ];
    }
  in
  let path config_root = Patchbay_toml.patch_file_path ~config_root ~id:"hooked" in
  let names needle msg =
    let nl = String.length needle and ml = String.length msg in
    let rec loop i =
      i + nl <= ml && (String.equal (String.sub msg i nl) needle || loop (i + 1))
    in
    loop 0
  in
  let refused_for_inserts ~label result =
    match result with
    | Error (Patchbay_toml.Save_rejected msg) ->
        Alcotest.(check bool)
          (Printf.sprintf "%s: the refusal names [[inserts]]: %s" label msg)
          true
          (names "[[inserts]] do not run yet" msg)
    | Error (Patchbay_toml.Save_unproduced_cables errs) ->
        Alcotest.failf
          "%s: [[inserts]] came back as unproduced cables: %s" label
          (errs
          |> List.map Patchbay_toml.unproduced_cable_to_string
          |> String.concat "; ")
    | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
        Alcotest.failf "%s: [[inserts]] came back as a storage failure: %s" label
          msg
    | Ok () -> Alcotest.failf "%s: a patch that declares [[inserts]] was saved" label
  in
  with_temp_dir (fun config_root ->
      (* The authority check runs first: a Keeper hears that the patch needs
         the Operator, not that its hooks do not run. *)
      (match
         Patchbay_toml.save_atomic ~config_root
           ~caller:(Patchbay_toml.Keeper "alice") ~existing:None hooked
       with
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            (Printf.sprintf "a Keeper is refused for authority first: %s" msg)
            true
            (names "requires Operator" msg
            && not (names "[[inserts]] do not run yet" msg))
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf
            "a Keeper's authority refusal came back as unproduced cables: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
          Alcotest.failf "a Keeper's refusal came back as a storage failure: %s" msg
      | Ok () -> Alcotest.fail "a Keeper saved a patch that declares [[inserts]]");
      refused_for_inserts ~label:"Operator, new patch"
        (Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:None hooked);
      Alcotest.(check bool)
        "hooked.toml is not written" false (Sys.file_exists (path config_root));
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:None { hooked with inserts = [] }
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "the same patch without [[inserts]] should save: %s"
            (save_error_text err));
      (match
         Fs_compat.save_file_atomic (path config_root)
           (Patchbay_toml.to_toml_string hooked)
       with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "offline write failed: %s" msg);
      let on_disk =
        match (Patchbay_toml.scan_dir ~config_root).active_patches with
        | [ ({ id = "hooked"; _ } as d) ] -> d
        | docs ->
            Alcotest.failf "scan_dir should load the one hooked file, got %d"
              (List.length docs)
      in
      Alcotest.(check int)
        "scan_dir still loads a file that holds [[inserts]]" 1
        (List.length on_disk.inserts);
      (* Switching the stored patch off while it keeps its hooks is refused too,
         and the file is left as it was. Saving it without the hooks works. *)
      let before = In_channel.with_open_bin (path config_root) In_channel.input_all in
      refused_for_inserts ~label:"Operator, disabling a stored patch with hooks"
        (Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:(Some on_disk) { on_disk with enabled = false });
      Alcotest.(check string)
        "the stored file is unchanged" before
        (In_channel.with_open_bin (path config_root) In_channel.input_all);
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:(Some on_disk)
           { on_disk with enabled = false; inserts = [] }
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "the stored patch without [[inserts]] should save: %s"
            (save_error_text err));
      Alcotest.(check bool)
        "the saved file declares no [[inserts]]" false
        (names "[[inserts]]"
           (In_channel.with_open_bin (path config_root) In_channel.input_all)))

(* #58026: save_atomic refuses cables whose source jack has no runtime
   producer (tool:<name>.out.called, board:<slug>.out.<port>) with a typed
   Save_unproduced_cables error, while scan_dir/parse_toml still load
   pre-existing files on disk and produced/engine/utility jacks still save. *)
let test_save_atomic_refuses_unproduced_cables () =
  let module FC = Patchbay_first_class in
  let make_doc ?(operator_authority = false) ?(utilities = []) ~id cables :
      Patchbay_toml.patch_doc =
    {
      id;
      name = "Dead cable check";
      description = "";
      enabled = true;
      operator_authority;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities;
      cables;
      inserts = [];
    }
  in
  let called_cable =
    make_cable ~id:"c-tool-called" ~from_owner:(FC.Mod_tool "masc_transition")
      ~from_port:FC.Out_tool_called ~to_target:(FC.Mod_keeper "alice")
      ~to_port:FC.In_keeper_inbox ()
  in
  let rfc = must_id "rfc" in
  let board_cables =
    [
      make_cable ~id:"c-board-post" ~from_owner:(FC.Mod_board (FC.Sub_board rfc))
        ~from_port:FC.Out_board_post_published ~to_target:(FC.Mod_keeper "alice")
        ~to_port:FC.In_keeper_inbox ();
      make_cable ~id:"c-board-comment"
        ~from_owner:(FC.Mod_board (FC.Sub_board rfc))
        ~from_port:FC.Out_board_comment_published
        ~to_target:(FC.Mod_keeper "alice") ~to_port:FC.In_keeper_inbox ();
      make_cable ~id:"c-board-upvote"
        ~from_owner:(FC.Mod_board (FC.Sub_board rfc))
        ~from_port:FC.Out_board_upvoted ~to_target:(FC.Mod_keeper "alice")
        ~to_port:FC.In_keeper_inbox ();
      make_cable ~id:"c-board-all" ~from_owner:(FC.Mod_board FC.All_boards)
        ~from_port:FC.Out_all ~to_target:(FC.Mod_keeper "alice")
        ~to_port:FC.In_keeper_inbox ();
    ]
  in
  let expect_unproduced ~label expected_pairs result =
    match result with
    | Error (Patchbay_toml.Save_unproduced_cables errs) ->
        let actual =
          List.map
            (fun (e : Patchbay_toml.unproduced_cable) ->
              (e.cable_id, FC.out_jack_to_string e.from_jack))
            errs
        in
        Alcotest.(check (list (pair string string))) label expected_pairs actual
    | Error (Patchbay_toml.Save_rejected msg) ->
        Alcotest.failf "%s: expected Save_unproduced_cables, got Save_rejected: %s"
          label msg
    | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
        Alcotest.failf
          "%s: expected Save_unproduced_cables, got Save_storage_failed: %s"
          label detail
    | Ok () -> Alcotest.failf "%s: expected refusal, got Ok ()" label
  in
  with_temp_dir (fun config_root ->
      let called_doc = make_doc ~id:"dead-tool" [ called_cable ] in
      expect_unproduced ~label:"tool:X.out.called refused"
        [ ("c-tool-called", "tool:masc_transition.out.called") ]
        (Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:None called_doc);
      Alcotest.(check bool)
        "dead-tool.toml not created on disk" false
        (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"dead-tool"));
      let board_doc = make_doc ~id:"dead-board" board_cables in
      expect_unproduced ~label:"board outputs refused"
        [
          ("c-board-post", "board:rfc.out.post_published");
          ("c-board-comment", "board:rfc.out.comment_published");
          ("c-board-upvote", "board:rfc.out.upvoted");
          ("c-board-all", "domain:board.out.all");
        ]
        (Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:None board_doc);
      Alcotest.(check bool)
        "dead-board.toml not created on disk" false
        (Sys.file_exists
           (Patchbay_toml.patch_file_path ~config_root ~id:"dead-board"));
      (* Authority check runs before dead-cable check: a Keeper wiring in.act
         from tool:X.out.called hears authority denial first. *)
      let unauth_act_dead =
        make_doc ~id:"keeper-act-dead" ~operator_authority:true
          [
            make_cable ~id:"c-act-dead"
              ~from_owner:(FC.Mod_tool "masc_transition")
              ~from_port:FC.Out_tool_called
              ~to_target:(FC.Mod_addon { run_id = "r1"; installation_id = "a1" })
              ~to_port:(FC.In_addon_act "run") ();
          ]
      in
      (match
         Patchbay_toml.save_atomic ~config_root
           ~caller:(Patchbay_toml.Keeper "alice") ~existing:None unauth_act_dead
       with
      | Error (Patchbay_toml.Save_rejected _) -> ()
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf
            "authority refusal should precede unproduced-cable check, got: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
          Alcotest.failf "unexpected storage failure: %s" detail
      | Ok () -> Alcotest.fail "keeper saved operator_authority dead patch");
      (* Pre-existing file on disk with a dead cable still loads via scan_dir;
         disabling it while keeping the dead cable fails without touching bytes;
         fixing the cable to out.succeeded saves cleanly. *)
      let legacy_path =
        Patchbay_toml.patch_file_path ~config_root ~id:"dead-tool"
      in
      Fs_compat.mkdir_p (Patchbay_toml.patches_dir ~config_root);
      (match
         Fs_compat.save_file_atomic legacy_path
           (Patchbay_toml.to_toml_string called_doc)
       with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "seed legacy file failed: %s" msg);
      let on_disk =
        match (Patchbay_toml.scan_dir ~config_root).active_patches with
        | [ ({ id = "dead-tool"; _ } as d) ] -> d
        | docs ->
            Alcotest.failf "scan_dir should load pre-existing file, got %d"
              (List.length docs)
      in
      let before = In_channel.with_open_bin legacy_path In_channel.input_all in
      expect_unproduced ~label:"disabling while keeping dead cable refused"
        [ ("c-tool-called", "tool:masc_transition.out.called") ]
        (Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:(Some on_disk) { on_disk with enabled = false });
      Alcotest.(check string)
        "pre-existing file bytes unchanged after refusal" before
        (In_channel.with_open_bin legacy_path In_channel.input_all);
      let fixed_cable =
        {
          called_cable with
          from_jack =
            { owner = FC.Mod_tool "masc_transition"; port = FC.Out_tool_succeeded };
        }
      in
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:(Some on_disk)
           { on_disk with enabled = false; cables = [ fixed_cable ] }
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "fixed cable should save: %s" (save_error_text err));
      (* Produced observer jacks, engine stall jacks, utility outputs, and
         add-on outputs all pass validate_produced_cables and save_atomic. *)
      let g_id = must_id "g" in
      let rev_id = must_id "reviewers" in
      let live_doc =
        make_doc ~id:"all-live"
          ~utilities:[ (g_id, `Gate (Patchbay_signal.Gate_const true)) ]
          [
            make_cable ~id:"c-tool-ok"
              ~from_owner:(FC.Mod_tool "masc_transition")
              ~from_port:FC.Out_tool_succeeded ~to_target:(FC.Mod_keeper "alice")
              ~to_port:FC.In_keeper_inbox ();
            make_cable ~id:"c-tool-fail"
              ~from_owner:(FC.Mod_tool "masc_transition")
              ~from_port:FC.Out_tool_failed ~to_target:(FC.Mod_keeper "alice")
              ~to_port:FC.In_keeper_inbox ();
            make_cable ~id:"c-tool-all"
              ~from_owner:(FC.Mod_tool "masc_transition") ~from_port:FC.Out_all
              ~to_target:(FC.Mod_utility g_id) ~to_port:FC.In_utility_trigger ();
            make_cable ~id:"c-gate-fire" ~from_owner:(FC.Mod_utility g_id)
              ~from_port:FC.Out_utility_fire ~to_target:(FC.Mod_keeper "bob")
              ~to_port:FC.In_keeper_inbox ();
            make_cable ~id:"c-keeper-stalled"
              ~from_owner:(FC.Mod_keeper "alice") ~from_port:FC.Out_stalled
              ~to_target:(FC.Mod_keeper "oncall") ~to_port:FC.In_keeper_inbox ();
            make_cable ~id:"c-group-stalled"
              ~from_owner:(FC.Mod_group rev_id) ~from_port:FC.Out_stalled
              ~to_target:(FC.Mod_keeper "oncall") ~to_port:FC.In_keeper_inbox ();
            make_cable ~id:"c-addon-out"
              ~from_owner:(FC.Mod_addon { run_id = "r1"; installation_id = "a1" })
              ~from_port:(FC.Out_addon_output "rows")
              ~to_target:(FC.Mod_keeper "alice") ~to_port:FC.In_keeper_inbox ();
          ]
      in
      match
        Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
          ~existing:None live_doc
      with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "all live jacks should save: %s" (save_error_text err))

(* --- #58027: values the parser accepts but no event can match --- *)

(* A tool fact reaches a patch only from a [tool:<name>] cable, and that
   address refuses '.' and whitespace. A tool filter holding either can never
   match. A goal id may hold inner whitespace (Goal_store refuses only blank
   and padded ids), so [g 1] stays valid while a padded id never matches. *)
let test_parser_refuses_filter_and_gate_values_that_never_match () =
  List.iter
    (fun raw ->
      Alcotest.(check bool)
        (Printf.sprintf "filter %S is refused" raw)
        true
        (Result.is_error (Patchbay_toml.parse_filter raw)))
    [ "tool:fs.read"; "tool: masc_tasks" ];
  Alcotest.(check bool)
    "filter tool:masc_tasks is accepted" true
    (Result.is_ok (Patchbay_toml.parse_filter "tool:masc_tasks"));
  Alcotest.(check bool)
    "filter on a padded goal id is refused" true
    (Result.is_error (Patchbay_toml.parse_filter "goal: g1"));
  Alcotest.(check bool)
    "filter on a goal id with inner whitespace is accepted" true
    (Result.is_ok (Patchbay_toml.parse_filter "goal:g 1"));
  Alcotest.(check bool)
    "gate on a padded goal id is refused" true
    (Result.is_error (Patchbay_toml.parse_gate "goal_phase: g1=executing"));
  Alcotest.(check bool)
    "gate on a goal id with inner whitespace is accepted" true
    (Result.is_ok (Patchbay_toml.parse_gate "goal_phase:g 1=executing"))

(* A gate string comes from savePatch (CanBroadcast) and is parsed again by
   every scan of the patches directory. The same shape parsed at depth N and
   at depth 2N tells the two growths apart without an absolute number: work
   that grows with the input about doubles, work that grows with its square
   about quadruples. The old parser copied the inner string at every level
   and grew about 4 times (a copy of it allocated 25 GB in 5.7 s for 100,000
   levels). The bound 3 sits between the two. The shape nests both [all(]
   and [not(]. *)
let test_parse_gate_work_grows_linearly_with_nesting () =
  let nested depth =
    String.concat "" (List.init depth (fun _ -> "all(true,not("))
    ^ "approval_clear"
    ^ String.concat "" (List.init depth (fun _ -> "))"))
  in
  let allocated depth =
    let input = nested depth in
    let before = Gc.allocated_bytes () in
    let parsed = Patchbay_toml.parse_gate input in
    let after = Gc.allocated_bytes () in
    (match parsed with
     | Ok _ -> ()
     | Error msg -> Alcotest.failf "a depth %d gate should parse: %s" depth msg);
    after -. before
  in
  let depth = 2_000 in
  let single = allocated depth in
  let double = allocated (2 * depth) in
  Alcotest.(check bool)
    (Printf.sprintf
       "doubling the nesting multiplies parse_gate allocation by %.2f (< 3)"
       (double /. single))
    true
    (double /. single < 3.0)

(* save_atomic checks a new enabled patch against enabled peers. Peers that
   scan_dir quarantined for an offline cycle are enabled on disk, so a patch
   that closes a cycle with one of them is quarantined by the next scan. The
   save has to refuse it instead of reporting success. *)
let test_save_atomic_sees_enabled_peers_in_quarantine () =
  let a = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "a" } in
  let b = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "b" } in
  let addon_patch ~id ~from_owner ~output ~to_target : Patchbay_toml.patch_doc =
    {
      id;
      name = id;
      description = "";
      enabled = true;
      operator_authority = false;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:(id ^ "-cable") ~from_owner
            ~from_port:(Patchbay_first_class.Out_addon_output output)
            ~to_target ~to_port:Patchbay_first_class.In_addon_refresh ();
        ];
      inserts = [];
    }
  in
  let p1 = addon_patch ~id:"p1" ~from_owner:a ~output:"x" ~to_target:b in
  let p2 = addon_patch ~id:"p2" ~from_owner:b ~output:"y" ~to_target:a in
  let p4 = addon_patch ~id:"p4" ~from_owner:b ~output:"z" ~to_target:a in
  with_temp_dir (fun config_root ->
      Unix.mkdir (Patchbay_toml.patches_dir ~config_root) 0o755;
      List.iter
        (fun (doc : Patchbay_toml.patch_doc) ->
          match
            Fs_compat.save_file_atomic
              (Patchbay_toml.patch_file_path ~config_root ~id:doc.id)
              (Patchbay_toml.to_toml_string doc)
          with
          | Ok () -> ()
          | Error msg -> Alcotest.failf "offline write %s failed: %s" doc.id msg)
        [ p1; p2 ];
      Alcotest.(check (list string))
        "offline p1 and p2 are both quarantined" []
        (List.map
           (fun (d : Patchbay_toml.patch_doc) -> d.id)
           (Patchbay_toml.scan_dir ~config_root).active_patches);
      let names needle msg =
        let nl = String.length needle and ml = String.length msg in
        let rec loop i =
          i + nl <= ml
          && (String.equal (String.sub msg i nl) needle || loop (i + 1))
        in
        loop 0
      in
      (match
         Patchbay_toml.save_atomic ~config_root
           ~caller:(Patchbay_toml.Keeper "alice") ~existing:None p4
       with
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            (Printf.sprintf "the refusal names p1 and p4: %s" msg)
            true
            (names "'p1'" msg && names "'p4'" msg)
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf "p4's cycle came back as unproduced cables: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
          Alcotest.failf "p4's cycle came back as a storage failure: %s" detail
      | Ok () ->
          Alcotest.fail
            "save_atomic accepted p4, which closes a cycle with enabled p1");
      Alcotest.(check bool)
        "p4.toml is not written" false
        (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"p4"));
      (* A cycle among peers alone stays the scan's to quarantine: an enabled
         patch that is not on it still saves. *)
      let p5 =
        {
          (addon_patch ~id:"p5" ~from_owner:a ~output:"w" ~to_target:b) with
          cables =
            [
              make_cable ~id:"p5-cable"
                ~from_owner:Patchbay_first_class.Mod_tasks
                ~from_port:Patchbay_first_class.Out_task_submitted
                ~to_target:(Patchbay_first_class.Mod_keeper "alice")
                ~to_port:Patchbay_first_class.In_keeper_inbox ();
            ];
        }
      in
      (match
         Patchbay_toml.save_atomic ~config_root
           ~caller:(Patchbay_toml.Keeper "alice") ~existing:None p5
       with
      | Ok () -> ()
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.failf
            "an enabled patch off the p1-p2 cycle was refused: %s" msg
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf
            "an enabled patch off the p1-p2 cycle came back as unproduced \
             cables: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
          Alcotest.failf
            "an enabled patch off the p1-p2 cycle hit a storage failure: %s"
            detail);
      Alcotest.(check bool)
        "p5.toml is written" true
        (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"p5")))

(* The one-pass parser builds the tree the recursive one built: a canonical
   gate prints back to the same text, and spaces around tokens read the same.
   Malformed gates stay refused. *)
let test_parse_gate_keeps_shape_and_refuses_malformed () =
  let prints_back ~label raw expected =
    match Patchbay_toml.parse_gate raw with
    | Ok gate ->
        Alcotest.(check string) label expected (Patchbay_toml.gate_to_string gate)
    | Error msg -> Alcotest.failf "%s: refused: %s" label msg
  in
  let canonical =
    "all(true,not(all(group_has_idle:builders,not(all(goal_phase:g \
     1=executing,approval_clear,false)))))"
  in
  prints_back ~label:"a canonical gate prints back" canonical canonical;
  prints_back ~label:"spaces around tokens"
    " not( all( true , false ) ) " "not(all(true,false))";
  List.iter
    (fun raw ->
      Alcotest.(check bool)
        (Printf.sprintf "gate %S is refused" raw)
        true
        (Result.is_error (Patchbay_toml.parse_gate raw)))
    [ ""; " "; "all()"; "all( )"; "all(,true)"; "all(true,)"; "all(true";
      "all(true))"; "not()"; "not(true)x"; "(true)"; "all((true))";
      "true,false"; "not (true)"; "all(true),all(false)" ]

(* Each fact a group can hold, including verdicts with and without a producer. *)
let group_fact_samples : Patchbay_signal.trigger_fact list =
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
  @ [ Goal_criterion_reviewed ]
  @ List.map
      (fun verdict -> Verification_verdict { verdict; producer = None })
      [ Verdict_approved; Verdict_rejected ]
  @ [
      Verification_verdict { verdict = Verdict_approved; producer = Some "w1" };
    ]
  @ [

      Addon_output_committed { output_id = "rows" };
      Addon_action_completed { action_id = "compose" };
      Fusion_finished {result=Fusion_settled;subject=None};
      Fusion_finished {result=Fusion_degraded;subject=None};
      Group_all_idle;
      Patch_stalled None;
      Barrier_released None;

    ]

let fact_samples =
  group_fact_samples
  @ [ Patchbay_signal.Schedule_tick { keeper_name = "radio-dj"; message = "Start the show" } ]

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
  | Patchbay_signal.Group_all_idle -> 12
  | Patchbay_signal.Patch_stalled _ -> 13
  | Patchbay_signal.Barrier_released _ -> 14
  | Patchbay_signal.Fusion_finished _ -> 15
  | Patchbay_signal.Schedule_tick _ -> 16

let fact_constructor_count = 17

let test_every_fact_constructor_has_a_sample () =
  Alcotest.(check (list int))
    "one rank per constructor, each sampled"
    (List.init fact_constructor_count Fun.id)
    (List.sort_uniq Int.compare (List.map fact_constructor_rank fact_samples))

(* Each queued fact survives the state file: each sample waits in a busy group's
   inbox, and the state written and read back holds the same envelopes. *)
let test_every_queued_fact_survives_the_state_file () =
  let workers = must_id "workers" in
  (* A synthetic upstream group exposes both ports. Parse the actual cables
     so the persisted endpoints obey the same grammar as a saved patch. *)
  let senders = Patchbay_first_class.Mod_group (must_id "senders") in
  let patch = must_parse_patch ~id:"queue-every-fact" {|
[patch]
name = "Queue every fact"
enabled = true
[[cables]]
id = "c-all"
from = "group:senders.out.all"
to = "group:workers.in.dispatch_one"
[[cables]]
id = "c-stalled"
from = "group:senders.out.stalled"
to = "group:workers.in.dispatch_one"
|} in
  let rosters : Patchbay_engine.group_roster list =
    [ { group_id = workers; members = [ ("w1", Patchbay_engine.Member_busy) ] } ]
  in
  let state, _ =
    List.fold_left
      (fun (state, index) fact ->
        let env : Patchbay_signal.trigger_envelope =
          { causes = [];
            event_id = Printf.sprintf "e%d" index;
            source = senders;
            subject_key = Printf.sprintf "s%d" index;
            fact;
            refs = [];
            actor = None;
          }
        in
        let state, (_ : Patchbay_engine.dispatched_effect list) =
          Patchbay_engine.step_trigger ~patches:[ patch ]
            ~eval_gate:(fun (_ : Patchbay_signal.gate_condition) -> true)
            ~rosters
            ~owner_of_subject:(fun ~subject_key:_ -> None)
            state env
        in
        (state, index + 1))
      (Patchbay_engine.empty_state, 0)
      group_fact_samples
  in
  let queued state =
    List.map
      (fun (item : Patchbay_engine.group_inbox_item) -> item.envelope.fact)
      (Patchbay_engine.group_inbox state ~group_id:workers)
  in
  Alcotest.(check int)
    "every group fact waits in the inbox" (List.length group_fact_samples)
    (List.length (queued state));
  let json = Patchbay_engine.state_to_yojson state in
  match Patchbay_engine.state_of_yojson json with
  | Error detail -> Alcotest.failf "the state file does not read back: %s" detail
  | Ok restored ->
      Alcotest.(check bool)
        "the facts read back" true
        (queued restored = group_fact_samples);
      Alcotest.(check string)
        "the state writes back the same"
        (Yojson.Safe.to_string json)
        (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored))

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
          Alcotest.test_case "membership loaded for one keeper" `Quick
            test_group_membership_loaded_for_one_keeper;
          Alcotest.test_case "stored group resolves to a group file" `Quick
            test_stored_group_resolves_only_to_a_group_file;
          Alcotest.test_case "group creation preserves readable and malformed files" `Quick
            test_group_create_preserves_existing_file;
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
      ( "patchbay_toml",
        [
          Alcotest.test_case "full TOML round-trip" `Quick
            test_patchbay_toml_round_trip;
          Alcotest.test_case "strict schema rejections" `Quick
            test_patchbay_toml_strict_rejections;
          Alcotest.test_case "saved patches using absent producers are refused" `Quick
            test_scan_refuses_persisted_unproduced_jacks;
          Alcotest.test_case "2-tier authority enforcement" `Quick
            test_patchbay_two_tier_authority;
          Alcotest.test_case "tool and bidirectional addon TOML" `Quick
            test_patchbay_toml_tool_and_addon_jacks;
          Alcotest.test_case "optional archetype and CSP-safe cover" `Quick
            test_patchbay_toml_archetype_and_cover;
          Alcotest.test_case "save_atomic refuses [[inserts]] until they run"
            `Quick test_save_atomic_refuses_inserts_until_they_run;
          Alcotest.test_case "save_atomic refuses dead/unproduced cables" `Quick
            test_save_atomic_refuses_unproduced_cables;
        ] );
      ( "patchbay_engine",
        [
          Alcotest.test_case "dispatch_one, exclude_actor, work-stealing drain"
            `Quick test_engine_dispatch_one_exclude_actor_and_work_stealing;
          Alcotest.test_case "route_owner, broadcast, quorum" `Quick
            test_engine_route_owner_broadcast_and_quorum;
          Alcotest.test_case "wake-time sample & hold feedback guard" `Quick
            test_engine_sample_and_hold;
          Alcotest.test_case "A1 direct wake terminates and productive revision passes" `Quick
            test_causal_direct_loop;
          Alcotest.test_case "an answer to a stalled report cannot keep Fusion running" `Quick
            test_stall_feedback_through_fusion;
          Alcotest.test_case "code output survives between tool and close across receiver acknowledgement" `Quick
            test_code_publications_reserve_each_real_recipient;
          Alcotest.test_case "A2 common tool cannot alternate historical work" `Quick
            test_causal_dispatch_one;
          Alcotest.test_case "join barrier, gate, switch, JSON round-trip"
            `Quick test_engine_join_gate_switch_and_json_round_trip;
          Alcotest.test_case "tool, addon actuation, S&H, JSON round-trip"
            `Quick test_engine_tool_addon_actuation_and_json_round_trip;
          Alcotest.test_case
            "multi-patch scoping, stall isolation, strict JSON, save round-trip"
            `Quick
            test_engine_multi_patch_scoping_stall_isolation_and_strict_json;
          Alcotest.test_case
            "cross-patch union save_atomic, scan_dir quarantine, engine defense"
            `Quick test_cross_patch_union_save_scan_and_engine;
          Alcotest.test_case
            "save_atomic storage failure is not a rejection" `Quick
            test_save_atomic_storage_failure_is_not_a_rejection;
          Alcotest.test_case "save_atomic write failure names the write step"
            `Quick test_save_atomic_write_failure_names_the_write_step;
          Alcotest.test_case
            "per-cable last activity, ?now_unix, strict cable_activity" `Quick
            test_engine_cable_last_activity_and_json_compat;
          Alcotest.test_case
            "cross-patch shared cable_id inbox drain activity" `Quick
            test_engine_cross_patch_shared_cable_id_drain;
          Alcotest.test_case
            "rewired cable id keeps a queued input's activity on its wiring"
            `Quick test_engine_rewired_cable_id_keeps_queued_activity_on_its_wiring;
          Alcotest.test_case
            "first-class modules: TOML, fusion deliberate, goal port, state"
            `Quick test_first_class_modules_parse_route_and_persist;
          Alcotest.test_case
            "heard_at address sets, verdict producer, and (keeper, event_id) wake merge"
            `Quick test_heard_at_address_sets_and_wake_deduplication;
          Alcotest.test_case
            "wake decision table is the extraction, not a copy in the engine"
            `Quick test_wake_decision_table_matches_extraction;
          Alcotest.test_case
            "Add-on announces one stall per held subject revision"
            `Quick (test_turnless_stall_follows_the_held_revision "addon:run1/worker.in.refresh");
          Alcotest.test_case
            "Fusion announces one stall per held subject revision"
            `Quick (test_turnless_stall_follows_the_held_revision "fusion:judge.in.deliberate");
          Alcotest.test_case
            "ref-less causal events into turnless targets and carry cables hold and stall"
            `Quick test_refless_causal_digest_and_turnless_hold;
          Alcotest.test_case
            "a repeated revision on a carry cable is quiet, not stalled"
            `Quick test_engine_carry_repeat_is_quiet;
          Alcotest.test_case "a Join correlates committed business identities across producers"
            `Quick test_join_business_identity;
          Alcotest.test_case "only direct add-on output cues steer and survive replay" `Quick test_direct_addon_cue;
          Alcotest.test_case "a scheduled Keeper retains its cables across a retry" `Quick
            test_scheduled_inbox_keeps_one_routing_decision;
          Alcotest.test_case "simultaneous webhooks join only their own answer across restart"
            `Quick test_two_outputs_in_flight_on_one_port;
          Alcotest.test_case "Fusion terminal custody waits for instance ACKs and joins its business subject" `Quick
            test_fusion_terminal_custody_and_join;
          Alcotest.test_case "an add-on act's completion joins the Task it answered"
            `Quick test_an_act_completion_joins_its_task;
          Alcotest.test_case "each Join slot takes an occurrence once across alternate cables"
            `Quick test_join_slot_receives_each_occurrence_once;
        ] );
      ( "fact_codecs",
        [
          Alcotest.test_case "every fact constructor has a sample" `Quick
            test_every_fact_constructor_has_a_sample;
          Alcotest.test_case "every queued fact survives the state file"
            `Quick test_every_queued_fact_survives_the_state_file;
        ] );
      ( "patchbay_toml_dead_values",
        [
          Alcotest.test_case "filter and gate values that never match" `Quick
            test_parser_refuses_filter_and_gate_values_that_never_match;
          Alcotest.test_case "parse_gate work grows linearly with nesting"
            `Quick test_parse_gate_work_grows_linearly_with_nesting;
          Alcotest.test_case "save_atomic sees enabled peers in quarantine"
            `Quick test_save_atomic_sees_enabled_peers_in_quarantine;
          Alcotest.test_case "parse_gate keeps shape and refuses malformed"
            `Quick test_parse_gate_keeps_shape_and_refuses_malformed;
        ] );
    ]

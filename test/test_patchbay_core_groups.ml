open Test_patchbay_core_fixture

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
      required_identities = [ "cloudflare"; "github" ];
      checks = [];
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
      Alcotest.(check (list string)) "goals" sample.goals parsed.goals;
      Alcotest.(check (list string))
        "required identities" sample.required_identities
        parsed.required_identities;
      let asks_nothing = { sample with required_identities = [] } in
      let plain = Keeper_group_config.to_toml_string asks_nothing in
      Alcotest.(check bool)
        "a group that asks for nothing is written without [requires]" false
        (List.exists
           (String.equal "[requires]")
           (String.split_on_char '\n' plain))

(* RFC a-production-template-brings-qualified-desks-and-typed-checks D2: a
   [requires] table beside [group] holds only [identity]. *)
let test_group_toml_requires_table () =
  let id = must_id "publish" in
  let required toml =
    match Keeper_group_config.parse_toml ~id toml with
    | Ok group -> group.Keeper_group_config.required_identities
    | Error err ->
        Alcotest.failf "expected Ok for %S, got %s" toml
          (Keeper_group_config.read_error_to_string err)
  in
  Alcotest.(check (list string))
    "no [requires] asks for nothing" [] (required "[group]\nname = \"A\"\n");
  Alcotest.(check (list string))
    "an empty [requires] asks for nothing" []
    (required "[group]\nname = \"A\"\n\n[requires]\n");
  Alcotest.(check (list string))
    "[requires] may come first, and ids are trimmed" [ "github"; "cloudflare" ]
    (required
       "[requires]\nidentity = [\" github \", \"cloudflare\"]\n\n[group]\nname = \"A\"\n");
  Alcotest.(check (list string))
    "an id is not checked against the declared services here"
    [ "not-shipped-anymore" ]
    (required
       "[group]\nname = \"A\"\n\n[requires]\nidentity = [\"not-shipped-anymore\"]\n");
  let expect_schema label toml =
    match Keeper_group_config.parse_toml ~id toml with
    | Error (Keeper_group_config.Invalid_schema _) -> ()
    | Error other ->
        Alcotest.failf "%s: expected Invalid_schema, got %s" label
          (Keeper_group_config.read_error_to_string other)
    | Ok _ -> Alcotest.failf "%s: expected failure, got Ok" label
  in
  expect_schema "[requires] without [group]"
    "[requires]\nidentity = [\"github\"]\n";
  expect_schema "unknown key in [requires]"
    "[group]\nname = \"A\"\n[requires]\nmodel = \"opus\"\n";
  expect_schema "[requires].identity not an array"
    "[group]\nname = \"A\"\n[requires]\nidentity = \"github\"\n";
  expect_schema "non-string identity"
    "[group]\nname = \"A\"\n[requires]\nidentity = [1]\n";
  expect_schema "duplicate identity"
    "[group]\nname = \"A\"\n[requires]\nidentity = [\"github\", \"github\"]\n";
  expect_schema "blank identity"
    "[group]\nname = \"A\"\n[requires]\nidentity = [\"  \"]\n";
  expect_schema "[requires] not a table"
    "requires = 1\n[group]\nname = \"A\"\n"

(* RFC a-production-template-brings-qualified-desks-and-typed-checks D3: a
   group file carries named check definitions, and a write keeps them as
   they read. *)
let test_group_toml_check_tables () =
  let id = must_id "page-desk" in
  let harness = String.make 64 'a' in
  let toml =
    Printf.sprintf
      "[group]\nname = \"Page desk\"\n\n[check.page]\nrunner = \"web-checker\"\nharness_sha256 = \"%s\"\ntimeout_sec = 600\nargv = [\"sh\", \"-c\", \"\", \"tar -xf harness.tar\"]\nsteps = [\"schema\", \" render \"]\n\n[check.links]\nargv = [\"sh\", \"harness/links.sh\"]\nsteps = [\"links\"]\n"
      harness
  in
  let view (c : Keeper_group_check.t) =
    ( Patchbay_first_class.slug_to_string c.name,
      (c.runner, c.harness_sha256, c.timeout_sec, c.argv, c.steps) )
  in
  let checks_of toml =
    match Keeper_group_config.parse_toml ~id toml with
    | Ok group -> List.map view group.Keeper_group_config.checks
    | Error err ->
        Alcotest.failf "expected Ok, got %s\nTOML:\n%s"
          (Keeper_group_config.read_error_to_string err) toml
  in
  let definition =
    Alcotest.(
      list
        (pair string
           (pair (option string)
              (pair (option string)
                 (pair (option int) (pair (list string) (list string)))))))
  in
  let unpair (name, (runner, harness, timeout, argv, steps)) =
    (name, (runner, (harness, (timeout, (argv, steps)))))
  in
  let expected =
    [
      ( "page",
        ( Some "web-checker",
          Some harness,
          Some 600,
          [ "sh"; "-c"; ""; "tar -xf harness.tar" ],
          [ "schema"; "render" ] ) );
      ("links", (None, None, None, [ "sh"; "harness/links.sh" ], [ "links" ]));
    ]
  in
  Alcotest.check definition
    "two definitions read in file order, steps trimmed, argv kept as written and a missing runner as none"
    (List.map unpair expected)
    (List.map unpair (checks_of toml));
  (match Keeper_group_config.parse_toml ~id toml with
  | Error _ -> Alcotest.fail "expected the sample to read"
  | Ok group ->
      with_temp_dir (fun config_root ->
          (match Keeper_group_config.save_atomic ~config_root group with
          | Ok () -> ()
          | Error reason -> Alcotest.failf "save failed: %s" reason);
          match Keeper_group_config.load_one ~config_root ~id with
          | Ok (Some saved) ->
              Alcotest.check definition "saved and read again, the same"
                (List.map unpair expected)
                (List.map unpair (List.map view saved.checks))
          | Ok None -> Alcotest.fail "saved group is missing"
          | Error err ->
              Alcotest.failf "saved group does not read: %s"
                (Keeper_group_config.read_error_to_string err));
      let twice = { group with checks = group.checks @ group.checks } in
      with_temp_dir (fun config_root ->
          match Keeper_group_config.save_atomic ~config_root twice with
          | Error reason ->
              Alcotest.(check string)
                "a write that names one check twice is refused"
                "[check.page] is defined twice" reason
          | Ok () -> Alcotest.fail "a write that names one check twice must be refused");
      (* A group id may be shaped like a date; the TOML reader takes such a
         bare key for one, so the name has to be written quoted. *)
      let dated =
        match
          Keeper_group_check.make ~name:"2024-12-15" ~runner:None
            ~harness_sha256:None ~timeout_sec:None ~argv:[ "sh" ] ~steps:[ "render" ]
        with
        | Ok check -> check
        | Error reason -> Alcotest.failf "a date-shaped name is a group id: %s" reason
      in
      with_temp_dir (fun config_root ->
          (match
             Keeper_group_config.save_atomic ~config_root
               { group with checks = [ dated ] }
           with
          | Ok () -> ()
          | Error reason -> Alcotest.failf "save failed: %s" reason);
          match Keeper_group_config.load_one ~config_root ~id with
          | Ok (Some saved) ->
              Alcotest.(check (list string))
                "a date-shaped check name reads back" [ "2024-12-15" ]
                (List.map
                   (fun (c : Keeper_group_check.t) ->
                     Patchbay_first_class.slug_to_string c.name)
                   saved.checks)
          | Ok None -> Alcotest.fail "saved group is missing"
          | Error err ->
              Alcotest.failf "a date-shaped check name breaks the file: %s"
                (Keeper_group_config.read_error_to_string err));
      (* A check accepts any word in argv, and TOML carries only UTF-8, so
         the write has to refuse what the file could not hold. The group's
         own name goes through the same write. *)
      let not_utf8 = "\xff" in
      let raw_word =
        match
          Keeper_group_check.make ~name:"page" ~runner:None ~harness_sha256:None
            ~timeout_sec:None
            ~argv:[ "sh"; not_utf8 ] ~steps:[ "render" ]
        with
        | Ok check -> check
        | Error reason -> Alcotest.failf "a word that is not UTF-8 is still a word: %s" reason
      in
      List.iter
        (fun (label, unwritable) ->
          with_temp_dir (fun config_root ->
              match Keeper_group_config.save_atomic ~config_root unwritable with
              | Ok () -> Alcotest.failf "%s must be refused before it is written" label
              | Error reason ->
                  Alcotest.(check bool)
                    (label ^ " is refused as a file that would not read back")
                    true
                    (String.starts_with ~prefix:"the group file would not read back" reason);
                  Alcotest.(check bool)
                    (label ^ " is told in a reason that is UTF-8 text") true
                    (String.is_valid_utf_8 reason);
                  Alcotest.(check bool)
                    (label ^ " leaves nothing on disk") false
                    (Sys.file_exists (Keeper_group_config.groups_dir ~config_root))))
        [ ("an argv word that is not UTF-8", { group with checks = [ raw_word ] });
          ("a group name that is not UTF-8", { group with name = "Page " ^ not_utf8 }) ]);
  let expect_schema_toml label toml =
    match Keeper_group_config.parse_toml ~id toml with
    | Error (Keeper_group_config.Invalid_schema _) -> ()
    | Error other ->
        Alcotest.failf "%s: expected Invalid_schema, got %s" label
          (Keeper_group_config.read_error_to_string other)
    | Ok _ -> Alcotest.failf "%s: expected failure, got Ok" label
  in
  let expect_schema label check_toml =
    expect_schema_toml label ("[group]\nname = \"A\"\n" ^ check_toml)
  in
  let table body = "[check.page]\n" ^ body in
  let runner = "runner = \"web-checker\"\n" and argv = "argv = [\"sh\"]\n"
  and steps = "steps = [\"render\"]\n" in
  expect_schema "empty steps" (table (runner ^ argv ^ "steps = []\n"));
  expect_schema "a step named twice"
    (table (runner ^ argv ^ "steps = [\"render\", \" render\"]\n"));
  expect_schema "a blank step" (table (runner ^ argv ^ "steps = [\" \"]\n"));
  expect_schema "no argv" (table (runner ^ steps));
  expect_schema "no steps" (table (runner ^ argv));
  expect_schema "empty argv" (table (runner ^ "argv = []\n" ^ steps));
  expect_schema "a blank program" (table (runner ^ "argv = [\" \", \"x\"]\n" ^ steps));
  expect_schema "an unknown key" (table (runner ^ argv ^ steps ^ "timeout = 30\n"));
  expect_schema "the image key the first draft had"
    (table ("image = \"web\"\n" ^ argv ^ steps));
  expect_schema "a name that is not a group id"
    ("[check.Page]\n" ^ runner ^ argv ^ steps);
  expect_schema "a blank runner" (table ("runner = \" \"\n" ^ argv ^ steps));
  expect_schema "a runner that is not a string" (table ("runner = 1\n" ^ argv ^ steps));
  expect_schema "a short harness digest"
    (table (runner ^ "harness_sha256 = \"abc\"\n" ^ argv ^ steps));
  expect_schema "an uppercase harness digest"
    (table
       (runner
       ^ Printf.sprintf "harness_sha256 = \"%s\"\n" (String.make 64 'A')
       ^ argv ^ steps));
  expect_schema "a harness that is not a string"
    (table (runner ^ "harness_sha256 = 1\n" ^ argv ^ steps));
  expect_schema "a zero time limit" (table (runner ^ "timeout_sec = 0\n" ^ argv ^ steps));
  expect_schema "a negative time limit"
    (table (runner ^ "timeout_sec = -5\n" ^ argv ^ steps));
  expect_schema "a time limit past the GraphQL Int range"
    (table (runner ^ "timeout_sec = 2147483648\n" ^ argv ^ steps));
  expect_schema "a time limit written as a string"
    (table (runner ^ "timeout_sec = \"600\"\n" ^ argv ^ steps));
  expect_schema "a time limit written as a float"
    (table (runner ^ "timeout_sec = 1.5\n" ^ argv ^ steps));
  expect_schema "a definition that is not a table" "[check]\npage = 1\n";
  expect_schema_toml "[check] that is not a table"
    "check = 1\n[group]\nname = \"A\"\n"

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
      required_identities = [];
      checks = [];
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
          required_identities = [];
          checks = [];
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
        {
          id = reviewers;
          name = "Reviewers";
          description = "";
          instructions = "";
          goals = [];
          required_identities = [];
          checks = [];
        }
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
        {
          id;
          name = "Builders";
          description = "";
          instructions = "Keep this.";
          goals = [ "goal-1" ];
          required_identities = [];
          checks = [];
        }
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
          required_identities = [];
          checks = [];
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

let suites =
  [ ( "keeper_group_config"
    , [ Alcotest.test_case "id validation" `Quick test_group_id_validation
      ; Alcotest.test_case "toml round-trip" `Quick test_group_toml_round_trip
      ; Alcotest.test_case "toml [requires] table" `Quick
            test_group_toml_requires_table
      ; Alcotest.test_case "toml [check.<name>] tables" `Quick
            test_group_toml_check_tables
      ; Alcotest.test_case "toml strict rejections" `Quick
            test_group_toml_strict_rejections
      ; Alcotest.test_case "membership resolution 5 cases" `Quick
            test_group_membership_resolution
      ; Alcotest.test_case "membership loaded for one keeper" `Quick
            test_group_membership_loaded_for_one_keeper
      ; Alcotest.test_case "stored group resolves to a group file" `Quick
            test_stored_group_resolves_only_to_a_group_file
      ; Alcotest.test_case "group creation preserves readable and malformed files" `Quick
            test_group_create_preserves_existing_file
      ; Alcotest.test_case "store and delete guard" `Quick
            test_group_store_and_delete_guard
      ] )
  ]

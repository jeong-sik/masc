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

(* The guest paths below are in operator patches, and nobody is asked whose
   Keeper one of those opens. *)
let receiver keeper_name = Alcotest.failf "asked whose Keeper %s is" keeper_name

let authorize_write = Patchbay_toml.authorize_write ~receiver

(* The saves below are made with no group that has a member. *)
let save_atomic =
  Patchbay_toml.save_atomic ~receiver
    ~group_members:(fun (_ : Patchbay_first_class.slug) -> [])
    ~is_operator_keeper:(fun (_ : string) -> false)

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
      ( c.runner,
        Option.map Agent_core_sha256.to_hex c.harness_sha256,
        c.timeout_sec,
        c.argv,
        c.steps ) )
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

let make_cable ~id ~from_owner ~from_port ~to_target ~to_port
    ?(filter = Patchbay_signal.Filter_any) ?(wake = Patchbay_first_class.Wake_now)
    ?(exclude_actor = true) () : Patchbay_signal.cable =
  {
    id;
    from_jack = { owner = from_owner; port = from_port };
    to_jack = { target = to_target; port = to_port };
    wake;
    filter;
    exclude_actor;
    gate = None;
  }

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
  match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables with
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
  match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities ~walks:[] ~cables with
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
  match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities ~walks:[] ~cables with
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
    ]
  in
  match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables with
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
           errs)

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
     Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables:turnless_addon_cables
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
  (match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables:valid_cables with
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
  (match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables:invalid_cables with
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
  (match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables:goal_cables with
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
  match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:[] ~walks:[] ~cables:mb_cables with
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
  let doc : Patchbay_toml.patch_doc =
    {
      id = "build-review-loop";
      name = "빌드-리뷰 루프";
      description = "Full round-trip with \"quotes\"\nand newline";
      enabled = true;
      authority = Patchbay_toml.Operator_authority;
      archetype = None;
      walks = [];
      outside_text = [];
      cover = None;
      mounted =
        [
          must_addr "tool:hourly";
          must_addr "goal:g-42";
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
            modules = [ must_addr "group:reviewers" ];
          };
        ];
      utilities = [];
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
            ~wake:Patchbay_first_class.Wake_at_tick ~exclude_actor:false ();
        ];
    }
  in
  let rendered = Patchbay_toml.to_toml_string doc in
  let reparsed = must_parse_patch ~id:"build-review-loop" rendered in
  let rerendered = Patchbay_toml.to_toml_string reparsed in
  Alcotest.(check string) "canonical toml stable" rendered rerendered;
  Alcotest.(check (list string))
    "mounted kept in order"
    [ "tool:hourly"; "goal:g-42" ]
    (List.map Patchbay_first_class.module_addr_to_string reparsed.mounted);
  Alcotest.(check (list (triple string string (list string))))
    "bays kept in order"
    [
      ("intake", "입구 \"quoted\"", [ "group:builders"; "domain:tasks" ]);
      ("review", "review", [ "group:reviewers" ]);
    ]
    (List.map
       (fun (bay : Patchbay_bay_layout.bay_pin) ->
         ( Patchbay_first_class.slug_to_string bay.id,
           bay.title,
           List.map Patchbay_first_class.module_addr_to_string bay.modules ))
       reparsed.bays);
  Alcotest.(check int) "cables count" 4 (List.length reparsed.cables)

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

(* A cable whose [from] or [to] is no jack of the grammar. *)
let expect_unknown_jack label toml =
  match Patchbay_toml.parse_toml ~id:"bad-jack" toml with
  | Error (Patchbay_toml.Unknown_jack _) -> ()
  | Error other ->
      Alcotest.failf "%s: expected Unknown_jack, got %s" label
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.failf "%s: expected Unknown_jack, got Ok" label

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
  expect_schema "bays is a plain table"
    "[patch]\nname = \"x\"\n[bays]\nid = \"b\"\n";
  (* A walk card and a walk cable name a walk the patch declares. *)
  expect_schema "a mounted walk the patch does not declare"
    "[patch]\nname = \"x\"\nmounted = [\"walk:imp-guest\"]\n";
  expect_schema "a bay walk the patch does not declare"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b\"\nmodules = [\"walk:imp-guest\"]\n";
  expect_schema "a walk cable in a patch without operator authority"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"walk:imp-guest.in.run\"\n";
  (match
     Patchbay_toml.parse_toml ~id:"p1"
       "[patch]\nname = \"x\"\noperator_authority = true\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"walk:imp-guest.in.run\"\n"
   with
  | Error
      (Patchbay_toml.Invalid_graph
        [
          Patchbay_signal.Invalid_jack
            {
              cable_id = "c";
              error = Patchbay_first_class.Undeclared_walk { walk_id = "imp-guest" };
            };
        ]) ->
      ()
  | Error other ->
      Alcotest.failf "a cable into an undeclared walk: got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "a cable into an undeclared walk was accepted");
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
  expect_unknown_jack "bad jack prefix"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"unknown:x.out.all\"\nto = \"keeper:a.in.inbox\"\n";
  expect_schema "unknown wake mode"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.all\"\nto = \"keeper:a.in.inbox\"\nwake = \"later\"\n"

(* The text of a refused save, for a failure message. *)
let save_error_text = function
  | Patchbay_toml.Save_rejected msg -> msg
  | Patchbay_toml.Save_walk_refused refusals ->
      String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals)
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
      authority = Patchbay_toml.Shared;
      archetype = None;
      walks = [];
      outside_text = [];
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
    }
  in
  let protected_doc = { base_doc with authority = Patchbay_toml.Operator_authority } in
  let keeper = Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice") in
  let op = Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator") in
  (match
     authorize_write ~caller:keeper ~existing:None
       ~candidate:base_doc
   with
  | Ok (_ : Patchbay_toml.patch_doc) -> ()
  | Error e ->
      Alcotest.failf "keeper should save ordinary patch: %s"
        (Patchbay_toml.auth_error_to_string e));
  (match
     authorize_write ~caller:keeper ~existing:None
       ~candidate:{ base_doc with authority = Patchbay_toml.Operator_authority }
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not set operator_authority = true");
  (match
     authorize_write ~caller:op ~existing:None
       ~candidate:protected_doc
   with
  | Ok (_ : Patchbay_toml.patch_doc) -> ()
  | Error e ->
      Alcotest.failf "operator should save an operator_authority patch: %s"
        (Patchbay_toml.auth_error_to_string e));
  (match
     authorize_write ~caller:keeper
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
    { base_doc with authority = Patchbay_toml.Operator_authority; cables = [ act_cable ] }
  in
  Alcotest.(check bool)
    "base doc has no addon act cable" false
    (Patchbay_toml.needs_operator_authority base_doc);
  Alcotest.(check bool)
    "act doc has addon act cable" true
    (Patchbay_toml.needs_operator_authority auth_act_doc);
  (match
     authorize_write ~caller:keeper ~existing:None
       ~candidate:unauth_act_doc
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not wire in.act without operator_authority");
  (match
     authorize_write ~caller:keeper ~existing:None
       ~candidate:auth_act_doc
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not wire in.act with operator_authority");
  (match
     authorize_write ~caller:op ~existing:None
       ~candidate:unauth_act_doc
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ ->
      Alcotest.fail
        "operator must set operator_authority = true when adding in.act");
  (match
     authorize_write ~caller:op ~existing:None
       ~candidate:auth_act_doc
   with
  | Ok (_ : Patchbay_toml.patch_doc) -> ()
  | Error e ->
      Alcotest.failf "operator should save in.act patch with authority: %s"
        (Patchbay_toml.auth_error_to_string e));
  (match
     authorize_write ~caller:keeper ~existing:(Some auth_act_doc)
       ~candidate:{ base_doc with enabled = false }
   with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not modify existing in.act patch");
  (match
     authorize_write ~caller:keeper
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
         save_atomic ~config_root ~caller:keeper ~existing:None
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

(* A group hands an event to one member without remembering anything: the
   idle members come before the busy ones and the stopped ones, the event's
   id picks within the first of these that has a member, and a group with no
   member says so. *)
let test_engine_group_hands_an_event_to_one_member () =
  let builders = must_id "builders" in
  let patch ~operator_authority =
    must_parse_patch ~id:"hand-out"
      (Printf.sprintf
         {|
[patch]
name = "Hand out"
operator_authority = %b

[[cables]]
id = "submit-to-one"
from = "domain:tasks.out.task_submitted"
to = "group:builders.in.dispatch_one"
wake = "now"
exclude_actor = true

[[cables]]
id = "reject-to-owner"
from = "domain:tasks.out.task_done"
to = "group:builders.in.route_owner"
wake = "now"
exclude_actor = false
|}
         operator_authority)
  in
  let submitted event_id : Patchbay_signal.trigger_envelope =
    {
      event_id;
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "task-1" "r1" ];
      actor = Some "outsider";
    }
  in
  let step ?(operator_authority = false) ?receiver
      ?(owner = fun ~subject_key:(_ : string) -> None) members envelope =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens)
      ~patches:[ patch ~operator_authority ]
      ~rosters:[ { Patchbay_engine.group_id = builders; members } ]
      ~owner_of_subject:owner ?receiver envelope
  in
  let idle name = (name, Patchbay_engine.Member_idle) in
  let busy name = (name, Patchbay_engine.Member_busy) in
  let stopped name = (name, Patchbay_engine.Member_stopped) in
  let events = List.init 40 (Printf.sprintf "submit-%d") in
  let chosen members =
    List.concat_map (fun id -> woke_keepers (step members (submitted id))) events
  in
  let check_set label expected members =
    Alcotest.(check (list string))
      label expected
      (List.sort_uniq String.compare (chosen members))
  in
  (* An idle member is taken before a busy one, a busy one before a stopped
     one, whatever the event. *)
  check_set "the idle member alone is chosen" [ "b2" ]
    [ busy "b1"; idle "b2"; stopped "b3" ];
  check_set "with none idle the busy member is chosen" [ "b1" ]
    [ busy "b1"; stopped "b3" ];
  check_set "with none running a stopped member is chosen" [ "b3" ]
    [ stopped "b3" ];
  (* Among several idle members the event's id picks, so forty events reach
     more than one of them and the same event reaches the same one. *)
  let three = [ idle "b1"; idle "b2"; idle "b3" ] in
  Alcotest.(check bool)
    "forty events spread over the idle members" true
    (List.length (List.sort_uniq String.compare (chosen three)) > 1);
  Alcotest.(check (list string))
    "the same event names the same member, in any roster order"
    (woke_keepers (step three (submitted "submit-7")))
    (woke_keepers (step (List.rev three) (submitted "submit-7")));
  (* A group with no member delivers nothing and says so. *)
  (match step [] (submitted "submit-0") with
   | [ Patchbay_engine.Withheld_no_member { cable_id; _ } ] ->
       Alcotest.(check string) "the cable that had no member" "submit-to-one"
         cable_id
   | effects ->
       Alcotest.failf "an empty group: expected one Withheld_no_member, got %d"
         (List.length effects));
  (* The member that made the event is left out; alone in its group, the
     cable delivers nothing. *)
  Alcotest.(check int)
    "the only member made the event" 0
    (List.length
       (step [ idle "b1" ] { (submitted "submit-0") with actor = Some "b1" }));
  (* A member that takes rows only from operator patches is passed over when
     another member can take the event, and named when none can. *)
  (* [b1] is a person's Keeper; it takes rows only from a patch with
     authority over it. *)
  let only_operator name =
    if String.equal name "b1" then Patchbay_loop_laws.Recipients.Person "person"
    else Patchbay_loop_laws.Recipients.Open
  in
  Alcotest.(check (list string))
    "the unrestricted member takes it" [ "b2" ]
    (woke_keepers
       (step ~receiver:only_operator [ idle "b1"; busy "b2" ]
          (submitted "submit-0")));
  (match
     step ~receiver:only_operator [ idle "b1" ] (submitted "submit-0")
   with
   | [ Patchbay_engine.Withheld_from_keeper { keeper_name; _ } ] ->
       Alcotest.(check string) "the member it would have gone to" "b1"
         keeper_name
   | effects ->
       Alcotest.failf
         "only restricted members: expected one Withheld_from_keeper, got %d"
         (List.length effects));
  (match
     step ~receiver:only_operator [ idle "b1"; idle "b2" ]
       { (submitted "submit-0") with actor = Some "b2" }
   with
   | [ Patchbay_engine.Withheld_from_keeper { keeper_name; _ } ] ->
       Alcotest.(check string)
         "the restricted member is named when the other made the event" "b1"
         keeper_name
   | effects ->
       Alcotest.failf
         "the other member made the event: expected one Withheld_from_keeper, \
          got %d"
         (List.length effects));
  (* [route_owner]: the Task's owner in the group takes its event even when
     busy. An owner that takes no row from this patch is named, and no other
     member is told in its place. *)
  let done_ : Patchbay_signal.trigger_envelope =
    {
      event_id = "done-1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-1";
      fact = Patchbay_signal.Task_transitioned Patchbay_signal.Task_done;
      refs = [ task_ref "task-1" "r2" ];
      actor = None;
    }
  in
  let owned_by name ~subject_key:(_ : string) = Some name in
  Alcotest.(check (list string))
    "the busy owner takes its own event" [ "b2" ]
    (woke_keepers (step ~owner:(owned_by "b2") [ idle "b1"; busy "b2" ] done_));
  (match
     step ~receiver:only_operator ~owner:(owned_by "b1")
       [ idle "b1"; idle "b2" ] done_
   with
   | [ Patchbay_engine.Withheld_from_keeper { keeper_name; cable_id; _ } ] ->
       Alcotest.(check (pair string string))
         "the restricted owner is named and b2 is not told"
         ("b1", "reject-to-owner") (keeper_name, cable_id)
   | effects ->
       Alcotest.failf
         "a restricted owner: expected one Withheld_from_keeper, got %d"
         (List.length effects));
  Alcotest.(check (list string))
    "a patch with operator authority reaches the restricted owner" [ "b1" ]
    (woke_keepers
       (step ~operator_authority:true ~receiver:only_operator
          ~owner:(owned_by "b1") [ idle "b1"; idle "b2" ] done_))

let test_engine_route_owner_and_broadcast () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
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
|}
  in
  let patches = [ patch ] in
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
    ]
  in
  (* Sticky route_owner picks b2 even though b2 is busy *)
  let rej_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "r1";
      source = Patchbay_first_class.Mod_group reviewers;
      subject_key = "task-9";
      fact =
        Patchbay_signal.Verification_verdict
          {
            verdict = Patchbay_signal.Verdict_rejected;
            producer = None;
            flaw_progress = None;
          };
      refs = [ verification_ref "v1" "vr1" ];
      actor = Some "rev-a";
    }
  in
  let fx_owner =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> Some "b2")
      rej_env
  in
  Alcotest.(check (list string)) "sticky owner b2" [ "b2" ] (woke_keepers fx_owner);
  (* Missing owner falls back to dispatch_one (picks idle b1) *)
  let rej_env2 = { rej_env with event_id = "r2"; subject_key = "task-10" } in
  let fx_fb =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> Some "outsider")
      rej_env2
  in
  Alcotest.(check (list string)) "fallback idle b1" [ "b1" ] (woke_keepers fx_fb);
  (* Broadcast excludes actor b1 *)
  let bcast_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "bc1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "g-1";
      fact = Patchbay_signal.Task_created;
      refs = [ task_ref "a1" "ar1" ];
      actor = Some "b1";
    }
  in
  let fx_bc =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      bcast_env
  in
  Alcotest.(check (list string)) "broadcast excludes b1" [ "b2" ] (woke_keepers fx_bc)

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
    "needs_operator_authority true" true
    (Patchbay_toml.needs_operator_authority reparsed);
  (* Reject tool: as to_jack.target (output-only module) *)
  (match
     Patchbay_toml.parse_toml ~id:"bad-tool-target"
       "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"tool:masc_transition.in.refresh\"\n"
   with
  | Error (Patchbay_toml.Unknown_jack msg) ->
      Alcotest.(check string)
        "the refusal names the output-only module"
        "[[cables]][0].to: tool:masc_transition is output-only and has no In jacks"
        msg
  | Error other ->
      Alcotest.failf "expected Unknown_jack for a tool in jack, got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "expected tool: as to_jack.target to be rejected");
  expect_unknown_jack "blank tool name"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"tool:  .out.called\"\nto = \"addon:run1/wkbl.in.refresh\"\n";
  expect_unknown_jack "invalid tool out port"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"tool:masc_transition.out.task_submitted\"\nto = \"addon:run1/wkbl.in.refresh\"\n";
  expect_unknown_jack "blank addon action_completed"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"addon:run1/pub.out.action_completed: \"\nto = \"keeper:alice.in.inbox\"\n";
  expect_unknown_jack "blank addon act"
    "[patch]\nname = \"x\"\noperator_authority = true\n[[cables]]\nid = \"c\"\nfrom = \"tool:masc_transition.out.succeeded\"\nto = \"addon:run1/pub.in.act:\"\n";
  (* The jack is one a cable may name, in a patch with operator authority. *)
  (match
     Patchbay_toml.parse_toml ~id:"act-without-authority"
       "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"addon:run1/pub.in.act:publish_card\"\n"
   with
  | Error (Patchbay_toml.Invalid_schema _) -> ()
  | Error other ->
      Alcotest.failf
        "in.act without operator_authority: expected Invalid_schema, got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "in.act requires operator_authority = true");
  (* A tool's name and an add-on's output id hold no '.'. *)
  expect_unknown_jack "tool name with '.'"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"tool:fs.read.out.succeeded\"\nto = \"keeper:alice.in.inbox\"\n";
  expect_unknown_jack "addon output_id with '.'"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"addon:run1/pub.out.report.v1\"\nto = \"keeper:alice.in.inbox\"\n";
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

let test_engine_tool_addon_actuation () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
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
id = "pub-done-review"
from = "addon:run1/pub.out.action_completed:publish_card"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = false
|}
  in
  let patches = [ patch ] in
  let owner_of_subject ~subject_key:_ = None in
  let rosters_idle : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members = [ ("rev-1", Patchbay_engine.Member_idle) ];
      };
    ]
  in
  let rosters_busy : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members = [ ("rev-1", Patchbay_engine.Member_busy) ];
      };
    ]
  in
  (* 1. tool:masc_transition.out.succeeded -> Trigger_addon_refresh *)
  let tool_ok_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "te-1";
      source = Patchbay_first_class.Mod_tool "masc_transition";
      subject_key = "task-42";
      fact = Patchbay_signal.Tool_succeeded { tool_name = "masc_transition" };
      refs = [ task_ref "task-42" "rev-1" ];
      actor = Some "bob";
    }
  in
  let fx1 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:rosters_busy
      ~owner_of_subject tool_ok_env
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
  (* 2. group:builders.out.artifact_published -> Trigger_addon_act *)
  let art_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ae-1";
      source = Patchbay_first_class.Mod_group builders;
      subject_key = "card-7";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "card-7" "sha-1" ];
      actor = Some "bob";
    }
  in
  let fx2 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:rosters_idle
      ~owner_of_subject art_env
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
              ends = _;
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
        | Patchbay_engine.Withheld_from_keeper _
        | Patchbay_engine.Withheld_goal_links_unread _
        | Patchbay_engine.Withheld_delivery_unread _ | Patchbay_engine.Withheld_no_member _
        | Patchbay_engine.Withheld_loop _
        | Patchbay_engine.Withheld_quorum_short _
        | Patchbay_engine.Withheld_gate_unread _ | Patchbay_engine.Withheld_gate_shut _ | Patchbay_engine.Passed_on _
        | Patchbay_engine.Trigger_fusion_deliberate _ | Patchbay_engine.Trigger_patch_walk _
        | Patchbay_engine.Trigger_addon_refresh _ ->
            None)
      fx
  in
  let act2_req_id =
    match extract_acts fx2 with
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
  let fx2_same_event =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:rosters_idle
      ~owner_of_subject art_env
  in
  (match extract_acts fx2_same_event with
  | [ (_, _, _, _, _, _, _, same_event_req_id, _) ] ->
      Alcotest.(check string)
        "the same event names the same request" act2_req_id same_event_req_id
  | other ->
      Alcotest.failf "expected 1 Trigger_addon_act for the same event, got %d"
        (List.length other));
  (* The same card at the same revision, published again: another event. *)
  let fx2_again =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:rosters_idle
      ~owner_of_subject
      { art_env with event_id = "ae-2" }
  in
  (match extract_acts fx2_again with
  | [ (_, _, _, _, _, _, _, again_req_id, _) ] ->
      Alcotest.(check bool)
        "the same state reached again names another request" false
        (String.equal act2_req_id again_req_id)
  | other ->
      Alcotest.failf "expected 1 Trigger_addon_act for the later event, got %d"
        (List.length other));
  (* 3. addon:run1/pub.out.action_completed:publish_card -> group:reviewers.in.dispatch_one *)
  let act_other_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ac-0";
      source =
        Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "pub" };
      subject_key = "card-7";
      fact = Patchbay_signal.Addon_action_completed { action_id = "other" };
      refs = [ task_ref "card-7" "sha-1" ];
      actor = None;
    }
  in
  let fx_other =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:rosters_idle
      ~owner_of_subject act_other_env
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
  let fx4 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:rosters_idle
      ~owner_of_subject act_done_env
  in
  Alcotest.(check (list string))
    "action_completed wakes rev-1" [ "rev-1" ] (woke_keepers fx4);
  (* 5. Programmatic cable targeting Mod_tool is output-only no-op in engine *)
  let tool_target_patch : Patchbay_toml.patch_doc =
    {
      id = "prog-tool-target";
      name = "Programmatic tool target";
      description = "";
      enabled = true;
      authority = Patchbay_toml.Shared;
      archetype = None;
      walks = [];
      outside_text = [];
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
    }
  in
  let fx_noop =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ tool_target_patch ]
      ~rosters:[] ~owner_of_subject tool_ok_env
  in
  Alcotest.(check int) "Mod_tool target is no-op" 0 (List.length fx_noop)

let test_engine_multi_patch_scoping_and_save_round_trip () =
  (* Two enabled patches sharing identical cable ids stay isolated *)
  let make_p id =
    must_parse_patch ~id
      {|
[patch]
name = "Scoped patch"

[[cables]]
id = "c-all"
from = "keeper:alice.out.all"
to = "keeper:bob.in.inbox"
wake = "now"
|}
  in
  let p1 = make_p "patch-one" in
  let p2 = make_p "patch-two" in
  let p_off = { (make_p "patch-off") with enabled = false } in
  let patches = [ p1; p2; p_off ] in
  let owner_of_subject ~subject_key:_ = None in
  let env : Patchbay_signal.trigger_envelope =
    {
      event_id = "e1";
      source = Patchbay_first_class.Mod_keeper "alice";
      subject_key = "s1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "a1" "r1" ];
      actor = Some "alice";
    }
  in
  let fx1 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:[]
      ~owner_of_subject env
  in
  (* Both enabled patches route the event and their Wake_keeper effects merge
     per (keeper_name, event_id); the disabled patch is skipped *)
  Alcotest.(check (list string))
    "two enabled patches merge duplicate wake for (bob, e1)" [ "bob" ]
    (woke_keepers fx1);
  (* save_atomic validates canonical TOML round-trip before touching
     filesystem. Only the round-trip parse checks a cover, so an external
     cover URL reaches it. *)
  with_temp_dir (fun config_root ->
      let bad_cover_doc : Patchbay_toml.patch_doc =
        {
          id = "bad-cover";
          name = "Bad cover";
          description = "";
          enabled = true;
          authority = Patchbay_toml.Shared;
          archetype = None;
          walks = [];
          outside_text = [];
          cover = Some "https://evil.example/x.png";
          mounted = [];
          bays = [];
          utilities = [];
          cables = [];
        }
      in
      match
        save_atomic ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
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
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals))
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
          authority = Patchbay_toml.Shared;
          archetype = None;
          walks = [];
          outside_text = [];
          cover = None;
          mounted = [];
          bays = [];
          utilities = [];
          cables = [];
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
            save_atomic ~config_root
              ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator")) ~existing:None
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
          | Error (Patchbay_toml.Save_walk_refused refusals) ->
              Alcotest.failf "unexpected walk refusal: %s"
                (String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals))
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
          authority = Patchbay_toml.Shared;
          archetype = None;
          walks = [];
          outside_text = [];
          cover = None;
          mounted = [];
          bays = [];
          utilities = [];
          cables = [];
        }
      in
      (match
         save_atomic ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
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
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals))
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
      authority = Patchbay_toml.Shared;
      archetype = None;
      walks = [];
      outside_text = [];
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
    }
  in
  let p2 : Patchbay_toml.patch_doc =
    {
      id = "p2";
      name = "P2 b to a";
      description = "";
      enabled = true;
      authority = Patchbay_toml.Shared;
      archetype = None;
      walks = [];
      outside_text = [];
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
    }
  in
  let p3 : Patchbay_toml.patch_doc =
    {
      id = "p3";
      name = "P3 healthy";
      description = "";
      enabled = true;
      authority = Patchbay_toml.Shared;
      archetype = None;
      walks = [];
      outside_text = [];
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
    }
  in
  let keeper = Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice") in
  with_temp_dir (fun config_root ->
      (match
         save_atomic ~config_root ~caller:keeper ~existing:None p1
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save p1 failed: %s"
            (save_error_text err));
      (* Enabled p2 closing cycle with p1 is refused naming 'p1' *)
      (match
         save_atomic ~config_root ~caller:keeper ~existing:None p2
       with
      | Ok () -> Alcotest.fail "expected cross-patch cycle save p2 to fail"
      | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
          Alcotest.failf "a cross-patch cycle is a rejection, not a disk failure: %s"
            msg
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals))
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
         save_atomic ~config_root ~caller:keeper ~existing:None
           p2_disabled
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save disabled p2 failed: %s"
            (save_error_text err));
      (* Toggling p2 enabled = false -> true is refused naming 'p1' *)
      (match
         save_atomic ~config_root ~caller:keeper
           ~existing:(Some p2_disabled) p2
       with
      | Ok () -> Alcotest.fail "expected re-enable p2 to fail"
      | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
          Alcotest.failf "a cross-patch cycle is a rejection, not a disk failure: %s"
            msg
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals))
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
         save_atomic ~config_root ~caller:keeper ~existing:None p3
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
  let owner_of_subject ~subject_key:_ = None in
  let fx_cyc =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ p1; p2; p3 ] ~rosters:[]
      ~owner_of_subject
      {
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
  let fx_ok =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ p1; p2; p3 ] ~rosters:[]
      ~owner_of_subject
      {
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
      authority = Patchbay_toml.Shared;
      cables =
        [
          make_cable ~id:"bad-act"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted ~to_target:b
            ~to_port:(Patchbay_first_class.In_addon_act "do_it") ();
        ];
    }
  in
  let fx_unflagged =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ unflagged_act ]
      ~rosters:[] ~owner_of_subject
      {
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
    {
      event_id = "ev-dup";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "t3";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "t3" "r1" ];
      actor = None;
    }
  in
  let fx_dup =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ dup_a; dup_b; p3 ]
      ~rosters:[] ~owner_of_subject dup_env
  in
  Alcotest.(check (list string))
    "duplicate patch.id excluded while distinct p3 still routes" [ "alice" ]
    (woke_keepers fx_dup)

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
        "operator_authority stays false" false
        (Patchbay_toml.has_operator_authority doc);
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
        authorize_write ~caller:(Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice"))
          ~existing:None ~candidate:doc
      with
      | Ok (_ : Patchbay_toml.patch_doc) -> ()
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

(* --- First-class modules through TOML and the engine --- *)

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

let test_first_class_modules_parse_and_route () =
  let reviewers = must_id "reviewers" in
  let patch =
    must_parse_patch ~id:"task-fusion"
      (first_class_patch_toml ~operator_authority:true)
  in
  Alcotest.(check int) "3 cables parsed" 3 (List.length patch.cables);
  Alcotest.(check bool)
    "in.deliberate needs operator authority" true
    (Patchbay_toml.needs_operator_authority patch);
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
     authorize_write ~caller:(Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice"))
       ~existing:None ~candidate:patch
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | Error
      ( Patchbay_toml.Protected_patch_immutable_by_keeper _
      | Patchbay_toml.Owned_by_another _
      | Patchbay_toml.Owner_set_by_server _
      | Patchbay_toml.Connector_path_unvouched _
      | Patchbay_toml.Keeper_owner_unread _ )
  | Ok _ ->
      Alcotest.fail "a Keeper must not wire in.deliberate");
  let patches = [ patch ] in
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
              subject_key;
              envelope = _;
              cable_id;
              ends = _;
            } ->
            Some
              ( patch_id,
                Patchbay_first_class.slug_to_string preset,
                subject_key,
                cable_id )
        | Patchbay_engine.Wake_keeper _
        | Patchbay_engine.Withheld_from_keeper _
        | Patchbay_engine.Withheld_goal_links_unread _
        | Patchbay_engine.Withheld_delivery_unread _ | Patchbay_engine.Withheld_no_member _
        | Patchbay_engine.Withheld_loop _
        | Patchbay_engine.Withheld_quorum_short _
        | Patchbay_engine.Withheld_gate_unread _ | Patchbay_engine.Withheld_gate_shut _ | Patchbay_engine.Passed_on _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_patch_walk _ ->
            None)
      fx
  in
  let task_env transition : Patchbay_signal.trigger_envelope =
    {
      event_id = "te-1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-9";
      fact = Patchbay_signal.Task_transitioned transition;
      refs = [ task_ref "task-9" "rev-1" ];
      actor = Some "bob";
    }
  in
  (* A started Task does not fire out.task_done. *)
  let fx0 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:busy
      ~owner_of_subject
      (task_env Patchbay_signal.Task_started)
  in
  Alcotest.(check int) "task_started fires nothing" 0 (List.length fx0);
  let fx1 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:busy
      ~owner_of_subject
      (task_env Patchbay_signal.Task_done)
  in
  (match deliberations fx1 with
  | [ (patch_id, preset, subject_key, cable_id) ] ->
      Alcotest.(check string) "deliberate patch_id" "task-fusion" patch_id;
      Alcotest.(check string) "deliberate preset" "joj" preset;
      Alcotest.(check string) "deliberate subject" "task-9" subject_key;
      Alcotest.(check string) "deliberate cable" "done-deliberate" cable_id
  | other ->
      Alcotest.failf "expected one Trigger_fusion_deliberate, got %d"
        (List.length other));
  (* goal:g-1.out.verifying hears that Goal entering Verifying, not Paused. *)
  let goal_env phase : Patchbay_signal.trigger_envelope =
    {
      event_id = "ge-1";
      source = Patchbay_first_class.Mod_goal (Patchbay_first_class.Specific_goal "g-1");
      subject_key = "g-1";
      fact = Patchbay_signal.Goal_phase_changed phase;
      refs = [ goal_ref "g-1" "phase-2" ];
      actor = None;
    }
  in
  let fx2 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:busy
      ~owner_of_subject
      (goal_env Patchbay_signal.Goal_paused)
  in
  Alcotest.(check int) "paused does not fire out.verifying" 0 (List.length fx2);
  let fx3 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:busy
      ~owner_of_subject
      (goal_env Patchbay_signal.Goal_verifying)
  in
  Alcotest.(check int)
    "verifying fires out.verifying into the group" 1
    (List.length (woke_keepers fx3))

(* A cable delivers every event it matches. Two events for the same subject
   and revision differ only in their event id, and each wakes the Keeper. *)
let test_engine_same_revision_wakes_a_keeper_each_time () =
  let patch =
    must_parse_patch ~id:"every-event"
      {|
[patch]
name = "every event is delivered"

[[cables]]
id = "to-inbox"
from = "group:builders.out.task_submitted"
to = "keeper:bob.in.inbox"
wake = "now"
exclude_actor = false
|}
  in
  let env : Patchbay_signal.trigger_envelope =
    {
      event_id = "submit-1";
      source = Patchbay_first_class.Mod_group (must_id "builders");
      subject_key = "t-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "t-1" "d1" ];
      actor = Some "carol";
    }
  in
  let route event =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ patch ]
      ~rosters:[] ~owner_of_subject:(fun ~subject_key:_ -> None) event
  in
  let wakes effects =
    List.filter_map
      (function
        | Patchbay_engine.Wake_keeper { keeper_name; cable_id; envelope; _ } ->
            Some (keeper_name, cable_id, envelope.event_id)
        | Patchbay_engine.Withheld_from_keeper _
        | Patchbay_engine.Withheld_goal_links_unread _
        | Patchbay_engine.Withheld_delivery_unread _ | Patchbay_engine.Withheld_no_member _
        | Patchbay_engine.Withheld_loop _
        | Patchbay_engine.Withheld_quorum_short _
        | Patchbay_engine.Withheld_gate_unread _ | Patchbay_engine.Withheld_gate_shut _ | Patchbay_engine.Passed_on _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_fusion_deliberate _ | Patchbay_engine.Trigger_patch_walk _ ->
            None)
      effects
  in
  let fx1 = route env in
  let fx2 = route { env with event_id = "submit-2" } in
  let wake = Alcotest.(list (triple string string string)) in
  Alcotest.check wake "the first event wakes the Keeper"
    [ ("bob", "to-inbox", "submit-1") ]
    (wakes fx1);
  Alcotest.check wake "the same subject and revision wakes the Keeper again"
    [ ("bob", "to-inbox", "submit-2") ]
    (wakes fx2);
  Alcotest.(check int)
    "the second pass yields that wake and nothing else" 1 (List.length fx2)

(* A [steer] cable takes an add-on's named output into one Keeper's inbox,
   and saving refuses it anywhere else. Where it and a [now] cable carry one
   event to one Keeper, the one effect is the [steer] cable's in either order,
   and only a [steer] delivery names the add-on output a running turn is
   shown. *)
let test_engine_steer_takes_a_named_addon_output_to_one_keeper () =
  let module FC = Patchbay_first_class in
  let cable id source target wake =
    Printf.sprintf "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=%S\n" id source
      target wake
  in
  let header = "[patch]\nname=\"Show\"\n" in
  let output = "addon:show/live.out.return" and inbox = "keeper:host.in.inbox" in
  let refused source target =
    match
      Patchbay_toml.parse_toml ~id:"show"
        (header ^ cable "direct" source target "steer")
    with
    | Error (Patchbay_toml.Invalid_graph errors) ->
        Alcotest.(check bool)
          (Printf.sprintf "steer from %s to %s is refused" source target)
          true
          (List.mem (Patchbay_signal.Invalid_steer_route "direct") errors)
    | Error err -> Alcotest.fail (Patchbay_toml.parse_error_to_string err)
    | Ok (_ : Patchbay_toml.patch_doc) ->
        Alcotest.failf "steer from %s to %s was saved" source target
  in
  refused "addon:show/live.out.all" inbox;
  refused "addon:show/live.out.action_completed:send" inbox;
  refused "schedule:alarm.out.tick" inbox;
  refused output "group:hosts.in.dispatch_one";
  let envelope =
    Patchbay_producer.envelope
      (Patchbay_producer.Addon_output_committed
         {
           event_id = "cue-1";
           run_id = "show";
           installation_id = "live";
           output_id = "return";
           output_ref =
             {
               FC.kind = FC.Addon_output_ref;
               id = "show/live:return";
               revision_digest = "break-1";
             };
         })
  in
  let steer = cable "return" output inbox "steer"
  and now = cable "now" output inbox "now" in
  List.iter
    (fun cables ->
      let patch = must_parse_patch ~id:"show" (header ^ cables) in
      match
        Patchbay_engine.step_trigger
          ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens)
          ~patches:[ patch ] ~rosters:[]
          ~owner_of_subject:(fun ~subject_key:_ -> None)
          envelope
      with
      | [ Patchbay_engine.Wake_keeper { keeper_name; wake; cable_id; also_via; _ } ]
        ->
          Alcotest.(check (triple string string string))
            "the steer cable delivers, whatever the order"
            ("host", "steer", "return")
            (keeper_name, FC.wake_mode_to_string wake, cable_id);
          Alcotest.(check (list string))
            "the now cable is named with it" [ "now" ]
            (List.map
               (fun (other : Patchbay_engine.cable_ref) -> other.ref_cable_id)
               also_via);
          Alcotest.(check (option (pair string string)))
            "the delivery names the add-on output"
            (Some ("live", "return"))
            (Patchbay_engine.steering_output ~wake envelope)
      | effects ->
          Alcotest.failf "expected one Keeper wake, got %d effects"
            (List.length effects))
    [ steer ^ now; now ^ steer ];
  Alcotest.(check (option (pair string string)))
    "a now delivery names no add-on output" None
    (Patchbay_engine.steering_output ~wake:FC.Wake_now envelope)

(* A Keeper that takes rows only from operator patches. A patch without the
   authority delivers nothing to it and names it, for its inbox and for a
   broadcast. A patch with the authority delivers and marks the wake. *)
let test_engine_operator_patch_only_keeper () =
  let patch ~id ~authority =
    must_parse_patch ~id
      (Printf.sprintf
         {|
[patch]
name = "to a person's keeper"
operator_authority = %b

[[cables]]
id = "to-inbox"
from = "group:builders.out.task_submitted"
to = "keeper:pat.in.inbox"
wake = "now"
exclude_actor = false

[[cables]]
id = "to-group"
from = "group:builders.out.task_submitted"
to = "group:reviewers.in.broadcast"
wake = "now"
exclude_actor = false
|}
         authority)
  in
  let env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ev-1";
      source = Patchbay_first_class.Mod_group (must_id "builders");
      subject_key = "t-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "t-1" "d1" ];
      actor = Some "carol";
    }
  in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = must_id "reviewers";
        members =
          [
            ("pat", Patchbay_engine.Member_idle);
            ("rob", Patchbay_engine.Member_idle);
          ];
      };
    ]
  in
  let route ?(pat = Patchbay_loop_laws.Recipients.Person "pat-owner") patch =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ patch ]
      ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~receiver:(fun name ->
          if String.equal name "pat" then pat
          else Patchbay_loop_laws.Recipients.Open)
      env
  in
  let withheld effects =
    List.filter_map
      (function
        | Patchbay_engine.Withheld_from_keeper { keeper_name; cable_id; _ } ->
            Some (keeper_name, cable_id)
        | _ -> None)
      effects
  in
  let held effects =
    List.filter_map
      (function
        | Patchbay_engine.Withheld_from_keeper { held; _ } ->
            Some
              (match held with
               | Patchbay_engine.Awaits_reading -> "awaits a reading"
               | Patchbay_engine.Withheld Patchbay_loop_laws.Recipients.Operator_patch_required ->
                   "operator patch required"
               | Patchbay_engine.Withheld Patchbay_loop_laws.Recipients.Owner_mismatch ->
                   "owner mismatch"
               | Patchbay_engine.Withheld Patchbay_loop_laws.Recipients.Patch_owner_inactive ->
                   "owner inactive")
        | _ -> None)
      effects
  in
  let open_fx = route (patch ~id:"open" ~authority:false) in
  Alcotest.(check (list string))
    "a patch without the authority wakes only the others" [ "rob" ]
    (woke_keepers open_fx);
  Alcotest.(check (list (pair string string)))
    "and names the Keeper it left out, once per cable"
    [ ("pat", "to-inbox"); ("pat", "to-group") ]
    (withheld open_fx);
  Alcotest.(check (list string))
    "and says the Keeper needs an operator patch"
    [ "operator patch required"; "operator patch required" ]
    (held open_fx);
  Alcotest.(check (list string))
    "a Keeper whose owner was not read waits for the reading"
    [ "awaits a reading"; "awaits a reading" ]
    (held (route ~pat:Patchbay_loop_laws.Recipients.Unread (patch ~id:"open" ~authority:false)));
  let vouched_fx = route (patch ~id:"vouched" ~authority:true) in
  Alcotest.(check (list (pair string bool)))
    "an operator patch delivers to it and marks the wake"
    [ ("pat", true); ("rob", true) ]
    (List.filter_map
       (function
         | Patchbay_engine.Wake_keeper { keeper_name; operator_authority; _ } ->
             Some (keeper_name, operator_authority)
         | _ -> None)
       vouched_fx);
  Alcotest.(check int) "and leaves nobody out" 0
    (List.length (withheld vouched_fx))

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
       {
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
       {
         Patchbay_signal.event_id = "e-board";
         source = FC.Mod_board (FC.Sub_board rfc_board);
         subject_key = "post-1";
         fact = Patchbay_signal.Turn_closed;
         refs = [];
         actor = Some "alice";
       });
  (* A group check's end is heard at the group that defines the check and at
     the Keeper that ran it, and not at the group that Keeper is in now. *)
  let check_end actor : Patchbay_signal.trigger_envelope =
    {
      event_id = "check-end:run-1";
      source = FC.Mod_group (must_id "pages");
      subject_key = "t-1";
      fact = Check_ended { check = must_id "page"; ending = Passed };
      refs = [];
      actor;
    }
  in
  Alcotest.(check (list string))
    "a check alice ran for the pages group"
    [ "group:pages"; "keeper:alice" ]
    (heard_strings (check_end (Some "alice")));
  Alcotest.(check (list string))
    "a check end that names no Keeper" [ "group:pages" ]
    (heard_strings (check_end None));
  (* 3. domain:tasks Task_submitted (grouped vs ungrouped) vs other transitions *)
  let submit_alice =
    Patchbay_producer.envelope
      (Patchbay_producer.Task_moved
         {
           event_id = "e-sub-a";
           task_id = "t-1";
           move = Patchbay_producer.Submitted;
           goals = Patchbay_producer.Goals_linked [];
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
           goals = Patchbay_producer.Goals_linked [];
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
           goals = Patchbay_producer.Goals_linked [];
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
           flaw_progress = None;
           goals = Patchbay_producer.Goals_linked [];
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
  (* 5. keeper:K Turn_closed -> [keeper:K; group:G(K)] *)
  let turn_env =
    Patchbay_producer.envelope
      (Patchbay_producer.Keeper_turn_closed
         { event_id = "e-turn"; keeper_name = "alice" })
  in
  Alcotest.(check (list string))
    "keeper turn_closed heard at keeper and group"
    [ "keeper:alice"; "group:builders" ]
    (heard_strings turn_env);
  (* 6. Single-routing wake merge upgrades Wake_carry + Wake_now -> single Wake_now *)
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
|}
  in
  let fx1 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ patch ]
      ~rosters ~owner_of_subject:(fun ~subject_key:_ -> None)
      submit_alice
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
  (* The verdict is heard at group:builders (producer=alice), so both the
     group out.all cable (-> watcher) and out.verdict_approved (-> lead) ring. *)
  let fx2 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ patch ]
      ~rosters ~owner_of_subject:(fun ~subject_key:_ -> None) verdict_env
  in
  Alcotest.(check (list string))
    "verdict producer fires group:builders.out.verdict_approved"
    [ "watcher"; "lead" ]
    (woke_keepers fx2)

(* #58026: save_atomic refuses cables whose source jack has no runtime
   producer (tool:<name>.out.called) with a typed Save_unproduced_cables
   error, while scan_dir/parse_toml still load pre-existing files on disk and
   produced, board, engine and utility jacks still save. *)
let test_save_atomic_refuses_unproduced_cables () =
  let module FC = Patchbay_first_class in
  let make_doc ?(operator_authority = false) ?(utilities = []) ~id cables :
      Patchbay_toml.patch_doc =
    {
      id;
      name = "Dead cable check";
      description = "";
      enabled = true;
      authority =
        (if operator_authority then Patchbay_toml.Operator_authority
         else Patchbay_toml.Shared);
      archetype = None;
      walks = [];
      outside_text = [];
      cover = None;
      mounted = [];
      bays = [];
      utilities;
      cables;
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
    | Error (Patchbay_toml.Save_walk_refused refusals) ->
        Alcotest.failf "unexpected walk refusal: %s"
          (String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals))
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
        (save_atomic ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
           ~existing:None called_doc);
      Alcotest.(check bool)
        "dead-tool.toml not created on disk" false
        (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"dead-tool"));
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
         save_atomic ~config_root
           ~caller:(Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice")) ~existing:None unauth_act_dead
       with
      | Error (Patchbay_toml.Save_rejected _) -> ()
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals))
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
        (save_atomic ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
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
         save_atomic ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
           ~existing:(Some on_disk)
           { on_disk with enabled = false; cables = [ fixed_cable ] }
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "fixed cable should save: %s" (save_error_text err));
      (* Produced observer jacks, board jacks, utility outputs, and add-on
         outputs all pass validate_produced_cables and save_atomic. *)
      let g_id = must_id "g" in
      let live_doc =
        make_doc ~id:"all-live"
          ~utilities:[ (g_id, `Gate (Patchbay_signal.Gate_const true)) ]
          ([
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
            make_cable ~id:"c-addon-out"
              ~from_owner:(FC.Mod_addon { run_id = "r1"; installation_id = "a1" })
              ~from_port:(FC.Out_addon_output "rows")
              ~to_target:(FC.Mod_keeper "alice") ~to_port:FC.In_keeper_inbox ();
          ]
          @ board_cables)
      in
      match
        save_atomic ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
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
      authority = Patchbay_toml.Shared;
      archetype = None;
      walks = [];
      outside_text = [];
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
         save_atomic ~config_root
           ~caller:(Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice")) ~existing:None p4
       with
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            (Printf.sprintf "the refusal names p1 and p4: %s" msg)
            true
            (names "'p1'" msg && names "'p4'" msg)
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals))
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
         save_atomic ~config_root
           ~caller:(Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice")) ~existing:None p5
       with
      | Ok () -> ()
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.failf
            "an enabled patch off the p1-p2 cycle was refused: %s" msg
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals))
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
  @ [ Goal_criterion_reviewed ]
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
      Addon_action_completed { action_id = "compose" };
      Schedule_tick { keeper_name = "radio-dj"; message = "Start the show" };
      Group_all_idle;
      Board_post_published;
      Board_comment_published;
      Board_upvoted;
      Fusion_settled;
      Fusion_degraded;
      Walk_ended Walk_answered;
      Walk_ended (Walk_blocked Patch_walk_laws.Secret);
      Walk_ended (Walk_failed Patch_walk_laws.Walk_error);
      Connector_message Guest;
      Connector_answer Guest;
      Owner_mentioned { channel_id = "C0123456789" };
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
  | Patchbay_signal.Fusion_settled -> 18
  | Patchbay_signal.Fusion_degraded -> 19
  | Patchbay_signal.Walk_ended _ -> 20
  | Patchbay_signal.Check_ended _ -> 21
  | Patchbay_signal.Connector_message _ -> 22
  | Patchbay_signal.Connector_answer _ -> 23
  | Patchbay_signal.Owner_mentioned _ -> 24

let fact_constructor_count = 25

let test_every_fact_constructor_has_a_sample () =
  Alcotest.(check (list int))
    "one rank per constructor, each sampled"
    (List.init fact_constructor_count Fun.id)
    (List.sort_uniq Int.compare (List.map fact_constructor_rank fact_samples))

let envelope_with fact : Patchbay_signal.trigger_envelope =
  {
    event_id = "ev-codec";
    source = Patchbay_first_class.Mod_tasks;
    subject_key = "task-1";
    fact;
    refs = [];
    actor = None;
  }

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
   kind, each as one of the walk laws' names. *)
let test_a_walk_end_refuses_a_name_the_laws_do_not_have () =
  let refused = refused_fact in
  let s v = `String v in
  refused "an unknown ending" [ ("kind", s "walk_ended"); ("ending", s "skipped") ];
  refused "an unknown block reason"
    [ ("kind", s "walk_ended"); ("ending", s "blocked"); ("reason", s "rude") ];
  refused "a failure with no kind"
    [ ("kind", s "walk_ended"); ("ending", s "failed") ];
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

(* --- Walk declarations (RFC a-patch-cable-runs-a-named-keeper-walk §6
   layer 1): a patch declares walks, and a save runs the walk laws on them.
   --- *)

let walk_slug raw =
  match Patchbay_first_class.validate_slug raw with
  | Ok slug -> slug
  | Error msg -> Alcotest.failf "walk id %S: %s" raw msg

let guest_walk = "[[walks]]\nid = \"imp-guest\"\nkeeper = \"imp\"\n"

(* A patch that declares a walk is an Operator's and says so. *)
let walk_head = "[patch]\nname = \"x\"\noperator_authority = true\n"

let test_walks_round_trip () =
  let toml =
    walk_head ^ "mounted = [\"walk:imp-guest\"]\n\
     [[walks]]\nid = \"imp-guest\"\nkeeper = \"imp\"\n\
     tools = [\"masc_web_search\"]\n\
     instructions = \"Answer \\\"briefly\\\".\\nCite the page.\"\n\
     [[walks]]\nid = \"quiet\"\nkeeper = \"imp\"\n\
     [[walks]]\nid = \"recalls\"\nkeeper = \"imp\"\nmemory = \"digest\"\n\
     [[walks]]\nid = \"checked\"\nkeeper = \"imp\"\nreview = \"checker\"\n\
     [[walks]]\nid = \"checker\"\nkeeper = \"imp\"\n"
  in
  let expected : Patchbay_walks.walk list =
    [
      {
        id = walk_slug "imp-guest";
        keeper = "imp";
        tools = [ Patch_walk_laws.Web_search ];
        memory = Patch_walk_laws.Memory_none;
        review = None;
        instructions = "Answer \"briefly\".\nCite the page.";
      };
      {
        id = walk_slug "quiet";
        keeper = "imp";
        tools = [];
        memory = Patch_walk_laws.Memory_none;
        review = None;
        instructions = "";
      };
      {
        id = walk_slug "recalls";
        keeper = "imp";
        tools = [];
        memory = Patch_walk_laws.Memory_digest;
        review = None;
        instructions = "";
      };
      {
        id = walk_slug "checked";
        keeper = "imp";
        tools = [];
        memory = Patch_walk_laws.Memory_none;
        review = Some (walk_slug "checker");
        instructions = "";
      };
      {
        id = walk_slug "checker";
        keeper = "imp";
        tools = [];
        memory = Patch_walk_laws.Memory_none;
        review = None;
        instructions = "";
      };
    ]
  in
  let doc = must_parse_patch ~id:"p1" toml in
  Alcotest.(check bool) "the walks as declared, with defaults filled in" true
    (doc.walks = expected);
  let rendered = Patchbay_toml.to_toml_string doc in
  let again = must_parse_patch ~id:"p1" rendered in
  Alcotest.(check bool) "the rendered walks read back the same" true
    (again.walks = expected);
  Alcotest.(check string) "the rendering is canonical" rendered
    (Patchbay_toml.to_toml_string again)

(* The dashboard's patch editor writes these two walks with the same lines:
   patchbay.test.ts holds its writer to this file too. A key of the file
   that one writer drops, and a key one writer always writes that the file
   lacks, fails here or there. A key written only when it is set is held
   only once the file has it: add it there with the key. *)
let test_walks_are_written_as_the_shared_file () =
  let written =
    In_channel.with_open_bin "fixtures/patchbay-walks-written.toml"
      In_channel.input_all
  in
  let doc = must_parse_patch ~id:"p1" (walk_head ^ written) in
  Alcotest.(check int) "both walks are read" 2 (List.length doc.walks);
  let rendered = Patchbay_toml.to_toml_string doc in
  let expected = "\n" ^ written in
  let tail =
    let wanted = String.length expected and length = String.length rendered in
    if length >= wanted then String.sub rendered (length - wanted) wanted
    else rendered
  in
  Alcotest.(check string) "the walks are written as the file, key for key"
    expected tail

let test_a_walk_table_refuses_what_it_does_not_take () =
  let s v = Otoml.TomlString v in
  let base = [ ("id", s "imp-guest"); ("keeper", s "imp") ] in
  let expect label entries expected =
    match Patchbay_walks.parse_walk entries with
    | Error err ->
        Alcotest.(check bool)
          (Printf.sprintf "%s (%s)" label
             (Patchbay_walks.parse_error_to_string err))
          true (err = expected)
    | Ok _ -> Alcotest.failf "%s: the walk was accepted" label
  in
  expect "a memory no walk keeps"
    (base @ [ ("memory", s "all") ])
    (Patchbay_walks.Unknown_memory "all");
  expect "a memory that is not a string"
    (base @ [ ("memory", Otoml.TomlBoolean true) ])
    (Patchbay_walks.Not_a_string { key = "memory"; got = "boolean" });
  expect "memory given twice"
    (base @ [ ("memory", s "none"); ("memory", s "digest") ])
    (Patchbay_walks.Duplicate_key "memory");
  expect "a reviewer that is not a string"
    (base @ [ ("review", Otoml.TomlBoolean true) ])
    (Patchbay_walks.Not_a_string { key = "review"; got = "boolean" });
  expect "review given twice"
    (base @ [ ("review", s "checker"); ("review", s "checker") ])
    (Patchbay_walks.Duplicate_key "review");
  expect "a key no walk has"
    (base @ [ ("model", s "x") ])
    (Patchbay_walks.Unknown_key "model");
  expect "a tool no walk is given"
    (base @ [ ("tools", Otoml.TomlArray [ s "masc_web_fetch" ]) ])
    (Patchbay_walks.Unknown_tool "masc_web_fetch");
  expect "a tool listed twice"
    (base
    @ [ ("tools", Otoml.TomlArray [ s "masc_web_search"; s "masc_web_search" ]) ])
    (Patchbay_walks.Duplicate_tool "masc_web_search");
  expect "a tool that is not a string"
    (base @ [ ("tools", Otoml.TomlArray [ Otoml.TomlInteger 1 ]) ])
    (Patchbay_walks.Not_a_string { key = "tools[0]"; got = "integer" });
  expect "no id" [ ("keeper", s "imp") ] Patchbay_walks.Missing_id;
  expect "no keeper" [ ("id", s "imp-guest") ] Patchbay_walks.Missing_keeper;
  (match
     Patchbay_walks.parse_walk [ ("id", s "imp-guest"); ("keeper", s "a b") ]
   with
  | Error (Patchbay_walks.Invalid_keeper _) -> ()
  | Error other ->
      Alcotest.failf "a Keeper name an address refuses: got %s"
        (Patchbay_walks.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "a Keeper name an address refuses was accepted");
  (match
     Patchbay_walks.parse_walk (base @ [ ("review", s "Not A Walk") ])
   with
  | Error (Patchbay_walks.Invalid_review _) -> ()
  | Error other ->
      Alcotest.failf "a reviewer id no walk can have: got %s"
        (Patchbay_walks.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "a reviewer id no walk can have was accepted");
  (* The patch reads the table the same way. *)
  match
    Patchbay_toml.parse_toml ~id:"p1"
      (walk_head ^ guest_walk ^ "model = \"x\"\n")
  with
  | Error (Patchbay_toml.Invalid_schema _) -> ()
  | Error other ->
      Alcotest.failf "a patch walk with a key no walk has: got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "a patch walk with a key no walk has was accepted"

(* A walk cut by a server stop runs again only under the declaration it was
   taken with, so the hash a receipt keeps tells who reviews the answers. *)
let test_a_walks_hash_tells_its_reviewer () =
  let hash review =
    let s v = Otoml.TomlString v in
    match
      Patchbay_walks.parse_walk
        ([ ("id", s "imp-guest"); ("keeper", s "imp") ]
        @ List.map (fun id -> ("review", s id)) (Option.to_list review))
    with
    | Ok walk -> Patchbay_walks.declaration_hash walk
    | Error err -> Alcotest.fail (Patchbay_walks.parse_error_to_string err)
  in
  Alcotest.(check string) "one declaration, one hash"
    (hash (Some "checker")) (hash (Some "checker"));
  Alcotest.(check bool) "a reviewer added" false
    (String.equal (hash None) (hash (Some "checker")));
  Alcotest.(check bool) "another reviewer" false
    (String.equal (hash (Some "checker")) (hash (Some "censor")))

let test_a_declared_walk_is_placed () =
  let mounted =
    must_parse_patch ~id:"p1"
      (walk_head ^ "mounted = [\"walk:imp-guest\"]\n" ^ guest_walk)
  in
  Alcotest.(check (list string)) "a mounted walk the patch declares"
    [ "walk:imp-guest" ]
    (List.map Patchbay_first_class.module_addr_to_string mounted.mounted);
  let pinned =
    must_parse_patch ~id:"p1"
      (walk_head ^ "[[bays]]\nid = \"b\"\nmodules = [\"walk:imp-guest\"]\n"
     ^ guest_walk)
  in
  Alcotest.(check int) "a bay walk the patch declares" 1
    (List.length pinned.bays);
  match
    Patchbay_toml.parse_toml ~id:"p1"
      (walk_head ^ "mounted = [\"walk:other\"]\n" ^ guest_walk)
  with
  | Error (Patchbay_toml.Invalid_schema _) -> ()
  | Error other ->
      Alcotest.failf "a mounted walk the patch does not declare: got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "a mounted walk the patch does not declare was accepted"

(* A patch may carry cables into and out of a walk it declares. An event the
   cable hears asks for the patch's own walk, with its declaration and the
   walk that reviews it. *)
let test_a_cable_asks_for_the_walk_its_patch_declares () =
  let cables =
    "[[cables]]\nid = \"ask\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"walk:imp-guest.in.run\"\n\
     [[cables]]\nid = \"answer\"\nfrom = \"walk:imp-guest.out.answered\"\n\
     to = \"keeper:ana.in.inbox\"\n"
  in
  let doc = must_parse_patch ~id:"p1" (walk_head ^ guest_walk ^ cables) in
  with_temp_dir (fun config_root ->
      (match
         Patchbay_toml.save_atomic ~receiver ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
           ~existing:None
           ~group_members:(fun (_ : Patchbay_first_class.slug) -> [])
           ~is_operator_keeper:(String.equal "imp") doc
       with
      | Ok () -> ()
      | Error error ->
          Alcotest.failf "the patch was not saved: %s" (save_error_text error));
      Alcotest.(check (list string)) "the saved patch is loaded" [ "p1" ]
        (List.map
           (fun (patch : Patchbay_toml.patch_doc) -> patch.id)
           (Patchbay_toml.scan_dir ~config_root).active_patches));
  let asked patches =
    Patchbay_engine.step_trigger ~patches ~rosters:[]
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~eval_gate:(fun ~assuming:_ (_ : Patchbay_signal.gate_condition) ->
        Patchbay_engine.Gate_opens)
      (envelope_with Patchbay_signal.Task_submitted)
    |> List.map (function
         | Patchbay_engine.Trigger_patch_walk
             { patch_id; walk; reviewer; cable_id; authority = Operator_declared; _ } ->
             Printf.sprintf "%s by %s/%s%s"
               (Patchbay_first_class.slug_to_string walk.id)
               patch_id cable_id
               (match reviewer with
                | Patchbay_walks.Not_reviewed -> ""
                | Patchbay_walks.Reviewed_by reviewer ->
                    ", reviewed by "
                    ^ Patchbay_first_class.slug_to_string reviewer.id)
         | _ -> "another effect")
  in
  Alcotest.(check (list string)) "the event asks for the walk"
    [ "imp-guest by p1/ask" ]
    (asked [ doc ]);
  let reviewed =
    must_parse_patch ~id:"p1"
      (walk_head ^ guest_walk
     ^ "review = \"check\"\n[[walks]]\nid = \"check\"\nkeeper = \"imp\"\n"
     ^ cables)
  in
  Alcotest.(check (list string))
    "a walk that names a reviewer is asked for with it"
    [ "imp-guest by p1/ask, reviewed by check" ]
    (asked [ reviewed ]);
  Alcotest.(check (list string))
    "a walk whose reviewer the patch does not declare is not asked for" []
    (asked
       [ { reviewed with
           walks =
             List.filter
               (fun (walk : Patchbay_walks.walk) ->
                 not (String.equal (Patchbay_first_class.slug_to_string walk.id) "check"))
               reviewed.walks
         }
       ]);
  Alcotest.(check (list string))
    "a patch without operator authority runs no walk" []
    (asked [ { doc with authority = Patchbay_toml.Shared } ])

(* The walk laws refuse an enabled patch's walk. Each walk is the law's as
   (patch id, walk id), so a peer's walk of the same id is another walk, and
   a peer's refused walk does not refuse this save. *)
let test_saving_runs_the_walk_laws () =
  with_temp_dir (fun config_root ->
      let save ?(enabled = true) ~id walks =
        let doc =
          must_parse_patch ~id
            (Printf.sprintf
               "[patch]\nname = \"walks\"\nenabled = %b\noperator_authority = true\n%s"
               enabled walks)
        in
        match
          Patchbay_toml.save_atomic ~receiver ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
            ~existing:None
            ~group_members:(fun (_ : Patchbay_first_class.slug) -> [])
            ~is_operator_keeper:(String.equal "imp") doc
        with
        | Ok () -> []
        | Error (Patchbay_toml.Save_walk_refused refusals) -> refusals
        | Error other ->
            Alcotest.failf "%s: expected a save or a walk refusal, got %s" id
              (save_error_text other)
      in
      let walk keeper =
        Printf.sprintf "[[walks]]\nid = \"imp-guest\"\nkeeper = %S\n" keeper
      in
      let guest = walk_slug "imp-guest" in
      Alcotest.(check bool) "an Operator Keeper's walk saves" true
        (save ~id:"hosted" (walk "imp") = []);
      Alcotest.(check bool) "a walk that borrows a Keeper that is no Operator Keeper"
        true
        (save ~id:"borrowed" (walk "pat")
        = [ Patch_walk_laws.Host_not_operator ("borrowed", guest) ]);
      Alcotest.(check bool) "the refused patch is not written" false
        (Sys.file_exists
           (Patchbay_toml.patch_file_path ~config_root ~id:"borrowed"));
      Alcotest.(check bool) "two walks of one id" true
        (save ~id:"twice" (walk "imp" ^ walk "imp")
        = [ Patch_walk_laws.Duplicate_walk ("twice", guest) ]);
      Alcotest.(check bool) "a peer's walk of the same id is another walk" true
        (save ~id:"second" (walk "imp") = []);
      (* A walk that reads its host's memory holds no tool that sends text
         outside masc, and answers only into its host's inbox (§3.10). *)
      let recalls = walk "imp" ^ "memory = \"digest\"\n" in
      let answers_to keeper =
        Printf.sprintf
          "[[cables]]\nid = \"answer\"\nfrom = \"walk:imp-guest.out.answered\"\n\
           to = \"keeper:%s.in.inbox\"\n"
          keeper
      in
      Alcotest.(check bool) "a walk with memory answers its own host" true
        (save ~id:"recalls" (recalls ^ answers_to "imp") = []);
      Alcotest.(check bool) "a walk with memory and a search tool" true
        (save ~id:"leaks" (recalls ^ "tools = [\"masc_web_search\"]\n")
        = [ Patch_walk_laws.Digest_sends_outside ("leaks", guest) ]);
      Alcotest.(check bool) "a walk with memory that answers another Keeper" true
        (save ~id:"tells" (recalls ^ answers_to "ana")
        = [ Patch_walk_laws.Digest_answer_elsewhere ("tells", guest) ]);
      Alcotest.(check bool) "a failure of a walk with memory may go anywhere" true
        (save ~id:"sorry"
           (recalls
           ^ "[[cables]]\nid = \"sorry\"\nfrom = \"walk:imp-guest.out.failed\"\n\
              to = \"keeper:ana.in.inbox\"\n")
        = []);
      (* A reviewer is a walk of the same patch that runs only as a step of
         the walks it reviews (§3.7). *)
      let reviewed = walk "imp" ^ "review = \"check\"\n" in
      let checker extra =
        "[[walks]]\nid = \"check\"\nkeeper = \"imp\"\n" ^ extra
      in
      let check = walk_slug "check" in
      Alcotest.(check bool) "a walk and the reviewer it names" true
        (save ~id:"checked" (reviewed ^ checker "") = []);
      Alcotest.(check bool) "a reviewer the patch does not declare" true
        (save ~id:"unchecked" reviewed
        = [ Patch_walk_laws.Review_missing ("unchecked", guest) ]);
      Alcotest.(check bool) "a reviewer that names a reviewer of its own" true
        (save ~id:"chain"
           (reviewed
           ^ checker "review = \"last\"\n"
           ^ "[[walks]]\nid = \"last\"\nkeeper = \"imp\"\n")
        = [ Patch_walk_laws.Reviewer_has_review ("chain", check) ]);
      Alcotest.(check bool) "a walk that names itself as its reviewer" true
        (save ~id:"itself" (walk "imp" ^ "review = \"imp-guest\"\n")
        = [ Patch_walk_laws.Reviewer_has_review ("itself", guest) ]);
      Alcotest.(check bool) "a reviewer with a search tool" true
        (save ~id:"searches"
           (reviewed ^ checker "tools = [\"masc_web_search\"]\n")
        = [ Patch_walk_laws.Reviewer_sends_outside ("searches", check) ]);
      Alcotest.(check bool) "a cable out of a reviewer" true
        (save ~id:"wired"
           (reviewed ^ checker ""
           ^ "[[cables]]\nid = \"verdict\"\nfrom = \"walk:check.out.answered\"\n\
              to = \"keeper:imp.in.inbox\"\n")
        = [ Patch_walk_laws.Reviewer_wired ("wired", check) ]);
      Alcotest.(check bool) "a cable into a reviewer" true
        (save ~id:"started"
           (reviewed ^ checker ""
           ^ "[[cables]]\nid = \"start\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
              to = \"walk:check.in.run\"\n")
        = [ Patch_walk_laws.Reviewer_wired ("started", check) ]);
      (* The laws read enabled patches, as the loop check does. *)
      Alcotest.(check bool) "a patch that is off is not read by the laws" true
        (save ~enabled:false ~id:"off" (walk "pat") = []);
      Out_channel.with_open_bin
        (Patchbay_toml.patch_file_path ~config_root ~id:"peer")
        (fun file ->
          output_string file
            ("[patch]\nname = \"peer\"\nenabled = true\noperator_authority = true\n"
            ^ walk "pat"));
      Alcotest.(check bool) "a peer's refused walk does not refuse this save" true
        (save ~id:"third" (walk "imp") = []))

(* The guest path of RFC connector-requests-and-human-approval
   §3.2, saved as an operator saves it. A Keeper's guest messages go to its
   own guest turn, and its answers to its own guests, straight or through a
   reviewer that borrows the same Keeper. Each rule refuses the save that
   breaks it and names the Keeper and the patch; this is what an operator
   reads. *)
let test_saving_holds_the_guest_path_to_its_laws () =
  let save ~config_root ~id text =
    let doc =
      must_parse_patch ~id
        ("[patch]\nname = \"guests\"\nenabled = true\noperator_authority = true\n"
        ^ text)
    in
    match
      Patchbay_toml.save_atomic ~receiver ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
        ~existing:None
        ~group_members:(fun (_ : Patchbay_first_class.slug) -> [])
        ~is_operator_keeper:(fun name -> List.mem name [ "imp"; "pat" ])
        doc
    with
    | Ok () -> []
    | Error (Patchbay_toml.Save_walk_refused refusals) ->
        List.sort String.compare
          (List.map Patchbay_walks.refusal_to_string refusals)
    | Error other ->
        Alcotest.failf "%s: expected a save or a walk refusal, got %s" id
          (save_error_text other)
  in
  let check_save label expected text =
    with_temp_dir (fun config_root ->
        Alcotest.(check (list string))
          label
          (List.sort String.compare expected)
          (save ~config_root ~id:"guests" text))
  in
  let cable id from to_ =
    Printf.sprintf "[[cables]]\nid = %S\nfrom = %S\nto = %S\n" id from to_
  in
  let walk id keeper =
    Printf.sprintf "[[walks]]\nid = %S\nkeeper = %S\n" id keeper
  in
  let asks =
    cable "asks" "keeper:imp.out.connector_message" "keeper:imp.in.connector_turn"
  in
  let reviewed_by reviewer =
    cable "replies" "keeper:imp.out.connector_answer" "keeper:imp.in.connector_reply"
    ^ Printf.sprintf "review = %S\n" reviewer
  in
  let replies = reviewed_by "" in
  let of_guests ?(keeper = "imp") ?(patch = "guests") rule =
    Printf.sprintf "keeper:%s in patch '%s': %s" keeper patch rule
  in
  let of_walk walk_id rule =
    Printf.sprintf "walk:%s of patch 'guests' %s" walk_id rule
  in
  let message_elsewhere =
    of_guests "out.connector_message goes only to the same Keeper's in.connector_turn"
  in
  let turn_other_input ?keeper () =
    of_guests ?keeper
      "in.connector_turn takes only the same Keeper's out.connector_message"
  in
  let answer_elsewhere =
    of_guests "out.connector_answer goes only to the same Keeper's in.connector_reply"
  in
  let reply_other_input =
    of_guests
      "in.connector_reply takes only the same Keeper's out.connector_answer, never a \
       walk's answer"
  in
  let reviewer_elsewhere =
    of_guests
      "the walk that reviews connector answers must use the same Keeper"
  in
  let message_twice ?patch () =
    of_guests ?patch
      "out.connector_message already starts a cable in an enabled patch, and one \
       connector message opens one turn"
  in
  let answer_twice ?patch () =
    of_guests ?patch
      "out.connector_answer already starts a cable in an enabled patch, and one \
       answer reaches its conversation once"
  in
  let unpaired ?patch () =
    of_guests ?patch
      "a connector path needs both cables, out.connector_message to in.connector_turn and \
       out.connector_answer to in.connector_reply"
  in
  check_save "a guest path straight to the guests" [] (asks ^ replies);
  check_save "a guest path through a reviewer" []
    (walk "check" "imp" ^ asks ^ reviewed_by "check");
  (* A walk that washes a guest's words before the turn is the next RFC's.
     Until then the patch is not saved, so none is saved that does not run. *)
  check_save "a walk between the guest message and the guest turn"
    [ message_elsewhere; turn_other_input () ]
    (walk "wash" "imp"
    ^ cable "asks" "keeper:imp.out.connector_message" "walk:wash.in.run"
    ^ cable "washed" "walk:wash.out.answered" "keeper:imp.in.connector_turn"
    ^ replies);
  check_save "a guest message into an inbox" [ message_elsewhere ]
    (cable "asks" "keeper:imp.out.connector_message" "keeper:imp.in.inbox"
    ^ replies);
  check_save "a guest message into another Keeper's guest turn"
    [ message_elsewhere; turn_other_input ~keeper:"pat" () ]
    (cable "asks" "keeper:imp.out.connector_message" "keeper:pat.in.connector_turn"
    ^ replies);
  check_save "something other than a guest message into the guest turn"
    [ turn_other_input () ]
    (asks ^ replies
    ^ cable "says" "keeper:imp.out.turn_closed" "keeper:imp.in.connector_turn");
  check_save "a guest answer into an inbox" [ answer_elsewhere ]
    (asks
    ^ cable "replies" "keeper:imp.out.connector_answer" "keeper:imp.in.inbox"
    ^ "review = \"\"\n");
  check_save "something other than a guest answer into the guest reply"
    [ reply_other_input ]
    (asks ^ replies
    ^ cable "says" "keeper:imp.out.turn_closed" "keeper:imp.in.connector_reply");
  check_save "a reviewer that borrows another Keeper" [ reviewer_elsewhere ]
    (walk "check" "pat" ^ asks ^ reviewed_by "check");
  check_save "a reviewer the patch does not declare"
    [
      "a cable names walk:check of patch 'guests', which the patch does not \
       declare";
    ]
    (asks ^ reviewed_by "check");
  check_save "a reviewer that no Operator Keeper lends"
    [
      of_walk "check" "borrows a Keeper that is not a registered Operator Keeper";
      reviewer_elsewhere;
    ]
    (walk "check" "ana" ^ asks ^ reviewed_by "check");
  check_save "a reviewer that a cable also runs"
    [
      of_walk "check" "is named as a reviewer, and a cable plugs into its jacks";
    ]
    (walk "check" "imp" ^ asks ^ reviewed_by "check"
    ^ cable "runs" "domain:tasks.out.task_submitted" "walk:check.in.run");
  check_save "two cables from the guest message jack" [ message_twice () ]
    (asks
    ^ cable "asks-again" "keeper:imp.out.connector_message"
        "keeper:imp.in.connector_turn"
    ^ replies);
  check_save "two cables from the guest answer jack" [ answer_twice () ]
    (asks ^ replies
    ^ cable "replies-again" "keeper:imp.out.connector_answer"
        "keeper:imp.in.connector_reply"
    ^ "review = \"\"\n");
  check_save "the guest message half alone" [ unpaired () ] asks;
  check_save "the guest answer half alone" [ unpaired () ] replies;
  (* A scan sets aside a patch written for the old guest walk, so its guest
     message cable is no half of another patch's path. *)
  with_temp_dir (fun config_root ->
      Fs_compat.mkdir_p (Patchbay_toml.patches_dir ~config_root);
      Out_channel.with_open_bin
        (Patchbay_toml.patch_file_path ~config_root ~id:"old")
        (fun file ->
          output_string file
            ("[patch]\nname = \"old\"\nenabled = true\noperator_authority = true\n"
            ^ walk "answers" "imp"
            ^ cable "asks" "keeper:imp.out.connector_message" "walk:answers.in.run"
            ^ cable "replies" "walk:answers.out.answered" "keeper:imp.in.connector_reply"));
      Alcotest.(check (list string))
        "the guest answer half next to an old guest patch"
        [ unpaired ~patch:"half" () ]
        (save ~config_root ~id:"half" replies));
  (* Across enabled patches a Keeper's guests have one path, and the later
     save is the one refused. *)
  with_temp_dir (fun config_root ->
      Alcotest.(check (list string))
        "the first guest path saves" []
        (save ~config_root ~id:"first" (asks ^ replies));
      Alcotest.(check (list string))
        "a second guest path for the same Keeper"
        (List.sort String.compare
           [ answer_twice ~patch:"second" (); message_twice ~patch:"second" () ])
        (save ~config_root ~id:"second" (asks ^ replies)));
  let head = "[patch]\nname = \"guard\"\noperator_authority = true\n" in
  let guarded = asks ^ "when = \"writer:guest,linked_person\"\ngate = \"false\"\n" in
  let doc = must_parse_patch ~id:"guard" (head ^ guarded ^ replies) in
  Alcotest.(check bool) "writer and gate survive a save" true
    (must_parse_patch ~id:"guard" (Patchbay_toml.to_toml_string doc) = doc);
  (match doc.cables with
   | [ { filter = Filter_writers [Guest; Linked_person];
         gate = Some (Gate_const false); _ } as cable; _ ] ->
       let matches writer =
         Patchbay_signal.filter_matches_envelope cable.filter
           (Patchbay_connector_path.message_event ~writer ~keeper_name:"imp"
              ~operation_id:"turn")
       in
       Alcotest.(check (list bool)) "writer selection is a union"
         [true; true; false; false]
         (List.map matches [Guest; Linked_person; Stranger; Bot])
   | _ -> Alcotest.fail "lost channel conditions");
  let refused label text =
    Alcotest.(check bool) label true
      (Result.is_error (Patchbay_toml.parse_toml ~id:"invalid" (head ^ text)))
  in
  List.iter (fun raw ->
      refused raw (asks ^ Printf.sprintf "when = %S\n" raw ^ replies))
    [ "verdict:approved"; "writer:"; "writer:guest,guest"; "writer:web";
      "writer:guest,unknown_writer"; "writer:guest," ];
  refused "ordinary cables have no channel writer"
    (cable "other" "keeper:imp.out.all" "keeper:pat.in.inbox"
     ^ "when = \"writer:guest\"\n")

(* A cable from out.owner_mention brings a Keeper the channel posts that call
   its app's owner (RFC a-cable-brings-the-posts-that-call-the-owner D1, D2). *)
let test_an_owner_mention_cable_names_its_channels () =
  let head = "[patch]\nname = \"calls\"\n" in
  let operator = "operator_authority = true\n" in
  let cable ?(from = "keeper:desk.out.owner_mention") ?(to_ = "keeper:desk.in.inbox")
      ?(wake = "now") lines =
    Printf.sprintf "[[cables]]\nid = \"called\"\nfrom = %S\nto = %S\nwake = %S\n%s"
      from to_ wake lines
  in
  let channels raw = Printf.sprintf "when = %S\n" raw in
  let chosen = channels "channel:C0123456789,G0987" in
  let doc = must_parse_patch ~id:"calls" (head ^ operator ^ cable chosen) in
  Alcotest.(check bool) "the channels survive a save" true
    (must_parse_patch ~id:"calls" (Patchbay_toml.to_toml_string doc) = doc);
  (match doc.cables with
   | [ { filter = Filter_channels (Connector_laws.These_channels ids); _ } ] ->
       Alcotest.(check (list string)) "as written" [ "C0123456789"; "G0987" ] ids
   | _ -> Alcotest.fail "lost the channels");
  (match (must_parse_patch ~id:"calls" (head ^ operator ^ cable (channels "channel:any"))).cables with
   | [ { filter = Filter_channels Connector_laws.Every_channel; _ } ] -> ()
   | _ -> Alcotest.fail "channel:any is every channel");
  let refused label text =
    Alcotest.(check bool) label true
      (Result.is_error (Patchbay_toml.parse_toml ~id:"calls" (head ^ text)))
  in
  refused "no channels" (operator ^ cable "");
  List.iter (fun raw -> refused raw (operator ^ cable (channels raw)))
    [ "any"; "writer:stranger"; "channel:"; "channel:C1,"; "channel:C1,C1"; "channel:D0123";
      "channel:general"; "channel:any,C1" ];
  refused "a wake the host would not keep" (operator ^ cable ~wake:"at_tick" chosen);
  refused "another Keeper's inbox" (operator ^ cable ~to_:"keeper:imp.in.inbox" chosen);
  refused "a group" (operator ^ cable ~to_:"group:builders.in.broadcast" chosen);
  refused "channels on another jack"
    (operator ^ cable ~from:"keeper:desk.out.turn_closed" chosen);
  refused "a patch without operator authority" (cable chosen);
  let save ~operator_keepers =
    with_temp_dir (fun config_root ->
        Patchbay_toml.save_atomic ~receiver ~config_root
          ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
          ~existing:None
          ~group_members:(fun (_ : Patchbay_first_class.slug) -> [])
          ~is_operator_keeper:(fun name -> List.mem name operator_keepers)
          doc)
  in
  Alcotest.(check bool) "an operator's Keeper" true
    (save ~operator_keepers:[ "desk" ] = Ok ());
  match save ~operator_keepers:[] with
  | Error (Patchbay_toml.Save_rejected detail) ->
      Alcotest.(check string) "a person's Keeper"
        "keeper:desk is not an operator's Keeper, and out.owner_mention wakes no other" detail
  | Error other -> Alcotest.fail (save_error_text other)
  | Ok () -> Alcotest.fail "a person's Keeper took the cable"

(* A cable from out.connector_answer says who reviews the answer, by a walk id or
   "" for no one, and no other cable does. The patch writes back what it read. *)
let test_a_guest_answer_cable_names_its_reviewer () =
  let head = "[patch]\nname = \"guests\"\noperator_authority = true\n" in
  let answer lines =
    "[[cables]]\nid = \"replies\"\nfrom = \"keeper:imp.out.connector_answer\"\n\
     to = \"keeper:imp.in.connector_reply\"\n" ^ lines
  in
  let refused label expected text =
    match Patchbay_toml.parse_toml ~id:"guests" (head ^ text) with
    | Error (Patchbay_toml.Invalid_schema detail) ->
        Alcotest.(check string) label expected detail
    | Error
        (( Patchbay_toml.Invalid_toml _
         | Patchbay_toml.Unknown_jack _
         | Patchbay_toml.Invalid_graph _ ) as other) ->
        Alcotest.failf "%s: %s" label (Patchbay_toml.parse_error_to_string other)
    | Ok (_ : Patchbay_toml.patch_doc) -> Alcotest.failf "%s was read" label
  in
  let doc =
    must_parse_patch ~id:"guests"
      (head ^ "[[walks]]\nid = \"check\"\nkeeper = \"imp\"\n"
      ^ answer "review = \"check\"\n")
  in
  (match doc.cables with
  | [ cable ] ->
      Alcotest.(check (option string))
        "the answer cable names its reviewer" (Some "check")
        (Option.map Patchbay_first_class.slug_to_string
           (Patchbay_first_class.connector_review cable.from_jack));
      Alcotest.(check string)
        "the jack keeps its name" "keeper:imp.out.connector_answer"
        (Patchbay_first_class.out_jack_to_string cable.from_jack);
      (* A passage line keeps the ends as written and reads them back with no
         reviewer: the reviewed cable still owns its lines. *)
      let must label = function
        | Ok jack -> jack
        | Error e -> Alcotest.failf "%s: %s" label e
      in
      let parse_out raw = must raw (Patchbay_first_class.parse_out_jack raw) in
      let parse_in raw = must raw (Patchbay_first_class.parse_in_jack raw) in
      let written_ends =
        {
          Patchbay_signal.from_end = parse_out "keeper:imp.out.connector_answer";
          to_end = parse_in "keeper:imp.in.connector_reply";
        }
      in
      Alcotest.(check bool)
        "the ends a passage line keeps are the cable's" true
        (Patchbay_signal.equal_cable_ends written_ends
           (Patchbay_signal.ends_of_cable cable));
      Alcotest.(check bool)
        "another Keeper's answer jack is another end" false
        (Patchbay_signal.equal_cable_ends
           { written_ends with from_end = parse_out "keeper:pat.out.connector_answer" }
           (Patchbay_signal.ends_of_cable cable))
  | cables -> Alcotest.failf "expected one cable, got %d" (List.length cables));
  Alcotest.(check bool)
    "the reviewer is written back" true
    (must_parse_patch ~id:"guests" (Patchbay_toml.to_toml_string doc) = doc);
  let straight = must_parse_patch ~id:"guests" (head ^ answer "review = \"\"\n") in
  Alcotest.(check (list (option string)))
    "an empty reviewer is no reviewer" [ None ]
    (List.map
       (fun (cable : Patchbay_signal.cable) ->
         Option.map Patchbay_first_class.slug_to_string
           (Patchbay_first_class.connector_review cable.from_jack))
       straight.cables);
  Alcotest.(check bool)
    "a cable without a reviewer is written so that it reads back" true
    (must_parse_patch ~id:"guests" (Patchbay_toml.to_toml_string straight)
    = straight);
  (* A dashboard page opened before the key existed saves the cable without
     it. Read as "no one", that save would drop the reviewer in silence. *)
  refused "an answer cable that does not say who reviews it"
    "[[cables]][0]: a cable from out.connector_answer must say who reviews the \
     answer: 'review' is a walk id of this patch, or \"\" for no one"
    (answer "");
  refused "a reviewer on a guest message cable"
    "[[cables]][0].review: review names a walk only on a cable from \
     out.connector_answer, not out.connector_message"
    "[[cables]]\nid = \"asks\"\nfrom = \"keeper:imp.out.connector_message\"\n\
     to = \"keeper:imp.in.connector_turn\"\nreview = \"check\"\n";
  refused "a reviewer on a walk's cable"
    "[[cables]][0].review: review names a walk only on a cable from \
     out.connector_answer, not out.answered"
    "[[walks]]\nid = \"check\"\nkeeper = \"imp\"\n\
     [[cables]]\nid = \"a\"\nfrom = \"walk:check.out.answered\"\n\
     to = \"keeper:imp.in.inbox\"\nreview = \"check\"\n";
  refused "a reviewer that is not a walk id"
    "[[cables]][0].review: slug 'Check' must start and end with lowercase \
     ASCII alphanumeric [a-z0-9]"
    (answer "review = \"Check\"\n")

(* A patch file put in the folder by hand never went through a save, so the
   scan holds it to the walk laws a file can break. Who hosts a walk is not
   written in the file, so the scan refuses nothing on it. *)
let test_scanning_runs_the_walk_laws () =
  with_temp_dir (fun config_root ->
      Fs_compat.mkdir_p (Patchbay_toml.patches_dir ~config_root);
      let write ?(enabled = true) id walks =
        Out_channel.with_open_bin
          (Patchbay_toml.patch_file_path ~config_root ~id)
          (fun file ->
            output_string file
              (Printf.sprintf
                 "[patch]\nname = %S\nenabled = %b\noperator_authority = true\n%s"
                 id enabled walks))
      in
      let walk keeper =
        Printf.sprintf "[[walks]]\nid = \"imp-guest\"\nkeeper = %S\n" keeper
      in
      (* A walk that reads its host's memory, as the save laws read it. *)
      let recalls = walk "imp" ^ "memory = \"digest\"\n" in
      let answers_to keeper =
        Printf.sprintf
          "[[cables]]\nid = \"answer\"\nfrom = \"walk:imp-guest.out.answered\"\n\
           to = \"keeper:%s.in.inbox\"\n"
          keeper
      in
      let guest = walk_slug "imp-guest" in
      write "once" (walk "imp");
      write "borrowed" (walk "pat");
      write "twice" (walk "imp" ^ walk "imp");
      write ~enabled:false "off" (walk "imp" ^ walk "imp");
      write "recalls" (recalls ^ answers_to "imp");
      write "leaks" (recalls ^ "tools = [\"masc_web_search\"]\n");
      write "tells" (recalls ^ answers_to "ana");
      let reviewed = walk "imp" ^ "review = \"check\"\n" in
      write "checked"
        (reviewed ^ "[[walks]]\nid = \"check\"\nkeeper = \"imp\"\n");
      write "unchecked" reviewed;
      (* A file written for the old guest path, a walk between the guest
         jacks, is set aside like any other the laws refuse. *)
      write "guests-old"
        (reviewed
        ^ "[[walks]]\nid = \"check\"\nkeeper = \"imp\"\n\
           [[cables]]\nid = \"asks\"\nfrom = \"keeper:imp.out.connector_message\"\n\
           to = \"walk:imp-guest.in.run\"\n\
           [[cables]]\nid = \"replies\"\nfrom = \"walk:imp-guest.out.answered\"\n\
           to = \"keeper:imp.in.connector_reply\"\n");
      let scan = Patchbay_toml.scan_dir ~config_root in
      Alcotest.(check (list string)) "the patches the laws leave"
        [ "borrowed"; "checked"; "off"; "once"; "recalls" ]
        (List.map
           (fun (patch : Patchbay_toml.patch_doc) -> patch.id)
           scan.active_patches);
      let refused id refusal =
        (id, "walk_law", Patchbay_walks.refusal_to_string refusal)
      in
      let old_path = { Patchbay_walks.connector_keeper = "imp"; patch_id = "guests-old" } in
      Alcotest.(check (list (triple string string string)))
        "each patch with a walk the laws refuse is set aside, with the law"
        [
          ( "guests-old",
            "walk_law",
            String.concat "; "
              (List.map Patchbay_walks.refusal_to_string
                 [
                   Patch_walk_laws.Connector_message_elsewhere old_path;
                   Patch_walk_laws.Connector_reply_other_input old_path;
                   Patch_walk_laws.Connector_path_unpaired old_path;
                 ]) );
          refused "leaks" (Patch_walk_laws.Digest_sends_outside ("leaks", guest));
          refused "tells" (Patch_walk_laws.Digest_answer_elsewhere ("tells", guest));
          refused "twice" (Patch_walk_laws.Duplicate_walk ("twice", guest));
          refused "unchecked"
            (Patch_walk_laws.Review_missing ("unchecked", guest));
        ]
        (List.map
           (fun (row : Patchbay_toml.refused_patch) ->
             ( row.id_or_file,
               Patchbay_toml.refused_reason_to_string row.reason,
               row.detail ))
           scan.refused_patches))

(* A walk runs a Keeper's persona and runtime (RFC §3.10), so a patch that
   declares one is written and deleted with Operator authority, as a patch
   with an in.act cable is. *)
let guard_header = "[patch]\nname = \"Approval\"\noperator_authority = true\n"

let guard_row =
  {|
[[outside_text]]
keeper = "desk"
writers = ["guest", "linked_person", "web"]
ask = ["hands_off", "sends_to_network"]
|}

let test_outside_text_posture_changes () =
  let module T = Patchbay_toml in
  let open Outside_text_laws in
  let row name = { rule_keeper = name; rule_writers = [Guest]; rule_ask = [Runs_code] } in
  let rows = [row "desk"; row "desk"; row "lobby"] in
  let state = ref (T.Registered Native_read) and lookups = ref [] in
  let keeper name =
    lookups := name :: !lookups;
    if String.equal name "desk" then !state else T.Registered Native_none
  in
  let problems () = T.outside_text_problems ~keeper rows in
  Alcotest.(check (list string)) "read and none can honor requests" [] (problems ());
  Alcotest.(check (list string)) "one read per Keeper" ["desk"; "lobby"] (List.rev !lookups);
  List.iter (fun posture ->
    state := posture;
    match problems () with
    | [detail] ->
        Alcotest.(check bool) "the operator sees the affected Keeper" true
          (String.includes ~affix:"desk" detail)
    | [] | _ :: _ -> Alcotest.fail "expected one problem for both desk rules")
    [T.Registered Native_full; T.Not_registered; T.Posture_unavailable];
  state := T.Registered No_client;
  Alcotest.(check (list string)) "registered before the first client" [] (problems ());
  state := T.Registered Native_read;
  Alcotest.(check (list string)) "fixed at next read" [] (problems ())

let test_writer_rules () =
  let module T = Patchbay_toml in
  let open Outside_text_laws in
  let doc = must_parse_patch ~id:"p" (guard_header ^ guard_row ^ guard_row) in
  let rows = must_parse_patch ~id:"p" (T.to_toml_string doc) in
  let rule =
    { rule_keeper = "desk"; rule_writers = [Guest; Linked_person; Web];
      rule_ask = [Hands_off; Sends_to_network] }
  in
  Alcotest.(check bool) "both rows survive save" true (rows.outside_text = [rule; rule]);
  Alcotest.(check bool) "protected independently of any walk" true
    (T.needs_operator_authority doc);
  Alcotest.(check bool) "a service cannot add the rule" true
    (Result.is_error (authorize_write ~caller:T.Service ~existing:None ~candidate:doc));
  Alcotest.(check bool) "a service cannot drop the rule" true
    (Result.is_error (T.authorize_delete ~caller:T.Service ~existing:doc));
  let reject label toml =
    Alcotest.(check bool) label true (Result.is_error (T.parse_toml ~id:"p" toml))
  in
  reject "no operator authority" ("[patch]\nname = \"x\"\n" ^ guard_row);
  reject "stray field" (guard_header ^ guard_row ^ "override = true\n");
  let row writers ask =
    guard_header ^ "[[outside_text]]\nkeeper=\"desk\"\nwriters=[" ^ writers ^ "]\nask=[" ^ ask ^ "]\n"
  in
  List.iter (fun (label, writers, ask) -> reject label (row writers ask))
    [ "no writer", "", {|"hands_off"|};
      "unknown writer", {|"visitor"|}, {|"hands_off"|};
      "no task", {|"bot"|}, "";
      "unknown effect", {|"bot"|}, {|"execute"|};
      "local read", {|"bot"|}, {|"within"|};
      "local read beside a task", {|"bot"|}, {|"hands_off", "within"|} ];
  let answers = must_parse_patch ~id:"p" (row {|"stranger"|} {|"answers_here"|}) in
  Alcotest.(check bool) "an answer in the same conversation" true
    ((must_parse_patch ~id:"p" (T.to_toml_string answers)).outside_text
     = [ { rule_keeper = "desk"; rule_writers = [Stranger]; rule_ask = [Answers_here] } ]);
  List.iter (fun writer ->
    Alcotest.(check bool) "writer name reads back" true
      (Outside_text_vocabulary.standing_named (Outside_text_vocabulary.standing writer) = Some writer))
    Outside_text_vocabulary.standings;
  List.iter (fun kind ->
    Alcotest.(check bool) "effect name reads back" true
      (Outside_text_vocabulary.effect_named (Outside_text_vocabulary.effect_name kind) = Some kind))
    Outside_text_vocabulary.askable_effects

let test_refused_cables_only_hold_possible_matches () =
  let module T = Patchbay_toml in
  with_temp_dir (fun config_root ->
    let file = T.patch_file_path ~config_root ~id:"p" in
    let write text = Out_channel.with_open_bin file (fun ch -> output_string ch text) in
    let read ?(keeper_name = "imp") ?(writer = Outside_text_laws.Stranger) side =
      Patchbay_connector_path.read ~config_root ~keeper_name ~writer side
    in
    let absent label path =
      Alcotest.(check bool) label true (path = Ok Patchbay_connector_path.Not_wired)
    in
    let unread label path = Alcotest.(check bool) label true (Result.is_error path) in
    let dir = T.patches_dir ~config_root in
    absent "no folder" (read `Message);
    Out_channel.with_open_bin dir ignore;
    unread "directory scan failed" (read `Message);
    Unix.unlink dir;
    Unix.mkdir dir 0o700;
    let asks =
      {|
[[cables]]
id = "asks"
from = "keeper:imp.out.connector_message"
to = "keeper:imp.in.connector_turn"
when = "writer:stranger"
|}
    and answers =
      {|
[[cables]]
id = "answers"
from = "keeper:imp.out.connector_answer"
to = "keeper:imp.in.connector_reply"
when = "writer:linked_person"
|}
    in
    let broken = asks ^ answers in
    write (guard_header ^ broken);
    unread "a missing review refuses the whole patch" (read `Message);
    unread "a selected answer needs its review" (read ~writer:Linked_person `Answer);
    absent "another writer's answer" (read `Answer);
    absent "another writer's request" (read ~writer:Linked_person `Message);
    absent "another Keeper" (read ~keeper_name:"nova" `Message);
    write (guard_header ^ "enabled = false\n" ^ broken);
    absent "disabled even though malformed" (read `Message);
    write (guard_header ^ asks);
    unread "walk law rejected the unpaired cable" (read `Message);
    absent "unpaired request does not name an answer" (read `Answer);
    write (guard_header ^ asks ^ answers ^ "review = \"\"\n");
    Alcotest.(check bool) "a repair takes effect" true
      (match read `Message with Ok (Carried _) -> true | Ok (Not_wired | Turned_off _) | Error () -> false);
    write "[patch";
    unread "damaged after a good read" (read `Answer);
    Unix.unlink file;
    Unix.mkdir file 0o700;
    unread "not a regular file" (read `Message))

let test_approval_is_independent_of_a_bad_route () =
  let module T = Patchbay_toml in
  let open Outside_text_laws in
  with_temp_dir (fun config_root ->
    let rules () = T.outside_text_rules ~config_root in
    let file = T.patch_file_path ~config_root ~id:"p" in
    let write text = Out_channel.with_open_bin file (fun ch -> output_string ch text) in
    let decide_for keeper writer kind =
      decide Int.equal String.equal { person_manages = (fun (_ : int) -> false); console_manages = false }
        keeper (rules ()) (Recorded [writer])
        (fun _ _ -> Admitted_guest) Nobody kind
    in
    let guest = Slack_account (Some "T1", "U1") in
    let verdict label expected got = Alcotest.(check bool) label true (got = expected) in
    verdict "new workspace" Run (decide_for "desk" guest Hands_off);
    Unix.mkdir (T.patches_dir ~config_root) 0o700;
    write (guard_header ^ guard_row);
    verdict "matching writer and effect" Ask (decide_for "desk" guest Hands_off);
    verdict "other Keeper" Run (decide_for "desk-2" guest Hands_off);
    verdict "other writer" Run (decide_for "desk" Workspace Hands_off);
    verdict "other effect" Run (decide_for "desk" guest Persists);
    let broken = "\n[[cables]]\nfrom = \"no such jack\"\n" in
    write (guard_header ^ guard_row ^ broken);
    Alcotest.(check int) "graph rejected" 1 (List.length (T.scan_dir ~config_root).refused_patches);
    verdict "bad cable preserves human approval" Ask (decide_for "desk" guest Hands_off);
    verdict "bad cable adds no other demand" Run (decide_for "desk" guest Runs_code);
    write (guard_header ^ "enabled = false\n" ^ guard_row ^ broken);
    verdict "a valid switch disables it" Run (decide_for "desk" guest Hands_off);
    write (guard_header ^ "enabled = 'false'\n" ^ guard_row);
    verdict "not a valid switch" Rules_unread (rules ());
    write (guard_header ^ "[[outside_text]]\nkeeper = \"desk\"\n");
    verdict "invalid policy does not mean empty" Rules_unread (rules ());
    verdict "no approval for an in-place answer" Run (decide_for "desk" guest Answers_here);
    write "[";
    verdict "invalid document" Rules_unread (rules ());
    write (guard_header ^ broken);
    verdict "unrelated cable typo cannot affect approval" (Rules_read []) (rules ());
    Unix.unlink file;
    Unix.mkdir file 0o700;
    verdict "directory in place of a policy file" Rules_unread (rules ()))

let test_a_patch_with_walks_is_an_operators () =
  let walk_doc = must_parse_patch ~id:"p" (walk_head ^ guest_walk) in
  let unflagged = { walk_doc with authority = Patchbay_toml.Shared } in
  let plain = must_parse_patch ~id:"p" "[patch]\nname = \"x\"\n" in
  let keeper = Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice") in
  let expect_authority_required label result =
    match result with
    | Error (Patchbay_toml.Operator_authority_required (_ : string)) -> ()
    | Error
        (( Patchbay_toml.Protected_patch_immutable_by_keeper _
         | Patchbay_toml.Owned_by_another _
         | Patchbay_toml.Owner_set_by_server _
         | Patchbay_toml.Connector_path_unvouched _
         | Patchbay_toml.Keeper_owner_unread _ ) as err) ->
        Alcotest.failf "%s: refused as %s" label
          (Patchbay_toml.auth_error_to_string err)
    | Ok _ -> Alcotest.failf "%s: accepted" label
  in
  let expect_protected label result =
    match result with
    | Error (Patchbay_toml.Protected_patch_immutable_by_keeper id) ->
        Alcotest.(check string) label "p" id
    | Error
        (( Patchbay_toml.Operator_authority_required _
         | Patchbay_toml.Owned_by_another _
         | Patchbay_toml.Owner_set_by_server _
         | Patchbay_toml.Connector_path_unvouched _
         | Patchbay_toml.Keeper_owner_unread _ ) as err) ->
        Alcotest.failf "%s: refused as %s, not as a protected patch" label
          (Patchbay_toml.auth_error_to_string err)
    | Ok _ -> Alcotest.failf "%s: accepted" label
  in
  let expect_allowed label result =
    match result with
    | Ok _ -> ()
    | Error err ->
        Alcotest.failf "%s: %s" label (Patchbay_toml.auth_error_to_string err)
  in
  Alcotest.(check bool) "a patch with a walk needs operator authority" true
    (Patchbay_toml.needs_operator_authority walk_doc);
  Alcotest.(check bool) "a patch with no walk and no operator cable does not"
    false
    (Patchbay_toml.needs_operator_authority plain);
  (* A Keeper declares no walk, with the flag or without it. *)
  expect_authority_required "a Keeper saves a walk with operator_authority"
    (authorize_write ~caller:keeper ~existing:None
       ~candidate:walk_doc);
  expect_authority_required "a Keeper saves a walk without operator_authority"
    (authorize_write ~caller:keeper ~existing:None
       ~candidate:unflagged);
  (* An Operator declares a walk only in a patch that says it is an
     Operator's. *)
  expect_authority_required "an Operator saves a walk without operator_authority"
    (authorize_write ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator")) ~existing:None
       ~candidate:unflagged);
  expect_allowed "an Operator saves a walk with operator_authority"
    (authorize_write ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator")) ~existing:None
       ~candidate:walk_doc);
  (match
     Patchbay_toml.parse_toml ~id:"p" ("[patch]\nname = \"x\"\n" ^ guest_walk)
   with
  | Error (Patchbay_toml.Invalid_schema _) -> ()
  | Error
      (( Patchbay_toml.Invalid_toml _
       | Patchbay_toml.Unknown_jack _
       | Patchbay_toml.Invalid_graph _ ) as other) ->
      Alcotest.failf "a walk patch without operator_authority: got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "a walk patch without operator_authority was read");
  (* A Keeper changes or deletes no patch with a walk, a hand-made one whose
     flag is off included. *)
  expect_protected "a Keeper overwrites an Operator's walk patch"
    (authorize_write ~caller:keeper ~existing:(Some walk_doc)
       ~candidate:plain);
  expect_protected "a Keeper overwrites a walk patch whose flag is off"
    (authorize_write ~caller:keeper ~existing:(Some unflagged)
       ~candidate:plain);
  expect_protected "a Keeper deletes an Operator's walk patch"
    (Patchbay_toml.authorize_delete ~caller:keeper ~existing:walk_doc);
  expect_protected "a Keeper deletes a walk patch whose flag is off"
    (Patchbay_toml.authorize_delete ~caller:keeper ~existing:unflagged);
  expect_allowed "a Keeper deletes a patch with no walk"
    (Patchbay_toml.authorize_delete ~caller:keeper ~existing:plain);
  expect_allowed "an Operator deletes a walk patch"
    (Patchbay_toml.authorize_delete ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
       ~existing:walk_doc);
  (* The save asks the same question and writes nothing. *)
  let expected =
    match
      authorize_write ~caller:keeper ~existing:None
        ~candidate:walk_doc
    with
    | Error err -> Patchbay_toml.auth_error_to_string err
    | Ok (_ : Patchbay_toml.patch_doc) -> Alcotest.fail "a Keeper's walk passed authorize_write"
  in
  with_temp_dir (fun config_root ->
      match save_atomic ~config_root ~caller:keeper ~existing:None walk_doc with
      | Error (Patchbay_toml.Save_rejected reason) ->
          Alcotest.(check string) "a Keeper's walk save is an authority refusal"
            expected reason;
          Alcotest.(check bool) "the refused patch is not written" false
            (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"p"))
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf "a Keeper's walk came back as unproduced cables: %s"
            (String.concat "; "
               (List.map Patchbay_toml.unproduced_cable_to_string errs))
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "a Keeper's walk came back as a walk refusal: %s"
            (String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals))
      | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
          Alcotest.failf "a Keeper's walk came back as a storage failure: %s"
            detail
      | Ok () -> Alcotest.fail "a Keeper saved a patch with a walk")

(* The law sees a cable by its walk ends: an answer into the inbox of the
   walk's own Keeper is [To_host_inbox]; any other inbox is [To_other]. *)
let test_a_cable_as_the_walk_law_reads_it () =
  let guest = walk_slug "imp-guest" in
  let other = walk_slug "other" in
  let walks : Patchbay_walks.walk list =
    [
      {
        id = guest;
        keeper = "imp";
        tools = [];
        memory = Patch_walk_laws.Memory_none;
        review = None;
        instructions = "";
      };
    ]
  in
  let read ~from_owner ~from_port ~to_target ~to_port =
    Patchbay_walks.law_cable ~patch_id:"p" ~walks
      (make_cable ~id:"c" ~from_owner ~from_port ~to_target ~to_port ())
  in
  let expect label cable_from cable_to actual =
    Alcotest.(check bool) label true
      (actual = { Patch_walk_laws.cable_from; cable_to })
  in
  let walk_addr = Patchbay_first_class.Mod_walk guest in
  expect "an answer into the walk's own Keeper's inbox"
    (Patch_walk_laws.From_walk (("p", guest), Patch_walk_laws.Walk_answered))
    Patch_walk_laws.To_host_inbox
    (read ~from_owner:walk_addr ~from_port:Patchbay_first_class.Out_walk_answered
       ~to_target:(Patchbay_first_class.Mod_keeper "imp")
       ~to_port:Patchbay_first_class.In_keeper_inbox);
  expect "an answer into another Keeper's inbox"
    (Patch_walk_laws.From_walk (("p", guest), Patch_walk_laws.Walk_answered))
    Patch_walk_laws.To_other
    (read ~from_owner:walk_addr ~from_port:Patchbay_first_class.Out_walk_answered
       ~to_target:(Patchbay_first_class.Mod_keeper "pat")
       ~to_port:Patchbay_first_class.In_keeper_inbox);
  expect "a blocked walk into its own Keeper's inbox"
    (Patch_walk_laws.From_walk (("p", guest), Patch_walk_laws.Walk_blocked))
    Patch_walk_laws.To_host_inbox
    (read ~from_owner:walk_addr ~from_port:Patchbay_first_class.Out_walk_blocked
       ~to_target:(Patchbay_first_class.Mod_keeper "imp")
       ~to_port:Patchbay_first_class.In_keeper_inbox);
  expect "a failed walk into another walk's run"
    (Patch_walk_laws.From_walk (("p", guest), Patch_walk_laws.Walk_failed))
    (Patch_walk_laws.To_walk_run ("p", other))
    (read ~from_owner:walk_addr ~from_port:Patchbay_first_class.Out_walk_failed
       ~to_target:(Patchbay_first_class.Mod_walk other)
       ~to_port:Patchbay_first_class.In_walk_run);
  expect "a walk the patch does not declare has no Keeper here"
    (Patch_walk_laws.From_walk (("p", other), Patch_walk_laws.Walk_answered))
    Patch_walk_laws.To_other
    (read ~from_owner:(Patchbay_first_class.Mod_walk other)
       ~from_port:Patchbay_first_class.Out_walk_answered
       ~to_target:(Patchbay_first_class.Mod_keeper "imp")
       ~to_port:Patchbay_first_class.In_keeper_inbox);
  expect "a Keeper's turn into its own inbox is no walk's"
    Patch_walk_laws.From_other Patch_walk_laws.To_other
    (read ~from_owner:(Patchbay_first_class.Mod_keeper "imp")
       ~from_port:Patchbay_first_class.Out_turn_closed
       ~to_target:(Patchbay_first_class.Mod_keeper "imp")
       ~to_port:Patchbay_first_class.In_keeper_inbox);
  (* A guest jack is read with its Keeper and patch, and an answer cable
     with the walk it names as its reviewer. *)
  let imp_guests = { Patchbay_walks.connector_keeper = "imp"; patch_id = "p" } in
  let keeper_imp = Patchbay_first_class.Mod_keeper "imp" in
  expect "a guest message into the Keeper's guest turn"
    (Patch_walk_laws.From_connector_message imp_guests)
    (Patch_walk_laws.To_connector_turn imp_guests)
    (read ~from_owner:keeper_imp ~from_port:Patchbay_first_class.Out_connector_message
       ~to_target:keeper_imp ~to_port:Patchbay_first_class.In_connector_turn);
  expect "a guest message into a walk"
    (Patch_walk_laws.From_connector_message imp_guests)
    (Patch_walk_laws.To_walk_run ("p", guest))
    (read ~from_owner:keeper_imp ~from_port:Patchbay_first_class.Out_connector_message
       ~to_target:walk_addr ~to_port:Patchbay_first_class.In_walk_run);
  expect "a guest answer straight to the guests"
    (Patch_walk_laws.From_connector_answer (imp_guests, None))
    (Patch_walk_laws.To_connector_reply imp_guests)
    (read ~from_owner:keeper_imp
       ~from_port:(Patchbay_first_class.Out_connector_answer { review = None })
       ~to_target:keeper_imp ~to_port:Patchbay_first_class.In_connector_reply);
  expect "a guest answer through its reviewer"
    (Patch_walk_laws.From_connector_answer (imp_guests, Some ("p", guest)))
    (Patch_walk_laws.To_connector_reply imp_guests)
    (read ~from_owner:keeper_imp
       ~from_port:(Patchbay_first_class.Out_connector_answer { review = Some guest })
       ~to_target:keeper_imp ~to_port:Patchbay_first_class.In_connector_reply)

(* Two patches declare a walk of the same name, and each sends its answer to
   its own Keeper. An answer the first patch's walk made goes through the
   first patch's cable alone, when that cable is asked for; no cable hears it
   as an ordinary event. *)
let test_a_walks_end_leaves_only_by_its_own_patch () =
  let patch id keeper =
    must_parse_patch ~id
      (walk_head ^ guest_walk
      ^ Printf.sprintf
          "[[cables]]\nid = \"answer\"\nfrom = \"walk:imp-guest.out.answered\"\n\
           to = \"keeper:%s.in.inbox\"\n\
           [[cables]]\nid = \"block\"\nfrom = \"walk:imp-guest.out.blocked\"\n\
           to = \"keeper:%s.in.inbox\"\n\
           [[cables]]\nid = \"later\"\nfrom = \"walk:imp-guest.out.answered\"\n\
           to = \"keeper:%s.in.inbox\"\nwake = \"carry\"\n"
          keeper keeper keeper)
  in
  let first = patch "first" "ana" and second = patch "second" "bo" in
  let answered =
    {
      (envelope_with (Patchbay_signal.Walk_ended Patchbay_signal.Walk_answered))
      with
      source = Patchbay_first_class.Mod_walk (walk_slug "imp-guest");
    }
  in
  let woken effects =
    List.map
      (function
        | Patchbay_engine.Wake_keeper { keeper_name; patch_id; cable_id; wake; _ }
          ->
            Printf.sprintf "%s by %s/%s, %s" keeper_name patch_id cable_id
              (Patchbay_first_class.wake_mode_to_string wake)
        | _ -> "another effect")
      effects
  in
  let owner ~subject_key:_ = None in
  let opens ~assuming:_ (_ : Patchbay_signal.gate_condition) =
    Patchbay_engine.Gate_opens
  in
  Alcotest.(check (list string))
    "an ordinary routing step sends a walk's answer nowhere" []
    (woken
       (Patchbay_engine.step_trigger ~patches:[ first; second ] ~rosters:[]
          ~owner_of_subject:owner ~eval_gate:opens answered));
  let through ~patch_id ~cable_ids =
    woken
      (Patchbay_engine.step_walk_end ~patch_id ~cable_ids
         ~patches:[ first; second ] ~rosters:[] ~owner_of_subject:owner
         ~eval_gate:opens answered)
  in
  Alcotest.(check (list string))
    "the first patch's answer reaches its own Keeper"
    [ "ana by first/answer, now" ]
    (through ~patch_id:"first" ~cable_ids:[ "answer" ]);
  Alcotest.(check (list string))
    "two cables into one Keeper give one wake, the most urgent"
    [ "ana by first/answer, now" ]
    (through ~patch_id:"first" ~cable_ids:[ "later"; "answer" ]);
  Alcotest.(check (list string))
    "an answer does not leave by the cable of a block" []
    (through ~patch_id:"first" ~cable_ids:[ "block" ]);
  Alcotest.(check (list string))
    "a patch that is not there sends nothing" []
    (through ~patch_id:"third" ~cable_ids:[ "answer" ]);
  Alcotest.(check (list string))
    "the cables of the first patch an answer may leave by"
    [ "answer"; "later" ]
    (Patchbay_engine.walk_end_cables ~patch:first answered);
  Alcotest.(check (list string))
    "an ordinary event leaves by no walk's cable" []
    (Patchbay_engine.walk_end_cables ~patch:first
       (envelope_with Patchbay_signal.Turn_closed))

let () =
  Alcotest.run "patchbay_core"
    [
      ( "keeper_group_config",
        [
          Alcotest.test_case "id validation" `Quick test_group_id_validation;
          Alcotest.test_case "toml round-trip" `Quick test_group_toml_round_trip;
          Alcotest.test_case "toml [requires] table" `Quick
            test_group_toml_requires_table;
          Alcotest.test_case "toml [check.<name>] tables" `Quick
            test_group_toml_check_tables;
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
          Alcotest.test_case "rejects bad branches, quorum, refs" `Quick
            test_signal_rejects_bad_branches_quorum_and_refs;
          Alcotest.test_case "rejects a filter ref the source never produces"
            `Quick test_signal_rejects_a_filter_ref_the_source_never_produces;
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
          Alcotest.test_case "save_atomic refuses dead/unproduced cables" `Quick
            test_save_atomic_refuses_unproduced_cables;
        ] );
      ( "patchbay_engine",
        [
          Alcotest.test_case "a group hands an event to one member" `Quick
            test_engine_group_hands_an_event_to_one_member;
          Alcotest.test_case "route_owner, broadcast" `Quick
            test_engine_route_owner_and_broadcast;
          Alcotest.test_case "tool, addon actuation" `Quick
            test_engine_tool_addon_actuation;
          Alcotest.test_case "multi-patch scoping, save round-trip" `Quick
            test_engine_multi_patch_scoping_and_save_round_trip;
          Alcotest.test_case
            "cross-patch union save_atomic, scan_dir quarantine, engine defense"
            `Quick test_cross_patch_union_save_scan_and_engine;
          Alcotest.test_case
            "save_atomic storage failure is not a rejection" `Quick
            test_save_atomic_storage_failure_is_not_a_rejection;
          Alcotest.test_case "save_atomic write failure names the write step"
            `Quick test_save_atomic_write_failure_names_the_write_step;
          Alcotest.test_case
            "first-class modules: TOML, fusion deliberate, goal port"
            `Quick test_first_class_modules_parse_and_route;
          Alcotest.test_case
            "heard_at address sets, verdict producer, and (keeper, event_id) wake merge"
            `Quick test_heard_at_address_sets_and_wake_deduplication;
          Alcotest.test_case
            "the same subject and revision wakes a Keeper each time it passes a cable"
            `Quick test_engine_same_revision_wakes_a_keeper_each_time;
          Alcotest.test_case
            "a Keeper that takes operator patches only is left out of the others"
            `Quick test_engine_operator_patch_only_keeper;
          Alcotest.test_case
            "a steer cable takes a named add-on output to one Keeper" `Quick
            test_engine_steer_takes_a_named_addon_output_to_one_keeper;
        ] );
      ( "fact_codecs",
        [
          Alcotest.test_case "every fact constructor has a sample" `Quick
            test_every_fact_constructor_has_a_sample;
          Alcotest.test_case "every fact round trips through JSON" `Quick
            test_every_fact_round_trips_through_json;
          Alcotest.test_case
            "a walk end refuses a name the laws do not have" `Quick
            test_a_walk_end_refuses_a_name_the_laws_do_not_have;
          Alcotest.test_case
            "a verdict refuses a flaw progress it cannot have" `Quick
            test_a_verdict_refuses_a_flaw_progress_it_cannot_have;
        ] );
      ( "patchbay_walks",
        [
          Alcotest.test_case "[[walks]] round trip" `Quick test_walks_round_trip;
          Alcotest.test_case "walks are written as the shared file" `Quick
            test_walks_are_written_as_the_shared_file;
          Alcotest.test_case "a walk table refuses what it does not take"
            `Quick test_a_walk_table_refuses_what_it_does_not_take;
          Alcotest.test_case "a walk's hash tells its reviewer" `Quick
            test_a_walks_hash_tells_its_reviewer;
          Alcotest.test_case "a declared walk is placed" `Quick
            test_a_declared_walk_is_placed;
          Alcotest.test_case "a cable asks for the walk its patch declares"
            `Quick test_a_cable_asks_for_the_walk_its_patch_declares;
          Alcotest.test_case "scanning runs the walk laws" `Quick
            test_scanning_runs_the_walk_laws;
          Alcotest.test_case "saving runs the walk laws" `Quick
            test_saving_runs_the_walk_laws;
          Alcotest.test_case "an owner-mention cable names its channels" `Quick
            test_an_owner_mention_cable_names_its_channels;
          Alcotest.test_case "saving holds the guest path to its laws" `Quick
            test_saving_holds_the_guest_path_to_its_laws;
          Alcotest.test_case "a guest answer cable names its reviewer" `Quick
            test_a_guest_answer_cable_names_its_reviewer;
          Alcotest.test_case "a patch with walks is an Operator's" `Quick
            test_a_patch_with_walks_is_an_operators;
          Alcotest.test_case "approval diagnostics follow the current posture" `Quick
            test_outside_text_posture_changes;
          Alcotest.test_case "approval rules read back and require authority" `Quick
            test_writer_rules;
          Alcotest.test_case "refused cables only hold possible matches" `Quick
            test_refused_cables_only_hold_possible_matches;
          Alcotest.test_case "a cable failure keeps its own approval policy" `Quick
            test_approval_is_independent_of_a_bad_route;
          Alcotest.test_case "a cable as the walk law reads it" `Quick
            test_a_cable_as_the_walk_law_reads_it;
          Alcotest.test_case
            "a walk's end leaves only by its own patch's cable" `Quick
            test_a_walks_end_leaves_only_by_its_own_patch;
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

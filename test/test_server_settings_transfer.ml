module Apply = Server_settings_apply
module Bundle = Masc.Settings_bundle
module Capture = Server_settings_capture
module Item = Masc.Settings_item
module Package = Builtin_skill_package
module Plan = Server_settings_plan

let write path content = Out_channel.with_open_bin path (fun output -> output_string output content)

let rec mkdir path =
  if not (Sys.file_exists path) then (mkdir (Filename.dirname path); Unix.mkdir path 0o700)
;;

type place =
  { base : string
  ; config_root : string
  ; masc_root : string
  }

let put root relative content =
  let path = Filename.concat root relative in
  mkdir (Filename.dirname path);
  write path content
;;

let with_place f =
  Eio_main.run (fun _env ->
    let base = Unix.realpath (Filename.temp_dir "masc-settings-capture-" "") in
    Fun.protect
      ~finally:(fun () -> Fs_compat.remove_tree base)
      (fun () ->
        let config_root = Config_dir_resolver.base_path_config_root ~cwd:base base in
        (* A folder with none of the known names in it is not a configuration. *)
        mkdir (Filename.concat config_root "keepers");
        f { base; config_root; masc_root = Config_dir_resolver.masc_root ~base_path:base }))
;;

let capture ?(bundled_skills = []) place items =
  Capture.capture
    ~config:(Masc.Workspace.default_config place.base)
    ~masc_version:"0.0.0"
    ~bundled_skills
    items
;;

let captured ?bundled_skills place items =
  match capture ?bundled_skills place items with
  | Ok receipt -> receipt
  | Error error -> Alcotest.fail (Capture.error_to_string error)
;;

let documents (receipt : Capture.receipt) item =
  match Bundle.find_section receipt.bundle item with
  | None -> Alcotest.failf "%s has no section" (Item.to_string item)
  | Some section ->
    List.map
      (fun (document : Bundle.document) ->
        Bundle.Document_name.to_string document.name, document.content)
      section.documents
;;

let left_out (receipt : Capture.receipt) reason =
  receipt.bundle.left_out
  |> List.filter_map (fun (row : Bundle.left_out) ->
    if row.reason = reason then Some row.path else None)
;;

let named = Alcotest.(list (pair string string))
let names = Alcotest.(list string)

let keeper =
  {|# portable authored declaration
[keeper]
instructions = "Keep the whole configuration. 한글"
board_interests = []
always_allow = false
[keeper.skills]
names = []
|}
;;

let group = "[group]\nname = \"Lab\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n"

let runtime =
  {|# Operator notes stay.
[providers.fixture]
display-name = "Fixture"
protocol = "openai-compatible-http"
endpoint = "https://fixture.invalid/v1"
[providers.fixture.credentials]
type = "inline"
value = "fixture-key"
[providers.fixture.headers]
x-title = "masc"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "fixture", model = "fixture-model" }]
|}
;;

let patch ?owner () =
  let owner =
    match owner with
    | None -> ""
    | Some owner -> Printf.sprintf "owner = %S\n" owner
  in
  "[patch]\nname = \"Line\"\ndescription = \"\"\nenabled = true\n" ^ owner
;;

let test_files_keep_their_text () =
  with_place (fun place ->
    put place.config_root "keepers/alpha.toml" keeper;
    put place.config_root "keepers/alpha.toml.lock" "";
    put place.config_root "groups/lab.toml" group;
    put place.config_root Config_dir_resolver.runtime_toml_filename runtime;
    let receipt = captured place [ Item.Keepers; Item.Groups; Item.Runtime; Item.Presets ] in
    Alcotest.check named "Keeper" [ "alpha.toml", keeper ] (documents receipt Item.Keepers);
    Alcotest.check named "group" [ "lab.toml", group ] (documents receipt Item.Groups);
    Alcotest.check named "runtime.toml" [ "runtime.toml", runtime ] (documents receipt Item.Runtime);
    Alcotest.check named "a ticked item with nothing in it" [] (documents receipt Item.Presets);
    Alcotest.(check bool)
      "an item that was not ticked has no section"
      true
      (Bundle.find_section receipt.bundle Item.Patches = None);
    Alcotest.(check bool)
      "the places of a secret are named"
      true
      (receipt.secret_places
       = [ Capture.Provider_inline_key "fixture"
         ; Capture.Provider_header { provider = "fixture"; header = "x-title" }
         ]))
;;

let test_prompt_overrides_are_one_document_each () =
  with_place (fun place ->
    let path = Filename.concat place.masc_root Prompt_override_persistence.filename in
    let entry : Prompt_override_persistence.entry =
      { key = "keeper"
      ; value = "Authored prompt."
      ; authored_against = Prompt_override_persistence.default_revision ~body:"Default."
      ; template_variables = []
      }
    in
    (match Prompt_override_persistence.save ~path [ entry ] with
     | Ok () -> ()
     | Error error -> Alcotest.fail (Prompt_override_persistence.error_to_string error));
    Alcotest.check
      named
      "key and text"
      [ "keeper", "Authored prompt." ]
      (documents (captured place [ Item.Prompt_overrides ]) Item.Prompt_overrides))
;;

let refused_as item name = function
  | Ok (_ : Capture.receipt) -> Alcotest.fail "a damaged document must fail the export"
  | Error (Capture.Refused_document refused) ->
    Alcotest.(check (pair string string))
      "the refused document"
      (Item.to_string item, name)
      (Item.to_string refused.item, refused.name)
  | Error error -> Alcotest.fail (Capture.error_to_string error)
;;

let test_a_damaged_document_fails_the_export () =
  with_place (fun place ->
    put place.config_root "keepers/alpha.toml" keeper;
    put place.config_root "keepers/broken.toml" "[keeper]\ninvented_setting = true\n";
    refused_as Item.Keepers "broken.toml" (capture place [ Item.Keepers ]);
    let rows = Capture.survey ~config:(Masc.Workspace.default_config place.base) ~bundled_skills:[] in
    Alcotest.(check bool)
      "the survey says which item does not read"
      true
      (Result.is_error (List.assoc Item.Keepers rows));
    Alcotest.(check bool)
      "and still counts the others"
      true
      (List.assoc Item.Groups rows = Ok 0))
;;

let test_a_link_is_not_followed () =
  with_place (fun place ->
    put place.base "outside.toml" keeper;
    Unix.symlink
      (Filename.concat place.base "outside.toml")
      (Filename.concat place.config_root "keepers/escape.toml");
    match capture place [ Item.Keepers ] with
    | Error (Capture.Read_failed _) -> ()
    | Error error -> Alcotest.fail (Capture.error_to_string error)
    | Ok _ -> Alcotest.fail "the export must not read a file outside its folder")
;;

let test_unknown_files_are_named () =
  with_place (fun place ->
    put place.config_root "runtime.toml.before-change" "old";
    put place.config_root "groups/lab.toml.bak" "old";
    put place.config_root "keepers/alpha.memory-log.jsonl" "";
    put place.config_root "candle.toml.lock" "";
    let receipt = captured place [ Item.Groups; Item.Keepers ] in
    Alcotest.check
      names
      "named; a lock file and a Keeper's records are not"
      [ "groups/lab.toml.bak"; "runtime.toml.before-change" ]
      (List.sort String.compare (left_out receipt Bundle.Not_recognized)))
;;

let test_skills () =
  with_place (fun place ->
    let package =
      match Package.make ~name:"shipped" ~files:[ "SKILL.md", "shipped text\n" ] with
      | Ok package -> package
      | Error reason -> Alcotest.fail reason
    in
    (match Package.reconcile_at_startup ~base_path:place.base [ package ] with
     | Ok (Package.Reconciled _) -> ()
     | Ok (Package.Busy _) -> Alcotest.fail "another installation holds the lock"
     | Error error -> Alcotest.fail (Package.error_message error));
    put place.masc_root "skills/mine/SKILL.md" "mine\n";
    put place.masc_root "skills/mine/references/usage.md" "usage\n";
    let skills () =
      captured ~bundled_skills:[ package ] place [ Item.Skills ] |> fun receipt ->
      documents receipt Item.Skills
    in
    let mine = [ "mine/SKILL.md", "mine\n"; "mine/references/usage.md", "usage\n" ] in
    Alcotest.check named "every file of my Skill, and not the shipped one" mine (skills ());
    put place.masc_root "skills/shipped/SKILL.md" "edited\n";
    Alcotest.check
      named
      "a shipped Skill that was edited is copied"
      (mine @ [ "shipped/SKILL.md", "edited\n" ])
      (skills ());
    Unix.chmod (Filename.concat place.masc_root "skills/mine/SKILL.md") 0o700;
    refused_as
      Item.Skills
      "mine/SKILL.md"
      (capture ~bundled_skills:[ package ] place [ Item.Skills ]))
;;

let test_what_a_person_owns_is_left_out () =
  with_place (fun place ->
    put place.config_root "keepers/alpha.toml" keeper;
    Masc_test_rbac_fixture.with_fixture
      ~base_path:place.base
      ~operator_keepers:[ "alpha" ]
      (fun people ->
        let person = "kp-export-person" in
        Masc_test_rbac_fixture.create_person_keeper
          people
          ~owner:people.worker_user_id
          ~keeper_id:"export-person"
          ~engine_name:person;
        (* It would not load: it is named before it is opened. *)
        put place.config_root ("keepers/" ^ person ^ ".toml") "[keeper]\ninvented_setting = true\n";
        put place.config_root "patches/shared.toml" (patch ());
        put place.config_root "patches/theirs.toml" (patch ~owner:"someone" ());
        let subscription keeper_name =
          Printf.sprintf
            "[[subscriptions]]\nkeeper_name = %S\nrun_id = \"run\"\ninstallation_id = \"clock\"\n\
             output_id = \"ticks\"\nwake = false\n"
            keeper_name
        in
        put
          place.config_root
          Masc.Lane_addon_subscription.filename
          (subscription "alpha" ^ subscription person);
        let receipt = captured place [ Item.Keepers; Item.Patches; Item.Lane_subscriptions ] in
        Alcotest.check names "Keepers" [ "alpha.toml" ] (List.map fst (documents receipt Item.Keepers));
        Alcotest.check names "patches" [ "shared.toml" ] (List.map fst (documents receipt Item.Patches));
        Alcotest.(check int)
          "the operator's subscription"
          1
          (List.length (documents receipt Item.Lane_subscriptions));
        Alcotest.check
          names
          "a file by its name, a row by its item"
          [ "keepers/" ^ person ^ ".toml"; "lane_subscriptions"; "patches/theirs.toml" ]
          (List.sort String.compare (left_out receipt Bundle.Persons_own))))
;;

let standing_word (row : Plan.row) =
  match row.standing with
  | Plan.Add -> "add"
  | Plan.Same -> "same"
  | Plan.Change _ -> "change"
  | Plan.Refused _ -> "refused"
;;

let test_missing_runtime_is_refused () =
  let bundle =
    with_place (fun source ->
      put source.config_root "runtime.toml" runtime;
      (captured source [ Item.Runtime ]).bundle)
  in
  with_place (fun destination ->
    let config = Masc.Workspace.default_config destination.base in
    match Plan.plan ~config ~bundled_skills:[] bundle with
    | [ { standing = Plan.Refused reason; _ } ] ->
      Alcotest.(check string)
        "the target must already have runtime.toml"
        "this server has no runtime.toml to replace"
        reason
    | _ -> Alcotest.fail "expected a refused runtime.toml row")
;;

let test_plan () =
  let bundle =
    with_place (fun first ->
      put first.config_root "groups/lab.toml" group;
      put first.config_root "groups/kept.toml" group;
      put
        first.config_root
        "keepers/alpha.toml"
        "[keeper]\ninstructions = \"Work.\"\ngroup = \"lab\"\nalways_allow = true\n";
      put first.config_root "patches/line.toml" (patch ());
      put first.masc_root "skills/mine/SKILL.md" "mine\n";
      (captured first [ Item.Groups; Item.Keepers; Item.Patches; Item.Skills ]).bundle)
  in
  with_place (fun second ->
    put second.config_root "groups/kept.toml" group;
    let plan () =
      Plan.plan ~config:(Masc.Workspace.default_config second.base) ~bundled_skills:[] bundle
    in
    let words rows =
      List.map
        (fun (row : Plan.row) -> Bundle.Document_name.to_string row.name, standing_word row)
        rows
    in
    let rows = plan () in
    Alcotest.check
      named
      "one row per document, in the write order"
      [ "kept.toml", "same"
      ; "lab.toml", "add"
      ; "mine", "add"
      ; "alpha.toml", "add"
      ; "line.toml", "add"
      ]
      (words rows);
    let row name =
      List.find
        (fun (row : Plan.row) -> String.equal (Bundle.Document_name.to_string row.name) name)
        rows
    in
    Alcotest.(check bool)
      "the Keeper needs its group"
      true
      ((row "alpha.toml").notes = [ Plan.Needs_group "lab" ]);
    Alcotest.(check bool)
      "nothing is changed on the way"
      true
      (List.for_all (fun (row : Plan.row) -> row.changes = []) rows);
    Alcotest.(check bool)
      "a preview writes nothing"
      false
      (Sys.file_exists (Filename.concat second.config_root "groups/lab.toml")))
;;

let outcome_word (applied : Apply.applied) =
  match applied.outcome with
  | Apply.Written -> "written"
  | Apply.Unchanged -> "unchanged"
  | Apply.Refused _ -> "refused"
  | Apply.Conflict -> "conflict"
  | Apply.Unconfirmed reason -> "unconfirmed: " ^ reason
;;

let read root relative =
  In_channel.with_open_bin (Filename.concat root relative) In_channel.input_all
;;

let test_apply () =
  let member = "[keeper]\ninstructions = \"Work.\"\ngroup = \"lab\"\n" in
  let bundle =
    with_place (fun first ->
      put first.config_root "groups/lab.toml" group;
      put first.config_root "keepers/alpha.toml" member;
      put first.config_root "patches/line.toml" (patch ());
      (captured first [ Item.Groups; Item.Keepers; Item.Patches ]).bundle)
  in
  with_place (fun second ->
    let config = Masc.Workspace.default_config second.base in
    let preview () =
      Plan.plan ~config ~bundled_skills:[] bundle
      |> List.map (fun (row : Plan.row) ->
        { Apply.item = row.item
        ; name = Bundle.Document_name.to_string row.name
        ; seen = row.seen
        })
    in
    let apply chosen =
      Apply.apply
           ~config
           ~agent:"operator"
           ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
           ~bundled_skills:[]
           bundle chosen
      |> List.map (fun (applied : Apply.applied) -> applied.chosen.name, outcome_word applied)
    in
    let empty = preview () in
    Alcotest.check
      named
      "a Keeper does not go in without its group"
      [ "alpha.toml", "refused" ]
      (apply (List.filter (fun (chosen : Apply.chosen) -> chosen.item = Item.Keepers) empty));
    Alcotest.check
      named
      "chosen in any order, the group goes first"
      [ "lab.toml", "written"; "alpha.toml", "written"; "line.toml", "written" ]
      (apply (List.rev empty));
    Alcotest.(check string)
      "the declaration is the one of the file"
      member
      (read second.config_root "keepers/alpha.toml");
    (match Patchbay_toml.parse_stored ~id:"line" (read second.config_root "patches/line.toml") with
     | Ok patch -> Alcotest.(check bool) "the patch is on, as it was" true patch.enabled
     | Error error -> Alcotest.fail (Patchbay_toml.parse_error_to_string error));
    Alcotest.check
      named
      "the same file again has nothing left to write"
      [ "lab.toml", "unchanged"; "alpha.toml", "unchanged"; "line.toml", "unchanged" ]
      (apply (preview ()));
    let edited = "[group]\nname = \"Renamed here\"\n" in
    let seen_before = preview () in
    put second.config_root "groups/lab.toml" edited;
    Alcotest.check
      named
      "a document edited after the preview is left alone"
      [ "lab.toml", "conflict"; "alpha.toml", "unchanged"; "line.toml", "unchanged" ]
      (apply seen_before);
    Alcotest.(check string)
      "with the edit in it"
      edited
      (read second.config_root "groups/lab.toml"))
;;

let ok what = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "%s: %s" what detail
;;

let addon_package =
  {|id = "observer-package"
revision = "1"
title = "Observer"
contributions = ["observe"]
image = "fixture/image"
command = ["fixture"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
|}
;;

let addon =
  {|id = "observer"
run_id = "world"
manifest_path = "../../package.toml"
[binding]
sources = []
|}
;;

let repository base : Repo_manager_types.repository =
  { id = "tool"
  ; name = "Tool"
  ; url = ok "address" (Repo_manager_types.Git_url.of_string "https://fixture.invalid/tool.git")
  ; local_path = Filename.concat base "repos/tool"
  ; aliases = [ "t" ]
  ; default_branch = None
  ; keepers = []
  ; status = Repo_manager_types.Paused
  ; auto_sync = true
  ; sync_interval = Repo_manager_types.Sync_interval.default
  ; created_at = 0L
  ; updated_at = 0L
  }
;;

let preset : Masc.Prompt_preset.snapshot =
  { name = "calm"
  ; description = "Calm"
  ; created_at = "2026-12-23T00:00:00Z"
  ; prompt_overrides = []
  ; instructions = [ "alpha", "Work calmly.\n" ]
  ; assignments = [ "alpha", "main" ]
  ; lanes = []
  ; default_revisions = None
  }
;;

let candle =
  {|half_life = "off"
[payout]
weight_max = 10
deduction_rate = 10
deduction_floor = 200
share_rounding = "largest_remainder"
remainder_tie_break = "name_ascending"
deduction_rounding = "down"
[payout.grade_criteria]
trivial = "Minor adjustment"
small = "Bounded change"
medium = "Connected feature"
large = "Cross-feature work"
epic = "System outcome"
[payout.grades_milli]
trivial = 1000
small = 2000
medium = 3000
large = 4000
epic = 5000
|}
;;

let skill_md text = "---\nname: mine\ndescription: Fixture\n---\n" ^ text ^ "\n"

let test_a_preset_with_a_persons_words () =
  let coming =
    with_place (fun first ->
      List.iter
        (fun name ->
          ok
            "preset"
            (Masc.Prompt_preset.save ~base_path:first.base { preset with name }))
        [ "theirs"; "unstarted" ];
      (captured first [ Item.Presets ]).bundle)
  in
  with_place (fun place ->
    Masc_test_rbac_fixture.with_fixture
      ~base_path:place.base
      ~operator_keepers:[ "alpha" ]
      (fun people ->
        let person = "kp-preset-person" in
        Masc_test_rbac_fixture.create_person_keeper
          people
          ~owner:people.worker_user_id
          ~keeper_id:"preset-person"
          ~engine_name:person;
        let save snapshot =
          ok "preset" (Masc.Prompt_preset.save ~base_path:place.base snapshot)
        in
        save preset;
        save
          { preset with
            name = "theirs"
          ; instructions = preset.instructions @ [ person, "Only for me.\n" ]
          };
        (* Its manifest does not name the file. *)
        save { preset with name = "unlisted" };
        put place.masc_root ("presets/unlisted/instructions/" ^ person ^ ".txt") "Only for me.\n";
        let receipt = captured place [ Item.Presets ] in
        Alcotest.check
          names
          "only the operator's preset is in the file"
          [ preset.name ]
          (documents receipt Item.Presets
           |> List.map (fun (path, (_ : string)) -> List.hd (String.split_on_char '/' path))
           |> List.sort_uniq String.compare);
        Alcotest.check
          names
          "the others are named"
          [ "presets/theirs"; "presets/unlisted" ]
          (List.sort String.compare (left_out receipt Bundle.Persons_own));
        save { preset with name = "unstarted"; instructions = [ "beta", "Work.\n" ] };
        Alcotest.check
          named
          "nor is a person's replaced here, and one of a Keeper not started yet is"
          [ "theirs", "refused"; "unstarted", "change" ]
          (Plan.plan
             ~config:(Masc.Workspace.default_config place.base)
             ~bundled_skills:[]
             coming
           |> List.map (fun (row : Plan.row) ->
             Bundle.Document_name.to_string row.name, standing_word row)
           |> List.sort compare)))
;;

(* An import starts no Keeper, and what names one goes in with its declaration. *)
let test_rows_come_with_their_keeper () =
  let module Tools = Masc.Keeper_tool_approval_mode in
  let mode keeper = Capture.approval_name (Capture.Keeper_tools keeper) in
  let files, rows_alone =
    with_place (fun first ->
      put first.config_root "keepers/alpha.toml" keeper;
      put first.config_root "keepers/beta.toml" keeper;
      put
        first.config_root
        Masc.Lane_addon_subscription.filename
        "[[subscriptions]]\nkeeper_name = \"beta\"\nrun_id = \"world\"\ninstallation_id = \
         \"clock\"\noutput_id = \"ticks\"\nwake = false\n";
      put
        first.config_root
        "patches/line.toml"
        "[patch]\nname = \"Line\"\ndescription = \"\"\nenabled = true\noperator_authority = \
         true\n[[outside_text]]\nkeeper = \"beta\"\nwriters = [\"web\"]\nask = [\"hands_off\"]\n";
      let registry = Tools.create () in
      List.iter
        (fun keeper_name ->
          let (_ : Tools.set_outcome) =
            ok
              "approval mode"
              (Tools.set registry ~base_path:first.base ~actor:"operator" ~keeper_name Tools.Yolo)
          in
          ())
        [ "alpha"; "beta" ];
      ( (captured
            first
            [ Item.Keepers; Item.Patches; Item.Approval_modes; Item.Lane_subscriptions ])
           .bundle
      , (captured first [ Item.Approval_modes ]).bundle ))
  in
  with_place (fun second ->
    Masc_test_deps.with_workspace second.base (fun () ->
      put second.config_root "keepers/alpha.toml" keeper;
      (* Only alpha was ever started here. *)
      Masc_test_rbac_fixture.with_fixture
        ~base_path:second.base
        ~operator_keepers:[ "alpha" ]
        (fun (_ : Masc_test_rbac_fixture.t) ->
          let config = Masc.Workspace.default_config second.base in
          let rows = Plan.plan ~config ~bundled_skills:[] in
          let of_beta (row : Plan.row) =
            String.equal (Bundle.Document_name.to_string row.name) (mode "beta")
          in
          (match List.find_opt of_beta (rows rows_alone) with
           | Some { standing = Plan.Refused reason; _ } ->
             Alcotest.(check string)
               "a row is not kept for a name that no Keeper has"
               "its Keeper beta is neither here nor in the file"
               reason
           | Some _ | None -> Alcotest.fail "expected the row of beta to be refused");
          let apply rows =
            Apply.apply
              ~config
              ~agent:"operator"
              ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
              ~bundled_skills:[]
              files
              (List.map
                 (fun (row : Plan.row) ->
                   { Apply.item = row.item
                   ; name = Bundle.Document_name.to_string row.name
                   ; seen = row.seen
                   })
                 rows)
            |> List.map (fun (applied : Apply.applied) ->
              Item.to_string applied.chosen.item, outcome_word applied)
          in
          let written_first = rows files in
          Alcotest.check
            named
            "without its declaration the row does not go in"
            [ "approval_modes", "refused" ]
            (apply (List.filter of_beta written_first));
          let told_of name (row : Plan.row) =
            String.equal (Bundle.Document_name.to_string row.name) name
            || row.item = Item.Lane_subscriptions
            || row.item = Item.Patches
          in
          Alcotest.check
            named
            "with it, one apply writes all of them"
            [ "keepers", "written"
            ; "patches", "written"
            ; "approval_modes", "written"
            ; "lane_subscriptions", "written"
            ]
            (apply
               (List.filter
                  (fun row -> told_of "beta.toml" row || of_beta row)
                  written_first));
          (match
             Patchbay_toml.parse_stored ~id:"line" (read second.config_root "patches/line.toml")
           with
           | Ok patch ->
             Alcotest.(check (pair bool int))
               "the approval rule of a Keeper that was never started is on"
               (true, 1)
               (patch.enabled, List.length patch.outside_text)
           | Error error -> Alcotest.fail (Patchbay_toml.parse_error_to_string error));
          Alcotest.(check (list string))
            "the subscription is saved for a Keeper that was never started"
            [ "beta" ]
            (ok "subscriptions" (Masc.Lane_addon_subscription.configured ~config)
             |> List.map (fun (row : Masc.Lane_addon_subscription.subscription) ->
               row.keeper_name));
          (* The import set the registry of this process. *)
          let (_ : Tools.set_outcome) =
            ok
              "approval mode"
              (Tools.set
                 (Tools.shared ())
                 ~base_path:second.base
                 ~actor:"operator"
                 ~keeper_name:"beta"
                 Tools.Auto)
          in
          ())))
;;

(* Most Keepers have no row: the preview compares with the default they are on,
   and the save has to take that for what was judged. *)
let test_an_approval_mode_over_the_default () =
  let module Tools = Masc.Keeper_tool_approval_mode in
  let set registry place mode =
    let (_ : Tools.set_outcome) =
      ok
        "approval mode"
        (Tools.set registry ~base_path:place.base ~actor:"operator" ~keeper_name:"alpha" mode)
    in
    ()
  in
  let bundle =
    with_place (fun first ->
      put first.config_root "keepers/alpha.toml" keeper;
      set (Tools.create ()) first Tools.Yolo;
      (captured first [ Item.Approval_modes ]).bundle)
  in
  with_place (fun second ->
    Masc_test_deps.with_workspace second.base (fun () ->
      let config = Masc.Workspace.default_config second.base in
      put second.config_root "keepers/alpha.toml" keeper;
      let name = Capture.approval_name (Capture.Keeper_tools "alpha") in
      let row =
        match
          Plan.plan ~config ~bundled_skills:[] bundle
          |> List.filter (fun (row : Plan.row) ->
            String.equal (Bundle.Document_name.to_string row.name) name)
        with
        | [ row ] -> row
        | rows -> Alcotest.failf "%d rows for the Keeper's mode" (List.length rows)
      in
      Alcotest.(check string) "it changes the default" "change" (standing_word row);
      Alcotest.check
        named
        "and is written"
        [ name, "written" ]
        (Apply.apply
           ~config
           ~agent:"operator"
           ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
           ~bundled_skills:[]
           bundle
           [ { Apply.item = row.item; name; seen = row.seen } ]
         |> List.map (fun (applied : Apply.applied) -> applied.chosen.name, outcome_word applied));
      Alcotest.check
        named
        "as the Keeper's own"
        [ "alpha", "yolo" ]
        (ok "overrides" (Tools.keeper_overrides ~base_path:second.base)
         |> List.map (fun (row : Tools.override_row) ->
           row.keeper_name, Tools.mode_to_string row.mode));
      (* The import set the registry of this process. *)
      set (Tools.shared ()) second Tools.Auto))
;;

(* Each of these was taken by the preview and then refused or lost. *)
let test_what_a_store_would_not_take () =
  let ruled =
    {|[patch]
name = "Line"
description = ""
enabled = false
operator_authority = true
[[outside_text]]
keeper = "alpha"
writers = ["web"]
ask = ["hands_off"]
[[judges]]
id = "check"
instructions = "Read the call."
|}
  in
  let bare =
    "[patch]\nname = \"Line\"\ndescription = \"\"\nenabled = false\noperator_authority = true\n"
  in
  let bundle =
    with_place (fun first ->
      put first.config_root "patches/line.toml" bare;
      put first.config_root Config_dir_resolver.candle_toml_filename candle;
      (captured first [ Item.Patches; Item.Candle_policy ]).bundle)
  in
  with_place (fun second ->
    let config = Masc.Workspace.default_config second.base in
    put second.config_root "patches/line.toml" ruled;
    let plan () = Plan.plan ~config ~bundled_skills:[] bundle in
    let rows = plan () in
    Alcotest.check
      named
      "a patch may lose its approval rules and its judges, and that shows as a change"
      [ "line.toml", "change"; "candle.toml", "add" ]
      (List.map
         (fun (row : Plan.row) -> Bundle.Document_name.to_string row.name, standing_word row)
         rows);
    Alcotest.check
      named
      "both are written"
      [ "line.toml", "written"; "candle.toml", "written" ]
      (Apply.apply
         ~config
         ~agent:"operator"
         ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
         ~bundled_skills:[]
         bundle
         (List.map
            (fun (row : Plan.row) ->
              { Apply.item = row.item
              ; name = Bundle.Document_name.to_string row.name
              ; seen = row.seen
              })
            rows)
       |> List.map (fun (applied : Apply.applied) -> applied.chosen.name, outcome_word applied));
    match Patchbay_toml.parse_stored ~id:"line" (read second.config_root "patches/line.toml") with
    | Ok patch ->
      Alcotest.(check int) "the rules are gone" 0 (List.length patch.outside_text);
      Alcotest.(check int) "so are the judges" 0 (List.length patch.judges)
    | Error error -> Alcotest.fail (Patchbay_toml.parse_error_to_string error))
;;

let repository_document ?(url = "https://fixture.invalid/tool.git") ?(local_path = "repos/tool")
    ?(sync_interval = 300) () =
  Yojson.Safe.to_string
    (`Assoc
        [ "name", `String "Tool"
        ; "url", `String url
        ; "local_path", `String local_path
        ; "aliases", `List []
        ; "keepers", `List []
        ; "auto_sync", `Bool true
        ; "sync_interval", `Int sync_interval
        ])
;;

(* The preview, the save and git take the same text: the one that was judged. *)
let test_a_repository_is_saved_as_it_was_judged () =
  let import place document =
    let bundle =
      Bundle.make
        ~origin:
          { Bundle.masc_version = "0.0.0"; base_path = "/fixture"; config_root = "/fixture" }
        ~left_out:[]
        [ Item.Repositories, [ "tool", document ] ]
      |> Result.map_error Bundle.error_to_string
      |> ok "file"
    in
    let config = Masc.Workspace.default_config place.base in
    Plan.plan ~config ~bundled_skills:[] bundle
    |> List.map (fun (row : Plan.row) ->
      { Apply.item = row.item
      ; name = Bundle.Document_name.to_string row.name
      ; seen = row.seen
      })
    |> Apply.apply
         ~config
         ~agent:"operator"
         ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
         ~bundled_skills:[]
         bundle
    |> List.map (fun (applied : Apply.applied) -> applied.chosen.name, outcome_word applied)
  in
  with_place (fun place ->
    Alcotest.check
      named
      "blanks around the texts"
      [ "tool", "written" ]
      (import
         place
         (repository_document
            ~url:" https://fixture.invalid/tool.git "
            ~local_path:" repos/tool"
            ()));
    let saved = ok "repository" (Repo_store.find ~base_path:place.base "tool") in
    Alcotest.check
      names
      "are not saved"
      [ "https://fixture.invalid/tool.git"; "repos/tool" ]
      [ (saved.url :> string); saved.local_path ]);
  List.iter
    (fun (fault, document) ->
      with_place (fun place ->
        Alcotest.check named fault [ "tool", "refused" ] (import place document);
        Alcotest.(check bool)
          (fault ^ " saves nothing")
          true
          (Repo_store.load_all ~base_path:place.base = Ok Repo_store.empty)))
    [ "an interval below zero", repository_document ~sync_interval:(-1) ()
    ; "an option for an address", repository_document ~url:"-x" ()
    ]
;;

let test_an_account_in_a_repository_address_is_named () =
  with_place (fun place ->
    List.iter
      (fun (id, url) ->
        let (_ : Repo_manager_types.repository) =
          ok
            "repository"
            (Repo_store.add
               ~base_path:place.base
               { (repository place.base) with
                 id
               ; url = ok "address" (Repo_manager_types.Git_url.of_string url)
               ; local_path = Filename.concat place.base ("repos/" ^ id)
               ; aliases = []
               })
        in
        ())
      [ "password", "https://user:SECRET^6@fixture.invalid/tool.git"
      ; "token", "https://SECRET6@fixture.invalid/tool.git"
      ; "unreadable", "https://user:SECRET6@99999999999999999999/tool.git"
      ; "login", "ssh://git@fixture.invalid/tool.git"
      ; "short-login", "git@fixture.invalid:team/tool.git"
      ; "plain", "https://fixture.invalid/tool.git"
      ];
    Alcotest.check
      names
      "a login name alone is no secret"
      [ "password"; "token"; "unreadable" ]
      ((captured place [ Item.Repositories ]).secret_places
       |> List.filter_map (function
         | Capture.Repository_url repository -> Some repository
         | Capture.Provider_inline_key _ | Capture.Provider_header _ -> None)
       |> List.sort String.compare))
;;

let test_apply_folders_and_rows () =
  let bundle =
    with_place (fun first ->
      put first.masc_root "skills/mine/SKILL.md" (skill_md "newer");
      put first.masc_root "skills/mine/references/usage.md" "usage\n";
      put first.masc_root "package.toml" addon_package;
      put first.config_root "lane-addons/observer.toml" addon;
      let (_ : Repo_manager_types.repository) =
        ok "repository" (Repo_store.add ~base_path:first.base (repository first.base))
      in
      ok
        "preset"
        (Masc.Prompt_preset.create ~base_path:first.base preset
         |> Result.map_error Masc.Prompt_preset.create_error_to_string);
      let (_ : Masc.Keeper_gate_mode.change) =
        ok
          "approval mode"
          (Masc.Keeper_gate_mode.set
             (Masc.Workspace.default_config first.base)
             ~actor:"operator"
             Masc.Keeper_gate_mode.Always_allow)
      in
      let rows =
        Capture.survey ~config:(Masc.Workspace.default_config first.base) ~bundled_skills:[]
      in
      Alcotest.(check (list bool))
        "a Skill and a preset count once, whatever files they have"
        [ true; true ]
        (List.map (fun item -> List.assoc item rows = Ok 1) [ Item.Skills; Item.Presets ]);
      (captured
         first
         [ Item.Skills; Item.Lane_addons; Item.Repositories; Item.Presets; Item.Approval_modes ])
        .bundle)
  in
  with_place (fun second ->
    let base_path = second.base in
    let config = Masc.Workspace.default_config base_path in
    put second.config_root "runtime.toml" runtime;
    Alcotest.(check bool)
      "an Add-on whose package is not here says so"
      true
      (Plan.plan ~config ~bundled_skills:[] bundle
       |> List.exists (fun (row : Plan.row) ->
         match row.standing with
         | Plan.Refused reason ->
           row.item = Item.Lane_addons
           && String.starts_with ~prefix:"its package is not on this server: " reason
         | Plan.Add | Plan.Same | Plan.Change _ -> false));
    put second.masc_root "package.toml" addon_package;
    put second.masc_root "skills/mine/SKILL.md" (skill_md "older");
    put second.masc_root "skills/mine/notes.md" "only here\n";
    let plan () = Plan.plan ~config ~bundled_skills:[] bundle in
    let words rows =
      List.map
        (fun (row : Plan.row) -> Bundle.Document_name.to_string row.name, standing_word row)
        rows
      |> List.sort compare
    in
    let rows = plan () in
    (* The add-on's package is found although no add-on folder is here yet. *)
    Alcotest.check
      named
      "a folder is one row"
      [ "calm", "add"
      ; "external-services", "same"
      ; "mine", "change"
      ; "observer.toml", "add"
      ; "tool", "add"
      ; "workspace", "change"
      ]
      (words rows);
    let applied =
      List.map
        (fun (row : Plan.row) ->
          { Apply.item = row.item
          ; name = Bundle.Document_name.to_string row.name
          ; seen = row.seen
          })
        rows
      |> Apply.apply
           ~config
           ~agent:"operator"
           ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
           ~bundled_skills:[]
           bundle
      |> List.map (fun (applied : Apply.applied) -> applied.chosen.name, outcome_word applied)
      |> List.sort compare
    in
    Alcotest.check
      named
      "each is written"
      [ "calm", "written"
      ; "external-services", "unchanged"
      ; "mine", "written"
      ; "observer.toml", "written"
      ; "tool", "written"
      ; "workspace", "written"
      ]
      applied;
    Alcotest.(check string)
      "the Skill is the one of the file"
      (skill_md "newer")
      (read second.masc_root "skills/mine/SKILL.md");
    Alcotest.(check string)
      "with the files beside it"
      "usage\n"
      (read second.masc_root "skills/mine/references/usage.md");
    Alcotest.(check bool)
      "and none of the folder it replaced"
      false
      (Sys.file_exists (Filename.concat second.masc_root "skills/mine/notes.md"));
    Alcotest.(check string)
      "the Add-on is the one of the file"
      addon
      (read second.config_root "lane-addons/observer.toml");
    let arrived = ok "repository" (Repo_store.find ~base_path "tool") in
    Alcotest.(check string)
      "the checkout is below this base path"
      (Filename.concat base_path "repos/tool")
      (Repo_store.local_path ~base_path arrived);
    Alcotest.(check bool) "and syncs by itself, as it did" true arrived.auto_sync;
    Alcotest.(check bool)
      "the preset is whole"
      true
      (Masc.Prompt_preset.load ~base_path preset.name = Ok preset);
    Alcotest.(check bool)
      "the chosen approval mode is in force"
      true
      (Masc.Keeper_gate_mode.read ~base_path = Ok Masc.Keeper_gate_mode.Always_allow);
    Alcotest.check
      names
      "the same file again has nothing left to write"
      []
      (plan ()
       |> List.filter_map (fun (row : Plan.row) ->
         match row.standing with
         | Plan.Same -> None
         | Plan.Add | Plan.Change _ | Plan.Refused _ ->
           Some (Bundle.Document_name.to_string row.name))))
;;

(* What the import's saves do when the value they judged is no longer there. *)
let test_the_saves_compare_again () =
  with_place (fun place ->
    let base_path = place.base in
    let config = Masc.Workspace.default_config base_path in
    let module Lane = Masc.Keeper_gate_mode in
    let (_ : Lane.change) =
      ok "lane" (Lane.set config ~actor:"operator" Lane.Manual)
    in
    let lane ~expected mode =
      ok "lane" (Lane.set_if_current config ~actor:"import" ~expected mode)
      |> Option.is_some
    in
    Alcotest.(check bool)
      "a lane in another mode"
      false
      (lane ~expected:Lane.Auto_judge Lane.Always_allow);
    Alcotest.(check bool) "keeps it" true (Lane.read ~base_path = Ok Lane.Manual);
    Alcotest.(check bool)
      "the judged mode is replaced"
      true
      (lane ~expected:Lane.Manual Lane.Always_allow);
    Alcotest.(check bool) "by the new one" true (Lane.read ~base_path = Ok Lane.Always_allow);
    let module Tools = Masc.Keeper_tool_approval_mode in
    let registry = Tools.create () in
    let tools ~expected mode =
      ok
        "tools"
        (Tools.set_if_current
           registry
           ~base_path
           ~actor:"import"
           ~keeper_name:"alpha"
           ~expected
           mode)
      |> Option.is_some
    in
    Alcotest.(check bool) "a Keeper without a row is on auto" true (tools ~expected:Tools.Auto Tools.Yolo);
    Alcotest.(check bool) "and now is not" false (tools ~expected:Tools.Auto Tools.Auto);
    Alcotest.(check bool)
      "its stance stays"
      true
      (Tools.resolve registry ~keeper_name:"alpha" = Tools.Yolo);
    let module Preset = Masc.Prompt_preset in
    ok "preset" (Preset.create ~base_path preset |> Result.map_error Preset.create_error_to_string);
    let other = { preset with description = "from the file" } in
    let replace still = ok "preset" (Preset.replace ~base_path ~still:(fun () -> still) other) in
    Alcotest.(check bool) "a preset that changed" false (replace false);
    Alcotest.(check bool) "stays" true (Preset.load ~base_path preset.name = Ok preset);
    Alcotest.(check bool) "the judged preset is replaced" true (replace true);
    Alcotest.(check bool) "whole" true (Preset.load ~base_path preset.name = Ok other))
;;

let operator : Schedule_domain.actor =
  { id = "operator-there"; kind = Schedule_domain.Human_operator; display_name = None }
;;

(* Both were asked for long ago, so each time in the ledger has passed. *)
let schedule_wake place ~id ~recurrence =
  let created =
    Schedule_service.create
      (Masc.Workspace.default_config place.base)
      ~now:1_000.
      ~runner_tick_sec:1.
      ~schedule_id:id
      ~requested_by:operator
      ~scheduled_by:operator
      ~due_at:2_000.
      ~payload:
        (`Assoc
            [ "kind", `String "masc.keeper_wake"
            ; ( "body"
              , `Assoc
                  [ "keeper_name", `String "alpha"
                  ; "title", `String "Morning"
                  ; "message", `String "Look at the board."
                  ; "urgency", `String "immediate"
                  ] )
            ])
      ~source:Schedule_domain.Operator_request
      ~recurrence
      ()
  in
  match created with
  | Ok (_ : Schedule_domain.schedule_request) -> ()
  | Error error -> Alcotest.fail (Schedule_service.service_error_to_string error)
;;

let test_apply_rows_of_a_keeper () =
  let subscription name : Masc.Lane_addon_subscription.subscription =
    { keeper_name = "alpha"
    ; run_id = "world"
    ; installation_id = name
    ; output_id = "ticks"
    ; wake = false
    }
  in
  let toml ({ keeper_name; run_id; installation_id; output_id; wake } :
             Masc.Lane_addon_subscription.subscription)
    =
    Printf.sprintf
      "[[subscriptions]]\nkeeper_name = %S\nrun_id = %S\ninstallation_id = %S\noutput_id = %S\n\
       wake = %b\n"
      keeper_name
      run_id
      installation_id
      output_id
      wake
  in
  let bundle =
    with_place (fun first ->
      put first.config_root "keepers/alpha.toml" keeper;
      put first.config_root Masc.Lane_addon_subscription.filename (toml (subscription "clock"));
      put first.masc_root "connectors/telegram/bindings.json" {|{"-1005":"alpha"}|};
      schedule_wake first ~id:"daily" ~recurrence:(Schedule_domain.Interval { interval_sec = 3_600 });
      schedule_wake first ~id:"once" ~recurrence:Schedule_domain.One_shot;
      (captured first [ Item.Lane_subscriptions; Item.Channel_bindings; Item.Schedules ]).bundle)
  in
  with_place (fun second ->
    Masc_test_deps.with_workspace second.base (fun () ->
      let config = Masc.Workspace.default_config second.base in
      put second.config_root Masc.Lane_addon_subscription.filename (toml (subscription "here"));
      let plan () = Plan.plan ~config ~bundled_skills:[] bundle in
      let shown item name = if item = Item.Schedules then name else Item.to_string item in
      let words () =
        List.map
          (fun (row : Plan.row) ->
            shown row.item (Bundle.Document_name.to_string row.name), standing_word row)
          (plan ())
        |> List.sort compare
      in
      Alcotest.check
        named
        "a row does not come without its Keeper"
        [ "channel_bindings", "refused"
        ; "daily", "refused"
        ; "lane_subscriptions", "refused"
        ; "once", "refused"
        ]
        (words ());
      put second.config_root "keepers/alpha.toml" keeper;
      Alcotest.check
        named
        "and a single time that has passed does not come"
        [ "channel_bindings", "add"
        ; "daily", "add"
        ; "lane_subscriptions", "add"
        ; "once", "refused"
        ]
        (words ());
      let applied =
        List.map
          (fun (row : Plan.row) ->
            { Apply.item = row.item
            ; name = Bundle.Document_name.to_string row.name
            ; seen = row.seen
            })
          (plan ())
        |> Apply.apply
             ~config
             ~agent:"operator"
             ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
             ~bundled_skills:[]
             bundle
        |> List.map (fun (applied : Apply.applied) ->
          shown applied.chosen.item applied.chosen.name, outcome_word applied)
        |> List.sort compare
      in
      Alcotest.check
        named
        "the rest is written"
        [ "channel_bindings", "written"
        ; "daily", "written"
        ; "lane_subscriptions", "written"
        ; "once", "refused"
        ]
        applied;
      Alcotest.(check (list string))
        "the subscription that was here stays"
        [ "here"; "clock" ]
        (ok "subscriptions" (Masc.Lane_addon_subscription.configured ~config)
         |> List.map (fun (row : Masc.Lane_addon_subscription.subscription) ->
           row.installation_id));
      let add_over replaces =
        ok
          "subscription"
          (Masc.Lane_addon_subscription.add
             ~access:Masc.Lane_addon_sources.Operator_configuration
             ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
             ~config
             ~caller:"operator"
             ~replaces
             { (subscription "clock") with wake = true }
           |> Result.map Option.is_some
           |> Result.map_error Masc.Lane_addon_subscription.error_to_string)
      in
      Alcotest.(check bool)
        "a row that came after the preview is not replaced"
        false
        (add_over None);
      Alcotest.(check bool)
        "nor one that changed since"
        false
        (add_over (Some { (subscription "clock") with wake = true }));
      (match Schedule_store.get_schedule config ~schedule_id:"daily" with
       | None -> Alcotest.fail "the schedule is not in the ledger"
       | Some request ->
         Alcotest.(check bool)
           "it does not run the moment it is saved"
           true
           (request.due_at > Unix.gettimeofday ());
         Alcotest.(check string)
           "it runs as the administrator who brought it"
           "operator"
           request.scheduled_by.id);
      Alcotest.check
        named
        "the same file again has nothing left to write"
        [ "channel_bindings", "same"
        ; "daily", "same"
        ; "lane_subscriptions", "same"
        ; "once", "refused"
        ]
        (words ());
      (match
         Schedule_service.cancel
           config
           ~authority:Schedule_store.Operator_authority
           ~schedule_id:"daily"
           ~cancelled_by:operator
           ~reason:"not on this server"
           ~withdraw_queued_wakes:
             (fun (_ : Schedule_domain.schedule_request) (_ : Schedule_domain.cancellation) -> Ok ())
       with
       | Ok (_ : Schedule_domain.schedule_request) -> ()
       | Error error -> Alcotest.fail (Schedule_service.service_error_to_string error));
      Alcotest.check
        named
        "a schedule that was cancelled here does not come back"
        [ "channel_bindings", "same"
        ; "daily", "refused"
        ; "lane_subscriptions", "same"
        ; "once", "refused"
        ]
        (words ())))
;;

module Secret_store = Masc.Keeper_secret_projection
module Moved_secrets = Server_settings_secrets

let with_key_file path =
  Printf.sprintf
    {|[providers.fixture]
display-name = "Fixture"
protocol = "openai-compatible-http"
endpoint = "https://fixture.invalid/v1"
[providers.fixture.credentials]
type = "file"
path = %S
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "fixture", model = "fixture-model" }]
[runtime.services.fixture.models.fixture-model]
max-context = 1024
tools-support = false
|}
    path
;;

let test_references_require_one_password () =
  with_place (fun place ->
    let config = Masc.Workspace.default_config place.base in
    let references =
      Masc.Settings_secrets.References
        { scope = Every_keeper; text = "[env]\nTOKEN = \"op://vault/item/field\"\n" }
    in
    let secrets = [ references ] in
    let name = Masc.Settings_secrets.name references in
    (match Moved_secrets.plan ~config secrets with
     | [ { standing = Refused reason; _ } ] ->
       Alcotest.(check string)
         "missing configuration"
         "set [one_password] in this server's runtime.toml and restart it before importing references"
         reason
     | _ -> Alcotest.fail "expected an unconfigured reference to be refused");
    (match Moved_secrets.apply ~config ~agent:"operator" secrets [ name ] with
     | [ { outcome = Apply.Refused _; _ } ] -> ()
     | _ -> Alcotest.fail "expected apply to refuse the reference");
    let entries =
      ok "the Keeper can still read its environment"
        (Secret_store.env_entries_for_keeper ~base_path:place.base ~keeper_name:"alpha")
    in
    Alcotest.check named "no reference was installed" [] entries;
    let settings =
      Env_config_secret_refs.[ op_store_name, "/fixture/op"; token_file_store_name, "/fixture/token" ]
    in
    List.iter
      (fun (name, value) ->
        Config_boot_overrides.set_typed name (Config_boot_overrides.String value))
      settings;
    Fun.protect
      ~finally:(fun () -> List.iter (fun (name, _) -> Config_boot_overrides.clear name) settings)
      (fun () ->
        (match Moved_secrets.apply ~config ~agent:"operator" secrets [ name ] with
         | [ { outcome = Apply.Written; _ } ] -> ()
         | _ -> Alcotest.fail "expected the reference to be written");
        (match Moved_secrets.plan ~config secrets with
         | [ { standing = Same; _ } ] -> ()
         | _ -> Alcotest.fail "expected the written reference to be here");
        Alcotest.(check bool)
          "and its Keepers wait for the restart the preview names"
          true
          (Result.is_error
             (Secret_store.env_entries_for_keeper ~base_path:place.base ~keeper_name:"alpha"))))
;;

(* The stores would keep the first two under "alpha", whose owner was not asked
   for. The last one's folder is not one Keeper's. *)
let test_another_spelling_of_a_keeper () =
  with_place (fun place ->
    let config = Masc.Workspace.default_config place.base in
    let secrets =
      Masc.Settings_secrets.
        [ Env { scope = One_keeper "ALPHA"; name = "TOKEN"; value = "fixture" }
        ; Slack_app
            { keeper = "ALPHA"; app_id = "A0FIXTURE"; app_token = "xapp-a"; bot_token = "xoxb-a" }
        ; Env { scope = One_keeper "base"; name = "TOKEN"; value = "fixture" }
        ]
    in
    List.iter
      (fun ({ standing; _ } : Moved_secrets.row) ->
        match standing with
        | Refused (_ : string) -> ()
        | Add | Same -> Alcotest.fail "expected another spelling to be refused")
      (Moved_secrets.plan ~config secrets))
;;

let test_runtime_comes_before_its_key () =
  let bundle, secrets =
    with_place (fun first ->
      let key = Filename.concat first.base "fixture.key" in
      put first.base "fixture.key" "fixture-key\n";
      Unix.chmod key 0o600;
      put first.config_root "runtime.toml" (with_key_file key);
      let found =
        ok
          "read"
          (Moved_secrets.read
             ~config:(Masc.Workspace.default_config first.base)
             [ Masc.Settings_secrets.Provider_keys ])
      in
      (captured first [ Item.Runtime ]).bundle, found.secrets)
  in
  with_place (fun second ->
    Masc_test_deps.with_process_env
      "XDG_CONFIG_HOME"
      (Some (Filename.concat second.base "xdg"))
      (fun () ->
        let config = Masc.Workspace.default_config second.base in
        put second.config_root "runtime.toml" runtime;
        let row () =
          match Plan.plan ~config ~bundled_skills:[] bundle with
          | [ row ] -> row
          | rows -> Alcotest.failf "%d rows for runtime.toml" (List.length rows)
        in
        let missing = [ Plan.Accounts_not_ready [ "fixture", Plan.Key_file ] ] in
        let first = row () in
        Alcotest.(check bool) "the account is named" true (first.notes = missing);
        Alcotest.check
          names
          "the configuration is saved without its key"
          [ "written" ]
          (Apply.apply
             ~config
             ~agent:"operator"
             ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
             ~bundled_skills:[]
             bundle
             [ { Apply.item = first.item
               ; name = Bundle.Document_name.to_string first.name
               ; seen = first.seen
               }
             ]
           |> List.map outcome_word);
        Alcotest.(check bool) "and still says so" true ((row ()).notes = missing);
        Alcotest.(check bool)
          "a save on the settings screen still refuses an account without its key"
          true
          (Result.is_error
             (Runtime_config_commit.validate_config_text
                ~runtime_config_path:(Filename.concat second.config_root "runtime.toml")
                (with_key_file "/fixture/missing.key")));
        (match
           Moved_secrets.apply
             ~config
             ~agent:"operator"
             secrets
             (List.map Masc.Settings_secrets.name secrets)
         with
         | [ { outcome = Apply.Written; _ } ] -> ()
         | _ -> Alcotest.fail "expected the key to be written");
        let last = row () in
        Alcotest.(check string) "the key is where the file says" "same" (standing_word last);
        Alcotest.(check bool) "and nothing is missing" true (last.notes = [])))
;;

let test_runtime_of_another_release () =
  let exported settings =
    with_place (fun first ->
      put first.config_root "runtime.toml" (with_key_file "/fixture/other.key" ^ settings);
      (captured first [ Item.Runtime ]).bundle)
  in
  let older = exported "[bootstrap]\ngone_sec = 0.25\nstartup_stall_sec = 240.0\n" in
  let wrong = exported "[bootstrap]\ngone_sec = 0.25\nstartup_stall_sec = 1.0\n" in
  with_place (fun second ->
    Masc_test_deps.with_process_env
      "XDG_CONFIG_HOME"
      (Some (Filename.concat second.base "xdg"))
      (fun () ->
        let config = Masc.Workspace.default_config second.base in
        put second.config_root "runtime.toml" runtime;
        let row bundle =
          match Plan.plan ~config ~bundled_skills:[] bundle with
          | [ row ] -> row
          | rows -> Alcotest.failf "%d rows for runtime.toml" (List.length rows)
        in
        (match (row wrong).standing with
         | Plan.Refused reason ->
           Alcotest.(check bool)
             "a setting this server has is still refused for its value"
             true
             (String.starts_with ~prefix:"bootstrap.startup_stall_sec: " reason)
         | Plan.Add | Plan.Same | Plan.Change _ -> Alcotest.fail "expected the value to be refused");
        let first = row older in
        Alcotest.(check (list string))
          "the setting this server does not have is named"
          [ "bootstrap.gone_sec" ]
          (List.concat_map
             (function
               | Masc.Settings_arrival.Settings_left_out settings -> settings
               | Masc.Settings_arrival.Next_due _
               | Masc.Settings_arrival.Goals_dropped _
               | Masc.Settings_arrival.Tables_of_this_server _
               | Masc.Settings_arrival.Key_files_of_this_server _ -> [])
             first.changes);
        Alcotest.check
          names
          "and the rest is saved"
          [ "written" ]
          (Apply.apply
             ~config
             ~agent:"operator"
             ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
             ~bundled_skills:[]
             older
             [ { Apply.item = first.item
               ; name = Bundle.Document_name.to_string first.name
               ; seen = first.seen
               }
             ]
           |> List.map outcome_word);
        let saved = read second.config_root "runtime.toml" in
        Alcotest.(check bool)
          "the next start takes the saved file"
          true
          (Keeper_runtime_config.validation_report_is_valid
             (ok "settings" (Keeper_runtime_config.validate_source_text saved)));
        Alcotest.(check bool)
          "with the setting both have"
          true
          (String.ends_with ~suffix:"[bootstrap]\nstartup_stall_sec = 240.0\n" saved);
        Alcotest.(check string)
          "the same file again has nothing left to write"
          "same"
          (standing_word (row older))))
;;

let test_secrets () =
  let set place ~scope ~keeper_name name value =
    ok name (Secret_store.set_env_entry ~base_path:place.base ~keeper_name ~scope ~name ~value)
  in
  let shared = Secret_store.Shared_secret in
  let own = Secret_store.Keeper_secret in
  let bundle, secrets =
    with_place (fun first ->
      let config = Masc.Workspace.default_config first.base in
      let key = Filename.concat first.base "fixture.key" in
      put first.base "fixture.key" "fixture-key\n";
      Unix.chmod key 0o600;
      put first.config_root "keepers/alpha.toml" keeper;
      put first.config_root "runtime.toml" (with_key_file key);
      set first ~scope:shared ~keeper_name:"" "SHARED" "first";
      set first ~scope:shared ~keeper_name:"" "KEPT" "first";
      set first ~scope:own ~keeper_name:"alpha" "OWN" "first";
      set first ~scope:own ~keeper_name:"gone" "OWN" "first";
      ok
        "file"
        (Secret_store.set_file_entry
           ~base_path:first.base
           ~keeper_name:"alpha"
           ~scope:own
           ~container_path:"/run/key"
           ~value:"line\n");
      let found =
        ok
          "read"
          (Moved_secrets.read
             ~config
             Masc.Settings_secrets.[ Keeper_values; Provider_keys ])
      in
      Alcotest.(check (list string))
        "a folder of no Keeper is named and stays"
        [ "gone" ]
        (List.map (fun (left : Moved_secrets.left_out) -> left.name) found.left_out);
      (captured first [ Item.Runtime ]).bundle, found.secrets)
  in
  with_place (fun second ->
    let settings_folder = Filename.concat second.base "xdg" in
    Masc_test_deps.with_process_env "XDG_CONFIG_HOME" (Some settings_folder) (fun () ->
      let config = Masc.Workspace.default_config second.base in
      put second.config_root "runtime.toml" runtime;
      set second ~scope:shared ~keeper_name:"" "KEPT" "second";
      let standings () =
        Moved_secrets.plan ~config secrets
        |> List.map (fun ({ secret; standing } : Moved_secrets.row) ->
          ( Masc.Settings_secrets.name secret
          , match standing with
            | Moved_secrets.Add -> "add"
            | Moved_secrets.Same -> "same"
            | Moved_secrets.Refused (_ : string) -> "refused" ))
        |> List.sort compare
      in
      let expected word =
        [ "alpha: /run/key", word
        ; "alpha: OWN", word
        ; "every Keeper: KEPT", "refused"
        ; "every Keeper: SHARED", word
        ; "provider fixture", word
        ]
      in
      Alcotest.check named "what is here already is not replaced" (expected "add") (standings ());
      let runtime_row () =
        match Plan.plan ~config ~bundled_skills:[] bundle with
        | [ row ] -> row
        | rows -> Alcotest.failf "%d rows for runtime.toml" (List.length rows)
      in
      let without_key = runtime_row () in
      Alcotest.(check string)
        "runtime.toml goes in before the key of its account"
        "change"
        (match without_key.standing with
         | Plan.Refused reason -> reason
         | Plan.Add | Plan.Same | Plan.Change _ -> standing_word without_key);
      Alcotest.(check bool)
        "and names that account"
        true
        (without_key.notes = [ Plan.Accounts_not_ready [ "fixture", Plan.Key_file ] ]);
      Alcotest.(check bool)
        "the key is read from where the import puts it"
        true
        (without_key.changes = [ Masc.Settings_arrival.Key_files_of_this_server [ "fixture" ] ]);
      Alcotest.check
        named
        "the rest is written"
        (List.map
           (fun (name, word) -> name, if String.equal word "add" then "written" else word)
           (expected "add"))
        (Moved_secrets.apply
           ~config
           ~agent:"operator"
           secrets
           (List.map Masc.Settings_secrets.name secrets)
         |> List.map (fun ({ name; outcome } : Moved_secrets.applied) ->
           ( name
           , match outcome with
             | Apply.Written -> "written"
             | Apply.Unchanged -> "unchanged"
             | Apply.Refused (_ : string) -> "refused"
             | Apply.Conflict -> "conflict"
             | Apply.Unconfirmed (_ : string) -> "unconfirmed" ))
         |> List.sort compare);
      Alcotest.check named "and is here now" (expected "same") (standings ());
      Alcotest.(check (list (pair string string)))
        "a Keeper gets them, and the value of this server where both had one"
        [ "KEPT", "second"; "OWN", "first"; "SHARED", "first" ]
        (ok
           "env"
           (Secret_store.env_entries_for_keeper ~base_path:second.base ~keeper_name:"alpha")
         |> List.sort compare);
      let row = runtime_row () in
      Alcotest.(check string)
        "runtime.toml can still be saved"
        "change"
        (match row.standing with
         | Plan.Refused reason -> reason
         | Plan.Add | Plan.Same | Plan.Change _ -> standing_word row);
      Alcotest.(check bool)
        "and reads the key from this server's file"
        true
        (row.changes = [ Masc.Settings_arrival.Key_files_of_this_server [ "fixture" ] ]
         && row.notes = []);
      let apply (row : Plan.row) =
        Apply.apply
          ~config
          ~agent:"operator"
          ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
          ~bundled_skills:[]
          bundle
          [ { Apply.item = row.item
            ; name = Bundle.Document_name.to_string row.name
            ; seen = row.seen
            }
          ]
        |> List.map outcome_word
      in
      let edited = runtime ^ "# edited here\n" in
      put second.config_root "runtime.toml" edited;
      Alcotest.check names "an edit after the preview is left alone" [ "conflict" ] (apply row);
      Alcotest.(check string)
        "with the edit in it"
        edited
        (read second.config_root "runtime.toml");
      Alcotest.check names "runtime.toml is saved" [ "written" ] (apply (runtime_row ()));
      Alcotest.(check string)
        "and the same file again has nothing left to write"
        "same"
        (standing_word (runtime_row ()));
      let token = "fixture-discord-token" in
      put
        second.config_root
        "keepers/persons.toml"
        "[keeper]\ninstructions = \"Work.\"\nowned_by_person = true\n";
      let source_before = Env_config_discord.credential_source () in
      Alcotest.(check (list string))
        "a name the store would trim onto a value that is here, a path likewise, and a person's Keeper"
        [ "refused"; "refused"; "refused"; "written" ]
        (let given =
           Masc.Settings_secrets.
             [ Env { scope = Every_keeper; name = " KEPT"; value = "moved" }
             ; File { scope = One_keeper "alpha"; path = "/run/key "; value = "moved" }
             ; Env { scope = One_keeper "persons"; name = "OWN"; value = "moved" }
             ; Discord_token token
             ]
         in
         Moved_secrets.apply
           ~config
           ~agent:"operator"
           given
           (List.map Masc.Settings_secrets.name given)
         |> List.map (fun ({ name = _; outcome } : Moved_secrets.applied) ->
           match outcome with
           | Apply.Written -> "written"
           | Apply.Unchanged -> "unchanged"
           | Apply.Refused (_ : string) -> "refused"
           | Apply.Conflict -> "conflict"
           | Apply.Unconfirmed (_ : string) -> "unconfirmed"));
      Alcotest.(check (option string))
        "the bot token is on disk"
        (Some token)
        (ok
           "token"
           (Server_connector_credentials.read_discord_bot_token ~base_path:second.base));
      Alcotest.(check bool)
        "and this process does not use it"
        true
        (Env_config_discord.credential_source () = source_before)))
;;

module Workflow = Server_workflow_settings
module Workflow_file = Server_workflow_toml
module Payload = Masc.Schedule_payload_projection

let workflow_preview config file =
  Workflow.preview ~config ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn file
  |> ok "workflow preview"
;;

let workflow_apply config file plan =
  let chosen =
    List.map (fun (row : Plan.row) ->
      { Apply.item = row.item; name = Bundle.Document_name.to_string row.name; seen = row.seen }) plan
  in
  Workflow.apply ~config ~agent:"operator" ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn file chosen
;;

let workflow_file text = Workflow_file.parse text |> ok "read workflow"
let find_row rows item = List.find (fun (row : Plan.row) -> row.item = item) rows

let test_workflow_documents () =
  with_place (fun place ->
    Masc_test_deps.with_workspace place.base (fun () ->
      let config = Masc.Workspace.default_config place.base in
      let author = keeper ^ "# A literal ''' and a backslash \\ stay here.\n" in
      put place.config_root "keepers/alpha.toml" author;
      put place.config_root "groups/lab.toml" group;
      put place.config_root "patches/line.toml" (patch ());
      put place.config_root "lane-subscriptions.toml" {|
[[subscriptions]]
keeper_name = "alpha"
installation_id = "clock"
run_id = "world"
output_id = "ticks"
wake = false
|};
      let exported = Workflow.export ~config ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
          [ Item.Keepers; Item.Groups; Item.Patches; Item.Lane_subscriptions ] |> ok "export workflow" in
      let file = workflow_file exported.toml in
      let rows = workflow_preview config file in
      List.iter (fun item ->
        let row = find_row rows item in
        Alcotest.(check string) "same stored document" "same" (standing_word row))
        [ Item.Keepers; Item.Groups; Item.Patches; Item.Lane_subscriptions ];
      let draft = workflow_file {|version = 1
[[subscriptions]]
keeper_name = "alpha"
installation_id = "clock"
run_id = "world"
output_id = "ticks"
wake = true
|} in
      let plan = workflow_preview config draft in
      let changed = workflow_apply config draft plan in
      Alcotest.(check (list string)) "only the named subscription changed"
        [ "written" ] (List.map outcome_word changed);
      let subscriptions = Masc.Lane_addon_subscription.configured ~config |> ok "subscriptions" in
      (match subscriptions with
       | [sub] -> Alcotest.(check bool) "new output can wake the subscriber" true sub.wake
       | _ -> Alcotest.fail "the old subscription was duplicated or lost");
      Alcotest.(check string) "untouched Keeper" author (read place.config_root "keepers/alpha.toml")))
;;

let schedule_file ?(keeper = "alpha") ?(id = "daily") ?(delivery = "patchbay") () =
  Printf.sprintf "version = 1\n[[schedules]]\nid = %S\nkeeper = %S\ndelivery = %S\n" id keeper delivery
;;

let daily_cable ?(target = "alpha") wake =
  Printf.sprintf {|
[patches]
clock = '''
[patch]
name = "Morning"
enabled = true
[[cables]]
id = "start"
from = "schedule:daily.out.tick"
to = "keeper:%s.in.inbox"
wake = "%s"
when = "any"
'''
|} target wake
;;

let test_workflow_rejects_ambiguous_files () =
  List.iter (fun text ->
    match Workflow_file.parse text with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "invalid workflow admitted")
    [ schedule_file ~delivery:"unknown" ()
    ; schedule_file () ^ "urgnecy = 3\n"
    ; schedule_file () ^ "urgency = 'normal'\n"
    ; schedule_file ~delivery:"queue" () ^ "urgency = 'missing'\n"
    ; schedule_file () ^ "\n[[schedules]]\nid = 'daily'\nkeeper = 'beta'\ndelivery = 'queue'\n"
    ; "version = 1\n[patches]\n'../outside' = 'payload'\n"
    ; "version = 1\n[[subscriptions]]\nkeeper_name = 'alpha'\nwake = 'true'\n"
    ; schedule_file () ^ "recurrence = {kind = 'one_shot'}\n"
    ; schedule_file () ^ "recurrence = {kind = 'interval', interval_sec = 10, extra = true}\n"
    ; schedule_file () ^ "recurrence = {kind = 'daily', hour = 51, minute = 2, timezone = 'UTC'}\n"
    ; schedule_file () ^ "recurrence = {kind = 'interval', interval_sec = '10'}\n"
    ; schedule_file () ^ "[[addon_schedules]]\nid = 'daily'\ninstallation_id = 'quiz'\nrecurrence = {kind = 'interval', interval_sec = 30}\n"
    ; "version = 1\n[[addon_schedules]]\nid='one'\ninstallation_id='quiz'\naction='other'\n"
    ; "version = 2\n[groups]\nfoo='x'\n"
    ; "version = 1\n[[unknown]]\nvalue = 1\n"
    ]
;;

let with_workflow_wake f =
  with_place (fun place ->
    Masc_test_deps.with_workspace place.base (fun () ->
      let config = Masc.Workspace.default_config place.base in
      let registered = Workspace_hooks.schedule_wake_target_registered_fn in
      let previous = Atomic.exchange registered (fun _ name -> Ok (String.equal name "alpha")) in
      Fun.protect ~finally:(fun () -> Atomic.set registered previous) (fun () ->
        put place.config_root "keepers/alpha.toml" keeper;
        let channel =
          Keeper_continuation_channel.slack ~sender_team_id:None ~team_id:(Some "team-1")
            ~channel_id:"channel-1" ~thread_ts:None ~user_id:"user-1" |> ok "reply address"
        in
        let payload = `Assoc [ "kind", `String "masc.keeper_wake"; "body",
          `Assoc [ "keeper_name", `String "alpha"; "title", `String "Morning"
                 ; "message", `String "Read the first record."; "urgency", `String "normal" ] ] in
        let payload = Payload.set_keeper_wake_result_delivery ~payload ~channel:(Some channel)
                      |> ok "route the reply" in
        let now = Unix.gettimeofday () in
        let request = Schedule_service.create config ~now ~runner_tick_sec:1. ~schedule_id:"daily"
            ~requested_by:operator ~scheduled_by:operator ~due_at:(now +. 3_600.) ~payload
            ~source:Schedule_domain.Operator_request
            ~recurrence:(Schedule_domain.Interval { interval_sec = 3_600 }) ()
          |> Result.map_error Schedule_service.service_error_to_string |> ok "create daily" in
        let read_current () =
          match Schedule_store.read_state_result config with
          | Error err -> Alcotest.fail (Schedule_store.read_error_to_string err)
          | Ok state ->
            (match Schedule_store.find_schedule state ~schedule_id:"daily" with
             | None -> Alcotest.fail "no daily schedule"
             | Some d -> d)
        in
        f place config request read_current)))
;;

let grade_table = "[runtime.addon_exact_lanes.observer.grade]\n"

let grade_release =
  "[[patchbay_outputs]]\ninstallation_id = 'observer'\noutput = 'grade'\nrun_id = 'world'\n"
;;

let with_workflow_models f =
  with_place (fun place ->
    Masc_test_deps.with_workspace place.base (fun () ->
      let config = Masc.Workspace.default_config place.base in
      let original =
        runtime ^ "[runtime.services.fixture.models.fixture-model]\nmax-context = 8192\ntools-support = false\n"
        ^ grade_table ^ "enabled = false\nmax_output_tokens = 2000\n"
        ^ "[runtime.addon_exact_lanes.other.read]\nenabled = false\n"
      in
      let save = put place.config_root "runtime.toml" in
      let contents () = read place.config_root "runtime.toml" in
      save original;
      let job output =
        let settings = Runtime_toml.parse_string (contents ())
            |> Result.map_error Runtime_config_file.runtime_parse_errors_to_string |> ok "saved runtime" in
        List.find_opt (fun (j : Runtime_models_edit.job) ->
          String.equal (Runtime_schema.exact_lane_key j.owner) output)
          (Runtime_models_edit.stated_jobs settings)
      in
      let snapshot = Runtime_config_commit.For_testing.snapshot () in
      Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
        (fun () -> f place config contents save job)))
;;

let output_change config file =
  let row = find_row (workflow_preview config file) Item.Runtime in
  match row.standing with
  | Plan.Change { diff } ->
    Alcotest.(check bool) "no account context in the model diff" false
      (String_util.contains_substring diff "fixture-key" || String_util.contains_substring diff "[providers.");
    row
  | Plan.Refused reason -> Alcotest.fail reason
  | Plan.Add | Plan.Same -> Alcotest.fail "expected a change of Add-on model tables"
;;

let expect_model_save config file row =
  match workflow_apply config file [row] with
  | [ (applied : Apply.applied) ] ->
    (match applied.outcome with
     | Apply.Written -> ()
     | Refused why | Unconfirmed why -> Alcotest.fail why
     | Unchanged | Conflict -> Alcotest.fail (outcome_word applied))
  | rows -> Alcotest.failf "expected one model save, got %d" (List.length rows)
;;

let test_workflow_owns_only_output_tables () =
  List.iter (fun other ->
    match Workflow_file.parse ("version = 1\n" ^ other) with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "workflow took a different runtime setting or a repeated job")
    [ "[runtime]\ndefault = 'other'\n"; "[providers.new]\nendpoint = 'elsewhere'\n"
    ; grade_release ^ grade_table ^ "enabled = true\n"; grade_release ^ grade_release
    ; grade_release ^ "unrelated = true\n" ];
  with_workflow_models (fun _ config contents save job ->
    let exported = Workflow.export ~config ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn [Item.Runtime]
        |> ok "export only Add-on model tables" in
    List.iter (fun key -> Alcotest.(check bool) ("private to runtime.toml " ^ key) false
      (String_util.contains_substring exported.toml key)) ["fixture-key"; "[providers."; "runtime.orders"];
    let file = workflow_file exported.toml in
    Alcotest.(check int) "only the two model tables" 2 (List.length file.outputs);
    Alcotest.(check string) "load again" "same" (standing_word (find_row (workflow_preview config file) Item.Runtime));
    let change settings = workflow_file ("version = 1\n" ^ grade_table ^ settings) in
    let bad = change "max_output_tokes = 4000\n" in
    Alcotest.(check string) "the runtime parser rejects a misspelling" "refused"
      (standing_word (find_row (workflow_preview config bad) Item.Runtime));
    let edit = change "enabled = false\nmax_output_tokens = 4000\n" in
    let old = contents () and other = job "other/read" in
    let compared = output_change config edit in
    Alcotest.(check string) "preview preserves the file" old (contents ());
    save (old ^ "\n# concurrent edit\n");
    Alcotest.(check (list string)) "an edit elsewhere invalidates the comparison" ["conflict"]
      (List.map outcome_word (workflow_apply config edit [compared]));
    expect_model_save config edit (output_change config edit);
    Alcotest.(check bool) "the account and its order are untouched" true
      (String.starts_with ~prefix:runtime (contents ()));
    Alcotest.(check bool) "an absent job is not removed" true
      (Option.is_some other && Option.equal Runtime_models_edit.equal_job other (job "other/read"));
    match job "observer/grade" with
    | Some { enabled = false; max_output_tokens = Some 4000; _ } -> ()
    | _ -> Alcotest.fail "off must leave the job in the file")
;;

let install_workflow_quiz (place : place) =
  put place.masc_root "grade.json"
    {|{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"],"additionalProperties":false}|};
  put place.masc_root "package.toml"
    (addon_package ^ Printf.sprintf
      "[world]\nexact_protocol = %d\n[world.exact_outputs.grade]\nschema = 'grade.json'\n"
      Masc.Lane_addon_types.exact_protocol);
  put place.config_root "lane-addons/observer.toml" addon
;;

let test_workflow_personal_output () =
  with_workflow_models (fun place config contents save _job ->
    Masc_test_rbac_fixture.with_fixture ~base_path:place.base ~operator_keepers:["alpha"] @@ fun people ->
    put place.config_root "keepers/alpha.toml" keeper;
    install_workflow_quiz place;
    let before, _ = Workflow.output_options ~config |> ok "operator assignments" in
    Alcotest.(check int) "one output on an active installation" 1 (List.length before.available);
    let original = contents () in
    let edit = workflow_file ("version = 1\n" ^ grade_table ^ "enabled = false\nmax_output_tokens = 3000\n") in
    let compared = output_change config edit in
    let person = "kp-workflow-person" in
    Masc_test_rbac_fixture.create_person_keeper people
      ~owner:people.worker_user_id ~keeper_id:"workflow-person" ~engine_name:person;
    let bind instance_id person =
      let binding =
        let open Masc in
        `Assoc
          [ "instance_id", `String instance_id
          ; "run_id", `String "world"
          ; "observation_seq", `Int 0
          ; "binding", `Assoc [ "sources", `List [] ]
          ; "package", `Assoc [ "state_storage", `String "ephemeral"
                              ; "resources", `Assoc [ "max_reply_bytes", `Int 4096 ] ]
          ; "configuration", Lane_addon_retained_binding.configuration_owner_json
              { id = "observer"; source_path = "observer.toml"; revision = "1" }
          ; "visibility", Lane_addon_visibility.visibility_to_json (Keeper_only person)
          ; "source_access", Lane_addon_sources.access_to_json Lane_addon_sources.Operator_configuration
          ; "lifecycle", Lane_addon_lifecycle.state_to_json Lane_addon_lifecycle.Attached
          ; "execution_authority", `Null
          ; "resource", `Null ]
      in
      Masc.Lane_addon_retained_binding.check_retained_binding binding |> ok "valid private binding";
      Masc.Lane_addon_store.save_binding (Masc.Lane_addon_store.of_config config) ~instance_id binding
        |> ok "retain private binding"
    in
    bind "observer-instance" person;
    let exported = Workflow.export ~config ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn [Item.Runtime]
        |> ok "export only shared jobs" in
    let choices, _ = Workflow.output_options ~config |> ok "shared assignments" in
    Alcotest.(check int) "the draft menu also excludes private outputs" 0 (List.length choices.available);
    Alcotest.(check int) "a known personal owner is not an error" 0 choices.unreadable;
    let remaining = (workflow_file exported.toml).outputs in
    Alcotest.(check (list string)) "only the unrelated assignment is visible" ["other"]
      (List.map (fun (rule : Server_workflow_model_rules.t) -> rule.lane.declaration_id) remaining);
    Alcotest.(check string) "rechecking names is refused" "refused"
      (standing_word (find_row (workflow_preview config edit) Item.Runtime));
    Alcotest.(check (list string)) "the original preview no longer permits a save" ["refused"]
      (List.map outcome_word (workflow_apply config edit [compared]));
    let transfer = workflow_file ("version = 1\n" ^ grade_release) in
    let lock = File_lock_eio.lock_file_path (Patchbay_toml.patches_dir ~config_root:place.config_root) in
    Alcotest.(check bool) "the rack has not been locked" false (Sys.file_exists lock);
    Alcotest.(check (list string)) "private output cannot be released" ["refused"]
      (List.map outcome_word (workflow_apply config transfer [compared]));
    Alcotest.(check bool) "owner refusal precedes the shared patch lock" false (Sys.file_exists lock);
    Alcotest.(check string) "kept the person's model" original (contents ());
    bind "second-observer-instance" "alpha";
    put place.config_root "lane-addons/quiz.toml"
      {|id = "quiz"
run_id = "class"
manifest_path = "../../package.toml"
[binding]
sources = []
|};
    save (original ^ "\n[runtime.addon_exact_lanes.quiz.grade]\nenabled = true\n");
    let options, _ = Workflow.output_options ~config |> ok "omit just the unreadable owner" in
    Alcotest.(check int) "two owners for observer/grade" 1 options.unreadable;
    let select choice = Workflow.draft_output ~config ~patch_id:"test-grader" ~keeper:"alpha"
        ~instructions:"Grade this." choice in
    (match options.available, before.available with
     | [current], [unconfirmed] ->
       Alcotest.(check string) "the other installation still works" "quiz" current.lane.declaration_id;
       ignore (select current |> ok "can use the available output");
       Alcotest.(check bool) "cannot use the ambiguous installation" true
         (Result.is_error (select unconfirmed))
     | _ -> Alcotest.fail "expected only one available installation after the ownership conflict"))
;;

let test_workflow_output_names_and_steps () =
  with_workflow_models (fun _ config contents save _job ->
    save (contents () ^ {|
[runtime.addon_exact_lanes."fixture.v2".author]
enabled = false
steps = [{ service = "fixture", model = "fixture-model" }]
[runtime.addon_exact_lanes."fixture.v2".grade]
|});
    let exported = Workflow.export ~config ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn [Item.Runtime]
        |> ok "export model steps" in
    let file = workflow_file exported.toml in
    let named = List.map (fun (r : Server_workflow_model_rules.t) ->
      r.lane.declaration_id, r.lane.output) file.outputs in
    Alcotest.(check bool) "keep the quoted id and the job using the default order" true
      (List.mem ("fixture.v2", "author") named && List.mem ("fixture.v2", "grade") named);
    let row = find_row (workflow_preview config file) Item.Runtime in
    match row.standing with
    | Plan.Same -> ()
    | Refused reason -> Alcotest.fail reason
    | Change { diff } -> Alcotest.fail diff
    | Add -> Alcotest.fail "exported models do not add new jobs")
;;

let test_workflow_patchbay_output () =
  with_workflow_models (fun place config contents _save job ->
    Masc_test_rbac_fixture.with_fixture ~base_path:place.base ~operator_keepers:["alpha"] @@ fun _people ->
    put place.config_root "keepers/alpha.toml" keeper;
    install_workflow_quiz place;
    let file = workflow_file ("version = 1\n" ^ grade_release) in
    let status file = standing_word (find_row (workflow_preview config file) Item.Runtime) in
    Alcotest.(check string) "no receiver" "refused" (status file);
    let patch ?(host = "alpha") instructions = Printf.sprintf {|
[patch]
name = "Judging"
enabled = true
operator_authority = true
[[walks]]
id = "grader"
keeper = %S
tools = []
instructions = %S
[[cables]]
id = "grade"
from = "addon:world/observer.out.exact:grade"
to = "walk:grader.in.run"
wake = "now"
when = "any"
|} host instructions in
    let wire = put place.config_root "patches/judging.toml" in
    let old = contents () in
    put place.config_root "keepers/retired.toml" keeper;
    let outputs, hosts = Workflow.output_options ~config |> ok "available hosts and requests" in
    Alcotest.(check (list string)) "registered hosts only" ["alpha"] hosts;
    let choice = match outputs.available with
      | [choice] -> choice
      | _ -> Alcotest.fail "only the installed output should be offered" in
    Alcotest.(check bool) "the operator sees that this model is off" false choice.enabled;
    let instructions = "Grade honestly.\nQuote \"rules\" and ''' intact." in
    let compose ?(keeper = "alpha") ?(instructions = instructions) row =
      Workflow.draft_output ~config ~patch_id:"judging" ~keeper ~instructions row in
    List.iter (fun edit ->
      Alcotest.(check bool) "a stale or incomplete selection cannot become a draft" true (Result.is_error edit))
      [ compose ~keeper:"retired" choice; compose ~instructions:" " choice
      ; compose { choice with run_id = "elsewhere" }; compose { choice with enabled = true } ];
    let together = workflow_file (compose choice |> ok "compose the handoff") in
    Alcotest.(check string) "draft leaves the model in place" old (contents ());
    Alcotest.(check bool) "draft never writes the patch" false
      (Sys.file_exists (Filename.concat place.config_root "patches/judging.toml"));
    (match Bundle.find_section together.documents Item.Patches with
     | Some { documents = [doc]; _ } ->
       let saved = Workflow_file.read_patch doc |> ok "editable patch" in
       (match saved.walks with
        | [walk] ->
          Alcotest.(check string) "instructions as typed" instructions walk.instructions;
          Alcotest.(check bool) "no tools, sites, or memories" true
            (walk.tools = [] && walk.sites = [] && walk.memory = Memory_none);
          Alcotest.(check bool) "operator authority is explicit" true (Patchbay_toml.has_operator_authority saved)
        | _ -> Alcotest.fail "one walk")
     | _ -> Alcotest.fail "one patch");
    let proposed = output_change config together in
    Alcotest.(check (list string)) "the model table stays if the proposed patch was not saved" ["refused"]
      (List.map outcome_word (workflow_apply config together [proposed]));
    Alcotest.(check string) "partial selection kept the model" old (contents ());
    let both = workflow_apply config together (List.rev (workflow_preview config together)) in
    (match both with
     | [ (p : Apply.applied); (m : Apply.applied) ] ->
       Alcotest.(check bool) "the patch was committed before releasing the output" true
         (p.chosen.item = Item.Patches && m.chosen.item = Item.Runtime)
     | _ -> Alcotest.fail "the combined handoff needs two receipts");
    List.iter (fun (row : Apply.applied) ->
      match row.outcome with
      | Written -> ()
      | Refused detail | Unconfirmed detail -> Alcotest.fail detail
      | Conflict | Unchanged -> Alcotest.fail (outcome_word row)) both;
    Alcotest.(check bool) "releasing an output takes effect with a new patch" true
      (Option.is_none (job "observer/grade"));
    let remaining, _ = Workflow.output_options ~config |> ok "assigned after the handoff" in
    Alcotest.(check int) "no model left to release" 0 (List.length remaining.available);
    let restore = workflow_file ("version = 1\n" ^ grade_table ^ "enabled = false\n") in
    expect_model_save config restore (output_change config restore);
    let restored = contents () in
    Alcotest.(check bool) "never reuse an existing patch id" true (Result.is_error (compose choice));
    wire (patch ~host:"retired" "Review.");
    Alcotest.(check string) "a wire to an unregistered host cannot take over" "refused" (status file);
    wire (patch "Review.");
    let compared = output_change config file in
    wire (patch "Grade.");
    Alcotest.(check (list string)) "a different walk needs a fresh comparison" ["conflict"]
      (List.map outcome_word (workflow_apply config file [compared]));
    Alcotest.(check string) "a stale handoff did not touch the runtime" restored (contents ());
    expect_model_save config file (output_change config file);
    Alcotest.(check bool) "only the exact model table is removed" true
      (Option.is_none (job "observer/grade") && Option.is_some (job "other/read"));
    let off = workflow_file "version = 1\n[patches]\njudging = '''\n[patch]\nname = 'Off'\nenabled = false\n'''\n" in
    let edited_patch () = find_row (workflow_preview config off) Item.Patches in
    Alcotest.(check string) "cannot drop the last receiver" "refused" (standing_word (edited_patch ()));
    expect_model_save config restore (output_change config restore);
    let retire = edited_patch () in
    Alcotest.(check string) "with the output explicitly off the cable can be retired" "change"
      (standing_word retire);
    let model fields = workflow_file ("version = 1\n" ^ grade_table ^ fields) in
    let on = model "enabled = true\n" in
    let assign = output_change config on in
    let prior = contents () and cable () = read place.config_root "patches/judging.toml" in
    let before = cable () in
    (* A new package takes this output exclusively. An old model table
       still exists on disk, but can no longer replace its receiver. *)
    put place.masc_root "package.toml"
      (addon_package ^ Printf.sprintf
        "[world]\nexact_protocol = %d\n[world.exact_outputs.grade]\nschema = 'grade.json'\nroute = 'patch'\n\
         [world.exact_outputs.explain]\nschema = 'grade.json'\n"
        Masc.Lane_addon_types.exact_protocol);
    let refuse assignment =
      match (find_row (workflow_preview config assignment) Item.Runtime).standing with
      | Plan.Refused _ -> ()
      | Add | Change _ | Same -> Alcotest.fail "the package only accepts a walk for this output" in
    List.iter refuse [on; restore; model ""];
    let rejected file row =
      match workflow_apply config file [row] with
      | [applied] ->
        (match applied.outcome with
         | Apply.Refused _ -> ()
         | Written | Unchanged | Conflict | Unconfirmed _ ->
           Alcotest.fail ("expected the package to refuse the old preview, got " ^ outcome_word applied))
      | [] | _ :: _ :: _ -> Alcotest.fail "expected one receipt for the old preview" in
    rejected on assign;
    Alcotest.(check bool) "the old disabled model was not enabled" true
      (String.equal prior (contents ()) &&
       Option.fold ~none:false ~some:(fun (j : Runtime_models_edit.job) -> not j.enabled)
         (job "observer/grade"));
    (match (edited_patch ()).standing with
     | Plan.Refused _ -> ()
     | Add | Change _ | Same -> Alcotest.fail "a stale model table cannot replace the last walk");
    rejected off retire;
    Alcotest.(check string) "the last receiving patch was left in place" before (cable ());
    let recover = Workflow.draft_output ~config ~patch_id:"recover" ~keeper:"alpha"
        ~instructions:"Review." in
    Alcotest.(check bool) "a change in the package route invalidates an earlier choice" true
      (Result.is_error (recover choice));
    let options, _ = Workflow.output_options ~config |> ok "read the package route again" in
    let blocked = match options.available with
      | [selected] -> selected
      | _ -> Alcotest.fail "the conflict must be available for repair" in
    Alcotest.(check bool) "a disabled model is still a conflict on this route" true
      (blocked.patch_only && not blocked.enabled);
    let recover = recover blocked |> ok "draft a handoff for a conflicting table" in
    ignore (output_change config (workflow_file recover));
    expect_model_save config file (output_change config file);
    Alcotest.(check bool) "the working walk can take over from a conflicting table" true
      (Option.is_none (job "observer/grade"));
    List.iter refuse [on; restore; model ""];
    let sibling = workflow_file "version = 1\n[runtime.addon_exact_lanes.observer.explain]\n" in
    expect_model_save config sibling (output_change config sibling);
    Alcotest.(check bool) "a different output of the same package can still use a model" true
      (Option.is_some (job "observer/explain") && Option.is_none (job "observer/grade"));
    let after, _ = Workflow.output_options ~config |> ok "assignment on the other output" in
    Alcotest.(check (list (pair string bool))) "the route belongs to one output" [("explain", false)]
      (List.map (fun (row : Server_workflow_outputs.choice) -> row.lane.output, row.patch_only) after.available);
    put place.config_root "patches/other-judge.toml" (patch "Review the answer.");
    (match (edited_patch ()).standing with
     | Plan.Change _ -> ()
     | Refused reason -> Alcotest.fail reason
     | Add | Same -> Alcotest.fail "a second walk lets the operator retire the first"))
;;

let test_workflow_retime_wake () =
  with_workflow_wake (fun _place config before read_current ->
    let file = workflow_file
        (schedule_file ~delivery:"queue" () ^
         "recurrence = {kind = 'interval', interval_sec = 7200}\n") in
    let first = workflow_preview config file in
    let old = read_current () in
    Alcotest.(check bool) "a preview holds the timing" true
      (old.due_at = before.due_at && old.schedule_instance_id = before.schedule_instance_id);
    let started = Unix.gettimeofday () in
    let result = workflow_apply config file first in
    let ended = Unix.gettimeofday () in
    Alcotest.(check (list string)) "one edited wake" ["written"] (List.map outcome_word result);
    let after = read_current () in
    Alcotest.(check bool) "one new interval after the save" true
      (after.due_at >= started +. 7200. && after.due_at <= ended +. 7200.
       && after.recurrence = Schedule_domain.Interval { interval_sec = 7200 });
    Alcotest.(check bool) "no routing or payload change" true (before.payload = after.payload);
    let unchanged = workflow_apply config file (workflow_preview config file) in
    Alcotest.(check (list string)) "reapplying leaves the next run where it is" ["unchanged"]
      (List.map outcome_word unchanged);
    Alcotest.(check bool) "instance still current" true
      ((read_current ()).schedule_instance_id = after.schedule_instance_id);
    let handoff = workflow_file (schedule_file () ^
       "recurrence = {kind = 'cron', expression = '30 8 * * 1', timezone = 'UTC'}\n" ^
       daily_cable "now") in
    let scheduled = workflow_apply config handoff (workflow_preview config handoff) in
    Alcotest.(check (list string)) "one edit installs both changes" ["written";"written"]
      (List.map outcome_word scheduled);
    let changed = read_current () in
    Alcotest.(check bool) "the recurring wake has the new rule and delivery" true
      (changed.recurrence = Schedule_domain.Cron { expression = "30 8 * * 1"; timezone = "UTC" }
       && Payload.route_of_payload (Schedule_domain.payload_to_yojson changed.payload)
          = Ok Payload.Patchbay_route))
;;

let test_workflow_keeps_the_pending_occurrence () =
  with_workflow_wake (fun _place config before read_current ->
    let file = workflow_file (schedule_file ~delivery:"queue" () ^
        "recurrence = {kind = 'interval', interval_sec = 7200}\n") in
    let compared = workflow_preview config file in
    let store label result =
      result |> Result.map_error Schedule_store.store_error_to_string |> ok label in
    let now = before.due_at in
    ignore (store "a tick falls due"
      (Schedule_store.refresh_due config ~now ~retention_days:Schedule_store.terminal_schedule_retention_days));
    Alcotest.(check string) "a fresh comparison points out the pending tick" "refused"
      (standing_word (find_row (workflow_preview config file) Item.Schedules));
    Alcotest.(check (list string)) "an earlier comparison cannot skip the waiting occurrence" ["refused"]
      (List.map outcome_word (workflow_apply config file compared));
    let candidate = read_current () in
    Alcotest.(check bool) "still waiting under the same registration" true
      (candidate.status = Schedule_domain.Due && candidate.schedule_instance_id = before.schedule_instance_id);
    let first = store "start" (Schedule_store.start_due_candidate config ~now ~candidate) in
    let next = store "accept" (Schedule_store.accept_running config ~now ~attempt:first.attempt ()) in
    Alcotest.(check (list string)) "a different upcoming occurrence requires a new comparison" ["conflict"]
      (List.map outcome_word (workflow_apply config file compared));
    Alcotest.(check bool) "the new occurrence survived the stale request" true
      ((read_current ()).due_at = next.due_at && next.due_at > now);
    Alcotest.(check (list string)) "once delivery finishes an operator can change the clock" ["written"]
      (List.map outcome_word (workflow_apply config file (workflow_preview config file))))
;;

let test_workflow_retime_existing_patchbay () =
  let cable ~id ~source =
    Printf.sprintf {|
[[cables]]
id = %S
from = %S
to = "keeper:alpha.in.inbox"
wake = "now"
when = "any"
|} id source
  in
  let direct = "[patch]\nname = 'Morning'\nenabled = true\n"
    ^ cable ~id:"primary" ~source:"schedule:daily.out.tick" in
  let check label wiring =
    with_workflow_wake (fun place config _before read_current ->
      let install source =
        ignore (Patchbay_toml.parse_stored ~id:"clock" source
                |> Result.map_error Patchbay_toml.parse_error_to_string |> ok label);
        put place.config_root "patches/clock.toml" source
      in
      let schedule = workflow_file (schedule_file ()) in
      let retime = workflow_file (schedule_file () ^
          "recurrence = {kind = 'interval', interval_sec = 7200}\n") in
      install wiring;
      Alcotest.(check string) (label ^ " still prevents a new handoff") "refused"
        (standing_word (find_row (workflow_preview config retime) Item.Schedules));
      install direct;
      Alcotest.(check (list string)) "connect the direct cable first" ["written"]
        (List.map outcome_word (workflow_apply config schedule (workflow_preview config schedule)));
      (* The rack may add conditions or more cables once the route is live. *)
      install wiring;
      let before = read_current () in
      let plan = workflow_preview config retime in
      Alcotest.(check string) (label ^ " allows a clock-only edit") "change"
        (standing_word (find_row plan Item.Schedules));
      Alcotest.(check (list string)) "write the new interval" ["written"]
        (List.map outcome_word (workflow_apply config retime plan));
      let changed = read_current () in
      Alcotest.(check bool) "keep the route and the reply while changing only the clock" true
        (changed.payload = before.payload
         && changed.recurrence = Schedule_domain.Interval { interval_sec = 7200 }
         && Payload.route_of_payload (Schedule_domain.payload_to_yojson changed.payload)
            = Ok Payload.Patchbay_route);
      Alcotest.(check string) "rack preserved" wiring (read place.config_root "patches/clock.toml"))
  in
  check "a gate" (direct ^ "gate = 'approval_clear'\n");
  check "two cables" (direct ^ cable ~id:"also" ~source:"schedule:daily.out.all")
;;

let test_workflow_retime_action () =
  with_workflow_wake (fun _place config keeper read_current ->
    let payload = `Assoc [
      "kind", `String Schedule_supported_kinds.lane_act;
      "body", `Assoc ["installation_id", `String "quiz";
                     "action", `Assoc ["kind", `String "compose"; "questions", `Int 5]]] in
    let now = Unix.gettimeofday () in
    let create id recurrence =
      Schedule_service.create config ~now ~runner_tick_sec:1. ~schedule_id:id
        ~requested_by:operator ~scheduled_by:operator ~due_at:(now +. 3600.) ~payload
        ~source:Schedule_domain.Operator_request ~recurrence ()
      |> Result.map_error Schedule_service.service_error_to_string |> ok "create a direct action"
    in
    let original = create "quiz-morning" (Schedule_domain.Interval { interval_sec = 3600 }) in
    ignore (create "quiz-once" Schedule_domain.One_shot);
    let backup =
      Workflow.export ~config ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn [Item.Schedules]
      |> ok "export schedules"
    in
    let exported = workflow_file backup.toml in
    Alcotest.(check bool) "only the action's clock, only for recurring actions" true
      (exported.actions = [{ schedule_id = "quiz-morning"; installation_id = "quiz";
                             rule = original.recurrence }]);
    let draft ?(target = "quiz") id hour = workflow_file (Printf.sprintf
      "version = 1\n[[addon_schedules]]\nid = %S\ninstallation_id = %S\n\
       recurrence = { kind = 'daily', hour = %d, minute = 30, timezone = 'UTC' }\n"
      id target hour) in
    List.iter (fun file ->
      Alcotest.(check string) "only the original direct action can be retimed" "refused"
        (standing_word (find_row (workflow_preview config file) Item.Schedules)))
      [ draft ~target:"other" "quiz-morning" 9; draft "quiz-once" 9; draft "daily" 9 ];
    let file = draft "quiz-morning" 9 in
    let first = workflow_preview config file in
    let later = draft "quiz-morning" 11 in
    let other = workflow_preview config later in
    let saved = workflow_apply config file first in
    Alcotest.(check (list string)) "retime the direct action" ["written"] (List.map outcome_word saved);
    Alcotest.(check (list string)) "the earlier comparison is stale" ["conflict"]
      (List.map outcome_word (workflow_apply config later other));
    let state = Schedule_store.read_state_result config
        |> Result.map_error Schedule_store.read_error_to_string |> ok "read after save" in
    let changed =
      match Schedule_store.find_schedule state ~schedule_id:"quiz-morning" with
      | Some request -> request
      | None -> Alcotest.fail "the action is missing after the edit"
    in
    Alcotest.(check bool) "unchanged action and actors" true
      (changed.payload = original.payload && changed.requested_by = original.requested_by
       && changed.scheduled_by = original.scheduled_by && changed.requested_at = original.requested_at);
    Alcotest.(check bool) "the stored local clock" true
      (changed.recurrence = Schedule_domain.Daily { hour = 9; minute = 30; second = 0; timezone = "UTC" });
    Alcotest.(check bool) "the Keeper schedule was not touched" true
      (keeper.schedule_instance_id = (read_current ()).schedule_instance_id);
    let later_plan = workflow_preview config later in
    ignore (Schedule_store.refresh_due config ~now:changed.due_at
              ~retention_days:Schedule_store.terminal_schedule_retention_days
            |> Result.map_error Schedule_store.store_error_to_string |> ok "the action becomes due");
    Alcotest.(check (list string)) "a waiting action also keeps its occurrence" ["refused"]
      (List.map outcome_word (workflow_apply config later later_plan)))
;;

let test_workflow_draft () =
  with_workflow_wake (fun place config before read_current ->
    let keeper_caller = Masc.Keeper_access.Operator_keeper_turn in
    schedule_wake place ~id:"reports.0800" ~recurrence:(Schedule_domain.Interval { interval_sec = 3600 });
    let exported = Workflow.export ~config ~keeper_caller [Item.Schedules] |> ok "current choices" in
    let receipts =
      List.filter_map (fun (c : Server_workflow_schedules.choice) ->
        if c.has_reply then Some c.schedule.id else None) exported.choices
    in
    Alcotest.(check (list string)) "the composer knows only which schedule needs a reply" ["daily"] receipts;
    let draft ?(id = "office") ?(wake = Patchbay_first_class.Wake_now) targets =
      Workflow.draft ~config ~keeper_caller ~patch_id:id ~wake targets in
    let daily = "daily", "alpha" and report = "reports.0800", "alpha" in
    let refuses label result =
      match result with Error _ -> () | Ok _ -> Alcotest.fail label
    in
    refuses "an empty draft" (draft []);
    refuses "an invalid id" (draft ~id:"../outside" [daily]);
    refuses "the wrong Keeper" (draft ["daily", "beta"]);
    refuses "repeat" (draft [daily; daily]);
    refuses "carry would lose the return route" (draft ~wake:Wake_carry [daily]);
    ignore (draft ~wake:Wake_carry [report] |> ok "carry without a reply");
    let source = draft ~wake:Wake_at_tick [daily; report] |> ok "make a draft" in
    let file = workflow_file source in
    let plan = workflow_preview config file in
    Alcotest.(check (list string)) "one patch for both schedules" ["add";"change";"change"]
      (List.map standing_word plan);
    Alcotest.(check string) "a draft writes nothing" before.schedule_instance_id
      (read_current ()).schedule_instance_id;
    let patch = find_row plan Item.Patches in
    Alcotest.(check (list string)) "the patch can be saved separately" ["written"]
      (List.map outcome_word (workflow_apply config file [patch]));
    refuses "new patch never overwrites existing one" (draft [daily]);
    refuses "new patch never shadows another cable" (draft ~id:"other" [daily]);
    let routes = List.filter (fun (r : Plan.row) -> r.item = Item.Schedules) plan in
    Alcotest.(check (list string)) "both routes now use their own actual tick" ["written";"written"]
      (List.map outcome_word (workflow_apply config file routes));
    refuses "a saved route is no longer offered" (draft ~id:"another" [daily]))
;;

let test_workflow_rechecks_saved_cable () =
  with_workflow_wake (fun place config before read_current ->
    let text = schedule_file () ^ daily_cable "now" in
    let file = workflow_file text in
    let row = find_row (workflow_preview config file) Item.Schedules in
    let revision =
      workflow_file (schedule_file () ^ daily_cable "at_tick") in
    let other_patch = find_row (workflow_preview config revision) Item.Patches in
    Alcotest.(check (list string)) "a second editor chose to batch" ["written"]
      (List.map outcome_word (workflow_apply config revision [other_patch]));
    Alcotest.(check (list string)) "the changed wake needs its own comparison" ["conflict"]
      (List.map outcome_word (workflow_apply config file [row]));
    Alcotest.(check string) "no stale change" before.schedule_instance_id
      (read_current ()).schedule_instance_id;
    put place.config_root "patches/all.toml" {|
[patch]
name = "All events"
enabled = true
[[cables]]
id = "all"
from = "schedule:daily.out.all"
to = "keeper:alpha.in.inbox"
wake = "now"
when = "any"
|};
    match (find_row (workflow_preview config file) Item.Schedules).standing with
    | Plan.Refused _ -> ()
    | Plan.Same | Plan.Change _ | Plan.Add -> Alcotest.fail "the second active path was missed")
;;

let test_workflow_checks_the_whole_patch () =
  with_workflow_wake (fun _place config _before _read_current ->
    let source from_jack = Printf.sprintf {|
[patch]
name = "Morning"
enabled = true
[[utilities]]
id = "sort"
kind = "switch"
branches = ["inbox=any"]
[[cables]]
id = "into-switch"
from = %S
to = "utility:sort.in.trigger"
wake = "now"
when = "any"
|} from_jack in
    let behind = {|
[[cables]]
id = "other-side"
from = "utility:sort.out.branch:inbox"
to = "keeper:alpha.in.inbox"
wake = "now"
when = "any"
|} in
    let direct = {|
[[cables]]
id = "direct"
from = "schedule:daily.out.tick"
to = "keeper:alpha.in.inbox"
wake = "now"
when = "any"
|} in
    let edit body = workflow_file ("version = 1\n[patches]\nclock = '''\n" ^ body ^ "'''\n") in
    let schedule = workflow_file (schedule_file ()) in
    let judge file item =
      let row = find_row (workflow_preview config file) item in
      standing_word row
    in
    (* A tick into a Switch invalidates the whole patch, even alongside a
       direct cable. A different event can use that Switch in the same patch. *)
    let invalid = edit (source "schedule:daily.out.tick" ^ behind ^ direct) in
    Alcotest.(check string) "cannot wire the schedule into a Switch"
      "refused" (judge invalid Item.Patches);
    let source = source "domain:verifier.out.all" in
    let install = edit (source ^ behind ^ direct) in
    let apply file =
      let rows = workflow_preview config file in
      List.iter (fun (row : Plan.row) ->
        match row.standing with
        | Plan.Refused reason -> Alcotest.fail reason
        | Plan.Add | Plan.Change _ | Plan.Same -> ()) rows;
      workflow_apply config file rows
    in
    Alcotest.(check (list string)) "install the validated patch" ["written"]
      (List.map outcome_word (apply install));
    let saved = apply schedule in
    Alcotest.(check (list string)) "the direct cable takes the tick" ["written"] (List.map outcome_word saved);
    let only_downstream = edit (source ^ direct) in
    Alcotest.(check string) "removing just the downstream cable retains the direct path"
      "change" (judge only_downstream Item.Patches);
    let result = apply only_downstream in
    Alcotest.(check (list string)) "the saved route is still live" ["written"] (List.map outcome_word result);
    Alcotest.(check string) "a Switch reaching the same Keeper cannot replace the schedule cable"
      "refused" (judge (edit (source ^ behind)) Item.Patches))
;;

let test_workflow_preserves_a_live_path () =
  with_workflow_wake (fun place config before read_current ->
    let apply file = workflow_apply config file (workflow_preview config file) in
    let outcomes label expected rows =
      Alcotest.(check (list string)) label expected (List.map outcome_word rows)
    in
    let route label wanted =
      let current = read_current () in
      let value = Schedule_domain.payload_to_yojson current.payload in
      Alcotest.(check bool) label true (Payload.route_of_payload value = Ok wanted)
    in
    let file = workflow_file (schedule_file () ^ daily_cable "now") in
    let first = workflow_preview config file in
    let priority = workflow_file (schedule_file ~delivery:"queue" () ^ "urgency = 'low'\n") in
    outcomes "another editor changes the queue" ["written"] (apply priority);
    outcomes "a stale forward change only adds a cable" ["written"; "conflict"]
      (workflow_apply config file first);
    route "still sent to the queue" Payload.Queue_route;
    outcomes "fresh handoff" ["unchanged"; "written"] (apply file);
    let returning = schedule_file ~delivery:"queue" () in
    let disconnect = "\n[patches]\nclock = '''\n[patch]\nname = \"Morning\"\nenabled = false\n'''\n" in
    let rollback = workflow_file (returning ^ disconnect) in
    let plan = workflow_preview config rollback in
    let patch = find_row plan Item.Patches in
    let order = Workflow.in_save_order rollback plan in
    Alcotest.(check (list string)) "preview shows the return before disconnection"
      ["queue_wakes"; "patches"] (List.map fst order);
    Alcotest.(check string) "both changes can be saved together" "change" (standing_word patch);
    let loose = workflow_file ("version = 1\n" ^ disconnect) in
    Alcotest.(check string) "a patch alone would strand the schedule" "refused"
      (standing_word (find_row (workflow_preview config loose) Item.Patches));
    outcomes "unselecting the return also protects the cable" ["refused"]
      (workflow_apply config rollback [patch]);
    outcomes "the other editor returns" ["written"] (apply (workflow_file returning));
    outcomes "the other editor hands it back" ["written"] (apply (workflow_file (schedule_file ())));
    outcomes "stale return protects the cable even when both were selected" ["conflict"; "refused"]
      (workflow_apply config rollback plan);
    route "the new registration still uses Patchbay" Payload.Patchbay_route;
    let held = read place.config_root "patches/clock.toml" in
    let cable = Patchbay_toml.parse_stored ~id:"clock" held
        |> Result.map_error Patchbay_toml.parse_error_to_string |> ok "preserved patch" in
    Alcotest.(check bool) "still has its active cable" true (cable.enabled && cable.cables <> []);
    let compared = workflow_preview config rollback in
    let reversed = List.rev_map snd (Workflow.in_save_order rollback compared) in
    let applied = workflow_apply config rollback reversed in
    outcomes "return first, then disconnect" ["written"; "written"] applied;
    Alcotest.(check bool) "the write follows the preview even if the caller sends the patch first" true
      (List.map (fun (a : Apply.applied) -> a.chosen.item) applied = [Item.Schedules; Item.Patches]);
    route "can go back" Payload.Queue_route;
    Alcotest.(check bool) "the request time is not the edit time" true
      (before.requested_at = (read_current ()).requested_at))
;;

let test_workflow_change_delivery () =
  with_workflow_wake (fun place config before read_current ->
    schedule_wake place ~id:"once" ~recurrence:Schedule_domain.One_shot;
    let rows text = workflow_preview config (workflow_file text) in
    let original = Workflow.export ~config ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
        [ Item.Schedules ] |> ok "export schedule routing" in
    let exported = workflow_file original.toml in
    Alcotest.(check bool) "only the recurring wake with its queue priority" true
      (exported.schedules =
        [{ id = "daily"; keeper = "alpha"; delivery = Workflow_file.Queue (Some Keeper_wake_normal)
         ; recurrence = Some before.recurrence }]);
    List.iter (fun text ->
      match (find_row (rows text) Item.Schedules).standing with
      | Plan.Refused _ -> ()
      | Plan.Same | Plan.Change _ | Plan.Add -> Alcotest.fail "unsafe change offered")
      [ schedule_file ()
      ; schedule_file () ^ daily_cable "carry"
      ; schedule_file ~id:"once" ()
      ; schedule_file ~keeper:"beta" () ^ daily_cable ~target:"beta" "now"
      ; schedule_file () ^ daily_cable ~target:"beta" "now" ];
    let file = workflow_file (schedule_file () ^ daily_cable "now") in
    let plan = workflow_preview config file in
    let route = find_row plan Item.Schedules in
    (match route.standing with
     | Plan.Change _ -> ()
     | Plan.Refused why -> Alcotest.fail why
     | Plan.Same | Plan.Add -> Alcotest.fail "no proposed delivery change");
    let skipped = workflow_apply config file [route] in
    (match skipped with
     | [{outcome = Apply.Refused _; _}] -> ()
     | _ -> Alcotest.fail "an unselected patch was treated as stored");
    Alcotest.(check string) "preview and rejected handoff left the queue intact"
      before.schedule_instance_id (read_current ()).schedule_instance_id;
    let saved = workflow_apply config file plan in
    Alcotest.(check (list string)) "saved patch and then changed delivery"
      ["written"; "written"] (List.map outcome_word saved);
    let after = read_current () in
    Alcotest.(check bool) "one new registration, same timing and actors" true
      (before.schedule_instance_id <> after.schedule_instance_id
       && before.due_at = after.due_at && before.recurrence = after.recurrence
       && before.requested_by = after.requested_by && before.scheduled_by = after.scheduled_by);
    let value request = Schedule_domain.payload_to_yojson request.Schedule_domain.payload in
    let field r k = value r |> Yojson.Safe.Util.member "body" |> Yojson.Safe.Util.member k in
    List.iter (fun k -> Alcotest.(check bool) ("preserved " ^ k) true (field before k = field after k))
      ["title";"message";"result_delivery";"keeper_name"];
    Alcotest.(check bool) "the schedule dispatches through its cable" true
      (Payload.route_of_payload (value after) = Ok Payload.Patchbay_route && field after "urgency" = `Null);
    let module Kept = Masc.Patchbay_kept_sources in
    (match Kept.schedule_tick ~config ~now:after.due_at ~due_at:after.due_at
        ~schedule_id:after.schedule_id ~occurrence_id:"first-brief" ~keeper_name:"alpha"
        ~message:"Read the first record." ~needs_reply:true with
     | Ok (Kept.Scheduler_wakes { wake_at; settle = _ }) ->
       Alcotest.(check (float 0.)) "the scheduler can deliver and keep the reply" after.due_at wake_at
     | Ok (Kept.Tick_only _) -> Alcotest.fail "a patch row cannot carry the reply"
     | Error why -> Alcotest.fail (Kept.schedule_tick_refusal_to_string why));
    let unchanged = workflow_apply config file (workflow_preview config file) in
    Alcotest.(check (list string)) "applying twice does not reschedule" ["unchanged";"unchanged"]
      (List.map outcome_word unchanged);
    let restore = workflow_preview config exported in
    Alcotest.(check (list string)) "restore queue" ["written"]
      (List.map outcome_word (workflow_apply config exported restore));
    Alcotest.(check bool) "back to queue" true (Payload.route_of_payload (value (read_current ())) = Ok Payload.Queue_route);
    Alcotest.(check bool) "back to the original priority" true
      (field before "urgency" = field (read_current ()) "urgency");
    Alcotest.(check (list string)) "even an A to B to A invalidates the old comparison" ["conflict"]
      (List.map outcome_word (workflow_apply config file [route])))
;;

let () =
  Alcotest.run
    "Server_settings_transfer"
    [ ( "workflow TOML"
      , [ Alcotest.test_case "documents and a subscription" `Quick test_workflow_documents
        ; Alcotest.test_case "reject ambiguous inputs" `Quick test_workflow_rejects_ambiguous_files
        ; Alcotest.test_case "a named Add-on model keeps other accounts and jobs" `Quick test_workflow_owns_only_output_tables
        ; Alcotest.test_case "a saved personal binding fences exports and a pending write" `Quick test_workflow_personal_output
        ; Alcotest.test_case "preserve a quoted installation, model steps, and a default job" `Quick test_workflow_output_names_and_steps
        ; Alcotest.test_case "hand off an exact output only to a saved walk" `Quick test_workflow_patchbay_output
        ; Alcotest.test_case "retime a Keeper without touching the message" `Quick test_workflow_retime_wake
        ; Alcotest.test_case "a clock edit cannot skip a pending or later occurrence" `Quick test_workflow_keeps_the_pending_occurrence
        ; Alcotest.test_case "retime a gated or double-wired Patchbay wake" `Quick test_workflow_retime_existing_patchbay
        ; Alcotest.test_case "retime only the existing direct action" `Quick test_workflow_retime_action
        ; Alcotest.test_case "generate an editable draft without writing" `Quick test_workflow_draft
        ; Alcotest.test_case "a route uses the reviewed cable" `Quick test_workflow_rechecks_saved_cable
        ; Alcotest.test_case "a Switch and a direct tick" `Quick test_workflow_checks_the_whole_patch
        ; Alcotest.test_case "neither direction can strand a tick" `Quick test_workflow_preserves_a_live_path
        ; Alcotest.test_case "reroute and restore a recurring Keeper wake" `Quick test_workflow_change_delivery
        ] )
    ; ( "export"
      , [ Alcotest.test_case "files keep their text" `Quick test_files_keep_their_text
        ; Alcotest.test_case
            "prompt overrides are one document each"
            `Quick
            test_prompt_overrides_are_one_document_each
        ; Alcotest.test_case
            "a damaged document fails the export"
            `Quick
            test_a_damaged_document_fails_the_export
        ; Alcotest.test_case "a link is not followed" `Quick test_a_link_is_not_followed
        ; Alcotest.test_case "unknown files are named" `Quick test_unknown_files_are_named
        ; Alcotest.test_case "Skills" `Quick test_skills
        ; Alcotest.test_case
            "what a person owns is left out"
            `Quick
            test_what_a_person_owns_is_left_out
        ; Alcotest.test_case
            "an account in a repository address is named"
            `Quick
            test_an_account_in_a_repository_address_is_named
        ; Alcotest.test_case
            "a preset with a person's words"
            `Quick
            test_a_preset_with_a_persons_words
        ] )
    ; ( "import"
      , [ Alcotest.test_case "what the preview says" `Quick test_plan
        ; Alcotest.test_case
            "a missing runtime.toml is refused"
            `Quick
            test_missing_runtime_is_refused
        ; Alcotest.test_case "what an apply writes" `Quick test_apply
        ; Alcotest.test_case
            "rows come with their Keeper"
            `Quick
            test_rows_come_with_their_keeper
        ; Alcotest.test_case
            "an approval mode over the default"
            `Quick
            test_an_approval_mode_over_the_default
        ; Alcotest.test_case
            "what a store would not take"
            `Quick
            test_what_a_store_would_not_take
        ; Alcotest.test_case
            "a repository is saved as it was judged"
            `Quick
            test_a_repository_is_saved_as_it_was_judged
        ; Alcotest.test_case
            "folders and the rows of a store"
            `Quick
            test_apply_folders_and_rows
        ; Alcotest.test_case
            "the saves compare again"
            `Quick
            test_the_saves_compare_again
        ; Alcotest.test_case
            "rows that name a Keeper"
            `Quick
            test_apply_rows_of_a_keeper
        ; Alcotest.test_case "secret values" `Quick test_secrets
        ; Alcotest.test_case
            "runtime.toml comes before its key"
            `Quick
            test_runtime_comes_before_its_key
        ; Alcotest.test_case
            "runtime.toml of another release"
            `Quick
            test_runtime_of_another_release
        ; Alcotest.test_case
            "references require 1Password configuration"
            `Quick
            test_references_require_one_password
        ; Alcotest.test_case
            "another spelling of a Keeper"
            `Quick
            test_another_spelling_of_a_keeper
        ] )
    ]
;;

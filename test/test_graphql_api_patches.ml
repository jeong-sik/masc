open Test_graphql_api_fixture

module Graphql_planning = Masc.Graphql_planning
module Graphql_harness_health = Masc.Graphql_harness_health
module Graphql_workspace_memory = Masc.Graphql_workspace_memory

module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate

(* Mutation.savePatch with createOnly writes only when no patch file holds the
   id, whether that file parses or not. *)
let test_patchbay_save_create_only () =
  with_workspace @@ fun ~base_path ~config ->
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let save_mut =
    {|mutation SavePatch($id: String!, $toml: String!, $createOnly: Boolean,
                         $expectedRevision: String) {
        savePatch(id: $id, toml: $toml, createOnly: $createOnly,
                  expectedRevision: $expectedRevision) {
          __typename
          ... on SavePatchSuccess { patch { id name revision } }
          ... on PatchAlreadyExists { id }
          ... on PatchRevisionConflict { id }
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
        }
      }|}
  in
  let run_save ?create_only ?expected_revision ~id ~toml () =
    let flag =
      match create_only with
      | None -> []
      | Some value -> [ ("createOnly", `Bool value) ]
    in
    let expected =
      match expected_revision with
      | None -> []
      | Some value -> [ ("expectedRevision", value) ]
    in
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc ([ ("id", `String id); ("toml", `String toml) ] @ flag @ expected))
      save_mut
    |> gql_member "data" |> gql_member "savePatch"
  in
  let toml_named name =
    Printf.sprintf
      "[patch]\nname = %S\ndescription = \"\"\nenabled = true\n\
       operator_authority = false\n\n\
       [[cables]]\nid = \"c1\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
       to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n"
      name
  in
  let typename result = gql_string (gql_member "__typename" result) in
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let patch_path id =
    Filename.concat (Filename.concat config_root "patches") (id ^ ".toml")
  in
  let stored id = In_channel.with_open_bin (patch_path id) In_channel.input_all in
  (* A free id is taken by the first createOnly save. *)
  let first =
    run_save ~create_only:true ~expected_revision:`Null ~id:"patch-1"
      ~toml:(toml_named "First") ()
  in
  Alcotest.(check string) "first createOnly save" "SavePatchSuccess" (typename first);
  let first_file = stored "patch-1" in
  (* A second editor that still thinks patch-1 is free is refused, and the
     stored patch is untouched. *)
  let second =
    run_save ~create_only:true ~id:"patch-1" ~toml:(toml_named "Second") ()
  in
  Alcotest.(check string)
    "second createOnly save is refused" "PatchAlreadyExists" (typename second);
  Alcotest.(check string)
    "refusal names the id" "patch-1" (gql_string (gql_member "id" second));
  Alcotest.(check string) "stored patch is unchanged" first_file (stored "patch-1");
  let revision result = gql_string (gql_member "revision" (gql_member "patch" result)) in
  let edit ?create_only base name =
    run_save ?create_only ~id:"patch-1" ~expected_revision:(`String (revision base))
      ~toml:(toml_named name) ()
  in
  let refused label result =
    Alcotest.(check string) label "PatchValidationFailure" (typename result)
  in
  let conflict ~id label result =
    Alcotest.(check string) label "PatchRevisionConflict" (typename result);
    Alcotest.(check string) "conflicting document" id (gql_string (gql_member "id" result))
  in
  refused "create and replace are incompatible" (edit ~create_only:true first "Both");
  let concurrent = edit first "Concurrent" in
  Alcotest.(check string) "replace the revision read" "SavePatchSuccess" (typename concurrent);
  let revised = stored "patch-1" in
  conflict ~id:"patch-1" "a stale tab cannot replace the file" (edit first "Old");
  Alcotest.(check string) "the other edit survives" revised (stored "patch-1");
  let delete id expected_revision =
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc [ ("id", `String id); ("expectedRevision", `String expected_revision) ])
      {|mutation DeletePatch($id: String!, $expectedRevision: String) {
          deletePatch(id: $id, expectedRevision: $expectedRevision) {
            __typename
            ... on DeletePatchSuccess { id }
            ... on PatchNotFound { id }
            ... on PatchRevisionConflict { id }
            ... on PatchValidationFailure { reason }
          }
        }|}
    |> gql_member "data" |> gql_member "deletePatch"
  in
  conflict ~id:"patch-1" "stale confirmation cannot delete" (delete "patch-1" (revision first));
  Alcotest.(check string) "preserved for the other tab" revised (stored "patch-1");
  Alcotest.(check string) "delete the version shown" "DeletePatchSuccess"
    (typename (delete "patch-1" (revision concurrent)));
  Alcotest.(check string) "a repeated delete finds no file" "PatchNotFound"
    (typename (delete "patch-1" (revision concurrent)));
  conflict ~id:"patch-1" "a deleted file stays deleted" (edit concurrent "Recreated");
  Alcotest.(check bool) "no resurrection" false (Sys.file_exists (patch_path "patch-1"));
  (* Without the flag, and with it false, the same id is replaced as before. *)
  let replaced = run_save ~id:"patch-1" ~toml:(toml_named "Replaced") () in
  Alcotest.(check string) "plain save replaces" "SavePatchSuccess" (typename replaced);
  Alcotest.(check string)
    "replaced name" "Replaced"
    (gql_string (gql_member "name" (gql_member "patch" replaced)));
  let replaced_again =
    run_save ~create_only:false ~id:"patch-1" ~toml:(toml_named "Again") ()
  in
  Alcotest.(check string)
    "createOnly false replaces" "SavePatchSuccess" (typename replaced_again);
  (* A file that does not parse is missing from the listed patches, and still
     holds its id. Repair must account for the rules and judges it may hold. *)
  write_raw (patch_path "patch-2") "this is not a patch\n";
  let over_unreadable =
    run_save ~create_only:true ~id:"patch-2" ~toml:(toml_named "Over") ()
  in
  Alcotest.(check string)
    "createOnly over an unreadable file is refused" "PatchAlreadyExists"
    (typename over_unreadable);
  Alcotest.(check string)
    "unreadable file is unchanged" "this is not a patch\n" (stored "patch-2");
  List.iter
    (fun original ->
      write_raw (patch_path "patch-2") original;
      let repair toml = run_save ~id:"patch-2" ~toml () in
      let fixed = toml_named "Fixed" in
      conflict ~id:"patch-2" "unreadable file no longer matches" (delete "patch-2" (revision first));
      Alcotest.(check string) "no deletion without a match" original (stored "patch-2");
      refused "unknown rules cannot be discarded by omission" (repair fixed);
      Alcotest.(check string) "preserved for repair" original (stored "patch-2");
      Alcotest.(check string) "explicit repair" "SavePatchSuccess"
        (typename (repair ("outside_text = []\njudges = []\n" ^ fixed))))
    [ "this is not a patch\n"; toml_named "Invalid" ^ "\n[outside_text]\n" ]

(* The [patchbay] notices an observer hears while [f] runs. *)
let heard_patchbay_notices ~id f =
  let heard = ref 0 in
  Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun (event : Masc.Sse.external_event) ->
      match event.ext_payload with
      | `Assoc fields
        when List.assoc_opt "type" fields
             = Some (`String Masc.Workspace_dataset_event.event_type)
             && Masc.Workspace_dataset_event.of_fields fields
                = Ok Masc.Workspace_dataset_event.Patchbay ->
          incr heard
      | _ -> ())
    ();
  Fun.protect
    ~finally:(fun () -> Masc.Sse.unsubscribe_external id)
    (fun () ->
      let answer = f () in
      (answer, !heard))

let declare_keeper ~base_path name =
  mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path);
  write_raw
    (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name)
    "[keeper]\ninstructions = \"Seated by the test.\"\n"

(* A patchbay mutation that stores something tells the open racks to read
   again with one notice; a refused one stored nothing and sends none. A
   group seat is announced by the Keeper snapshot invalidation, wired as the
   server wires it, so a seat write sends one notice, not two. *)
let test_patchbay_mutations_announce_only_what_they_store () =
  with_workspace @@ fun ~base_path ~config ->
  Masc.Workspace_dataset_event.install_store_observers ();
  declare_keeper ~base_path "alpha";
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let mutate ~label ~field ~variables query =
    heard_patchbay_notices ~id:("patchbay-notice:" ^ label) (fun () ->
        exec_ok ~config ~caller:admin ~variables_json:(`Assoc variables) query
        |> gql_member "data" |> gql_member field |> gql_member "__typename"
        |> gql_string)
  in
  let expect label ~answer ~notices (got_answer, got_notices) =
    Alcotest.(check string) (label ^ ": answer") answer got_answer;
    Alcotest.(check int) (label ^ ": patchbay notices") notices got_notices
  in
  let save ~label toml =
    mutate ~label ~field:"savePatch"
      ~variables:[ ("id", `String "announced"); ("toml", `String toml) ]
      {|mutation($id: String!, $toml: String!) {
          savePatch(id: $id, toml: $toml) { __typename } }|}
  in
  let delete ~label =
    mutate ~label ~field:"deletePatch"
      ~variables:[ ("id", `String "announced") ]
      {|mutation($id: String!) { deletePatch(id: $id) { __typename } }|}
  in
  let save_group ~label goals =
    mutate ~label ~field:"saveKeeperGroup"
      ~variables:
        [ ("id", `String "builders")
        ; ("name", `String "Builders")
        ; ("description", `String "")
        ; ("instructions", `String "")
        ; ("goals", `List (List.map (fun goal -> `String goal) goals))
        ]
      {|mutation($id: String!, $name: String!, $description: String!,
                 $instructions: String!, $goals: [String!]!) {
          saveKeeperGroup(id: $id, name: $name, description: $description,
                          instructions: $instructions, goals: $goals) {
            __typename } }|}
  in
  let delete_group ~label =
    mutate ~label ~field:"deleteKeeperGroup"
      ~variables:[ ("id", `String "builders") ]
      {|mutation($id: String!) { deleteKeeperGroup(id: $id) { __typename } }|}
  in
  let seat ~label group =
    mutate ~label ~field:"setKeeperGroup"
      ~variables:
        [ ("keeperName", `String "alpha")
        ; ("groupId", match group with Some id -> `String id | None -> `Null)
        ]
      {|mutation($keeperName: String!, $groupId: String) {
          setKeeperGroup(keeperName: $keeperName, groupId: $groupId) {
            __typename } }|}
  in
  let stored_toml =
    "[patch]\nname = \"Announced\"\ndescription = \"\"\n\
     enabled = true\noperator_authority = false\n\n\
     [[cables]]\nid = \"c1\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
  in
  expect "a stored patch" ~answer:"SavePatchSuccess" ~notices:1
    (save ~label:"save" stored_toml);
  expect "a refused patch" ~answer:"PatchValidationFailure" ~notices:0
    (save ~label:"save-refused" "this is not a patch\n");
  expect "a removed patch" ~answer:"DeletePatchSuccess" ~notices:1
    (delete ~label:"delete");
  expect "a patch that is not there" ~answer:"PatchNotFound" ~notices:0
    (delete ~label:"delete-missing");
  expect "a stored group" ~answer:"SaveKeeperGroupSuccess" ~notices:1
    (save_group ~label:"group" []);
  expect "a refused group" ~answer:"KeeperGroupValidationFailure" ~notices:0
    (save_group ~label:"group-refused" [ "goal-does-not-exist" ]);
  expect "a Keeper seated in the group" ~answer:"SetKeeperGroupSuccess" ~notices:1
    (seat ~label:"seat" (Some "builders"));
  expect "a seat in a group that is not there" ~answer:"KeeperGroupNotFound"
    ~notices:0
    (seat ~label:"seat-missing" (Some "no-such-group"));
  expect "a group that still has a member" ~answer:"GroupHasMembers" ~notices:0
    (delete_group ~label:"group-delete-held");
  expect "a Keeper unseated" ~answer:"SetKeeperGroupSuccess" ~notices:1
    (seat ~label:"unseat" None);
  expect "a removed group" ~answer:"DeleteKeeperGroupSuccess" ~notices:1
    (delete_group ~label:"group-delete");
  expect "a group that is not there" ~answer:"KeeperGroupNotFound" ~notices:0
    (delete_group ~label:"group-delete-missing")

(* 15. Mutation.savePatch / deletePatch enforce strict TOML validation and
       2-tier authority (Worker -> Keeper vs Admin -> Operator). *)
let test_patchbay_panel_template_edit_and_save () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root = Filename.concat (Filename.concat base_path ".masc") "config" in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  mkdir_p config_root;
  let recipient = "lead" in
  declare_keeper ~base_path recipient;
  let before = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore before) @@ fun () ->
  let config_path = Filename.concat base_path "runtime.toml" in
  write_raw config_path runtime_accounts_toml;
  ok_or_fail "load only model orders" (Runtime.init_default ~config_path);
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let list_templates caller =
    exec_ok ~config ~caller {|{ patchbay { templates { patch { toml
      utilities { id kind panelPreset minAnswered modelSeat { instructions } } } } } }|}
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "templates" |> gql_list in
  let utilities row = gql_member "patch" row |> gql_member "utilities" |> gql_list in
  let is_panel row = List.exists (fun u -> gql_member "panelPreset" u <> `Null) (utilities row) in
  Alcotest.(check bool) "only operators receive model templates" false
    (List.exists is_panel (list_templates worker));
  let module FC = Patchbay_first_class in
  let parse text = match Patchbay_toml.parse_toml ~id:"editable-workshop" text with
    | Ok doc -> doc | Error e -> Alcotest.fail (Patchbay_toml.parse_error_to_string e) in
  let id u = gql_member "id" u |> gql_string in
  let minimum u = gql_member "minAnswered" u |> gql_int in
  let addr name = FC.Mod_utility (ok_or_fail "utility id" (FC.validate_slug name)) in
  let matches a b (c:Patchbay_signal.cable) =
    FC.equal_module_addr c.from_jack.owner (addr a) && FC.equal_out_port c.from_jack.port FC.Out_utility_fire
    && FC.equal_module_addr c.to_jack.target (addr b) && FC.equal_in_port c.to_jack.port FC.In_utility_trigger in
  (* Exercise a real template with two collections. The first needs two
     answers, the second can still run after one comparison is unplugged. *)
  let editable row =
    let original = gql_member "patch" row |> gql_member "toml" |> gql_string in
    let doc = parse original in
    let linked a b = List.exists (matches (id a) (id b)) doc.cables in
    let choose input =
      let preset = gql_member "panelPreset" input in
      let seats kind = List.filter (fun u ->
        gql_member "kind" u = `String kind && gql_member "panelPreset" u = preset) (utilities row) in
      let collectors n = List.filter (fun u -> minimum u = n && linked input u) (seats "COLLECT") in
      match collectors 2, collectors 1, seats "PANEL_OUTPUT" with
      | [answers], [brief], [output] ->
          let models = seats "MODEL" in
          let direct = List.filter (fun u -> linked input u && linked u answers) models in
          let comparisons = List.filter (fun u -> linked answers u && linked u brief) (seats "COMPARE") in
          let writers = List.filter (fun u -> linked brief u && linked u output) models in
          (match direct, comparisons, writers with
           | proposal :: _ :: (_ :: _ as extra), support :: peer :: _, [writer] ->
               Some (doc, gql_string preset, id proposal, id answers, id support, id peer,
                     id brief, id writer, id output, List.map id extra)
           | _ -> None)
      | _ -> None
    in
    utilities row |> List.filter (fun u -> gql_member "kind" u = `String "PANEL_INPUT")
    |> List.find_map choose
  in
  let doc, name, proposal, answers, support, peer, brief, terminal, output, extra =
    match List.filter is_panel (list_templates admin) |> List.find_map editable with
    | Some candidate -> candidate
    | None -> Alcotest.fail "expected an editable collection with two independent comparisons"
  in
  let preset = ok_or_fail "panel name" (FC.validate_slug name) in
  let from_panel (c : Patchbay_signal.cable) =
    FC.equal_module_addr c.from_jack.owner (FC.Mod_panel preset) in
  let check_recipient name (patch : Patchbay_toml.patch_doc) =
    let outputs = List.filter from_panel patch.cables in
    let sends port (c : Patchbay_signal.cable) =
      FC.equal_out_port c.from_jack.port port
      && FC.equal_module_addr c.to_jack.target (FC.Mod_keeper name)
      && FC.equal_in_port c.to_jack.port FC.In_keeper_inbox in
    Alcotest.(check bool) ("both outcomes go only to " ^ name) true
      (List.length outputs = 2
       && List.exists (sends FC.Out_panel_settled) outputs
       && List.exists (sends FC.Out_panel_degraded) outputs) in
  check_recipient "asker" doc;
  let seat_recipient (c : Patchbay_signal.cable) =
    if from_panel c then
      { c with to_jack = { c.to_jack with target = FC.Mod_keeper recipient } }
    else c in
  let cables = List.filter (fun c -> not (matches support brief c)) doc.cables
    |> List.map seat_recipient in
  let edited = { doc with enabled = true; cables } in
  let original = Patchbay_toml.to_toml_string doc in
  let header = Printf.sprintf "[[utilities]]\nid = %S\n" proposal in
  let insert fields text =
    Str.substitute_first (Str.regexp_string header) (fun _ -> header ^ fields ^ "\n") text in
  let named order =
    insert (Printf.sprintf {|order = %S
web_tools = true
timeout_s = 2.5
max_output_tokens = 123|} order)
      (Patchbay_toml.to_toml_string edited) in
  let save caller toml =
    exec_ok ~config ~caller ~variables_json:(`Assoc ["t",`String toml])
      {|mutation($t:String!) { savePatch(id:"editable-workshop",toml:$t) { __typename
        ... on SavePatchSuccess {patch {id}} ... on PatchValidationFailure {reason} } }|}
    |> gql_member "data" |> gql_member "savePatch" |> gql_member "__typename" |> gql_string in
  Alcotest.(check string) "an unknown order cannot take the default's place"
    "PatchValidationFailure" (save admin (named "gone"));
  Alcotest.(check string) "spelling is part of an order's name"
    "PatchValidationFailure" (save admin (named " codex "));
  let invalid_fields =
    [ "timeout_s = nan"; "timeout_s = 0"; "timeout_s = -1"
    ; "web_tools = 1"; "max_output_tokens = 2147483648"; "max_output_tokens = 0"
    ; {|order = " "|}; "min_answered = 2"; {|seat = "another-name"|}; "surprise = true" ]
  in
  List.iter (fun field ->
    let malformed = insert field original in
    Alcotest.(check string) ("the invalid panel field is refused: " ^ field)
      "PatchValidationFailure" (save admin malformed)) invalid_fields;
  let blank_instructions =
    Str.replace_first (Str.regexp "instructions = [^\n]+") {|instructions = " "|} original in
  Alcotest.(check string) "a blank prompt cannot be saved"
    "PatchValidationFailure" (save admin blank_instructions);
  List.iter (fun field ->
    let malformed = Str.replace_first (Str.regexp_string "min_answered = 2") field original in
    Alcotest.(check string) ("collection requires a positive integer: " ^ field)
      "PatchValidationFailure" (save admin malformed))
    [""; "min_answered = 0"; "min_answered = 1.5"; "min_answered = 2147483648"];
  let unplug (patch : Patchbay_toml.patch_doc) source =
    { patch with cables = List.filter (fun c -> not (matches source answers c)) patch.cables }
  in
  let enough = List.fold_left unplug edited extra in
  let short = unplug enough proposal in
  let save_patch patch = save admin (Patchbay_toml.to_toml_string patch) in
  Alcotest.(check string) "a draft can wait for a second answer" "SavePatchSuccess"
    (save_patch { short with enabled = false });
  Alcotest.(check string) "the original question and one model supply just one answer"
    "PatchValidationFailure" (save_patch short);
  Alcotest.(check string) "two calls using the same order can meet the minimum"
    "SavePatchSuccess" (save_patch enough);
  let no_output =
    let connected (c : Patchbay_signal.cable) =
      not (matches terminal output c) in
    { edited with cables = List.filter connected edited.cables }
  in
  Alcotest.(check string) "an active panel cannot lose its output" "PatchValidationFailure"
    (save_patch no_output);
  Alcotest.(check string) "the same edit can be saved as a disabled draft" "SavePatchSuccess"
    (save_patch { no_output with enabled = false });
  Alcotest.(check string) "an operator can save a directed edit" "SavePatchSuccess"
    (save admin (named "codex"));
  Alcotest.(check string) "a Keeper cannot edit a protected graph" "PatchAuthorityDenied"
    (save worker original);
  let read caller =
    exec_ok ~config ~caller
      {|{patchbay {patches {id toml utilities {id minAnswered modelSeat {order instructions webTools maxOutputTokens timeoutS}}}}}|}
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches" |> gql_list
    |> List.find_opt (fun patch -> gql_member "id" patch = `String "editable-workshop") in
  Alcotest.(check bool) "a Keeper cannot read the instructions through a saved copy" true
    (Option.is_none (read worker));
  let saved = match read admin with
    | None -> Alcotest.fail "the saved panel was lost"
    | Some patch -> patch in
  let saved_utility id =
    gql_member "utilities" saved |> gql_list
    |> List.find (fun u -> gql_member "id" u = `String id) in
  let config_of id = gql_member "modelSeat" (saved_utility id) in
  let member = config_of proposal in
  Alcotest.(check bool) "the editor receives the selected order and model options" true
    (gql_member "order" member = `String "codex"
     && gql_member "webTools" member = `Bool true
     && gql_member "maxOutputTokens" member = `Int 123
     && gql_member "timeoutS" member = `Float 2.5);
  Alcotest.(check bool) "only collections carry their own minimum" true
    (gql_member "order" (config_of terminal) = `Null
     && gql_member "minAnswered" (saved_utility terminal) = `Null
     && gql_member "minAnswered" (saved_utility answers) = `Int 2
     && gql_member "minAnswered" (saved_utility brief) = `Int 1
     && config_of answers = `Null && config_of brief = `Null
     && gql_member "order" (config_of support) = `Null);
  let reread = gql_member "toml" saved |> gql_string |> parse in
  check_recipient recipient reread;
  let wiring = Patchbay_panel_wiring.of_patch ~utilities:reread.utilities ~cables:reread.cables
      ~preset in
  let plan = Patchbay_panel_wiring.plan ~default_order:(Some "main") wiring
    |> Result.map_error Panel_seat_graph.error_to_string |> ok_or_fail "plan from disk" in
  let steps = List.concat plan.waves in
  let step id = List.find (fun (s : Panel_seat_graph.step) -> String.equal s.id id) steps in
  Alcotest.(check bool) "the detached comparison stays editable but is not scheduled" false
    (List.exists (fun (s : Panel_seat_graph.step) -> String.equal s.id support) steps);
  Alcotest.(check bool) "the order changes without renaming the model's output" true
    (List.mem proposal (step answers).inputs &&
     match (step proposal).kind with
     | Panel_seat_graph.Model settings -> String.equal settings.order "codex"
     | _ -> false);
  Alcotest.(check (list string)) "the retained comparison reads only the first collection"
    [answers] (step peer).inputs;
  Alcotest.(check (list string)) "the final call reads only the second collection"
    [brief] (step terminal).inputs

(* An enabled patch that breaks a wiring law is refused with the law's name and
   the walk or the Keeper it is about, so a client shows the law in its own
   words. The same patch switched off is saved: the laws are checked for a patch
   that runs. *)
let test_patchbay_save_names_the_wiring_laws_it_refuses () =
  with_workspace @@ fun ~base_path ~config ->
  declare_keeper ~base_path "alpha";
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let save_mut =
    {|mutation SavePatch($id: String!, $toml: String!) {
        savePatch(id: $id, toml: $toml) {
          __typename
          ... on PatchWalkLawFailure { refusals { law walk keeper } }
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
        }
      }|}
  in
  let save ~id ~enabled wiring =
    let toml =
      Printf.sprintf
        "[patch]\nname = \"Wiring Law\"\ndescription = \"\"\nenabled = %b\n\
         operator_authority = true\n\n%s"
        enabled wiring
    in
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("id", `String id); ("toml", `String toml) ])
      save_mut
    |> gql_member "data" |> gql_member "savePatch"
  in
  List.iter
    (fun (id, wiring, refusal) ->
      let refused = save ~id ~enabled:true wiring in
      Alcotest.(check string)
        (id ^ ": enabled") "PatchWalkLawFailure"
        (gql_string (gql_member "__typename" refused));
      Alcotest.(check bool)
        (id ^ ": the law, and the walk or the Keeper") true
        (List.mem (`Assoc refusal) (gql_list (gql_member "refusals" refused)));
      Alcotest.(check string)
        (id ^ ": switched off") "SavePatchSuccess"
        (gql_string (gql_member "__typename" (save ~id ~enabled:false wiring))))
    [ ( "a-reviewer-nobody-declares"
      , "[[walks]]\nid = \"solo\"\nkeeper = \"alpha\"\nreview = \"ghost\"\n"
      , [ ("law", `String "REVIEW_MISSING")
        ; ("walk", `String "solo")
        ; ("keeper", `Null)
        ] )
    ; ( "a-tool-cable-with-no-judge"
      , "[[cables]]\nid = \"calls\"\nfrom = \"keeper:alpha.out.tool_input\"\n\
         to = \"keeper:alpha.in.tool_run\"\njudge = \"\"\n"
      , [ ("law", `String "TOOL_INPUT_UNJUDGED")
        ; ("walk", `Null)
        ; ("keeper", `String "alpha")
        ] )
    ]

let patchbay_problems ~config ~caller =
  exec_ok ~config ~caller "{ patchbay { outsideTextProblems } }"
  |> gql_member "data" |> gql_member "patchbay"
  |> gql_member "outsideTextProblems" |> gql_list |> List.length

(* No delivery fails for a tool cable of a Keeper that does not exist. The save
   says it, and so does the list of problems once the Keeper is gone. *)
let test_patchbay_tool_cable_names_a_keeper_that_exists () =
  with_workspace @@ fun ~base_path ~config ->
  let caller = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let save ~enabled =
    let toml =
      Printf.sprintf
        "[patch]\nname = \"Judged\"\nenabled = %b\noperator_authority = true\n\n\
         [[judges]]\nid = \"check\"\ninstructions = \"Read it.\"\n\n\
         [[cables]]\nid = \"calls\"\nfrom = \"keeper:alpha.out.tool_input\"\n\
         to = \"keeper:alpha.in.tool_run\"\njudge = \"check\"\n"
        enabled
    in
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("toml", `String toml) ])
      {|mutation($toml: String!) { savePatch(id: "judged", toml: $toml) { __typename } }|}
    |> gql_member "data" |> gql_member "savePatch" |> gql_member "__typename"
    |> gql_string
  in
  let problems () = patchbay_problems ~config ~caller in
  Alcotest.(check string) "a Keeper nobody has" "PatchValidationFailure" (save ~enabled:true);
  Alcotest.(check string) "the same patch switched off" "SavePatchSuccess"
    (save ~enabled:false);
  Alcotest.(check int) "a patch that is off has no problem" 0 (problems ());
  declare_keeper ~base_path "alpha";
  Alcotest.(check string) "a Keeper that is declared" "SavePatchSuccess" (save ~enabled:true);
  Alcotest.(check int) "it has no problem" 0 (problems ());
  Sys.remove (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "alpha");
  Alcotest.(check int) "the Keeper has left" 1 (problems ())

(* A judge asks the models of an order, so a cable of an enabled patch names only a
   judge whose order is loaded. An order that is renamed later stops every call of
   the judge, and the list of problems says so. Without the cable the judge is asked
   about nothing, so the order does not matter. A Keeper that sends a judge is told
   about its authority, even when the rest of the patch is malformed. *)
let test_patchbay_judge_asks_a_loaded_order () =
  with_workspace @@ fun ~base_path ~config ->
  let saved = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved)
  @@ fun () ->
  let config_path = Filename.concat base_path "runtime.toml" in
  write_raw config_path runtime_accounts_toml;
  ok_or_fail "load the orders" (Runtime.init_default ~config_path);
  declare_keeper ~base_path "alpha";
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let judged ?(enabled = true) ?(wired = true) ?(spare = "") order =
    Printf.sprintf
      "[patch]\nname = \"Judged\"\nenabled = %b\noperator_authority = true\n\n\
       [[judges]]\nid = \"check\"\n%sinstructions = \"Read it.\"\n%s%s"
      enabled order spare
      (if wired then
         "\n[[cables]]\nid = \"calls\"\nfrom = \"keeper:alpha.out.tool_input\"\n\
          to = \"keeper:alpha.in.tool_run\"\njudge = \"check\"\n"
       else "")
  in
  let save ~caller toml =
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("toml", `String toml) ])
      {|mutation($toml: String!) {
          savePatch(id: "judged", toml: $toml) {
            __typename
            ... on SavePatchSuccess { patch { judges { id order instructions } } }
          }
        }|}
    |> gql_member "data" |> gql_member "savePatch"
  in
  let answers label expected answer =
    Alcotest.(check string) label expected (gql_string (gql_member "__typename" answer))
  in
  let judge_of answer = gql_member "patch" answer |> gql_member "judges" |> gql_list in
  let named = save ~caller:admin (judged "order = \"codex\"\n") in
  answers "an order that is loaded" "SavePatchSuccess" named;
  Alcotest.(check bool) "the editor reads the judge back as it was written" true
    (judge_of named
     = [ `Assoc
           [ ("id", `String "check")
           ; ("order", `String "codex")
           ; ("instructions", `String "Read it.")
           ]
       ]);
  let default = save ~caller:admin (judged "") in
  answers "no order is the default one" "SavePatchSuccess" default;
  Alcotest.(check bool) "it stays unnamed" true
    (List.map (gql_member "order") (judge_of default) = [ `Null ]);
  answers "an order that is not loaded" "PatchValidationFailure"
    (save ~caller:admin (judged "order = \"gone\"\n"));
  answers "only a judge beside the cable names an order that is not loaded" "SavePatchSuccess"
    (save ~caller:admin
       (judged "order = \"codex\"\n"
          ~spare:
            "\n[[judges]]\nid = \"spare\"\norder = \"gone\"\ninstructions = \"Read it.\"\n"));
  answers "the same patch switched off" "SavePatchSuccess"
    (save ~caller:admin (judged ~enabled:false "order = \"gone\"\n"));
  answers "a Keeper's malformed patch with a judge" "PatchAuthorityDenied"
    (save ~caller:worker "[patch]\n[[judges]]\nid = \"check\"\n");
  let problems () = patchbay_problems ~config ~caller:admin in
  Alcotest.(check int) "a patch that is off has no problem" 0 (problems ());
  answers "the patch switched on with a loaded order" "SavePatchSuccess"
    (save ~caller:admin (judged "order = \"codex\"\n"));
  Alcotest.(check int) "it has no problem" 0 (problems ());
  write_raw config_path
    (Str.global_replace (Str.regexp_string "orders.codex") "orders.renamed"
       runtime_accounts_toml);
  ok_or_fail "load the renamed order" (Runtime.init_default ~config_path);
  Alcotest.(check int) "the order has another name now" 1 (problems ());
  answers "the cable taken out" "SavePatchSuccess"
    (save ~caller:admin (judged ~wired:false "order = \"codex\"\n"));
  Alcotest.(check int) "a judge that no cable names has no problem" 0 (problems ())

let test_patchbay_save_and_delete_patch_authority () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let save_mut =
    {|mutation SavePatch($id: String!, $toml: String!) {
        savePatch(id: $id, toml: $toml) {
          __typename
          ... on SavePatchSuccess {
            patch {
              id name enabled toml
              authority { __typename editable ... on PatchbayOwnedPatch { owner mine } }
              cables { id fromJack toJack wake whenFilter excludeActor }
            }
          }
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
        }
      }|}
  in
  let delete_mut =
    {|mutation DeletePatch($id: String!) {
        deletePatch(id: $id) {
          __typename
          ... on DeletePatchSuccess { id }
          ... on PatchNotFound { id }
          ... on PatchAuthorityDenied { reason }
          ... on PatchValidationFailure { reason }
        }
      }|}
  in
  let run_save ~caller ~id ~toml =
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("id", `String id); ("toml", `String toml) ])
      save_mut
    |> gql_member "data" |> gql_member "savePatch"
  in
  let run_delete ~caller ~id =
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("id", `String id) ])
      delete_mut
    |> gql_member "data" |> gql_member "deletePatch"
  in
  let normal_toml =
    "[patch]\nname = \"Worker Wire\"\ndescription = \"\"\n\
     enabled = true\noperator_authority = false\n\n\
     [[cables]]\nid = \"c1\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
  in
  let r_ok = run_save ~caller:worker ~id:"worker-wire" ~toml:normal_toml in
  Alcotest.(check string)
    "worker saves normal patch" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r_ok));
  Alcotest.(check string)
    "saved patch id" "worker-wire"
    (gql_string (gql_member "id" (gql_member "patch" r_ok)));
  (* A worker's new patch is theirs (RFC-a-persons-patch-reaches-their-own-keepers
     2.2): they edit it, the operator reads it as another person's and only
     deletes it. *)
  let owned = gql_member "authority" (gql_member "patch" r_ok) in
  Alcotest.(check (pair string (pair bool bool)))
    "a worker's new patch is theirs to edit"
    ("PatchbayOwnedPatch", (true, true))
    ( gql_string (gql_member "__typename" owned),
      (gql_bool (gql_member "mine" owned), gql_bool (gql_member "editable" owned)) );
  (* [admin] shares the worker's user id; another person and the test
     operator read the patch as someone else's. *)
  let other_person =
    { worker with
      Auth_gate.principal =
        Authz_types.Principal.Human
          (id_or_fail "user_id" (Authz_types.User_id.of_string "user-gql-2"))
    }
  in
  let read_by ?caller () =
    exec_ok ~config ?caller
      "{ patchbay { patches { id authority { editable deletable ... on PatchbayOwnedPatch { mine } } } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches"
    |> gql_list
    |> List.find (fun patch -> gql_member "id" patch = `String "worker-wire")
    |> gql_member "authority"
  in
  List.iter
    (fun (label, read, expected) ->
      Alcotest.(check (triple bool bool bool)) label expected
        ( gql_bool (gql_member "mine" read),
          gql_bool (gql_member "editable" read),
          gql_bool (gql_member "deletable" read) ))
    [
      ("the owner may edit and delete", read_by ~caller:worker (), (true, true, true));
      ("another person may do neither", read_by ~caller:other_person (), (false, false, false));
      ("the operator may only delete", read_by (), (false, false, true));
    ];
  (* A request reads the costs once. Asking who may change a patch must not make
     it read them again, as the start of a mutation does. *)
  let cost_reads = ref 0 in
  let keeper_costs ~window_minutes =
    incr cost_reads;
    Ok { Masc.Keeper_cost_view.keepers = []; window_minutes; generated_at = 100. }
  in
  let around_the_patches =
    exec_ok ~config ~keeper_costs
      "{ keeperCosts(windowMinutes: 60) { windowMinutes } patchbay { patches { \
       authority { editable deletable } } } again: keeperCosts(windowMinutes: 60) { \
       windowMinutes } }"
    |> gql_member "data"
  in
  Alcotest.(check int) "the costs come back after the patches" 60
    (gql_int (gql_member "windowMinutes" (gql_member "again" around_the_patches)));
  Alcotest.(check int) "from what the request had read" 1 !cost_reads;
  Alcotest.(check (list string))
    "another person's save and the operator's save over it are refused"
    [ "PatchAuthorityDenied"; "PatchAuthorityDenied" ]
    (List.map
       (fun save -> gql_string (gql_member "__typename" (save ())))
       [
         (fun () -> run_save ~caller:other_person ~id:"worker-wire" ~toml:normal_toml);
         (fun () ->
           exec_ok ~config
             ~variables_json:
               (`Assoc [ ("id", `String "worker-wire"); ("toml", `String normal_toml) ])
             save_mut
           |> gql_member "data" |> gql_member "savePatch");
       ]);
  (* The editor sends its document without an owner line; the draft reads
     with the authority a save by its reader would store. *)
  let draft_by ?caller () =
    exec_ok ~config ?caller
      ~variables_json:
        (`Assoc [ ("id", `String "worker-wire"); ("toml", `String normal_toml) ])
      {|query($id: String!, $toml: String!) {
          patchbayDraft(patchId: $id, toml: $toml) {
            ... on PatchbayDraftView {
              patch { authority { __typename editable ... on PatchbayOwnedPatch { mine } } }
            }
          }
        }|}
    |> gql_member "data" |> gql_member "patchbayDraft" |> gql_member "patch"
    |> gql_member "authority"
  in
  List.iter
    (fun (label, expected, read) ->
      Alcotest.(check (pair string (pair bool bool))) label expected
        ( gql_string (gql_member "__typename" read),
          (gql_bool (gql_member "mine" read), gql_bool (gql_member "editable" read)) ))
    [
      ( "the owner's draft without an owner line is still theirs to edit",
        ("PatchbayOwnedPatch", (true, true)), draft_by ~caller:worker () );
      ( "another person's draft of it is the owner's and not theirs to edit",
        ("PatchbayOwnedPatch", (false, false)), draft_by ~caller:other_person () );
      ( "the operator's draft of it is the owner's and not theirs to edit",
        ("PatchbayOwnedPatch", (false, false)), draft_by () );
    ];
  let service =
    { worker with
      Auth_gate.principal =
        Authz_types.Principal.Service
          (id_or_fail "service_id" (Authz_types.Service_id.of_string "svc-gql-1"))
    }
  in
  Alcotest.(check string)
    "a service's new patch is shared" "PatchbaySharedPatch"
    (gql_string
       (gql_member "__typename"
          (gql_member "authority"
             (gql_member "patch"
                (run_save ~caller:service ~id:"service-wire" ~toml:normal_toml)))));
  let tool_refresh_toml =
    "[patch]\nname = \"Tool Refresh Wire\"\ndescription = \"read-only refresh\"\n\
     enabled = true\noperator_authority = false\n\n\
     [[cables]]\nid = \"c-refresh\"\n\
     from = \"tool:masc_transition.out.succeeded\"\n\
     to = \"addon:run1/wkbl.in.refresh\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
  in
  let r_refresh =
    run_save ~caller:worker ~id:"tool-refresh-wire" ~toml:tool_refresh_toml
  in
  Alcotest.(check string)
    "worker saves tool -> addon in.refresh patch" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r_refresh));
  let tool_addon_unauth_toml =
    "[patch]\nname = \"Tool Addon Wire\"\ndescription = \"6-module wiring\"\n\
     enabled = true\noperator_authority = false\n\n\
     [[cables]]\nid = \"c-refresh\"\n\
     from = \"tool:masc_transition.out.succeeded\"\n\
     to = \"addon:run1/wkbl.in.refresh\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-act\"\n\
     from = \"group:reviewers.out.task_submitted\"\n\
     to = \"addon:run1/wkbl.in.act:publish_card\"\nwake = \"at_tick\"\n\
     when = \"any\"\nexclude_actor = true\n\n\
     [[cables]]\nid = \"c-done\"\n\
     from = \"addon:run1/wkbl.out.action_completed:publish_card\"\n\
     to = \"group:reviewers.in.dispatch_one\"\nwake = \"carry\"\n\
     when = \"any\"\nexclude_actor = false\n"
  in
  let tool_addon_auth_toml =
    "[patch]\nname = \"Tool Addon Wire\"\ndescription = \"6-module wiring\"\n\
     enabled = true\noperator_authority = true\n\n\
     [[cables]]\nid = \"c-refresh\"\n\
     from = \"tool:masc_transition.out.succeeded\"\n\
     to = \"addon:run1/wkbl.in.refresh\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-act\"\n\
     from = \"group:reviewers.out.task_submitted\"\n\
     to = \"addon:run1/wkbl.in.act:publish_card\"\nwake = \"at_tick\"\n\
     when = \"any\"\nexclude_actor = true\n\n\
     [[cables]]\nid = \"c-done\"\n\
     from = \"addon:run1/wkbl.out.action_completed:publish_card\"\n\
     to = \"group:reviewers.in.dispatch_one\"\nwake = \"carry\"\n\
     when = \"any\"\nexclude_actor = false\n"
  in
  let r_worker_act_false =
    run_save ~caller:worker ~id:"tool-addon-wire" ~toml:tool_addon_unauth_toml
  in
  Alcotest.(check string)
    "worker blocked on in.act with operator_authority = false"
    "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" r_worker_act_false));
  let r_worker_act_true =
    run_save ~caller:worker ~id:"tool-addon-wire" ~toml:tool_addon_auth_toml
  in
  Alcotest.(check string)
    "worker blocked on in.act with operator_authority = true"
    "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" r_worker_act_true));
  let r_admin_act_false =
    run_save ~caller:admin ~id:"tool-addon-wire" ~toml:tool_addon_unauth_toml
  in
  Alcotest.(check string)
    "admin rejected on in.act without operator_authority = true"
    "PatchValidationFailure"
    (gql_string (gql_member "__typename" r_admin_act_false));
  let r_admin_act_true =
    run_save ~caller:admin ~id:"tool-addon-wire" ~toml:tool_addon_auth_toml
  in
  Alcotest.(check string)
    "admin saves 6-module tool/addon in.act patch with operator_authority = true"
    "SavePatchSuccess"
    (gql_string (gql_member "__typename" r_admin_act_true));
  let r_worker_del_act = run_delete ~caller:worker ~id:"tool-addon-wire" in
  Alcotest.(check string)
    "worker blocked deleting operator in.act patch" "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" r_worker_del_act));
  let r_admin_del_act = run_delete ~caller:admin ~id:"tool-addon-wire" in
  Alcotest.(check string)
    "admin deletes operator in.act patch" "DeletePatchSuccess"
    (gql_string (gql_member "__typename" r_admin_del_act));
  let tool_target_toml =
    "[patch]\nname = \"Illegal Tool Target\"\noperator_authority = false\n\n\
     [[cables]]\nid = \"c-bad\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"tool:masc_transition.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
  in
  let r_tool_target =
    run_save ~caller:admin ~id:"illegal-tool-target" ~toml:tool_target_toml
  in
  Alcotest.(check string)
    "output-only tool target rejected" "PatchValidationFailure"
    (gql_string (gql_member "__typename" r_tool_target));
  let bad_toml =
    "[patch]\nname = \"Bad\"\nextra_unknown = 42\n"
  in
  let r_bad = run_save ~caller:worker ~id:"bad-wire" ~toml:bad_toml in
  Alcotest.(check string)
    "unknown key rejected" "PatchValidationFailure"
    (gql_string (gql_member "__typename" r_bad));
  let op_only_toml =
    "[patch]\nname = \"Op Flag Only\"\ndescription = \"\"\n\
     enabled = true\noperator_authority = true\n"
  in
  let r_op_denied = run_save ~caller:worker ~id:"op-only" ~toml:op_only_toml in
  Alcotest.(check string)
    "worker blocked on operator_authority = true" "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" r_op_denied));
  (* savePatch refuses a cable from an out jack no producer rings, such as
     tool:*.out.called. *)
  let dead_tool_called_toml =
    "[patch]\nname = \"Dead Tool Called\"\noperator_authority = false\n\n\
     [[cables]]\nid = \"c-called\"\nfrom = \"tool:masc_transition.out.called\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
  in
  let r_dead_tool =
    run_save ~caller:admin ~id:"dead-tool-called" ~toml:dead_tool_called_toml
  in
  Alcotest.(check string)
    "dead tool out.called cable fails validation" "PatchValidationFailure"
    (gql_string (gql_member "__typename" r_dead_tool));
  let r_admin = run_save ~caller:admin ~id:"op-guard" ~toml:op_only_toml in
  Alcotest.(check string)
    "admin allowed on operator_authority" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r_admin));
  Alcotest.(check (pair string bool))
    "the operator's patch reads as one the operator may edit"
    ("PatchbayOperatorPatch", true)
    (let authority = gql_member "authority" (gql_member "patch" r_admin) in
     ( gql_string (gql_member "__typename" authority),
       gql_bool (gql_member "editable" authority) ));
  let r_overwrite_denied =
    run_save ~caller:worker ~id:"op-guard" ~toml:normal_toml
  in
  Alcotest.(check string)
    "worker blocked overwriting operator patch" "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" r_overwrite_denied));
  let r_del_denied = run_delete ~caller:worker ~id:"op-guard" in
  Alcotest.(check string)
    "worker blocked deleting operator patch" "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" r_del_denied));
  let r_other_delete = run_delete ~caller:other_person ~id:"worker-wire" in
  Alcotest.(check string)
    "another person cannot delete the worker's patch" "PatchAuthorityDenied"
    (gql_string (gql_member "__typename" r_other_delete));
  let r_del_ok = run_delete ~caller:worker ~id:"worker-wire" in
  Alcotest.(check string)
    "worker deletes own normal patch" "DeletePatchSuccess"
    (gql_string (gql_member "__typename" r_del_ok));
  let r_del_missing = run_delete ~caller:worker ~id:"worker-wire" in
  Alcotest.(check string)
    "deleting absent patch returns PatchNotFound" "PatchNotFound"
    (gql_string (gql_member "__typename" r_del_missing));
  let r_del_invalid = run_delete ~caller:admin ~id:"../escape" in
  Alcotest.(check string)
    "invalid patch id rejected" "PatchValidationFailure"
    (gql_string (gql_member "__typename" r_del_invalid));
  let r_admin_del = run_delete ~caller:admin ~id:"op-guard" in
  Alcotest.(check string)
    "admin deletes operator patch" "DeletePatchSuccess"
    (gql_string (gql_member "__typename" r_admin_del))

(* A workspace whose path holds [component], so a test can see a host path
   that Printexc escapes (it writes a path with %S). *)
let with_workspace_under component f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let root = temp_dir () in
  let base_path = Filename.concat root component in
  Unix.mkdir base_path 0o755;
  Fun.protect
    ~finally:(fun () ->
      Graphql_planning.invalidate_planning_cache ~base_path ();
      Graphql_harness_health.invalidate_harness_health_cache ~base_path ();
      Graphql_workspace_memory.invalidate_workspace_memory_cache ~base_path ();
      cleanup_dir root)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~base_path ~config)

let text_holds ~needle text =
  let nl = String.length needle and tl = String.length text in
  let rec loop i =
    i + nl <= tl && (String.equal (String.sub text i nl) needle || loop (i + 1))
  in
  nl > 0 && loop 0

(* A path as Printexc writes it inside an exception: %S without the quotes. *)
let printexc_escaped path =
  let quoted = Printf.sprintf "%S" path in
  String.sub quoted 1 (String.length quoted - 2)

(* Every form of a host root a reason could carry: the root as built, its
   realpath, and each of those as Printexc writes it. *)
let host_path_forms ~base_path ~config_root =
  let real p = try Unix.realpath p with Unix.Unix_error _ -> p in
  List.concat_map
    (fun (label, path) ->
      [ (label, path); (label ^ " escaped", printexc_escaped path) ])
    [
      ("config_root", config_root);
      ("config_root realpath", real config_root);
      ("base_path", base_path);
      ("base_path realpath", real base_path);
    ]

let save_patch_answer ~config ~caller ~id ~toml =
  exec_ok ~config ~caller
    ~variables_json:(`Assoc [ ("id", `String id); ("toml", `String toml) ])
    {|mutation SavePatch($id: String!, $toml: String!) {
        savePatch(id: $id, toml: $toml) {
          __typename
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
          ... on PatchStorageFailure { reason }
        }
      }|}
  |> gql_member "data" |> gql_member "savePatch"

let delete_patch_answer ~config ~caller ~id =
  exec_ok ~config ~caller
    ~variables_json:(`Assoc [ ("id", `String id) ])
    {|mutation DeletePatch($id: String!) {
        deletePatch(id: $id) {
          __typename
          ... on PatchNotFound { id }
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
          ... on PatchStorageFailure { reason }
        }
      }|}
  |> gql_member "data" |> gql_member "deletePatch"

(* The typename is checked by name: a query that only leaves
   PatchValidationFailure out would also pass on a server that has no
   PatchStorageFailure. *)
let check_answer ~label ~typename ~reason answer =
  Alcotest.(check string)
    (label ^ ": typename") typename
    (gql_string (gql_member "__typename" answer));
  Alcotest.(check string)
    (label ^ ": reason") reason
    (gql_string (gql_member "reason" answer))

let check_reason_hides ~label ~forms reason =
  List.iter
    (fun (form, path) ->
      Alcotest.(check bool)
        (Printf.sprintf "%s: reason omits host %s" label form)
        false
        (text_holds ~needle:path reason))
    forms

let probe_patch_toml ~name ~enabled ~cover =
  Printf.sprintf
    "[patch]\nname = %S\ndescription = \"\"\nenabled = %b\n\
     operator_authority = false\n%s\n\
     [[cables]]\nid = \"c1\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
    name enabled
    (match cover with None -> "" | Some c -> Printf.sprintf "cover = %S\n" c)

(* #58023: the server's disk fails at two steps, and a writer who is not the
   operator reads only the step and the patch id for each. The workspace path
   holds Korean letters, so Printexc writes it escaped, and both the raw and
   the escaped forms are looked for in the decoded reason.

   - Read: a directory sits where patches/io-probe.toml should be, so the
     stored file cannot be read. savePatch and deletePatch both stop there;
     the system error is written with %s.
   - Write: the patches directory takes no new files (mode 0555), so the
     save of a new patch reaches the atomic write and fails creating its
     temporary file. That error comes from Printexc, which writes the path
     with %S.

   The operator reads the same refusals with the system error. *)
let test_patchbay_save_patch_io_failure_is_not_validation_and_hides_host_paths
    () =
  with_workspace_under "\xec\xa0\x95\xec\x8b\x9d" @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let forms = host_path_forms ~base_path ~config_root in
  Alcotest.(check bool)
    "Printexc escapes this workspace path" false
    (String.equal (printexc_escaped base_path) base_path);
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let patches = Filename.concat config_root "patches" in
  (* Read step. *)
  Fs_compat.mkdir_p (Filename.concat patches "io-probe.toml");
  let probe_toml = probe_patch_toml ~name:"IO Probe" ~enabled:true ~cover:None in
  let worker_save =
    save_patch_answer ~config ~caller:worker ~id:"io-probe" ~toml:probe_toml
  in
  check_answer ~label:"worker savePatch over an unreadable stored patch"
    ~typename:"PatchStorageFailure"
    ~reason:
      "the server could not read the stored patch file, so patch 'io-probe' \
       was not saved"
    worker_save;
  check_reason_hides ~label:"worker savePatch" ~forms
    (gql_string (gql_member "reason" worker_save));
  let worker_delete = delete_patch_answer ~config ~caller:worker ~id:"io-probe" in
  check_answer ~label:"worker deletePatch of an unreadable stored patch"
    ~typename:"PatchStorageFailure"
    ~reason:
      "the server could not read the stored patch file, so patch 'io-probe' \
       was not deleted"
    worker_delete;
  check_reason_hides ~label:"worker deletePatch" ~forms
    (gql_string (gql_member "reason" worker_delete));
  let real_config_root =
    try Unix.realpath config_root with Unix.Unix_error _ -> config_root
  in
  List.iter
    (fun (label, answer) ->
      Alcotest.(check string)
        (label ^ " is PatchStorageFailure") "PatchStorageFailure"
        (gql_string (gql_member "__typename" answer));
      let reason = gql_string (gql_member "reason" answer) in
      Alcotest.(check bool)
        (label ^ " keeps the host config_root") true
        (text_holds ~needle:config_root reason
        || text_holds ~needle:real_config_root reason))
    [
      ( "operator savePatch over an unreadable stored patch",
        save_patch_answer ~config ~caller:admin ~id:"io-probe" ~toml:probe_toml
      );
      ( "operator deletePatch of an unreadable stored patch",
        delete_patch_answer ~config ~caller:admin ~id:"io-probe" );
    ];
  (* Write step. *)
  let write_toml = probe_patch_toml ~name:"IO Write" ~enabled:false ~cover:None in
  Unix.chmod patches 0o555;
  Fun.protect
    ~finally:(fun () -> try Unix.chmod patches 0o755 with Unix.Unix_error _ -> ())
    (fun () ->
      let worker_write =
        save_patch_answer ~config ~caller:worker ~id:"io-write" ~toml:write_toml
      in
      check_answer ~label:"worker savePatch into a read-only patches directory"
        ~typename:"PatchStorageFailure"
        ~reason:
          "the server could not write the patch file, so patch 'io-write' was \
           not saved"
        worker_write;
      check_reason_hides ~label:"worker savePatch write" ~forms
        (gql_string (gql_member "reason" worker_write));
      let admin_write =
        save_patch_answer ~config ~caller:admin ~id:"io-write" ~toml:write_toml
      in
      Alcotest.(check string)
        "operator savePatch into a read-only patches directory is \
         PatchStorageFailure"
        "PatchStorageFailure"
        (gql_string (gql_member "__typename" admin_write));
      let admin_reason = gql_string (gql_member "reason" admin_write) in
      Alcotest.(check bool)
        (Printf.sprintf
           "operator write reason carries the Printexc-escaped config_root: %s"
           admin_reason)
        true
        (text_holds ~needle:(printexc_escaped config_root) admin_reason
        || text_holds ~needle:(printexc_escaped real_config_root) admin_reason));
  Alcotest.(check bool)
    "io-write.toml is not written" false
    (Sys.file_exists (Filename.concat patches "io-write.toml"))

(* #58023: a stored patch that does not parse refuses a Keeper's save and
   delete. The parse error quotes the file's values, here a cover that names
   a host path, so the Keeper reads only the patch id. *)
let test_patchbay_keeper_refusal_over_unparsable_patch_quotes_no_stored_value
    () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let patches = Filename.concat config_root "patches" in
  Fs_compat.mkdir_p patches;
  let host_cover = "file://" ^ base_path ^ "/cover.png" in
  let stored_path = Filename.concat patches "io-cover.toml" in
  write_raw stored_path
    (probe_patch_toml ~name:"IO Cover" ~enabled:true ~cover:(Some host_cover));
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let forms =
    ("stored cover", host_cover) :: host_path_forms ~base_path ~config_root
  in
  let worker_save =
    save_patch_answer ~config ~caller:worker ~id:"io-cover"
      ~toml:(probe_patch_toml ~name:"IO Cover" ~enabled:true ~cover:None)
  in
  check_answer ~label:"worker savePatch over an unparsable stored patch"
    ~typename:"PatchAuthorityDenied"
    ~reason:
      "stored patch 'io-cover' does not parse, so only the Operator may \
       overwrite it"
    worker_save;
  check_reason_hides ~label:"worker savePatch" ~forms
    (gql_string (gql_member "reason" worker_save));
  let worker_delete = delete_patch_answer ~config ~caller:worker ~id:"io-cover" in
  check_answer ~label:"worker deletePatch of an unparsable stored patch"
    ~typename:"PatchAuthorityDenied"
    ~reason:
      "stored patch 'io-cover' does not parse, so only the Operator may \
       delete it"
    worker_delete;
  check_reason_hides ~label:"worker deletePatch" ~forms
    (gql_string (gql_member "reason" worker_delete));
  Alcotest.(check bool)
    "the stored patch is still on disk" true (Sys.file_exists stored_path)

let test_patchbay_cross_patch_cycle_enforcement () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let make_named_worker name =
    let user_id = id_or_fail "user_id" (Authz_types.User_id.of_string name) in
    {
      (make_worker_caller ~narrowing:Auth.Unnarrowed ()) with
      Auth_gate.principal = Authz_types.Principal.Human user_id;
    }
  in
  let alice = make_named_worker "alice" in
  let bob = make_named_worker "bob" in
  let has_substr ~needle text =
    let nlen = String.length needle and tlen = String.length text in
    let rec loop i =
      if i > tlen - nlen then false
      else if String.equal (String.sub text i nlen) needle then true
      else loop (i + 1)
    in
    nlen = 0 || (tlen >= nlen && loop 0)
  in
  let save_mut =
    {|mutation SavePatch($id: String!, $toml: String!) {
        savePatch(id: $id, toml: $toml) {
          __typename
          ... on SavePatchSuccess { patch { id enabled } }
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
        }
      }|}
  in
  let run_save ~caller ~id ~toml =
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("id", `String id); ("toml", `String toml) ])
      save_mut
    |> gql_member "data" |> gql_member "savePatch"
  in
  let p1_toml ~enabled =
    Printf.sprintf
      "[patch]\nname = \"P1\"\nenabled = %b\noperator_authority = false\n\n\
       [[cables]]\nid = \"ab\"\nfrom = \"addon:r/a.out.x\"\n\
       to = \"addon:r/b.in.refresh\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n"
      enabled
  in
  let p2_toml ~enabled =
    Printf.sprintf
      "[patch]\nname = \"P2\"\nenabled = %b\noperator_authority = false\n\n\
       [[cables]]\nid = \"ba\"\nfrom = \"addon:r/b.out.y\"\n\
       to = \"addon:r/a.in.refresh\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n"
      enabled
  in
  let p3_toml =
    "[patch]\nname = \"P3\"\nenabled = true\noperator_authority = false\n\n\
     [[cables]]\nid = \"tk\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alice.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"
  in
  (* 1. Keeper alice saves enabled p1 -> SavePatchSuccess *)
  let r1 = run_save ~caller:alice ~id:"p1" ~toml:(p1_toml ~enabled:true) in
  Alcotest.(check string)
    "alice saves enabled p1" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r1));
  (* 2. Keeper bob saves enabled p2 closing turnless cycle -> PatchValidationFailure naming 'p1' *)
  let r2 = run_save ~caller:bob ~id:"p2" ~toml:(p2_toml ~enabled:true) in
  Alcotest.(check string)
    "bob blocked saving cyclic enabled p2" "PatchValidationFailure"
    (gql_string (gql_member "__typename" r2));
  Alcotest.(check bool)
    "p2 refusal mentions 'p1'" true
    (has_substr ~needle:"'p1'" (gql_string (gql_member "reason" r2)));
  (* 3. Keeper bob saves disabled p2 -> SavePatchSuccess (disabling skips union check) *)
  let r2_off = run_save ~caller:bob ~id:"p2" ~toml:(p2_toml ~enabled:false) in
  Alcotest.(check string)
    "bob saves disabled p2" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r2_off));
  (* 4. Keeper bob toggling p2 to enabled = true -> PatchValidationFailure naming 'p1' *)
  let r2_on = run_save ~caller:bob ~id:"p2" ~toml:(p2_toml ~enabled:true) in
  Alcotest.(check string)
    "bob blocked re-enabling cyclic p2" "PatchValidationFailure"
    (gql_string (gql_member "__typename" r2_on));
  Alcotest.(check bool)
    "p2 re-enable refusal mentions 'p1'" true
    (has_substr ~needle:"'p1'" (gql_string (gql_member "reason" r2_on)));
  (* 5. Offline cyclic p1.toml + p2.toml quarantined in Query.patchbay.refusedPatches *)
  let r3 = run_save ~caller:alice ~id:"p3" ~toml:p3_toml in
  Alcotest.(check string)
    "alice saves unrelated p3" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r3));
  let patches_dir = Filename.concat config_root "patches" in
  write_raw (Filename.concat patches_dir "p2.toml") (p2_toml ~enabled:true);
  let snap =
    exec_ok ~config ~caller:alice
      "{ patchbay { patches { id } refusedPatches { idOrFile reason detail } } }"
    |> gql_member "data" |> gql_member "patchbay"
  in
  let active_ids =
    snap |> gql_member "patches" |> gql_list
    |> List.map (fun row -> gql_string (gql_member "id" row))
    |> List.sort String.compare
  in
  Alcotest.(check (list string))
    "offline cycle leaves only p3 active" [ "p3" ] active_ids;
  let refused = snap |> gql_member "refusedPatches" |> gql_list in
  let find_refused id =
    List.find_opt
      (fun row -> String.equal (gql_string (gql_member "idOrFile" row)) id)
      refused
  in
  (match find_refused "p1" with
  | Some row ->
      Alcotest.(check string)
        "p1 reason is invalid_graph" "invalid_graph"
        (gql_string (gql_member "reason" row));
      Alcotest.(check bool)
        "p1 detail mentions 'p2'" true
        (has_substr ~needle:"'p2'" (gql_string (gql_member "detail" row)))
  | None -> Alcotest.fail "expected offline p1 in refusedPatches");
  (match find_refused "p2" with
  | Some row ->
      Alcotest.(check string)
        "p2 reason is invalid_graph" "invalid_graph"
        (gql_string (gql_member "reason" row));
      Alcotest.(check bool)
        "p2 detail mentions 'p1'" true
        (has_substr ~needle:"'p1'" (gql_string (gql_member "detail" row)))
  | None -> Alcotest.fail "expected offline p2 in refusedPatches");
  (* 6. Disabling quarantined p1 via savePatch breaks offline cycle and restores p2 *)
  let r1_off = run_save ~caller:alice ~id:"p1" ~toml:(p1_toml ~enabled:false) in
  Alcotest.(check string)
    "alice disables quarantined p1" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r1_off));
  let snap_after =
    exec_ok ~config ~caller:alice
      "{ patchbay { patches { id } refusedPatches { idOrFile } } }"
    |> gql_member "data" |> gql_member "patchbay"
  in
  let active_after =
    snap_after |> gql_member "patches" |> gql_list
    |> List.map (fun row -> gql_string (gql_member "id" row))
    |> List.sort String.compare
  in
  Alcotest.(check (list string))
    "all patches restored after disabling p1" [ "p1"; "p2"; "p3" ] active_after;
  Alcotest.(check int)
    "no refusedPatches remain" 0
    (List.length (snap_after |> gql_member "refusedPatches" |> gql_list))

(* 18a. The operator's editors do not open the definition of a person's
        Keeper: an Admin neither reads it through configSchema nor seats its
        Keeper in a group, which would add the group's instructions. *)
let test_a_persons_definition_is_not_opened () =
  with_workspace @@ fun ~base_path ~config ->
  Masc_test_rbac_fixture.with_fixture ~base_path @@ fun fx ->
  let person = "kp-graphql-person" in
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"graphql-person" ~engine_name:person;
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p keepers_dir;
  let path = Filename.concat keepers_dir (person ^ ".toml") in
  let written = "[keeper]\ninstructions = \"Only my owner reads this.\"\n" in
  write_raw path written;
  let caller = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let read =
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("target", `String ("keeper:" ^ person)) ])
      "query($target: String!) { configSchema(target: $target) { __typename } }"
  in
  Alcotest.(check int)
    "configSchema refuses" 1
    (List.length (gql_list (gql_member "errors" read)));
  let seated =
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("keeperName", `String person) ])
      {|mutation($keeperName: String!) {
          setKeeperGroup(keeperName: $keeperName, groupId: null) { __typename } }|}
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "setKeeperGroup refuses" "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" seated));
  Alcotest.(check string)
    "the definition is as it was" written
    (In_channel.with_open_bin path In_channel.input_all)

let test_patchbay_archetype_and_cover_roundtrip () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let save_mutation =
    {|mutation($id: String!, $toml: String!) {
        savePatch(id: $id, toml: $toml) {
          __typename
          ... on SavePatchSuccess {
            patch { id archetype cover authority { __typename } toml }
          }
          ... on PatchValidationFailure { reason }
          ... on PatchAuthorityDenied { reason }
        }
      }|}
  in
  let run_save id toml =
    exec_ok ~config ~caller:worker ~allow_mutations:true
      ~variables_json:(`Assoc [ ("id", `String id); ("toml", `String toml) ])
      save_mutation
    |> gql_member "data" |> gql_member "savePatch"
  in
  (* Non-admin keeper can set optional archetype + slug cover without operator_authority. *)
  let slug_toml =
    "[patch]\nname = \"IT Studio\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\narchetype = \"pipeline\"\ncover = \"it-studio\"\n"
  in
  let r1 = run_save "it-studio" slug_toml in
  Alcotest.(check string)
    "slug cover saves without operator authority" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r1));
  let p1 = gql_member "patch" r1 in
  Alcotest.(check (option string))
    "archetype projects to PIPELINE" (Some "PIPELINE")
    (gql_string_opt (gql_member "archetype" p1));
  Alcotest.(check (option string))
    "cover projects to slug" (Some "it-studio")
    (gql_string_opt (gql_member "cover" p1));
  (* Safe same-origin root-relative asset path round-trips as well. *)
  let path_toml =
    "[patch]\nname = \"Goal Campaign\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\narchetype = \"goal\"\n\
     cover = \"/assets/lanes/custom.webp\"\n"
  in
  let r2 = run_save "goal-campaign" path_toml in
  Alcotest.(check string)
    "root-relative cover saves" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r2));
  (* Absent archetype/cover yield null. *)
  let plain_toml =
    "[patch]\nname = \"Plain\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n"
  in
  let r3 = run_save "plain-lane" plain_toml in
  Alcotest.(check string)
    "omitted archetype/cover saves" "SavePatchSuccess"
    (gql_string (gql_member "__typename" r3));
  let snap =
    exec_ok ~config ~allow_mutations:false
      {|{ patchbay { patches { id archetype cover } } }|}
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches"
    |> gql_list
  in
  let find_patch id =
    List.find (fun p -> String.equal (gql_string (gql_member "id" p)) id) snap
  in
  let q1 = find_patch "it-studio" in
  Alcotest.(check (option string))
    "Query.patchbay archetype PIPELINE" (Some "PIPELINE")
    (gql_string_opt (gql_member "archetype" q1));
  Alcotest.(check (option string))
    "Query.patchbay cover it-studio" (Some "it-studio")
    (gql_string_opt (gql_member "cover" q1));
  let q2 = find_patch "goal-campaign" in
  Alcotest.(check (option string))
    "Query.patchbay archetype GOAL" (Some "GOAL")
    (gql_string_opt (gql_member "archetype" q2));
  Alcotest.(check (option string))
    "Query.patchbay cover path" (Some "/assets/lanes/custom.webp")
    (gql_string_opt (gql_member "cover" q2));
  let q3 = find_patch "plain-lane" in
  Alcotest.(check (option string))
    "Query.patchbay omitted archetype is null" None
    (gql_string_opt (gql_member "archetype" q3));
  Alcotest.(check (option string))
    "Query.patchbay omitted cover is null" None
    (gql_string_opt (gql_member "cover" q3));
  (* Reject unsafe covers (external scheme, protocol-relative, traversal) and unknown archetype. *)
  List.iter
    (fun (label, bad_toml) ->
      let res = run_save "bad-meta" bad_toml in
      Alcotest.(check string)
        (label ^ " rejected as PatchValidationFailure")
        "PatchValidationFailure"
        (gql_string (gql_member "__typename" res)))
    [ ( "https cover"
      , "[patch]\nname = \"Bad\"\ndescription = \"\"\nenabled = true\n\
         operator_authority = false\ncover = \"https://evil.example/x.png\"\n" )
    ; ( "protocol-relative cover"
      , "[patch]\nname = \"Bad\"\ndescription = \"\"\nenabled = true\n\
         operator_authority = false\ncover = \"//evil.example/x.png\"\n" )
    ; ( "traversal cover"
      , "[patch]\nname = \"Bad\"\ndescription = \"\"\nenabled = true\n\
         operator_authority = false\ncover = \"../bad\"\n" )
    ; ( "unknown archetype"
      , "[patch]\nname = \"Bad\"\ndescription = \"\"\nenabled = true\n\
         operator_authority = false\narchetype = \"invalid\"\n" )
    ];
  (* deletePatch on a fresh workspace without config_root returns PatchNotFound
     without creating stray config directories. *)
  let fresh_base = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir fresh_base)
    (fun () ->
      let fresh_cfg = Workspace_utils.default_config fresh_base in
      let fresh_root =
        Config_dir_resolver.config_root_path_for_base_path ~base_path:fresh_base
      in
      let del_res =
        exec_ok ~config:fresh_cfg ~caller:worker ~allow_mutations:true
          {|mutation { deletePatch(id: "absent") { __typename ... on PatchNotFound { id } } }|}
        |> gql_member "data" |> gql_member "deletePatch"
      in
      Alcotest.(check string)
        "deletePatch without config_root returns PatchNotFound" "PatchNotFound"
        (gql_string (gql_member "__typename" del_res));
      Alcotest.(check bool)
        "deletePatch does not create stray config_root" false
        (Sys.file_exists fresh_root))

(* The rows of patch saves and deletions, oldest first: the action, the
   account, the patch and why nothing was written. *)
let patch_rows config =
  let module Rows = Masc_test_deps.Audit_rows in
  Rows.read config
  |> List.filter (fun row ->
    List.exists
      (fun action -> Rows.has_action (Masc.Audit_log.Patch action) row)
      [ Masc.Audit_log.Save_patch; Masc.Audit_log.Delete_patch ])
  |> List.map (fun (row : Rows.row) ->
    ( row.action
    , row.agent_id
    , Yojson.Safe.to_string row.details
    , match row.outcome with
      | Masc.Audit_log.Success -> "done"
      | Masc.Audit_log.Deferred -> "deferred"
      | Masc.Audit_log.Failure reason -> reason ))

(* A deleted patch leaves no file, so the audit rows alone say who removed it
   and who was refused. No row carries the document. *)
let test_patch_changes_name_who_made_them () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let caller id role =
    { (make_worker_caller ~narrowing:Auth.Unnarrowed ()) with
      Auth_gate.principal =
        Authz_types.Principal.Human
          (id_or_fail "user_id" (Authz_types.User_id.of_string id))
    ; role
    }
  in
  let owner = caller "user-owner" Masc_domain.Worker in
  let other = caller "user-other" Masc_domain.Worker in
  let operator = caller "user-operator" Masc_domain.Admin in
  let secret = "text of the document" in
  let toml =
    Printf.sprintf
      "[patch]\nname = \"Wire\"\ndescription = %S\nenabled = true\n\
       operator_authority = false\n\n\
       [[cables]]\nid = \"c1\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
       to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n"
      secret
  in
  let typename field answer =
    answer |> gql_member "data" |> gql_member field |> gql_member "__typename"
    |> gql_string
  in
  let save ?(id = "wire") ?(toml = toml) caller =
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("id", `String id); ("toml", `String toml) ])
      {|mutation($id: String!, $toml: String!) {
          savePatch(id: $id, toml: $toml) { __typename } }|}
    |> typename "savePatch"
  in
  let delete ?(revision = `Null) caller =
    exec_ok ~config ~caller
      ~variables_json:(`Assoc [ ("revision", revision) ])
      {|mutation($revision: String) {
          deletePatch(id: "wire", expectedRevision: $revision) { __typename } }|}
    |> typename "deletePatch"
  in
  let answers =
    List.map
      (fun ask -> ask ())
      [ (fun () -> save owner)
      ; (fun () -> save other)
      ; (fun () -> save ~id:secret owner)
      ; (fun () -> save ~toml:secret owner)
      ; (fun () -> delete other)
      ; (fun () -> delete ~revision:(`String (String.make 64 '0')) operator)
      ; (fun () -> delete operator)
      ; (fun () -> delete operator)
      ]
  in
  Alcotest.(check (list string)) "what each caller is answered"
    [ "SavePatchSuccess"; "PatchAuthorityDenied"; "PatchValidationFailure"
    ; "PatchValidationFailure"; "PatchAuthorityDenied"; "PatchRevisionConflict"
    ; "DeletePatchSuccess"; "PatchNotFound"
    ]
    answers;
  let wire = {|{"patch_id":"wire"}|} in
  let row = Alcotest.(pair (pair string string) (pair string string)) in
  Alcotest.(check (list row)) "one row for each, by the account that asked"
    [ (("patch_save", "user-owner"), (wire, "done"))
    ; (("patch_save", "user-other"), (wire, "not_allowed"))
    ; (("patch_save", "user-owner"), ("{}", "invalid"))
    ; (("patch_save", "user-owner"), (wire, "invalid"))
    ; (("patch_delete", "user-other"), (wire, "not_allowed"))
    ; (("patch_delete", "user-operator"), (wire, "changed_since_read"))
    ; (("patch_delete", "user-operator"), (wire, "done"))
    ; (("patch_delete", "user-operator"), (wire, "not_stored"))
    ]
    (List.map
       (fun (action, actor, details, outcome) -> ((action, actor), (details, outcome)))
       (patch_rows config))

let suites =
  let open Alcotest in
  [ ( "patchbay patches"
    , [ test_case "savePatch and deletePatch validation and 2-tier authority"
            `Quick test_patchbay_save_and_delete_patch_authority
      ; test_case "savePatch names the wiring laws an enabled patch breaks" `Quick
            test_patchbay_save_names_the_wiring_laws_it_refuses
      ; test_case "a tool cable names a Keeper that exists" `Quick
            test_patchbay_tool_cable_names_a_keeper_that_exists
      ; test_case "a judge asks an order that is loaded" `Quick
            test_patchbay_judge_asks_a_loaded_order
      ; Alcotest.test_case "Panel preset template survives a directed edit and GraphQL save"
            `Quick test_patchbay_panel_template_edit_and_save
      ; test_case "a patchbay mutation announces only what it stores"
            `Quick test_patchbay_mutations_announce_only_what_they_store
      ; test_case "patch creation, replacement, repair and deletion respect the version read"
            `Quick test_patchbay_save_create_only
      ; test_case "a patch save, a deletion and a refusal name who asked"
            `Quick test_patch_changes_name_who_made_them
      ; test_case
            "savePatch and deletePatch storage failure is PatchStorageFailure \
             without host paths"
            `Quick
            test_patchbay_save_patch_io_failure_is_not_validation_and_hides_host_paths
      ; test_case
            "a Keeper's refusal over an unparsable stored patch quotes no \
             stored value"
            `Quick
            test_patchbay_keeper_refusal_over_unparsable_patch_quotes_no_stored_value
      ; test_case "cross-patch turnless cycle refusal and offline quarantine"
            `Quick test_patchbay_cross_patch_cycle_enforcement
      ; test_case "a person's definition is not opened"
            `Quick test_a_persons_definition_is_not_opened
      ; test_case "patch archetype/cover round-trip, validation, and lock-safe delete"
            `Quick test_patchbay_archetype_and_cover_roundtrip
      ] )
  ]

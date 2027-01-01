(** The instructions of a Keeper's group in its System prompt: a member reads
    them behind its role. RFC-keeper-group-is-a-config-file-that-names-its-goals
    D5 also asks for a prompt block id of their own; that is not part of this. *)

open Alcotest

module Prompt = Masc.Keeper_unified_prompt
module Declared = Masc.Keeper_declared_instructions
module KTP = Masc.Keeper_types_profile

(* The shared Keeper prompt identifies the repository root from a Dune sandbox. *)
let has_repo_prompts root =
  Sys.file_exists (Filename.concat root "config/prompts/keeper.md")

let repo_root () =
  match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root when has_repo_prompts root -> root
  | _ ->
    let rec ascend path =
      if has_repo_prompts path then path
      else
        let parent = Filename.dirname path in
        if String.equal parent path then Sys.getcwd () else ascend parent
    in
    ascend (Sys.getcwd ())

let with_repo_prompt_config f =
  let root = repo_root () in
  let prompts_dir = Filename.concat (Filename.concat root "config") "prompts" in
  Fun.protect
    ~finally:(fun () -> Prompt_registry.clear ())
    (fun () ->
      Prompt_registry.clear ();
      Prompt_registry.set_markdown_dir prompts_dir;
      Masc.Prompt_defaults.init ();
      f ())

let meta : Masc.Keeper_meta_contract.keeper_meta =
  let json =
    `Assoc
      [ "name", `String "group-prompt-keeper"
      ; "trace_id", `String "test-trace-group-prompt"
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok m -> m
  | Error e -> failwith ("meta_of_json failed: " ^ e)

let contains ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec loop i =
    if i + n > h then false
    else if String.sub haystack i n = needle then true
    else loop (i + 1)
  in
  loop 0

let must_id raw =
  match Patchbay_first_class.validate_slug raw with
  | Ok id -> id
  | Error msg -> failf "expected valid group id %S: %s" raw msg

let group ?(name = "Builders") instructions : Keeper_group_config.t =
  {
    id = must_id "builders";
    name;
    description = "";
    instructions;
    goals = [];
    required_identities = [];
    checks = [];
  }

let profile_defaults =
  { KTP.empty_keeper_profile_defaults with instructions = Some "role text" }

let system ~group =
  Prompt.render_system_prompt ~workspace_root:"/prompt-fixture" ~meta ~profile_defaults
    ~group:(Declared.Standalone group) []

let test_member_reads_group_instructions_behind_the_role () =
  with_repo_prompt_config @@ fun () ->
  let rendered = system ~group:(Some (group "Take the task the signal names.")) in
  check bool "group instructions follow the role" true
    (contains
       ~needle:
         "<role>\nrole text\n</role>\n<group name=\"Builders\">\nTake the task the signal \
          names.\n</group>"
       rendered)

let test_group_name_is_escaped () =
  with_repo_prompt_config @@ fun () ->
  let rendered = system ~group:(Some (group ~name:"R&D \"core\"" "Ship it.")) in
  check bool "raw name is not in the tag" false
    (contains ~needle:"<group name=\"R&D \"core\"\">" rendered);
  check bool "group body is rendered" true (contains ~needle:"\nShip it.\n</group>" rendered)

(* The group file is read under the config root the resolver gives for the
   workspace, [<base_path>/.masc/config]. *)
let temp_dir () =
  let dir = Filename.temp_file "test_keeper_group_prompt_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let with_group_file ?(definition = group "Take the task.") f =
  let base_path = temp_dir () in
  let config_root = Config_dir_resolver.base_path_config_root ~cwd:base_path base_path in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_path with Sys_error _ | Unix.Unix_error _ -> ())
    (fun () ->
      Unix.mkdir (Filename.dirname config_root) 0o755;
      Unix.mkdir config_root 0o755;
      (match Keeper_group_config.save_atomic ~config_root definition with
       | Ok () -> ()
       | Error msg -> failf "save_atomic failed: %s" msg);
      f base_path)

let declared raw_group =
  { KTP.empty_keeper_profile_defaults with group = raw_group }

let reference_lists rendered =
  String.split_on_char '\n' rendered
  |> List.filter_map (fun line ->
    match Yojson.Safe.from_string line with
    | `List (_ :: _ as ids) -> Some (List.map Yojson.Safe.Util.to_string ids)
    | _ | exception Yojson.Json_error _ -> None)

let test_goal_references_follow_the_declared_group () =
  with_repo_prompt_config @@ fun () ->
  let goals = [ "goal-42"; "goal,7"; "team-\"west\""; "r&d</group>\n2027" ] in
  let definition = { (group "") with goals } in
  with_group_file ~definition @@ fun base_path ->
  let read membership =
    let rendered = system ~group:(Declared.group ~base_path (declared membership)) in
    reference_lists rendered
  in
  check (list (list string)) "membership brings the IDs even without instructions"
    [goals] (read (Some "builders"));
  check (list (list string)) "the same Keeper outside the group inherits no IDs"
    [] (read None);
  let override = "operator-layout-351" in
  (match Prompt_registry.set_override Prompt_names.keeper_group_goals override with
   | Ok () -> ()
   | Error detail -> fail detail);
  let created = system ~group:(Some definition) in
  check bool "creation retains an older operator override without a variable" true
    (contains ~needle:override created);
  check (list (list string)) "creation still supplies the declaration" [goals]
    (reference_lists created);
  let config_root = Config_dir_resolver.base_path_config_root ~cwd:base_path base_path in
  let update goals =
    match Keeper_group_config.save_atomic ~config_root { definition with goals } with
    | Error detail -> fail detail
    | Ok () -> read (Some "builders")
  in
  check (list (list string)) "replacing the list drops the old references"
    [["campaign-next"]] (update ["campaign-next"]);
  check (list (list string)) "an empty declaration offers no goals" [] (update [])

let test_a_turn_uses_one_group_revision () =
  with_repo_prompt_config @@ fun () ->
  let first = { (group "owner-a") with goals = [ "project-a" ] } in
  let next = { (group "owner-b") with goals = [ "project-b" ] } in
  with_group_file ~definition:first @@ fun base_path ->
  let profile_defaults = { profile_defaults with group = Some "builders" } in
  let capture () = Declared.for_turn ~base_path profile_defaults in
  let captured = capture () in
  let config_root = Config_dir_resolver.base_path_config_root ~cwd:base_path base_path in
  (match Keeper_group_config.save_atomic ~config_root next with
   | Ok () -> ()
   | Error msg -> fail msg);
  (* The declaration changed between World preparation and issuing the System. *)
  let assert_turn snapshot (expected : Keeper_group_config.t) excluded =
    let base =
      Prompt.render_system_prompt ~workspace_root:base_path ~meta ~profile_defaults
        ~group:(Declared.With_world snapshot) []
    in
    check bool "captured owner" true (contains ~needle:expected.instructions base);
    check bool "no owner from the other revision" false (contains ~needle:excluded base);
    check (list (list string)) "no second catalog in the role or group" [] (reference_lists base);
    let module Direct = Masc.Keeper_direct_turn_context in
    let context =
      Direct.prepare ~direct_input_source:None ~group_goals:(Declared.goal_ids snapshot)
        ~active_goal_summaries:(Ok [])
        ~current_task:Masc.Keeper_world_observation_inputs.No_current_task
        ~workspace_memory:Masc.Workspace_memory_ledger.Missing
        ~wiki_contents:Masc.Keeper_wiki_contents.Off ~lane_updates:(Ok (`List []))
        ~approval_authority_text:"" ~recent_direct_conversation_text:""
        ~telemetry_feedback_text:"" ~turn_instructions_text:"" ()
    in
    let partition = Direct.project_partition context ~workspace_memory_access:None in
    let module Layers = Masc.Keeper_context_layers in
    let catalog, _ = Layers.partition_layer Layers.Active_goals partition in
    check (list (list string)) "only this revision's reference survives an empty catalog"
      [expected.goals] (reference_lists (Layers.text catalog))
  in
  assert_turn captured first next.instructions;
  assert_turn (capture ()) next first.instructions

let test_member_group_reads_the_named_file () =
  with_group_file @@ fun base_path ->
  match Declared.group ~base_path (declared (Some "builders")) with
  | Some group ->
    check string "instructions" "Take the task." group.Keeper_group_config.instructions
  | None -> fail "expected the builders group"

let test_member_group_is_none_without_a_readable_group () =
  with_repo_prompt_config @@ fun () ->
  with_group_file @@ fun base_path ->
  let new_team = { (group "incoming-owner") with id = must_id "ghost"; goals = ["incoming-id"] } in
  let capture raw =
    let profile = declared raw in
    profile, Declared.for_turn ~base_path profile
  in
  let missing = capture (Some "ghost") in
  let config_root = Config_dir_resolver.base_path_config_root ~cwd:base_path base_path in
  (match Keeper_group_config.save_atomic ~config_root new_team with
   | Ok () -> ()
   | Error msg -> fail msg);
  let none label (profile_defaults, snapshot) =
    let rendered =
      Prompt.render_system_prompt ~workspace_root:base_path ~meta ~profile_defaults
        ~group:(Declared.With_world snapshot) []
    in
    check bool label false (contains ~needle:new_team.instructions rendered);
    check (list string) label [] (Declared.goal_ids snapshot)
  in
  none "no group declared" (capture None);
  none "a file created after observation waits for the next turn" missing;
  none "stored value is not a group id" (capture (Some "Bad Slug"));
  let _, fresh = capture (Some "ghost") in
  check (list string) "a fresh turn sees the newly configured Goal"
    new_team.goals (Declared.goal_ids fresh)

let () =
  run "keeper_group_instructions_prompt"
    [ ( "system prompt"
      , [ test_case "member reads group instructions behind the role" `Quick
            test_member_reads_group_instructions_behind_the_role
        ; test_case "group name is escaped" `Quick test_group_name_is_escaped
        ] )
    ; ( "member group"
      , [ test_case "reads the named file" `Quick test_member_group_reads_the_named_file
        ; test_case "project goals follow membership and edits" `Quick
            test_goal_references_follow_the_declared_group
        ; test_case "editing the group during preparation cannot mix revisions" `Quick
            test_a_turn_uses_one_group_revision
        ; test_case "none without a readable group" `Quick
            test_member_group_is_none_without_a_readable_group
        ] )
    ]

(** The instructions of a Keeper's group in its System prompt: a member reads
    them behind its role. RFC-keeper-group-is-a-config-file-that-names-its-goals
    D5 also asks for a prompt block id of their own; that is not part of this. *)

open Alcotest

module Prompt = Masc.Keeper_unified_prompt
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

let restore_env name = function
  | Some value -> Unix.putenv name value
  | None -> Unix.putenv name ""

let with_repo_prompt_config f =
  let root = repo_root () in
  let config_dir = Filename.concat root "config" in
  let prompts_dir = Filename.concat config_dir "prompts" in
  let original_config = Sys.getenv_opt "MASC_CONFIG_DIR" in
  Fun.protect
    ~finally:(fun () ->
      restore_env "MASC_CONFIG_DIR" original_config;
      Config_dir_resolver.reset ();
      Prompt_registry.clear ())
    (fun () ->
      Unix.putenv "MASC_CONFIG_DIR" config_dir;
      Config_dir_resolver.reset ();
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
    ~group []

let test_member_reads_group_instructions_behind_the_role () =
  with_repo_prompt_config @@ fun () ->
  let rendered = system ~group:(Some (group "Take the task the signal names.")) in
  check bool "group instructions follow the role" true
    (contains
       ~needle:
         "<role>\nrole text\n</role>\n<group name=\"Builders\">\nTake the task the signal \
          names.\n</group>"
       rendered)

let test_keeper_in_no_group_reads_no_group_block () =
  with_repo_prompt_config @@ fun () ->
  let rendered = system ~group:None in
  check bool "role is rendered" true (contains ~needle:"<role>\nrole text\n</role>" rendered);
  check bool "no group tag" false (contains ~needle:"<group" rendered)

let test_blank_group_instructions_render_nothing () =
  with_repo_prompt_config @@ fun () ->
  let rendered = system ~group:(Some (group "  \n ")) in
  check bool "no group tag" false (contains ~needle:"<group" rendered)

(* A member starts a check by its name, so a group that defines checks names
   them in its block, also when its instructions are blank. *)
let test_a_groups_checks_are_named () =
  with_repo_prompt_config @@ fun () ->
  let check_named name =
    match
      Keeper_group_check.make ~name ~runner:None ~harness_sha256:None ~timeout_sec:None
        ~argv:[ "sh"; "check.sh" ] ~steps:[ "render" ]
    with
    | Ok definition -> definition
    | Error msg -> failf "check %s: %s" name msg
  in
  let rendered =
    system ~group:(Some { (group "  ") with checks = [ check_named "page"; check_named "publish" ] })
  in
  check bool "the block names the checks" true
    (contains ~needle:"<group name=\"Builders\">\n이 그룹이 정한 검사: page, publish." rendered);
  check bool "the block names the start tool" true
    (contains ~needle:"`keeper_check_start`" rendered);
  check bool "the block closes after the line" true
    (contains ~needle:"`keeper_check_status`를 되풀이해 부르지 않는다.\n</group>" rendered)

let test_group_name_is_escaped () =
  with_repo_prompt_config @@ fun () ->
  let rendered = system ~group:(Some (group ~name:"R&D \"core\"" "Ship it.")) in
  check bool "raw name is not in the tag" false
    (contains ~needle:"<group name=\"R&D \"core\"\">" rendered);
  check bool "group body is rendered" true (contains ~needle:"\nShip it.\n</group>" rendered)

(* [member_group] reads the group file under the config root the resolver
   gives for the workspace. The root is named through [MASC_CONFIG_DIR] so the
   case does not depend on what an earlier case left in the environment. *)
let temp_dir () =
  let dir = Filename.temp_file "test_keeper_group_prompt_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
    end
    else Unix.unlink path

let with_group_file f =
  let base_path = temp_dir () in
  let config_root = Filename.concat base_path "config" in
  let original_config = Sys.getenv_opt "MASC_CONFIG_DIR" in
  Fun.protect
    ~finally:(fun () ->
      restore_env "MASC_CONFIG_DIR" original_config;
      Config_dir_resolver.reset ();
      try rm_rf base_path with Sys_error _ | Unix.Unix_error _ -> ())
    (fun () ->
      Unix.mkdir config_root 0o755;
      Unix.putenv "MASC_CONFIG_DIR" config_root;
      Config_dir_resolver.reset ();
      (match Keeper_group_config.save_atomic ~config_root (group "Take the task.") with
       | Ok () -> ()
       | Error msg -> failf "save_atomic failed: %s" msg);
      f (Masc.Workspace.default_config base_path))

let declared raw_group =
  { KTP.empty_keeper_profile_defaults with group = raw_group }

let test_member_group_reads_the_named_file () =
  with_group_file @@ fun config ->
  match Prompt.member_group ~config ~profile_defaults:(declared (Some "builders")) () with
  | Some group ->
    check string "instructions" "Take the task." group.Keeper_group_config.instructions
  | None -> fail "expected the builders group"

let test_member_group_is_none_without_a_readable_group () =
  with_group_file @@ fun config ->
  let none label found = check bool label true (Option.is_none found) in
  none "no group declared"
    (Prompt.member_group ~config ~profile_defaults:(declared None) ());
  none "group file is gone"
    (Prompt.member_group ~config ~profile_defaults:(declared (Some "ghost")) ());
  none "stored value is not a group id"
    (Prompt.member_group ~config ~profile_defaults:(declared (Some "Bad Slug")) ());
  none "no declaration given" (Prompt.member_group ~config ())

let () =
  run "keeper_group_instructions_prompt"
    [ ( "system prompt"
      , [ test_case "member reads group instructions behind the role" `Quick
            test_member_reads_group_instructions_behind_the_role
        ; test_case "keeper in no group reads no group block" `Quick
            test_keeper_in_no_group_reads_no_group_block
        ; test_case "blank group instructions render nothing" `Quick
            test_blank_group_instructions_render_nothing
        ; test_case "group name is escaped" `Quick test_group_name_is_escaped
        ; test_case "a group's checks are named" `Quick test_a_groups_checks_are_named
        ] )
    ; ( "member group"
      , [ test_case "reads the named file" `Quick test_member_group_reads_the_named_file
        ; test_case "none without a readable group" `Quick
            test_member_group_is_none_without_a_readable_group
        ] )
    ]

(* The first-party Skills under skills/ are embedded in the binary and installed
   into every new workspace, so each one has to be admitted by the same parser a
   Keeper turn uses. These tests read the shipped files, not copies of them. *)

open Alcotest
module Skills = Masc.Keeper_skill_catalog

let skills_root = "../skills"
let skill_path name = Filename.concat (Filename.concat skills_root name) "SKILL.md"

let shipped_packages () =
  Sys.readdir skills_root
  |> Array.to_list
  |> List.filter (fun name -> Sys.file_exists (skill_path name))
  |> List.sort String.compare
;;

let parsed name =
  let document = In_channel.with_open_bin (skill_path name) In_channel.input_all in
  match Skills.parse_skill ~directory:name document with
  | Ok skill -> skill
  | Error error -> fail (name ^ ": " ^ Skills.error_to_string error)
;;

let test_every_shipped_skill_is_admitted () =
  let packages = shipped_packages () in
  check bool "skills/ holds at least one package" true (packages <> []);
  List.iter (fun name -> ignore (parsed name : Skills.skill)) packages
;;

let rec markdown_files dir =
  Sys.readdir dir
  |> Array.to_list
  |> List.sort String.compare
  |> List.concat_map (fun name ->
    let path = Filename.concat dir name in
    if Sys.is_directory path
    then markdown_files path
    else if Filename.check_suffix name ".md"
    then [ path ]
    else [])
;;

(* keeper_skill answers a larger file with a head and tail preview, so the
   middle of the instructions never reaches a Keeper that reads it once. *)
let test_every_shipped_file_fits_one_read () =
  let limit = Common.max_tool_result_wire_bytes in
  let too_long =
    markdown_files skills_root
    |> List.filter_map (fun path ->
      let bytes = (Unix.stat path).Unix.st_size in
      if bytes > limit then Some (Printf.sprintf "%s: %d bytes" path bytes) else None)
  in
  check (list string) (Printf.sprintf "files over %d bytes" limit) [] too_long
;;

(* The package in the binary must be usable from an empty workspace,
   including files selected by exact path. A missing reference, a resource
   refusal or a blob preview would leave the Keeper without the guide. *)
let test_installed_guides_through_keeper_skill () =
  Eio_main.run @@ fun _ ->
  let module Service = Skill_catalog_snapshot_service in
  let module Instruction = Masc.Keeper_instruction_skill in
  let base_path = Filename.temp_dir "keeper-installed-skills-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  (match Server_runtime_config_root_bootstrap.install_builtin_skills
           ~on_wait:(fun _ -> ()) ~base_path with
   | Ok _ -> ()
   | Error error -> fail (Builtin_skill_package.error_message error));
  let source_text = {|[skills]
[[skills.sources]]
id = "bundled"
anchor = "base-path"
path = ".masc/skills"
access = "read-write"
|} in
  let workspace = Service.workspace_of_base_path ~base_path |> Result.get_ok in
  let read_config () = { Service.path = Filename.concat base_path "runtime.toml"; source_text } in
  let snapshot = Service.refresh ~workspace ~user_home:None ~read_config
    |> Service.published_snapshot in
  let catalog, _ = Skills.of_snapshot snapshot in
  let tool =
    Instruction.make_instruction_skill_tool
      ~config:(Masc.Workspace.default_config base_path)
      ~available_list:Skill_source_config.Names_and_descriptions
      ~instruction_skills:(Instruction.instruction_skills_of_catalog catalog) ()
    |> Result.get_ok
  in
  let read name file =
    let fields = match file with None -> [] | Some path -> ["file", `String path] in
    let label = name ^ "/" ^ Option.value file ~default:"SKILL.md" in
    let input = `Assoc (("identity", `Assoc ["name", `String name]) :: fields) in
    let invocation =
      Agent_core.Tool_contract.Invocation.create ~tool_use_id:label ~turn:0
        ~schedule:{planned_index = 0; batch_index = 0; batch_size = 1;
                   execution_mode = Agent_core.Tool_contract.Serial}
        ~completion:(Agent_core.Tool.completion tool)
    in
    match Agent_core.Tool.execute ~invocation tool input with
    | Error error -> failf "%s: %s" label error.Agent_core.Llm_provider.Types.message
    | Ok output ->
      let body = output.Agent_core.Llm_provider.Types.content in
      match Tool_output.decode_from_agent_core body with
      | Not_marker -> check bool (label ^ " is available inline") true (String.trim body <> "")
      | Invalid_marker {detail} -> failf "%s: %s" label detail
      | Decoded _ -> failf "%s was delivered as a preview" label
  in
  List.iter (fun name ->
    read name None;
    let root = Filename.concat skills_root name in
    markdown_files root
    |> List.iter (fun path ->
      let prefix = String.length root + 1 in
      let file = String.sub path prefix (String.length path - prefix) in
      if file <> "SKILL.md" then read name (Some file)))
    (shipped_packages ())
;;

let () =
  run
    "shipped skills"
    [ ( "admission"
      , [ test_case
            "every shipped skill is admitted"
            `Quick
            test_every_shipped_skill_is_admitted
        ] )
    ; ( "delivery"
      , [ test_case
            "every shipped file fits one read"
            `Quick
            test_every_shipped_file_fits_one_read
        ; test_case "Keeper reads every installed guide and reference inline" `Quick
            test_installed_guides_through_keeper_skill
        ] )
    ]
;;

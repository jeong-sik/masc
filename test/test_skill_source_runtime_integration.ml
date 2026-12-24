open Alcotest
open Masc

let runtime_with_skills =
  {|[skills]
resource-read-max-bytes = 16384

[[skills.sources]]
id = "project"
anchor = "base-path"
path = ".agents/skills"
access = "read-only"

[providers.local]
protocol = "ollama-http"
endpoint = "http://127.0.0.1:11434"

[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "local", model = "sample" }]

[runtime.services.local.models.sample]
max-context = 1024
tools-support = false
|}
;;

let test_skills_namespace_is_not_a_provider () =
  match Runtime_toml.parse_string runtime_with_skills with
  | Error errors ->
    fail
      (String.concat
         "; "
         (List.map
            (fun (error : Runtime_toml.parse_error) ->
               error.path ^ ": " ^ error.message)
            errors))
  | Ok config ->
    check int "one provider" 1 (List.length config.Runtime_schema.providers);
    check int "one binding" 1 (List.length config.Runtime_schema.bindings)
;;

let test_runtime_save_precondition_rejects_skill_config () =
  let malformed =
    runtime_with_skills
    ^ "\n[[skills.sources]]\nid = \"broken\"\nanchor = \"base-path\"\npath = \"../escape\"\naccess = \"read-only\"\n"
  in
  match
    Runtime_config_commit.validate_config_text
      ~runtime_config_path:"/tmp/runtime.toml"
      malformed
  with
  | Ok () -> fail "runtime save precondition accepted malformed Skill source"
  | Error detail ->
    check bool
      "Skill path diagnostic"
      true
      (String_util.contains_substring detail "skills.sources[1].path")
;;

let rec repo_root_from dir =
  if Sys.file_exists (Filename.concat dir "dune-project")
  then dir
  else (
    let parent = Filename.dirname dir in
    if String.equal parent dir
    then fail "could not locate repository root"
    else repo_root_from parent)
;;

let read_file path =
  let channel = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr channel)
    (fun () -> really_input_string channel (in_channel_length channel))
;;

(* A source path that remains invalid when the read bound is derived. *)
let rejected_text =
  runtime_with_skills
  ^ "\n[[skills.sources]]\nid = \"rejected-source\"\nanchor = \"base-path\"\npath = \"../escape\"\naccess = \"read-only\"\n"
;;

(* #39269 (d): the shipped seed, read as is, passes the same precondition a
   runtime config save runs. *)
let test_seed_passes_save_precondition () =
  let root = repo_root_from (Sys.getcwd ()) in
  let path = Filename.concat root "config/runtime.toml" in
  match Runtime_config_commit.validate_config_text ~runtime_config_path:path (read_file path) with
  | Ok () -> ()
  | Error detail -> fail ("seed config/runtime.toml refused by save precondition: " ^ detail)
;;

(* #39269 (b): the 400 a save returns names the key and the file, so a
   one-line surface that cuts the tail still says what to fix. *)
let test_rejected_save_names_key_and_file () =
  match
    Runtime_config_commit.validate_config_text
      ~runtime_config_path:"/tmp/live/runtime.toml"
      rejected_text
  with
  | Ok () -> fail "save precondition accepted a source path escaping its anchor"
  | Error detail ->
    check bool "names the source path" true
      (String_util.contains_substring detail "skills.sources[1].path");
    check bool "names the fix" true
      (String_util.contains_substring
         detail
         "contains a parent-directory component");
    check bool "names the file" true
      (String_util.contains_substring detail "(file: /tmp/live/runtime.toml)")
;;

(* The server runs on a file whose [skills] table is refused, and saves of
   everything else go through on it. *)
let test_a_save_that_leaves_broken_sources_alone_goes_through () =
  let root = repo_root_from (Sys.getcwd ()) in
  let source path =
    Printf.sprintf
      "\n[[skills.sources]]\nid = \"wrong\"\nanchor = \"base-path\"\npath = %S\naccess = \"read-only\"\n"
      path
  in
  let seed = read_file (Filename.concat root "config/runtime.toml") in
  let on_disk = seed ^ source "../escape" in
  let path = Filename.temp_file "skill-save-" ".toml" in
  Fun.protect
    ~finally:(fun () -> Sys.remove path)
    (fun () ->
       Out_channel.with_open_bin path (fun out -> output_string out on_disk);
       let save text = Runtime_config_commit.validate_config_text ~runtime_config_path:path text in
       (match save ("# edited\n" ^ on_disk) with
        | Ok () -> ()
        | Error detail -> fail ("refused for what the file had already: " ^ detail));
       match save (seed ^ source "../elsewhere") with
       | Ok () -> fail "another wrong source was taken"
       | Error detail ->
         check bool "the refusal names the sources" true
           (String_util.contains_substring detail "skills.sources"))
;;

let with_workspace_dir prefix f =
  let base_path = Filename.temp_file prefix "" in
  Sys.remove base_path;
  Unix.mkdir base_path 0o700;
  Fun.protect ~finally:(fun () -> Unix.rmdir base_path) (fun () -> f base_path)
;;

(* The Server lines one publication wrote that name [path], oldest first, read
   from the in-memory ring the dashboard log API serves. *)
let logged_by ~path publish =
  let since_seq =
    match Log.Ring.recent ~limit:1 () with
    | [] -> -1
    | entry :: _ -> entry.Log.Ring.seq
  in
  (match publish () with
   | Skill_catalog_snapshot_service.Published _ -> ()
   | Unchanged _ | Workspace_retired -> fail "fixture config was not published");
  Log.Ring.recent ~since_seq ~order:`Oldest_first ~module_filter:"Server" ()
  |> List.filter (fun (entry : Log.Ring.entry) ->
    String_util.contains_substring entry.message ("(file: " ^ path ^ ")"))
;;

let refresh ~base_path ~path text () =
  match
    Server_skill_snapshot_runtime.refresh_from_observation
      ~base_path
      (Runtime_config_projection.config_observation ~path text)
  with
  | Ok publication -> publication
  | Error error -> fail (Server_skill_snapshot_runtime.error_to_string error)
;;

let levels entries =
  List.map (fun (entry : Log.Ring.entry) -> Log.level_to_string entry.level) entries
;;

(* #39269 (a): a [skills] table the boot cannot accept is a WARN with the
   reason and the file, not a bare diagnostic count. Boot's is the first
   publication, and the publication logs it. *)
let test_boot_warns_with_reason_and_file () =
  with_workspace_dir "skill-boot-" @@ fun base_path ->
  let path = Filename.concat base_path "runtime.toml" in
  match logged_by ~path (refresh ~base_path ~path rejected_text) with
  | [ entry ] ->
    check string "a rejected first publication warns" "WARN" (Log.level_to_string entry.level);
    check bool "reason in WARN" true
      (String_util.contains_substring entry.message "skills.sources[1].path")
  | entries -> fail (Printf.sprintf "a rejected boot wrote %d lines" (List.length entries))
;;

(* #39269: every publisher reaches the one publish point -- boot, a runtime
   config save, and the Skill refresh route, the Skill editor and Keeper Skill
   publication, which reread runtime.toml from disk. A hand edit the runtime
   config API never saw can empty the catalog after boot, and the line that
   says it ended is what an outage is measured by. Each change of config state
   is logged once; a publication that keeps the state logs nothing. *)
let test_publication_logs_each_config_state_change_once () =
  with_workspace_dir "skill-reread-" @@ fun base_path ->
  let path = Filename.concat base_path "runtime.toml" in
  let publish text = levels (logged_by ~path (refresh ~base_path ~path text)) in
  check (list string) "the first publication says the catalog is ready" [ "INFO" ]
    (publish runtime_with_skills);
  check (list string) "a reread rejection warns once" [ "WARN" ] (publish rejected_text);
  check (list string) "a rejected reread that stays rejected writes nothing" []
    (publish ("# edited\n" ^ rejected_text));
  check (list string) "configuring the catalog again is logged once" [ "INFO" ]
    (publish runtime_with_skills)
;;

let rec rm_rf_local path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR ->
    Sys.readdir path |> Array.iter (fun name -> rm_rf_local (Filename.concat path name));
    Unix.rmdir path
  | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
    Unix.unlink path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let write_text_local path text =
  Out_channel.with_open_bin path (fun oc -> output_string oc text)
;;

let test_skill_catalog_view_caches_surfaces_by_snapshot_identity () =
  let base_path = Filename.temp_file "skill-view-cache-" "" in
  Sys.remove base_path;
  Unix.mkdir base_path 0o700;
  Fun.protect
    ~finally:(fun () -> rm_rf_local base_path)
    (fun () ->
       let agents_dir = Filename.concat base_path ".agents" in
       let skills_dir = Filename.concat agents_dir "skills" in
       let demo_dir = Filename.concat skills_dir "demo" in
       Unix.mkdir agents_dir 0o700;
       Unix.mkdir skills_dir 0o700;
       Unix.mkdir demo_dir 0o700;
       write_text_local
         (Filename.concat demo_dir "SKILL.md")
         "---\nname: demo\ndescription: Demo skill\n---\ndemo body\n";
       let path = Filename.concat base_path "runtime.toml" in
       ignore (refresh ~base_path ~path runtime_with_skills ());
       let expect_ready label =
         match Skill_catalog_view.read ~base_path with
         | Skill_catalog_view.Ready ready -> ready
         | Skill_catalog_view.Unready _ -> fail (label ^ ": expected Ready skill catalog")
       in
       let r1 = expect_ready "first read" in
       let r2 = expect_ready "second read" in
       check bool "unchanged snapshot reuses cached surfaces list" true
         (r1.snapshot == r2.snapshot && r1.surfaces == r2.surfaces);
       check int "one skill surface projected" 1 (List.length r1.surfaces);
       let second_dir = Filename.concat skills_dir "second" in
       Unix.mkdir second_dir 0o700;
       write_text_local
         (Filename.concat second_dir "SKILL.md")
         "---\nname: second\ndescription: Second skill\n---\nsecond body\n";
       ignore (refresh ~base_path ~path runtime_with_skills ());
       let r3 = expect_ready "third read after refresh" in
       check bool "new snapshot replaces cached surfaces" false
         (r1.surfaces == r3.surfaces);
       check int "both skill surfaces projected" 2 (List.length r3.surfaces))
;;

let () =
  run
    "skill_source_runtime_integration"
    [ ( "runtime"
      , [ test_case "skills namespace is reserved" `Quick
            test_skills_namespace_is_not_a_provider
        ; test_case "save validates Skill sources" `Quick
            test_runtime_save_precondition_rejects_skill_config
        ; test_case "seed passes save precondition" `Quick
            test_seed_passes_save_precondition
        ; test_case "rejected save names key and file" `Quick
            test_rejected_save_names_key_and_file
        ; test_case "a save that leaves broken sources alone goes through" `Quick
            test_a_save_that_leaves_broken_sources_alone_goes_through
        ; test_case "boot warns with reason and file" `Quick
            test_boot_warns_with_reason_and_file
        ; test_case "publication logs each config state change once" `Quick
            test_publication_logs_each_config_state_change_once
        ; test_case "skill catalog view caches projected surfaces by snapshot identity" `Quick
            test_skill_catalog_view_caches_surfaces_by_snapshot_identity

        ] )
    ]
;;

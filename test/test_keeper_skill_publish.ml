open Alcotest
open Masc

module Service = Skill_catalog_snapshot_service
module Publish = Workspace_skill_publish

let require label = function
  | Ok value -> value
  | Error _ -> fail label
;;

(* Captured before any test installs a stub, so it is the boot default. *)
let default_hook = Atomic.get Workspace_hooks.keeper_skill_publish_fn

let rec remove_tree path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
    Unix.unlink path
;;

let read_file path = In_channel.with_open_bin path In_channel.input_all

let instruction ?(description = "Inspect the lane status.") name =
  Printf.sprintf
    "---\nname: %s\ndescription: %s\n---\nRead keeper_lane_status before reporting.\n"
    name
    description
;;

let keeper_name = "skill-author"

(* The seed config/runtime.toml value; the config is refused without it. *)
let resource_read_max_bytes = 16384

let config_text =
  Printf.sprintf
    "[skills]\n\
     resource-read-max-bytes = %d\n\
     [[skills.sources]]\n\
     id = %S\n\
     anchor = \"base-path\"\n\
     path = \".agents/skills\"\n\
     access = \"read-write\"\n"
    resource_read_max_bytes
    Server_keeper_skill_publish.project_agents_source_id
;;

(* The live order: project-masc is declared before project-agents, so a name
   it holds wins over a Keeper's package of the same name. *)
let earlier_source_id = "project-masc"

let config_text_with_earlier_source =
  Printf.sprintf
    "[skills]\n\
     resource-read-max-bytes = %d\n\
     [[skills.sources]]\n\
     id = %S\n\
     anchor = \"base-path\"\n\
     path = \".masc/skills\"\n\
     access = \"read-write\"\n\
     [[skills.sources]]\n\
     id = %S\n\
     anchor = \"base-path\"\n\
     path = \".agents/skills\"\n\
     access = \"read-write\"\n"
    resource_read_max_bytes
    earlier_source_id
    Server_keeper_skill_publish.project_agents_source_id
;;

type source_root_fixture =
  | Root_directory
  | Root_absent
  | Root_regular_file

let with_workspace
      ?(source_root = Root_directory)
      ?(config_text = config_text)
      ?(before_publish = fun ~base_path:_ -> ())
      f
  =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "keeper-skill-publish-" "" in
  let workspace = Service.workspace_of_base_path ~base_path |> require "workspace" in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.keeper_skill_publish_fn default_hook;
      Service.retire ~workspace;
      remove_tree base_path)
    (fun () ->
      (match source_root with
       | Root_absent -> ()
       | Root_directory ->
         Unix.mkdir (Filename.concat base_path ".agents") 0o700;
         Unix.mkdir (Filename.concat base_path ".agents/skills") 0o700
       | Root_regular_file ->
         Unix.mkdir (Filename.concat base_path ".agents") 0o700;
         Out_channel.with_open_bin (Filename.concat base_path ".agents/skills") (fun _ -> ()));
      before_publish ~base_path;
      let refresh () =
        Ok
          (Service.refresh
             ~workspace
             ~user_home:None
             ~read_config:(fun () -> { Service.path = "/fixture/runtime.toml"; source_text = config_text }))
      in
      (match refresh () with
       | Ok (Service.Published _ | Unchanged _) -> ()
       | Ok Workspace_retired | Error _ -> fail "fixture snapshot was not published");
      f ~base_path ~workspace ~config:(Workspace.default_config base_path) ~refresh)
;;

let args ?(package_id = "proposed") ?(evidence = [ `String "memory:fact-1" ]) source_text =
  `Assoc
    [ "package_id", `String package_id
    ; "source_text", `String source_text
    ; "evidence", `List evidence
    ]
;;

let call config args =
  let result = Keeper_skill_publish.handle ~capability_surface:None ~descriptors:(Keeper_tool_descriptor.all_descriptors ()) ~config ~keeper_name ~args in
  match result.Keeper_tool_execution.data with
  | Some data -> result, data
  | None -> fail "missing typed result"
;;

let string_field name data = Yojson.Safe.Util.(member name data |> to_string)

let failed_with ~code ~class_ ~effect_disposition (result, data) =
  check bool "failure class" true
    (result.Keeper_tool_execution.disposition = Tool_result.Failed class_);
  check bool "effect disposition" true
    (result.Keeper_tool_execution.failure_effect_disposition = effect_disposition);
  check string "error code" code (string_field "error" data);
  check bool "message is kept" true (String.length (string_field "message" data) > 0)
;;

(* A stub that records every request it is handed. *)
let install_stub answer =
  let calls = ref [] in
  Atomic.set Workspace_hooks.keeper_skill_publish_fn (fun _config request ->
    calls := request :: !calls;
    answer request);
  calls
;;

let reference_of name source_text =
  let source_id =
    Skill_source_config.source_id_of_string
      Server_keeper_skill_publish.project_agents_source_id
    |> require "source id"
  in
  let package_id = Skill_reference.package_id_of_directory name |> require "package id" in
  Skill_reference.make
    ~identity:(Skill_reference.make_identity ~source_id ~package_id ~name)
    ~content_revision:(Skill_reference.content_revision_of_source_text source_text)
;;

let test_not_installed () =
  with_workspace
  @@ fun ~base_path:_ ~workspace:_ ~config ~refresh:_ ->
  call config (args (instruction "proposed"))
  |> failed_with
       ~code:"skill_publish_not_installed"
       ~class_:Tool_result.Dependency_unavailable
       ~effect_disposition:Tool_result.Proven_pre_effect
;;

let test_request_refused_before_hook () =
  with_workspace
  @@ fun ~base_path:_ ~workspace:_ ~config ~refresh:_ ->
  let calls = install_stub (fun _ -> fail "the hook must not be called") in
  let refused code request =
    call config request
    |> failed_with
         ~code
         ~class_:Tool_result.Policy_rejection
         ~effect_disposition:Tool_result.Proven_pre_effect
  in
  refused "invalid_evidence" (args ~evidence:[] (instruction "proposed"));
  refused "invalid_evidence" (args ~evidence:[ `String "  " ] (instruction "proposed"));
  refused "invalid_skill_publish_request" (args ~evidence:[ `Int 1 ] (instruction "proposed"));
  refused "invalid_package_id" (args ~package_id:".." (instruction "proposed"));
  refused "invalid_skill_publish_request" (`Assoc [ "package_id", `String "proposed" ]);
  check int "hook never called" 0 (List.length !calls)
;;

let test_outcomes_project_typed () =
  with_workspace
  @@ fun ~base_path:_ ~workspace:_ ~config ~refresh:_ ->
  let source_text = instruction "proposed" in
  let reference = reference_of "proposed" source_text in
  let calls =
    install_stub (fun _ ->
      Ok
        { Publish.creation =
            Publish.Created_and_published
              { reference; snapshot_revision = "rev-1"; kind = Workspace_skill_publish.Instruction_skill_kind; diagnostics = [] }
        ; audit = Publish.Audit_call_returned
        })
  in
  let result, data = call config (args source_text) in
  check bool "completed" true (result.disposition = Tool_result.Completed ());
  check string "status" "created_and_published" (string_field "status" data);
  check string "audit call returned" "audit_call_returned" (string_field "audit_status" data);
  check string "snapshot revision" "rev-1" (string_field "snapshot_revision" data);
  check string "kind" "instruction" (string_field "kind" data);
  check (list string) "diagnostics" []
    Yojson.Safe.Util.(member "diagnostics" data |> to_list |> List.map to_string);
  check bool "exact reference" true
    (Yojson.Safe.Util.member "reference" data = Skill_reference.to_yojson reference);
  (match !calls with
   | [ request ] ->
     check string "actor is the keeper" keeper_name request.actor;
     check (list string) "evidence passed as given" [ "memory:fact-1" ]
       (Publish.evidence_to_list request.evidence)
   | _ -> fail "expected exactly one hook call");
  ignore
    (install_stub (fun _ ->
       Ok
         { Publish.creation =
             Publish.Created_but_unpublished
               { reference
               ; reason = "refresh failed"
               ; kind = Workspace_skill_publish.Instruction_skill_kind
               ; diagnostics = [ "fence info \"TOML Composition\" reads like \"toml composition\"" ]
               }
         ; audit = Publish.Audit_unconfirmed
         }));
  let unpublished = call config (args source_text) in
  failed_with
    ~code:"created_but_unpublished"
    ~class_:Tool_result.Runtime_failure
    ~effect_disposition:Tool_result.Proven_post_effect
    unpublished;
  check string "reason" "refresh failed" (string_field "reason" (snd unpublished));
  check string "unpublished audit" "unconfirmed" (string_field "audit_status" (snd unpublished));
  check bool "unpublished reference kept" true
    (Yojson.Safe.Util.member "reference" (snd unpublished) = Skill_reference.to_yojson reference);
  check string "kind" "instruction" (string_field "kind" (snd unpublished));
  check (list string) "diagnostics"
    [ "fence info \"TOML Composition\" reads like \"toml composition\"" ]
    Yojson.Safe.Util.(
      member "diagnostics" (snd unpublished) |> to_list |> List.map to_string);
  let winner =
    Skill_reference.make_identity
      ~source_id:
        (Skill_source_config.source_id_of_string earlier_source_id |> require "source id")
      ~package_id:(Skill_reference.package_id_of_directory "proposed" |> require "package id")
      ~name:"proposed"
  in
  ignore
    (install_stub (fun _ ->
       Ok
         { Publish.creation =
             Publish.Created_but_shadowed
               { reference; snapshot_revision = "rev-2"; winner; kind = Workspace_skill_publish.Instruction_skill_kind; diagnostics = [] }
         ; audit = Publish.Audit_unconfirmed
         }));
  let shadowed = call config (args source_text) in
  (* The write and the republish committed, so the call completes and the
     status says the rest. Every failure class carries a next move the model
     reads, and none of them is true of a package that was written. *)
  check bool "shadowed publish completes" true
    ((fst shadowed).disposition = Tool_result.Completed ());
  check string "shadowed status" "created_but_shadowed" (string_field "status" (snd shadowed));
  check string "shadowed audit" "unconfirmed" (string_field "audit_status" (snd shadowed));
  check bool "names the winner" true
    (Yojson.Safe.Util.member "winner" (snd shadowed) = Skill_reference.identity_to_yojson winner);
  check bool "keeps the exact reference" true
    (Yojson.Safe.Util.member "reference" (snd shadowed) = Skill_reference.to_yojson reference);
  check string "shadowed snapshot revision" "rev-2"
    (string_field "snapshot_revision" (snd shadowed));
  check string "shadowed kind" "instruction" (string_field "kind" (snd shadowed));
  check (list string) "shadowed diagnostics" []
    Yojson.Safe.Util.(member "diagnostics" (snd shadowed) |> to_list |> List.map to_string);
  ignore
    (install_stub (fun _ ->
       Error
         (Server_keeper_skill_publish.refusal_of_editor_error
            Server_skill_editor.Package_already_exists)));
  call config (args source_text)
  |> failed_with
       ~code:"package_already_exists"
       ~class_:Tool_result.Policy_rejection
       ~effect_disposition:Tool_result.Proven_pre_effect;
  ignore
    (install_stub (fun _ ->
       Error
         (Server_keeper_skill_publish.refusal_of_editor_error
            Server_skill_editor.Source_read_only)));
  call config (args source_text)
  |> failed_with
       ~code:"source_read_only"
       ~class_:Tool_result.Dependency_unavailable
       ~effect_disposition:Tool_result.Proven_pre_effect;
  ignore
    (install_stub (fun _ ->
       Error
         (Server_keeper_skill_publish.refusal_of_editor_error
            ~audit:Publish.Audit_unconfirmed
            (Server_skill_editor.Write_failed "disk full"))));
  let unknown = call config (args source_text) in
  failed_with ~code:"write_failed" ~class_:Tool_result.Runtime_failure
    ~effect_disposition:Tool_result.Effect_outcome_unknown unknown;
  check string "write-unknown audit" "unconfirmed" (string_field "audit_status" (snd unknown))
;;

(* The whole chain the server installs, with the editor, the project-agents
   source, the catalog snapshot and the audit ledger all real. Only the
   runtime.toml read is replaced by the fixture's config text. *)
let test_editor_publishes_and_never_overwrites () =
  with_workspace
  @@ fun ~base_path ~workspace ~config ~refresh ->
  Atomic.set Workspace_hooks.keeper_skill_publish_fn
    (Server_keeper_skill_publish.publish ~refresh);
  let descriptor =
    match Keeper_tool_runtime.descriptor_for_internal "keeper_skill_publish" with
    | Some descriptor -> descriptor
    | None -> fail "publish descriptor missing"
  in
  check bool "model can discover publish" true
    (List.mem "keeper_skill_publish" (Keeper_tool_descriptor.keeper_model_names descriptor));
  Masc_test_deps.init_unified_tool_registry ();
  let prepare input =
    Keeper_tool_descriptor_resolution.prepare_model_input_for_descriptor
      ~tool_name:"keeper_skill_publish" descriptor ~input
  in
  let draft_request =
    `Assoc
      [ "package_id", `String "proposed"
      ; "draft_sha256", `String (String.make 64 'a')
      ; "evidence", `List [ `String "memory:fact-1" ]
      ]
  in
  check bool "model contract refuses draft-only publication" true
    (Result.is_error (prepare draft_request));
  let meta =
    Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper_name ])
    |> require "Keeper fixture"
  in
  let context : Keeper_tool_runtime.context =
    { config; meta
    ; publication_recovery =
        { provider = Keeper_publication_recovery_availability.non_runtime_provider
        ; keeper_name = meta.name }
    ; ctx_work = Keeper_context_runtime.create ~eio:true ~system_prompt:"fixture"
    ; source_context = None
    ; execution_scope = None
    ; turn_sandbox_factory = None; sw = None; clock = None; proc_mgr = None
    ; net = None; mcp_session_id = None; continuation_channel = None; principal = None
    ; gate_context = None; turn_ref = None; gate_grant = None; tool_use_id = None; trace_id = None
    ; result_projection = None
    ; capability_surface = Masc_test_deps.keeper_capability_surface () }
  in
  let dispatch args =
    match Keeper_tool_runtime.handle context ~descriptor ~args with
    | Some result ->
      (match result.Keeper_tool_execution.data with
       | Some data -> result, data
       | None -> fail "missing typed result")
    | None -> fail "publish did not dispatch"
  in
  let original = instruction "proposed" in
  let input = prepare (args original) |> require "model can submit authored source" in
  let result, data = dispatch input in
  if result.Keeper_tool_execution.disposition <> Tool_result.Completed ()
  then fail ("publish did not complete: " ^ Yojson.Safe.to_string data);
  check string "status" "created_and_published" (string_field "status" data);
  check string "kind" "instruction" (string_field "kind" data);
  check (list string) "diagnostics" []
    Yojson.Safe.Util.(member "diagnostics" data |> to_list |> List.map to_string);
  let expected_reference = reference_of "proposed" original in
  check bool "reference names the project-agents package" true
    (Yojson.Safe.Util.member "reference" data = Skill_reference.to_yojson expected_reference);
  let path = Filename.concat base_path ".agents/skills/proposed/SKILL.md" in
  check string "SKILL.md bytes" original (read_file path);
  (match Service.current ~workspace with
   | Some snapshot ->
     check bool "catalog resolves the reference" true
       (Result.is_ok (Skill_catalog_snapshot.resolve_reference snapshot expected_reference))
   | None -> fail "no snapshot after publish");
  (match
     Audit_log.read_entries config
     |> List.filter (fun (entry : Audit_log.audit_entry) ->
       entry.action = Audit_log.Custom "skill_write")
   with
   | [ entry ] ->
     check string "audit actor" keeper_name entry.agent_id;
     check bool "audit evidence" true
       (Yojson.Safe.Util.member "evidence" entry.details = `List [ `String "memory:fact-1" ]);
     check bool "audit reference" true
       (Yojson.Safe.Util.member "reference" entry.details
        = Skill_reference.to_yojson expected_reference)
   | entries -> fail (Printf.sprintf "expected one skill_write row, got %d" (List.length entries)));
  dispatch (args (instruction ~description:"Replacement." "proposed"))
  |> failed_with
       ~code:"package_already_exists"
       ~class_:Tool_result.Policy_rejection
       ~effect_disposition:Tool_result.Proven_pre_effect;
  check string "existing SKILL.md untouched" original (read_file path)
;;

let with_append_guard guard f =
  Dated_jsonl.set_append_guard guard;
  Fun.protect ~finally:(fun () -> Dated_jsonl.set_append_guard (fun append -> append ())) f
;;

let skill_audit_entries config =
  Audit_log.read_entries config
  |> List.filter (fun (entry : Audit_log.audit_entry) ->
    entry.action = Audit_log.Custom "skill_write")
;;

(* Exercise the real editor and audit boundary. A guard can fail either
   before or after running the append, so both observations must be reported
   as unconfirmed without changing the completed publication. *)
let test_audit_observation_preserves_publication () =
  with_workspace @@ fun ~base_path ~workspace ~config ~refresh ->
  Atomic.set Workspace_hooks.keeper_skill_publish_fn
    (Server_keeper_skill_publish.publish ~refresh);
  let publish name guard =
    let source_text = instruction name in
    let result, data =
      with_append_guard guard (fun () -> call config (args ~package_id:name source_text))
    in
    check bool "publication completed" true (result.disposition = Tool_result.Completed ());
    check string "publication status" "created_and_published" (string_field "status" data);
    let reference = reference_of name source_text in
    check bool "exact written reference" true
      (Yojson.Safe.Util.member "reference" data = Skill_reference.to_yojson reference);
    check string "source digest kept in result"
      Agent_core_sha256.(digest_string source_text |> to_hex)
      (string_field "source_sha256" data);
    check bool "evidence kept in result" true
      (Yojson.Safe.Util.member "evidence" data = `List [ `String "memory:fact-1" ]);
    check string "source bytes preserved" source_text
      (read_file (Filename.concat base_path (".agents/skills/" ^ name ^ "/SKILL.md")));
    (match Service.current ~workspace with
     | Some snapshot ->
       check bool "reference resolves" true
         (Result.is_ok (Skill_catalog_snapshot.resolve_reference snapshot reference))
     | None -> fail "no snapshot after publication");
    data, reference
  in
  let before, _ = publish "before" (fun _append -> failwith "before append") in
  check string "before append is unconfirmed" "unconfirmed" (string_field "audit_status" before);
  check int "no row was appended before the exception" 0 (List.length (skill_audit_entries config));
  let after, after_reference =
    publish "after" (fun append -> append (); failwith "after append")
  in
  check string "after append is also unconfirmed" "unconfirmed" (string_field "audit_status" after);
  (match skill_audit_entries config with
   | [ entry ] ->
     check bool "appended row has the same reference" true
       (Yojson.Safe.Util.member "reference" entry.details = Skill_reference.to_yojson after_reference);
     check bool "appended row has the evidence" true
       (Yojson.Safe.Util.member "evidence" entry.details = `List [ `String "memory:fact-1" ])
   | entries -> fail (Printf.sprintf "expected one appended audit row, got %d" (List.length entries)));
  (* A returning guard is allowed to skip its callback. The positive status
     describes the call's return, not proof that an audit row exists. *)
  let skipped, _ = publish "skipped" (fun _append -> ()) in
  check string "returning call" "audit_call_returned" (string_field "audit_status" skipped);
  check int "returning call did not prove another row exists" 1
    (List.length (skill_audit_entries config));
  call config (args ~package_id:"before" (instruction "before"))
  |> failed_with ~code:"package_already_exists" ~class_:Tool_result.Policy_rejection
       ~effect_disposition:Tool_result.Proven_pre_effect
;;

let test_audit_cancellation_propagates_after_write () =
  with_workspace @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  Atomic.set Workspace_hooks.keeper_skill_publish_fn
    (Server_keeper_skill_publish.publish ~refresh);
  let source_text = instruction "cancelled" in
  let cancelled =
    with_append_guard (fun _append -> raise (Eio.Cancel.Cancelled Exit)) (fun () ->
      match call config (args ~package_id:"cancelled" source_text) with
      | _ -> false
      | exception Eio.Cancel.Cancelled _ -> true)
  in
  check bool "audit cancellation propagates" true cancelled;
  check string "cancellation does not undo the Skill write" source_text
    (read_file (Filename.concat base_path ".agents/skills/cancelled/SKILL.md"))
;;

let test_audit_exception_does_not_change_unpublished_effect () =
  with_workspace @@ fun ~base_path ~workspace:_ ~config ~refresh:_ ->
  let refresh () = Error "snapshot unavailable" in
  Atomic.set Workspace_hooks.keeper_skill_publish_fn
    (Server_keeper_skill_publish.publish ~refresh);
  let source_text = instruction "unpublished" in
  let outcome =
    with_append_guard (fun _append -> failwith "before append") (fun () ->
      call config (args ~package_id:"unpublished" source_text))
  in
  failed_with ~code:"created_but_unpublished" ~class_:Tool_result.Runtime_failure
    ~effect_disposition:Tool_result.Proven_post_effect outcome;
  let data = snd outcome in
  check string "audit unconfirmed" "unconfirmed" (string_field "audit_status" data);
  check bool "written reference preserved" true
    (Yojson.Safe.Util.member "reference" data
     = Skill_reference.to_yojson (reference_of "unpublished" source_text));
  check string "written source preserved" source_text
    (read_file (Filename.concat base_path ".agents/skills/unpublished/SKILL.md"))
;;

(* A workspace that has never had a Skill has no .agents/skills folder, and
   the live one did not: every publish was refused as source_not_ready. The
   first publish makes the declared folder and lands the package. *)
let test_first_publish_creates_the_source_folder () =
  with_workspace ~source_root:Root_absent
  @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  Atomic.set Workspace_hooks.keeper_skill_publish_fn
    (Server_keeper_skill_publish.publish ~refresh);
  let original = instruction "first" in
  let result, data = call config (args ~package_id:"first" original) in
  if result.Keeper_tool_execution.disposition <> Tool_result.Completed ()
  then fail ("publish did not complete: " ^ Yojson.Safe.to_string data);
  check string "status" "created_and_published" (string_field "status" data);
  check string "SKILL.md bytes" original
    (read_file (Filename.concat base_path ".agents/skills/first/SKILL.md"))
;;

let mkdir_if_missing path = if not (Sys.file_exists path) then Unix.mkdir path 0o700

(* The live runtime.toml declares project-masc before project-agents. A Keeper
   that publishes a name project-masc already declares gets its package
   written and published, yet Keeper turns list Skills by name and see the
   project-masc one, so the answer has to say so and name it. *)
let test_publish_behind_an_earlier_source_names_the_winner () =
  let operator_text = instruction ~description:"The operator's procedure." "shared" in
  with_workspace
    ~config_text:config_text_with_earlier_source
    ~before_publish:(fun ~base_path ->
      let root = Filename.concat base_path ".masc/skills" in
      mkdir_if_missing (Filename.concat base_path ".masc");
      mkdir_if_missing root;
      Unix.mkdir (Filename.concat root "shared") 0o700;
      Out_channel.with_open_bin (Filename.concat root "shared/SKILL.md") (fun channel ->
        Out_channel.output_string channel operator_text))
  @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  Atomic.set Workspace_hooks.keeper_skill_publish_fn
    (Server_keeper_skill_publish.publish ~refresh);
  let original = instruction "shared" in
  let result, data = call config (args ~package_id:"shared" original) in
  if result.Keeper_tool_execution.disposition <> Tool_result.Completed ()
  then fail ("shadowed publish did not complete: " ^ Yojson.Safe.to_string data);
  check string "shadowed status" "created_but_shadowed" (string_field "status" data);
  let winner = Yojson.Safe.Util.member "winner" data in
  check string "winner source" earlier_source_id (string_field "source_id" winner);
  check string "winner package" "shared" (string_field "package_id" winner);
  check bool "reference names the Keeper's package" true
    (Yojson.Safe.Util.member "reference" data
     = Skill_reference.to_yojson (reference_of "shared" original));
  check string "the Keeper's SKILL.md is written" original
    (read_file (Filename.concat base_path ".agents/skills/shared/SKILL.md"));
  (match
     Audit_log.read_entries config
     |> List.filter (fun (entry : Audit_log.audit_entry) ->
       entry.action = Audit_log.Custom "skill_write")
   with
   | [ entry ] ->
     check string "audit status" "created_but_shadowed" (string_field "status" entry.details)
   | entries -> fail (Printf.sprintf "expected one skill_write row, got %d" (List.length entries)));
  (* Control: the same two sources, a name project-masc does not declare. *)
  let fresh = instruction "fresh" in
  let result, data = call config (args ~package_id:"fresh" fresh) in
  if result.Keeper_tool_execution.disposition <> Tool_result.Completed ()
  then fail ("publish did not complete: " ^ Yojson.Safe.to_string data);
  check string "unshadowed status" "created_and_published" (string_field "status" data)
;;

(* The live 09-23 refusal said only "Skill source is not ready", and the
   Keeper guessed the source was undeclared when its folder was missing. A
   folder is now made when missing, so the refusal that remains is a declared
   path that is not a folder: the Keeper must be told which path and why. *)
let test_refusal_names_the_path_and_why () =
  with_workspace ~source_root:Root_regular_file
  @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  let source_id =
    Skill_source_config.source_id_of_string
      Server_keeper_skill_publish.project_agents_source_id
    |> require "source id"
  in
  let error =
    match
      Server_skill_editor.create ~expected_kind:None ~descriptors:(Keeper_tool_descriptor.all_descriptors ())
        ~base_path
        ~source_id
        ~package_id:"blocked"
        ~source_text:(instruction "blocked")
        ~refresh
    with
    | Error error -> error
    | Ok _ -> fail "a regular file in place of the source folder must refuse"
  in
  (match error with
   | Server_skill_editor.Source_not_ready
       (Source_root_not_directory { resolved_path; kind = Unix.S_REG }) ->
     check string "names the declared path" "skills" (Filename.basename resolved_path)
   | other -> fail ("unexpected refusal: " ^ Server_skill_editor.error_to_string other));
  check bool "reason kind on the wire" true
    (Yojson.Safe.Util.(
       Server_skill_editor.error_to_yojson error |> member "reason" |> member "kind")
     = `String "not_directory");
  Atomic.set Workspace_hooks.keeper_skill_publish_fn
    (Server_keeper_skill_publish.publish ~refresh);
  let ((_, data) as outcome) = call config (args ~package_id:"blocked" (instruction "blocked")) in
  failed_with
    ~code:"source_not_ready"
    ~class_:Tool_result.Dependency_unavailable
    ~effect_disposition:Tool_result.Proven_pre_effect
    outcome;
  check string "Keeper reads the same reason"
    (Server_skill_editor.error_to_string error)
    (string_field "message" data)
;;

(* ---- keeper_skill_update ------------------------------------------------ *)

let default_update_hook = Atomic.get Workspace_hooks.keeper_skill_update_fn

let update_args ?(package_id = "proposed") ?(name = "proposed") source_text revision =
  `Assoc
    [ "package_id", `String package_id
    ; "name", `String name
    ; "expected_content_revision", `String revision
    ; "source_text", `String source_text
    ; "evidence", `List [ `String "memory:fact-1" ]
    ]
;;

let call_update config args =
  let result =
    Keeper_skill_update.handle
      ~capability_surface:None
      ~descriptors:(Keeper_tool_descriptor.all_descriptors ())
      ~config
      ~keeper_name
      ~args
  in
  match result.Keeper_tool_execution.data with
  | Some data -> result, data
  | None -> fail "missing typed result"
;;

let revision_of source_text =
  Skill_reference.content_revision_of_source_text source_text
  |> Skill_reference.content_revision_to_string
;;

(* (a) A Keeper replaces the body of a Skill it published: the file on disk is
   the new text, the catalog resolves the new revision and the row records the
   edit as a published reference. *)
let test_update_replaces_and_republishes () =
  with_workspace @@ fun ~base_path ~workspace ~config ~refresh ->
  Atomic.set Workspace_hooks.keeper_skill_publish_fn
    (Server_keeper_skill_publish.publish ~refresh);
  Atomic.set Workspace_hooks.keeper_skill_update_fn
    (Server_keeper_skill_update.update ~refresh);
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.keeper_skill_update_fn default_update_hook)
    (fun () ->
       let original = instruction "proposed" in
       let first = call config (args original) in
       check string "seed published" "created_and_published" (string_field "status" (snd first));
       let path = Filename.concat base_path ".agents/skills/proposed/SKILL.md" in
       let corrected = instruction ~description:"Inspect the lane status, then the receipt." "proposed" in
       let result, data =
         call_update config (update_args corrected (revision_of original))
       in
       check bool "update completed" true
         (result.Keeper_tool_execution.disposition = Tool_result.Completed ());
       check string "update status" "updated_and_published" (string_field "status" data);
       check string "file holds the corrected text" corrected (read_file path);
       check string "the overwritten text is kept" original
         (read_file
            (Filename.concat base_path (string_field "previous_body_path" data)));
       let expected = reference_of "proposed" corrected in
       check bool "result names the new revision" true
         (Yojson.Safe.Util.member "reference" data = Skill_reference.to_yojson expected);
       (match Service.current ~workspace with
        | Some snapshot ->
          check bool "catalog resolves the corrected revision" true
            (Result.is_ok (Skill_catalog_snapshot.resolve_reference snapshot expected))
        | None -> fail "no snapshot after update");
       (match skill_audit_entries config with
        | [ _publish; update ] ->
          check bool "audit row names the corrected reference" true
            (Yojson.Safe.Util.member "reference" update.details
             = Skill_reference.to_yojson expected);
          check string "audit agent" keeper_name update.Audit_log.agent_id;
          check string "audit row names the overwritten revision" (revision_of original)
            (string_field "previous_revision" update.details)
        | entries ->
          fail (Printf.sprintf "expected two skill_write rows, got %d" (List.length entries))))
;;

(* (a') [keeper.skills] names selects context; it does not limit writing
   (askb42e678847909109, task-5370). A Keeper whose selection leaves the Skill
   out still updates it when the revision matches, and the overwritten text is
   kept in skill-history. *)
let test_update_edits_a_skill_outside_the_selection () =
  with_workspace @@ fun ~base_path ~workspace ~config ~refresh ->
  Atomic.set Workspace_hooks.keeper_skill_publish_fn
    (Server_keeper_skill_publish.publish ~refresh);
  Atomic.set Workspace_hooks.keeper_skill_update_fn
    (Server_keeper_skill_update.update ~refresh);
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.keeper_skill_update_fn default_update_hook)
    (fun () ->
       Masc_test_deps.init_unified_tool_registry ();
       let original = instruction "proposed" in
       let first = call config (args original) in
       check string "seed published" "created_and_published" (string_field "status" (snd first));
       let descriptors = Keeper_tool_descriptor.all_descriptors () in
       let snapshot =
         match Service.current ~workspace with
         | Some snapshot -> snapshot
         | None -> fail "no snapshot after publish"
       in
       let catalog, _ = Keeper_skill_catalog.of_snapshot ~descriptors snapshot in
       let surface =
         Keeper_capability_surface.create_with_descriptors
           ~tool_descriptors:descriptors
           ~tool_deny:[]
           ~sandbox_profile:Keeper_types_profile.Docker
           ~skill_names:(Some [ "guide" ])
           ~global_skill_catalog:catalog
           ~skill_inventory:(Keeper_skill_inventory.of_snapshot ~descriptors snapshot)
       in
       let names catalog =
         List.map
           (fun (skill : Keeper_instruction_skill.instruction_skill) ->
              skill.reference.identity.name)
           (Keeper_instruction_skill.instruction_skills_of_catalog catalog)
       in
       check (list string) "the selection leaves the Skill out" []
         (names (Keeper_capability_surface.skill_catalog surface));
       check (list string) "the Skill sits outside the selection" [ "proposed" ]
         (names (Keeper_capability_surface.skill_outside_selection surface));
       let path = Filename.concat base_path ".agents/skills/proposed/SKILL.md" in
       let corrected = instruction ~description:"Inspect the lane status, then the receipt." "proposed" in
       let result =
         Keeper_skill_update.handle
           ~capability_surface:(Some surface)
           ~descriptors:(Keeper_capability_surface.descriptors surface)
           ~config
           ~keeper_name
           ~args:(update_args corrected (revision_of original))
       in
       let data =
         match result.Keeper_tool_execution.data with
         | Some data -> data
         | None -> fail "missing typed result"
       in
       check bool "update completed" true
         (result.Keeper_tool_execution.disposition = Tool_result.Completed ());
       check string "update status" "updated_and_published" (string_field "status" data);
       check string "file holds the corrected text" corrected (read_file path);
       let previous_body_path = string_field "previous_body_path" data in
       check string "the overwritten text is kept in skill-history" "skill-history"
         (Filename.basename (Filename.dirname previous_body_path));
       check string "the kept text is the overwritten body" original
         (read_file (Filename.concat base_path previous_body_path));
       match skill_audit_entries config with
       | [ _publish; update ] ->
         check string "audit agent" keeper_name update.Audit_log.agent_id
       | entries ->
         fail (Printf.sprintf "expected two skill_write rows, got %d" (List.length entries)))
;;

(* (b) The same bytes again: nothing is written and the answer says so. *)
let test_update_unchanged_writes_nothing () =
  with_workspace @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  Atomic.set Workspace_hooks.keeper_skill_publish_fn
    (Server_keeper_skill_publish.publish ~refresh);
  Atomic.set Workspace_hooks.keeper_skill_update_fn
    (Server_keeper_skill_update.update ~refresh);
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.keeper_skill_update_fn default_update_hook)
    (fun () ->
       let original = instruction "proposed" in
       ignore (call config (args original));
       let path = Filename.concat base_path ".agents/skills/proposed/SKILL.md" in
       let before = (Unix.stat path).Unix.st_mtime in
       Unix.sleepf 0.01;
       let result, data =
         call_update config (update_args original (revision_of original))
       in
       check bool "unchanged completed" true
         (result.Keeper_tool_execution.disposition = Tool_result.Completed ());
       check string "unchanged status" "unchanged" (string_field "status" data);
       check string "bytes still the original" original (read_file path);
       check bool "no write happened" true ((Unix.stat path).Unix.st_mtime = before))
;;

(* (c) A stale expected revision is refused before the write: the file keeps
   the bytes another Keeper wrote. *)
let test_update_stale_revision_refuses_before_write () =
  with_workspace @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  Atomic.set Workspace_hooks.keeper_skill_publish_fn
    (Server_keeper_skill_publish.publish ~refresh);
  Atomic.set Workspace_hooks.keeper_skill_update_fn
    (Server_keeper_skill_update.update ~refresh);
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.keeper_skill_update_fn default_update_hook)
    (fun () ->
       let original = instruction "proposed" in
       ignore (call config (args original));
       let path = Filename.concat base_path ".agents/skills/proposed/SKILL.md" in
       let other = instruction ~description:"Written by another Keeper." "proposed" in
       ignore
         (call_update config (update_args other (revision_of original)));
       check string "the other Keeper's bytes are on disk" other (read_file path);
       let stale_writer =
         instruction ~description:"Built on the older copy." "proposed"
       in
       let outcome =
         call_update config (update_args stale_writer (revision_of original))
       in
       failed_with
         ~code:"stale_content_revision"
         ~class_:Tool_result.Policy_rejection
         ~effect_disposition:Tool_result.Proven_pre_effect
         outcome;
       let data = snd outcome in
       check string "stale refusal returns the current text" other
         (string_field "current_source_text" data);
       check string "with the revision of that text" (revision_of other)
         (string_field "current_content_revision" data);
       check string "stale edit did not overwrite" other (read_file path))
;;

(* (d) The operator's sources are read-write in runtime.toml, so the tool itself
   has to refuse a Keeper that names one. *)
let test_update_refuses_another_source () =
  with_workspace @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  Atomic.set Workspace_hooks.keeper_skill_publish_fn
    (Server_keeper_skill_publish.publish ~refresh);
  let original = instruction "proposed" in
  ignore (call config (args original));
  let path = Filename.concat base_path ".agents/skills/proposed/SKILL.md" in
  let arguments =
    match update_args (instruction ~description:"Elsewhere." "proposed") (revision_of original) with
    | `Assoc fields -> `Assoc (("source_id", `String "project-masc") :: fields)
    | other -> other
  in
  failed_with
    ~code:"source_not_permitted"
    ~class_:Tool_result.Policy_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect
    (call_update config arguments);
  check string "nothing written" original (read_file path)
;;

(* (e) A read-only source is refused and the file is left alone. *)
let test_update_refuses_read_only_source () =
  let read_only_config =
    Printf.sprintf
      "[skills]\n\
       resource-read-max-bytes = %d\n\
       [[skills.sources]]\n\
       id = %S\n\
       anchor = \"base-path\"\n\
       path = \".agents/skills\"\n\
       access = \"read-only\"\n"
      resource_read_max_bytes
      Server_keeper_skill_publish.project_agents_source_id
  in
  with_workspace ~config_text:read_only_config
    ~before_publish:(fun ~base_path ->
      Unix.mkdir (Filename.concat base_path ".agents/skills/proposed") 0o700;
      Out_channel.with_open_bin
        (Filename.concat base_path ".agents/skills/proposed/SKILL.md")
        (fun channel -> Out_channel.output_string channel (instruction "proposed")))
  @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  Atomic.set Workspace_hooks.keeper_skill_update_fn
    (Server_keeper_skill_update.update ~refresh);
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.keeper_skill_update_fn default_update_hook)
    (fun () ->
       let original = instruction "proposed" in
       let path = Filename.concat base_path ".agents/skills/proposed/SKILL.md" in
       check string "fixture seeded the file" original (read_file path);
       let corrected = instruction ~description:"Corrected." "proposed" in
       let outcome =
         call_update config (update_args corrected (revision_of original))
       in
       failed_with
         ~code:"source_read_only"
         ~class_:Tool_result.Dependency_unavailable
         ~effect_disposition:Tool_result.Proven_pre_effect
         outcome;
       check string "read-only source untouched" original (read_file path))
;;

(* ---- the branches the first review round left without a test ---------- *)

(* The Board line an update leaves, read back from a Board the test starts over
   the fixture's own base path. *)
let with_board ~base_path f =
  let reset () =
    Board.reset_global_for_test ();
    Board_dispatch.reset_for_test ();
    Board_curation.reset_for_test ()
  in
  reset ();
  (match
     Board_dispatch.init_jsonl ~base_path ~recipient_lookup:Recipient_lookup.none_declared ()
   with
   | Ok () -> ()
   | Error _ -> fail "the fixture Board did not start");
  Fun.protect ~finally:reset f
;;

let skill_update_receipts () =
  Board_dispatch.list_posts_unchecked ~exclude_system:false ~exclude_automation:false ()
  |> List.filter_map (fun (post : Board.post) ->
    match post.meta_json with
    | Some json
      when Yojson.Safe.Util.member "kind" json = `String "skill_update_receipt" ->
      Some json
    | Some _ | None -> None)
;;

let with_update_hook ~refresh f =
  Atomic.set Workspace_hooks.keeper_skill_publish_fn
    (Server_keeper_skill_publish.publish ~refresh);
  Atomic.set Workspace_hooks.keeper_skill_update_fn
    (Server_keeper_skill_update.update ~refresh);
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.keeper_skill_update_fn default_update_hook)
    f
;;

(* (f) An applied update leaves one Board receipt that names the file holding
   the overwritten text, and the audit row names the same revision. *)
let test_update_leaves_a_board_receipt () =
  with_workspace @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  with_board ~base_path @@ fun () ->
  with_update_hook ~refresh @@ fun () ->
  let original = instruction "proposed" in
  ignore (call config (args original));
  let corrected = instruction ~description:"Corrected." "proposed" in
  let _, data = call_update config (update_args corrected (revision_of original)) in
  check string "update status" "updated_and_published" (string_field "status" data);
  match skill_update_receipts () with
  | [ receipt ] ->
    check string "receipt status" "updated_and_published"
      (string_field "status" receipt);
    check string "receipt names the overwritten revision" (revision_of original)
      (string_field "previous_revision" receipt);
    check string "receipt names the kept file" (string_field "previous_body_path" data)
      (string_field "previous_body" receipt);
    check string "receipt editor" keeper_name (string_field "editor" receipt)
  | receipts ->
    fail (Printf.sprintf "expected one receipt, got %d" (List.length receipts))
;;

(* (g) The write begins and fails. The old text is the one record that may be
   all that is left, so the answer names it and the Board line points at it.
   A directory that cannot be written stands in for a failing disk; a process
   that ignores the mode (root) cannot make it fail, so the case is skipped
   there. *)
let test_update_unknown_write_names_the_kept_text () =
  if Unix.geteuid () = 0
  then ()
  else
    with_workspace @@ fun ~base_path ~workspace:_ ~config ~refresh ->
    with_board ~base_path @@ fun () ->
    with_update_hook ~refresh @@ fun () ->
    let original = instruction "proposed" in
    ignore (call config (args original));
    let package_dir = Filename.concat base_path ".agents/skills/proposed" in
    Unix.chmod package_dir 0o500;
    Fun.protect
      ~finally:(fun () -> Unix.chmod package_dir 0o700)
      (fun () ->
         let corrected = instruction ~description:"Will not land." "proposed" in
         let ((_, data) as outcome) =
           call_update config (update_args corrected (revision_of original))
         in
         failed_with
           ~code:"write_failed"
           ~class_:Tool_result.Runtime_failure
           ~effect_disposition:Tool_result.Effect_outcome_unknown
           outcome;
         check string "answer names the overwritten revision" (revision_of original)
           (string_field "previous_content_revision" data);
         check string "the kept file holds the old text" original
           (read_file (Filename.concat base_path (string_field "previous_body_path" data)));
         match skill_update_receipts () with
         | [ receipt ] ->
           check string "receipt status" "write_outcome_unknown"
             (string_field "status" receipt);
           check string "receipt names the kept file"
             (string_field "previous_body_path" data)
             (string_field "previous_body" receipt)
         | receipts ->
           fail (Printf.sprintf "expected one receipt, got %d" (List.length receipts)))
;;

(* (h) The overwritten text cannot be kept, so nothing is written at all. *)
let test_update_refuses_when_the_old_text_cannot_be_kept () =
  with_workspace @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  with_update_hook ~refresh @@ fun () ->
  let original = instruction "proposed" in
  ignore (call config (args original));
  let masc_dir = Workspace.masc_dir config in
  mkdir_if_missing masc_dir;
  Out_channel.with_open_bin (Filename.concat masc_dir "skill-history") (fun channel ->
    Out_channel.output_string channel "a file where the history folder belongs");
  let path = Filename.concat base_path ".agents/skills/proposed/SKILL.md" in
  failed_with
    ~code:"previous_body_not_saved"
    ~class_:Tool_result.Dependency_unavailable
    ~effect_disposition:Tool_result.Proven_pre_effect
    (call_update
       config
       (update_args (instruction ~description:"Not written." "proposed") (revision_of original)));
  check string "file untouched" original (read_file path)
;;

(* (i) The file was changed outside the catalog, so the catalog cannot return
   the file's text. The refusal says reading again will not help instead of
   sending the Keeper to read a revision the file no longer has. *)
let test_update_stale_refusal_without_current_text () =
  with_workspace @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  with_update_hook ~refresh @@ fun () ->
  let original = instruction "proposed" in
  ignore (call config (args original));
  let path = Filename.concat base_path ".agents/skills/proposed/SKILL.md" in
  let outside = instruction ~description:"Edited on disk, never published." "proposed" in
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel outside);
  let ((_, data) as outcome) =
    call_update
      config
      (update_args (instruction ~description:"Built on the old copy." "proposed") (revision_of original))
  in
  failed_with
    ~code:"stale_content_revision"
    ~class_:Tool_result.Policy_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect
    outcome;
  check bool "no current text is offered" true
    (Yojson.Safe.Util.member "current_source_text" data = `Null);
  let message = string_field "message" data in
  let mentions needle =
    let n = String.length needle and m = String.length message in
    let rec go i = i + n <= m && (String.sub message i n = needle || go (i + 1)) in
    go 0
  in
  check bool "says reading again will not match" true (mentions "will not give you a revision");
  check bool "sends the Keeper to the operator" true (mentions "republished");
  check string "the on-disk edit is untouched" outside (read_file path)
;;

(* (j) The hook holds the source line the tool holds. Called without the tool,
   a request naming the operator's source is refused before the file is read. *)
let test_update_hook_refuses_another_source () =
  with_workspace @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  with_update_hook ~refresh @@ fun () ->
  let original = instruction "proposed" in
  ignore (call config (args original));
  let path = Filename.concat base_path ".agents/skills/proposed/SKILL.md" in
  let request =
    match
      Workspace_skill_update.request_of_parts
        ~actor:keeper_name
        ~source_id:"project-masc"
        ~package_id:"proposed"
        ~name:"proposed"
        ~expected_content_revision:(revision_of original)
        ~source_text:(instruction ~description:"Elsewhere." "proposed")
        ~evidence:[ "memory:fact-1" ]
    with
    | Ok request -> request
    | Error message -> fail ("request did not build: " ^ message)
  in
  (match Server_keeper_skill_update.update ~refresh config request with
   | Error (Workspace_skill_update.Refused { code; cause; previous; _ }) ->
     check string "code" "source_not_permitted" code;
     check bool "refused as a request" true
       (cause = Workspace_skill_update.Request_refused);
     check bool "nothing was kept" true (previous = None)
   | Error Workspace_skill_update.Not_installed -> fail "hook reported not installed"
   | Ok _ -> fail "the operator's source must not be edited through the hook");
  check string "nothing written" original (read_file path)
;;

(* (k) SKILL.md replaced by a symlink to a file elsewhere: the update is
   refused and neither the link nor its target is written. *)
let test_update_refuses_a_symlinked_skill_file () =
  with_workspace @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  with_update_hook ~refresh @@ fun () ->
  let original = instruction "proposed" in
  ignore (call config (args original));
  let path = Filename.concat base_path ".agents/skills/proposed/SKILL.md" in
  let target = Filename.concat base_path "elsewhere.md" in
  Out_channel.with_open_bin target (fun channel -> Out_channel.output_string channel original);
  Sys.remove path;
  Unix.symlink target path;
  let result, data =
    call_update
      config
      (update_args (instruction ~description:"Through a link." "proposed") (revision_of original))
  in
  check bool "refused" true
    (result.Keeper_tool_execution.disposition <> Tool_result.Completed ());
  check string "refusal is the editor's path rejection"
    (Server_skill_editor.error_code
       (Server_skill_editor.Source_path_rejected Server_skill_editor.Non_regular_file))
    (string_field "error" data);
  check string "link target untouched" original (read_file target);
  check bool "still a link" true ((Unix.lstat path).Unix.st_kind = Unix.S_LNK)
;;

(* (l) Unlike (i), a reference the catalog does not hold is not a file the
   operator has to republish. The tool answers with the editor's own code and
   sentence, offers no text and does not send the Keeper to the operator: the
   Skill was removed or renamed, or the name is wrong, so the Keeper looks it
   up. *)
let test_update_refuses_a_reference_the_catalog_does_not_hold () =
  with_workspace @@ fun ~base_path ~workspace:_ ~config ~refresh ->
  with_update_hook ~refresh @@ fun () ->
  let original = instruction "proposed" in
  ignore (call config (args original));
  let path = Filename.concat base_path ".agents/skills/proposed/SKILL.md" in
  let ((_, data) as outcome) =
    call_update
      config
      (update_args
         ~package_id:"absent"
         ~name:"absent"
         (instruction ~description:"For a Skill that is not there." "absent")
         (revision_of original))
  in
  failed_with
    ~code:(Server_skill_editor.error_code Server_skill_editor.Reference_not_current)
    ~class_:Tool_result.Policy_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect
    outcome;
  check bool "no current text is offered" true
    (Yojson.Safe.Util.member "current_source_text" data = `Null);
  check string "the editor's own sentence"
    (Server_skill_editor.error_to_string Server_skill_editor.Reference_not_current)
    (string_field "message" data);
  check string "the published file is untouched" original (read_file path)
;;

let () =
  Mirage_crypto_rng_unix.use_default ();
  run
    "Keeper Skill publication"
    [ ( "keeper_skill_publish"
      , [ test_case "refused when no publisher is installed" `Quick test_not_installed
        ; test_case "bad requests are refused before the publisher" `Quick
            test_request_refused_before_hook
        ; test_case "editor outcomes project typed" `Quick test_outcomes_project_typed
        ; test_case "editor path publishes and never overwrites" `Quick
            test_editor_publishes_and_never_overwrites
        ; test_case "audit observation preserves publication" `Quick
            test_audit_observation_preserves_publication
        ; test_case "audit cancellation propagates after write" `Quick
            test_audit_cancellation_propagates_after_write
        ; test_case "audit exception keeps unpublished effect" `Quick
            test_audit_exception_does_not_change_unpublished_effect
        ; test_case "first publish creates the source folder" `Quick
            test_first_publish_creates_the_source_folder
        ; test_case "publish behind an earlier source names the winner" `Quick
            test_publish_behind_an_earlier_source_names_the_winner
        ; test_case "refusal names the path and why" `Quick
            test_refusal_names_the_path_and_why
        ] )
    ; ( "keeper_skill_update"
      , [ test_case "replaces the body and republishes" `Quick
            test_update_replaces_and_republishes
        ; test_case "a Skill outside the names selection is still updated" `Quick
            test_update_edits_a_skill_outside_the_selection
        ; test_case "identical body writes nothing" `Quick
            test_update_unchanged_writes_nothing
        ; test_case "stale revision is refused before the write" `Quick
            test_update_stale_revision_refuses_before_write
        ; test_case "another source is refused" `Quick
            test_update_refuses_another_source
        ; test_case "read-only source is refused" `Quick
            test_update_refuses_read_only_source
        ; test_case "an applied update leaves a Board receipt" `Quick
            test_update_leaves_a_board_receipt
        ; test_case "an unknown write names the kept text" `Quick
            test_update_unknown_write_names_the_kept_text
        ; test_case "old text that cannot be kept stops the write" `Quick
            test_update_refuses_when_the_old_text_cannot_be_kept
        ; test_case "stale refusal without the file's text" `Quick
            test_update_stale_refusal_without_current_text
        ; test_case "the hook refuses another source" `Quick
            test_update_hook_refuses_another_source
        ; test_case "a symlinked SKILL.md is refused" `Quick
            test_update_refuses_a_symlinked_skill_file
        ; test_case "a reference the catalog does not hold is the editor's" `Quick
            test_update_refuses_a_reference_the_catalog_does_not_hold
        ] )
    ]
;;

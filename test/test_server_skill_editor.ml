open Alcotest

module Editor = Server_skill_editor
module Service = Skill_catalog_snapshot_service
module Snapshot = Skill_catalog_snapshot

let with_workspace f =
  let base_path = Filename.temp_file "server-skill-editor-" "" in
  Sys.remove base_path;
  Unix.mkdir base_path 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () -> f base_path)
;;

let write_file path content =
  let channel = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr channel)
    (fun () -> output_string channel content)
;;

let skill_text description body =
  Printf.sprintf
    "---\nname: sample\ndescription: %s\n---\n\n%s\n"
    description
    body
;;

let named_skill_text name description body =
  Printf.sprintf
    "---\nname: %s\ndescription: %s\n---\n\n%s\n"
    name
    description
    body
;;

let workspace_history base_path = Filename.concat base_path ".masc/skill-history"

let check_no_history base_path =
  check bool "no workspace history" false (Sys.file_exists (workspace_history base_path))
;;

let check_previous ~root ~relative_to ~original wire =
  let field name = Yojson.Safe.Util.(wire |> member name |> to_string) in
  check string "history is relative to its owner" relative_to (field "previous_body_root");
  let revision =
    Skill_reference.content_revision_of_source_text original
    |> Skill_reference.content_revision_to_string
  in
  check string "previous revision" revision (field "previous_content_revision");
  let relative = field "previous_body_path" in
  check bool "no absolute host path" true (Filename.is_relative relative);
  let file = Filename.concat root relative in
  check string "stored under the old revision" (revision ^ ".md") (Filename.basename file);
  check string "original bytes can be recovered" original (In_channel.with_open_bin file In_channel.input_all);
  check int "no group or public access" 0 ((Unix.stat file).st_perm land 0o077)
;;

let skill_fixture ~base_path ~access location =
  let root, anchor, configured, user_home =
    match location with
    | `Workspace -> Filename.concat base_path "skills", "base-path", "skills", None
    | `Home home -> Filename.concat home "skills", "user-home", "skills", Some home
    | `Absolute folder ->
      let path = Filename.concat folder "skills" in
      path, "absolute", path, None
  in
  let config_text =
    Printf.sprintf
      "[skills]\nresource-read-max-bytes = 16384\n\n[[skills.sources]]\nid = \"workspace\"\nanchor = %S\npath = %S\naccess = %S\n"
      anchor configured access
  in
  let workspace =
    match Service.workspace_of_base_path ~base_path with
    | Ok workspace -> workspace
    | Error _ -> fail "workspace fixture was rejected"
  in
  let refresh () =
    Ok
      (Service.refresh
         ~workspace
         ~user_home
         ~read_config:(fun () -> { Service.path = "/fixture/runtime.toml"; source_text = config_text }))
  in
  root, refresh
;;

let setup ?(location = `Workspace) base_path ~access =
  let root, refresh = skill_fixture ~base_path ~access location in
  let package = Filename.concat root "sample" in
  Unix.mkdir root 0o700;
  Unix.mkdir package 0o700;
  let skill_path = Filename.concat package "SKILL.md" in
  let source_text = skill_text "Original description." "# Original" in
  write_file skill_path source_text;
  let snapshot =
    match refresh () with
    | Ok (Service.Published snapshot | Unchanged snapshot) -> snapshot
    | Error _ -> fail "snapshot fixture was not published"
  in
  let reference =
    match Snapshot.effective_entries snapshot with
    | [ entry ] -> Snapshot.entry_reference entry
    | _ -> fail "expected one effective Skill"
  in
  skill_path, source_text, reference, refresh
;;

let test_load_preview_and_publish () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh =
    setup base_path ~access:"read-write"
  in
  (match Editor.load ~base_path reference with
   | Error error -> fail (Editor.error_to_string error)
   | Ok loaded ->
     check string "exact source" original loaded.source_text;
     check string "write access" "read_write" (Editor.access_to_string loaded.access);
     let loaded_json = Editor.loaded_to_yojson loaded in
     check string "wire keeps writable source access" "read_write"
       Yojson.Safe.Util.(loaded_json |> member "access" |> to_string);
     (match Skill_reference.of_yojson (Yojson.Safe.Util.member "reference" loaded_json) with
      | Ok wire_ref ->
        check bool "wire keeps exact reference" true (Skill_reference.equal reference wire_ref)
      | Error _ -> fail "wire reference did not decode"));
  let edited = skill_text "Edited description." "# Edited" in
  (match Editor.preview ~base_path reference ~source_text:edited with
   | Error error -> fail (Editor.error_to_string error)
   | Ok preview ->
     check bool "candidate revision changes" false
       (Skill_reference.equal reference preview.reference));
  (match Editor.save ~base_path ~reference ~source_text:edited ~refresh with
   | Error error -> fail (Editor.error_to_string error)
   | Ok (Editor.Saved_and_published { preview; _ } as outcome) ->
     check bool "new exact reference" false
       (Skill_reference.equal reference preview.reference);
     let save_json = Editor.save_outcome_to_yojson outcome in
     check_previous ~root:base_path ~relative_to:"workspace" ~original save_json;
     check string "wire status is saved_and_published" "saved_and_published"
       Yojson.Safe.Util.(save_json |> member "status" |> to_string);
     (match Skill_reference.of_yojson
              Yojson.Safe.Util.(save_json |> member "preview" |> member "reference") with
      | Ok wire_ref ->
        check bool "the receipt carries the saved reference" true
          (Skill_reference.equal preview.reference wire_ref)
      | Error _ -> fail "save receipt has no valid reference")
   | Ok (Unchanged _ | Saved_but_unpublished _) ->
     fail "edited Skill was not saved and published");
  let persisted =
    match Fs_compat.load_owned_regular_file ~ownership_root:(Filename.dirname (Filename.dirname skill_path)) skill_path with
    | Ok (Some text) -> text
    | Ok None | Error _ -> fail "saved SKILL.md could not be read back"
  in
  check string "durable bytes" edited persisted
;;

let test_invalid_candidate_is_never_written () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh =
    setup base_path ~access:"read-write"
  in
  let too_long = String.make 1025 'x' in
  let invalid_sources =
    [ ( "missing name"
      , "---\ndescription: Missing the required name.\n---\nBody\n" )
    ; ( "name mismatch"
      , "---\nname: another-name\ndescription: The names disagree.\n---\nBody\n" )
    ; ( "description too long"
      , Printf.sprintf
          "---\nname: sample\ndescription: %s\n---\nBody\n"
          too_long )
    ; ( "unknown top-level field"
      , "---\nname: sample\ndescription: Reject unknown policy.\ndisable-model-invocation: true\n---\nBody\n" )
    ; ( "Unicode whitespace-only description"
      , "---\nname: sample\ndescription: \xc2\xa0\n---\nBody\n" )
    ]
  in
  List.iter
    (fun (label, invalid) ->
       (match Editor.preview ~base_path reference ~source_text:invalid with
        | Error (Editor.Validation_failed _) -> ()
        | Error error -> fail (label ^ ": wrong preview error: " ^ Editor.error_to_string error)
        | Ok _ -> fail (label ^ ": invalid Skill passed preview"));
       (match Editor.save ~base_path ~reference ~source_text:invalid ~refresh with
        | Error (Editor.Validation_failed _) -> ()
        | Error error -> fail (label ^ ": wrong save error: " ^ Editor.error_to_string error)
        | Ok _ -> fail (label ^ ": invalid Skill was written"));
       let channel = open_in_bin skill_path in
       let persisted =
         Fun.protect
           ~finally:(fun () -> close_in_noerr channel)
           (fun () -> really_input_string channel (in_channel_length channel))
       in
       check string (label ^ ": original survives") original persisted)
    invalid_sources;
  check_no_history base_path
;;

let test_invalid_new_skill_is_never_created () =
  with_workspace @@ fun base_path ->
  let _, _, _, refresh = setup base_path ~access:"read-write" in
  let source_id =
    match Skill_source_config.source_id_of_string "workspace" with
    | Ok value -> value
    | Error detail -> fail detail
  in
  let source_text =
    "---\nname: different-name\ndescription: The package and name disagree.\n---\nBody\n"
  in
  (match
     Editor.create
       ~base_path
       ~source_id
       ~package_id:"not-created"
       ~source_text
       ~refresh
   with
   | Error (Editor.Validation_failed _) -> ()
   | Error error -> fail ("wrong create error: " ^ Editor.error_to_string error)
   | Ok _ -> fail "invalid new Skill was created");
  check
    bool
    "package directory remains absent"
    false
    (Sys.file_exists (Filename.concat base_path "skills/not-created"))
  ;
  let whitespace_package = "alpha " in
  (match
     Editor.create
       ~base_path
       ~source_id
       ~package_id:whitespace_package
       ~source_text:
         "---\nname: alpha\ndescription: The raw directory must match.\n---\nBody\n"
       ~refresh
   with
   | Error (Editor.Validation_failed _) -> ()
   | Error error -> fail ("wrong whitespace create error: " ^ Editor.error_to_string error)
   | Ok _ -> fail "trimmed package directory was created");
  check
    bool
    "whitespace package directory remains absent"
    false
    (Sys.file_exists (Filename.concat base_path ("skills/" ^ whitespace_package)))
;;


let test_new_preview_writes_nothing_and_create_revalidates () =
  with_workspace @@ fun base_path ->
  let _, _, _, refresh = setup base_path ~access:"read-write" in
  let source_id = Skill_source_config.source_id_of_string "workspace" |> Result.get_ok in
  let valid = named_skill_text "authored" "Inspect the lane twice." "# Instructions" in
  let preview = match Editor.preview_new ~source_id ~package_id:"authored" valid with
    | Ok value -> value | Error error -> fail (Editor.error_to_string error) in
  check string "preview binds exact source bytes"
    (Skill_reference.content_revision_to_string (Skill_reference.content_revision_of_source_text valid))
    (Skill_reference.content_revision_to_string preview.reference.content_revision);
  check bool "preview does not create a package" false
    (Sys.file_exists (Filename.concat base_path "skills/authored"));
  (match Editor.create ~base_path ~source_id ~package_id:"authored" ~source_text:valid ~refresh with
   | Ok (Editor.Created_and_published { preview = published; _ } as outcome) ->
     check bool "create revalidates and publishes the exact previewed revision" true
       (Skill_reference.equal published.reference preview.reference);
     let wire = Editor.create_outcome_to_yojson outcome in
     check string "wire status is created_and_published" "created_and_published"
       Yojson.Safe.Util.(wire |> member "status" |> to_string);
     (match Skill_reference.of_yojson
              Yojson.Safe.Util.(wire |> member "preview" |> member "reference") with
      | Ok wire_ref ->
        check bool "wire create receipt binds actual persisted revision" true
          (Skill_reference.equal wire_ref published.reference)
      | Error _ -> fail "create receipt has no valid reference")
   | Ok _ -> fail "authored Skill was not published"
   | Error error -> fail (Editor.error_to_string error))
;;

let test_external_edit_causes_revision_conflict () =
  with_workspace @@ fun base_path ->
  let skill_path, _, reference, refresh = setup base_path ~access:"read-write" in
  let external_text = skill_text "External edit." "# External" in
  write_file skill_path external_text;
  let candidate = skill_text "TUI edit." "# TUI" in
  (match Editor.save ~base_path ~reference ~source_text:candidate ~refresh with
   | Error (Editor.Revision_conflict _) -> ()
   | Error error -> fail ("wrong error: " ^ Editor.error_to_string error)
   | Ok _ -> fail "stale editor overwrote an external edit");
  let persisted =
    let channel = open_in_bin skill_path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr channel)
      (fun () -> really_input_string channel (in_channel_length channel))
  in
  check string "external edit survives" external_text persisted;
  check_no_history base_path
;;

let test_read_only_source_rejects_save () =
  with_workspace @@ fun base_path ->
  let _, _, reference, refresh = setup base_path ~access:"read-only" in
  (match Editor.load ~base_path reference with
   | Error error -> fail (Editor.error_to_string error)
   | Ok loaded ->
     check string "wire keeps read-only source access" "read_only"
       Yojson.Safe.Util.(Editor.loaded_to_yojson loaded |> member "access" |> to_string));
  let candidate = skill_text "Edited." "# Edited" in
  match Editor.save ~base_path ~reference ~source_text:candidate ~refresh with
  | Error Editor.Source_read_only -> check_no_history base_path
  | Error error -> fail ("wrong error: " ^ Editor.error_to_string error)
  | Ok _ -> fail "read-only source accepted a write"
;;

let test_oversized_candidate_is_never_written () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh =
    setup base_path ~access:"read-write"
  in
  let oversized =
    skill_text "Oversized." (String.make (1_048_576 + 1) 'x')
  in
  (match Editor.save ~base_path ~reference ~source_text:oversized ~refresh with
   | Error (Editor.Source_too_large _) -> ()
   | Error error -> fail ("wrong error: " ^ Editor.error_to_string error)
   | Ok _ -> fail "oversized Skill was written");
  let persisted =
    let channel = open_in_bin skill_path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr channel)
      (fun () -> really_input_string channel (in_channel_length channel))
  in
  check string "original survives" original persisted;
  check_no_history base_path
;;

let test_saved_but_unpublished_is_explicit () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, _ = setup base_path ~access:"read-write" in
  let edited = skill_text "Edited description." "# Edited" in
  let refresh () = Error "injected publication failure" in
  (match Editor.save ~base_path ~reference ~source_text:edited ~refresh with
   | Ok (Editor.Saved_but_unpublished { reason; _ } as outcome) ->
     check string "failure is preserved" "injected publication failure" reason;
     let wire = Editor.save_outcome_to_yojson outcome in
     check_previous ~root:base_path ~relative_to:"workspace" ~original wire;
     check string "wire status is saved_but_unpublished" "saved_but_unpublished"
       Yojson.Safe.Util.(wire |> member "status" |> to_string);
     check string "wire retains the actual publication failure" reason
       Yojson.Safe.Util.(wire |> member "reason" |> to_string)
   | Error error -> fail (Editor.error_to_string error)
   | Ok (Unchanged _ | Saved_and_published _) ->
     fail "publication failure was reported as published");
  let persisted =
    let channel = open_in_bin skill_path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr channel)
      (fun () -> really_input_string channel (in_channel_length channel))
  in
  check string "write is not hidden" edited persisted
;;

let test_missing_writable_source_is_discoverable_without_initializing_it () =
  with_workspace @@ fun base_path ->
  Unix.mkdir (Filename.concat base_path "ready") 0o700;
  write_file (Filename.concat base_path "file") "not a directory";
  Unix.symlink "loop" (Filename.concat base_path "loop");
  let config_text =
    "[skills]\nresource-read-max-bytes = 16384\n\n"
    ^ String.concat "\n"
        (List.map
           (fun (id, anchor, path, access) ->
             Printf.sprintf
               "[[skills.sources]]\nid = %S\nanchor = %S\npath = %S\naccess = %S\n"
               id anchor path access)
           [ "ready", "base-path", "ready", "read-write"
           ; "first", "base-path", "future/skills", "read-write"
           ; "read-only", "base-path", "read-only", "read-only"
           ; "file", "base-path", "file", "read-write"
           ; "unavailable", "base-path", "loop/skills", "read-write"
           ; "unresolved", "user-home", "skills", "read-write"
           ])
  in
  let workspace = match Service.workspace_of_base_path ~base_path with
    | Ok workspace -> workspace | Error _ -> fail "workspace fixture was rejected" in
  let refresh () =
    Ok (Service.refresh ~workspace ~user_home:None
      ~read_config:(fun () -> { Service.path = "/fixture/runtime.toml"; source_text = config_text })) in
  (match refresh () with
   | Ok (Service.Published _ | Unchanged _) -> ()
   | Error _ -> fail "snapshot fixture was not published");
  let snapshot = match Service.current ~workspace with
    | Some snapshot -> snapshot | None -> fail "fixture snapshot disappeared" in
  check (list string) "fixture covers each source observation"
    [ "ready"; "missing"; "missing"; "not_directory"; "unavailable"; "unresolved" ]
    (List.map (fun (source : Snapshot.source_scan) -> match source.observation with
       | Source_ready _ -> "ready" | Source_missing _ -> "missing"
       | Source_not_directory _ -> "not_directory" | Source_unavailable _ -> "unavailable"
       | Source_unresolved _ -> "unresolved") (Snapshot.sources snapshot));
  let sources = match Editor.writable_sources ~base_path with
    | Ok sources -> sources | Error error -> fail (Editor.error_to_string error) in
  check (list string) "only ready and initializable sources are offered"
    [ "ready"; "first" ]
    (List.map (fun (source : Editor.writable_source) ->
       Skill_source_config.source_id_to_string source.source_id) sources);
  let future = Filename.concat base_path "future" in
  check bool "discovery leaves missing ancestors untouched" false (Sys.file_exists future);
  check bool "read-only root stays missing" false
    (Sys.file_exists (Filename.concat base_path "read-only"));
  let source_id = match Skill_source_config.source_id_of_string "first" with
    | Ok source_id -> source_id | Error detail -> fail detail in
  (match Editor.create
    ~base_path ~source_id ~package_id:"first-skill" ~source_text:"invalid" ~refresh with
   | Error (Editor.Validation_failed _) -> ()
   | Error error -> fail (Editor.error_to_string error)
   | Ok _ -> fail "invalid source initialized a package");
  check bool "validation precedes source initialization" false (Sys.file_exists future);
  let source_text = named_skill_text "first-skill" "The first procedure." "# Check evidence" in
  (match Editor.create
    ~base_path ~source_id ~package_id:"first-skill" ~source_text ~refresh with
   | Ok (Editor.Created_and_published { preview; _ }) ->
     (match Editor.load ~base_path preview.reference with
      | Ok loaded -> check string "first package is readable by exact reference" source_text loaded.source_text
      | Error error -> fail (Editor.error_to_string error))
   | Ok (Created_but_shadowed _ | Created_but_unpublished _) -> fail "first package was not published"
   | Error error -> fail (Editor.error_to_string error))
;;

let test_create_publishes_without_host_path_input () =
  with_workspace @@ fun base_path ->
  let _, _, _, refresh = setup base_path ~access:"read-write" in
  let source_id =
    match Skill_source_config.source_id_of_string "workspace" with
    | Ok value -> value
    | Error detail -> fail detail
  in
  let source_text =
    named_skill_text "generated" "Generated from Skill Studio." "# Generated"
  in
  (match Editor.writable_sources ~base_path with
   | Ok [ source ] ->
     check
       string
       "source identity only"
       "workspace"
       (Skill_source_config.source_id_to_string source.source_id)
   | Ok _ -> fail "expected one writable source"
   | Error error -> fail (Editor.error_to_string error));
  (match
     Editor.create
       ~base_path
       ~source_id
       ~package_id:"generated"
       ~source_text
       ~refresh
   with
   | Ok (Editor.Created_and_published _) -> ()
   | Ok (Created_but_shadowed _) -> fail "the only source's Skill was shadowed"
   | Ok (Created_but_unpublished _) -> fail "generated Skill was not published"
   | Error error -> fail (Editor.error_to_string error));
  let persisted = Filename.concat base_path "skills/generated/SKILL.md" in
  check bool "created package" true (Sys.file_exists persisted);
  (match
     Editor.create
       ~base_path
       ~source_id
       ~package_id:"generated"
       ~source_text:(named_skill_text "generated" "Replacement." "# Replacement")
       ~refresh
   with
   | Error Editor.Package_already_exists -> ()
   | Error error -> fail ("wrong duplicate error: " ^ Editor.error_to_string error)
   | Ok _ -> fail "create-only path overwrote an existing package")
;;

(* When two sources declare one name, the earlier source wins and the later
   package is its shadow. Keeper turns list
   Skills by name, so a create that lands behind an earlier source is written
   and published but never seen, and the answer has to say whose package is
   seen instead. *)
let test_create_behind_an_earlier_source_names_the_winner () =
  with_workspace @@ fun base_path ->
  let operator_root = Filename.concat base_path "operator-skills" in
  let late_root = Filename.concat base_path "late-skills" in
  Unix.mkdir operator_root 0o700;
  Unix.mkdir late_root 0o700;
  Unix.mkdir (Filename.concat base_path "skills") 0o700;
  Unix.mkdir (Filename.concat operator_root "shared") 0o700;
  write_file
    (Filename.concat operator_root "shared/SKILL.md")
    (named_skill_text "shared" "The operator's procedure." "# Operator");
  Unix.mkdir (Filename.concat late_root "trailing") 0o700;
  write_file
    (Filename.concat late_root "trailing/SKILL.md")
    (named_skill_text "trailing" "A later source's procedure." "# Late");
  let config_text =
    "[skills]\nresource-read-max-bytes = 16384\n\n\
     [[skills.sources]]\nid = \"operator\"\nanchor = \"base-path\"\n\
     path = \"operator-skills\"\naccess = \"read-only\"\n\n\
     [[skills.sources]]\nid = \"workspace\"\nanchor = \"base-path\"\n\
     path = \"skills\"\naccess = \"read-write\"\n\n\
     [[skills.sources]]\nid = \"late\"\nanchor = \"base-path\"\n\
     path = \"late-skills\"\naccess = \"read-only\"\n"
  in
  let workspace =
    match Service.workspace_of_base_path ~base_path with
    | Ok workspace -> workspace
    | Error _ -> fail "workspace fixture was rejected"
  in
  let refresh () =
    Ok
      (Service.refresh
         ~workspace
         ~user_home:None
         ~read_config:(fun () -> { Service.path = "/fixture/runtime.toml"; source_text = config_text }))
  in
  (match refresh () with
   | Ok (Service.Published _ | Unchanged _) -> ()
   | Error _ -> fail "snapshot fixture was not published");
  let source_id =
    match Skill_source_config.source_id_of_string "workspace" with
    | Ok value -> value
    | Error detail -> fail detail
  in
  let create package_id =
    Editor.create
      ~base_path
      ~source_id
      ~package_id
      ~source_text:(named_skill_text package_id "A later procedure." "# Later")
      ~refresh
  in
  (match create "shared" with
   | Ok (Editor.Created_but_shadowed { preview; winner; _ } as outcome) ->
     check string "winner source" "operator"
       (Skill_reference.identity_source_id_to_string winner);
     check string "winner package" "shared"
       (Skill_reference.identity_package_id_to_string winner);
     check string "the shadow is the created package" "workspace"
       (Skill_reference.identity_source_id_to_string preview.reference.identity);
     let json = Editor.create_outcome_to_yojson outcome in
     check string "receipt status" "created_but_shadowed"
       Yojson.Safe.Util.(member "status" json |> to_string);
     check bool "receipt names the winner" true
       (Yojson.Safe.Util.member "winner" json
        = Skill_catalog_snapshot.identity_to_yojson winner)
   | Ok (Created_and_published _) ->
     fail "a package behind an earlier source was reported as the one Keepers see"
   | Ok (Created_but_unpublished { reason; _ }) -> fail ("not published: " ^ reason)
   | Error error -> fail (Editor.error_to_string error));
  check bool "the shadowed package is still written" true
    (Sys.file_exists (Filename.concat base_path "skills/shared/SKILL.md"));
  (* The other side of a shadow: a later source already declares the name,
     so the created package is the winner and must not be reported as
     shadowed by itself. *)
  (match create "trailing" with
   | Ok (Editor.Created_and_published { preview; snapshot_revision = _ }) ->
     let created = preview.reference.identity in
     let published =
       match Service.current ~workspace with
       | Some snapshot -> snapshot
       | None -> fail "no snapshot after the create"
     in
     check bool "the created package shadows the later source's" true
       (List.exists
          (fun (shadow : Snapshot.shadow) ->
             Skill_reference.equal_identity shadow.winner created
             && String.equal
                  "late"
                  (Skill_reference.identity_source_id_to_string shadow.shadowed))
          (Snapshot.shadows published))
   | Ok (Created_but_shadowed { winner; _ }) ->
     fail
       ("the winner of a shadow was reported shadowed by "
        ^ Skill_reference.identity_source_id_to_string winner)
   | Ok (Created_but_unpublished { reason; _ }) -> fail ("not published: " ^ reason)
   | Error error -> fail (Editor.error_to_string error));
  (* Control: the same sources, a name no earlier source declares. *)
  match create "fresh" with
  | Ok (Editor.Created_and_published _) -> ()
  | Ok (Created_but_shadowed { winner; _ }) ->
    fail
      ("a name no earlier source declares was shadowed by "
       ^ Skill_reference.identity_package_id_to_string winner)
  | Ok (Created_but_unpublished { reason; _ }) -> fail ("not published: " ^ reason)
  | Error error -> fail (Editor.error_to_string error)
;;

let read_file path =
  let channel = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr channel)
    (fun () -> really_input_string channel (in_channel_length channel))
;;

let test_unchanged_skips_history () =
  with_workspace @@ fun base_path ->
  let _, original, reference, _ = setup base_path ~access:"read-write" in
  let refresh () = fail "unchanged text must not publish" in
  match Editor.save ~base_path ~reference ~source_text:original ~refresh with
  | Ok (Editor.Unchanged _ as result) ->
    check_no_history base_path;
    let receipt = Editor.save_outcome_to_yojson result in
    check bool "no receipt for bytes not replaced" true
      (Yojson.Safe.Util.member "previous_body_path" receipt = `Null)
  | Ok (Saved_and_published _ | Saved_but_unpublished _) -> fail "same text was written"
  | Error error -> fail (Editor.error_to_string error)
;;

let test_private_history () =
  List.iter
    (fun location ->
       with_workspace @@ fun base_path ->
       with_workspace @@ fun folder ->
       let location = match location with `Home -> `Home folder | `Absolute -> `Absolute folder in
       let skill_path, original, reference, refresh =
         setup ~location base_path ~access:"read-write"
       in
       let root = Filename.concat folder "skills" in
       let source_text = skill_text "Edited elsewhere." "# Changed" in
       match Editor.save ~base_path ~reference ~source_text ~refresh with
       | Ok (Editor.Saved_and_published _ as outcome) ->
         check_previous ~root ~relative_to:"source" ~original (Editor.save_outcome_to_yojson outcome);
         check_no_history base_path;
         check string "the chosen file changed" source_text (read_file skill_path);
         (match refresh () with
          | Ok (Service.Published snapshot | Unchanged snapshot) ->
            check int "history is absent from the catalog" 1
              (List.length (Snapshot.effective_entries snapshot))
          | Error _ -> fail "publication failed")
       | Ok (Unchanged _ | Saved_but_unpublished _) -> fail "replacement not published"
       | Error error -> fail (Editor.error_to_string error))
    [ `Home; `Absolute ]
;;

let test_history_refusal () =
  List.iter
    (fun obstruction ->
       with_workspace @@ fun base_path ->
       with_workspace @@ fun elsewhere ->
       let skill_path, original, reference, _ = setup base_path ~access:"read-write" in
       let history = workspace_history base_path in
       Unix.mkdir (Filename.dirname history) 0o700;
       let name = Skill_reference.content_revision_to_string reference.content_revision ^ ".md" in
       let archive = Filename.concat history name in
       let other = Filename.concat elsewhere name in
       let different = "a different text" in
       let blocked_file, expected_reason =
         match obstruction with
         | `Directory_link -> Unix.symlink elsewhere history; None, "directory_unavailable"
         | `Leaf_link ->
           Unix.mkdir history 0o700;
           write_file other different;
           Unix.symlink other archive;
           Some other, "archive_unreadable"
         | `Not_private | `Wrong_contents ->
           Unix.mkdir history 0o700;
           Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_binary ] 0o600 archive
             (fun out ->
                if obstruction = `Not_private
                then Unix.fchmod (Unix.descr_of_out_channel out) 0o640;
                Out_channel.output_string out different);
           Some archive, (if obstruction = `Not_private then "archive_not_private" else "archive_mismatch")
       in
       let refresh () = fail "refused replacement must not publish" in
       let source_text = skill_text "Must not replace the original." "# Attempt" in
       (match Editor.save ~base_path ~reference ~source_text ~refresh with
        | Error (Editor.Previous_body_not_saved _ as error) ->
          check string "refusal code" "previous_body_not_saved" (Editor.error_code error);
          let wire = Editor.error_to_yojson error in
          check string "why the archive was refused" expected_reason
            Yojson.Safe.Util.(member "reason" wire |> to_string);
          let response = Yojson.Safe.to_string wire in
          List.iter (fun private_text ->
              check bool "no local path or archived text in the error" false
                (String_util.contains_substring response private_text))
            [ base_path; elsewhere; different ];
          check bool "no recovery receipt" true (Option.is_none (Editor.error_previous error))
        | Error error -> fail (Editor.error_to_string error)
        | Ok _ -> fail "replacement without a readable, matching original");
       check string "original survives" original (read_file skill_path);
       match blocked_file with
       | None -> check bool "no write through directory link" false (Sys.file_exists other)
       | Some path -> check string "other file untouched" different (read_file path))
    [ `Directory_link; `Leaf_link; `Not_private; `Wrong_contents ]
;;

let test_retry_unconfirmed_archive () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh = setup base_path ~access:"read-write" in
  let revision = Skill_reference.content_revision_to_string reference.content_revision in
  let path = Filename.concat (workspace_history base_path) (revision ^ ".md") in
  let module KF = Masc.Keeper_fs in
  let stage = KF.Parent_directory_fsync_after_rename in
  (match KF.For_testing.save_bytes_durable_atomic ~ownership_root:base_path
           ~before_stage:(fun step -> if step = stage then failwith "injected sync failure")
           path original with
   | Error { renamed = true; stage = KF.Parent_directory_fsync_after_rename; _ } -> ()
   | Error error -> fail (KF.durable_write_error_to_string error)
   | Ok () -> fail "injected sync failure did not reach the archive");
  let before = Unix.lstat path in
  check string "an unconfirmed rename is already readable" original (read_file path);
  let source_text = skill_text "Retry." "# After retry" in
  match Editor.save ~base_path ~reference ~source_text ~refresh with
  | Ok (Editor.Saved_and_published _ as result) ->
    check bool "retry committed a fresh file" true ((Unix.lstat path).st_ino <> before.st_ino);
    check_previous ~root:base_path ~relative_to:"workspace" ~original
      (Editor.save_outcome_to_yojson result);
    check string "the requested edit is installed" source_text (read_file skill_path)
  | Ok (Unchanged _ | Saved_but_unpublished _) -> fail "retry did not publish"
  | Error error -> fail (Editor.error_to_string error)
;;

let test_history_refuses_a_linked_root_before_mkdir () =
  with_workspace @@ fun base_path ->
  with_workspace @@ fun elsewhere ->
  let link = Filename.concat base_path "linked-root" in
  Unix.symlink elsewhere link;
  let original = skill_text "Private." "# Original" in
  let revision = Skill_reference.content_revision_of_source_text original in
  (match Server_skill_history.keep ~base_path:link ~source_root:base_path
           ~anchor:Skill_source_config.Base_path ~revision original with
   | Error Root_unavailable -> ()
   | Error problem -> fail (Server_skill_history.reason problem)
   | Ok _ -> fail "accepted a symbolic link in place of the history root");
  check int "no subfolder created through a link" 0 (Array.length (Sys.readdir elsewhere))
;;

(* The kept text is then the only copy of what was there before the change. *)
let save_changed_while_the_original_is_kept change check_result =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh = setup base_path ~access:"read-write" in
  let source_text = skill_text "TUI edit." "# TUI" in
  let archive =
    Filename.concat (workspace_history base_path)
      (Skill_reference.content_revision_to_string reference.content_revision ^ ".md")
  in
  let result =
    Editor.For_testing.save
      ~after_archive:(fun () ->
        check string "the original is kept before the change" original (read_file archive);
        change skill_path)
      ~base_path ~reference ~source_text ~refresh
  in
  check_result skill_path result;
  check string "the text before it is still kept" original (read_file archive);
  check int "nothing else was kept" 1 (Array.length (Sys.readdir (workspace_history base_path)))
;;

let test_external_edit_while_the_original_is_kept () =
  let external_text = skill_text "External edit." "# External" in
  save_changed_while_the_original_is_kept
    (fun skill_path -> write_file skill_path external_text)
    (fun skill_path result ->
      (match result with
       | Error (Editor.Revision_conflict _) -> ()
       | Error error -> fail ("wrong error: " ^ Editor.error_to_string error)
       | Ok _ -> fail "the save replaced an edit made while the original was kept");
      check string "external edit survives" external_text (read_file skill_path))
;;

let test_removal_while_the_original_is_kept () =
  save_changed_while_the_original_is_kept Sys.remove (fun skill_path result ->
    (match result with
     | Error Editor.Source_file_missing -> ()
     | Error error -> fail ("wrong error: " ^ Editor.error_to_string error)
     | Ok _ -> fail "the save brought back a file removed while the original was kept");
    check bool "the file stays removed" false (Sys.file_exists skill_path))
;;

let test_two_edits_from_same_revision () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh = setup base_path ~access:"read-write" in
  let save source_text () = Editor.save ~base_path ~reference ~source_text ~refresh in
  let first = skill_text "First writer." "# First" in
  let second = skill_text "Second writer." "# Second" in
  let saved, expected =
    match Eio.Fiber.pair (save first) (save second) with
    | Ok result, Error (Editor.Revision_conflict _) -> result, first
    | Error (Editor.Revision_conflict _), Ok result -> result, second
    | Ok _, Ok _ -> fail "both updates replaced the same revision"
    | Error error, _ | _, Error error -> fail (Editor.error_to_string error)
  in
  check_previous ~root:base_path ~relative_to:"workspace" ~original
    (Editor.save_outcome_to_yojson saved);
  check string "only the accepted change remains" expected (read_file skill_path);
  check int "only its predecessor was kept" 1 (Array.length (Sys.readdir (workspace_history base_path)))
;;

let test_source_rebound_under_lock () =
  with_workspace @@ fun base_path ->
  with_workspace @@ fun folder ->
  let skill_path, original, reference, refresh = setup base_path ~access:"read-write" in
  let other_path =
    let lock = Masc.Keeper_fs.acquire_path_lock skill_path in
    Fun.protect
      ~finally:(fun () -> Masc.Keeper_fs.release_path_lock skill_path lock)
      (fun () ->
         Eio.Switch.run @@ fun sw ->
         let waiting, other_path =
           Eio.Mutex.use_rw ~protect:true (Masc.Keeper_fs.path_lock_mutex lock) (fun () ->
             let waiting = Eio.Fiber.fork_promise ~sw (fun () ->
               let source_text = skill_text "Wrong path." "# Attempt" in
               Editor.save ~base_path ~reference ~source_text ~refresh)
             in
             let other_path, _, other_reference, _ =
               setup ~location:(`Home folder) base_path ~access:"read-write"
             in
             check bool "the second root serves the same identity and revision" true
               (Skill_reference.equal reference other_reference);
             waiting, other_path)
         in
         (match Eio.Promise.await_exn waiting with
          | Error (Editor.Source_path_rejected Identity_changed) -> ()
          | Error error -> fail (Editor.error_to_string error)
          | Ok _ -> fail "save followed a moved source beyond the lock");
         other_path)
  in
  check string "locked path unchanged" original (read_file skill_path);
  check string "new source unchanged" original (read_file other_path);
  check_no_history base_path
;;

let test_delete_exact_reference_and_publish () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh = setup base_path ~access:"read-write" in
  let recovery_id =
    match Editor.delete ~base_path ~reference ~confirmed:true ~refresh with
    | Ok
        (Editor.Deleted_and_published
           { reference = deleted
           ; recovery_id
           ; disposition = Quarantine_retained
           ; _
           }) ->
      check bool "deleted exact reference" true (Skill_reference.equal reference deleted);
      recovery_id
    | Ok (Deleted_and_published _) -> fail "successful delete did not retain recovery"
    | Ok (Deleted_but_unpublished _) -> fail "deleted Skill was not published"
    | Error error -> fail (Editor.error_to_string error)
  in
  check bool "SKILL.md removed" false (Sys.file_exists skill_path);
  let source_root = Filename.dirname (Filename.dirname skill_path) in
  let recovery_path = Editor.For_testing.recovery_file_path ~source_root ~recovery_id in
  check string "exact bytes retained" original (read_file recovery_path);
  (match Editor.load ~base_path reference with
   | Error Editor.Reference_not_current -> ()
   | Error error -> fail ("wrong post-delete error: " ^ Editor.error_to_string error)
   | Ok _ -> fail "published snapshot retained the deleted reference")
;;

let delete_package_directory ~base_path ~reference ~refresh =
  match Editor.delete ~base_path ~reference ~confirmed:true ~refresh with
  | Ok (Editor.Deleted_and_published { package_directory; _ }) -> package_directory
  | Ok (Deleted_but_unpublished _) -> fail "deleted Skill was not published"
  | Error error -> fail (Editor.error_to_string error)
;;

(* #38594: delete moved SKILL.md out and left the package folder, so the same
   package id could never be created again. *)
let test_delete_removes_empty_package_and_id_is_reusable () =
  with_workspace @@ fun base_path ->
  let skill_path, _, reference, refresh = setup base_path ~access:"read-write" in
  let package_dir = Filename.dirname skill_path in
  (match delete_package_directory ~base_path ~reference ~refresh with
   | Editor.Package_directory_removed -> ()
   | Package_directory_kept_non_empty -> fail "an empty package folder was kept"
   | Package_directory_removed_unsynced detail -> fail detail
   | Package_directory_remove_failed detail -> fail detail);
  check bool "package folder removed" false (Sys.file_exists package_dir);
  let source_id =
    match Skill_source_config.source_id_of_string "workspace" with
    | Ok value -> value
    | Error detail -> fail detail
  in
  let recreated = skill_text "Recreated." "# Recreated" in
  (match
     Editor.create
       ~base_path
       ~source_id
       ~package_id:"sample"
       ~source_text:recreated
       ~refresh
   with
   | Ok (Editor.Created_and_published _) -> ()
   | Ok (Created_but_shadowed { winner; _ }) ->
     fail
       ("the recreated Skill was shadowed by "
        ^ Skill_reference.identity_package_id_to_string winner)
   | Ok (Created_but_unpublished _) -> fail "recreated Skill was not published"
   | Error error -> fail ("same package id was refused: " ^ Editor.error_to_string error));
  check string "recreated SKILL.md" recreated (read_file skill_path)
;;

let test_delete_keeps_package_with_other_files () =
  with_workspace @@ fun base_path ->
  let skill_path, _, reference, refresh = setup base_path ~access:"read-write" in
  let package_dir = Filename.dirname skill_path in
  let references_dir = Filename.concat package_dir "references" in
  Unix.mkdir references_dir 0o700;
  let note = Filename.concat references_dir "note.md" in
  write_file note "kept";
  let outcome =
    match Editor.delete ~base_path ~reference ~confirmed:true ~refresh with
    | Ok outcome -> outcome
    | Error error -> fail (Editor.error_to_string error)
  in
  (match outcome with
   | Editor.Deleted_and_published { package_directory = Package_directory_kept_non_empty; _ }
     -> ()
   | Deleted_and_published _ -> fail "a folder with other files was not reported as kept"
   | Deleted_but_unpublished _ -> fail "deleted Skill was not published");
  (* The row the delete route writes: a kept folder is what a later
     package_already_exists for this id traces back to. *)
  let audit_outcome, details =
    Server_routes_http_routes_skills.For_testing.skill_delete_audit_of_outcome outcome
  in
  check bool "audit outcome" true (audit_outcome = Masc.Audit_log.Success);
  check
    string
    "audit row package_directory"
    "kept_non_empty"
    Yojson.Safe.Util.(details |> member "package_directory" |> member "kind" |> to_string);
  check bool "SKILL.md moved out" false (Sys.file_exists skill_path);
  check string "other file untouched" "kept" (read_file note)
;;

let test_delete_stale_revision_does_not_mutate () =
  with_workspace @@ fun base_path ->
  let skill_path, _, reference, refresh = setup base_path ~access:"read-write" in
  let external_text = skill_text "External edit." "# External" in
  write_file skill_path external_text;
  (match Editor.delete ~base_path ~reference ~confirmed:true ~refresh with
   | Error (Editor.Revision_conflict _) -> ()
   | Error error -> fail ("wrong stale error: " ^ Editor.error_to_string error)
   | Ok _ -> fail "stale reference deleted the externally edited Skill");
  check string "external edit survives" external_text (read_file skill_path)
;;

let test_delete_stale_published_revision_does_not_mutate () =
  with_workspace @@ fun base_path ->
  let skill_path, _, reference, refresh = setup base_path ~access:"read-write" in
  let replacement = skill_text "Published replacement." "# Replacement" in
  (match Editor.save ~base_path ~reference ~source_text:replacement ~refresh with
   | Ok (Editor.Saved_and_published _) -> ()
   | Error error -> fail (Editor.error_to_string error)
   | Ok (Unchanged _ | Saved_but_unpublished _) ->
     fail "replacement revision was not published");
  (match Editor.delete ~base_path ~reference ~confirmed:true ~refresh with
   | Error (Editor.Revision_conflict { actual }) ->
     check
       string
       "published actual revision"
       (Skill_reference.content_revision_of_source_text replacement
        |> Skill_reference.content_revision_to_string)
       (Skill_reference.content_revision_to_string actual)
   | Error error -> fail ("wrong published stale error: " ^ Editor.error_to_string error)
   | Ok _ -> fail "stale published reference deleted the replacement Skill");
  check string "published replacement survives" replacement (read_file skill_path)
;;

let replace_file_atomically path source_text =
  let replacement_path = path ^ ".external-replacement" in
  write_file replacement_path source_text;
  Unix.rename replacement_path path
;;

let test_delete_quarantines_then_restores_pre_mutation_replacement () =
  with_workspace @@ fun base_path ->
  let skill_path, _, reference, refresh = setup base_path ~access:"read-write" in
  let replacement = skill_text "Concurrent replacement." "# Replacement" in
  let refresh_called = ref false in
  let observed_refresh () =
    refresh_called := true;
    refresh ()
  in
  (match
     Editor.For_testing.delete
       ~before_quarantine:(fun () -> replace_file_atomically skill_path replacement)
       ~after_move:(fun () -> ())
       ~after_quarantine:(fun () -> ())
       ~after_verification:(fun () -> ())
       ~base_path
       ~reference
       ~confirmed:true
       ~refresh:observed_refresh
   with
   | Error
       (Editor.Delete_revision_conflict
          { actual; disposition = Original_restored; _ }) ->
     check
       string
       "replacement revision"
       (Skill_reference.content_revision_of_source_text replacement
        |> Skill_reference.content_revision_to_string)
       (Skill_reference.content_revision_to_string actual)
   | Error error -> fail ("wrong quarantine race error: " ^ Editor.error_to_string error)
   | Ok _ -> fail "pre-mutation replacement was reported as deleted");
  check bool "mismatch never publishes" false !refresh_called;
  check string "newer bytes restored" replacement (read_file skill_path)
;;

let test_delete_retains_quarantine_when_original_reappears () =
  with_workspace @@ fun base_path ->
  let skill_path, _, reference, refresh = setup base_path ~access:"read-write" in
  let quarantined_replacement =
    skill_text "Replacement moved to recovery." "# Quarantined"
  in
  let concurrent_original =
    skill_text "Replacement recreated at source." "# Current"
  in
  let refresh_called = ref false in
  let observed_refresh () =
    refresh_called := true;
    refresh ()
  in
  let recovery_id =
    match
      Editor.For_testing.delete
        ~before_quarantine:(fun () ->
          replace_file_atomically skill_path quarantined_replacement)
        ~after_move:(fun () -> ())
        ~after_quarantine:(fun () -> write_file skill_path concurrent_original)
        ~after_verification:(fun () -> ())
        ~base_path
        ~reference
        ~confirmed:true
        ~refresh:observed_refresh
    with
    | Error
        (Editor.Recovery_required
           { observed = Some actual
           ; recovery_id
           ; disposition = Quarantine_retained
           ; _
           }) ->
      check
        string
        "quarantined revision"
        (Skill_reference.content_revision_of_source_text quarantined_replacement
         |> Skill_reference.content_revision_to_string)
        (Skill_reference.content_revision_to_string actual);
      recovery_id
    | Error error -> fail ("wrong retained quarantine error: " ^ Editor.error_to_string error)
    | Ok _ -> fail "two-version race was reported as deleted"
  in
  check bool "recovery-required never publishes" false !refresh_called;
  check string "current source survives" concurrent_original (read_file skill_path);
  let source_root = Filename.dirname (Filename.dirname skill_path) in
  let recovery_path = Editor.For_testing.recovery_file_path ~source_root ~recovery_id in
  check
    string
    "quarantined replacement survives"
    quarantined_replacement
    (read_file recovery_path)
;;

let write_all fd source_text =
  let rec loop offset =
    if offset < String.length source_text
    then
      let written =
        Unix.write_substring fd source_text offset (String.length source_text - offset)
      in
      loop (offset + written)
  in
  loop 0
;;

let test_delete_retains_open_fd_write_after_verification () =
  with_workspace @@ fun base_path ->
  let skill_path, _, reference, refresh = setup base_path ~access:"read-write" in
  let later_bytes = skill_text "Open descriptor update." "# Later" in
  let fd = Unix.openfile skill_path [ Unix.O_WRONLY ] 0 in
  Fun.protect
    ~finally:(fun () -> Unix.close fd)
    (fun () ->
       let recovery_id =
         match
           Editor.For_testing.delete
             ~before_quarantine:(fun () -> ())
             ~after_move:(fun () -> ())
             ~after_quarantine:(fun () -> ())
             ~after_verification:(fun () ->
               Unix.ftruncate fd 0;
               write_all fd later_bytes;
               Unix.fsync fd)
             ~base_path
             ~reference
             ~confirmed:true
             ~refresh
         with
         | Ok
             (Editor.Deleted_and_published
                { recovery_id; disposition = Quarantine_retained; _ }) ->
           recovery_id
         | Ok (Deleted_and_published _) ->
           fail "open-fd delete did not retain recovery"
         | Ok (Deleted_but_unpublished _) -> fail "open-fd delete was not published"
         | Error error -> fail (Editor.error_to_string error)
       in
       check bool "source name remains absent" false (Sys.file_exists skill_path);
       let source_root = Filename.dirname (Filename.dirname skill_path) in
       let recovery_path =
         Editor.For_testing.recovery_file_path ~source_root ~recovery_id
       in
       check string "post-verification bytes retained" later_bytes (read_file recovery_path))
;;

let recovery_path skill_path recovery_id =
  let source_root = Filename.dirname (Filename.dirname skill_path) in
  Editor.For_testing.recovery_file_path ~source_root ~recovery_id
;;

let test_delete_cancellation_immediately_after_move_is_typed () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh = setup base_path ~access:"read-write" in
  let refresh_called = ref false in
  let recovery_id, error =
    match
      Editor.For_testing.delete
        ~before_quarantine:(fun () -> ())
        ~after_move:(fun () ->
          raise (Eio.Cancel.Cancelled (Failure "cancel after move")))
        ~after_quarantine:(fun () -> ())
        ~after_verification:(fun () -> ())
        ~base_path
        ~reference
        ~confirmed:true
        ~refresh:(fun () -> refresh_called := true; refresh ())
    with
    | Error
        (Editor.Quarantine_failed
           ({ candidate_moved = true
            ; recovery_id = Some recovery_id
            ; disposition = Some Quarantine_retained
            ; cause = Recovery_cancelled Quarantine_settlement
            } as error)) ->
      recovery_id, Editor.Quarantine_failed error
    | Error error -> fail (Editor.error_to_string error)
    | Ok _ -> fail "post-move cancellation escaped as success"
  in
  check bool "cancelled move never refreshes" false !refresh_called;
  check bool "source moved" false (Sys.file_exists skill_path);
  check string "cancelled candidate retained" original (read_file (recovery_path skill_path recovery_id));
  (match Editor.error_recovery error with
   | Some (observed_id, Quarantine_retained) ->
     check string "audit recovery id" recovery_id observed_id
   | _ -> fail "moved quarantine error omitted audit recovery");
  let json = Editor.error_to_yojson error in
  check
    string
    "serialized disposition"
    "quarantine_retained"
    Yojson.Safe.Util.(json |> member "recovery_disposition" |> to_string);
  check
    string
    "serialized cancellation stage"
    "quarantine_settlement"
    Yojson.Safe.Util.(json |> member "cause" |> member "stage" |> to_string)
;;

let test_delete_parent_cancellation_while_waiting_for_path_lock () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh = setup base_path ~access:"read-write" in
  let refresh_called = ref false in
  let observed_refresh () =
    refresh_called := true;
    refresh ()
  in
  let lock = Masc.Keeper_fs.acquire_path_lock skill_path in
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_fs.release_path_lock skill_path lock)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let holder_entered, resolve_holder_entered = Eio.Promise.create () in
       let release_holder, resolve_release_holder = Eio.Promise.create () in
       Eio.Fiber.fork ~sw (fun () ->
         Eio.Mutex.use_rw
           ~protect:true
           (Masc.Keeper_fs.path_lock_mutex lock)
           (fun () ->
              Eio.Promise.resolve resolve_holder_entered ();
              Eio.Promise.await release_holder));
       Eio.Promise.await holder_entered;
       let cancellation_context, resolve_cancellation_context = Eio.Promise.create () in
       let child_result, resolve_child_result = Eio.Promise.create () in
       Eio.Fiber.fork ~sw (fun () ->
         let result =
           try
             Eio.Cancel.sub (fun cancellation ->
               Eio.Promise.resolve resolve_cancellation_context cancellation;
               ignore
                 (Editor.delete
                    ~base_path
                    ~reference
                    ~confirmed:true
                    ~refresh:observed_refresh));
             `Returned
           with
           | Eio.Cancel.Cancelled _ -> `Cancelled
         in
         Eio.Promise.resolve resolve_child_result result);
       let cancellation = Eio.Promise.await cancellation_context in
       Eio.Cancel.cancel cancellation (Failure "cancel path-lock waiter");
       Eio.Promise.resolve resolve_release_holder ();
       (match Eio.Promise.await child_result with
        | `Cancelled -> ()
        | `Returned -> fail "path-lock cancellation was protected"));
  check bool "cancelled waiter never refreshes" false !refresh_called;
  check string "cancelled waiter leaves SKILL.md unchanged" original (read_file skill_path);
  let source_root = Filename.dirname (Filename.dirname skill_path) in
  check
    (list string)
    "cancelled waiter creates no recovery candidate"
    [ "sample" ]
    (Sys.readdir source_root |> Array.to_list |> List.sort String.compare)
;;

let test_delete_cancellation_after_verification_is_typed () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh = setup base_path ~access:"read-write" in
  let recovery_id =
    match
      Editor.For_testing.delete
        ~before_quarantine:(fun () -> ())
        ~after_move:(fun () -> ())
        ~after_quarantine:(fun () -> ())
        ~after_verification:(fun () ->
          raise (Eio.Cancel.Cancelled (Failure "cancel after verification")))
        ~base_path
        ~reference
        ~confirmed:true
        ~refresh
    with
    | Error
        (Editor.Recovery_required
           { recovery_id
           ; disposition = Quarantine_retained
           ; cause = Recovery_cancelled After_verification
           ; _
           }) ->
      recovery_id
    | Error error -> fail (Editor.error_to_string error)
    | Ok _ -> fail "post-verification cancellation escaped as success"
  in
  check string "verified candidate retained" original (read_file (recovery_path skill_path recovery_id))
;;

let test_delete_cancellation_after_quarantine_is_typed () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh = setup base_path ~access:"read-write" in
  let recovery_id =
    match
      Editor.For_testing.delete
        ~before_quarantine:(fun () -> ())
        ~after_move:(fun () -> ())
        ~after_quarantine:(fun () ->
          raise (Eio.Cancel.Cancelled (Failure "cancel after quarantine")))
        ~after_verification:(fun () -> ())
        ~base_path
        ~reference
        ~confirmed:true
        ~refresh
    with
    | Error
        (Editor.Recovery_required
           ({ recovery_id
            ; disposition = Quarantine_retained
            ; cause = Recovery_cancelled After_quarantine
            ; _
            } as recovery)) ->
      (match Editor.error_recovery (Editor.Recovery_required recovery) with
       | Some (observed_id, Quarantine_retained) ->
         check string "audit recovery id" recovery_id observed_id
       | _ -> fail "after-quarantine cancellation omitted audit recovery");
      recovery_id
    | Error error -> fail (Editor.error_to_string error)
    | Ok _ -> fail "after-quarantine cancellation escaped as success"
  in
  check string "quarantine-cancelled candidate retained" original (read_file (recovery_path skill_path recovery_id))
;;

let test_delete_refresh_cancellation_is_unpublished () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, _ = setup base_path ~access:"read-write" in
  let recovery_id =
    match
      Editor.delete
        ~base_path
        ~reference
        ~confirmed:true
        ~refresh:(fun () ->
          raise (Eio.Cancel.Cancelled (Failure "cancel refresh")))
    with
    | Ok
        (Editor.Deleted_but_unpublished
           ({ reason = Publication_cancelled
            ; recovery_id
            ; disposition = Quarantine_retained
            ; _
            } as outcome)) ->
      let json = Editor.delete_outcome_to_yojson (Editor.Deleted_but_unpublished outcome) in
      check
        string
        "serialized refresh cancellation"
        "snapshot refresh cancelled"
        Yojson.Safe.Util.(json |> member "reason" |> to_string);
      (* An unpublished delete still moved the Skill out, so its audit row is
         a failure that still says what happened to the folder. *)
      let audit_outcome, details =
        Server_routes_http_routes_skills.For_testing.skill_delete_audit_of_outcome
          (Editor.Deleted_but_unpublished outcome)
      in
      check bool "audit outcome is a failure" true
        (audit_outcome = Masc.Audit_log.Failure "snapshot refresh cancelled");
      check
        string
        "audit row package_directory"
        "removed"
        Yojson.Safe.Util.(details |> member "package_directory" |> member "kind" |> to_string);
      recovery_id
    | Ok _ -> fail "refresh cancellation was reported as published"
    | Error error -> fail (Editor.error_to_string error)
  in
  check string "refresh-cancelled candidate retained" original (read_file (recovery_path skill_path recovery_id))
;;

let test_delete_moved_settlement_failure_is_typed () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh = setup base_path ~access:"read-write" in
  let recovery_id =
    match
      Editor.For_testing.delete
        ~before_quarantine:(fun () -> ())
        ~after_move:(fun () -> failwith "injected fsync boundary failure")
        ~after_quarantine:(fun () -> ())
        ~after_verification:(fun () -> ())
        ~base_path
        ~reference
        ~confirmed:true
        ~refresh
    with
    | Error
        (Editor.Quarantine_failed
           { candidate_moved = true
           ; recovery_id = Some recovery_id
           ; disposition = Some Quarantine_retained
           ; cause = Recovery_operation_failed _
           }) ->
      recovery_id
    | Error error -> fail (Editor.error_to_string error)
    | Ok _ -> fail "moved settlement failure escaped as success"
  in
  check string "settlement failure retained candidate" original (read_file (recovery_path skill_path recovery_id))
;;

let test_delete_requires_confirmation () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh =
    setup base_path ~access:"read-write"
  in
  (match Editor.delete ~base_path ~reference ~confirmed:false ~refresh with
   | Error Editor.Confirmation_required -> ()
   | Error error -> fail ("wrong confirmation error: " ^ Editor.error_to_string error)
   | Ok _ -> fail "unconfirmed delete mutated the Skill");
  check string "unconfirmed Skill survives" original (read_file skill_path)
;;

let test_delete_read_only_source_does_not_mutate () =
  with_workspace @@ fun base_path ->
  let skill_path, original, reference, refresh = setup base_path ~access:"read-only" in
  (match Editor.delete ~base_path ~reference ~confirmed:true ~refresh with
   | Error Editor.Source_read_only -> ()
   | Error error -> fail ("wrong read-only error: " ^ Editor.error_to_string error)
   | Ok _ -> fail "read-only source accepted deletion");
  check string "read-only Skill survives" original (read_file skill_path)
;;

let test_delete_missing_file_is_not_found_without_mutation () =
  with_workspace @@ fun base_path ->
  let skill_path, _, reference, refresh = setup base_path ~access:"read-write" in
  Unix.unlink skill_path;
  match Editor.delete ~base_path ~reference ~confirmed:true ~refresh with
  | Error Editor.Source_file_missing -> ()
  | Error error -> fail ("wrong missing-file error: " ^ Editor.error_to_string error)
  | Ok _ -> fail "missing file was reported as deleted"
;;

let test_delete_rejects_symlink_leaf () =
  with_workspace @@ fun base_path ->
  let skill_path, _, reference, refresh = setup base_path ~access:"read-write" in
  let outside_path = Filename.concat base_path "outside-skill.md" in
  let outside_text = skill_text "Outside." "# Outside" in
  write_file outside_path outside_text;
  Unix.unlink skill_path;
  Unix.symlink outside_path skill_path;
  (match Editor.delete ~base_path ~reference ~confirmed:true ~refresh with
   | Error (Editor.Source_path_rejected _) -> ()
   | Error error -> fail ("wrong symlink error: " ^ Editor.error_to_string error)
   | Ok _ -> fail "symlink leaf was accepted for deletion");
  check string "symlink target survives" outside_text (read_file outside_path);
  check bool "symlink leaf survives" true (Sys.file_exists skill_path)
;;

let test_delete_rejects_symlink_directory_escape () =
  with_workspace @@ fun base_path ->
  let skill_path, _, reference, refresh = setup base_path ~access:"read-write" in
  let package_dir = Filename.dirname skill_path in
  let outside_dir = Filename.concat base_path "outside-package" in
  let outside_path = Filename.concat outside_dir "SKILL.md" in
  Unix.mkdir outside_dir 0o700;
  let outside_text = skill_text "Outside package." "# Outside" in
  write_file outside_path outside_text;
  Unix.unlink skill_path;
  Unix.rmdir package_dir;
  Unix.symlink outside_dir package_dir;
  (match Editor.delete ~base_path ~reference ~confirmed:true ~refresh with
   | Error (Editor.Source_path_rejected _) -> ()
   | Error error -> fail ("wrong directory escape error: " ^ Editor.error_to_string error)
   | Ok _ -> fail "symlink directory escape was accepted for deletion");
  check string "escaped target survives" outside_text (read_file outside_path)
;;

let test_deleted_but_unpublished_is_explicit () =
  with_workspace @@ fun base_path ->
  let skill_path, _, reference, _ = setup base_path ~access:"read-write" in
  let refresh () = Error "injected publication failure" in
  (match Editor.delete ~base_path ~reference ~confirmed:true ~refresh with
   | Ok (Editor.Deleted_but_unpublished { reason; _ }) ->
     check
       string
       "failure is preserved"
       "injected publication failure"
       (Editor.delete_unpublished_reason_to_string reason)
   | Error error -> fail (Editor.error_to_string error)
   | Ok (Deleted_and_published _) ->
     fail "publication failure was reported as published");
  check bool "durable deletion is not hidden" false (Sys.file_exists skill_path)
;;

let test_server_skill_snapshot_runtime_refresh () =
  with_workspace @@ fun base_path ->
  let skill_path, _source_text, _reference, _refresh =
    setup base_path ~access:"read-write"
  in
  let runtime_config_path = Filename.concat base_path "runtime.toml" in
  let config_text =
    Printf.sprintf
      "[skills]\nresource-read-max-bytes = 16384\n\n[[skills.sources]]\nid = \"workspace\"\nanchor = \"base-path\"\npath = \"skills\"\naccess = \"read-write\"\n"
  in
  write_file runtime_config_path config_text;
  match Runtime_config_file.load_config_observation ~runtime_config_path () with
  | Error msg -> fail msg
  | Ok observation ->
    let rev1 =
      match
        Masc.Server_skill_snapshot_runtime.refresh_from_observation
          ~base_path
          observation
      with
      | Error err -> fail (Masc.Server_skill_snapshot_runtime.error_to_string err)
      | Ok (Skill_catalog_snapshot_service.Published snapshot)
      | Ok (Skill_catalog_snapshot_service.Unchanged snapshot) ->
        let rev =
          Skill_catalog_snapshot.snapshot_revision snapshot
          |> Skill_catalog_snapshot.snapshot_revision_to_string
        in
        check bool "revision is non-empty" true (String.length rev > 0);
        check
          int
          "one entry in snapshot"
          1
          (List.length (Skill_catalog_snapshot.entries snapshot));
        rev
    in
    let updated_text = skill_text "Updated description." "# Updated body" in
    write_file skill_path updated_text;
    (match
       Masc.Server_skill_snapshot_runtime.refresh_from_observation
         ~base_path
         observation
     with
     | Error err -> fail (Masc.Server_skill_snapshot_runtime.error_to_string err)
     | Ok (Skill_catalog_snapshot_service.Published snapshot) ->
       let rev2 =
         Skill_catalog_snapshot.snapshot_revision snapshot
         |> Skill_catalog_snapshot.snapshot_revision_to_string
       in
       check
         bool
         "new revision after mutation"
         true
         (not (String.equal rev1 rev2))
     | Ok (Skill_catalog_snapshot_service.Unchanged _) ->
       fail "expected published after skill file mutation, got unchanged")
;;

let () =
  Eio_main.run @@ fun _env ->
  run
    "server Skill editor"
    [ ( "editor"
      , [ test_case "load preview and publish" `Quick test_load_preview_and_publish
        ; test_case "unchanged writes no history" `Quick test_unchanged_skips_history
        ; test_case "user and absolute history stay with the source" `Quick test_private_history
        ; test_case "missing trustworthy archive refuses replacement" `Quick test_history_refusal
        ; test_case "retry re-commits an archive left visible after sync failed" `Quick
            test_retry_unconfirmed_archive
        ; test_case "no directory creation under a linked root" `Quick
            test_history_refuses_a_linked_root_before_mkdir
        ; test_case "external edit while the original is kept" `Quick
            test_external_edit_while_the_original_is_kept
        ; test_case "removal while the original is kept" `Quick
            test_removal_while_the_original_is_kept
        ; test_case "two edits from one revision" `Quick test_two_edits_from_same_revision
        ; test_case "source changes while waiting for the lock" `Quick test_source_rebound_under_lock
        ; test_case "invalid candidate is never written" `Quick test_invalid_candidate_is_never_written
        ; test_case "invalid new Skill is never created" `Quick
            test_invalid_new_skill_is_never_created
        ; test_case "new preview writes nothing and create revalidates" `Quick
            test_new_preview_writes_nothing_and_create_revalidates
        ; test_case "external edit conflicts" `Quick test_external_edit_causes_revision_conflict
        ; test_case "read-only source rejects save" `Quick test_read_only_source_rejects_save
        ; test_case "oversized candidate is never written" `Quick
            test_oversized_candidate_is_never_written
        ; test_case "saved but unpublished is explicit" `Quick
            test_saved_but_unpublished_is_explicit
        ; test_case "create publishes without host path input" `Quick
            test_create_publishes_without_host_path_input
        ; test_case "missing writable source discovery and first package" `Quick
            test_missing_writable_source_is_discoverable_without_initializing_it
        ; test_case "create behind an earlier source names the winner" `Quick
            test_create_behind_an_earlier_source_names_the_winner
        ; test_case "delete exact reference and publish" `Quick
            test_delete_exact_reference_and_publish
        ; test_case "delete removes the empty package and the id is reusable" `Quick
            test_delete_removes_empty_package_and_id_is_reusable
        ; test_case "delete keeps a package that holds other files" `Quick
            test_delete_keeps_package_with_other_files
        ; test_case "delete stale revision does not mutate" `Quick
            test_delete_stale_revision_does_not_mutate
        ; test_case "delete stale published revision does not mutate" `Quick
            test_delete_stale_published_revision_does_not_mutate
        ; test_case "delete restores pre-mutation replacement" `Quick
            test_delete_quarantines_then_restores_pre_mutation_replacement
        ; test_case "delete retains quarantine when original reappears" `Quick
            test_delete_retains_quarantine_when_original_reappears
        ; test_case "delete retains open-fd write after verification" `Quick
            test_delete_retains_open_fd_write_after_verification
        ; test_case "delete cancellation after move is typed" `Quick
            test_delete_cancellation_immediately_after_move_is_typed
        ; test_case "delete parent cancellation while waiting for path lock" `Quick
            test_delete_parent_cancellation_while_waiting_for_path_lock
        ; test_case "delete cancellation after verification is typed" `Quick
            test_delete_cancellation_after_verification_is_typed
        ; test_case "delete cancellation after quarantine is typed" `Quick
            test_delete_cancellation_after_quarantine_is_typed
        ; test_case "delete refresh cancellation is unpublished" `Quick
            test_delete_refresh_cancellation_is_unpublished
        ; test_case "delete moved settlement failure is typed" `Quick
            test_delete_moved_settlement_failure_is_typed
        ; test_case "delete requires confirmation" `Quick
            test_delete_requires_confirmation
        ; test_case "delete read-only source does not mutate" `Quick
            test_delete_read_only_source_does_not_mutate
        ; test_case "delete missing file is not found" `Quick
            test_delete_missing_file_is_not_found_without_mutation
        ; test_case "delete rejects symlink leaf" `Quick test_delete_rejects_symlink_leaf
        ; test_case "delete rejects symlink directory escape" `Quick
            test_delete_rejects_symlink_directory_escape
        ; test_case "deleted but unpublished is explicit" `Quick
            test_deleted_but_unpublished_is_explicit
        ; test_case "server skill snapshot runtime refresh from observation" `Quick
            test_server_skill_snapshot_runtime_refresh
        ] )
    ]
;;

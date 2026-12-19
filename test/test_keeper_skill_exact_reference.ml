open Alcotest

module Reference = Skill_reference
module Snapshot = Skill_catalog_snapshot

(* What a row of the Available list carries. These tests read Skills through
   the tool and some check a row, so the rows keep their descriptions. *)
let available_list = Skill_source_config.Names_and_descriptions

let source_row ~id ~path =
  Printf.sprintf
    "[[skills.sources]]\nid = %S\nanchor = \"base-path\"\npath = %S\naccess = \"read-write\"\n"
    id
    path
;;

(* The parsed configuration carries the real resource read bound, the Skill
   file cap. *)
let config sources =
  match Skill_source_config.parse_text ("[skills]\n" ^ sources) with
  | Ok config -> config
  | Error diagnostics ->
    fail
      (String.concat
         "; "
         (List.map Skill_source_config.diagnostic_to_string diagnostics))
;;

(* The bound is fixed (task-1779 B); tests that exercise the oversize path set
   a smaller one through the test seam instead of writing a file over the
   cap. *)
let config_with_resource_read_max_bytes resource_read_max_bytes sources =
  Skill_source_config.For_testing.with_resource_read_max_bytes
    resource_read_max_bytes
    (config sources)
;;

let document ~name ~description body =
  Printf.sprintf "---\nname: %s\ndescription: %s\n---\n%s" name description body
;;

let scan ~base_path source candidates =
  let resolved = Skill_source_config.resolve ~base_path ~user_home:None source in
  let resolved_path =
    match resolved.resolution with
    | Skill_source_config.Resolved path -> path
    | _ -> fail "fixture source did not resolve"
  in
  { Snapshot.source = resolved
  ; observation = Source_ready { resolved_path; candidates = List.length candidates }
  ; candidates =
      List.map
        (fun (directory, source_text) ->
           Snapshot.Candidate_document { directory; source_text })
        candidates
  }
;;

let snapshot config candidates_by_source =
  let scans =
    match config.Skill_source_config.sources, candidates_by_source with
    | [ first; second ], [ first_candidates; second_candidates ] ->
      [ scan ~base_path:"/workspace" first first_candidates
      ; scan ~base_path:"/workspace" second second_candidates
      ]
    | [ only ], [ candidates ] -> [ scan ~base_path:"/workspace" only candidates ]
    | _ -> fail "fixture source/candidate arity differs"
  in
  match Snapshot.configured ~config scans with
  | Ok snapshot -> snapshot
  | Error _ -> fail "fixture snapshot was rejected"
;;

let package directory =
  match Reference.package_id_of_directory directory with
  | Ok package -> package
  | Error _ -> fail "fixture package is invalid"
;;

let exact_reference snapshot ~source_id ~package_id ~name =
  let identity =
    Reference.make_identity ~source_id ~package_id:(package package_id) ~name
  in
  match Snapshot.find_exact snapshot identity with
  | Some entry -> Snapshot.entry_reference entry
  | None -> fail "fixture exact entry is absent"
;;

let skill_of_reference snapshot reference =
  match Snapshot.resolve_reference snapshot reference with
  | Error _ -> fail "fixture exact reference does not resolve"
  | Ok entry ->
    (match Masc.Keeper_skill_catalog.project_entry_or_fallback snapshot entry with
     | Masc.Keeper_skill_catalog.Projected skill -> skill
     | Masc.Keeper_skill_catalog.Entry_unavailable error ->
       fail (Masc.Keeper_skill_catalog.error_to_string error))
;;

let instruction_skill reference (skill : Masc.Keeper_skill_catalog.skill) =
  Masc.Keeper_instruction_skill.instruction_skill
    ~reference
    ~description:skill.description
    ~body:skill.body
    ()
;;

let test_keeper_name_selection_filters_the_catalog_exactly () =
  let global, rejected =
    Masc.Keeper_skill_catalog.partition_documents
      [ "guide", document ~name:"guide" ~description:"guide" "GUIDE"
      ; "review", document ~name:"review" ~description:"review" "REVIEW"
      ]
  in
  check int "global fixture has no rejection" 0 (List.length rejected);
  let names projection =
    Masc.Keeper_skill_catalog.skills projection.Masc.Keeper_skill_catalog.catalog
    |> List.map (fun (skill : Masc.Keeper_skill_catalog.skill) -> skill.name)
  in
  let selected =
    Masc.Keeper_skill_catalog.project_turn ~names:(Some [ "guide"; "missing" ]) ~global
  in
  check (list string) "exact global selection" [ "guide" ] (names selected);
  (match Masc.Keeper_skill_catalog.configured_names_unavailable selected with
   | [ unavailable ] ->
     let json = Masc.Keeper_skill_catalog.configured_name_unavailable_to_yojson unavailable in
     check string "unknown name" "missing" Yojson.Safe.Util.(member "name" json |> to_string);
     check string
       "typed reason"
       "not_in_turn_skill_catalog"
       Yojson.Safe.Util.(member "reason" json |> to_string)
   | unavailable -> failf "expected one unavailable name, got %d" (List.length unavailable));
  let none = Masc.Keeper_skill_catalog.project_turn ~names:(Some []) ~global in
  check (list string) "explicit empty selects none" [] (names none);
  let all = Masc.Keeper_skill_catalog.project_turn ~names:None ~global in
  check (list string) "absent selection keeps the whole catalog" [ "guide"; "review" ] (names all)
;;

let run_skill_tool tool input =
  let invocation =
    Agent_core.Tool_contract.Invocation.create
      ~tool_use_id:"task-skill-turn-exact"
      ~turn:0
      ~schedule:
        { planned_index = 0
        ; batch_index = 0
        ; batch_size = 1
        ; execution_mode = Agent_core.Tool_contract.Serial
        }
      ~completion:(Agent_core.Tool.completion tool)
  in
  match
    tool.Agent_core.Tool.handler
      (Agent_core.Tool.Execution_env.create ~invocation ())
      input
  with
  | Ok output -> output.Agent_core.Llm_provider.Types.content
  | Error error -> error.Agent_core.Llm_provider.Types.message
;;

let test_exact_reference_consumer_rejects_name_fallback () =
  let config = config (source_row ~id:"only" ~path:"skills") in
  let snapshot =
    snapshot
      config
      [ [ "guide", document ~name:"guide" ~description:"exact" "EXACT_BODY" ] ]
  in
  let source_id =
    match config.sources with
    | [ source ] -> source.id
    | _ -> fail "expected one source"
  in
  let reference = exact_reference snapshot ~source_id ~package_id:"guide" ~name:"guide" in
  let selected = skill_of_reference snapshot reference in
  let tool =
    Masc.Keeper_instruction_skill.make_instruction_skill_tool
      ~config:(Masc.Workspace.default_config (Sys.getcwd ()))
      ~available_list
      ~instruction_skills:[ instruction_skill reference selected ]
      () |> Result.get_ok
  in
  let schema_tool =
    Masc.Keeper_instruction_skill.instruction_skill_schema_tool
      ~available_list
      ~instruction_skills:[ instruction_skill reference selected ] |> Result.get_ok
  in
  check string
    "executable and effective-surface descriptions match"
    tool.schema.description
    schema_tool.schema.description;
  check string
    "executable and effective-surface schemas match"
    (Option.map Yojson.Safe.to_string tool.schema.input_schema
     |> Option.value ~default:"absent")
    (Option.map Yojson.Safe.to_string schema_tool.schema.input_schema
     |> Option.value ~default:"absent");
  let exact_output = run_skill_tool tool (Reference.to_yojson reference) in
  check bool "exact input reads body" true
    (String_util.contains_substring exact_output "EXACT_BODY");
  let legacy_output = run_skill_tool tool (`Assoc [ "name", `String "guide" ]) in
  check bool "name fallback rejected" false
    (String_util.contains_substring legacy_output "EXACT_BODY")
;;

(* A row of the Available list is a name and a call passes it. The other
   fields narrow the name: one the call wrote must equal the Skill's own. The
   checks read revisions, which are hex, so they hold whether a refusal reaches
   the caller as text or inside a JSON string. *)
let test_instruction_tool_reads_by_name_and_refuses_a_written_mismatch () =
  let config =
    config (source_row ~id:"first" ~path:"first" ^ source_row ~id:"second" ~path:"second")
  in
  let snapshot =
    snapshot
      config
      [ [ "guide", document ~name:"guide" ~description:"first guide" "FIRST_BODY"
        ; "solo", document ~name:"solo" ~description:"solo" "SOLO_BODY"
        ]
      ; [ "guide", document ~name:"guide" ~description:"second guide" "SECOND_BODY" ]
      ]
  in
  let first_source, second_source =
    match config.sources with
    | [ first; second ] -> first.id, second.id
    | _ -> fail "expected two sources"
  in
  let first_guide =
    exact_reference snapshot ~source_id:first_source ~package_id:"guide" ~name:"guide"
  in
  let second_guide =
    exact_reference snapshot ~source_id:second_source ~package_id:"guide" ~name:"guide"
  in
  let solo =
    exact_reference snapshot ~source_id:first_source ~package_id:"solo" ~name:"solo"
  in
  let carried reference ~description ~body =
    Masc.Keeper_instruction_skill.instruction_skill ~reference ~description ~body ()
  in
  let instruction_skills =
    [ carried first_guide ~description:"first guide row" ~body:"FIRST_BODY"
    ; carried
        second_guide
        ~description:"second guide row\n  later: line of it"
        ~body:"SECOND_BODY"
    ; carried solo ~description:"solo row" ~body:"SOLO_BODY"
    ]
  in
  List.iter
    (fun available_list ->
       let render = Masc.Keeper_instruction_skill.instruction_skill_description ~available_list in
       check string "discovery order does not invalidate the skill prefix"
         (render instruction_skills) (render (List.rev instruction_skills));
       check bool "both Skills with the same name remain in the listing" false
         (String.equal (render instruction_skills) (render (List.drop 1 instruction_skills)));
       check bool "a removed Skill still changes the prefix" false
         (String.equal (render instruction_skills) (render (List.take 2 instruction_skills))))
    [ Skill_source_config.Names; Names_and_descriptions ];
  let tool =
    Masc.Keeper_instruction_skill.make_instruction_skill_tool
      ~config:(Masc.Workspace.default_config (Sys.getcwd ()))
      ~available_list
      ~instruction_skills
      ()
    |> Result.get_ok
  in
  let call identity = run_skill_tool tool (`Assoc [ "identity", `Assoc identity ]) in
  let has = String_util.contains_substring in
  let revision (reference : Reference.t) =
    Reference.content_revision_to_string reference.Reference.content_revision
  in
  check bool "a row of the list is the name and the description" true
    (has tool.schema.description "\nsolo: solo row");
  check bool "a description that spans lines stays on its row" true
    (has tool.schema.description "\nguide: second guide row later: line of it");
  check bool "and leaves no line that reads as a row of its own" false
    (has tool.schema.description "\nlater: ");
  check bool "a row carries no source or package" false
    (has
       tool.schema.description
       (Yojson.Safe.to_string (Reference.identity_to_yojson solo.Reference.identity)));
  let identity_required =
    match tool.schema.input_schema with
    | None -> fail "keeper_skill omitted its input schema"
    | Some input_schema ->
      input_schema
      |> Yojson.Safe.Util.member "properties"
      |> Yojson.Safe.Util.member "identity"
      |> Yojson.Safe.Util.member "required"
      |> Yojson.Safe.Util.to_list
      |> List.map Yojson.Safe.Util.to_string
  in
  check (list string) "inside identity only the name is required" [ "name" ] identity_required;
  let by_name = call [ "name", `String "solo" ] in
  check bool "a name the list holds once reads that Skill" true (has by_name "SOLO_BODY");
  let exact = run_skill_tool tool (Reference.to_yojson solo) in
  check bool "the whole reference still reads it" true (has exact "SOLO_BODY");
  let wrong_source = call [ "source_id", `String "second"; "name", `String "solo" ] in
  check bool "a written source the Skill does not have reads nothing" false
    (has wrong_source "SOLO_BODY");
  check bool "the refusal prints the Skill carried under that name" true
    (has wrong_source (revision solo));
  check bool "the refusal prints no Skill of another name" false
    (has wrong_source (revision first_guide) || has wrong_source (revision second_guide));
  let wrong_package = call [ "package_id", `String "first"; "name", `String "solo" ] in
  check bool "a source id written as the package reads nothing" false
    (has wrong_package "SOLO_BODY");
  let twice = call [ "name", `String "guide" ] in
  check bool "a name the list holds twice is not read by the name alone" false
    (has twice "FIRST_BODY" || has twice "SECOND_BODY");
  check bool "the refusal prints both Skills of that name" true
    (has twice (revision first_guide) && has twice (revision second_guide));
  check bool "the refusal leaves out the Skill of another name" false
    (has twice (revision solo));
  let narrowed = call [ "source_id", `String "second"; "name", `String "guide" ] in
  check bool "the source tells the two apart" true
    (has narrowed "SECOND_BODY" && not (has narrowed "FIRST_BODY"));
  let pinned =
    run_skill_tool
      tool
      (`Assoc
         [ "identity", `Assoc [ "name", `String "guide" ]
         ; "content_revision", `String (revision first_guide)
         ])
  in
  check bool "the revision tells the two apart" true
    (has pinned "FIRST_BODY" && not (has pinned "SECOND_BODY"));
  let neither = call [ "source_id", `String "third"; "name", `String "guide" ] in
  check bool "a source neither Skill of that name has reads nothing" false
    (has neither "FIRST_BODY" || has neither "SECOND_BODY");
  check bool "and the refusal prints both to choose from" true
    (has neither (revision first_guide) && has neither (revision second_guide));
  let unknown = call [ "name", `String "absent" ] in
  check bool "a name the list does not hold names what is carried" true (has unknown "solo");
  check bool "and prints no reference" false
    (has unknown (revision solo) || has unknown (revision first_guide));
  let unicode = call [ "name", `String "\xed\x95\x9c\xea\xb8\x80" ] in
  check bool "a name outside ASCII comes back as it was written" true
    (has unicode "\xed\x95\x9c\xea\xb8\x80");
  (* The shared input validation answers some of these before the handler
     does, in its own words, so the checks read only that no body came back. *)
  let reads_no_body output =
    not (has output "SOLO_BODY" || has output "FIRST_BODY" || has output "SECOND_BODY")
  in
  check bool "an identity without a name reads nothing" true
    (reads_no_body (call [ "source_id", `String "first" ]));
  check bool "a field identity does not have reads nothing" true
    (reads_no_body (call [ "name", `String "solo"; "path", `String "guide" ]));
  check bool "a source that is not a string reads nothing" true
    (reads_no_body (call [ "name", `String "solo"; "source_id", `Null ]));
  check bool "a name written twice reads nothing" true
    (reads_no_body (call [ "name", `String "solo"; "name", `String "solo" ]))
;;

let test_resource_is_read_only_when_exact_file_is_requested () =
  let source_root = Filename.temp_dir "keeper-skill-resource-" "" in
  let skill_root = Filename.concat source_root "guide" in
  let references = Filename.concat skill_root "references" in
  Fs_compat.mkdir_p references;
  let resource = Filename.concat references "PROOF.md" in
  let oversized_resource = Filename.concat references "TOO-LARGE.md" in
  let boundary_resource = Filename.concat references "BOUNDARY.md" in
  let boundary_contents =
    String.make Masc.Tool_bridge.default_externalize_threshold_bytes '"'
  in
  Fs_compat.save_file resource "12345678";
  Fs_compat.save_file oversized_resource "123456789";
  Fs_compat.save_file boundary_resource boundary_contents;
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree source_root)
    (fun () ->
       let config =
         config_with_resource_read_max_bytes
           8
           (source_row ~id:"only" ~path:"skills")
       in
       let resource_read_max_bytes =
         match config.resource_read_max_bytes with
         | Some value -> value
         | None -> fail "resource read bound fixture is missing"
       in
       let skill_snapshot =
         snapshot
           config
           [ [ "guide", document ~name:"guide" ~description:"guide" "BODY" ] ]
       in
       let source_id =
         match config.sources with
         | [ source ] -> source.id
         | _ -> fail "expected one source"
       in
       let reference =
         exact_reference
           skill_snapshot
           ~source_id
           ~package_id:"guide"
           ~name:"guide"
       in
       let selected = skill_of_reference skill_snapshot reference in
       let instruction =
         Masc.Keeper_instruction_skill.instruction_skill
           ~resource_location:
             Masc.Keeper_instruction_skill.
               { source_root; directory = "guide"; resource_read_max_bytes }
           ~reference
           ~description:selected.description
           ~body:selected.body
           ()
       in
       let tool =
         Masc.Keeper_instruction_skill.make_instruction_skill_tool
           ~config:(Masc.Workspace.default_config (Sys.getcwd ()))
           ~available_list
           ~instruction_skills:[ instruction ]
           () |> Result.get_ok
       in
       let input =
         match Reference.to_yojson reference with
         | `Assoc fields ->
           `Assoc (("file", `String "references/PROOF.md") :: fields)
         | _ -> assert false
       in
       let output = run_skill_tool tool input in
       check string "requested resource is the exact provider wire body" "12345678" output;
       let escaped =
         match Reference.to_yojson reference with
         | `Assoc fields -> `Assoc (("file", `String "../OUTSIDE.md") :: fields)
         | _ -> assert false
       in
       let escaped_output = run_skill_tool tool escaped in
       check bool
         "parent traversal never reaches the resource reader"
         false
         (String_util.contains_substring escaped_output "12345678");
       let bounded_tool =
         Masc.Keeper_instruction_skill.make_instruction_skill_tool
           ~config:(Masc.Workspace.default_config (Sys.getcwd ()))
           ~available_list
           ~instruction_skills:[ instruction ]
           () |> Result.get_ok
       in
       let oversized =
         match Reference.to_yojson reference with
         | `Assoc fields ->
           `Assoc (("file", `String "references/TOO-LARGE.md") :: fields)
         | _ -> assert false
       in
       let oversized_output = run_skill_tool bounded_tool oversized in
       check bool "oversized resource reports typed bound" true
         (String_util.contains_substring oversized_output "too_large"
          && String_util.contains_substring oversized_output "max_bytes");
       check bool "oversized resource returns no contents" false
         (String_util.contains_substring oversized_output "123456789");
       let duplicate =
         match Reference.to_yojson reference with
         | `Assoc fields ->
           `Assoc
             (("file", `String "references/PROOF.md")
              :: ("file", `String "references/OTHER.md")
              :: fields)
         | _ -> assert false
       in
       let duplicate_output = run_skill_tool tool duplicate in
       check bool "duplicate resource fields are typed rejection" true
         (String_util.contains_substring duplicate_output "at most one");
       check bool "duplicate resource fields read nothing" false
         (String_util.contains_substring duplicate_output "12345678");
       let boundary_config =
         config_with_resource_read_max_bytes
           Masc.Tool_bridge.default_externalize_threshold_bytes
           (source_row ~id:"only" ~path:"skills")
       in
       let boundary_snapshot =
         snapshot
           boundary_config
           [ [ "guide", document ~name:"guide" ~description:"guide" "BODY" ] ]
       in
       let boundary_reference =
         exact_reference
           boundary_snapshot
           ~source_id
           ~package_id:"guide"
           ~name:"guide"
       in
       let boundary_selected = skill_of_reference boundary_snapshot boundary_reference in
       let boundary_read_max_bytes =
         match boundary_config.resource_read_max_bytes with
         | Some value -> value
         | None -> fail "boundary resource read bound fixture is missing"
       in
       let boundary_instruction =
         Masc.Keeper_instruction_skill.instruction_skill
           ~resource_location:
             Masc.Keeper_instruction_skill.
               { source_root
               ; directory = "guide"
               ; resource_read_max_bytes = boundary_read_max_bytes
               }
           ~reference:boundary_reference
           ~description:boundary_selected.description
           ~body:boundary_selected.body
           ()
       in
       let boundary_tool =
         Masc.Keeper_instruction_skill.make_instruction_skill_tool
           ~config:(Masc.Workspace.default_config (Sys.getcwd ()))
           ~available_list
           ~instruction_skills:[ boundary_instruction ]
           () |> Result.get_ok
       in
       let boundary_input =
         match Reference.to_yojson boundary_reference with
         | `Assoc fields ->
           `Assoc (("file", `String "references/BOUNDARY.md") :: fields)
         | _ -> assert false
       in
       let boundary_output = run_skill_tool boundary_tool boundary_input in
       check int
         "escape-heavy boundary content keeps exact wire length"
         Masc.Tool_bridge.default_externalize_threshold_bytes
         (String.length boundary_output);
       check string
         "escape-heavy boundary content is not replaced by an artifact marker"
         boundary_contents
         boundary_output)
;;

(* #39054: a resource over the inline tool-result boundary comes back the way
   a long body does since #54389, as a structured handle with a preview, not
   as a refusal. The live failures read 18-21 KB files from
   [tui-chat-design/references/]. The resource root and its read bound come
   from the catalog, as in a turn. A small resource and the body still come
   back inline, and only a file over the Skill file cap is refused. *)
let test_resource_over_inline_boundary_returns_a_handle () =
  Eio_main.run @@ fun _ ->
  let workspace = Filename.temp_dir "keeper-skill-large-resource-" "" in
  let references =
    List.fold_left Filename.concat workspace [ "skills"; "guide"; "references" ]
  in
  Fs_compat.mkdir_p references;
  let large_contents =
    "LARGE_HEAD\n" ^ String.make (Common.max_tool_result_wire_bytes + 4_096) 'r'
    ^ "\nLARGE_TAIL"
  in
  let cap = Skill_source_config.skill_file_max_bytes in
  Fs_compat.save_file (Filename.concat references "LARGE.md") large_contents;
  Fs_compat.save_file (Filename.concat references "SMALL.md") "SMALL_RESOURCE";
  Fs_compat.save_file (Filename.concat references "OVER-CAP.md") (String.make (cap + 1) 'o');
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree workspace)
    (fun () ->
       let config = config (source_row ~id:"only" ~path:"skills") in
       let source =
         match config.sources with
         | [ source ] -> source
         | _ -> fail "expected one source"
       in
       let skill_snapshot =
         match
           Snapshot.configured
             ~config
             [ scan
                 ~base_path:workspace
                 source
                 [ "guide", document ~name:"guide" ~description:"guide" "GUIDE_BODY" ]
             ]
         with
         | Ok snapshot -> snapshot
         | Error _ -> fail "fixture snapshot was rejected"
       in
       let catalog, _ = Masc.Keeper_skill_catalog.of_snapshot skill_snapshot in
       let instruction_skills =
         Masc.Keeper_instruction_skill.instruction_skills_of_catalog catalog
       in
       (match instruction_skills with
        | [ { Masc.Keeper_instruction_skill.resource_location = Some location; _ } ] ->
          check int
            "the catalog's resource read bound is the Skill file cap"
            cap
            (Skill_source_config.resource_read_max_bytes_to_int
               location.Masc.Keeper_instruction_skill.resource_read_max_bytes)
        | _ -> fail "expected one instruction Skill with a resource root");
       let reference =
         exact_reference
           skill_snapshot
           ~source_id:source.id
           ~package_id:"guide"
           ~name:"guide"
       in
       let tool =
         Masc.Keeper_instruction_skill.make_instruction_skill_tool
           ~config:(Masc.Workspace.default_config workspace)
           ~available_list
           ~instruction_skills
           ()
         |> Result.get_ok
       in
       let read_file file =
         match Reference.to_yojson reference with
         | `Assoc fields -> run_skill_tool tool (`Assoc (("file", `String file) :: fields))
         | _ -> fail "exact reference is not an object"
       in
       let large_output = read_file "references/LARGE.md" in
       (match Tool_output.decode_from_agent_core large_output with
        | Tool_output.Decoded artifact ->
          check int
            "the handle covers the whole resource"
            (String.length large_contents)
            artifact.bytes;
          check bool
            "the preview stays within the preview bound"
            true
            (String.length artifact.preview <= Tool_blob_store.preview_max);
          check bool
            "the preview keeps the resource head"
            true
            (String.starts_with ~prefix:"LARGE_HEAD" artifact.preview);
          check bool
            "the preview keeps the resource tail"
            true
            (String.ends_with ~suffix:"LARGE_TAIL" artifact.preview);
          (match
             Tool_blob_store.fetch
               (Tool_blob_store.create ~base_path:workspace)
               ~sha256:artifact.sha256
           with
           | Ok (Some stored) ->
             check string "the handle reads back the exact resource bytes" large_contents stored
           | Ok None -> fail "the handle's stored bytes are absent"
           | Error error -> fail (Tool_blob_store.fetch_error_to_string error))
        | Tool_output.Not_marker ->
          failf
            "a resource over the inline boundary did not come back as a handle: %s"
            (String.sub large_output 0 (min 300 (String.length large_output)))
        | Tool_output.Invalid_marker { detail } -> fail detail);
       check string
         "a small resource stays inline"
         "SMALL_RESOURCE"
         (read_file "references/SMALL.md");
       check string
         "the body read is unchanged"
         "GUIDE_BODY"
         (run_skill_tool tool (Reference.to_yojson reference));
       let over_cap_output = read_file "references/OVER-CAP.md" in
       check bool
         "a resource over the Skill file cap is refused with the cap"
         true
         (String_util.contains_substring over_cap_output "too_large"
          && String_util.contains_substring
               over_cap_output
               (Printf.sprintf "max_bytes=%d" cap));
       check bool
         "a refused resource is not stored behind a handle"
         false
         (Tool_output.is_marker over_cap_output))
;;

(* A Task pins a Skill by exact content revision. Editing or deleting that
   Skill afterwards must not stop the turn: the pin is a known Skill that is
   unavailable this turn, shown as such, while the Task's other Skills and the
   Keeper's other Tasks keep working. *)
let test_jev_unavailable_clock_sends_no_request_and_preserves_policy_precedence () =
  let open Masc in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env in
  Masc_http_client.with_scoped_pool ~sw ~env @@ fun () ->
  let value = function Ok value -> value | Error _ -> fail "invalid fixture identity" in
  let body = "The frozen Skill procedure remains available without applicability advice." in
  let identity = Reference.make_identity
      ~source_id:(value (Skill_source_config.source_id_of_string "fixture"))
      ~package_id:(value (Reference.package_id_of_directory "guide")) ~name:"guide" in
  let reference = Reference.make ~identity
      ~content_revision:(Reference.content_revision_of_source_text body) in
  let server = Exact_output_fixture.start_server ~sw ~net ~clock
      (Exact_output_fixture.Reply
         {|{"model":"fixture-jev","answers":{"applicability":{"type":"choice","choice":"applicable","confidence":1,"probabilities":{"applicable":1,"not_applicable":0,"insufficient_context":0}}}}|}) in
  let policy = { (Masc_test_deps.shipped_typesafeai ()) with skill_applicability = true;
      destinations = ({ (fst (Masc_test_deps.shipped_typesafeai ()).Runtime_schema.destinations) with endpoint = server.base_url }, []) } in
  Masc_test_deps.with_process_env "TYPESAFEAI_API_KEY" (Some "synthetic-skill-key") @@ fun () ->
  let assess context = Typesafeai_skill_applicability.assess ~keeper_id:"skill-fixture"
      ~context ~reference ~body () in
  let inspect ~status ~reason assessment =
    let open Yojson.Safe.Util in
    let observed = Typesafeai_skill_applicability.to_yojson assessment in
    check string "assessment remains explicit" status (observed |> member "status" |> to_string);
    check string "the owning unavailable reason is preserved" reason (observed |> member "reason" |> to_string);
    check bool "no invented model advice" true
      (Option.is_none (Result.get_ok (Typesafeai_skill_applicability.model_advice assessment)));
    check int "unavailable assessment sends no HTTP request" 0 (Exact_output_fixture.post_count server)
  in
  Masc_test_deps.with_typesafeai_policy policy (fun () ->
    inspect ~status:"unavailable" ~reason:"clock_unavailable"
      (assess (Some (`Assoc [ "request", `String "inspect the current task" ])));
    inspect ~status:"unavailable" ~reason:"turn_context_unavailable" (assess None));
  List.iter (fun (policy, reason) ->
    Masc_test_deps.with_typesafeai_policy policy (fun () ->
      inspect ~status:"skipped" ~reason (assess None)))
    [ { policy with skill_applicability = false }, "skill_applicability_disabled"
    ; { policy with excluded_keepers = [ "skill-fixture" ] }, "keeper_excluded" ]
;;

let test_jev_advice_reaches_the_model_without_selecting_or_authorizing () =
  let open Masc in
  let prompts_root = Option.value (Sys.getenv_opt "DUNE_SOURCEROOT") ~default:(Sys.getcwd ()) in
  Prompt_registry.set_markdown_dir (Filename.concat prompts_root "config/prompts");
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let prompt_overrides =
    [Prompt_names.skill_applicability, "managed-applicability-policy-fixture"
    ;Prompt_names.skill_applicability_advice, "managed-applicability-advice {{decision}}"
    ;Prompt_names.skill_applicability_projection, "{{advice}}\n\nmanaged-skill-body"] in
  let install_overrides () = List.iter (fun (key, body) ->
    match Prompt_registry.set_override key body with Ok () -> () | Error detail -> fail detail) prompt_overrides in
  install_overrides ();
  Eio.Switch.on_release sw (fun () -> List.iter (fun (key, _) -> Prompt_registry.clear_prompt_override key) prompt_overrides);
  let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env in
  Eio_context.with_test_env ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw @@ fun () ->
  Masc_http_client.with_scoped_pool ~sw ~env @@ fun () ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let log_root = Filename.temp_dir "skill-jev-tool-log-" "" in
  Keeper_tool_call_log.reset_for_testing ();
  Eio.Switch.on_release sw (fun () ->
    Keeper_tool_call_log.reset_for_testing ();
    Fs_compat.remove_tree log_root);
  Keeper_tool_call_log.init ~base_path:log_root ();
  let fixture_config = config (source_row ~id:"only" ~path:"skills") in
  let frozen_body = "FROZEN_SKILL_BODY" ^ String.make Keeper_tool_call_log.max_output_len 'x' in
  let captured_snapshot = snapshot fixture_config
      [ [ "guide", document ~name:"guide" ~description:"exact" frozen_body ] ] in
  let source_id = (List.hd fixture_config.sources).id in
  let reference = exact_reference captured_snapshot ~source_id ~package_id:"guide" ~name:"guide" in
  let selected = skill_of_reference captured_snapshot reference in
  let response ?(extra_answers = []) decision = Yojson.Safe.to_string (`Assoc
    [ "model", `String "fixture-jev"
    ; "answers", `Assoc ([ "applicability", `Assoc
        [ "type", `String "choice"; "choice", `String decision
        ; "confidence", `Float 1.0
        ; "probabilities", `Assoc
            (List.map
               (fun option -> option, `Float (if String.equal option decision then 1.0 else 0.0))
               [ "applicable"; "not_applicable"; "insufficient_context" ]) ] ]
        @ extra_answers) ]) in
  let server = Exact_output_fixture.start_server ~sw ~net ~clock
      (Exact_output_fixture.Replies
        [ response "not_applicable"; response "applicable"; response "insufficient_context"
        ; response "not-an-offered-choice"
        ; response ~extra_answers:[ "surplus", `Assoc [ "type", `String "noul"; "noul", `Float 1.0 ] ] "applicable"
        ; "not-json"; response "applicable" ]) in
  let policy = { (Masc_test_deps.shipped_typesafeai ()) with
      skill_applicability = true;
      destinations = ({ (fst (Masc_test_deps.shipped_typesafeai ()).Runtime_schema.destinations) with endpoint = server.base_url }, []) } in
  Masc_test_deps.with_process_env "TYPESAFEAI_API_KEY" (Some "synthetic-skill-key") @@ fun () ->
  Masc_test_deps.with_typesafeai_policy policy @@ fun () ->
  let captured = ref None in
  let call_number = ref 0 in
  let persist ~case ~wire_outcome ~output =
    incr call_number;
    let call_id = Printf.sprintf "skill-jev-%d-%s" !call_number case in
    Keeper_tool_call_log.log_call ~keeper_name:"skill-fixture" ~tool_name:"keeper_skill"
      ~input:(Reference.to_yojson reference) ~output_text:output ~wire_outcome ~duration_ms:0.
      ~execution_id:(Ids.Execution_id.of_string call_id)
      ~tool_use_id:call_id ()
  in
  let received_assessment = ref None in
  let tool = Masc.Keeper_instruction_skill.make_instruction_skill_tool
      ~config:(Masc.Workspace.default_config (Sys.getcwd ()))
      ~assess_applicability:(fun ~reference ~body ->
        let assessment = Masc.Typesafeai_skill_applicability.assess ~clock ~keeper_id:"skill-fixture"
          ~context:(Some (`Assoc [ "request", `String "inspect the current task" ]))
          ~reference ~body () in
        received_assessment := Some assessment; assessment)
      ~on_result:(fun ~input:_ result -> captured := Some result)
      ~available_list
      ~instruction_skills:[ instruction_skill reference selected ] () |> Result.get_ok in
  let invoke expected =
    let output = run_skill_tool tool (Reference.to_yojson reference) in
    check bool "model still receives the frozen Skill body" true
      (String_util.contains_substring output "FROZEN_SKILL_BODY");
    check bool "advice reaches actual Agent-Core content" true
      (String_util.contains_substring output expected);
    persist ~case:expected ~wire_outcome:Tool_result.Ok ~output;
    let metadata = Tool_result.metadata (Option.get !captured) |> Option.get in
    let open Yojson.Safe.Util in
    check bool "model advice delivery is explicit" true
      (metadata |> member "applicability_advice_in_model_content" |> to_bool);
    output, metadata |> member "skill_applicability"
  in
  let judged_output, judged = invoke "not_applicable" in
  check bool "managed advice reaches actual Agent-Core content" true
    (String_util.contains_substring judged_output "managed-applicability-advice");
  check bool "managed projection reaches actual Agent-Core content" true
    (String_util.contains_substring judged_output "managed-skill-body");
  let open Yojson.Safe.Util in
  check string "negative advice is not a tool failure" "judged" (judged |> member "status" |> to_string);
  check string "returned model is retained" "fixture-jev" (judged |> member "model" |> to_string);
  check string "exact reference is retained" (Yojson.Safe.to_string (Reference.to_yojson reference))
    (judged |> member "reference" |> Yojson.Safe.to_string);
  check bool "model advice does not invite an invented confidence threshold" false
    (String_util.contains_substring judged_output "confidence");
  let retained_assessment = Option.get !received_assessment in
  let activation_config = Workspace.default_config log_root in
  let projection_tool = Keeper_instruction_skill.make_instruction_skill_tool
      ~config:activation_config
      ~assess_applicability:(fun ~reference:_ ~body:_ -> retained_assessment)
      ~on_result:(fun ~input:_ result -> captured := Some result)
      ~available_list
      ~instruction_skills:[instruction_skill reference selected] () |> Result.get_ok in
  Fun.protect ~finally:install_overrides (fun () ->
    Prompt_registry.set_override Prompt_names.skill_applicability_projection "{{advice}}" |> Result.get_ok;
    let output = run_skill_tool projection_tool (Reference.to_yojson reference) in
    check bool "the structural body projection is a successful Skill read" true
      (Tool_result.is_success (Option.get !captured));
    check bool "an advice-only override still returns the complete frozen body" true
      (String.ends_with ~suffix:frozen_body output);
    let actual_body = String.sub output (String.length output - String.length frozen_body) (String.length frozen_body) in
    let metadata = Tool_result.metadata (Option.get !captured) |> Option.get in
    check int "metadata describes the actual returned body bytes" (String.length actual_body)
      (metadata |> member "bytes" |> to_int);
    let actual_sha = Agent_core_sha256.(digest_string actual_body |> to_hex) in
    check string "metadata describes the actual returned body digest" actual_sha
      (metadata |> member "sha256" |> to_string));
  ignore (invoke "applicable");
  ignore (invoke "insufficient_context");
  let _, invalid = invoke "advice unavailable" in
  check string "bad choice remains explicit" "invalid_answer" (invalid |> member "status" |> to_string);
  let _, surplus = invoke "advice unavailable" in
  check string "a surplus answer violates the one-question response contract"
    "invalid_answer" (surplus |> member "status" |> to_string);
  check int "the invalid receipt retains both returned answers" 2
    (surplus |> member "returned_answers" |> to_assoc |> List.length);
  let _, failed = invoke "advice unavailable" in
  check string "service decode failure remains explicit" "failed" (failed |> member "status" |> to_string);
  let sent = Exact_output_fixture.post_count server in
  let no_context_tool = Masc.Keeper_instruction_skill.make_instruction_skill_tool
      ~config:(Masc.Workspace.default_config (Sys.getcwd ()))
      ~assess_applicability:(fun ~reference ~body ->
        Masc.Typesafeai_skill_applicability.assess ~clock ~keeper_id:"skill-fixture"
          ~context:None ~reference ~body ())
      ~on_result:(fun ~input:_ result -> captured := Some result)
      ~available_list
      ~instruction_skills:[ instruction_skill reference selected ] () |> Result.get_ok in
  let unchanged_body = run_skill_tool no_context_tool (Reference.to_yojson reference) in
  check string "missing Context leaves the exact Skill body unchanged" frozen_body unchanged_body;
  check int "missing Context sends no request" sent (Exact_output_fixture.post_count server);
  let unavailable_metadata = Tool_result.metadata (Option.get !captured) |> Option.get in
  check string "missing Context remains observable" "unavailable"
    (unavailable_metadata |> member "skill_applicability" |> member "status" |> to_string);
  check string "missing Context reason remains explicit" "turn_context_unavailable"
    (unavailable_metadata |> member "skill_applicability" |> member "reason" |> to_string);
  check bool "no preflight judgment is presented to the model" false
    (unavailable_metadata |> member "applicability_advice_in_model_content" |> to_bool);
  ignore (run_skill_tool tool (`Assoc [ "name", `String "guide" ]));
  check int "unavailable reference does not call JEV" sent (Exact_output_fixture.post_count server);
  List.iter (fun policy ->
    Masc_test_deps.with_typesafeai_policy policy (fun () ->
      let output = run_skill_tool tool (Reference.to_yojson reference) in
      check bool "policy skip leaves body readable" true
        (String_util.contains_substring output "FROZEN_SKILL_BODY");
      check bool "policy skip does not invent a model judgment" false
        (String_util.contains_substring output "JEV applicability advice");
      check int "excluded or disabled review sends no request" sent (Exact_output_fixture.post_count server)))
    [ { policy with excluded_keepers = [ "skill-fixture" ] }
    ; { policy with skill_applicability = false } ];
  let sent_bodies = Atomic.get server.requests in
  List.iter (fun encoded ->
    let json = Yojson.Safe.from_string encoded in
    check string "managed applicability question reaches the actual request"
      (Prompt_registry.render_prompt_template Prompt_names.skill_applicability [] |> Result.get_ok)
      (json |> member "questions" |> member "applicability" |> member "instructions" |> to_string);
    List.iter (fun (label, key) ->
      check string "managed applicability meaning reaches the exact criterion"
        (Prompt_registry.render_prompt_template key [] |> Result.get_ok)
        (json |> member "questions" |> member "applicability" |> member "criteria" |> member label |> to_string))
      ["applicable", Prompt_names.skill_applicability_applicable;
       "not_applicable", Prompt_names.skill_applicability_not_applicable;
       "insufficient_context", Prompt_names.skill_applicability_insufficient_context];
    let state = member "state" json in
    check string "request uses frozen content" frozen_body
      (state |> member "skill" |> member "body" |> to_string)) sent_bodies;
  let rows = match Keeper_tool_call_log.read_recent ~keeper_name:"skill-fixture" ~n:10 () with
    | Ok rows -> rows
    | Error (Keeper_tool_call_log.Index_unavailable detail) -> fail detail in
  check int "every actual projected result reached the durable log" 6 (List.length rows);
  List.iter (fun row ->
    let output = member "output" row |> Yojson.Safe.to_string in
    check bool "durable output retains applicability despite a long body" true
      (String_util.contains_substring output "applicability");
    Printf.printf "SKILL_APPLICABILITY_TOOL_CALL %s\n%!" (Yojson.Safe.to_string row)) rows;
  let near_body = String.make Common.max_tool_result_wire_bytes 'x' in
  let near_snapshot = snapshot fixture_config
      [ [ "guide", document ~name:"guide" ~description:"near limit" near_body ] ] in
  let near_reference = exact_reference near_snapshot ~source_id ~package_id:"guide" ~name:"guide" in
  let near_selected = skill_of_reference near_snapshot near_reference in
  let near_server = Exact_output_fixture.start_server ~sw ~net ~clock
      (Exact_output_fixture.Reply (response "applicable")) in
  Masc_test_deps.with_typesafeai_policy { policy with
      destinations = ({ (fst (Masc_test_deps.shipped_typesafeai ()).Runtime_schema.destinations) with endpoint = near_server.base_url }, []) }
    (fun () ->
      let received_assessment = ref None in
      let near_tool = Masc.Keeper_instruction_skill.make_instruction_skill_tool
          ~config:(Masc.Workspace.default_config log_root)
          ~assess_applicability:(fun ~reference ~body ->
            let assessment = Masc.Typesafeai_skill_applicability.assess ~clock ~keeper_id:"skill-fixture"
              ~context:(Some (`Assoc [ "request", `String "inspect the current task" ]))
              ~reference ~body () in
            received_assessment := Some assessment; assessment)
          ~on_result:(fun ~input:_ result -> captured := Some result)
          ~available_list
          ~instruction_skills:[ instruction_skill near_reference near_selected ] () |> Result.get_ok in
      let output = run_skill_tool near_tool (Reference.to_yojson near_reference) in
      check bool "advice + body above 16 KiB offloads to a structured handle instead of refusing"
        true (Tool_output.is_marker output);
      let metadata = Tool_result.metadata (Option.get !captured) |> Option.get in
      check string "advice is projected inline without arbitrary 16 KiB drop" "inline"
        (metadata |> member "applicability_projection" |> to_string);
      check bool "projection records model receipt of advice" true
        (metadata |> member "applicability_advice_in_model_content" |> to_bool);
      let empty_prompts = Filename.concat log_root "empty-prompts" in
      Fs_compat.mkdir_p empty_prompts;
      Fun.protect ~finally:(fun () ->
        Prompt_registry.clear (); Prompt_registry.set_markdown_dir (Filename.concat prompts_root "config/prompts");
        install_overrides ()) (fun () ->
        let retained_assessment = Option.get !received_assessment in
        Prompt_registry.clear (); Prompt_registry.set_markdown_dir empty_prompts;
        let cached_tool = Masc.Keeper_instruction_skill.make_instruction_skill_tool
          ~config:(Masc.Workspace.default_config log_root)
          ~assess_applicability:(fun ~reference:_ ~body:_ -> retained_assessment)
          ~on_result:(fun ~input:_ result -> captured := Some result)
          ~available_list
          ~instruction_skills:[ instruction_skill near_reference near_selected ] () |> Result.get_ok in
        let output = run_skill_tool cached_tool (Reference.to_yojson near_reference) in
        check string "missing advice policy leaves the frozen body unchanged" near_body output;
        let metadata = Tool_result.metadata (Option.get !captured) |> Option.get in
        check string "projection render failure remains explicit" "unavailable"
          (metadata |> member "applicability_projection" |> to_string);
        check bool "projection failure retains a render reason" true
          (metadata |> member "applicability_projection_error" <> `Null);
        let sent = Exact_output_fixture.post_count near_server in
        ignore (run_skill_tool near_tool (Reference.to_yojson near_reference));
        check int "missing question policy makes no model request" sent (Exact_output_fixture.post_count near_server);
        let metadata = Tool_result.metadata (Option.get !captured) |> Option.get in
        check string "missing question is observed as unavailable" "unavailable"
          (metadata |> member "skill_applicability" |> member "status" |> to_string)));

  let blocked = Exact_output_fixture.start_server ~sw ~net ~clock
      ~on_request_before_reply:(fun () -> Eio.Fiber.await_cancel ())
      (Exact_output_fixture.Reply (response "applicable")) in
  Masc_test_deps.with_typesafeai_policy { policy with
      destinations = ({ (fst (Masc_test_deps.shipped_typesafeai ()).Runtime_schema.destinations) with endpoint = blocked.base_url }, []) } @@ fun () ->
  captured := None;
  let cancellation, resolve_cancellation = Eio.Promise.create () in
  let pending = Eio.Fiber.fork_promise ~sw (fun () ->
    Eio.Cancel.sub (fun context ->
      Eio.Promise.resolve resolve_cancellation context;
      run_skill_tool tool (Reference.to_yojson reference))) in
  let await failure promise = Exact_output_fixture.await_within_fixture_budget ~clock ~failure promise in
  let context = await "Skill review did not start" cancellation in
  await "Skill review did not reach JEV" blocked.first_request_arrived;
  Eio.Cancel.cancel context (Failure "fixture cancelled Skill applicability");
  (match await "cancelled Skill review did not return" pending with
   | Error (Eio.Cancel.Cancelled _) -> ()
   | Error error -> fail (Printexc.to_string error)
   | Ok _ -> fail "cancellation was converted to a successful Skill read");
  check bool "cancelled advice does not publish a successful tool result" true (Option.is_none !captured)
;;

let preparation_for_cache_scenario ~snapshot ~descriptors =
  Masc.Keeper_turn_tool_authority.bind ~descriptors ~snapshot None
;;

let cache_scenario_snapshot name =
  snapshot (config (source_row ~id:"only" ~path:"skills"))
    [[name, document ~name ~description:"owned preparation" "BODY"]]
;;

let test_interleaved_preparation_keeps_each_exact_tool_binding () =
  let frozen = cache_scenario_snapshot "interleaved" in
  let descriptors = Masc.Keeper_tool_descriptor.all_descriptors () in
  let original = preparation_for_cache_scenario ~snapshot:frozen ~descriptors in
  let first, rest = match descriptors with
    | first :: rest -> first, rest
    | [] -> fail "the canonical Tool fixture is empty" in
  let replacement = { first with description = first.description ^ " replacement object" } in
  let replaced = preparation_for_cache_scenario ~snapshot:frozen ~descriptors:(replacement :: rest) in
  check bool "equal Tool names and ids do not reuse a replaced authority object" false
    (original == replaced);
  let reordered = preparation_for_cache_scenario ~snapshot:frozen ~descriptors:(List.rev descriptors) in
  check bool "descriptor ordering is part of the frozen binding" false (original == reordered);
  let other = cache_scenario_snapshot "other" in
  ignore (preparation_for_cache_scenario ~snapshot:other ~descriptors);
  Gc.full_major ();
  let restored = preparation_for_cache_scenario ~snapshot:frozen ~descriptors:(List.map Fun.id descriptors) in
  check bool "a fresh list of the same owned Tools reuses the original full preparation" true
    (restored == original);
  check bool "the inventory and catalog share that exact preparation" true
    (restored.inventory == original.inventory && restored.catalog == original.catalog);
  check bool "the replacement binding survives independent interleaving too" true
    (replaced == preparation_for_cache_scenario ~snapshot:frozen ~descriptors:(replacement :: rest))
;;

let test_simultaneous_cold_preparation_is_shared () =
  let frozen = cache_scenario_snapshot "parallel-cold" in
  let descriptors = Masc.Keeper_tool_descriptor.all_descriptors () in
  let ready = Semaphore.Counting.make 0 and start = Semaphore.Counting.make 0 in
  let prepare () =
    Semaphore.Counting.release ready;
    Semaphore.Counting.acquire start;
    preparation_for_cache_scenario ~snapshot:frozen ~descriptors in
  let left = Domain.spawn prepare and right = Domain.spawn prepare in
  Semaphore.Counting.acquire ready;
  Semaphore.Counting.acquire ready;
  Semaphore.Counting.release start;
  Semaphore.Counting.release start;
  let left = Domain.join left and right = Domain.join right in
  check bool "both callers receive one complete immutable product" true (left == right);
  check bool "the shared inventory belongs to the original frozen source" true
    (Snapshot.snapshot_revision frozen = Masc.Keeper_skill_inventory.snapshot_revision left.inventory)
;;

let[@inline never] unowned_preparation_snapshot () =
  let frozen = cache_scenario_snapshot "unowned-source" in
  let descriptors = Masc.Keeper_tool_descriptor.all_descriptors () in
  let preparation = preparation_for_cache_scenario ~snapshot:frozen ~descriptors in
  let source = Weak.create 1 and product = Weak.create 1 in
  Weak.set source 0 (Some frozen);
  Weak.set product 0 (Some preparation);
  source, product
;;

let[@inline never] unowned_preparation_descriptor frozen =
  let canonical = match Masc.Keeper_tool_descriptor.all_descriptors () with
    | first :: _ -> first
    | [] -> fail "the canonical Tool fixture is empty" in
  let descriptor = { canonical with description = canonical.description ^ " unowned object" } in
  let preparation = preparation_for_cache_scenario ~snapshot:frozen ~descriptors:[descriptor] in
  let authority = Weak.create 1 and product = Weak.create 1 in
  Weak.set authority 0 (Some descriptor);
  Weak.set product 0 (Some preparation);
  authority, product
;;

let test_preparation_cache_does_not_own_retired_inputs () =
  let source, source_product = unowned_preparation_snapshot () in
  let active_source = cache_scenario_snapshot "active-source" in
  let descriptor, descriptor_product = unowned_preparation_descriptor active_source in
  Gc.full_major ();
  check bool "canonical Tools do not keep an unowned source alive" false (Weak.check source 0);
  check bool "the derived product does not retain its own dead source key" false (Weak.check source_product 0);
  check bool "an owned source does not keep an unowned Tool object alive" false (Weak.check descriptor 0);
  check bool "the derived product does not retain its own dead Tool key" false (Weak.check descriptor_product 0);
  check int "the independently owned source remains usable" 1 (List.length (Snapshot.entries active_source))
;;

let test_preparation_observes_actual_cold_and_reused_products () =
  Eio_main.run @@ fun _ ->
  let module O = Masc.Keeper_skill_preparation_observation in
  let frozen = cache_scenario_snapshot "observed-products" in
  let descriptors = Masc.Keeper_tool_descriptor.all_descriptors () in
  let reports = ref [] in
  let result = O.capture ~on_report:(fun report -> reports := report :: !reports) (fun () ->
    let first = preparation_for_cache_scenario ~snapshot:frozen ~descriptors in
    let again = preparation_for_cache_scenario ~snapshot:frozen ~descriptors:(List.map Fun.id descriptors) in
    check bool "measurement retains actual product sharing" true (first == again);
    "operation value") in
  check string "measurement retains the operation value" "operation value" result;
  let report = match !reports with [report] -> report | _ -> fail "one complete preparation report expected" in
  check bool "actual fiber coverage" true (report.coverage = O.Fiber_capture);
  let count component decision = List.filter (fun (sample : O.sample) ->
      sample.component = component && sample.decision = Some decision) report.samples |> List.length in
  check int "one actual projection construction" 1 (count O.Projection O.Constructed);
  check int "one actual projection reuse" 1 (count O.Projection O.Reused);
  check int "one actual full product construction" 1 (count O.Catalog_product O.Constructed);
  check int "one actual full product reuse" 1 (count O.Catalog_product O.Reused);
  check int "both retained surface uses are distinct from cache lookups" 2 (count O.Retained_turn_surface O.Reused);
  List.iter (fun (sample : O.sample) ->
    check bool "only this original source is sampled" true
      (sample.snapshot_revision = Snapshot.snapshot_revision frozen);
    check bool "sample completion is actual, within this capture" true
      (match sample.finished_ns with Some finished -> sample.entered_ns <= finished && finished <= report.elapsed_ns | None -> false);
    match sample.component with
    | O.Retained_turn_surface ->
      check bool "retained handles do not invent a lock acquisition" true (Option.is_none sample.lock_acquired_ns)
    | O.Projection | O.Catalog_product ->
      check bool "actual lookup and acquisition precede the decision" true
        (match sample.lookup_finished_ns,sample.lock_acquired_ns,sample.decision_ns with
         | Some lookup,Some acquired,Some decided -> sample.entered_ns <= lookup && lookup <= acquired && acquired <= decided
         | _ -> false)) report.samples
;;

let test_preparation_capture_isolates_nested_work_and_preserves_cancellation () =
  Eio_main.run @@ fun _ ->
  let module O = Masc.Keeper_skill_preparation_observation in
  let descriptors = Masc.Keeper_tool_descriptor.all_descriptors () in
  let outer = cache_scenario_snapshot "outer-observation" and inner = cache_scenario_snapshot "inner-observation" in
  let reports = ref [] in
  let capture name operation = O.capture ~on_report:(fun report -> reports := (name,report)::!reports) operation in
  (try
    Eio.Cancel.sub (fun context ->
      capture "outer" (fun () ->
        ignore (preparation_for_cache_scenario ~snapshot:outer ~descriptors);
        capture "inner" (fun () ->
          ignore (preparation_for_cache_scenario ~snapshot:inner ~descriptors));
        Eio.Cancel.cancel context Exit;
        Eio.Fiber.yield ())
    );
    fail "caller cancellation was swallowed"
   with Eio.Cancel.Cancelled _ -> ());
  let outside = List.assoc "outer" !reports and inside = List.assoc "inner" !reports in
  check bool "cancelled outer work is not reported as success" true (outside.outcome = O.Cancelled);
  check bool "settled nested work keeps its own result" true (inside.outcome = O.Returned);
  List.iter (fun (sample : O.sample) -> check bool "nested work cannot borrow outer clock or source" true
    (sample.snapshot_revision = Snapshot.snapshot_revision inner)) inside.samples;
  List.iter (fun (sample : O.sample) ->
    check bool "original samples survive cancellation without nested attribution" true
      (sample.snapshot_revision = Snapshot.snapshot_revision outer && sample.outcome = O.Returned)) outside.samples;
  (match O.capture ~on_report:(fun report -> reports := ("error",report)::!reports)
      (fun () -> failwith "fixture failure before cache access") with
   | () -> fail "the raised preparation failure was swallowed"
   | exception Failure _ -> ());
  let error = List.assoc "error" !reports in
  check bool "failure before cache access is not an empty successful preparation" true
    (error.outcome = O.Raised && error.samples = []);
  let left_entered,enter_left = Eio.Promise.create () and right_entered,enter_right = Eio.Promise.create () in
  Eio.Fiber.both
    (fun () -> capture "left" (fun () ->
      ignore (preparation_for_cache_scenario ~snapshot:outer ~descriptors);
      Eio.Promise.resolve enter_left ();
      Eio.Promise.await right_entered))
    (fun () -> capture "right" (fun () ->
      ignore (preparation_for_cache_scenario ~snapshot:inner ~descriptors);
      Eio.Promise.resolve enter_right ();
      Eio.Promise.await left_entered));
  List.iter (fun (name,source) ->
    let report = List.assoc name !reports in
    check bool "overlapping original work retains its own settled capture" true
      (report.outcome = O.Returned && report.samples <> []);
    List.iter (fun (sample : O.sample) ->
      check bool "parallel work cannot borrow sibling source or clock scope" true
        (sample.snapshot_revision = Snapshot.snapshot_revision source)) report.samples)
    ["left",outer;"right",inner]
;;

let test_preparation_manifest_retains_original_turn_and_private_boundaries () =
  Eio_main.run @@ fun _ ->
  Eio.Switch.run @@ fun sw ->
  let module R = Masc.Keeper_skill_preparation_runtime_observation in
  let module M = Masc.Keeper_runtime_manifest in
  let root = Filename.temp_file "masc-preparation-observation-" "" in
  Sys.remove root;
  Fs_compat.mkdir_p root;
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree root);
  let config = Masc.Workspace.default_config root in
  let keeper_name = "observed" in
  let turn_ref = Ids.Turn_ref.make ~trace_id:"original-preparation-trace" ~absolute_turn:7 in
  let owner = Masc.Keeper_interrupt_token.fresh () in
  let preview = Masc.Keeper_turn_preview_owner.with_owner ~interrupt_token:owner ~observation:(Masc.Keeper_turn_preview_owner.create_turn_observation ()) (fun () ->
    Masc.Keeper_turn_preview.reset ~base_path:root ~keeper_name ~execution_scope:None ~turn_ref:(Some turn_ref)
      ~now:0. ~redaction:Masc.Keeper_secret_redaction.empty) in
  let frozen = cache_scenario_snapshot "persisted-observation" in
  let authority = R.with_turn ~preview ~config ~keeper_name ~turn_ref ~phase:R.Direct_turn_capture
      (fun () ->
        check bool "the actual capture publishes its active owned Skill scope" true
          (match Masc.Keeper_turn_preview.current_for_turn ~base_path:root ~keeper_name ~interrupt_token:owner with
           | Some {preparation=Some {phase=Skill_preparation;state=Preparation_active;turn_ref=Some observed;_};_} ->
             Ids.Turn_ref.equal observed turn_ref
           | Some _ | None -> false);
        Masc.Keeper_turn_tool_authority.capture ~config ~keeper_name ~snapshot:frozen) in
  ignore (R.with_turn ~preview ~config ~keeper_name ~turn_ref ~phase:R.Executable_setup
    (fun () -> Masc.Keeper_turn_tool_authority.bind ~snapshot:frozen
       ~descriptors:authority.Masc.Keeper_turn_tool_authority.descriptors (Some authority)));
  check bool "the carried writer retains the producer's original identity" true
    (Masc.Keeper_turn_preview.original_turn_ref preview = Some turn_ref);
  let path = M.path_for_trace config ~keeper_name ~trace_id:(Ids.Turn_ref.trace_id turn_ref) in
  let rows = In_channel.with_open_bin path In_channel.input_lines |> List.map (fun line ->
    match M.decode_persisted_row (Yojson.Safe.from_string line) with
    | Ok (M.Active_row row) -> row
    | Ok (M.Unsupported_row _) | Error _ -> fail "actual preparation row did not decode") in
  check int "one record per actual capture/setup boundary" 2 (List.length rows);
  List.iter (fun (row : M.t) ->
    check bool "original identity and event survive durable readback" true
      (row.event = M.Skill_preparation_observed && row.trace_id = Ids.Turn_ref.trace_id turn_ref && row.keeper_turn_id = Some 7);
    let public = M.public_to_json row in
    check string "public observation retains the original turn reference"
      (Ids.Turn_ref.to_string turn_ref)
      Yojson.Safe.Util.(public |> member "decision" |> member "skill_preparation" |> member "turn_ref" |> to_string)) rows;
  check bool "observations do not prove turn completion" false (M.is_finished_turn rows);
  let module Scan = Server_dashboard_http_keeper_runtime_manifest_scan in
  let scan = List.fold_left Scan.update_runtime_manifest_scan
      (Scan.make_runtime_manifest_scan ~path ~limit:(List.length rows)
        ~scan_line_limit:(List.length rows) ~scan_scope:"test") rows in
  check int "preparation records do not count as context injection" 0 scan.context_injected_count;
  check int "the direct consumer retains actual preparation records" 2
    (Hashtbl.find scan.event_counts "skill_preparation_observed");
  let edges = Server_dashboard_http_keeper_runtime_lens_clock_edges.clock_edge_jsons scan in
  check int "actual preparation clock edges survive the API projection" 2 (List.length edges);
  List.iter (fun edge -> check bool "wall-clock row timestamps do not become measured edges" true
    Yojson.Safe.Util.(member "started_at" edge = `Null && member "finished_at" edge = `Null)) edges;
  let public = M.public_projection_of_decision (`Assoc ["skill_preparation",`Assoc
      ["phase",`String "fixture";"document_body",`String "PRIVATE_BODY"
      ;"samples",`List [`Assoc ["component",`String "projection";"tool_input",`String "PRIVATE_INPUT"]]]]) in
  check bool "new public scope omits document text and Tool input" true
    Yojson.Safe.Util.(member "skill_preparation" public |> fun payload ->
      member "document_body" payload = `Null && member "tool_input" (payload |> member "samples" |> to_list |> List.hd) = `Null)
;;

(* A name no carried Skill holds reads nothing, and the refusal says why. The
   carried list alone cannot: it holds only what this turn can execute. The
   row comes from the frozen capability surface, which tells a Skill outside
   this keeper's [skills] names selection from a name no source holds. The
   checks read words without quotes, so they hold whether a refusal reaches the
   caller as text or inside a JSON string. *)
let test_keeper_skill_refusal_names_why_the_skill_is_not_carried () =
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let descriptors = Masc.Keeper_tool_descriptor.all_descriptors () in
  let single_config = config (source_row ~id:"only" ~path:"skills") in
  let single_snapshot =
    snapshot
      single_config
      [ [ "guide", document ~name:"guide" ~description:"guide" "GUIDE"
        ; "review", document ~name:"review" ~description:"review" "REVIEW"
        ] ]
  in
  let catalog, _ = Masc.Keeper_skill_catalog.of_snapshot ~descriptors single_snapshot in
  let inventory = Masc.Keeper_skill_inventory.of_snapshot ~descriptors single_snapshot in
  let surface ~skill_names ~catalog ~inventory () =
    Masc.Keeper_capability_surface.create_with_descriptors
      ~tool_descriptors:descriptors
      ~tool_deny:[]
      ~sandbox_profile:Masc.Keeper_types_profile.Docker
      ~skill_names
      ~global_skill_catalog:catalog
      ~skill_inventory:inventory
  in
  let outside = surface ~skill_names:(Some [ "guide" ]) ~catalog ~inventory () in
  let whole = surface ~skill_names:None ~catalog ~inventory () in
  let carried surface =
    Masc.Keeper_instruction_skill.instruction_skills_of_catalog
      (Masc.Keeper_capability_surface.skill_catalog surface)
  in
  let tool surface =
    Masc.Keeper_instruction_skill.make_instruction_skill_tool
      ~config:(Masc.Workspace.default_config (Sys.getcwd ()))
      ~available_list
      ~instruction_skills:(carried surface)
      ~skill_row_for_name:(Masc.Keeper_capability_surface.skill_row_for_name surface)
      ()
    |> Result.get_ok
  in
  let call tool name =
    run_skill_tool tool (`Assoc [ "identity", `Assoc [ "name", `String name ] ])
  in
  let has = String_util.contains_substring in
  (* An explicit [skills] names selection that leaves a catalog Skill out. *)
  (* The tool is built here without the Skills the selection leaves out, so
     the name reads nothing and the row explains why. The production bundle
     passes them; test_keeper_skill_reads_a_skill_outside_the_selection_by_name
     covers that. *)
  let outside_review = call (tool outside) "review" in
  check bool "a Skill outside the selection is not read" false (has outside_review "REVIEW");
  check bool "the refusal names the selection it is outside of" true
    (has outside_review "outside this keeper");
  check bool "and does not say no Skill has that name" false
    (has outside_review "no Skill of the catalog is named");
  (* A name no source holds. *)
  let absent = call (tool outside) "missing" in
  check bool "the refusal says no Skill has that name" true
    (has absent "no Skill of the catalog is named");
  check bool "and names no selection" false (has absent "names selection");
  check bool "and still lists what is carried" true (has absent "this keeper carries:");
  (* No [skills] names key: the whole catalog is carried. *)
  check bool "with no selection every catalog Skill is carried" true
    (has (call (tool whole) "review") "REVIEW");
  let whole_absent = call (tool whole) "missing" in
  check bool "the absent name is still reported as absent" true
    (has whole_absent "no Skill of the catalog is named");
  check bool "and no selection is named" false (has whole_absent "names selection");
  (* An explicit [] selects nothing where an absent key selects everything: the
     same Skill is Active under the one and Outside_skill_surface under the
     other. *)
  let none = surface ~skill_names:(Some []) ~catalog ~inventory () in
  let grade surface name =
    match Masc.Keeper_capability_surface.skill_row_for_name surface name with
    | None -> None
    | Some row -> Some row.availability
  in
  check bool "an absent [skills] names key keeps the whole catalog" true
    (grade whole "review" = Some Masc.Keeper_capability_surface.Active);
  check bool "an explicit [] selects nothing" true
    (grade none "review" = Some Masc.Keeper_capability_surface.Outside_skill_surface);
  let none_review = call (tool none) "review" in
  check bool "under an explicit [] the refusal blames the selection" true
    (has none_review "outside this keeper");
  check bool "and lists nothing carried" true (has none_review "this keeper carries: (none)");
  (* Two sources hold a Skill of one name. The catalog keeps the first and the
     second stays in the inventory as a row this turn cannot execute. A call
     still reads the first by that name, so this row reaches the refusal only
     through the lookup; the test hands it a name nothing carries. The
     [Not_model_invocable] sentence is therefore a spare branch today: the
     only valid row that grades so is a Shadowed second source, and the first
     source carries that name, so no name a call can write reaches it. *)
  let double_config =
    config (source_row ~id:"first" ~path:"first" ^ source_row ~id:"second" ~path:"second")
  in
  let double_snapshot =
    snapshot
      double_config
      [ [ "review", document ~name:"review" ~description:"first" "FIRST" ]
      ; [ "review", document ~name:"review" ~description:"second" "SECOND" ]
      ]
  in
  let preparation =
    Masc.Keeper_skill_catalog.prepare_snapshot ~descriptors double_snapshot
  in
  let shadowed_catalog, _ = Masc.Keeper_skill_catalog.prepared_catalog preparation in
  let shadowed =
    surface
      ~skill_names:None
      ~catalog:shadowed_catalog
      ~inventory:(Masc.Keeper_skill_inventory.of_prepared preparation)
      ()
  in
  let not_executable_row =
    Masc.Keeper_capability_surface.skill_capabilities shadowed
    |> List.find (fun (capability : Masc.Keeper_capability_surface.skill_capability) ->
           capability.availability = Masc.Keeper_capability_surface.Not_model_invocable)
  in
  let ghost =
    Masc.Keeper_instruction_skill.make_instruction_skill_tool
      ~config:(Masc.Workspace.default_config (Sys.getcwd ()))
      ~available_list
      ~instruction_skills:(carried whole)
      ~skill_row_for_name:(fun name ->
         if String.equal name "ghost" then Some not_executable_row else None)
      ()
    |> Result.get_ok
  in
  let not_executable = call ghost "ghost" in
  check bool "a row this turn cannot execute says so" true
    (has not_executable "cannot execute it");
  check bool "and does not blame a selection" false
    (has not_executable "outside this keeper");
  check bool "and does not say no Skill has that name" false
    (has not_executable "no Skill of the catalog is named");
  (* A name this keeper's profile asks for and no source holds. *)
  let configured_missing =
    surface ~skill_names:(Some [ "guide"; "ghost" ]) ~catalog ~inventory ()
  in
  let missing_configured = call (tool configured_missing) "ghost" in
  check bool "a configured name no source holds names the profile" true
    (has missing_configured "this keeper's profile names a Skill");
  check bool "and says no source holds it" true
    (has missing_configured "that no source holds");
  check bool "and does not say no Skill has that name" false
    (has missing_configured "no Skill of the catalog is named");
  (* A Skill the catalog holds whose definition is rejected. *)
  let broken_snapshot =
    snapshot
      single_config
      [ [ "guide", document ~name:"guide" ~description:"guide" "GUIDE"
        ; "broken", "---\nname: broken\n---\nbody\n"
        ] ]
  in
  let broken_catalog, _ =
    Masc.Keeper_skill_catalog.of_snapshot ~descriptors broken_snapshot
  in
  let broken_surface =
    surface
      ~skill_names:(Some [ "guide"; "broken" ])
      ~catalog:broken_catalog
      ~inventory:(Masc.Keeper_skill_inventory.of_snapshot ~descriptors broken_snapshot)
      ()
  in
  let broken = call (tool broken_surface) "broken" in
  check bool "a Skill whose definition is rejected says so" true
    (has broken "is in the catalog, but its definition does not load");
  check bool "and does not say no Skill has that name" false
    (has broken "no Skill of the catalog is named");
  (* A row of any other grade reaches the last sentence: the row says the
     catalog holds it and the carried list, which the caller built, does not. *)
  let active_row =
    Masc.Keeper_instruction_skill.make_instruction_skill_tool
      ~config:(Masc.Workspace.default_config (Sys.getcwd ()))
      ~available_list
      ~instruction_skills:(carried outside)
      ~skill_row_for_name:(Masc.Keeper_capability_surface.skill_row_for_name whole)
      ()
    |> Result.get_ok
  in
  let not_carried = call active_row "review" in
  check bool "the remaining grades say the Skill is not carried" true
    (has not_carried "is in the catalog, but it is not carried");
  check bool "and do not blame a selection" false
    (has not_carried "outside this keeper");
  check bool "and do not say no Skill has that name" false
    (has not_carried "no Skill of the catalog is named")
;;

(* Operator decision ask39b7dd56bddace29 (#60628): a keeper's [skills] names
   selection decides what its Available list shows, not what an exact name
   reads. A catalog Skill the selection leaves out is read by its exact name;
   a name no Skill holds is still a typed refusal. *)
let test_keeper_skill_reads_a_skill_outside_the_selection_by_name () =
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let descriptors = Masc.Keeper_tool_descriptor.all_descriptors () in
  let single_config = config (source_row ~id:"only" ~path:"skills") in
  let single_snapshot =
    snapshot
      single_config
      [ [ "guide", document ~name:"guide" ~description:"guide" "GUIDE"
        ; "review", document ~name:"review" ~description:"review" "REVIEW"
        ] ]
  in
  let catalog, _ = Masc.Keeper_skill_catalog.of_snapshot ~descriptors single_snapshot in
  let inventory = Masc.Keeper_skill_inventory.of_snapshot ~descriptors single_snapshot in
  let surface =
    Masc.Keeper_capability_surface.create_with_descriptors
      ~tool_descriptors:descriptors
      ~tool_deny:[]
      ~sandbox_profile:Masc.Keeper_types_profile.Docker
      ~skill_names:(Some [ "guide" ])
      ~global_skill_catalog:catalog
      ~skill_inventory:inventory
  in
  let skills catalog = Masc.Keeper_instruction_skill.instruction_skills_of_catalog catalog in
  let listed = skills (Masc.Keeper_capability_surface.skill_catalog surface) in
  let outside = skills (Masc.Keeper_capability_surface.skill_outside_selection surface) in
  let names list =
    List.map
      (fun (skill : Masc.Keeper_instruction_skill.instruction_skill) ->
         skill.reference.identity.name)
      list
  in
  check (list string) "the selection lists only its names" [ "guide" ] (names listed);
  check (list string) "the Skill it leaves out stays readable" [ "review" ] (names outside);
  let tool =
    Masc.Keeper_instruction_skill.make_instruction_skill_tool
      ~config:(Masc.Workspace.default_config (Sys.getcwd ()))
      ~available_list
      ~instruction_skills:listed
      ~outside_selection_skills:outside
      ~skill_row_for_name:(Masc.Keeper_capability_surface.skill_row_for_name surface)
      ()
    |> Result.get_ok
  in
  let call fields = run_skill_tool tool (`Assoc [ "identity", `Assoc fields ]) in
  let has = String_util.contains_substring in
  let review = call [ "name", `String "review" ] in
  check bool "a Skill outside the selection is read by its exact name" true
    (has review "REVIEW");
  let description =
    Masc.Keeper_instruction_skill.instruction_skill_description ~available_list listed
  in
  check bool "the Available list shows the listed Skill" true
    (has description "Available:\nguide");
  check bool "and still leaves the outside one out" false (has description "\nreview");
  check bool "a listed Skill still reads" true (has (call [ "name", `String "guide" ]) "GUIDE");
  let absent = call [ "name", `String "missing" ] in
  check bool "a name no Skill holds reads nothing" false (has absent "REVIEW");
  check bool "and is refused as a name no Skill holds" true
    (has absent "no Skill of the catalog is named");
  let near = call [ "name", `String "Review" ] in
  check bool "the name is matched exactly, case included" false (has near "REVIEW");
  check bool "a near name is refused the same way" true
    (has near "no Skill of the catalog is named");
  let wrong_source = call [ "name", `String "review"; "source_id", `String "other" ] in
  check bool "a field that differs from the outside Skill's own is refused" false
    (has wrong_source "REVIEW");
  check bool "and the refusal shows the reference to copy" true
    (has wrong_source "Readable under that name");
  check bool "without calling the outside Skill carried" false
    (has wrong_source "Carried under that name")
;;

let () =
  run
    "Keeper Skill exact references and turn preparation"
    [ ( "selection"
      , [ test_case "Keeper names filter the catalog exactly" `Quick
            test_keeper_name_selection_filters_the_catalog_exactly
        ; test_case "interleaved preparation keeps each exact Tool binding" `Quick
            test_interleaved_preparation_keeps_each_exact_tool_binding
        ; test_case "simultaneous cold preparation is shared" `Quick
            test_simultaneous_cold_preparation_is_shared
        ; test_case "preparation cache does not own retired inputs" `Quick
            test_preparation_cache_does_not_own_retired_inputs
        ; test_case "preparation observes actual cold and reused products" `Quick
            test_preparation_observes_actual_cold_and_reused_products
        ; test_case "preparation capture isolates nested work and preserves cancellation" `Quick
            test_preparation_capture_isolates_nested_work_and_preserves_cancellation
        ; test_case "preparation manifest retains original turn and private boundaries" `Quick
            test_preparation_manifest_retains_original_turn_and_private_boundaries
        ; test_case "exact ref consumer rejects name fallback" `Quick
            test_exact_reference_consumer_rejects_name_fallback
        ; test_case "instruction tool reads by name and refuses a written mismatch" `Quick
            test_instruction_tool_reads_by_name_and_refuses_a_written_mismatch
        ; test_case "keeper_skill refusal names why a Skill is not carried" `Quick
            test_keeper_skill_refusal_names_why_the_skill_is_not_carried
        ; test_case "an exact name reads a Skill outside the selection" `Quick
            test_keeper_skill_reads_a_skill_outside_the_selection_by_name
        ; test_case "resource read is exact and deferred" `Quick
            test_resource_is_read_only_when_exact_file_is_requested
        ; test_case "resource over the inline boundary returns a handle" `Quick
            test_resource_over_inline_boundary_returns_a_handle
        ; test_case "JEV advice reaches model without changing selection" `Quick
            test_jev_advice_reaches_the_model_without_selecting_or_authorizing
        ; test_case "unavailable JEV clock sends nothing and preserves policy" `Quick
            test_jev_unavailable_clock_sends_no_request_and_preserves_policy_precedence
        ] )
    ]
;;

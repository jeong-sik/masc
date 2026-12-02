open Alcotest
open Skill_source_config

let parse_exn text =
  match parse_text text with
  | Ok config -> config
  | Error diagnostics ->
    fail (String.concat "; " (List.map diagnostic_to_string diagnostics))
;;

let test_absent_section_is_empty () =
  let config = parse_exn "[runtime]\ndefault = \"provider.model\"\n" in
  check int "no implicit sources" 0 (List.length config.sources);
  check bool
    "no invented resource read bound"
    true
    (Option.is_none config.resource_read_max_bytes)
;;

let ordered_sources =
  {|[skills]
resource-read-max-bytes = 16384

[[skills.sources]]
id = "project"
anchor = "base-path"
path = ".agents/skills"
access = "read-only"

[[skills.sources]]
id = "personal"
anchor = "user-home"
path = ".masc/skills"
access = "read-write"
|}
;;

let skills_header =
  "[skills]\nresource-read-max-bytes = 16384\n\n"
;;

let configured sources = skills_header ^ sources

let test_order_and_resolution () =
  let config = parse_exn ordered_sources in
  check
    (list string)
    "declaration order"
    [ "project"; "personal" ]
    (List.map (fun source -> source_id_to_string source.id) config.sources);
  match config.sources with
  | [ project; personal ] ->
    (match resolve ~base_path:"/work/project" ~user_home:None project with
     | { resolution = Resolved path; _ } ->
       check string "base path resolution" "/work/project/.agents/skills" path
     | _ -> fail "project source did not resolve");
    (match resolve ~base_path:"/work/project" ~user_home:None personal with
     | { resolution = Anchor_unavailable User_home; _ } -> ()
     | _ -> fail "missing HOME must stay visible on the source")
  | _ -> fail "expected two sources"
;;

let expect_error text predicate =
  match parse_text text with
  | Ok _ -> fail "invalid Skill source config was accepted"
  | Error diagnostics ->
    check bool "expected typed diagnostic" true (List.exists predicate diagnostics)
;;

let source ?(id = "one") ?(anchor = "base-path") ?(path = "skills")
    ?(access = "read-only") extra
  =
  Printf.sprintf
    "[[skills.sources]]\nid = %S\nanchor = %S\npath = %S\naccess = %S\n%s"
    id
    anchor
    path
    access
    extra
;;

let test_duplicate_and_unexpected_fields () =
  expect_error
    (configured (source "" ^ "\n" ^ source ""))
    (function
      | Duplicate_source_id _ -> true
      | _ -> false);
  expect_error
    (configured (source "priority = 1\n"))
    (function
      | Unexpected_source_field { field = "priority"; _ } -> true
      | _ -> false)
;;

let test_missing_and_wrong_fields () =
  expect_error
    (configured
       "[[skills.sources]]\nid = \"one\"\nanchor = \"base-path\"\naccess = \"read-only\"\n")
    (function
      | Missing_source_field { field = Path; _ } -> true
      | _ -> false);
  expect_error
    (configured
       "[[skills.sources]]\nid = 1\nanchor = \"base-path\"\npath = \"skills\"\naccess = \"read-only\"\n")
    (function
      | Invalid_source_field_type { field = Id; actual = Integer; _ } -> true
      | _ -> false)
;;

(* task-1779 B: the bound is fixed at the Skill file cap (#39054), not the
   inline tool-result boundary. The key is accepted for one version with a
   notice; its value is reported but never used as the bound (#39284 refuses
   it next). *)
let test_resource_read_max_bytes_contract () =
  let sources_block =
    "[[skills.sources]]\nid = \"docs\"\nanchor = \"base-path\"\npath = \"skills\"\naccess = \"read-only\"\n"
  in
  let with_bound_line line = "[skills]\n" ^ line ^ sources_block in
  let parse_with_notices text =
    match parse_text_with_notices text with
    | Ok result -> result
    | Error diagnostics ->
      fail (String.concat "; " (List.map diagnostic_to_string diagnostics))
  in
  let bound (config : t) =
    match config.resource_read_max_bytes with
    | Some value -> resource_read_max_bytes_to_int value
    | None -> fail "configured [skills] has no resource read bound"
  in
  let config, notices = parse_with_notices (with_bound_line "") in
  check int "absent key: Skill file cap" skill_file_max_bytes (bound config);
  check int "absent key: no notice" 0 (List.length notices);
  List.iter
    (fun (line, expected_value) ->
       let config, notices = parse_with_notices (with_bound_line line) in
       check int ("ignored value: " ^ line) skill_file_max_bytes (bound config);
       check bool
         ("ignored key is noticed with its value: " ^ line)
         true
         (notices = [ Ignored_resource_read_max_bytes expected_value ]))
    [ "resource-read-max-bytes = 12345\n", Keeper_toml_loader.Toml_int 12345
    ; ( Printf.sprintf "resource-read-max-bytes = %d\n" (skill_file_max_bytes * 4)
      , Keeper_toml_loader.Toml_int (skill_file_max_bytes * 4) )
    ; "resource-read-max-bytes = 0\n", Keeper_toml_loader.Toml_int 0
    ; "resource-read-max-bytes = \"16384\"\n", Keeper_toml_loader.Toml_string "16384"
    ];
  let _, legacy_notices =
    parse_with_notices (with_bound_line "resource-read-max-bytes = 65536\n")
  in
  let message = notice_message ~config_path:"/tmp/live/runtime.toml" legacy_notices in
  let contains haystack needle =
    let n = String.length needle and m = String.length haystack in
    let rec go i = i + n <= m && (String.sub haystack i n = needle || go (i + 1)) in
    go 0
  in
  List.iter
    (fun needle -> check bool ("notice names " ^ needle) true (contains message needle))
    [ "[skills] resource-read-max-bytes = 65536 is ignored"
    ; "#39284"
    ; "(file: /tmp/live/runtime.toml)"
    ];
  let string_notice =
    notice_to_string
      (Ignored_resource_read_max_bytes
         (Keeper_toml_loader.Toml_string "line\nbreak"))
  in
  check bool "non-integer value is escaped" true
    (contains string_notice "\"line\\nbreak\"");
  check bool "notice remains one line" false (String.contains string_notice '\n')
;;

let test_anchor_and_path_rules () =
  expect_error
    (configured (source ~anchor:"workspace" ""))
    (function
      | Unsupported_anchor _ -> true
      | _ -> false);
  expect_error
    (configured (source ~path:"../skills" ""))
    (function
      | Invalid_source_path { rejection = Parent_directory_component; _ } -> true
      | _ -> false);
  expect_error
    (configured (source ~anchor:"absolute" ~path:"relative/skills" ""))
    (function
      | Invalid_source_path { rejection = Expected_absolute; _ } -> true
      | _ -> false);
  let absolute =
    parse_exn
      (configured (source ~anchor:"absolute" ~path:"/srv/./masc/../skills" ""))
  in
  match absolute.sources with
  | [ source ] ->
    (match resolve ~base_path:"unused" ~user_home:None source with
     | { resolution = Resolved path; _ } ->
       check string "lexical normalization" "/srv/skills" path
     | _ -> fail "absolute source did not resolve")
  | _ -> fail "expected one absolute source"
;;

let test_top_level_contract_and_all_diagnostics () =
  let text =
    "[skills]\nactivation-lifetme = \"turn\"\nprecedence = 1\nresource-read-max-bytes = 16384\n\n"
    ^ "[[skills.sources]]\nid = 1\nanchor = \"base-path\"\naccess = \"read-only\"\n"
  in
  match parse_text text with
  | Ok _ -> fail "invalid top-level Skill config was accepted"
  | Error diagnostics ->
    check bool
      "unknown top-level field"
      true
      (List.exists
         (function
           | Unexpected_skill_field "activation-lifetme" -> true
           | _ -> false)
         diagnostics);
    check bool
      "retired precedence key is unknown"
      true
      (List.exists
         (function
           | Unexpected_skill_field "precedence" -> true
           | _ -> false)
         diagnostics);
    check bool
      "source diagnostics retained"
      true
      (List.exists
         (function
           | Missing_source_field { index = 0; field = Path } -> true
           | _ -> false)
         diagnostics)
;;

let test_duplicate_indices_are_original () =
  let malformed =
    "[[skills.sources]]\nid = 1\nanchor = \"base-path\"\npath = \"bad\"\naccess = \"read-only\"\n"
  in
  match parse_text (configured (malformed ^ source ~id:"same" "" ^ source ~id:"same" "")) with
  | Ok _ -> fail "duplicate source IDs were accepted"
  | Error diagnostics ->
    check bool
      "original row indices"
      true
      (List.exists
         (function
           | Duplicate_source_id { first_index = 1; duplicate_index = 2; _ } -> true
           | _ -> false)
         diagnostics)
;;

let test_invalid_anchor_inputs_are_visible () =
  let config = parse_exn (configured (source "")) in
  match config.sources with
  | [ source ] ->
    (match resolve ~base_path:"relative" ~user_home:None source with
     | { resolution = Anchor_invalid { anchor = Base_path; rejection = Relative_anchor }; _ } -> ()
     | _ -> fail "relative base path was reported as resolved");
    (match resolve ~base_path:"" ~user_home:None source with
     | { resolution = Anchor_invalid { anchor = Base_path; rejection = Empty_anchor }; _ } -> ()
     | _ -> fail "empty base path was reported as resolved")
  | _ -> fail "expected one source"
;;

let rec repo_root_from directory =
  let candidate = Filename.concat directory "dune-project" in
  if Sys.file_exists candidate
  then directory
  else
    let parent = Filename.dirname directory in
    if String.equal parent directory
    then fail "could not locate repository root"
    else repo_root_from parent
;;

let test_seed_declares_sources () =
  let root = repo_root_from (Sys.getcwd ()) in
  let path = Filename.concat root "config/runtime.toml" in
  let channel = open_in_bin path in
  let text =
    Fun.protect
      ~finally:(fun () -> close_in_noerr channel)
      (fun () -> really_input_string channel (in_channel_length channel))
  in
  let config = parse_exn text in
  (match config.resource_read_max_bytes with
   | Some value ->
     check int
       "seed resource read bound"
       skill_file_max_bytes
       (resource_read_max_bytes_to_int value)
   | None -> fail "seed omitted the resource read bound");
  let projected =
    List.map
      (fun source ->
         String.concat
           "|"
           [ source_id_to_string source.id
           ; anchor_to_string source.anchor
           ; source.configured_path
           ; access_to_string source.access
           ])
      config.sources
  in
  check
    (list string)
    "seed order and values"
    [ "project-masc|base-path|.masc/skills|read-write"
    ; "project-agents|base-path|.agents/skills|read-write"
    ; "user-masc|user-home|.masc/skills|read-write"
    ; "user-agents|user-home|.agents/skills|read-write"
    ]
    projected
;;

let test_projection_names_policy () =
  match to_yojson (parse_exn ordered_sources) with
  | `Assoc fields ->
    (match List.assoc_opt "resource_read_max_bytes" fields with
     | Some (`Int value) -> check int "resource read bound" skill_file_max_bytes value
     | _ -> fail "resource read bound projection was not an integer")
  | _ -> fail "Skill source projection was not an object"
;;

let available_list_testable =
  testable
    (fun formatter value -> Format.pp_print_string formatter (available_list_to_string value))
    ( = )
;;

(* The key sits directly under [skills], above the first source table. *)
let with_available_list line = "[skills]\n" ^ line ^ source ""

let test_available_list_values () =
  check
    available_list_testable
    "no [skills] table lists names"
    Names
    (parse_exn "[runtime]\ndefault = \"provider.model\"\n").available_list;
  check
    available_list_testable
    "absent key lists names"
    Names
    (parse_exn (with_available_list "")).available_list;
  check
    available_list_testable
    "names"
    Names
    (parse_exn (with_available_list "available-list = \"names\"\n")).available_list;
  check
    available_list_testable
    "names-and-descriptions"
    Names_and_descriptions
    (parse_exn (with_available_list "available-list = \"names-and-descriptions\"\n"))
      .available_list
;;

let test_available_list_rejections () =
  expect_error
    (with_available_list "available-list = \"name\"\n")
    (function
      | Unsupported_available_list "name" -> true
      | _ -> false);
  expect_error
    (with_available_list "available-list = true\n")
    (function
      | Invalid_available_list_type Boolean -> true
      | _ -> false);
  expect_error
    (with_available_list "available_list = \"names\"\n")
    (function
      | Unexpected_skill_field "available_list" -> true
      | _ -> false);
  (* Below a [[skills.sources]] line TOML reads the key as that source's field. *)
  expect_error
    (configured (source "available-list = \"names\"\n"))
    (function
      | Unexpected_source_field { index = 0; field = "available-list" } -> true
      | _ -> false);
  check
    string
    "the refusal names the values to write"
    "skills.available-list is unsupported: \"name\" (use \"names\" or \"names-and-descriptions\")"
    (diagnostic_to_string (Unsupported_available_list "name"))
;;

let projected_available_list text =
  match to_yojson (parse_exn text) with
  | `Assoc fields ->
    (match List.assoc_opt "available_list" fields with
     | Some (`String value) -> value
     | _ -> fail "available_list projection was not a string")
  | _ -> fail "Skill source projection was not an object"
;;

(* The projection feeds the config revision. A value missing from it would
   leave a changed setting at the same revision, and the publish would say
   Unchanged. *)
let test_projection_available_list () =
  check
    string
    "names"
    "names"
    (projected_available_list (with_available_list "available-list = \"names\"\n"));
  check
    string
    "names-and-descriptions"
    "names-and-descriptions"
    (projected_available_list
       (with_available_list "available-list = \"names-and-descriptions\"\n"))
;;

let () =
  run
    "skill_source_config"
    [ ( "config"
      , [ test_case "absent section" `Quick test_absent_section_is_empty
        ; test_case "ordered resolution" `Quick test_order_and_resolution
        ; test_case "duplicates and unknown fields" `Quick
            test_duplicate_and_unexpected_fields
        ; test_case "missing and wrong fields" `Quick test_missing_and_wrong_fields
        ; test_case "resource read max bytes" `Quick
            test_resource_read_max_bytes_contract
        ; test_case "anchor and path rules" `Quick test_anchor_and_path_rules
        ; test_case "top-level contract" `Quick
            test_top_level_contract_and_all_diagnostics
        ; test_case "duplicate indices" `Quick test_duplicate_indices_are_original
        ; test_case "invalid anchor inputs" `Quick test_invalid_anchor_inputs_are_visible
        ; test_case "seed declares sources" `Quick test_seed_declares_sources
        ; test_case "projection names policy" `Quick test_projection_names_policy
        ; test_case "available list values" `Quick test_available_list_values
        ; test_case "available list rejections" `Quick test_available_list_rejections
        ; test_case "projection available list" `Quick test_projection_available_list
        ] )
    ]
;;

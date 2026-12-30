open Agent_core

let document_exn = function
  | Skill_document.Loaded document -> document
  | Skill_document.Unloadable diagnostics ->
    Alcotest.fail
      (String.concat
         "; "
         (List.map Skill_document.diagnostic_to_string diagnostics))
;;

let expect_rejection ~label ~directory_name ~contents expected =
  let outcome = Skill_document.decode ~directory_name contents in
  match outcome with
  | Skill_document.Loaded _ -> Alcotest.fail (label ^ " was admitted")
  | Skill_document.Unloadable diagnostics ->
    Alcotest.(check bool) label true (List.exists expected diagnostics)
;;

let test_official_document () =
  let decoded =
    Skill_document.decode
      ~directory_name:"pdf-processing"
      "---\nname: pdf-processing\ndescription: Process PDF files when requested.\nlicense: Apache-2.0\ncompatibility: Requires pdftotext.\nmetadata:\n  author: example-org\n  version: \"1.0\"\nallowed-tools: Bash(jq:*) Read\n---\n# PDF\n\nUse references/spec.md.\n"
  in
  let document = document_exn decoded in
  Alcotest.(check string) "name" "pdf-processing" document.name;
  Alcotest.(check string)
    "description"
    "Process PDF files when requested."
    document.description;
  Alcotest.(check (list (pair string string)))
    "metadata"
    [ "author", "example-org"; "version", "1.0" ]
    document.metadata;
  Alcotest.(check int) "metadata values" 2 (List.length document.metadata_values);
  Alcotest.(check string)
    "body stays byte-exact"
    "# PDF\n\nUse references/spec.md.\n"
    document.body;
  Alcotest.(check (list string)) "valid document has no diagnostics" []
    (List.map Skill_document.diagnostic_to_string (Skill_document.diagnostics decoded))
;;

let test_body_and_unicode_are_preserved () =
  let crlf =
    Skill_document.decode
      ~directory_name:"crlf-skill"
      "---\r\nname: crlf-skill\r\ndescription: Read CRLF.\r\n---\r\nLine one\r\nLine two\r\n"
    |> document_exn
  in
  Alcotest.(check string) "CRLF body" "Line one\r\nLine two\r\n" crlf.body;
  let korean_description = String.concat "" (List.init 1024 (fun _ -> "가")) in
  let korean =
    Skill_document.decode
      ~directory_name:"리뷰"
      (Printf.sprintf
         "---\nname: 리뷰\ndescription: %s\n---\nBody"
         korean_description)
    |> document_exn
  in
  Alcotest.(check string) "Unicode name" "리뷰" korean.name;
  let nfkc =
    Skill_document.decode
      ~directory_name:"ｐｄｆ"
      "---\nname: ｐｄｆ\ndescription: Normalize an internationalized name.\n---\nBody"
    |> document_exn
  in
  Alcotest.(check string) "NFKC effective name" "pdf" nfkc.name
;;

let test_official_frontmatter_violations_are_rejected () =
  let description = String.concat "" (List.init 1025 (fun _ -> "가")) in
  let cases =
    [ ( "missing name"
      , "directory-name"
      , "---\ndescription: Missing the required name.\n---\nBody"
      , (function Skill_document.Missing_name -> true | _ -> false) )
    ; ( "name-directory mismatch"
      , "directory-name"
      , "---\nname: declared-name\ndescription: The names disagree.\n---\nBody"
      , (function
          | Skill_document.Name_mismatch
              { declared = "declared-name"; directory = "directory-name" } ->
            true
          | _ -> false) )
    ; ( "raw directory name is not trimmed"
      , "alpha "
      , "---\nname: alpha\ndescription: Reject a changed parent name.\n---\nBody"
      , (function
          | Skill_document.Name_mismatch
              { declared = "alpha"; directory = "alpha " } -> true
          | _ -> false) )
    ; ( "combining mark is not alphanumeric"
      , "\xcd\x85"
      , "---\nname: \xcd\x85\ndescription: Reject alphabetic combining marks.\n---\nBody"
      , (function
          | Skill_document.Invalid_name
              { violations; _ } ->
            List.mem Skill_document.Name_has_invalid_character violations
          | _ -> false) )
    ; ( "Unicode whitespace-only description"
      , "unicode-space"
      , "---\nname: unicode-space\ndescription: \xc2\xa0\n---\nBody"
      , (function Skill_document.Missing_description -> true | _ -> false) )
    ; ( "description over 1024 characters"
      , "long-description"
      , Printf.sprintf
          "---\nname: long-description\ndescription: %s\n---\nBody"
          description
      , (function
          | Skill_document.Description_too_long { length = 1025 } -> true
          | _ -> false) )
    ; ( "unknown top-level field"
      , "closed-frontmatter"
      , "---\nname: closed-frontmatter\ndescription: Reject unknown policy.\ndisable-model-invocation: true\n---\nBody"
      , (function
          | Skill_document.Unexpected_frontmatter_field
              "disable-model-invocation" -> true
          | _ -> false) )
    ; ( "non-string metadata"
      , "metadata-type"
      , "---\nname: metadata-type\ndescription: Reject non-string metadata.\nmetadata:\n  version: 2\n---\nBody"
      , (function
          | Skill_document.Invalid_metadata_value { key = "version" } -> true
          | _ -> false) )
    ; ( "duplicate metadata"
      , "metadata-duplicate"
      , "---\nname: metadata-duplicate\ndescription: Reject duplicate metadata.\nmetadata:\n  author: first\n  author: second\n---\nBody"
      , (function
          | Skill_document.Duplicate_metadata_key "author" -> true
          | _ -> false) )
    ; ( "empty compatibility"
      , "empty-compatibility"
      , "---\nname: empty-compatibility\ndescription: Reject empty compatibility.\ncompatibility: \"\"\n---\nBody"
      , (function Skill_document.Compatibility_empty -> true | _ -> false) )
    ; ( "non-string allowed-tools"
      , "tool-hint"
      , "---\nname: tool-hint\ndescription: Reject a non-string tool hint.\nallowed-tools: [Read]\n---\nBody"
      , (function
          | Skill_document.Invalid_field_type
              { field =
                  Skill_document.Standard Skill_document.Allowed_tools_syntax_only
              ; expected = Skill_document.String_value
              } ->
            true
          | _ -> false) )
    ; ( "UTF-8 byte-order mark"
      , "bom-guide"
      , "\xEF\xBB\xBF---\nname: bom-guide\ndescription: Reject the byte-order mark.\n---\nBody"
      , (function Skill_document.Byte_order_mark -> true | _ -> false) )
    ]
  in
  List.iter
    (fun (label, directory_name, contents, expected) ->
       expect_rejection ~label ~directory_name ~contents expected)
    cases
;;

let test_structural_failures_are_rejected () =
  let cases =
    [ ( "malformed YAML"
      , "---\nname: [broken\ndescription: nope\n---\nBody"
      , (function Skill_document.Malformed_yaml _ -> true | _ -> false) )
    ; ( "duplicate description"
      , "---\nname: duplicate\ndescription: first\ndescription: second\n---\nBody"
      , (function
          | Skill_document.Duplicate_field
              (Skill_document.Standard Skill_document.Description) -> true
          | _ -> false) )
    ; ( "unterminated frontmatter"
      , "---\nname: duplicate\ndescription: missing close\nBody"
      , (function Skill_document.Unterminated_frontmatter -> true | _ -> false) )
    ; ( "missing frontmatter"
      , "name: duplicate\ndescription: not frontmatter\nBody"
      , (function Skill_document.Missing_frontmatter -> true | _ -> false) )
    ; ( "frontmatter root is not a mapping"
      , "---\n- name\n- description\n---\nBody"
      , (function Skill_document.Frontmatter_not_mapping -> true | _ -> false) )
    ]
  in
  List.iter
    (fun (label, contents, expected) ->
       expect_rejection ~label ~directory_name:"duplicate" ~contents expected)
    cases
;;

let test_independent_frontmatter_diagnostics_accumulate () =
  match
    Skill_document.decode
      ~directory_name:"missing-fields"
      "---\ncustom: value\n---\nBody"
  with
  | Skill_document.Loaded _ -> Alcotest.fail "invalid frontmatter was admitted"
  | Skill_document.Unloadable diagnostics ->
    Alcotest.(check bool) "missing name" true
      (List.mem Skill_document.Missing_name diagnostics);
    Alcotest.(check bool) "missing description" true
      (List.mem Skill_document.Missing_description diagnostics);
    Alcotest.(check bool) "unexpected field" true
      (List.mem (Skill_document.Unexpected_frontmatter_field "custom") diagnostics)
;;

let test_invalid_name_projection_is_payload_bearing_and_not_duplicated () =
  match
    Skill_document.decode
      ~directory_name:"\xcd\x85"
      "---\nname: \xcd\x85\ndescription: Reject a combining mark.\n---\nBody"
  with
  | Skill_document.Loaded _ -> Alcotest.fail "invalid Unicode name was admitted"
  | Skill_document.Unloadable diagnostics ->
    let invalid_names =
      List.filter_map
        (function
          | Skill_document.Invalid_name _ as diagnostic -> Some diagnostic
          | _ -> None)
        diagnostics
    in
    Alcotest.(check int) "one official invalid-name diagnostic" 1
      (List.length invalid_names);
    (match invalid_names with
     | [ diagnostic ] ->
       let projection = Skill_document.diagnostic_to_yojson diagnostic in
       let open Yojson.Safe.Util in
       Alcotest.(check string) "typed code" "invalid_name"
         (projection |> member "code" |> to_string);
       Alcotest.(check string) "typed invalid name" "\xcd\x85"
         (projection |> member "name" |> to_string);
       Alcotest.check
         (Alcotest.list (Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal))
         "typed violations"
         [ `Assoc [ "kind", `String "name_has_invalid_character" ] ]
         (projection |> member "violations" |> to_list);
       Alcotest.(check bool) "human message remains present" true
         (projection |> member "message" |> to_string |> String.length > 0)
     | _ -> Alcotest.fail "invalid-name diagnostic count changed")
;;

let test_import_fields () =
  let open Skill_document in
  let extensions = [ "manual-only", Boolean_false; "labels", Nonblank_string_list ] in
  let contents extra =
    "---\nname: guide\ndescription: Guide\n" ^ extra ^ "\n---\nRead this.\n"
  in
  let raw = contents "manual-only: false\nlabels: [alpha, beta]" in
  let imported = decode_imported ~extensions raw |> document_exn in
  Alcotest.(check string) "only the instructions" "Read this.\n" imported.body;
  Alcotest.(check (list (pair string string))) "no metadata injection" [] imported.metadata;
  let refused label = function
    | Unloadable (_ :: _) -> ()
    | Loaded _ | Unloadable [] -> Alcotest.fail (label ^ " was admitted")
  in
  refused "bound portable source" (decode ~directory_name:"guide" raw);
  refused "authored source" (decode_authored raw);
  List.iter
    (fun fields -> refused fields (decode_imported ~extensions (contents fields)))
    [ "manual-only: true"
    ; "manual-only: \"false\""
    ; "manual-only: false\nmanual-only: true"
    ; "labels: [item, 1]"
    ; "labels: [item, '   ']"
    ; "labels: {file: item}"
    ; "labels: [item]\nunknown: false"
    ; "labels: [item]\nmetadata: {bad: 2}"
    ];
  refused "invalid declared name"
    (decode_imported ~extensions "---\nname: ../guide\ndescription: Guide\n---\nBody")
;;

let test_authored_name_and_directory_binding () =
  List.iter
    (fun frontmatter ->
      let contents = "---\n" ^ frontmatter ^ "\n---\nKeep this body.\n" in
      let document = Skill_document.decode_authored contents |> document_exn in
      Alcotest.(check string) "authored package name" "reviewed-skill" document.name;
      Alcotest.(check string) "authored body" "Keep this body.\n" document.body;
      let published =
        Skill_document.decode ~directory_name:document.name contents |> document_exn
      in
      Alcotest.(check string) "published name" document.name published.name;
      expect_rejection
        ~label:"publication still binds the directory"
        ~directory_name:"another-skill"
        ~contents
        (function
          | Skill_document.Name_mismatch
              { declared = "reviewed-skill"; directory = "another-skill" } -> true
          | _ -> false))
    [ "name: \"reviewed-skill\"\ndescription: Reuse the reviewed procedure."
    ; "name: reviewed-skill # operator note\ndescription: Reuse the reviewed procedure."
    ; "{name: reviewed-skill, description: Reuse the reviewed procedure.}"
    ]
;;

(* The sentence is what the Skills screens print. *)
let test_a_diagnostic_prints_names_as_written () =
  List.iter
    (fun (declared, directory, expected) ->
      Alcotest.(check string)
        expected
        expected
        (Skill_document.diagnostic_to_string
           (Skill_document.Name_mismatch { declared; directory })))
    [ ( "검토-절차"
      , "노트"
      , {|SKILL.md name "검토-절차" does not match directory "노트"|} )
    ; ( "a\"b\nc"
      , "d\\e"
      , {|SKILL.md name "a\"b\nc" does not match directory "d\\e"|} )
    ]
;;

let test_authored_keeps_document_validation () =
  List.iter
    (fun contents ->
      match Skill_document.decode_authored contents,
            Skill_document.decode ~directory_name:"reviewed-skill" contents with
      | Skill_document.Unloadable authored, Skill_document.Unloadable bound ->
        Alcotest.(check (list string))
          "same typed document diagnostics"
          (List.map Skill_document.diagnostic_to_string bound)
          (List.map Skill_document.diagnostic_to_string authored)
      | _ -> Alcotest.fail "invalid authored document was admitted")
    [ "---\ndescription: Missing name.\n---\nBody"
    ; "---\nname: reviewed-skill\ndescription: Reject unknown field.\nextra: value\n---\nBody"
    ; "---\nname: reviewed-skill\nname: reviewed-skill\ndescription: Reject duplicate field.\n---\nBody"
    ; "---\nname: reviewed-skill\ndescription: [wrong type]\n---\nBody"
    ]
;;

(* Blank means every scalar is Python-style whitespace, or there is none. A
   byte that does not decode is not whitespace, wherever it sits. *)
let test_blank_values () =
  List.iter
    (fun (label, value, expected) ->
       Alcotest.(check bool) label expected (Skill_document.is_blank value))
    [ "empty", "", true
    ; "ASCII whitespace", " \t\r\n\x0b\x0c", true
    ; "file, group, record and unit separators", "\x1c\x1d\x1e\x1f", true
    ; "no-break and ideographic space", "\xc2\xa0\xe3\x80\x80", true
    ; "line separator", "\xe2\x80\xa8", true
    ; "a letter", "a", false
    ; "a letter after whitespace", " \xe3\x80\x80x", false
    ; "a letter before whitespace", "x \t", false
    ; "Hangul", "\xed\x95\x9c", false
    ; "zero width space", "\xe2\x80\x8b", false
    ; "an invalid byte", "\xff", false
    ; "whitespace, then an invalid byte", "  \xff", false
    ; "an invalid byte, then whitespace", "\xff  ", false
    ; "a truncated scalar after whitespace", " \xe3\x80", false
    ; "a space encoded in two bytes", "\xc0\xa0", false
    ; "a space encoded in three bytes", "\xe0\x80\xa0", false
    ; "a surrogate", "\xed\xa0\x80", false
    ; "a lone continuation byte", "\x80", false
    ; "escape, just below the separators", "\x1b", false
    ; "a megabyte of spaces", String.make 1_048_576 ' ', true
    ]
;;

let () =
  Alcotest.run
    "skill_document"
    [ ( "Agent Skills document"
      , [ Alcotest.test_case "official document" `Quick test_official_document
        ; Alcotest.test_case
            "body and Unicode"
            `Quick
            test_body_and_unicode_are_preserved
        ; Alcotest.test_case
            "official frontmatter violations"
            `Quick
            test_official_frontmatter_violations_are_rejected
        ; Alcotest.test_case
            "structural failures"
            `Quick
            test_structural_failures_are_rejected
        ; Alcotest.test_case
            "independent diagnostics accumulate"
            `Quick
            test_independent_frontmatter_diagnostics_accumulate
        ; Alcotest.test_case
            "invalid-name typed projection"
            `Quick
            test_invalid_name_projection_is_payload_bearing_and_not_duplicated
        ; Alcotest.test_case "typed read-only import fields" `Quick test_import_fields
        ; Alcotest.test_case
            "authored name and directory binding"
            `Quick
            test_authored_name_and_directory_binding
        ; Alcotest.test_case
            "authored keeps document validation"
            `Quick
            test_authored_keeps_document_validation
        ; Alcotest.test_case
            "a diagnostic prints names as written"
            `Quick
            test_a_diagnostic_prints_names_as_written
        ; Alcotest.test_case "blank values" `Quick test_blank_values
        ] ) ]
;;

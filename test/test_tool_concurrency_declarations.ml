open Alcotest

let load suffix =
  Tool_definition_toml.load ~name:"fixture_tool"
    ~contents:("name = \"fixture_tool\"\ndescription = \"fixture\"\n" ^ suffix)
;;

let test_absent_declaration_is_unbounded () =
  match load "" with
  | Error message -> fail message
  | Ok loaded ->
    check (option int) "no key means no limit" None loaded.max_concurrency;
    check (option (option int)) "read has no declared limit" (Some None)
      (Tool_concurrency_declarations.declared "tool_read_file");
    check (option (option int)) "missing declaration stays missing" None
      (Tool_concurrency_declarations.declared "not_a_real_tool")
;;

let test_positive_declaration () =
  match load "max_concurrency = 2\n" with
  | Error message -> fail message
  | Ok loaded ->
    check (option int) "positive declaration" (Some 2) loaded.max_concurrency;
    check (option (option int)) "actual Edit declaration" (Some (Some 2))
      (Tool_concurrency_declarations.declared "tool_edit_file")
;;

let test_invalid_declarations_fail_closed () =
  List.iter
    (fun contents ->
       match load contents with
       | Error _ -> ()
       | Ok _ -> fail "invalid max_concurrency was accepted")
    [ "max_concurrency = 0\n"
    ; "max_concurrency = -1\n"
    ; "max_concurrency = \"two\"\n"
    ; "[[params]]\nname = \"value\"\ntype = \"string\"\nmax_concurrency = 2\n"
    ]
;;

let () =
  run "Tool concurrency declarations"
    [ "decoding",
      [ test_case "absent declaration is unbounded" `Quick test_absent_declaration_is_unbounded
      ; test_case "positive declaration" `Quick test_positive_declaration
      ; test_case "invalid declarations fail closed" `Quick test_invalid_declarations_fail_closed
      ]
    ]
;;

(* Which list of [exec] global names a workspace's runtime.toml gives
   ([codex_walks] exec_globals; RFC
   a-walk-runs-on-a-runtime-that-asks-first §4.4 item 7). *)
open Alcotest

let document text =
  match Otoml.Parser.from_string_result text with
  | Ok document -> document
  | Error detail -> failf "the test's TOML does not parse: %s" detail
;;

let build_records text () = Ok (document text)
let build_is_not_read () = Error "this build's file was read"

let recorded ~shipped text =
  match Runtime_toml_codex_walks.parse_exec_globals ~shipped (document text) with
  | Ok names -> names
  | Error errors ->
    failf "not loaded: %s"
      (String.concat "; "
         (List.map
            (fun (error : Runtime_toml_base.parse_error) -> error.path ^ ": " ^ error.message)
            errors))
;;

let refused_at ~shipped text =
  match Runtime_toml_codex_walks.parse_exec_globals ~shipped (document text) with
  | Ok names -> failf "loaded %d names" (List.length names)
  | Error errors -> List.map (fun (error : Runtime_toml_base.parse_error) -> error.path) errors
;;

let test_the_files_list_is_taken_as_written () =
  check (list string) "order and repeats are kept" [ "store"; "ALL_TOOLS"; "store" ]
    (recorded ~shipped:build_is_not_read
       "[codex_walks]\nexec_globals = [\"store\", \"ALL_TOOLS\", \"store\"]\n")
;;

let test_an_empty_list_stays_empty () =
  check (list string) "no name is recorded" []
    (recorded ~shipped:build_is_not_read "[codex_walks]\nexec_globals = []\n")
;;

let test_a_file_without_the_key_takes_this_builds_list () =
  let shipped = build_records "[codex_walks]\nexec_globals = [\"load\"]\n" in
  check (list string) "no table" [ "load" ] (recorded ~shipped "");
  check (list string) "a table with other keys" [ "load" ]
    (recorded ~shipped "[codex_walks]\nhook_timeout_sec = 5\n")
;;

let test_an_entry_that_is_no_name_is_refused_by_its_place () =
  check (list string) "the entries at fault"
    [ "codex_walks.exec_globals[1]"; "codex_walks.exec_globals[2]" ]
    (refused_at ~shipped:build_is_not_read
       "[codex_walks]\nexec_globals = [\"store\", 3, \" \"]\n");
  check (list string) "a value that is no list" [ "codex_walks.exec_globals" ]
    (refused_at ~shipped:build_is_not_read "[codex_walks]\nexec_globals = \"store\"\n")
;;

let test_a_build_that_records_no_list_is_a_load_error () =
  check (list string) "the key is named" [ "codex_walks.exec_globals" ]
    (refused_at ~shipped:(build_records "[codex_walks]\nhook_timeout_sec = 5\n") "");
  check (list string) "a build file that cannot be read" [ "codex_walks.exec_globals" ]
    (refused_at ~shipped:build_is_not_read "")
;;

let test_this_build_records_names () =
  check bool "the runtime.toml of this build records at least one name" true
    (recorded ~shipped:Shipped_runtime_toml.document "" <> [])
;;

let () =
  run "runtime_toml_codex_walks"
    [ ( "exec_globals"
      , [ test_case "the file's list is taken as written" `Quick
            test_the_files_list_is_taken_as_written
        ; test_case "an empty list stays empty" `Quick test_an_empty_list_stays_empty
        ; test_case "a file without the key takes this build's list" `Quick
            test_a_file_without_the_key_takes_this_builds_list
        ; test_case "an entry that is no name is refused by its place" `Quick
            test_an_entry_that_is_no_name_is_refused_by_its_place
        ; test_case "a build that records no list is a load error" `Quick
            test_a_build_that_records_no_list_is_a_load_error
        ; test_case "this build records names" `Quick test_this_build_records_names
        ] )
    ]
;;

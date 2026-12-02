(* The [share] table of runtime.toml names what an account server's members
   may read. Nothing is shared until a list names it, and a mistake in the
   table is an error rather than a smaller selection. *)

open Alcotest
open Masc

let artifact_id = "artifact-0123456789abcdef0123456789abcdef"

let parse text =
  try Otoml.Parser.from_string text with
  | Otoml.Parse_error (_, message) -> failf "fixture did not parse: %s" message

let shared text =
  match Share_config.of_toml (parse text) with
  | Ok config -> config
  | Error message -> failf "the table was refused: %s" message

let check_refused ~what text =
  match Share_config.of_toml (parse text) with
  | Ok _ -> failf "%s: the table was accepted" what
  | Error _ -> ()

let test_nothing_is_shared_until_a_list_names_it () =
  List.iter
    (fun (what, text) ->
      let config = shared text in
      check (list string) (what ^ ": hearths") [] (Share_config.board_hearths config);
      check (list string) (what ^ ": wiki pages") [] (Share_config.wiki_pages config);
      check (list string) (what ^ ": artifacts") [] (Share_config.artifacts config);
      check bool (what ^ ": no hearth is a member") false
        (Share_config.mem_hearth config "ops"))
    [ "an empty file", ""
    ; "another table only", "[board]\nsomething = 1\n"
    ; "an empty share table", "[share]\n"
    ; "empty lists", "[share]\nboard_hearths = []\nwiki_pages = []\nartifacts = []\n"
    ];
  check (list string) "the constant is empty too" []
    (Share_config.board_hearths Share_config.empty)

let test_the_chosen_lists_are_normalised () =
  let config =
    shared
      (Printf.sprintf
         "[share]\n\
          board_hearths = [\" Ops \", \"design\", \"OPS\"]\n\
          wiki_pages = [\"deploy-runbook\", \" deploy-runbook \"]\n\
          artifacts = [\"%s\", \"%s\"]\n"
         artifact_id artifact_id)
  in
  check (list string) "hearths are trimmed, lowercased and distinct"
    [ "ops"; "design" ] (Share_config.board_hearths config);
  check (list string) "wiki slugs are trimmed and distinct" [ "deploy-runbook" ]
    (Share_config.wiki_pages config);
  check (list string) "artifact ids are distinct" [ artifact_id ]
    (Share_config.artifacts config);
  check bool "a hearth is a member whatever its case" true
    (Share_config.mem_hearth config "OPS");
  check bool "an unlisted hearth is not" false (Share_config.mem_hearth config "random");
  check bool "a listed wiki page is a member" true
    (Share_config.mem_wiki_page config "deploy-runbook");
  check bool "an unlisted wiki page is not" false
    (Share_config.mem_wiki_page config "deploy");
  check bool "a name with blanks around it is another name" false
    (Share_config.mem_wiki_page config " deploy-runbook");
  check bool "a listed artifact is a member" true
    (Share_config.mem_artifact config artifact_id);
  check bool "an unlisted artifact is not" false
    (Share_config.mem_artifact config "artifact-ffffffffffffffffffffffffffffffff")

let test_a_mistake_is_an_error_not_a_smaller_selection () =
  List.iter
    (fun (what, text) -> check_refused ~what text)
    [ "an unknown key", "[share]\nwiki_page = [\"a\"]\n"
    ; "a string for a list", "[share]\nboard_hearths = \"ops\"\n"
    ; "a number in a list", "[share]\nboard_hearths = [1]\n"
    ; "an empty hearth", "[share]\nboard_hearths = [\"ops\", \" \"]\n"
    ; "an empty wiki slug", "[share]\nwiki_pages = [\"\"]\n"
    ; "a wiki slug with a slash", "[share]\nwiki_pages = [\"runbooks/deploy\"]\n"
    ; "an uppercase wiki slug", "[share]\nwiki_pages = [\"Deploy\"]\n"
    ; "a wiki slug of the wiki's own file", "[share]\nwiki_pages = [\"index\"]\n"
    ; "a wiki slug of the search route", "[share]\nwiki_pages = [\"search\"]\n"
    ; "an artifact id of the wrong shape", "[share]\nartifacts = [\"artifact-1\"]\n"
    ; "an uppercase artifact id"
    , "[share]\nartifacts = [\"artifact-0123456789ABCDEF0123456789ABCDEF\"]\n"
    ; "a share that is not a table", "share = 3\n"
    ]

let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path
    end
    else Sys.remove path

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)

let rec mkdir_p dir =
  if not (Sys.file_exists dir) then begin
    mkdir_p (Filename.dirname dir);
    Unix.mkdir dir 0o755
  end

let write_runtime_toml ~base_path text =
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)

let test_load_reads_the_runtime_toml_of_the_base_path () =
  with_temp_dir "share-config" @@ fun base_path ->
  (match Share_config.load ~base_path with
   | Ok config ->
     check (list string) "a missing file shares nothing" []
       (Share_config.board_hearths config)
   | Error message -> failf "a missing file was refused: %s" message);
  write_runtime_toml ~base_path "[share]\nboard_hearths = [\"ops\"]\n";
  (match Share_config.load ~base_path with
   | Ok config ->
     check (list string) "the file's list is read" [ "ops" ]
       (Share_config.board_hearths config)
   | Error message -> failf "a valid file was refused: %s" message);
  write_runtime_toml ~base_path "[share\nboard_hearths = [\"ops\"]\n";
  check bool "a file that does not parse is an error" true
    (Result.is_error (Share_config.load ~base_path));
  write_runtime_toml ~base_path "[share]\nboard_hearth = [\"ops\"]\n";
  check bool "a mistake in the table is an error" true
    (Result.is_error (Share_config.load ~base_path))

(* [Otoml.Parser.from_file] documents Parse_error and Sys_error only. A table
   or a key written twice raises Duplicate_key. An integer past the range, and
   a table nested under a name that is also an array of tables, raise Failure.
   Each must come back as an error, or the shared routes and the preview answer
   500 instead of saying the table is unreadable. *)
let test_a_table_that_otoml_refuses_with_another_exception_is_an_error () =
  with_temp_dir "share-config" @@ fun base_path ->
  let refused what text =
    write_runtime_toml ~base_path text;
    check bool what true (Result.is_error (Share_config.load ~base_path))
  in
  refused
    "a table written twice"
    "[share]\nboard_hearths = [\"ops\"]\n[share]\nwiki_pages = [\"runbook\"]\n";
  refused
    "a key written twice"
    "[share]\nboard_hearths = [\"ops\"]\nboard_hearths = [\"dev\"]\n";
  refused "an integer past the range" "[share]\nboard_hearths = [99999999999999999999999]\n";
  refused
    "a table nested under a name that is also an array of tables"
    "[share.x]\na = 1\n[[share]]\nb = 2\n"

(* [cached] keeps the first result, an error too, so a table written twice is
   read once and stays an error for the process even after the file is fixed.
   Before [load] caught Duplicate_key, [cached] raised and kept nothing, so
   every request read the file again and answered 500. *)
let test_an_unreadable_table_is_held_like_a_readable_one () =
  with_temp_dir "share-config" @@ fun base_path ->
  write_runtime_toml ~base_path "[share]\n[share]\n";
  let is_error () = Result.is_error (Share_config.cached ~base_path) in
  check bool "the first read is an error" true (is_error ());
  write_runtime_toml ~base_path "[share]\nboard_hearths = [\"ops\"]\n";
  check bool "a fixed file does not change what the process holds" true (is_error ());
  match Share_config.active ~base_path with
  | Some (Error _) -> ()
  | Some (Ok _) -> fail "the held table is not the error"
  | None -> fail "cached read nothing"

let test_two_tables_are_equal_when_they_choose_the_same_names () =
  let table = shared in
  let base = table "[share]\nboard_hearths = [\"ops\", \"dev\"]\nwiki_pages = [\"runbook\"]\n" in
  check bool "the same names, another order and spelling" true
    (Share_config.equal base
       (table "[share]\nboard_hearths = [\"dev\", \" OPS \"]\nwiki_pages = [\"runbook\"]\n"));
  check bool "a hearth more" false
    (Share_config.equal base
       (table "[share]\nboard_hearths = [\"ops\", \"dev\", \"qa\"]\nwiki_pages = [\"runbook\"]\n"));
  check bool "a page less" false
    (Share_config.equal base (table "[share]\nboard_hearths = [\"ops\", \"dev\"]\n"));
  check bool "another artifact" false
    (Share_config.equal
       (table (Printf.sprintf "[share]\nartifacts = [\"%s\"]\n" artifact_id))
       (table "[share]\nartifacts = [\"artifact-ffffffffffffffffffffffffffffffff\"]\n"));
  check bool "no table is the empty table" true
    (Share_config.equal Share_config.empty (table ""))

let test_active_is_what_cached_read_and_never_reads () =
  with_temp_dir "share-config" @@ fun base_path ->
  check bool "nothing is held before a read" true
    (Option.is_none (Share_config.active ~base_path));
  write_runtime_toml ~base_path "[share]\nboard_hearths = [\"ops\"]\n";
  check bool "a file that nobody asked for is not held" true
    (Option.is_none (Share_config.active ~base_path));
  ignore (Share_config.cached ~base_path : (Share_config.t, string) result);
  let held () =
    match Share_config.active ~base_path with
    | Some (Ok config) -> config
    | Some (Error message) -> failf "the held table is an error: %s" message
    | None -> fail "cached read nothing"
  in
  check (list string) "the table cached read" [ "ops" ]
    (Share_config.board_hearths (held ()));
  write_runtime_toml ~base_path "[share]\nboard_hearths = [\"dev\"]\n";
  check (list string) "an edit of the file does not change it" [ "ops" ]
    (Share_config.board_hearths (held ()));
  match Share_config.load ~base_path with
  | Ok on_disk ->
    check bool "and the file differs from it now" false
      (Share_config.equal on_disk (held ()))
  | Error message -> failf "the edited file was refused: %s" message

let () =
  run "share_config"
    [ ( "share"
      , [ test_case "nothing is shared until a list names it" `Quick
            test_nothing_is_shared_until_a_list_names_it
        ; test_case "the chosen lists are normalised" `Quick
            test_the_chosen_lists_are_normalised
        ; test_case "a mistake is an error, not a smaller selection" `Quick
            test_a_mistake_is_an_error_not_a_smaller_selection
        ; test_case "load reads the runtime.toml of the base path" `Quick
            test_load_reads_the_runtime_toml_of_the_base_path
        ; test_case "a table that otoml refuses with another exception is an error" `Quick
            test_a_table_that_otoml_refuses_with_another_exception_is_an_error
        ; test_case "an unreadable table is held like a readable one" `Quick
            test_an_unreadable_table_is_held_like_a_readable_one
        ; test_case "tables that choose the same names are equal" `Quick
            test_two_tables_are_equal_when_they_choose_the_same_names
        ; test_case "active is what cached read and never reads" `Quick
            test_active_is_what_cached_read_and_never_reads
        ] )
    ]

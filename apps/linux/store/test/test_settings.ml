module Settings = Masc_desktop_store.Settings

let env pairs name = List.assoc_opt name pairs

let problem =
  Alcotest.testable
    (fun ppf -> function
      | Settings.No_server -> Format.pp_print_string ppf "No_server"
      | Bad_server text -> Format.fprintf ppf "Bad_server %S" text
      | No_token server -> Format.fprintf ppf "No_token %s" (Uri.to_string server)
      | Unreadable message -> Format.fprintf ppf "Unreadable %S" message)
    (fun a b ->
      match (a, b) with
      | Settings.No_token a, Settings.No_token b -> Uri.equal a b
      | (No_server | Bad_server _ | No_token _ | Unreadable _), _ -> a = b)

let loaded ?(getenv = env []) folder =
  Result.map (fun (t : Settings.t) -> (Uri.to_string t.server, t.token)) (Settings.load ~getenv folder)

let config_folder () =
  let folder pairs = Settings.config_folder ~getenv:(env pairs) in
  Alcotest.(check (result string string)) "XDG" (Ok "/x/masc-desktop") (folder [ ("XDG_CONFIG_HOME", "/x"); ("HOME", "/h") ]);
  Alcotest.(check (result string string)) "a relative XDG is ignored" (Ok "/h/.config/masc-desktop")
    (folder [ ("XDG_CONFIG_HOME", "x"); ("HOME", "/h") ]);
  Alcotest.(check bool) "neither" true (Result.is_error (folder []));
  Alcotest.(check (result string string)) "records under XDG state" (Ok "/s/masc-desktop/operations")
    (Settings.state_folder ~getenv:(env [ ("XDG_STATE_HOME", "/s"); ("HOME", "/h") ]));
  Alcotest.(check (result string string)) "records under HOME" (Ok "/h/.local/state/masc-desktop/operations")
    (Settings.state_folder ~getenv:(env [ ("HOME", "/h") ]))

let save_and_load () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  Alcotest.(check (result (pair string string) problem)) "nothing yet" (Error No_server) (loaded folder);
  let server = Uri.of_string "https://masc.example:8935/base/" in
  (match Settings.save folder { server; token = "t-1" } with Ok () -> () | Error message -> Alcotest.fail message);
  Alcotest.(check (result (pair string string) problem)) "both" (Ok ("https://masc.example:8935/base/", "t-1")) (loaded folder);
  Alcotest.(check (result (pair string string) problem)) "MASC_TOKEN over the file"
    (Ok ("https://masc.example:8935/base/", "env-token"))
    (loaded ~getenv:(env [ ("MASC_TOKEN", " env-token ") ]) folder);
  Alcotest.(check (result (pair string string) problem)) "a blank MASC_TOKEN is not one"
    (Ok ("https://masc.example:8935/base/", "t-1"))
    (loaded ~getenv:(env [ ("MASC_TOKEN", "  ") ]) folder);
  let app = Filename.concat base "app" in
  Alcotest.(check int) "connection 0600" 0o600 (Scratch_folder.mode (Filename.concat app Settings.connection_file));
  Alcotest.(check int) "folder 0700" 0o700 (Scratch_folder.mode app)

let problems () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let app = Filename.concat base "app" in
  let write contents =
    Out_channel.with_open_bin (Filename.concat app Settings.connection_file) (fun out -> output_string out contents)
  in
  let check = Alcotest.(check (result (pair string string) problem)) in
  let unreadable name =
    Alcotest.(check bool) name true
      (match loaded folder with
       | Error (Unreadable _) -> true
       | Ok _ | Error (No_server | Bad_server _ | No_token _) -> false)
  in
  Unix.mkdir app 0o700;
  write {|{"server":"ftp://x/","token":"t-1"}|};
  check "not http" (Error (Bad_server "ftp://x/")) (loaded folder);
  write {|{"server":" ","token":"t-1"}|};
  check "a blank address" (Error No_server) (loaded folder);
  write {|{"token":" ","server":"http://127.0.0.1:8935/"}|};
  check "a blank token, with the saved address" (Error (No_token (Uri.of_string "http://127.0.0.1:8935/")))
    (loaded folder);
  write "";
  unreadable "an empty file";
  write {|{"server":"http://127.0.0.1:8935/","token":"t-1","agent":"x"}|};
  unreadable "a key besides the two";
  write {|{"server":"http://127.0.0.1:8935/"}|};
  unreadable "no token key"

(* A folder the group or others can enter is not used for the token. *)
let shared_folder () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let app = Filename.concat base "app" in
  Unix.mkdir app 0o700;
  Unix.chmod app 0o750;
  (match Settings.save folder { server = Uri.of_string "http://127.0.0.1:8935/"; token = "t-1" } with
   | Ok () -> Alcotest.fail "saved into a folder others can enter"
   | Error _ -> ());
  Alcotest.(check bool) "no connection written" false (Sys.file_exists (Filename.concat app Settings.connection_file));
  Alcotest.(check int) "the folder is left as it was" 0o750 (Scratch_folder.mode app)

let saved_as_a_pair () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let app = Filename.concat base "app" in
  let check = Alcotest.(check (result (pair string string) problem)) in
  let save address token = Settings.save folder { server = Uri.of_string address; token } in
  let first = "http://127.0.0.1:8935/" and next = "http://127.0.0.1:8936/" in
  (match save first "t-1" with Ok () -> () | Error message -> Alcotest.fail message);
  Unix.chmod app 0o750;
  Alcotest.(check bool) "a refused save" true (Result.is_error (save next "t-2"));
  Unix.chmod app 0o700;
  check "a refused save leaves the saved pair" (Ok (first, "t-1")) (loaded folder);
  (match save next "t-2" with Ok () -> () | Error message -> Alcotest.fail message);
  check "the new pair takes effect together" (Ok (next, "t-2")) (loaded folder);
  Alcotest.(check (list string)) "one file, no temporary" [ Settings.connection_file ]
    (List.sort String.compare (Array.to_list (Sys.readdir app)))

let simultaneous_saves () =
  Scratch_folder.with_folder @@ fun _ _ folder ->
  let save token address () =
    let connection : Settings.t = { server = Uri.of_string address; token } in
    match Settings.save folder connection with Ok () -> () | Error message -> Alcotest.fail message
  in
  let a = "http://127.0.0.1:8935/" and b = "http://127.0.0.1:8936/" in
  Eio.Fiber.both (save "t-1" a) (save "t-2" b);
  Alcotest.(check bool) "final file contains one whole saved connection" true
    (List.mem (loaded folder) [ Ok (a, "t-1"); Ok (b, "t-2") ])

let () =
  Alcotest.run "settings"
    [
      ( "settings",
        [
          Alcotest.test_case "config folder" `Quick config_folder;
          Alcotest.test_case "save and load" `Quick save_and_load;
          Alcotest.test_case "problems" `Quick problems;
          Alcotest.test_case "shared folder" `Quick shared_folder;
          Alcotest.test_case "saved as a pair" `Quick saved_as_a_pair;
          Alcotest.test_case "simultaneous saves retain one whole pair" `Quick simultaneous_saves;
        ] );
    ]

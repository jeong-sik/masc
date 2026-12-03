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
  let write name contents =
    Out_channel.with_open_bin (Filename.concat (Filename.concat base "app") name) (fun out -> output_string out contents)
  in
  Unix.mkdir (Filename.concat base "app") 0o700;
  write Settings.server_file "ftp://x/\n";
  Alcotest.(check (result (pair string string) problem)) "not http" (Error (Bad_server "ftp://x/")) (loaded folder);
  write Settings.server_file "http://127.0.0.1:8935/\n";
  let saved = Uri.of_string "http://127.0.0.1:8935/" in
  Alcotest.(check (result (pair string string) problem)) "no token, with the saved address" (Error (No_token saved))
    (loaded folder);
  write Settings.token_file "\n";
  Alcotest.(check (result (pair string string) problem)) "a blank token" (Error (No_token saved)) (loaded folder)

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

let switch_is_paired () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let app = Filename.concat base "app" in
  let write name contents =
    Out_channel.with_open_bin (Filename.concat app name) (fun out -> output_string out contents)
  in
  let first_url = "http://127.0.0.1:8935/" in
  let next_url = "http://127.0.0.1:8936/" in
  let next : Settings.t = { server = Uri.of_string next_url; token = "t-2" } in
  Unix.mkdir app 0o700;
  write Settings.server_file (first_url ^ "\n");
  write Settings.token_file "t-1\n";
  let check = Alcotest.(check (result (pair string string) problem)) in
  check "legacy pair loads" (Ok (first_url, "t-1")) (loaded folder);
  Unix.mkdir (Filename.concat app (Settings.connection_file ^ ".tmp")) 0o700;
  Alcotest.(check bool) "failed replacement" true (Result.is_error (Settings.save folder next));
  check "failed replacement leaves the complete legacy pair" (Ok (first_url, "t-1")) (loaded folder);
  Unix.rmdir (Filename.concat app (Settings.connection_file ^ ".tmp"));
  (match Settings.save folder next with Ok () -> () | Error message -> Alcotest.fail message);
  check "new pair takes effect together" (Ok (next_url, "t-2")) (loaded folder);
  Alcotest.(check bool) "legacy files remain" true
    (List.for_all (fun name -> Sys.file_exists (Filename.concat app name)) [ Settings.server_file; Settings.token_file ]);
  write Settings.connection_file "";
  Alcotest.(check bool) "damaged new settings do not revive legacy credentials" true
    (match loaded folder with Error (Unreadable _) -> true | _ -> false)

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
          Alcotest.test_case "switch preserves the address and token pair" `Quick switch_is_paired;
          Alcotest.test_case "simultaneous saves retain one whole pair" `Quick simultaneous_saves;
        ] );
    ]

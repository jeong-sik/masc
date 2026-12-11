(** The saved Add-on subscriptions, read for a screen that lists every Keeper
    ([Query.keeperAddonSubscriptions]).

    The subscription file is a real file under a temp base path, and the cases
    run the GraphQL operation, so the caller's Keeper read right and the
    answer's shape are the ones a dashboard gets. *)

(* Not words, so they cannot be a live Keeper's name
   (test/fixtures/concrete-keeper-identities.txt). *)
let first_keeper = "acme-daycare"
let second_keeper = "acme-nursery"

let rec remove_tree path =
  if Sys.is_directory path
  then (
    Array.iter (fun entry -> remove_tree (Filename.concat path entry)) (Sys.readdir path);
    Sys.rmdir path)
  else Sys.remove path

let rec ensure_dir path =
  if not (Sys.file_exists path) then (
    ensure_dir (Filename.dirname path);
    try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())

let write_file path contents =
  ensure_dir (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc contents)

let row ?wake ~keeper ~installation () =
  String.concat "\n"
    ([ "[[subscriptions]]"
     ; Printf.sprintf "keeper_name = %S" keeper
     ; "run_id = \"default\""
     ; Printf.sprintf "installation_id = %S" installation
     ; "output_id = \"changes\""
     ]
     @ (match wake with
        | None -> []
        | Some wake -> [ Printf.sprintf "wake = %b" wake ])
     @ [ "" ])

(* The second Keeper's row sits between the first Keeper's two, so "the file's
   order" is not the order of any one field. *)
let three_rows =
  String.concat "\n"
    [ row ~keeper:first_keeper ~installation:"documents" ~wake:true ()
    ; row ~keeper:second_keeper ~installation:"browser" ()
    ; row ~keeper:first_keeper ~installation:"analysis" ~wake:false ()
    ]

let check_lines = Alcotest.(check (list string))

(* One line per row: "keeper installation/run/output wake". *)
let all_three =
  [ "acme-daycare documents/default/changes true"
  ; "acme-nursery browser/default/changes false"
  ; "acme-daycare analysis/default/changes false"
  ]

let reads_every_keeper (_ : string) = true
let reads_only_first keeper = String.equal keeper first_keeper

let field_query =
  "{ keeperAddonSubscriptions { keeperName installationId runId outputId wake } }"

(* The operation as an operator's dashboard sends it. The configuration folder
   is pinned inside the temp base path, as test_lane_addon_subscription pins
   it, so the file a case writes is the file the read resolves. *)
let with_field f =
  let base_path = Filename.temp_dir "masc-addon-subscriptions-" "" in
  let config_dir = Filename.concat base_path ".masc/config" in
  let previous = Sys.getenv_opt "MASC_CONFIG_DIR" in
  Unix.putenv "MASC_CONFIG_DIR" config_dir;
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "MASC_CONFIG_DIR" (Option.value previous ~default:"");
      try remove_tree base_path with Sys_error _ -> ())
    (fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let config = Masc.Workspace.default_config base_path in
      ignore (Masc.Workspace.init config ~agent_name:None);
      let ask ?reads_keeper () =
        let response =
          Masc.Graphql_api.handle_query ~config
            ~caller:(Masc_test_deps.operator_caller ())
            ?reads_keeper ~query:field_query ()
        in
        Alcotest.(check bool) "HTTP 200" true (response.status = `OK);
        Yojson.Safe.from_string response.body
      in
      f ~file:(Filename.concat config_dir "lane-subscriptions.toml") ~ask)

let error_count json =
  match Yojson.Safe.Util.member "errors" json with
  | `List errors -> List.length errors
  | _ -> 0

let field_lines json =
  Alcotest.(check int) "the read raised no error" 0 (error_count json);
  let open Yojson.Safe.Util in
  json |> member "data" |> member "keeperAddonSubscriptions" |> to_list
  |> List.map (fun s ->
    Printf.sprintf "%s %s/%s/%s %b"
      (s |> member "keeperName" |> to_string)
      (s |> member "installationId" |> to_string)
      (s |> member "runId" |> to_string)
      (s |> member "outputId" |> to_string)
      (s |> member "wake" |> to_bool))

(* One error, and no rows a screen could draw as "subscribes to nothing". *)
let refused json =
  error_count json = 1
  &&
  match Yojson.Safe.Util.member "data" json with
  | `Null -> true
  | _ -> false

let test_field_answers_only_the_keepers_the_caller_may_read () =
  with_field @@ fun ~file ~ask ->
  check_lines "no file is no subscription, and no error" []
    (field_lines (ask ~reads_keeper:reads_every_keeper ()));
  write_file file three_rows;
  check_lines
    "a caller who may read both gets every row in the file's order, with an \
     omitted wake read as false"
    all_three
    (field_lines (ask ~reads_keeper:reads_every_keeper ()));
  check_lines "a caller who may read one gets no row of the other"
    [ "acme-daycare documents/default/changes true"
    ; "acme-daycare analysis/default/changes false"
    ]
    (field_lines (ask ~reads_keeper:reads_only_first ()))

let test_field_fails_without_a_judge_and_for_a_file_that_does_not_read () =
  with_field @@ fun ~file ~ask ->
  write_file file three_rows;
  Alcotest.(check bool) "no judge: an error, and no rows" true (refused (ask ()));
  write_file file "subscriptions = \"all\"\n";
  Alcotest.(check bool) "a file that is not subscriptions: an error, and no rows" true
    (refused (ask ~reads_keeper:reads_every_keeper ()))

let () =
  Alcotest.run "keeper_addon_subscriptions"
    [ ( "field",
        [ Alcotest.test_case "answers only the Keepers the caller may read" `Quick
            test_field_answers_only_the_keepers_the_caller_may_read;
          Alcotest.test_case "fails without a judge and for a file that does not read"
            `Quick test_field_fails_without_a_judge_and_for_a_file_that_does_not_read;
        ] );
    ]

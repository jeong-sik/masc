(** Which outside services each Keeper is attached to, read for several
    Keepers at once ([Query.keeperIdentityConnections]).

    The catalogs and the switch list are real files under a temp base path.
    The providers are the ones this build declares, so "atlassian" here is
    the declaration every install ships with.

    The store cases call the read. The field cases run the GraphQL operation,
    so the caller's Keeper read right and the answer's shape are the ones a
    dashboard gets. *)

module Connections = Masc.Graphql_keeper_identity_connections
module Switch = Masc.Keeper_identity_switch

(* Not a word, so it cannot be a live Keeper's name
   (test/fixtures/concrete-keeper-identities.txt). *)
let attached_keeper = "acme-daycare"
let bare_keeper = "acme-nursery"
let provider_id = "atlassian"

let temp_bases = ref []

let rec remove_tree path =
  if Sys.is_directory path
  then (
    Array.iter (fun entry -> remove_tree (Filename.concat path entry)) (Sys.readdir path);
    Sys.rmdir path)
  else Sys.remove path

(* Every base path is removed when the run ends. *)
let () =
  at_exit (fun () ->
    List.iter (fun path -> try remove_tree path with Sys_error _ -> ()) !temp_bases)

let temp_base () =
  let path = Filename.temp_dir "masc-identity-connections-" "" in
  temp_bases := path :: !temp_bases;
  path

let rec ensure_dir path =
  if not (Sys.file_exists path) then (
    ensure_dir (Filename.dirname path);
    try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())

let write_file path contents =
  ensure_dir (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc contents)

let catalog_file ?(account = Keeper_oauth_account.default) ?(provider_id = provider_id) ~base_path
    ~keeper_name () =
  Masc.Keeper_identity_tools.catalog_path ~account ~base_path ~keeper_name ~provider_id

let work () =
  match Keeper_oauth_account.of_string "work" with
  | Ok account -> account
  | Error problem -> Alcotest.failf "work is not an account name: %s" problem

let readable_catalog =
  {|{"provider_id":"atlassian","provider_label":"Atlassian","discovered_at":1786000000.0,"tools":[]}|}

let read ~base_path keepers =
  match Connections.read ~base_path ~keepers with
  | Ok rows -> rows
  | Error message -> Alcotest.failf "the fleet read failed: %s" message

let state_text = function
  | Connections.On -> "on"
  | Connections.Off -> "off"
  | Connections.Unreadable _ -> "unreadable"

(* One line per Keeper: "name: provider(label)=state, ...". *)
let lines rows =
  List.map
    (fun (row : Connections.keeper_connections) ->
      Printf.sprintf "%s: %s" row.keeper
        (String.concat ", "
           (List.map
              (fun (c : Connections.connection) ->
                Printf.sprintf "%s(%s)=%s" c.provider_id c.provider_label
                  (state_text c.state))
              row.connections)))
    rows

let check_lines = Alcotest.(check (list string))

let throw_switch ~base_path ~enabled =
  match
    Switch.set
      (Masc.Workspace.default_config base_path)
      ~actor:"connections-test" ~keeper_name:attached_keeper ~provider_id ~enabled
  with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not set the switch: %s" message

let test_each_keeper_reads_its_own_attachments_and_switch () =
  let base_path = temp_base () in
  write_file (catalog_file ~base_path ~keeper_name:attached_keeper ()) readable_catalog;
  check_lines "attached reads on, and a Keeper with no catalog has an empty row"
    [ "acme-daycare: atlassian(Atlassian)=on"; "acme-nursery: " ]
    (lines (read ~base_path [ attached_keeper; bare_keeper ]));
  throw_switch ~base_path ~enabled:false;
  check_lines "a thrown switch reads off for that Keeper"
    [ "acme-daycare: atlassian(Atlassian)=off" ]
    (lines (read ~base_path [ attached_keeper ]));
  throw_switch ~base_path ~enabled:true;
  check_lines "a cleared switch reads on again"
    [ "acme-daycare: atlassian(Atlassian)=on" ]
    (lines (read ~base_path [ attached_keeper ]))

let test_a_catalog_that_does_not_read_is_not_on () =
  let base_path = temp_base () in
  write_file (catalog_file ~base_path ~keeper_name:attached_keeper ()) "not json";
  check_lines "the row says unreadable"
    [ "acme-daycare: atlassian(Atlassian)=unreadable" ]
    (lines (read ~base_path [ attached_keeper ]))

let test_a_switch_list_that_does_not_read_is_not_on () =
  let base_path = temp_base () in
  write_file (catalog_file ~base_path ~keeper_name:attached_keeper ()) readable_catalog;
  write_file (Switch.path ~base_path) "not json";
  check_lines "an attached row is unreadable, never on"
    [ "acme-daycare: atlassian(Atlassian)=unreadable" ]
    (lines (read ~base_path [ attached_keeper ]))

let test_a_catalog_of_an_undeclared_provider_is_not_an_attachment () =
  let base_path = temp_base () in
  write_file
    (catalog_file ~provider_id:"no-such-provider" ~base_path
       ~keeper_name:attached_keeper ())
    readable_catalog;
  check_lines "nothing is listed for it" [ "acme-daycare: " ]
    (lines (read ~base_path [ attached_keeper ]))

let test_a_name_asked_twice_has_one_row () =
  let base_path = temp_base () in
  write_file (catalog_file ~base_path ~keeper_name:attached_keeper ()) readable_catalog;
  check_lines "one row, where the name was first asked"
    [ "acme-daycare: atlassian(Atlassian)=on"; "acme-nursery: " ]
    (lines (read ~base_path [ attached_keeper; bare_keeper; attached_keeper ]))

(* A turn offers every account's tools, so a service attached only under
   another account is attached. *)
let test_a_service_attached_under_another_account_is_on () =
  let base_path = temp_base () in
  write_file
    (catalog_file ~account:(work ()) ~base_path ~keeper_name:attached_keeper ())
    readable_catalog;
  check_lines "the row lists it"
    [ "acme-daycare: atlassian(Atlassian)=on" ]
    (lines (read ~base_path [ attached_keeper ]))

let test_another_accounts_unreadable_catalog_is_not_on () =
  let base_path = temp_base () in
  write_file (catalog_file ~base_path ~keeper_name:attached_keeper ()) readable_catalog;
  write_file
    (catalog_file ~account:(work ()) ~base_path ~keeper_name:attached_keeper ())
    "not json";
  check_lines "the row says unreadable"
    [ "acme-daycare: atlassian(Atlassian)=unreadable" ]
    (lines (read ~base_path [ attached_keeper ]))

(* A file sits where the other Keeper's catalog directory would be. *)
let block_catalog_directory ~base_path ~keeper_name =
  write_file
    (Filename.dirname (catalog_file ~base_path ~keeper_name ()))
    "a file, not a directory"

let unlistable_nursery =
  "identity catalogs of acme-nursery cannot be listed: not a directory"

let test_a_catalog_directory_that_cannot_be_listed_fails_the_read () =
  let base_path = temp_base () in
  write_file (catalog_file ~base_path ~keeper_name:attached_keeper ()) readable_catalog;
  block_catalog_directory ~base_path ~keeper_name:bare_keeper;
  match Connections.read ~base_path ~keepers:[ attached_keeper; bare_keeper ] with
  | Ok rows ->
    Alcotest.failf "answered %d rows for a store it could not list" (List.length rows)
  | Error message ->
    Alcotest.(check string) "the error names the Keeper and no path" unlistable_nursery
      message

(* ---- Query.keeperIdentityConnections ---- *)

let field_query keepers =
  Printf.sprintf
    "{ keeperIdentityConnections(keepers: [%s]) { keeper connections { providerId \
     providerLabel state detail } } }"
    (String.concat ", " (List.map (Printf.sprintf "%S") keepers))

(* The operation as an operator's dashboard sends it, against a workspace whose
   identity store is [base_path]. *)
let with_field f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_base () in
  let config = Masc.Workspace.default_config base_path in
  ignore (Masc.Workspace.init config ~agent_name:None);
  let ask ?reads_keeper keepers =
    let response =
      Masc.Graphql_api.handle_query ~config
        ~caller:(Masc_test_deps.operator_caller ())
        ?reads_keeper ~query:(field_query keepers) ()
    in
    Alcotest.(check bool) "HTTP 200" true (response.status = `OK);
    Yojson.Safe.from_string response.body
  in
  f ~base_path ~ask

let error_messages json =
  match Yojson.Safe.Util.member "errors" json with
  | `List errors ->
    List.filter_map
      (fun error ->
        match Yojson.Safe.Util.member "message" error with
        | `String message -> Some message
        | _ -> None)
      errors
  | _ -> []

(* One line per row of a read that raised no error:
   "keeper: provider(label)=STATE" when [detail] is null, and
   "keeper: provider(label)=STATE[detail]" when it is a string. *)
let field_lines json =
  Alcotest.(check (list string)) "the read raised no error" [] (error_messages json);
  let open Yojson.Safe.Util in
  json |> member "data" |> member "keeperIdentityConnections" |> to_list
  |> List.map (fun row ->
    Printf.sprintf "%s: %s"
      (row |> member "keeper" |> to_string)
      (String.concat ", "
         (row |> member "connections" |> to_list
          |> List.map (fun c ->
            Printf.sprintf "%s(%s)=%s%s"
              (c |> member "providerId" |> to_string)
              (c |> member "providerLabel" |> to_string)
              (c |> member "state" |> to_string)
              (match c |> member "detail" with
               | `Null -> ""
               | `String detail -> "[" ^ detail ^ "]"
               | _ -> Alcotest.fail "detail is neither null nor a string")))))

let reads_only_attached keeper = String.equal keeper attached_keeper
let reads_every_keeper (_ : string) = true

let test_field_answers_only_the_keepers_the_caller_may_read () =
  with_field @@ fun ~base_path ~ask ->
  write_file (catalog_file ~base_path ~keeper_name:attached_keeper ()) readable_catalog;
  write_file (catalog_file ~base_path ~keeper_name:bare_keeper ()) readable_catalog;
  check_lines "a caller who may read both gets both"
    [ "acme-daycare: atlassian(Atlassian)=ON"; "acme-nursery: atlassian(Atlassian)=ON" ]
    (field_lines (ask ~reads_keeper:reads_every_keeper [ attached_keeper; bare_keeper ]));
  check_lines "a caller who may read one gets no row for the other"
    [ "acme-daycare: atlassian(Atlassian)=ON" ]
    (field_lines (ask ~reads_keeper:reads_only_attached [ attached_keeper; bare_keeper ]))

let test_field_says_off_and_unreadable_with_its_reason () =
  with_field @@ fun ~base_path ~ask ->
  write_file (catalog_file ~base_path ~keeper_name:attached_keeper ()) readable_catalog;
  throw_switch ~base_path ~enabled:false;
  check_lines "a thrown switch is OFF and its detail is null"
    [ "acme-daycare: atlassian(Atlassian)=OFF" ]
    (field_lines (ask ~reads_keeper:reads_every_keeper [ attached_keeper ]));
  write_file (Switch.path ~base_path) "not json";
  match field_lines (ask ~reads_keeper:reads_every_keeper [ attached_keeper ]) with
  | [ line ] ->
    let prefix = "acme-daycare: atlassian(Atlassian)=UNREADABLE[switch list: " in
    Alcotest.(check bool)
      (Printf.sprintf "UNREADABLE names the switch list: %s" line)
      true
      (String.starts_with ~prefix line)
  | other -> Alcotest.failf "expected one row, got %d" (List.length other)

let test_field_fails_without_a_judge_and_for_a_name_that_is_no_keeper () =
  with_field @@ fun ~base_path ~ask ->
  write_file (catalog_file ~base_path ~keeper_name:attached_keeper ()) readable_catalog;
  Alcotest.(check (list string)) "no judge, no rows"
    [ "Keeper read judge is not configured" ]
    (error_messages (ask [ attached_keeper ]));
  (* The store lowercases a name into a path, so a name that is not a Keeper
     name must not reach it even when the judge lets it through. *)
  let shouted = String.uppercase_ascii attached_keeper in
  Alcotest.(check (list string)) "a name that is not a Keeper name is refused"
    [ Masc.Keeper_config.invalid_name_error shouted ]
    (error_messages (ask ~reads_keeper:reads_every_keeper [ shouted ]));
  check_lines "and one the caller may not read is dropped before its shape is looked at"
    [ "acme-daycare: atlassian(Atlassian)=ON" ]
    (field_lines (ask ~reads_keeper:reads_only_attached [ attached_keeper; shouted ]))

let test_field_fails_whole_when_one_keepers_catalogs_cannot_be_listed () =
  with_field @@ fun ~base_path ~ask ->
  write_file (catalog_file ~base_path ~keeper_name:attached_keeper ()) readable_catalog;
  block_catalog_directory ~base_path ~keeper_name:bare_keeper;
  Alcotest.(check (list string)) "an error, and no row for the Keeper that does read"
    [ unlistable_nursery ]
    (error_messages (ask ~reads_keeper:reads_every_keeper [ attached_keeper; bare_keeper ]))

let () =
  Alcotest.run "keeper_identity_connections"
    [ ( "fleet read",
        [ Alcotest.test_case "each Keeper reads its own attachments and switch"
            `Quick test_each_keeper_reads_its_own_attachments_and_switch;
          Alcotest.test_case "a service attached under another account is on" `Quick
            test_a_service_attached_under_another_account_is_on;
          Alcotest.test_case "another account's unreadable catalog is not on" `Quick
            test_another_accounts_unreadable_catalog_is_not_on;
          Alcotest.test_case "a catalog that does not read is not on" `Quick
            test_a_catalog_that_does_not_read_is_not_on;
          Alcotest.test_case "a switch list that does not read is not on" `Quick
            test_a_switch_list_that_does_not_read_is_not_on;
          Alcotest.test_case "a catalog of an undeclared provider is not an attachment"
            `Quick test_a_catalog_of_an_undeclared_provider_is_not_an_attachment;
          Alcotest.test_case "a name asked twice has one row" `Quick
            test_a_name_asked_twice_has_one_row;
          Alcotest.test_case "a catalog directory that cannot be listed fails the read"
            `Quick test_a_catalog_directory_that_cannot_be_listed_fails_the_read;
        ] );
      ( "field",
        [ Alcotest.test_case "answers only the Keepers the caller may read" `Quick
            test_field_answers_only_the_keepers_the_caller_may_read;
          Alcotest.test_case "says off and unreadable with its reason" `Quick
            test_field_says_off_and_unreadable_with_its_reason;
          Alcotest.test_case "fails without a judge and for a name that is no Keeper"
            `Quick test_field_fails_without_a_judge_and_for_a_name_that_is_no_keeper;
          Alcotest.test_case "fails whole when one Keeper's catalogs cannot be listed"
            `Quick test_field_fails_whole_when_one_keepers_catalogs_cannot_be_listed;
        ] );
    ]

(** TUI GraphQL [Query.personalKeepers] contract test.

    Runs the query generated from
    [lib/masc_tui/protocol/personal_keepers_graphql/personal_keepers_graphql.atd]
    against the live [Masc_test_graphql.handle_query] and decodes the server's
    answer through [Masc_tui_protocol.Wire_personal_keepers.decode_keepers_list].
    A field the ATD selects that the schema does not have fails here and not on
    the personal Keepers list. *)

module Workspace = Masc.Workspace
module Wire = Masc_tui_protocol.Wire_personal_keepers
module Keepers_query = Masc_tui_protocol.Personal_keepers_graphql_query

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_personal_keepers_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~config)

let test_query_fits_get_budget () =
  Alcotest.(check bool)
    "keepers_list_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" Wire.keepers_list_path);
  Alcotest.(check bool)
    "keepers_list_path well under the 7500-char GET limit" true
    (String.length Wire.keepers_list_path < 7500);
  Alcotest.(check string)
    "operation_name" "TuiPersonalKeepersQuery" Keepers_query.operation_name

(* The server accepts the generated query and its answer decodes: a person
   who made no Keeper reads an empty list, not an error. *)
let test_live_roundtrip_via_atdgen () =
  with_workspace @@ fun ~config ->
  let resp =
    Masc_test_graphql.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~authz_state:Authz_state.empty ~allow_mutations:false
      ~query:Keepers_query.compact_query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  match Wire.decode_keepers_list (Yojson.Safe.from_string resp.body) with
  | Ok [] -> ()
  | Ok rows -> Alcotest.failf "expected no Keeper, got %d" (List.length rows)
  | Error msg -> Alcotest.failf "decode_keepers_list failed: %s" msg

(* A Keeper with no assignment yet has a null [runtimeId]; one with an
   assignment names it. Both identifiers come from the server. *)
let test_rows_and_missing_field () =
  let decode s = Wire.decode_keepers_list (Yojson.Safe.from_string s) in
  (match
     decode
       {|{"data":{"personalKeepers":[{"keeperId":"alpha","engineName":"kp-west","runtimeId":null},{"keeperId":"beta","engineName":"kp-east","runtimeId":"rt-1"}]}}|}
   with
   | Ok [ a; b ] ->
       Alcotest.(check (triple string string (option string)))
         "address before assignment" ("alpha", "kp-west", None)
         (a.keeper_id, a.engine_name, a.runtime_id);
       Alcotest.(check (triple string string (option string)))
         "assigned" ("beta", "kp-east", Some "rt-1")
         (b.keeper_id, b.engine_name, b.runtime_id)
   | Ok rows -> Alcotest.failf "expected two Keepers, got %d" (List.length rows)
   | Error msg -> Alcotest.failf "two Keepers should decode: %s" msg);
  let missing field row =
    match decode ({|{"data":{"personalKeepers":[|} ^ row ^ {|]}}|}) with
    | Ok _ -> Alcotest.fail ("accepted a Keeper without " ^ field)
    | Error _ -> ()
  in
  missing "keeperId" {|{"engineName":"kp-west","runtimeId":null}|};
  missing "engineName" {|{"keeperId":"alpha","runtimeId":null}|}

let () =
  let open Alcotest in
  run "Tui_graphql_personal_keepers"
    [ ( "query"
      , [ test_case "generated query fits the GET budget" `Quick
            test_query_fits_get_budget
        ] )
    ; ( "roundtrip"
      , [ test_case "live Graphql_api personalKeepers decodes via atdgen"
            `Quick test_live_roundtrip_via_atdgen
        ; test_case "both identities are required before and after assignment"
            `Quick test_rows_and_missing_field
        ] )
    ]

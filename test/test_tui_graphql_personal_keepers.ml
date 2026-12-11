(** TUI GraphQL [Query.personalKeepers] contract test.

    Runs the query generated from
    [lib/masc_tui/protocol/personal_keepers_graphql/personal_keepers_graphql.atd]
    against the live [Masc.Graphql_api.handle_query] and decodes the server's
    answer through [Masc_tui_protocol.Wire_personal_keepers.decode_keepers_list].
    A field the ATD selects that the schema does not have fails here and not on
    the personal Keepers list. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Wire = Masc_tui_protocol.Wire_personal_keepers
module Keepers_query = Masc_tui_protocol.Personal_keepers_graphql_query

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_personal_keepers_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path
  in
  try rm dir with _ -> ()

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
    Graphql_api.handle_query ~config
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
   assignment names it. A body without [keeperId] fails the whole read. *)
let test_rows_and_missing_field () =
  let decode s = Wire.decode_keepers_list (Yojson.Safe.from_string s) in
  (match
     decode
       {|{"data":{"personalKeepers":[{"keeperId":"alpha","runtimeId":null},{"keeperId":"beta","runtimeId":"rt-1"}]}}|}
   with
   | Ok [ a; b ] ->
       Alcotest.(check (pair string (option string)))
         "no assignment yet" ("alpha", None) (a.keeper_id, a.runtime_id);
       Alcotest.(check (pair string (option string)))
         "assigned" ("beta", Some "rt-1") (b.keeper_id, b.runtime_id)
   | Ok rows -> Alcotest.failf "expected two Keepers, got %d" (List.length rows)
   | Error msg -> Alcotest.failf "two Keepers should decode: %s" msg);
  match decode {|{"data":{"personalKeepers":[{"runtimeId":null}]}}|} with
  | Ok _ -> Alcotest.fail "a Keeper without keeperId should be rejected"
  | Error _ -> ()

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
        ; test_case "a null runtime is None and a missing keeperId is rejected"
            `Quick test_rows_and_missing_field
        ] )
    ]

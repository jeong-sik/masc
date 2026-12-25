let with_dashboard f =
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  Workspace_utils.with_scratch_config ~fs @@ fun config ->
  ignore (Masc.Workspace.init config ~agent_name:None);
  Eio.Path.mkdirs ~exists_ok:true ~perm:0o700 Eio.Path.(fs / Workspace_core.messages_dir config);
  let schema = Tool_schemas_operator_surface.dashboard in
  let context : Masc.Tool_misc.context =
    { config; agent_name = "operator"; help_schemas = [ schema ] }
  in
  let call args =
    match Masc.Tool_misc.dispatch ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn context ~name:schema.name ~args with
    | Some result -> result
    | None -> Alcotest.fail "published dashboard is not routed"
  in
  f config call

let check_view config call compact args =
  let reads () =
    let hits, misses, _ = Workspace_core.message_dir_cache_stats () in
    hits + misses
  in
  let before = reads () in
  let result = call args in
  match result with
  | Tool_result.Failed _ | Deferred _ -> Alcotest.fail "dashboard request did not complete"
  | Completed _ ->
      let content = Tool_result.message result in
      let actual = String.equal content (Dashboard.generate_compact config) in
      Alcotest.(check bool) "requested view" compact actual;
      Alcotest.(check bool) "messages read only for full" (not compact) (reads () > before)

let test_views () =
  with_dashboard @@ fun config call ->
  let check = check_view config call in
  let bool value = `Assoc [ "compact", `Bool value ] in
  check true (bool true);
  check false (bool false);
  let open Yojson.Safe.Util in
  let default =
    Tool_schemas_operator_surface.dashboard.input_schema
    |> member "properties" |> member "compact" |> member "default" |> to_bool
  in
  check default (`Assoc [])

let rejected args () =
  with_dashboard @@ fun _ call ->
  match call args with
  | Tool_result.Failed failure ->
      Alcotest.(check bool) "argument validation" true
        (failure.class_ = Tool_result.Policy_rejection)
  | Tool_result.Completed _ | Tool_result.Deferred _ ->
      Alcotest.fail "invalid dashboard input reached a successful handler"

let declared_flag suffix =
  let contents =
    {|name = "fixture"
domain = "operation"
description = "Probe omission."
[[params]]
name = "details"
type = "boolean"
|} ^ suffix
  in
  match Tool_definition_toml.load ~name:"fixture" ~contents with
  | Error message -> Alcotest.fail message
  | Ok declaration -> Tool_flag.of_schema declaration.schema

let test_declaration () =
  let flag = declared_flag "default = true\n" in
  let value args = match Tool_flag.read flag (`Assoc args) with
    | Ok b -> b
    | Error message -> Alcotest.fail message
  in
  Alcotest.(check bool) "default from declaration" true (value []);
  Alcotest.(check bool) "explicit false" false (value ["details", `Bool false]);
  List.iter (fun suffix ->
    match declared_flag suffix with
    | exception Invalid_argument _ -> ()
    | _ -> Alcotest.fail "an incompatible declaration was accepted")
    [ ""; "default = true\nrequired = true\n"; "default = false\nnullable = true\n"
    ; "default = true\n[[params]]\nname = \"other\"\ntype = \"boolean\"\n" ]

let () =
  let test name args = Alcotest.test_case name `Quick (rejected args) in
  Alcotest.run "Dashboard tool"
    [ "TOML", [ Alcotest.test_case "bind name and omission" `Quick test_declaration ]
    ; "views", [ Alcotest.test_case "declared default and explicit booleans" `Quick test_views ]
    ; "invalid",
      [ test "missing object" `Null
      ; test "unknown property" (`Assoc [ "compcat", `Bool true ])
      ; test "null value" (`Assoc [ "compact", `Null ])
      ; test "string value" (`Assoc [ "compact", `String "true" ])
      ; test "conflicting values" (`Assoc [ "compact", `Bool true; "compact", `Bool false ])
      ; test "same value twice" (`Assoc [ "compact", `Bool false; "compact", `Bool false ])
      ] ]

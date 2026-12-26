open Alcotest
module Group = Masc_tui_protocol.Wire_keeper_group

let creation : Group.creation =
  { id = "news-desk"; name = "저녁 편집부"; description = "기사와 출처";
    instructions = "Check the \"source\".\nKeep the original."; goals = [] }

let test_create_only () =
  Eio_main.run @@ fun env ->
  Masc_test_deps.with_scratch_workspace ~fs:env#fs @@ fun config ->
  ignore (Masc.Workspace.init config ~agent_name:None : string);
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:config.base_path in
  let stored () =
    Keeper_group_config.load_membership ~config_root ~raw_group:(Some creation.id)
  in
  let submit caller (request : Group.creation) =
    let response =
      Masc_test_graphql.handle_request ~config ~caller
        ~find_document:(fun _ -> fail "the mutation supplies its own document")
        (Group.encode request |> Yojson.Safe.to_string)
    in
    Group.decode ~expected_id:request.id (Yojson.Safe.from_string response.body)
  in
  let admin = Masc_test_deps.operator_caller () in
  let worker = Masc_test_deps.gate_caller "desk-worker" in
  check bool "a worker cannot create a group" true (Result.is_error (submit worker creation));
  let refused request =
    match submit admin request with
    | Ok (Group.Refused _) -> ()
    | Ok Created -> fail "a refused group was stored"
    | Error detail -> fail detail
  in
  refused { creation with goals = [ "missing-goal" ] };
  (match stored () with
   | Missing_group _ -> ()
   | _ -> fail "a refused write left a group behind");
  (match submit admin creation with
   | Ok Group.Created -> ()
   | Ok (Refused reason) | Error reason -> fail reason);
  refused { creation with name = "Replacement"; instructions = "" };
  match stored () with
  | Member group ->
      check string "existing name survived" creation.name group.name;
      check string "description" creation.description group.description;
      check string "original multiline role" creation.instructions group.instructions
  | Unreadable_group (_, error) -> fail (Keeper_group_config.read_error_to_string error)
  | Missing_group _ | No_group | Invalid_group_reference _ -> fail "the new group cannot be selected"

let test_unconfirmed () =
  let confirmation id =
    `Assoc [ "saveKeeperGroup",
      `Assoc [ "__typename", `String "SaveKeeperGroupSuccess"; "group", `Assoc [ "id", `String id ] ] ]
  in
  List.iter (fun envelope ->
      check bool "no attribution without a complete answer for this id" true
        (Result.is_error (Group.decode ~expected_id:creation.id envelope)))
    [ `Assoc [ "data", confirmation "other" ];
      `Assoc [ "data", confirmation creation.id;
               "errors", `List [ `Assoc [ "message", `String "write not confirmed" ] ] ];
      `Assoc [ "data", `Assoc [ "saveKeeperGroup", `Null ] ];
      `Assoc [ "data", `Assoc [ "saveKeeperGroup", `Assoc [ "__typename", `String "Unknown" ] ] ] ]

let () =
  run "TUI Keeper group"
    [ "creation",
      [ test_case "the server authorizes and stores a group only once" `Quick test_create_only;
        test_case "partial and unrelated replies cannot confirm a write" `Quick test_unconfirmed ] ]

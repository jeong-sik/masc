(** Tests for [Task.Args.parse_task_contract] — the canonical optional
    [contract] argument parser shared by the public masc_task_create facade and,
    after de-duplication, the keeper-internal keeper_task_create path.

    Regression guard for the keeper-path bug (incident: keeper:umberto): an
    OMITTED optional [contract] was wrongly rejected via a catch-all that
    conflated [None] (key omitted) with a wrong-typed value. The fix
    deletes the drifted keeper-local copy and routes through this canonical
    parser, which handles [None | Some `Null -> Ok None]. *)

open Alcotest

module T = Masc.Task.Args

(* The incident: an omitted optional contract must parse to [Ok None], not an
   Error. [Json_util.assoc_member_opt] returns [None] for an absent key. *)
let test_omitted_contract () =
  match T.parse_task_contract (`Assoc []) with
  | Ok None -> ()
  | Ok (Some _) -> fail "omitted contract must parse to Ok None, got Ok (Some _)"
  | Error e ->
      fail (Printf.sprintf "omitted contract must be Ok None, got Error %s" e)

(* An LLM caller that sends a JSON null contract for an unset optional field
   must also parse to [Ok None]. *)
let test_explicit_null_contract () =
  match T.parse_task_contract (`Assoc [ ("contract", `Null) ]) with
  | Ok None -> ()
  | Ok (Some _) -> fail "explicit null contract must parse to Ok None"
  | Error e ->
      fail
        (Printf.sprintf "explicit null contract must be Ok None, got Error %s" e)

(* Every [task_contract] field carries a [@default], so an empty object is a
   valid contract payload. *)
let test_object_contract () =
  match T.parse_task_contract (`Assoc [ ("contract", `Assoc []) ]) with
  | Ok (Some _) -> ()
  | Ok None -> fail "object contract must parse to Ok (Some _)"
  | Error e ->
      fail
        (Printf.sprintf "object contract must be Ok (Some _), got Error %s" e)

(* A present-but-non-object contract is an Error. The catch-all must not swallow
   this into a silent default; the canonical parser additionally names the
   received JSON kind in its message. *)
let test_wrong_type_contract () =
  match T.parse_task_contract (`Assoc [ ("contract", `String "nope") ]) with
  | Error _ -> ()
  | Ok _ -> fail "non-object contract must be Error, not Ok"

let test_public_contract_rejects_removed_field () =
  match
    T.parse_task_contract
      (`Assoc [ "contract", `Assoc [ "links", `Assoc [] ] ])
  with
  | Error _ -> ()
  | Ok _ -> fail "public contract input must reject the removed [links] field"

let test_persisted_contract_accepts_removed_field () =
  match Masc_domain.task_contract_of_yojson (`Assoc [ "links", `Assoc [] ]) with
  | Ok _ -> ()
  | Error detail ->
    fail
      (Printf.sprintf
         "persisted contract carrying removed [links] must still decode: %s"
         detail)

let test_public_contract_rejects_duplicate_field () =
  match
    T.parse_task_contract
      (`Assoc
        [ ( "contract"
          , `Assoc
              [ "completion_contract", `List []
              ; "completion_contract", `List []
              ] )
        ])
  with
  | Error _ -> ()
  | Ok _ -> fail "public contract input must reject duplicate fields"

let test_current_contract_shape_decodes () =
  match
    T.parse_task_contract
      (`Assoc
        [ ( "contract"
          , `Assoc
              [ "completion_contract", `List [ `String "done" ]
              ; "required_evidence", `List [ `String "test" ]
              ; "inspect_gate_evidence", `List [ `String "review" ]
              ; "verify_gate_evidence", `List [ `String "ci" ]
              ] )
        ])
  with
  | Ok (Some contract) ->
    check (list string) "completion contract" [ "done" ] contract.completion_contract
  | Ok None -> fail "current contract object must decode to Some"
  | Error detail -> fail (Printf.sprintf "current contract must decode: %s" detail)

let test_creation_keeps_only_the_stated_criteria () =
  Eio_main.run @@ fun env ->
  Masc_test_deps.init_eio_clock env;
  Masc_test_deps.with_scratch_workspace ~fs:(Eio.Stdenv.fs env) @@ fun config ->
  ignore (Masc.Workspace.init config ~agent_name:None);
  let name = "masc_add_task" in
  let schema =
    match List.find_opt (fun (s : Masc_domain.tool_schema) -> String.equal s.name name)
            Masc.Task.Schemas.schemas with
    | Some s -> s.input_schema
    | None -> fail "task creation is not published"
  in
  let ctx : Masc.Task.Tool.context = { config; agent_name = "user"; sw = None } in
  let create title contract =
    let args = `Assoc (["title", `String title; "priority", `Int 3; "description", `String "통계와 첨부"] @ contract) in
    match Masc.Tool_input_validation.validate_args ~schema ~name ~args () with
    | Error result -> result
    | Ok args ->
      (match Masc.Task.Tool.dispatch ~read_review:Masc.Verifier_review_publication.read_confirmed
               ctx ~name ~args with
       | Some result -> result
       | None -> fail "task creation did not dispatch")
  in
  let saved title contract =
    match create title contract with
    | Tool_result.Completed result ->
      let task_id = Yojson.Safe.Util.(member "task_id" result.data |> to_string) in
      let task = Masc.Workspace.get_tasks_raw config
        |> List.find_opt (fun (t : Masc_domain.task) -> String.equal t.id task_id) in
      (match task with
       | None -> fail "task id was returned before the task could be read"
       | Some task -> task.contract)
    | (Tool_result.Failed _ | Tool_result.Deferred _) as result -> fail (Tool_result.message result)
  in
  let stated fields = ["contract", `Assoc fields] in
  let completion = "completion_contract", `List [`String "숫자 일치"; `String "누락, 중복 없음"] in
  let evidence = "required_evidence", `List [`String "표"; `String "원자료"] in
  check bool "no title-derived criteria" true (Option.is_none (saved "no criteria" []));
  let check_fields title fields expected_completion expected_evidence =
    match saved title (stated fields) with
    | None -> fail "supplied conditions were lost"
    | Some c ->
      check (list string) "completion" expected_completion c.completion_contract;
      check (list string) "evidence" expected_evidence c.required_evidence
  in
  check_fields "월간 보고" [completion; evidence] ["숫자 일치"; "누락, 중복 없음"] ["표"; "원자료"];
  check_fields "completion only" [completion] ["숫자 일치"; "누락, 중복 없음"] [];
  check_fields "evidence only" [evidence] [] ["표"; "원자료"];
  (match create "wrong type" (stated [completion; "required_evidence", `List [`Int 7]]) with
   | Tool_result.Failed { class_ = (Tool_result.Workflow_rejection | Tool_result.Policy_rejection); _ } -> ()
   | _ -> fail "invalid evidence was not refused before writing");
  check int "only the four accepted tasks exist" 4 (List.length (Masc.Workspace.get_tasks_raw config))

let test_creation_request_lookup () =
  Eio_main.run @@ fun env ->
  Masc_test_deps.init_eio_clock env;
  Masc_test_deps.with_scratch_workspace ~fs:(Eio.Stdenv.fs env) @@ fun config ->
  ignore (Masc.Workspace.init config ~agent_name:None);
  let dispatch config name fields =
    let ctx : Masc.Task.Tool.context = { config; agent_name = "user"; sw = None } in
    let schema =
      match List.find_opt (fun (s : Masc_domain.tool_schema) -> String.equal s.name name)
              Masc.Task.Schemas.schemas with
      | Some s -> s.input_schema
      | None -> failf "tool missing: %s" name
    in
    match Masc.Tool_input_validation.validate_args ~schema ~name ~args:(`Assoc fields) () with
    | Error result -> result
    | Ok args ->
      (match Masc.Task.Tool.dispatch ~read_review:Masc.Verifier_review_publication.read_confirmed
               ctx ~name ~args with
      | Some result -> result
      | None -> failf "no dispatch: %s" name)
  in
  let base = Unix.realpath config.Masc.Workspace.base_path in
  let workspace path = `Assoc [
    "base_path", `String path; "masc_root", `String (Unix.realpath (Masc.Workspace.masc_dir config))
  ] in
  let scope path = ["expected_workspace", workspace path; "creation_request_id", `String "monthly"] in
  let title = "title", `String "same title" in
  let request path = dispatch config "masc_add_task" (title :: scope path) in
  let open Yojson.Safe.Util in
  let success (reply : Tool_result.result) =
    match reply with
    | Tool_result.Completed result ->
      check bool "acknowledged" true (member "ok" result.data |> to_bool);
      check string "request" "monthly" (member "creation_request_id" result.data |> to_string);
      check bool "checked workspace" true (member "workspace" result.data = workspace base);
      result.data
    | (Tool_result.Failed _ | Tool_result.Deferred _) as result -> fail (Tool_result.message result)
  in
  let inspect state expected =
    let reopened = Masc.Workspace.default_config base in
    let data = dispatch reopened "masc_tasks" (scope base) |> success in
    let receipt = member "creation_receipt" data in
    check string "outcome" state (member "state" receipt |> to_string);
    check (list string) "only attributed tasks" expected (member "task_ids" receipt |> to_list |> List.map to_string)
  in
  check bool "wrong workspace refused" false (Tool_result.is_success (request (base ^ "-other")));
  check int "wrong workspace wrote no task" 0 (List.length (Masc.Workspace.get_tasks_raw config));
  let ordinary = dispatch config "masc_add_task" [title] in
  check bool "old caller" true (Tool_result.is_success ordinary);
  check bool "no unrequested acknowledgement" false
    (List.mem_assoc "workspace" (Tool_result.data ordinary |> to_assoc));
  inspect "not_observed" [];
  let create () = request base |> success |> member "task_id" |> to_string in
  let first = create () in
  inspect "recorded" [first];
  inspect "recorded" [first];
  check int "checking twice created nothing" 2 (List.length (Masc.Workspace.get_tasks_raw config));
  (* Attribution deliberately records a repeated creation as ambiguous. *)
  let second = create () in
  check bool "independent tasks" false (String.equal first second);
  inspect "ambiguous" [first; second]

let () =
  run "Task.Args"
    [ ( "parse_task_contract"
      , [ test_case "omitted -> Ok None (regression)" `Quick test_omitted_contract
        ; test_case "criteria reach the stored task through the public tool" `Quick
            test_creation_keeps_only_the_stated_criteria
        ; test_case "creation lookup after reopening a workspace" `Quick test_creation_request_lookup
        ; test_case "explicit null -> Ok None" `Quick test_explicit_null_contract
        ; test_case "object -> Ok (Some _)" `Quick test_object_contract
        ; test_case "wrong type -> Error" `Quick test_wrong_type_contract
        ; test_case "public removed field -> Error" `Quick
            test_public_contract_rejects_removed_field
        ; test_case "persisted removed field still decodes" `Quick
            test_persisted_contract_accepts_removed_field
        ; test_case "public duplicate field -> Error" `Quick
            test_public_contract_rejects_duplicate_field
        ; test_case "current contract shape -> Ok" `Quick
            test_current_contract_shape_decodes
        ] )
    ]

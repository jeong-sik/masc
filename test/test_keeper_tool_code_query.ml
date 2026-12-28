(** The Keeper's surface that needs no sandbox: which questions are offered,
    and which Keeper is refused before any endpoint is reached. What a
    question does inside a sandbox is [test_keeper_code_query_in_sandbox]. *)

open Masc

let meta ~sandbox_profile : Keeper_meta_contract.keeper_meta =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ "name", `String "probe"
        ; "trace_id", `String "trace-probe"
        ; "activation_mode", `String "manual"
        ])
  with
  | Ok meta -> { meta with sandbox_profile }
  | Error err -> Alcotest.fail ("meta_of_json failed: " ^ err)
;;

let args =
  `Assoc
    [ "question", `String "hover"
    ; "path", `String "a.ml"
    ; "line", `Int 1
    ; "symbol", `String "value"
    ]
;;

let mentions ~needle message =
  let needle_len = String.length needle in
  let rec scan from =
    from + needle_len <= String.length message
    && (String.equal (String.sub message from needle_len) needle || scan (from + 1))
  in
  scan 0
;;

let failure_class (execution : Keeper_tool_execution.t) =
  match execution.disposition with
  | Tool_result.Failed class_ -> Some class_
  | Tool_result.Completed () | Tool_result.Deferred () -> None
;;

let test_a_keeper_is_offered_the_tool () =
  (* The tool was built, tested, and reachable only if it is registered. Three
     things in an earlier session were green the whole way and did nothing,
     which is why this is an assertion rather than a one-time check. *)
  let module TD = Masc.Keeper_tool_descriptor in
  let offered = List.map (fun d -> d.TD.internal_name) (TD.model_visible_descriptors ()) in
  Alcotest.(check bool)
    "a keeper is offered keeper_code_query"
    true
    (List.exists (String.equal "keeper_code_query") offered)
;;

(* RFC keeper-lsp A6: after the A5 measurement the schema rides in every
   request, so a Keeper reaches the tool without first asking for its name. *)
let test_a_keeper_sees_the_tool_without_asking () =
  let module TD = Masc.Keeper_tool_descriptor in
  match
    List.find_opt
      (fun d -> String.equal d.TD.internal_name "keeper_code_query")
      (TD.model_visible_descriptors ())
  with
  | None -> Alcotest.fail "keeper_code_query is not offered"
  | Some descriptor ->
    Alcotest.(check bool)
      "keeper_code_query is always loaded"
      true
      (TD.declared_loading descriptor = Tool_definition_toml.Always_loaded)
;;

let test_the_definition_offers_four_questions () =
  let schema = Tools.code_query_schema in
  let open Yojson.Safe.Util in
  Alcotest.(check (list string))
    "the question enum"
    [ "definition"; "hover"; "references"; "symbols" ]
    (schema.Masc_domain.input_schema
     |> member "properties" |> member "question" |> member "enum" |> to_list
     |> List.map to_string)
;;

let test_positions_are_one_based_at_admission () =
  let admitted input =
    match
      Keeper_tool_descriptor_resolution.validated_descriptor_and_input_for_tool_call
        ~tool_name:"keeper_code_query" ~input
    with
    | Some result -> Result.is_ok result
    | None -> Alcotest.fail "the code query descriptor did not resolve"
  in
  let at line occurrence =
    let fields = List.remove_assoc "line" (Yojson.Safe.Util.to_assoc args) in
    `Assoc (("line", `Int line) :: ("occurrence", `Int occurrence) :: fields)
  in
  let check = Alcotest.(check bool) in
  check "a first match" true (admitted (at 1 1));
  check "an omitted occurrence" true (admitted args);
  let with_field field = `Assoc (field :: Yojson.Safe.Util.to_assoc args) in
  check "a search directory" true (admitted (with_field ("cwd", `String "checkout")));
  check "a directory cannot be a number" false (admitted (with_field ("cwd", `Int 1)));
  check "no endpoint switch" false (admitted (with_field ("endpoint", `String "other")));
  check "a file outline" true
    (admitted (`Assoc [ "question", `String "symbols"; "path", `String "a.ml" ]));
  check "zero line" false (admitted (at 0 1));
  check "negative occurrence" false (admitted (at 1 (-1)))
;;

(* A Docker sandbox has no stdio session, and the server does not run on the
   host in its place (RFC keeper-lsp-runs-inside-the-sandbox D1, D6): the
   refusal comes before any endpoint, Gate or server. *)
let test_a_docker_keeper_is_refused_before_the_gate () =
  let dir = Filename.temp_dir "code-query-docker-" "" in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command (Filename.quote_command "rm" [ "-rf"; dir ])))
    (fun () ->
       let config = Workspace.default_config dir in
       let asked = ref 0 in
       let authorize ~input:_ ~call_summary:_ continue =
         incr asked;
         continue ()
       in
       match
         Keeper_tool_code_query.handle
           ~turn_sandbox_factory:None
           ~config
           ~meta:(meta ~sandbox_profile:Keeper_types_profile_sandbox.Docker)
           ~authorize
           ~name:"keeper_code_query"
           ~args
       with
       | None -> Alcotest.fail "keeper_code_query must be dispatched here"
       | Some execution ->
         Alcotest.(check bool)
           "a dependency the sandbox lacks"
           true
           (failure_class execution = Some Tool_result.Dependency_unavailable);
         Alcotest.(check bool)
           "proven before any effect"
           true
           (execution.failure_effect_disposition = Tool_result.Proven_pre_effect);
         Alcotest.(check bool)
           ("the refusal names Docker -- got: " ^ execution.raw_output)
           true
           (mentions ~needle:"Docker" execution.raw_output);
         Alcotest.(check int) "the Gate is not asked" 0 !asked)
;;

let test_another_name_is_not_this_tools () =
  let config = Workspace.default_config (Filename.get_temp_dir_name ()) in
  Alcotest.(check bool)
    "None for a name the module does not own"
    true
    (Option.is_none
       (Keeper_tool_code_query.handle
          ~turn_sandbox_factory:None
          ~config
          ~meta:(meta ~sandbox_profile:Keeper_types_profile_sandbox.Remote_ssh)
          ~authorize:(fun ~input:_ ~call_summary:_ continue -> continue ())
          ~name:"keeper_code_query_other"
          ~args))
;;

let () =
  Alcotest.run
    "keeper_tool_code_query"
    [ ( "offered"
      , [ Alcotest.test_case "the tool is registered" `Quick test_a_keeper_is_offered_the_tool
        ; Alcotest.test_case
            "the tool rides in every request"
            `Quick
            test_a_keeper_sees_the_tool_without_asking
        ; Alcotest.test_case
            "four questions are offered"
            `Quick
            test_the_definition_offers_four_questions
        ; Alcotest.test_case
            "only 1-based positions reach the handler"
            `Quick
            test_positions_are_one_based_at_admission
        ] )
    ; ( "dispatch"
      , [ Alcotest.test_case
            "a Docker Keeper is refused before the Gate"
            `Quick
            test_a_docker_keeper_is_refused_before_the_gate
        ; Alcotest.test_case
            "another name is not this tool's"
            `Quick
            test_another_name_is_not_this_tools
        ] )
    ]
;;

(* RFC operator-keeper-runtime-over-mcp D1: [masc_keeper_runtime_assign] is
   gated by the Keeper judgment (Names_keeper, Operator_admin), not CanAdmin,
   so the operator's own PAT reaches it over MCP and nothing reaches a
   person's Keeper. These cases call the two checks the MCP executor runs, in
   its order: the tool door ([Auth.authorize_tool_for_principal]) and then the
   Keeper judgment ([Keeper_tool_access.judge_tool_call]) with the caller the
   gate authenticated. Calling the handler directly would skip both. *)

open Masc

let tool_name = "masc_keeper_runtime_assign"
let operator_keeper = "op-keeper"
let person_keeper = "worker-keeper"

let pat_caller ~trusted ~(fx : Masc_test_rbac_fixture.t) pat =
  let req : Auth_gate.request =
    { credentials =
        { authorization = [ "Bearer " ^ Authz_credential_token.Pat.to_string pat ]
        ; internal_token = []
        ; session_cookies = []
        ; query_credential = false
        }
    ; method_ = Authz_browser_request.Safe
    ; origin = Authz_browser_request.No_origin
    ; csrf = None
    }
  in
  match Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) Route_access.Read_auth req with
  | Ok (Auth_gate.Authenticated caller) -> caller
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) | Error _ ->
    Alcotest.fail "fixture PAT refused by Auth_gate"
;;

(* The caller as a PAT whose scope names exactly [effects]. *)
let naming effects (caller : Auth_gate.authenticated) =
  { caller with
    Auth_gate.pat_binding =
      Authz_types.Pat_binding.Pat
        { Authz_types.Pat_scope.scope =
            { Authz_types.Authorization_scope.runtimes = Authz_types.Runtime_scope.all
            ; channels = Authz_types.Channel_scope.all
            ; allowed_effects =
                Authz_types.Effect_scope.only (Authz_types.Effect.Set.of_list effects)
            }
        ; expires_at = None
        }
  }
;;

(* What [masc mcp-config] gives the operator's MCP clients, as far as this
   tool asks. *)
let operator_mcp_effects =
  Authz_types.Effect.[ Use_tool; Manage_operator_keeper; Manage_own_keeper ]
;;

let args keeper = `Assoc [ "name", `String keeper; "runtime_id", `String "openai.gpt" ]

let door (caller : Auth_gate.authenticated) =
  Result.is_ok
    (Auth.authorize_tool_for_principal
       ~agent_name:"test"
       ~role:caller.role
       ~pat_binding:caller.pat_binding
       ~narrowing:caller.narrowing
       ~tool_name)
;;

let judged ~config (caller : Auth_gate.authenticated) keeper =
  match
    Keeper_tool_access.judge_tool_call
      ~config
      ~caller:(Keeper_access.Caller caller)
      ~tool_name
      ~start_time:(Tool_timing.start ())
      ~args:(args keeper)
  with
  | Keeper_tool_access.Judged_keeper name -> Some (Keeper_id.Keeper_name.to_string name)
  | Keeper_tool_access.Refused (_ : Tool_result.result)
  | Keeper_tool_access.No_keeper_named
  | Keeper_tool_access.Judged_timeline _ -> None
;;

let passes ~config caller keeper =
  door caller && Option.equal String.equal (judged ~config caller keeper) (Some keeper)
;;

let test_only_the_operator_pat_reaches_an_operator_keeper () =
  Masc_test_rbac_fixture.with_fixture_eio ~operator_keepers:[ operator_keeper ]
  @@ fun fx ->
  Masc_test_rbac_fixture.create_person_keeper
    fx
    ~owner:fx.worker_user_id
    ~keeper_id:person_keeper
    ~engine_name:person_keeper;
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> Alcotest.fail "Authz_zone.read failed"
  in
  let config = Workspace.default_config fx.base_path in
  let admin_pat = pat_caller ~trusted ~fx fx.admin_pat in
  let worker_pat = pat_caller ~trusted ~fx fx.worker_pat in
  let operator_pat = naming operator_mcp_effects admin_pat in
  Alcotest.(check bool)
    "the operator's MCP PAT passes the door and the Keeper judgment"
    true
    (passes ~config operator_pat operator_keeper);
  Alcotest.(check bool)
    "a PAT whose scope is All does not name manage_operator_keeper"
    false
    (passes ~config admin_pat operator_keeper);
  Alcotest.(check bool)
    "without manage_operator_keeper the Keeper judgment refuses"
    false
    (passes
       ~config
       (naming Authz_types.Effect.[ Use_tool; Manage_own_keeper ] admin_pat)
       operator_keeper);
  Alcotest.(check bool)
    "without use_tool the door refuses"
    false
    (door (naming Authz_types.Effect.[ Manage_operator_keeper; Manage_own_keeper ] admin_pat));
  Alcotest.(check bool)
    "a PAT whose owner is not an Admin is refused"
    false
    (passes ~config (naming operator_mcp_effects worker_pat) operator_keeper);
  Alcotest.(check bool)
    "a person's Keeper is refused even to the operator's PAT"
    false
    (passes ~config operator_pat person_keeper);
  Alcotest.(check bool)
    "an unregistered name is refused"
    false
    (passes ~config operator_pat "nobody-keeper")
;;

let test_a_call_without_a_judged_keeper_writes_nothing () =
  let result =
    Keeper_runtime_assign.handle
      ~judged_keeper:None
      ~config:(Workspace.default_config (Filename.get_temp_dir_name ()))
      ~agent_name:"test"
      (`Assoc [ "runtime_id", `String "openai.gpt" ])
  in
  Alcotest.(check bool) "refused" false (Tool_result.is_success result)
;;

let test_mcp_clients_see_it_and_keeper_turns_do_not () =
  Alcotest.(check bool) "on the public MCP surface" true (Tool_catalog.is_public_mcp tool_name);
  match Keeper_tool_descriptor.descriptors_for_internal tool_name with
  | [ descriptor ] ->
    Alcotest.(check bool)
      "operator entrypoints only"
      true
      (descriptor.keeper_model_projection = Keeper_tool_descriptor.Operator_only);
    Alcotest.(check (list string))
      "the Keeper model is offered no name for it"
      []
      (Keeper_tool_descriptor.keeper_model_names descriptor)
  | descriptors ->
    Alcotest.failf "expected one descriptor, got %d" (List.length descriptors)
;;

let () =
  Alcotest.run
    "keeper_runtime_assign_access"
    [ ( "access"
      , [ Alcotest.test_case
            "only the operator PAT reaches an operator Keeper"
            `Quick
            test_only_the_operator_pat_reaches_an_operator_keeper
        ; Alcotest.test_case
            "a call without a judged Keeper writes nothing"
            `Quick
            test_a_call_without_a_judged_keeper_writes_nothing
        ; Alcotest.test_case
            "MCP clients see it and Keeper turns do not"
            `Quick
            test_mcp_clients_see_it_and_keeper_turns_do_not
        ] )
    ]
;;

(* [masc_keeper_runtime_assign] is gated by the Keeper judgment (Names_keeper,
   Operator_admin), not CanAdmin, so the operator's own PAT reaches it over MCP
   and nothing reaches a person's Keeper. Every case goes through
   [Mcp_server_eio.execute_tool_eio], the same tools/call path a client takes:
   the tool door, the Keeper judgment, the external route that hands the judged
   Keeper to the handler, and the write. A refusal leaves runtime.toml as it
   was. *)

open Masc

let tool_name = "masc_keeper_runtime_assign"
let operator_keeper = "op-keeper"
let person_keeper = "worker-keeper"

let runtime_toml =
  {|
[runtime]
default = "main"

[runtime.assignments]
op-keeper = "main"

[providers.alpha]
display-name = "Alpha"
protocol = "openai-compatible-http"
endpoint = "https://alpha.example/v1"
exact-body-timeout-s = 120.0
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "alpha", model = "one" }]

[runtime.orders.two]
steps = [{ service = "alpha", model = "two" }]

[runtime.services.alpha.models.one]
max-context = 64000
tools-support = true
streaming = true

[runtime.services.alpha.models.two]
max-context = 64000
tools-support = true
streaming = true
|}
;;

let model_catalog =
  {|
[[models]]
model_id = "one"
provider_name = "alpha"
base = "openai_chat"
max_context_tokens = 64000
supports_tools = true

[[models]]
model_id = "two"
provider_name = "alpha"
base = "openai_chat"
max_context_tokens = 64000
supports_tools = true
|}
;;

let with_model_catalog f =
  let path = Filename.temp_file "keeper-runtime-assign-models" ".toml" in
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect
    ~finally:(fun () ->
      Llm_provider.Catalog_snapshot.publish previous;
      Sys.remove path)
    (fun () ->
       Out_channel.with_open_text path (fun oc -> Out_channel.output_string oc model_catalog);
       match Llm_provider.Model_catalog.load_file path with
       | Error msg -> Alcotest.failf "test model catalog should load: %s" msg
       | Ok catalog ->
         Llm_provider.Catalog_snapshot.publish
           (Masc_test_deps.admit_catalogs ~models:(Some catalog));
         f ())
;;

(* The caller as a PAT whose scope names exactly [effects]. *)
let pat_naming effects =
  Authz_types.Pat_binding.Pat
    { Authz_types.Pat_scope.scope =
        { Authz_types.Authorization_scope.runtimes = Authz_types.Runtime_scope.all
        ; channels = Authz_types.Channel_scope.all
        ; allowed_effects = Authz_types.Effect_scope.only (Authz_types.Effect.Set.of_list effects)
        }
    ; expires_at = None
    }
;;

(* What [masc mcp-config] gives the operator's MCP clients, as far as this
   tool asks. *)
let operator_effects = Authz_types.Effect.[ Use_tool; Manage_operator_keeper; Manage_own_keeper ]

let pat_with_scope_all =
  Authz_types.Pat_binding.Pat
    { Authz_types.Pat_scope.scope =
        { Authz_types.Authorization_scope.runtimes = Authz_types.Runtime_scope.all
        ; channels = Authz_types.Channel_scope.all
        ; allowed_effects = Authz_types.Effect_scope.all
        }
    ; expires_at = None
    }
;;

let bearer ~role pat_binding = Masc_test_deps.gate_principal ~role ~pat_binding "operator-mcp"

let line_of path keeper =
  Fs_compat.load_file path
  |> String.split_on_char '\n'
  |> List.find_opt (fun line -> String.starts_with ~prefix:(keeper ^ " = ") line)
;;

let with_operator_workspace f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.on_release sw Fs_compat.clear_fs;
  Masc_test_deps.init_eio_clock ~sw env;
  let base_path = Filename.temp_dir "keeper-runtime-assign-" "" in
  Fun.protect ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path)
  @@ fun () ->
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_context.with_test_env
    ~sw
    ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env)
  @@ fun () ->
  Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ operator_keeper ]
  @@ fun fx ->
  Masc_test_rbac_fixture.create_person_keeper
    fx
    ~owner:fx.worker_user_id
    ~keeper_id:person_keeper
    ~engine_name:person_keeper;
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore runtime_snapshot)
  @@ fun () ->
  with_model_catalog
  @@ fun () ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  Fs_compat.mkdir_p (Filename.dirname path);
  Fs_compat.save_file path runtime_toml;
  (match Runtime.init_default ~config_path:path with
   | Ok () -> ()
   | Error msg -> Alcotest.failf "runtime init_default failed: %s" msg);
  let state = Mcp_server_eio.For_testing.create_state ~base_path () in
  let call ~bearer arguments =
    Mcp_server_eio.execute_tool_eio
      ~sw
      ~clock:(Eio.Stdenv.clock env)
      ~bearer
      state
      ~name:tool_name
      ~arguments
  in
  f ~path ~call
;;

let args ?(runtime_id = "two") keeper =
  `Assoc [ "name", `String keeper; "runtime_id", `String runtime_id ]
;;

let test_the_operator_mcp_pat_moves_an_operator_keeper () =
  with_operator_workspace
  @@ fun ~path ~call ->
  let result =
    call ~bearer:(bearer ~role:Masc_domain.Admin (pat_naming operator_effects)) (args operator_keeper)
  in
  Alcotest.(check bool)
    ("the operator's MCP PAT is answered: " ^ Tool_result.message result)
    true
    (Tool_result.is_success result);
  Alcotest.(check (option bool))
    "applied"
    (Some true)
    Yojson.Safe.Util.(Tool_result.data result |> member "applied" |> to_bool_option);
  Alcotest.(check (option string))
    "the line moved"
    (Some {|op-keeper = "two"|})
    (line_of path operator_keeper);
  let back =
    call ~bearer:(bearer ~role:Masc_domain.Admin Authz_types.Pat_binding.Not_pat)
      (args ~runtime_id:"main" operator_keeper)
  in
  Alcotest.(check bool)
    ("an Admin browser session is answered: " ^ Tool_result.message back)
    true
    (Tool_result.is_success back);
  Alcotest.(check (option string))
    "the line moved back"
    (Some {|op-keeper = "main"|})
    (line_of path operator_keeper)
;;

let test_every_other_caller_is_refused_and_nothing_is_written () =
  with_operator_workspace
  @@ fun ~path ~call ->
  let before = Fs_compat.load_file path in
  let refused label ~bearer arguments =
    let result = call ~bearer arguments in
    Alcotest.(check bool) (label ^ " is refused") false (Tool_result.is_success result);
    Alcotest.(check string) (label ^ " leaves runtime.toml as it was") before (Fs_compat.load_file path);
    Tool_result.message result
  in
  let denied label denial ~bearer arguments =
    Alcotest.(check string)
      (label ^ " is told why")
      (Keeper_access.denial_to_string denial)
      (refused label ~bearer arguments)
  in
  let admin = bearer ~role:Masc_domain.Admin in
  denied
    "a PAT whose scope is all (it does not name manage_operator_keeper)"
    Keeper_access.Denied_pat_lacks_operator_keeper
    ~bearer:(admin pat_with_scope_all)
    (args operator_keeper);
  denied
    "a PAT without manage_operator_keeper"
    Keeper_access.Denied_pat_lacks_operator_keeper
    ~bearer:(admin (pat_naming Authz_types.Effect.[ Use_tool; Manage_own_keeper ]))
    (args operator_keeper);
  denied
    "a PAT without manage_own_keeper"
    Keeper_access.Denied_pat_lacks_own_keeper
    ~bearer:(admin (pat_naming Authz_types.Effect.[ Use_tool; Manage_operator_keeper ]))
    (args operator_keeper);
  denied
    "a PAT without either"
    Keeper_access.Denied_pat_lacks_operator_and_own_keeper
    ~bearer:(admin (pat_naming Authz_types.Effect.[ Read_state; Use_tool ]))
    (args operator_keeper);
  denied
    "a PAT whose owner is not an Admin"
    Keeper_access.Denied_access
    ~bearer:(bearer ~role:Masc_domain.Worker (pat_naming operator_effects))
    (args operator_keeper);
  denied
    "a person's Keeper, even for the operator's PAT"
    Keeper_access.Denied_access
    ~bearer:(admin (pat_naming operator_effects))
    (args person_keeper);
  denied
    "an unregistered name"
    Keeper_access.Denied_access
    ~bearer:(admin (pat_naming operator_effects))
    (args "nobody-keeper");
  denied
    "a person's Keeper, for a PAT without manage_operator_keeper"
    Keeper_access.Denied_access
    ~bearer:(admin (pat_naming Authz_types.Effect.[ Use_tool; Manage_own_keeper ]))
    (args person_keeper);
  (* The tool's own permission is asked before the Keeper, so this one is told of
     [use_tool] whichever Keeper it names. *)
  let without_use_tool =
    admin (pat_naming Authz_types.Effect.[ Manage_operator_keeper; Manage_own_keeper ])
  in
  Alcotest.(check string)
    "a PAT without use_tool hears the same on a person's Keeper"
    (refused "a PAT without use_tool" ~bearer:without_use_tool (args operator_keeper))
    (refused
       "a PAT without use_tool, on a person's Keeper"
       ~bearer:without_use_tool
       (args person_keeper));
  let (_ : string) =
    refused
      "a call without a name"
      ~bearer:(admin (pat_naming operator_effects))
      (`Assoc [ "runtime_id", `String "two" ])
  in
  ()
;;

let test_the_handler_writes_nothing_without_a_judged_keeper () =
  let result =
    Keeper_runtime_assign.handle
      ~judged_keeper:None
      ~config:(Workspace.default_config (Filename.get_temp_dir_name ()))
      ~agent_name:"test"
      (`Assoc [ "name", `String operator_keeper; "runtime_id", `String "two" ])
  in
  Alcotest.(check bool) "a name in the arguments is not a judgment" false (Tool_result.is_success result)
;;

let test_mcp_clients_see_it_and_the_keeper_model_does_not () =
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
  | descriptors -> Alcotest.failf "expected one descriptor, got %d" (List.length descriptors)
;;

let () =
  Alcotest.run
    "keeper_runtime_assign_access"
    [ ( "tools/call"
      , [ Alcotest.test_case
            "the operator MCP PAT moves an operator Keeper"
            `Quick
            test_the_operator_mcp_pat_moves_an_operator_keeper
        ; Alcotest.test_case
            "every other caller is refused and nothing is written"
            `Quick
            test_every_other_caller_is_refused_and_nothing_is_written
        ] )
    ; ( "handler"
      , [ Alcotest.test_case
            "nothing is written without a judged Keeper"
            `Quick
            test_the_handler_writes_nothing_without_a_judged_keeper
        ; Alcotest.test_case
            "MCP clients see it and the Keeper model does not"
            `Quick
            test_mcp_clients_see_it_and_the_keeper_model_does_not
        ] )
    ]
;;

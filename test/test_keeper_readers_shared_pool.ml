(* RFC keeper-events-reach-their-readers D6: runtime.toml [keeper_readers]
   operator_keepers decides who besides an Admin session reads an Operator
   Keeper's private records. The value comes from the binary when the
   installation has no table, rides on the published runtime configuration,
   and an editor save that names an unknown value is refused. Reading is all
   the pool gets: sending a turn and stopping stay with Admin sessions. *)

open Alcotest
module Readers = Runtime_keeper_readers
module Ctx = Server_auth_context

let readers = testable Readers.pp_operator_keepers Readers.equal_operator_keepers
let operator_keeper = "operator-pool-fixture"
let chat_path = "/api/v1/keepers/" ^ operator_keeper ^ "/chat/history"

let write path text = Out_channel.with_open_bin path (fun channel -> output_string channel text)
let read path = In_channel.with_open_bin path In_channel.input_all

let rec remove_tree path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
    Unix.unlink path
;;

let keeper_readers value = Printf.sprintf "[keeper_readers]\noperator_keepers = %S\n" value

(* The runtime of test_runtime_media_reader_publication: the loader accepts
   it and no provider is started. *)
let model_catalog =
  {|[[models]]
model_id = "sample"
provider_name = "local"
base = "openai_chat"
max_context_tokens = 1024
|}

let runtime_config =
  {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[models.sample]
api-name = "sample"
max-context = 1024
[local.sample]
[runtime]
default = "local.sample"
|}

let with_runtime use =
  let previous_runtime = Runtime.For_testing.snapshot () in
  let previous_startup = Runtime_startup_state.get () in
  let previous_policy = Runtime_typesafeai_policy.current () in
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  let base = Filename.temp_dir "keeper-readers-" "" in
  Fun.protect ~finally:(fun () ->
    Llm_provider.Catalog_snapshot.publish previous_catalog;
    Runtime.For_testing.restore previous_runtime;
    Runtime_startup_state.set previous_startup;
    Runtime_typesafeai_policy.publish previous_policy;
    remove_tree base) @@ fun () ->
  let state_dir = Filename.concat base ".masc" in
  Unix.mkdir state_dir 0o700;
  let config_dir = Filename.concat state_dir "config" in
  Unix.mkdir config_dir 0o700;
  let path = Filename.concat config_dir "runtime.toml" in
  let catalog_path = Filename.concat base "model-catalog.toml" in
  write catalog_path model_catalog;
  let models = match Llm_provider.Model_catalog.load_file catalog_path with
    | Ok models -> models
    | Error detail -> failf "fixture catalog: %s" detail in
  Llm_provider.Catalog_snapshot.publish
    (Masc_test_deps.admit_catalogs ~models:(Some models) ~providers:None);
  Masc_test_deps.with_process_env Runtime.agent_core_model_catalog_env_var_name None @@ fun () ->
  Masc_test_deps.with_process_env "MASC_BASE_PATH" (Some base) @@ fun () ->
  use path
;;

let publish path text =
  write path text;
  match Runtime.init_default ~config_path:path with
  | Ok () -> ()
  | Error detail -> failf "runtime publication: %s" detail
;;

let published () = Runtime.operator_keeper_readers ()

let parse text =
  match Otoml.Parser.from_string_result text with
  | Ok toml -> Readers.parse toml
  | Error message -> failf "fixture TOML: %s" message
;;

let test_the_binary_carries_admins () =
  (match Embedded_config.read Config_dir_resolver.runtime_toml_filename with
   | None -> fail "the binary carries no runtime.toml"
   | Some text ->
     check (result readers string) "the repository runtime.toml says admins"
       (Ok Readers.Admins) (parse text));
  check (result readers string) "a file without the table reads the binary's value"
    (Ok Readers.Admins) (parse runtime_config)
;;

let test_values_and_refusals () =
  check (result readers string) "everyone" (Ok Readers.Everyone) (parse (keeper_readers "everyone"));
  check (result readers string) "admins" (Ok Readers.Admins) (parse (keeper_readers "admins"));
  List.iter
    (fun (label, text) -> check bool label true (Result.is_error (parse text)))
    [ "an unknown value", keeper_readers "all"
    ; "a value that is not a string", "[keeper_readers]\noperator_keepers = true\n"
    ; "a table without the value", "[keeper_readers]\n"
    ; "a key the table does not know", keeper_readers "admins" ^ "person_keepers = \"everyone\"\n"
    ; "a value in place of the table", "keeper_readers = \"everyone\"\n"
    ];
  match Runtime_toml.parse_string (runtime_config ^ keeper_readers "all") with
  | Ok (_ : Runtime_schema.config) -> fail "the runtime loader took an unknown value"
  | Error errors ->
    check bool "the runtime loader names the table" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) -> String.equal error.path "keeper_readers")
         errors)
;;

let test_a_load_publishes_and_a_save_checks () =
  with_runtime @@ fun path ->
  Runtime.enter_setup_required ~reason:Runtime_startup_state.Config_missing ();
  check (option readers) "nothing published, no value" None (published ());
  publish path runtime_config;
  check (option readers) "a file without the table publishes the binary's value"
    (Some Readers.Admins) (published ());
  publish path (runtime_config ^ keeper_readers "everyone");
  check (option readers) "a load publishes the file's value" (Some Readers.Everyone) (published ());
  (match Runtime.save_config_text ~runtime_config_path:path (runtime_config ^ keeper_readers "admins") with
   | Ok (_ : Runtime.config_commit_receipt) -> ()
   | Error detail -> failf "runtime save: %s" detail);
  check (option readers) "a save publishes without a restart" (Some Readers.Admins) (published ());
  let saved = read path in
  (match Runtime.save_config_text ~runtime_config_path:path (runtime_config ^ keeper_readers "all") with
   | Ok (_ : Runtime.config_commit_receipt) -> fail "a save with an unknown value was taken"
   | Error (_ : string) -> ());
  check string "a refused save leaves the file" saved (read path);
  check (option readers) "a refused save leaves the published value" (Some Readers.Admins) (published ());
  write path (runtime_config ^ keeper_readers "all");
  check bool "a hand-written unknown value fails the next load" true
    (Result.is_error (Runtime.init_default ~config_path:path));
  check (option readers) "a failed load leaves the published value" (Some Readers.Admins) (published ())
;;

let loopback () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "loopback request authority"
;;

(* The decision the Keeper routes make before their handler runs. *)
let decide ?(meth = `GET) ~scope headers =
  let request = Httpun.Request.create ~headers:(Httpun.Headers.of_list headers) meth chat_path in
  Server_request_authority.with_current (loopback ()) (fun () ->
    Server_auth_gate_wrappers.decide_keeper_subpath ~scope ~keeper:operator_keeper request)
;;

let admits ?meth ~scope headers =
  match decide ?meth ~scope headers with
  | Ok ((_ : Masc.Auth_gate.authenticated), (_ : Authz_state.t)) -> true
  | Error (_ : Server_auth_gate_wrappers.keeper_access_refusal) -> false
;;

(* The runtime configuration is published before the account fixture starts,
   as the server loads runtime.toml before it serves a request. *)
let with_pool table use =
  with_runtime @@ fun path ->
  publish path (runtime_config ^ table);
  Masc_test_rbac_fixture.with_fixture_eio ~operator_keepers:[ operator_keeper ] use
;;

let reads = admits ~scope:Ctx.Private_read

let test_a_member_reads_an_operator_keeper_only_with_everyone () =
  with_pool (keeper_readers "admins") (fun fx ->
    check bool "admins: the Admin session reads" true
      (reads (Masc_test_rbac_fixture.admin_headers fx));
    check bool "admins: a Member session does not read" false
      (reads (Masc_test_rbac_fixture.worker_headers fx));
    check bool "admins: a Member PAT does not read" false
      (reads (Masc_test_rbac_fixture.pat_headers fx.worker_pat));
    check bool "admins: an Admin PAT does not read" false
      (reads (Masc_test_rbac_fixture.pat_headers fx.admin_pat)));
  with_pool (keeper_readers "everyone") (fun fx ->
    check bool "everyone: the Admin session reads" true
      (reads (Masc_test_rbac_fixture.admin_headers fx));
    check bool "everyone: a Member session reads" true
      (reads (Masc_test_rbac_fixture.worker_headers fx));
    check bool "everyone: a Member PAT with Read_state reads" true
      (reads (Masc_test_rbac_fixture.pat_headers fx.worker_pat));
    check bool "everyone: an Admin PAT with Read_state reads" true
      (reads (Masc_test_rbac_fixture.pat_headers fx.admin_pat));
    check bool "everyone: a Player does not read" false
      (reads (Masc_test_rbac_fixture.player_session_headers fx));
    let member = Masc_test_rbac_fixture.worker_headers ~unsafe:true fx in
    let admin = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
    check bool "everyone: a Member does not send a turn" false
      (admits ~meth:`POST ~scope:Ctx.Private_mutate member);
    check bool "everyone: a Member does not stop the Keeper" false
      (admits ~meth:`POST ~scope:Ctx.Sandbox_or_stop member);
    check bool "everyone: the Admin session still sends a turn" true
      (admits ~meth:`POST ~scope:Ctx.Private_mutate admin));
  with_pool "" (fun fx ->
    check bool "no table: the binary's admins keeps a Member out" false
      (reads (Masc_test_rbac_fixture.worker_headers fx)))
;;

let test_a_pat_without_read_state_stays_outside_the_pool () =
  with_pool (keeper_readers "everyone") @@ fun fx ->
  match decide ~scope:Ctx.Private_read (Masc_test_rbac_fixture.pat_headers fx.worker_pat) with
  | Error (_ : Server_auth_gate_wrappers.keeper_access_refusal) ->
    fail "the Member PAT with every effect was refused"
  | Ok (caller, state) ->
    let reads_with (who : Masc.Auth_gate.authenticated) =
      Ctx.can_read_keeper_private ~state who ~keeper:operator_keeper
    in
    let without_read_state =
      { caller with
        Masc.Auth_gate.pat_binding =
          Authz_types.Pat_binding.Pat
            { Authz_types.Pat_scope.scope =
                { Authz_types.Authorization_scope.all with
                  allowed_effects =
                    Authz_types.Effect_scope.only
                      (Authz_types.Effect.Set.singleton Authz_types.Effect.Use_tool)
                }
            ; expires_at = None
            }
      }
    in
    check bool "the PAT that holds Read_state reads" true (reads_with caller);
    check bool "the same PAT without Read_state does not" false (reads_with without_read_state)
;;

let () =
  run
    "keeper_readers_shared_pool"
    [ ( "setting"
      , [ test_case "the binary carries admins" `Quick test_the_binary_carries_admins
        ; test_case "values and refusals" `Quick test_values_and_refusals
        ; test_case "a load publishes and a save checks" `Quick
            test_a_load_publishes_and_a_save_checks
        ] )
    ; ( "pool"
      , [ test_case "a Member reads an Operator Keeper only with everyone" `Quick
            test_a_member_reads_an_operator_keeper_only_with_everyone
        ; test_case "a PAT without Read_state stays outside the pool" `Quick
            test_a_pat_without_read_state_stays_outside_the_pool
        ] )
    ]
;;

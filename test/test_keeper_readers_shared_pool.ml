(* RFC keeper-events-reach-their-readers D6: runtime.toml [keeper_readers]
   operator_keepers decides who besides an Admin session reads an Operator
   Keeper's private records. The value comes from the binary when the
   installation has no table, rides on the published runtime configuration,
   and an editor save that names an unknown value is refused. Reading is all
   the pool gets: sending a turn and stopping stay with Admin sessions. *)

open Alcotest
module Readers = Runtime_keeper_readers
module Ctx = Server_auth_context

(* The dashboard routes below answer only a server that finished starting. *)
let () = Masc.Server_startup_state.mark_state_ready () |> Result.get_ok
let () = ignore Operator_tool.force_link

(* The route test registers a fusion run in the process-wide registry. The
   registry can be installed once per process and never swapped back, so this
   executable installs a fresh one before any test runs: the run lives only in
   a registry this file owns. *)
let () =
  match Fusion_run_registry.install_global (Fusion_run_registry.create ()) with
  | Ok () -> ()
  | Error Fusion_run_registry.Already_installed ->
    failwith "a fusion run registry was installed before this test module started"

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
let decide ?(meth = `GET) ?(keeper = operator_keeper) ~scope headers =
  let request = Httpun.Request.create ~headers:(Httpun.Headers.of_list headers) meth chat_path in
  Server_request_authority.with_current (loopback ()) (fun () ->
    Server_auth_gate_wrappers.decide_keeper_subpath ~scope ~keeper request)
;;

let admits ?meth ?keeper ~scope headers =
  match decide ?meth ?keeper ~scope headers with
  | Ok ((_ : Masc.Auth_gate.authenticated), (_ : Authz_state.t)) -> true
  | Error (_ : Server_auth_gate_wrappers.keeper_access_refusal) -> false
;;

type publication =
  | Nothing_published
  | Published of string  (** appended to the runtime as written *)

let publish_or_clear path = function
  | Nothing_published -> Runtime.enter_setup_required ~reason:Runtime_startup_state.Config_missing ()
  | Published table -> publish path (runtime_config ^ table)
;;

(* The runtime configuration is published before the account fixture starts,
   as the server loads runtime.toml before it serves a request. *)
let with_pool publication use =
  with_runtime @@ fun path ->
  publish_or_clear path publication;
  Masc_test_rbac_fixture.with_fixture_eio ~operator_keepers:[ operator_keeper ] use
;;

let reads = admits ~scope:Ctx.Private_read

let test_with_nothing_published_only_the_admin_session_reads () =
  with_pool Nothing_published (fun fx ->
    check (option readers) "nothing is published" None (published ());
    check bool "the Admin session reads" true (reads (Masc_test_rbac_fixture.admin_headers fx));
    check bool "a Member session does not read" false
      (reads (Masc_test_rbac_fixture.worker_headers fx));
    check bool "a service credential does not read" false
      (reads (Masc_test_rbac_fixture.service_headers fx.service_credential)))
;;

let test_a_member_reads_an_operator_keeper_only_with_everyone () =
  with_pool (Published (keeper_readers "admins")) (fun fx ->
    check bool "admins: the Admin session reads" true
      (reads (Masc_test_rbac_fixture.admin_headers fx));
    check bool "admins: a Member session does not read" false
      (reads (Masc_test_rbac_fixture.worker_headers fx));
    check bool "admins: a Member PAT does not read" false
      (reads (Masc_test_rbac_fixture.pat_headers fx.worker_pat));
    check bool "admins: an Admin PAT does not read" false
      (reads (Masc_test_rbac_fixture.pat_headers fx.admin_pat));
    check bool "admins: a service credential does not read" false
      (reads (Masc_test_rbac_fixture.service_headers fx.service_credential)));
  with_pool (Published (keeper_readers "everyone")) (fun fx ->
    check bool "everyone: the Admin session reads" true
      (reads (Masc_test_rbac_fixture.admin_headers fx));
    check bool "everyone: a Member session reads" true
      (reads (Masc_test_rbac_fixture.worker_headers fx));
    check bool "everyone: a Member PAT with Read_state reads" true
      (reads (Masc_test_rbac_fixture.pat_headers fx.worker_pat));
    check bool "everyone: an Admin PAT with Read_state reads" true
      (reads (Masc_test_rbac_fixture.pat_headers fx.admin_pat));
    check bool "everyone: a service credential reads" true
      (reads (Masc_test_rbac_fixture.service_headers fx.service_credential));
    check bool "everyone: a Player session does not read" false
      (reads (Masc_test_rbac_fixture.player_session_headers fx));
    check bool "everyone: a Player credential does not read" false
      (reads (Masc_test_rbac_fixture.player_credential_headers fx.player_credential));
    let member = Masc_test_rbac_fixture.worker_headers ~unsafe:true fx in
    let admin = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
    check bool "everyone: a Member does not send a turn" false
      (admits ~meth:`POST ~scope:Ctx.Private_mutate member);
    check bool "everyone: a Member does not stop the Keeper" false
      (admits ~meth:`POST ~scope:Ctx.Sandbox_or_stop member);
    check bool "everyone: the Admin session still sends a turn" true
      (admits ~meth:`POST ~scope:Ctx.Private_mutate admin));
  with_pool (Published "") (fun fx ->
    check bool "no table: the binary's admins keeps a Member out" false
      (reads (Masc_test_rbac_fixture.worker_headers fx)))
;;

let test_a_pat_without_read_state_stays_outside_the_pool () =
  with_pool (Published (keeper_readers "everyone")) @@ fun fx ->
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

(* A Player never reaches the pool through a route: the gate's Read_auth
   refuses it first. The judgment itself must refuse one too, so a Player
   caller is judged directly. *)
let test_a_player_stays_outside_the_pool () =
  with_pool (Published (keeper_readers "everyone")) @@ fun fx ->
  match decide ~scope:Ctx.Private_read (Masc_test_rbac_fixture.worker_headers fx) with
  | Error (_ : Server_auth_gate_wrappers.keeper_access_refusal) ->
    fail "the Member session was refused under everyone"
  | Ok (member, state) ->
    let reads_with (who : Masc.Auth_gate.authenticated) =
      Ctx.can_read_keeper_private ~state who ~keeper:operator_keeper
    in
    let player =
      { member with
        Masc.Auth_gate.principal = Authz_types.Principal.Human fx.player_user_id
      ; role = Masc_domain.Player
      }
    in
    check bool "the Member session reads" true (reads_with member);
    check bool "a Player caller does not" false (reads_with player)
;;

(* RFC keeper-events-reach-their-readers D7: a PAT whose scope names
   [Manage_operator_keeper] reads an Operator Keeper like an Admin session
   while its owner is an Admin. A scope of [All] does not name the effect.
   Changing the Keeper also needs [Manage_own_keeper], and Person Keepers keep
   their own rule. *)
let issue_pat (fx : Masc_test_rbac_fixture.t) ~owner effects =
  match
    Authz_pat.issue
      fx.zone
      ~user_id:owner
      ~draw:(fun () -> Random_id.hex ~bytes:32)
      ~scope:
        { Authz_types.Authorization_scope.all with
          allowed_effects = Authz_types.Effect_scope.only (Authz_types.Effect.Set.of_list effects)
        }
      ~expires_at_ms:None
  with
  | Ok pat -> pat
  | Error error -> fail (Authz_pat.error_to_string error)
;;

let test_a_pat_naming_the_operator_keeper_effect_acts_like_an_admin_session () =
  with_pool (Published (keeper_readers "admins")) @@ fun fx ->
  let module E = Authz_types.Effect in
  let reads_only = issue_pat fx ~owner:fx.admin_user_id E.[ Read_state; Manage_operator_keeper ] in
  let reads_and_changes =
    issue_pat fx ~owner:fx.admin_user_id E.[ Read_state; Manage_own_keeper; Manage_operator_keeper ]
  in
  let a_members =
    issue_pat fx ~owner:fx.worker_user_id E.[ Read_state; Manage_own_keeper; Manage_operator_keeper ]
  in
  let headers = Masc_test_rbac_fixture.pat_headers in
  check bool "the Admin's PAT naming the effect reads" true (reads (headers reads_only));
  check bool "the Admin's all-effects PAT does not" false (reads (headers fx.admin_pat));
  check bool "a Member's PAT naming the effect does not" false (reads (headers a_members));
  check bool "without Manage_own_keeper it does not send a turn" false
    (admits ~meth:`POST ~scope:Ctx.Private_mutate (headers reads_only));
  check bool "with Manage_own_keeper it sends a turn" true
    (admits ~meth:`POST ~scope:Ctx.Private_mutate (headers reads_and_changes));
  check bool "and stops the Keeper" true
    (admits ~meth:`POST ~scope:Ctx.Sandbox_or_stop (headers reads_and_changes));
  let person_keeper = "kp-operator-effect-person" in
  Masc_test_rbac_fixture.create_person_keeper
    fx
    ~owner:fx.worker_user_id
    ~keeper_id:"operator-effect-person"
    ~engine_name:person_keeper;
  (* The judgment alone, as a route that does not look at the method asks it. *)
  let judge pat scope keeper =
    match decide ~scope:Ctx.Private_read (headers pat) with
    | Error (_ : Server_auth_gate_wrappers.keeper_access_refusal) ->
      fail "the Admin's PAT naming the effect was refused"
    | Ok (caller, state) -> Ctx.check_keeper_access ~state ~caller ~scope ~keeper
  in
  check bool "the judgment lets the PAT without Manage_own_keeper read" true
    (judge reads_only Ctx.Private_read operator_keeper);
  check bool "but not send a turn" false (judge reads_only Ctx.Private_mutate operator_keeper);
  check bool "nor stop the Keeper or read its sandbox" false
    (judge reads_only Ctx.Sandbox_or_stop operator_keeper);
  check bool "nor act as its operator" false (judge reads_only Ctx.Operator_admin operator_keeper);
  (* Over HTTP an [Operator_admin] route asks for [CanAdmin] first, which no
     PAT holds, so only the judgment answers this one. *)
  check bool "with Manage_own_keeper it holds Operator_admin" true
    (judge reads_and_changes Ctx.Operator_admin operator_keeper);
  check bool "it does not read another person's Keeper" false
    (judge reads_and_changes Ctx.Private_read person_keeper);
  check bool "nor stop another person's Keeper" false
    (judge reads_and_changes Ctx.Sandbox_or_stop person_keeper)
;;

(* Writes a record as the fixture's Admin would over the members routes. *)
let commit_as_admin (fx : Masc_test_rbac_fixture.t) ~kind body =
  match body with
  | Error (_ : Authz_body.error) -> fail "the record has no body"
  | Ok body ->
    (match
       Authz_zone.commit
         fx.zone
         { Authz_zone.author =
             Authz_records.Author.Authenticated (Authz_types.Principal.Human fx.admin_user_id)
         ; kind
         ; body
         }
     with
     | Ok (_ : Authz_zone.committed) -> ()
     | Error error -> fail (Authz_zone.error_detail error))
;;

let commit_admin_assignment fx event =
  commit_as_admin fx ~kind:Authz_record.Kind.Admin_assignment (Authz_admin_event.to_body event)
;;

(* The gate reads the owner's role from the snapshot that authenticates each
   request, so the PAT loses the effect with its owner's Admin role. *)
let test_demoting_the_owner_ends_the_effect () =
  with_pool (Published (keeper_readers "admins")) @@ fun fx ->
  commit_admin_assignment fx (Authz_admin_event.Granted { user_id = fx.worker_user_id });
  let pat =
    Masc_test_rbac_fixture.pat_headers
      (issue_pat
         fx
         ~owner:fx.worker_user_id
         Authz_types.Effect.[ Read_state; Manage_own_keeper; Manage_operator_keeper ])
  in
  check bool "while its owner is an Admin it reads" true (reads pat);
  check bool "and sends a turn" true (admits ~meth:`POST ~scope:Ctx.Private_mutate pat);
  commit_admin_assignment
    fx
    (Authz_admin_event.Revoked
       { user_id = fx.worker_user_id; cause = Authz_admin_event.Operational });
  check bool "after the owner is demoted it reads nothing" false (reads pat);
  check bool "and sends no turn" false (admits ~meth:`POST ~scope:Ctx.Private_mutate pat)
;;

(* RFC keeper-events-reach-their-readers D6: a Person Keeper joins the pool
   when its owner puts it there, through the function the HTTP route and the
   MCP tool both call, and leaves it when the owner takes it out or is
   disabled. Reading is all the pool gets. *)
let set_readers (fx : Masc_test_rbac_fixture.t) ~by keeper readers =
  let answer =
    Masc.Auth_preview_keeper.set_readers
      fx.zone
      by
      ~body:(Yojson.Safe.to_string (`Assoc [ "keeper_id", `String keeper; "readers", `String readers ]))
  in
  Login_routes.status_code answer.Login_routes.status, answer.Login_routes.body
;;

let test_a_person_keeper_joins_the_pool_when_its_owner_puts_it_there () =
  with_pool (Published (keeper_readers "admins")) @@ fun fx ->
  let keeper_id = "pooled-person" in
  let keeper = "kp-pooled-person" in
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id ~engine_name:keeper;
  let reads headers = admits ~keeper ~scope:Ctx.Private_read headers in
  let answered readers record =
    Printf.sprintf {|{"keeper_id":"%s","readers":"%s","record":"%s"}|} keeper_id readers record
  in
  let owner = Masc_test_rbac_fixture.worker_headers fx in
  let admin = Masc_test_rbac_fixture.admin_headers fx in
  let service = Masc_test_rbac_fixture.service_headers fx.service_credential in
  check bool "its owner reads it" true (reads owner);
  check bool "alone: the Admin session does not" false (reads admin);
  check bool "alone: a service credential does not" false (reads service);
  check (pair int string) "its owner puts it in the pool"
    (200, answered "shared_pool" "set")
    (set_readers fx ~by:fx.worker_user_id keeper_id "shared_pool");
  check (pair int string) "again, nothing is written"
    (200, answered "shared_pool" "existing")
    (set_readers fx ~by:fx.worker_user_id keeper_id "shared_pool");
  check bool "pool: the Admin session reads it" true (reads admin);
  check bool "pool: a service credential reads it" true (reads service);
  check bool "pool: the Admin's all-effects PAT reads it" true
    (reads (Masc_test_rbac_fixture.pat_headers fx.admin_pat));
  check bool "pool: a Player does not" false
    (reads (Masc_test_rbac_fixture.player_session_headers fx));
  (* A Player and a PAT without Read_state never reach the judgment through a
     route, since Read_auth refuses them first, so the judgment is asked
     directly with the Admin session's caller changed. *)
  (match decide ~keeper ~scope:Ctx.Private_read admin with
   | Error (_ : Server_auth_gate_wrappers.keeper_access_refusal) ->
     fail "pool: the Admin session was refused"
   | Ok (caller, state) ->
     let judged (who : Masc.Auth_gate.authenticated) = Ctx.can_read_keeper_private ~state who ~keeper in
     let player =
       { caller with
         Masc.Auth_gate.principal = Authz_types.Principal.Human fx.player_user_id
       ; role = Masc_domain.Player
       }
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
     check bool "judged: the Admin session reads it" true (judged caller);
     check bool "judged: a Player does not" false (judged player);
     check bool "judged: a PAT without Read_state does not" false (judged without_read_state);
     (* An owner held by a disable the store gave up is still active in the
        log, but acts no more, so the Keeper leaves the pool. *)
     let held_owner =
       match Authz_record.Hash.of_hex (String.make 64 'a') with
       | None -> fail "fixture digest refused"
       | Some aborted ->
         (match
            Authz_state.held_of_intent
              { Authz_external_store.previous_record_hash = Authz_record.Hash.genesis
              ; intended_next_record_digest = aborted
              ; change =
                  Authz_external_store.Change.Authz
                    { event = Authz_external_store.Change.Disable
                    ; subject =
                        Authz_records.Subject.Principal
                          (Authz_types.Principal.Human fx.worker_user_id)
                    }
              }
          with
          | Some held -> Authz_state.hold_revocations state [ held ]
          | None -> fail "a disable reduces nothing")
     in
     check bool "judged: a held owner's Keeper leaves the pool" false
       (Ctx.can_read_keeper_private ~state:held_owner caller ~keeper));
  check bool "pool: the Admin session sends it no turn" false
    (admits ~keeper ~meth:`POST ~scope:Ctx.Private_mutate
       (Masc_test_rbac_fixture.admin_headers ~unsafe:true fx));
  check int "an Admin does not take another person's Keeper out" 404
    (fst (set_readers fx ~by:fx.admin_user_id keeper_id "owner_only"));
  check int "a label that is not one of the readers" 400
    (fst (set_readers fx ~by:fx.worker_user_id keeper_id "everyone"));
  check (pair int string) "its owner takes it out"
    (200, answered "owner_only" "set")
    (set_readers fx ~by:fx.worker_user_id keeper_id "owner_only");
  check bool "out: the Admin session reads it no more" false (reads admin);
  check (pair int string) "its owner puts it back"
    (200, answered "shared_pool" "set")
    (set_readers fx ~by:fx.worker_user_id keeper_id "shared_pool");
  (* A Member who does not own a Keeper reads it once its owner shares it. *)
  let admins_keeper_id = "pooled-admin" in
  let admins_keeper = "kp-pooled-admin" in
  Masc_test_rbac_fixture.create_person_keeper
    fx
    ~owner:fx.admin_user_id
    ~keeper_id:admins_keeper_id
    ~engine_name:admins_keeper;
  let member_reads () = admits ~keeper:admins_keeper ~scope:Ctx.Private_read owner in
  check bool "alone: a Member does not read the Admin's Keeper" false (member_reads ());
  check int "the Admin puts their own Keeper in the pool" 200
    (fst (set_readers fx ~by:fx.admin_user_id admins_keeper_id "shared_pool"));
  check bool "pool: a Member who does not own it reads it" true (member_reads ());
  commit_as_admin
    fx
    ~kind:Authz_record.Kind.Principal
    (Authz_principal_event.to_body (Authz_principal_event.Disabled { user_id = fx.worker_user_id }));
  check bool "a disabled owner's Keeper leaves the pool" false (reads admin);
  check int "and a disabled owner writes no readers change" 403
    (fst (set_readers fx ~by:fx.worker_user_id keeper_id "owner_only"))
;;

(* RFC keeper-events-reach-their-readers D7: a Person Keeper's turn asks as
   its owner, a person. The owner's own Keepers take the owner's scopes, a
   Keeper in the shared pool is read when the owner's role holds
   CanReadState, and nothing else is true, an Admin owner included. *)
let current_state (fx : Masc_test_rbac_fixture.t) =
  match Authz_zone.read fx.zone with
  | Ok trusted -> (trusted :> Authz_zone.snapshot).Authz_zone.state
  | Error (_ : Authz_zone.uncertain) -> fail "the zone is uncertain"
;;

let turn_of name =
  match Authz_types.Engine_name.of_string name with
  | Ok engine_name -> Masc.Keeper_access.Person_keeper_turn engine_name
  | Error (_ : Authz_id.error) -> failf "%s is not an engine name" name
;;

let test_a_person_keepers_turn_asks_as_its_owner () =
  (with_pool (Published (keeper_readers "admins")) @@ fun fx ->
   let create ~owner keeper_id =
     Masc_test_rbac_fixture.create_person_keeper fx ~owner ~keeper_id ~engine_name:("kp-" ^ keeper_id)
   in
   create ~owner:fx.worker_user_id "turn-a";
   create ~owner:fx.worker_user_id "turn-b";
   create ~owner:fx.admin_user_id "turn-admin";
   let judge caller scope keeper =
     Masc.Keeper_access.check ~state:(current_state fx) ~caller ~scope ~keeper
   in
   let a = turn_of "kp-turn-a" in
   check bool "a turn reads its owner's other Keeper" true (judge a Ctx.Private_read "kp-turn-b");
   check bool "sends it a turn" true (judge a Ctx.Private_mutate "kp-turn-b");
   check bool "and stops it" true (judge a Ctx.Sandbox_or_stop "kp-turn-b");
   check bool "but is not its operator" false (judge a Ctx.Operator_admin "kp-turn-b");
   check bool "it does not read another person's Keeper" false
     (judge a Ctx.Private_read "kp-turn-admin");
   check int "the Admin puts their Keeper in the pool" 200
     (fst (set_readers fx ~by:fx.admin_user_id "turn-admin" "shared_pool"));
   check bool "it reads another person's Keeper in the pool" true
     (judge a Ctx.Private_read "kp-turn-admin");
   check bool "but sends it no turn" false (judge a Ctx.Private_mutate "kp-turn-admin");
   check bool "it does not read an Operator Keeper under admins" false
     (judge a Ctx.Private_read operator_keeper);
   let admins_turn = turn_of "kp-turn-admin" in
   check bool "an Admin's Keeper's turn is not an Admin session" false
     (judge admins_turn Ctx.Private_read operator_keeper);
   check bool "nor moves an Operator Keeper" false
     (judge admins_turn Ctx.Private_mutate operator_keeper);
   let op_turn = Masc.Keeper_access.Operator_keeper_turn in
   check bool "an Operator Keeper's turn reads Operator Keeper" true
     (judge op_turn Ctx.Private_read operator_keeper);
   check bool "an Operator Keeper's turn mutates Operator Keeper" true
     (judge op_turn Ctx.Private_mutate operator_keeper);
   check bool "an Operator Keeper's turn stops Operator Keeper" true
     (judge op_turn Ctx.Sandbox_or_stop operator_keeper);
   check bool "an Operator Keeper's turn administers Operator Keeper" true
     (judge op_turn Ctx.Operator_admin operator_keeper);
   check bool "an Operator Keeper's turn does not read unpooled Person Keeper" false
     (judge op_turn Ctx.Private_read "kp-turn-a");
   check bool "an Operator Keeper's turn does not mutate unpooled Person Keeper" false
     (judge op_turn Ctx.Private_mutate "kp-turn-a");
   check bool "an Operator Keeper's turn stops unpooled Person Keeper" true
     (judge op_turn Ctx.Sandbox_or_stop "kp-turn-a");
   check bool "an Operator Keeper's turn is not operator of Person Keeper" false
     (judge op_turn Ctx.Operator_admin "kp-turn-a");
   check bool "an Operator Keeper's turn reads pooled Person Keeper" true
     (judge op_turn Ctx.Private_read "kp-turn-admin");
   check bool "an Operator Keeper's turn does not mutate pooled Person Keeper" false
     (judge op_turn Ctx.Private_mutate "kp-turn-admin");
   check bool "an Operator Keeper's turn stops pooled Person Keeper" true
     (judge op_turn Ctx.Sandbox_or_stop "kp-turn-admin");
   check bool "an Operator Keeper's turn reaches no unregistered Keeper" false
     (judge op_turn Ctx.Private_read "kp-never-made");
   check bool "an unresolved turn passes nothing" false
     (judge Masc.Keeper_access.Unresolved_turn Ctx.Private_read "kp-turn-b");
   check bool "a turn named for an Operator Keeper is no person's" false
     (judge (turn_of operator_keeper) Ctx.Private_read "kp-turn-b");
   (* The owner's role decides the pool: a Player holds no CanReadState, so
      its Keeper's turn reads no pooled Keeper the Worker's turn reads. *)
   create ~owner:fx.player_user_id "turn-player";
   check bool "a Player's Keeper's turn does not read a pooled Keeper" false
     (judge (turn_of "kp-turn-player") Ctx.Private_read "kp-turn-admin");
   check bool "an Admin's Keeper's turn does not stop another person's Keeper" false
     (judge admins_turn Ctx.Sandbox_or_stop "kp-turn-a");
   check bool "nor acts as its operator" false (judge admins_turn Ctx.Operator_admin "kp-turn-a");
   check bool "a turn of a Keeper no record made passes nothing" false
     (judge (turn_of "kp-never-made") Ctx.Private_read "kp-turn-b");
   check bool "a turn reaches no Keeper no record made" false
     (judge a Ctx.Private_read "kp-never-made");
   (* An owner held by a disable the store gave up is still active in the
      log, but acts no more. *)
   let held =
     match Authz_record.Hash.of_hex (String.make 64 'b') with
     | None -> fail "fixture digest refused"
     | Some aborted ->
       (match
          Authz_state.held_of_intent
            { Authz_external_store.previous_record_hash = Authz_record.Hash.genesis
            ; intended_next_record_digest = aborted
            ; change =
                Authz_external_store.Change.Authz
                  { event = Authz_external_store.Change.Disable
                  ; subject =
                      Authz_records.Subject.Principal
                        (Authz_types.Principal.Human fx.worker_user_id)
                  }
            }
        with
        | Some held -> Authz_state.hold_revocations (current_state fx) [ held ]
        | None -> fail "a disable reduces nothing")
   in
   check bool "a held owner's Keeper's turn passes nothing" false
     (Masc.Keeper_access.check ~state:held ~caller:a ~scope:Ctx.Private_read ~keeper:"kp-turn-b");
   commit_as_admin
     fx
     ~kind:Authz_record.Kind.Principal
     (Authz_principal_event.to_body (Authz_principal_event.Disabled { user_id = fx.worker_user_id }));
   check bool "a disabled owner's Keeper's turn passes nothing" false
     (judge a Ctx.Private_read "kp-turn-b"));
  with_pool (Published (keeper_readers "everyone")) @@ fun fx ->
  Masc_test_rbac_fixture.create_person_keeper
    fx ~owner:fx.worker_user_id ~keeper_id:"turn-everyone" ~engine_name:"kp-turn-everyone";
  let judge scope =
    Masc.Keeper_access.check
      ~state:(current_state fx)
      ~caller:(turn_of "kp-turn-everyone")
      ~scope
      ~keeper:operator_keeper
  in
  check bool "everyone: a Member's Keeper's turn reads an Operator Keeper" true (judge Ctx.Private_read);
  check bool "everyone: and sends it no turn" false (judge Ctx.Private_mutate)
;;

(* The routes judge with the caller the request binds: a route that read for
   everyone would show a Member the Operator Keeper's run under
   "admins". *)
let fusion_run_id = "operator-pool-run"

let keeper_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String name; "trace_id", `String ("trace-" ^ name) ])
  with
  | Ok meta -> meta
  | Error detail -> failf "meta fixture %s: %s" name detail
;;

(* One request through [router] over an HTTP/1 connection: the status and the
   JSON body. The request names no encoding, so the body is plain JSON. *)
let send_json ~router ~headers ?(meth = "GET") ?(body = "") path =
  Server_request_authority.with_current (loopback ()) (fun () ->
    let output = Buffer.create 1024 in
    let connection =
      Httpun.Server_connection.create (fun reqd ->
        Masc.Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd)
          (Masc.Http_reqd.of_httpun reqd))
    in
    let raw_request =
      Printf.sprintf "%s %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%sContent-Length: %d\r\n\r\n%s"
        meth path
        (String.concat "" (List.map (fun (name, value) -> name ^ ": " ^ value ^ "\r\n") headers))
        (String.length body) body
    in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw_request) raw_request in
    ignore
      (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input)
       : int);
    let rec drain () =
      match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let written =
          List.fold_left
            (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
               Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
               total + iov.len)
            0
            iovecs
        in
        Httpun.Server_connection.report_write_result connection (`Ok written);
        drain ()
      | `Yield | `Close _ -> ()
    in
    drain ();
    let raw = Buffer.contents output in
    let status = int_of_string (List.nth (String.split_on_char ' ' raw) 1) in
    let rec body_start index =
      if index + 4 > String.length raw
      then failf "no HTTP body: %s" raw
      else if String.equal (String.sub raw index 4) "\r\n\r\n"
      then index + 4
      else body_start (index + 1)
    in
    let start = body_start 0 in
    status, Yojson.Safe.from_string (String.sub raw start (String.length raw - start)))
;;

(* The dashboard and Keeper routes over a workspace whose registry holds the
   Operator Keeper, with the runtime configuration published first. *)
let with_routes publication use =
  with_runtime @@ fun path ->
  publish_or_clear path publication;
  Masc_test_deps.with_process_env Env_config_core.base_path_env_key None @@ fun () ->
  Masc_test_deps.with_process_env Env_config_core.config_dir_env_key None @@ fun () ->
  let base_path = Filename.temp_dir "keeper-readers-routes-" "" in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Config_dir_resolver.reset ();
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Config_dir_resolver.reset ();
      Masc.Board_dispatch.reset_for_test ();
      Masc.Board.reset_global_for_test ();
      Fs_compat.clear_fs ();
      remove_tree base_path)
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Eio.Switch.run @@ fun sw ->
       Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ operator_keeper ]
       @@ fun fx ->
       let state = Masc.Mcp_server.For_testing.create_state ~base_path in
       let config = Masc.Mcp_server.workspace_config state in
       ignore (Masc.Workspace.init config ~agent_name:None : string);
       Server_auth.For_testing.restore_server_state (Some state);
       let workspace = config.Masc.Workspace.base_path in
       Masc.Board.reset_global_for_test ();
       Masc.Board_dispatch.reset_for_test ();
       Result.get_ok
         (Masc.Board_dispatch.init_jsonl ~base_path:workspace
            ~recipient_lookup:Masc.Recipient_lookup.none_declared ());
       Fun.protect
         ~finally:(fun () ->
           Masc.Keeper_registry.For_testing.unregister ~base_path:workspace operator_keeper)
         (fun () ->
            ignore
              (Masc.Keeper_registry.For_testing.register ~base_path:workspace operator_keeper
                 (keeper_meta operator_keeper)
               : Masc.Keeper_registry.registry_entry);
            let clock = Eio.Stdenv.clock env in
            let router =
              Masc.Http_server_eio.Router.create ()
              |> Server_routes_http_routes_dashboard.add_routes ~sw ~clock
              |> Server_routes_http_routes_keepers.add_routes ~sw ~clock
            in
            use ~router fx))
;;

let test_the_routes_read_with_the_request_caller () =
  Fusion_run_registry.register_running (Fusion_run_registry.global ()) ~run_id:fusion_run_id
    ~keeper:operator_keeper ~preset:"test" ~roster:Fusion_types.preset_roster
    ~topology:Fusion_types.Simple ~started_at:1.0;
  let listed_runs ~router headers =
    let status, body = send_json ~router ~headers "/api/v1/dashboard/fusion-runs" in
    check int "the fusion run list answers" 200 status;
    Yojson.Safe.Util.(
      body |> member "runs" |> to_list |> List.map (fun run -> run |> member "run_id" |> to_string))
  in
  let run_status ~router headers =
    fst (send_json ~router ~headers ("/api/v1/dashboard/fusion-runs/" ^ fusion_run_id))
  in
  with_routes (Published (keeper_readers "admins")) (fun ~router fx ->
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    let member = Masc_test_rbac_fixture.worker_headers fx in
    check (list string) "admins: the Admin session lists the run" [ fusion_run_id ]
      (listed_runs ~router admin);
    check int "admins: the Admin session reads the run" 200 (run_status ~router admin);
    check (list string) "admins: a Member lists no run" [] (listed_runs ~router member);
    check int "admins: a Member does not find the run" 404 (run_status ~router member));
  with_routes (Published (keeper_readers "everyone")) (fun ~router fx ->
    let member = Masc_test_rbac_fixture.worker_headers fx in
    check (list string) "everyone: a Member lists the run" [ fusion_run_id ]
      (listed_runs ~router member);
    check int "everyone: a Member reads the run" 200 (run_status ~router member))
;;

(* A turn over HTTP goes through chat/stream or an AG-UI run. Neither route
   looks at the method, so the Keeper judgment itself refuses a PAT without
   [Manage_own_keeper]. The PAT holds [Use_tool], so each route's tool gate
   lets it through to that judgment, and the refusal names the judgment. *)
let test_a_pat_without_manage_own_keeper_sends_no_turn_over_http () =
  with_routes (Published (keeper_readers "admins")) (fun ~router fx ->
    let pat =
      Masc_test_rbac_fixture.pat_headers
        (issue_pat
           fx
           ~owner:fx.admin_user_id
           Authz_types.Effect.[ Read_state; Use_tool; Manage_operator_keeper ])
    in
    let post path body =
      send_json
        ~router
        ~headers:(("Content-Type", "application/json") :: pat)
        ~meth:"POST"
        ~body
        path
    in
    let refused_by_the_judgment (status, body) =
      status = 403
      && Yojson.Safe.Util.(body |> member "error" |> to_string_option)
         = Some "caller is not authorized for this Keeper"
    in
    let turn =
      Yojson.Safe.to_string
        (`Assoc
            [ "name", `String operator_keeper
            ; "message", `String "hi"
            ; "request_id", `String "req-operator-pat-turn"
            ])
    in
    check bool "chat/stream refuses the turn" true
      (refused_by_the_judgment (post "/api/v1/keepers/chat/stream" turn));
    check bool "an AG-UI run refuses it" true
      (refused_by_the_judgment
         (post (Server_routes_http_agui_run.path_prefix ^ operator_keeper) "{}")))
;;

let test_a_member_without_can_read_state_leaves_the_pool () =
  with_pool (Published (keeper_readers "everyone")) @@ fun fx ->
  let worker_headers = Masc_test_rbac_fixture.worker_headers fx in
  let worker_pat_headers = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
  let admin_headers = Masc_test_rbac_fixture.admin_headers fx in
  let service_headers = Masc_test_rbac_fixture.service_headers fx.service_credential in
  Masc_test_rbac_fixture.create_person_keeper
    fx
    ~owner:fx.worker_user_id
    ~keeper_id:"worker-ps"
    ~engine_name:"kp-worker-ps";
  let worker_binding =
    match decide ~scope:Ctx.Private_read worker_headers with
    | Ok (caller, (_ : Authz_state.t)) -> caller.Masc.Auth_gate.binding
    | Error (_ : Server_auth_gate_wrappers.keeper_access_refusal) ->
      fail "unattached worker should read operator keeper under everyone"
  in
  let admin_binding =
    match decide ~scope:Ctx.Private_read admin_headers with
    | Ok (caller, (_ : Authz_state.t)) -> caller.Masc.Auth_gate.binding
    | Error (_ : Server_auth_gate_wrappers.keeper_access_refusal) ->
      fail "admin should read operator keeper"
  in
  check bool "unattached Member reads Operator Keeper under everyone" true (reads worker_headers);
  check bool "unattached Member Person Keeper turn reads Operator Keeper" true
    (Masc.Keeper_access.check
       ~state:(current_state fx)
       ~caller:(turn_of "kp-worker-ps")
       ~scope:Ctx.Private_read
       ~keeper:operator_keeper);
  check bool "unattached Member binding holds CanPlayMachine" true
    (Server_auth_context.multi_account_binding_active
       ~permission:Masc_domain.CanPlayMachine
       worker_binding);
  let ps_id =
    match Authz_types.Permission_set_id.of_string "ps-tasks-only" with
    | Ok id -> id
    | Error (_ : Authz_id.error) -> fail "valid ps id"
  in
  let ps_name =
    match Authz_permission_set_event.Name.of_string "tasks only" with
    | Ok name -> name
    | Error (_ : Authz_permission_set_event.Name.error) -> fail "valid ps name"
  in
  commit_as_admin
    fx
    ~kind:Authz_record.Kind.Permission_set
    (Authz_permission_set_event.to_body
       (Authz_permission_set_event.Created
          { permission_set_id = ps_id
          ; definition =
              { name = ps_name
              ; permissions =
                  Authz_permission_set_event.Permissions.of_list [ Masc_domain.CanAddTask ]
              ; scope =
                  { runtimes = Authz_types.Runtime_scope.all
                  ; allowed_effects = Authz_types.Effect_scope.all
                  }
              }
          }));
  commit_as_admin
    fx
    ~kind:Authz_record.Kind.Permission_set_attachment
    (Authz_permission_set_attachment_event.to_body
       (Authz_permission_set_attachment_event.Attached
          { user_id = fx.worker_user_id; permission_set_id = ps_id }));
  check bool "narrowed Member without CanReadState does not read Operator Keeper" false
    (reads worker_headers);
  check bool "narrowed Member PAT without CanReadState does not read Operator Keeper" false
    (reads worker_pat_headers);
  check bool "narrowed Member Person Keeper turn does not read Operator Keeper" false
    (Masc.Keeper_access.check
       ~state:(current_state fx)
       ~caller:(turn_of "kp-worker-ps")
       ~scope:Ctx.Private_read
       ~keeper:operator_keeper);
  check bool "narrowed Member binding loses CanPlayMachine" false
    (Server_auth_context.multi_account_binding_active
       ~permission:Masc_domain.CanPlayMachine
       worker_binding);
  check bool "unattached Admin still reads Operator Keeper" true (reads admin_headers);
  check bool "unattached Admin binding still holds CanPlayMachine" true
    (Server_auth_context.multi_account_binding_active
       ~permission:Masc_domain.CanPlayMachine
       admin_binding);
  check bool "service credential still reads Operator Keeper" true (reads service_headers)
;;

(* RFC keeper-events-reach-their-readers D7 layer 9b: MCP Names_keeper tools,
   masc_agent_timeline split, canonical Keeper_name parsing, masc://keepers
   memory resources, PAT effects (HTTP MCP, stdio, HTTP Person Keeper turn
   routes), and CanAdmin for allow_unregistered_keeper. *)
let with_mcp_workspace publication use =
  with_runtime @@ fun path ->
  publish_or_clear path publication;
  Masc_test_deps.with_process_env Env_config_core.base_path_env_key None @@ fun () ->
  Masc_test_deps.with_process_env Env_config_core.config_dir_env_key None @@ fun () ->
  let base_path = Filename.temp_dir "keeper-readers-mcp-" "" in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  let was_ready = Eio_guard.is_ready () in
  Eio_guard.enable ();
  Config_dir_resolver.reset ();
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Config_dir_resolver.reset ();
      Masc.Board_dispatch.reset_for_test ();
      Masc.Board.reset_global_for_test ();
      Fs_compat.clear_fs ();
      if not was_ready then Eio_guard.disable ();
      remove_tree base_path)
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       let clock = Eio.Stdenv.clock env in
       Eio.Switch.run @@ fun sw ->
       Eio_context.with_test_env
         ~sw
         ~net:(Eio.Stdenv.net env)
         ~clock
         ~mono_clock:(Eio.Stdenv.mono_clock env)
       @@ fun () ->
       Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ operator_keeper ]
       @@ fun fx ->
       let state = Masc.Mcp_server.For_testing.create_state ~base_path in
       let config = Masc.Mcp_server.workspace_config state in
       ignore (Masc.Workspace.init config ~agent_name:None : string);
       Server_auth.For_testing.restore_server_state (Some state);
       let workspace = config.Masc.Workspace.base_path in
       Masc.Board.reset_global_for_test ();
       Masc.Board_dispatch.reset_for_test ();
       Result.get_ok
         (Masc.Board_dispatch.init_jsonl
            ~base_path:workspace
            ~recipient_lookup:Masc.Recipient_lookup.none_declared
            ());
       let member_keeper = "kp-member-own" in
       let admin_keeper = "kp-admin-own" in
       Masc_test_rbac_fixture.create_person_keeper
         fx ~owner:fx.worker_user_id ~keeper_id:"member-own" ~engine_name:member_keeper;
       Masc_test_rbac_fixture.create_person_keeper
         fx ~owner:fx.admin_user_id ~keeper_id:"admin-own" ~engine_name:admin_keeper;
       let keepers = [ operator_keeper; member_keeper; admin_keeper ] in
       List.iter
         (fun name ->
            (* A keeper nothing declares is not configured (#36066, audit F386):
               the profile loader answers [Declaration_not_found] before any
               meta snapshot is read, so a keeper-memory resource read fails
               with "Keeper readership metadata unavailable" instead of
               exercising the readership gate this suite is here to measure.
               A running server declares each Keeper under the one path
               [Config_dir_resolver] spells; the fixture does the same. *)
            Masc_test_deps.declare_fixture_keeper
              ~base_path:workspace
              ~sandbox_profile:(Some (Masc_test_deps.fixture_sandbox_profile ()))
              ~sandbox_image:"base"
              name;
            let meta = keeper_meta name in
            (match Masc.Keeper_meta_store.replace_snapshot config meta with
             | Ok () -> ()
             | Error detail -> failf "replace_snapshot %s: %s" name detail);
            ignore
              (Masc.Keeper_registry.For_testing.register ~base_path:workspace name meta
               : Masc.Keeper_registry.registry_entry))
         keepers;
       (* A running server reads Keeper owners from the inventory the runtime
          bootstrap installs (server_runtime_bootstrap calls install_from_store).
          Without it masc_keeper_delegate_list answers owner_unavailable, which
          says nothing about the gate this suite is here to exercise. Other
          suites that drive the same store install it the same way. *)
       (match Masc.Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok _ -> ()
        | Error detail ->
          failf "install owner inventory: %s"
            (Masc.Keeper_owner_registry.install_error_to_string detail));
       Masc.Keeper_chat_store.append_user_message
         ~base_dir:workspace ~keeper_name:member_keeper ~content:"secret-member-chat" ();
       Masc.Keeper_chat_store.append_user_message
         ~base_dir:workspace ~keeper_name:operator_keeper ~content:"secret-operator-chat" ();
       Masc.Keeper_chat_store.append_user_message
         ~base_dir:workspace ~keeper_name:admin_keeper ~content:"secret-admin-chat" ();
       let router =
         Masc.Http_server_eio.Router.create ()
         |> Server_routes_http_routes_dashboard.add_routes ~sw ~clock
         |> Server_routes_http_routes_keepers.add_routes ~sw ~clock
       in
       Fun.protect
         ~finally:(fun () ->
           List.iter (Masc.Keeper_registry.For_testing.unregister ~base_path:workspace) keepers)
         (fun () ->
            use ~env ~sw ~clock ~config ~state ~router ~member_keeper ~admin_keeper fx))
;;

let admit_mcp_caller (fx : Masc_test_rbac_fixture.t) headers =
  let req = Httpun.Request.create ~headers:(Httpun.Headers.of_list headers) `POST "/mcp" in
  let gate_req =
    Server_auth_gate_wrappers.gate_request
      ~forbid_query_token:true
      ~request_authority:(loopback ())
      req
  in
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok t -> t
    | Error (_ : Authz_zone.uncertain) -> fail "zone read failed"
  in
  match Masc.Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) Masc.Route_access.Read_auth gate_req with
  | Ok (Masc.Auth_gate.Authenticated caller) ->
    let binding_id =
      match caller.Masc.Auth_gate.binding with
      | Masc.Auth_gate.Session id -> Authz_types.Session_id.to_string id
      | Masc.Auth_gate.Pat id -> Authz_types.Pat_id.to_string id
      | Masc.Auth_gate.Service_credential id -> Authz_types.Service_credential_id.to_string id
      | Masc.Auth_gate.Player_credential id -> Authz_types.Player_credential_id.to_string id
    in
    let sender =
      Auth.request_principal_of_auth_gate
        ~agent_name:(Ctx.actor_of_principal caller.Masc.Auth_gate.principal)
        ~role:(Ctx.effective_tool_role caller)
        ~pat_binding:caller.Masc.Auth_gate.pat_binding
        ~narrowing:caller.Masc.Auth_gate.narrowing
        ~binding_id
    in
    sender, Masc.Keeper_access.Caller caller
  | Ok (Masc.Auth_gate.Anonymous | Masc.Auth_gate.Judged_by_route) ->
    fail "expected authenticated MCP caller"
  | Error reason -> fail (Masc.Auth_gate.reason_to_string reason)
;;

let jsonrpc_tool_call name arguments =
  `Assoc
    [ "jsonrpc", `String "2.0"
    ; "id", `Int 1
    ; "method", `String "tools/call"
    ; "params", `Assoc [ "name", `String name; "arguments", arguments ]
    ]
;;

let jsonrpc_resource_read uri =
  `Assoc
    [ "jsonrpc", `String "2.0"
    ; "id", `Int 2
    ; "method", `String "resources/read"
    ; "params", `Assoc [ "uri", `String uri ]
    ]
;;

let call_mcp ~clock ~sw ~state fx headers req_json =
  let sender, keeper_caller = admit_mcp_caller fx headers in
  Masc.Mcp_server_eio.handle_request
    ~clock ~sw ~sender ~keeper_caller state (Yojson.Safe.to_string req_json)
;;

let call_stdio ~env ~sw ~state (fx : Masc_test_rbac_fixture.t) ~pat req_json =
  let auth_token = Authz_credential_token.Pat.to_string pat in
  let input, input_writer = Eio_unix.pipe sw in
  let output, output_writer = Eio_unix.pipe sw in
  let stdio_env : Eio_unix.Stdenv.base =
    object
      method stdin = input
      method stdout = output_writer
      method stderr = env#stderr
      method net = env#net
      method domain_mgr = env#domain_mgr
      method process_mgr = env#process_mgr
      method clock = env#clock
      method mono_clock = env#mono_clock
      method fs = env#fs
      method cwd = env#cwd
      method secure_random = env#secure_random
      method debug = env#debug
      method backend_id = env#backend_id
    end
  in
  let finished, finish = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Fun.protect
      ~finally:(fun () ->
        Eio.Flow.close output_writer;
        Eio.Promise.resolve finish ())
      (fun () ->
         Masc.Mcp_server_eio.run_stdio ~zone:fx.zone ~auth_token ~sw ~env:stdio_env state));
  (* One Buf_read over the server's stdout for the whole call: a fresh reader
     per message could take the next message's bytes with it. *)
  let reader = Eio.Buf_read.of_flow output ~max_size:(1024 * 1024) in
  let write json = Eio.Flow.copy_string (Yojson.Safe.to_string json ^ "\n") input_writer in
  let read_reply () = Yojson.Safe.from_string (Eio.Buf_read.line reader) in
  (* The stdio door opens in [Awaiting_initialize]: a bare [tools/call] first
     line is answered with -32602 "missing, duplicate or invalid params._meta"
     by the transport admission, before the tool and before any Keeper
     judgment. A real client opens with the handshake, so this helper does the
     same: [initialize], [notifications/initialized], then the call. The
     10s deadline keeps a server that never answers from hanging the suite. *)
  Eio.Time.with_timeout_exn env#clock 10.0 (fun () ->
    let initialize =
      `Assoc
        [ "jsonrpc", `String "2.0"
        ; "id", `Int 0
        ; "method", `String "initialize"
        ; "params",
          `Assoc
            [ "protocolVersion", `String "2025-06-18"
            ; "capabilities", `Assoc []
            ; "clientInfo", `Assoc [ "name", `String "keeper-readers-fixture"; "version", `String "0" ]
            ]
        ]
    in
    write initialize;
    let handshake = read_reply () in
    (match Yojson.Safe.Util.member "result" handshake with
     | `Null ->
       failf "stdio initialize failed: %s" (Yojson.Safe.to_string handshake)
     | `Assoc _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> ());
    write (`Assoc [ "jsonrpc", `String "2.0"; "method", `String "notifications/initialized" ]);
    write req_json;
    let reply = read_reply () in
    Eio.Flow.close input_writer;
    Eio.Promise.await finished;
    (* The handshake reply is never the tool's answer. *)
    reply)
;;

let mcp_is_error resp =
  let open Yojson.Safe.Util in
  member "error" resp <> `Null
  || member "result" resp |> member "isError" = `Bool true
;;

let mcp_error_code resp =
  (* A success response has no "error" member at all: [member "error"] is
     `Null and digging "code" out of it raises. No error means no code. *)
  Yojson.Safe.Util.(
    match member "error" resp with
    | `Null -> None
    | err -> member "code" err |> to_int_option)
;;

let mcp_has_text resp sub =
  String_util.contains_substring (Yojson.Safe.to_string resp) sub
;;

let denied_keeper_text = "caller is not authorized for this Keeper"
let lacks_own_keeper_text = Masc.Auth_gate.reason_to_string Masc.Auth_gate.Pat_scope_lacks_own_keeper

let msg_args name = `Assoc [ "name", `String name; "message", `String "hello" ]
let delegate_args target = `Assoc [ "target", `String target; "prompt", `String "do work" ]
let delegate_list_args target = `Assoc [ "target", `String target ]
let sandbox_start_args name = `Assoc [ "name", `String name; "timeout_sec", `Float 10.0 ]
let timeline_args agent_name = `Assoc [ "agent_name", `String agent_name ]

let schedule_args ?(allow_unregistered = false) keeper_name =
  `Assoc
    ([ "keeper_name", `String keeper_name
     ; "message", `String "wake"
     ; "due_in_sec", `Int 600
     ; "recurrence_kind", `String "one_shot"
     ]
     @ if allow_unregistered then [ "allow_unregistered_keeper", `Bool true ] else [])
;;

let test_mcp_names_keeper_member_and_canonicalization () =
  with_mcp_workspace (Published (keeper_readers "admins"))
    (fun ~env:_ ~sw ~clock ~config:_ ~state ~router:_ ~member_keeper ~admin_keeper fx ->
       let call = call_mcp ~clock ~sw ~state fx in
       let member_session = Masc_test_rbac_fixture.worker_headers ~unsafe:true fx in
       let member_pat = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
       let admin_session = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
       List.iter
         (fun (label, headers) ->
            List.iter
              (fun (tool, args) ->
                 let r = call headers (jsonrpc_tool_call tool args) in
                 check bool (label ^ " refused on operator " ^ tool) true
                   (mcp_is_error r && mcp_has_text r denied_keeper_text))
              [ "masc_keeper_msg", msg_args operator_keeper
              ; "masc_keeper_delegate", delegate_args operator_keeper
              ; "masc_keeper_sandbox_start", sandbox_start_args operator_keeper
              ; "masc_agent_timeline", timeline_args operator_keeper
              ; "masc_agent_timeline", timeline_args admin_keeper
              ];
            let own_list = call headers (jsonrpc_tool_call "masc_keeper_delegate_list" (delegate_list_args member_keeper)) in
            check bool (label ^ " reads own delegate list") false (mcp_is_error own_list);
            let own_tl = call headers (jsonrpc_tool_call "masc_agent_timeline" (timeline_args member_keeper)) in
            check bool (label ^ " reads own timeline") false (mcp_is_error own_tl);
            check bool (label ^ " own timeline includes chat") true (mcp_has_text own_tl "secret-member-chat");
            let own_msg = call headers (jsonrpc_tool_call "masc_keeper_msg" (msg_args member_keeper)) in
            check bool (label ^ " own msg passes Keeper auth") false
              (mcp_has_text own_msg denied_keeper_text || mcp_has_text own_msg lacks_own_keeper_text);
            let plain_tl = call headers (jsonrpc_tool_call "masc_agent_timeline" (timeline_args "plain-workspace-agent")) in
            check bool (label ^ " non-keeper timeline allowed") false (mcp_is_error plain_tl);
            check bool (label ^ " non-keeper timeline has no keeper chat") false
              (mcp_has_text plain_tl "secret-"))
         [ "member session", member_session; "member PAT", member_pat ];
       (* Uncanonical names: whitespace / uppercase refused on Keeper-selecting tools,
          and never load Keeper chat on masc_agent_timeline. *)
       List.iter
         (fun bad ->
            let r_msg = call member_session (jsonrpc_tool_call "masc_keeper_msg" (msg_args bad)) in
            check bool ("invalid keeper name refused on msg: " ^ bad) true
              (mcp_is_error r_msg && mcp_has_text r_msg "invalid keeper name");
            let r_del = call member_session (jsonrpc_tool_call "masc_keeper_delegate" (delegate_args bad)) in
            check bool ("invalid keeper name refused on delegate: " ^ bad) true
              (mcp_is_error r_del && mcp_has_text r_del "invalid keeper name");
            let r_sch = call member_session (jsonrpc_tool_call "masc_schedule_create" (schedule_args bad)) in
            check bool ("invalid keeper name refused on schedule: " ^ bad) true
              (mcp_is_error r_sch && mcp_has_text r_sch "invalid keeper name"))
         [ " " ^ member_keeper; member_keeper ^ " "; String.uppercase_ascii member_keeper ];
       List.iter
         (fun bad ->
            let tl = call member_session (jsonrpc_tool_call "masc_agent_timeline" (timeline_args bad)) in
            check bool ("uncanonical timeline falls into agent: " ^ bad) false (mcp_is_error tl);
            check bool ("uncanonical timeline leaks no keeper chat: " ^ bad) false
              (mcp_has_text tl "secret-member-chat"))
         [ String.uppercase_ascii member_keeper; " " ^ member_keeper ^ " " ];
       let dup_msg =
         call member_session
           (jsonrpc_tool_call
              "masc_keeper_msg"
              (`Assoc
                  [ "name", `String member_keeper
                  ; "name", `String operator_keeper
                  ; "message", `String "smuggle"
                  ]))
       in
       check bool "duplicate keeper argument is refused" true
         (mcp_is_error dup_msg && mcp_has_text dup_msg "duplicate argument");
       (* Multi-account MCP memory resources. *)
       let read_res headers uri = call headers (jsonrpc_resource_read uri) in
       check (option int) "member reads own memory" None
         (mcp_error_code (read_res member_session ("masc://keepers/" ^ member_keeper ^ "/memory")));
       check (option int) "member reads own memory health" None
         (mcp_error_code (read_res member_session ("masc://keepers/" ^ member_keeper ^ "/memory/health")));
       check (option int) "member refused on operator memory" (Some (-32007))
         (mcp_error_code (read_res member_session ("masc://keepers/" ^ operator_keeper ^ "/memory")));
       check (option int) "member refused on other person memory" (Some (-32007))
         (mcp_error_code (read_res member_session ("masc://keepers/" ^ admin_keeper ^ "/memory")));
       check (option int) "admin reads operator memory" None
         (mcp_error_code (read_res admin_session ("masc://keepers/" ^ operator_keeper ^ "/memory")));
       check (option int) "admin reads operator memory health" None
         (mcp_error_code (read_res admin_session ("masc://keepers/" ^ operator_keeper ^ "/memory/health")));
       check (option int) "admin refused on unpooled member memory" (Some (-32007))
         (mcp_error_code (read_res admin_session ("masc://keepers/" ^ member_keeper ^ "/memory")));
       check (option int) "admin refused on unpooled member memory health" (Some (-32007))
         (mcp_error_code (read_res admin_session ("masc://keepers/" ^ member_keeper ^ "/memory/health")));
       check (option int) "uppercase resource name returns -32602" (Some (-32602))
         (mcp_error_code (read_res member_session ("masc://keepers/" ^ String.uppercase_ascii member_keeper ^ "/memory"))))
;;

let test_mcp_shared_pool_and_unregistered_admin () =
  with_mcp_workspace (Published (keeper_readers "everyone"))
    (fun ~env:_ ~sw ~clock ~config:_ ~state ~router:_ ~member_keeper ~admin_keeper fx ->
       let call = call_mcp ~clock ~sw ~state fx in
       let member_session = Masc_test_rbac_fixture.worker_headers ~unsafe:true fx in
       let admin_session = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
       let op_pat =
         Masc_test_rbac_fixture.pat_headers
           (issue_pat
              fx
              ~owner:fx.admin_user_id
              Authz_types.Effect.[ Read_state; Use_tool; Manage_own_keeper; Manage_operator_keeper ])
       in
       check int "admin shares own person keeper" 200
         (fst (set_readers fx ~by:fx.admin_user_id "admin-own" "shared_pool"));
       let op_tl = call member_session (jsonrpc_tool_call "masc_agent_timeline" (timeline_args operator_keeper)) in
       check bool "everyone: member reads operator timeline" false (mcp_is_error op_tl);
       check bool "everyone: operator timeline carries chat" true (mcp_has_text op_tl "secret-operator-chat");
       check (option int) "everyone: member reads operator memory" None
         (mcp_error_code (call member_session (jsonrpc_resource_read ("masc://keepers/" ^ operator_keeper ^ "/memory"))));
       let pooled_tl = call member_session (jsonrpc_tool_call "masc_agent_timeline" (timeline_args admin_keeper)) in
       check bool "pooled: member reads shared person keeper timeline" false (mcp_is_error pooled_tl);
       check bool "pooled: member cannot message operator keeper" true
         (mcp_has_text (call member_session (jsonrpc_tool_call "masc_keeper_msg" (msg_args operator_keeper))) denied_keeper_text);
       check bool "pooled: member cannot delegate to shared person keeper" true
         (mcp_has_text (call member_session (jsonrpc_tool_call "masc_keeper_delegate" (delegate_args admin_keeper))) denied_keeper_text);
       (* Unregistered keeper schedule_create requires CanAdmin (Admin session only,
          and NEVER bypasses an already-registered Person Keeper). *)
       let fresh_args = schedule_args ~allow_unregistered:true "brand-new-keeper" in
       let admin_fresh = call admin_session (jsonrpc_tool_call "masc_schedule_create" fresh_args) in
       check bool "admin session schedules unregistered keeper (passes auth)" false
         (mcp_has_text admin_fresh denied_keeper_text);
       check bool "member refused unregistered schedule" true
         (mcp_has_text (call member_session (jsonrpc_tool_call "masc_schedule_create" fresh_args)) denied_keeper_text);
       check bool "admin PAT refused unregistered schedule" true
         (mcp_has_text (call op_pat (jsonrpc_tool_call "masc_schedule_create" fresh_args)) denied_keeper_text);
       let existing_person_args = schedule_args ~allow_unregistered:true member_keeper in
       check bool "admin refused unregistered override on existing person keeper" true
         (mcp_has_text (call admin_session (jsonrpc_tool_call "masc_schedule_create" existing_person_args)) denied_keeper_text))
;;

let test_mcp_and_stdio_and_http_pat_effects () =
  with_mcp_workspace (Published (keeper_readers "admins"))
    (fun ~env ~sw ~clock ~config:_ ~state ~router ~member_keeper ~admin_keeper:_ fx ->
       let module E = Authz_types.Effect in
       let call = call_mcp ~clock ~sw ~state fx in
       let stdio pat req = call_stdio ~env ~sw ~state fx ~pat req in
       let op_full_pat =
         issue_pat fx ~owner:fx.admin_user_id E.[ Read_state; Use_tool; Manage_operator_keeper; Manage_own_keeper ]
       in
       let op_read_pat =
         issue_pat fx ~owner:fx.admin_user_id E.[ Read_state; Use_tool; Manage_operator_keeper ]
       in
       let member_no_own_pat =
         issue_pat fx ~owner:fx.worker_user_id E.[ Read_state; Use_tool ]
       in
       (* Admin PAT naming Manage_operator_keeper + Manage_own_keeper works over HTTP MCP & stdio. *)
       let check_op_full label invoke =
         let tl = invoke (jsonrpc_tool_call "masc_agent_timeline" (timeline_args operator_keeper)) in
         check bool (label ^ " reads operator timeline") false (mcp_is_error tl);
         let del = invoke (jsonrpc_tool_call "masc_keeper_delegate" (delegate_args operator_keeper)) in
         check bool (label ^ " delegate passes Keeper auth") false
           (mcp_has_text del denied_keeper_text || mcp_has_text del lacks_own_keeper_text)
       in
       check_op_full "http op_full" (call (Masc_test_rbac_fixture.pat_headers op_full_pat));
       check_op_full "stdio op_full" (stdio op_full_pat);
       (* Admin PAT with Manage_operator_keeper alone reads Operator Keeper, refused on mutations. *)
       let check_op_read label invoke =
         let tl = invoke (jsonrpc_tool_call "masc_agent_timeline" (timeline_args operator_keeper)) in
         check bool (label ^ " reads operator timeline") false (mcp_is_error tl);
         let lst = invoke (jsonrpc_tool_call "masc_keeper_delegate_list" (delegate_list_args operator_keeper)) in
         check bool (label ^ " reads operator delegate list") false (mcp_is_error lst);
         check (option int) (label ^ " reads operator memory") None
           (mcp_error_code (invoke (jsonrpc_resource_read ("masc://keepers/" ^ operator_keeper ^ "/memory"))));
         List.iter
           (fun (tool, args) ->
              let r = invoke (jsonrpc_tool_call tool args) in
              check bool (label ^ " refused on " ^ tool) true
                (mcp_is_error r && mcp_has_text r denied_keeper_text))
           [ "masc_keeper_msg", msg_args operator_keeper
           ; "masc_keeper_delegate", delegate_args operator_keeper
           ; "masc_keeper_sandbox_start", sandbox_start_args operator_keeper
           ]
       in
       check_op_read "http op_read" (call (Masc_test_rbac_fixture.pat_headers op_read_pat));
       check_op_read "stdio op_read" (stdio op_read_pat);
       (* Admin All PAT does not name Manage_operator_keeper. *)
       let all_pat_headers = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
       check bool "all PAT refused on operator timeline" true
         (mcp_has_text (call all_pat_headers (jsonrpc_tool_call "masc_agent_timeline" (timeline_args operator_keeper))) denied_keeper_text);
       check bool "all PAT refused on operator delegate" true
         (mcp_has_text (call all_pat_headers (jsonrpc_tool_call "masc_keeper_delegate" (delegate_args operator_keeper))) denied_keeper_text);
       (* Demoted Admin's PAT loses Manage_operator_keeper immediately. *)
       commit_admin_assignment fx (Authz_admin_event.Granted { user_id = fx.worker_user_id });
       let promoted_pat =
         issue_pat fx ~owner:fx.worker_user_id E.[ Read_state; Use_tool; Manage_operator_keeper; Manage_own_keeper ]
       in
       check bool "promoted PAT reads operator timeline" false
         (mcp_is_error (stdio promoted_pat (jsonrpc_tool_call "masc_agent_timeline" (timeline_args operator_keeper))));
       commit_admin_assignment
         fx
         (Authz_admin_event.Revoked { user_id = fx.worker_user_id; cause = Authz_admin_event.Operational });
       check bool "demoted PAT refused on operator timeline" true
         (mcp_has_text (stdio promoted_pat (jsonrpc_tool_call "masc_agent_timeline" (timeline_args operator_keeper))) denied_keeper_text);
       (* Person Keeper owner PAT without Manage_own_keeper reads own Keeper,
          refused with Pat_scope_lacks_own_keeper on MCP mutations and HTTP turn routes. *)
       let owner_headers = Masc_test_rbac_fixture.pat_headers member_no_own_pat in
       check bool "owner PAT without Manage_own_keeper reads own timeline" false
         (mcp_is_error (call owner_headers (jsonrpc_tool_call "masc_agent_timeline" (timeline_args member_keeper))));
       check (option int) "owner PAT without Manage_own_keeper reads own memory" None
         (mcp_error_code (call owner_headers (jsonrpc_resource_read ("masc://keepers/" ^ member_keeper ^ "/memory"))));
       check bool "owner PAT without Manage_own_keeper refused on msg" true
         (mcp_has_text (call owner_headers (jsonrpc_tool_call "masc_keeper_msg" (msg_args member_keeper))) lacks_own_keeper_text);
       check bool "owner PAT without Manage_own_keeper refused on delegate" true
         (mcp_has_text (call owner_headers (jsonrpc_tool_call "masc_keeper_delegate" (delegate_args member_keeper))) lacks_own_keeper_text);
       let post path body =
         send_json
           ~router
           ~headers:(("Content-Type", "application/json") :: owner_headers)
           ~meth:"POST"
           ~body
           path
       in
       let is_pat_lacks_own (status, body) =
         status = 403
         && Yojson.Safe.Util.(body |> member "error" |> to_string_option) = Some lacks_own_keeper_text
       in
       let turn =
         Yojson.Safe.to_string
           (`Assoc
               [ "name", `String member_keeper
               ; "message", `String "hi"
               ; "request_id", `String "req-person-pat-turn"
               ])
       in
       check bool "HTTP chat/stream refuses person PAT without Manage_own_keeper" true
         (is_pat_lacks_own (post "/api/v1/keepers/chat/stream" turn));
       check bool "HTTP AG-UI refuses person PAT without Manage_own_keeper" true
         (is_pat_lacks_own (post (Server_routes_http_agui_run.path_prefix ^ member_keeper) "{}")))
;;

(* RFC keeper-events-reach-their-readers D7 layer 9c: Keeper turn dispatch
   (!Keeper_dispatch_ref.dispatch, Keeper_tag_dispatch.dispatch) and evidence
   delivery judge with the turn's resolved Keeper_access.caller, and an
   Operator Keeper turn uses Admin-session rules. *)
let tool_result_denied = function
  | Some r ->
    Tool_result.is_failed r
    && String_util.contains_substring (Tool_result.message r) denied_keeper_text
  | None -> false
;;

let tool_result_passed_auth = function
  | Some r ->
    not (String_util.contains_substring (Tool_result.message r) denied_keeper_text)
    && not (String_util.contains_substring (Tool_result.message r) lacks_own_keeper_text)
  | None -> false
;;

let test_keeper_turn_caller_resolution_and_dispatch () =
  with_mcp_workspace (Published (keeper_readers "admins"))
    (fun ~env:_ ~sw ~clock ~config ~state ~router:_ ~member_keeper ~admin_keeper fx ->
       let sibling_keeper = "kp-member-sibling" in
       Masc_test_rbac_fixture.create_person_keeper
         fx ~owner:fx.worker_user_id ~keeper_id:"member-sibling" ~engine_name:sibling_keeper;
       let sibling_meta = keeper_meta sibling_keeper in
       Result.get_ok (Masc.Keeper_meta_store.replace_snapshot config sibling_meta);
       let workspace = config.Masc.Workspace.base_path in
       ignore
         (Masc.Keeper_registry.For_testing.register ~base_path:workspace sibling_keeper sibling_meta
          : Masc.Keeper_registry.registry_entry);
       Fun.protect
         ~finally:(fun () ->
           Masc.Keeper_registry.For_testing.unregister ~base_path:workspace sibling_keeper)
       @@ fun () ->
       let provider = Masc.Mcp_server.publication_recovery_availability_provider state in
       let call_ref ~caller ~name ~args =
         !Masc.Keeper_dispatch_ref.dispatch
           ~config ~caller ~publication_recovery_provider:provider ~sw ~clock ~name ~args ()
       in
       let call_tag ~keeper_name ~tag ~name ~args =
         Masc.Keeper_tag_dispatch.dispatch
           ~config ~keeper_name ~agent_name:("keeper-" ^ keeper_name ^ "-agent") ~tag ~name ~args
       in
       let member_turn =
         Masc.Keeper_dispatch_ref.Turn_caller.of_running_turn (keeper_meta member_keeper)
       in
       let admin_person_turn =
         Masc.Keeper_dispatch_ref.Turn_caller.of_running_turn (keeper_meta admin_keeper)
       in
       let operator_turn =
         Masc.Keeper_dispatch_ref.Turn_caller.of_running_turn (keeper_meta operator_keeper)
       in
       let unresolved_turn =
         Masc.Keeper_dispatch_ref.Turn_caller.For_testing.with_access_caller
           ~keeper_name:member_keeper
           Masc.Keeper_access.Unresolved_turn
       in
       (* 1. caller_of_keeper_turn variants *)
       check bool "operator keeper resolves to Operator_keeper_turn" true
         (match Masc.Keeper_access.caller_of_keeper_turn operator_keeper with
          | Masc.Keeper_access.Operator_keeper_turn -> true
          | Masc.Keeper_access.Caller _
          | Masc.Keeper_access.Person_keeper_turn _
          | Masc.Keeper_access.Unresolved_turn -> false);
       check bool "person keeper resolves to Person_keeper_turn" true
         (match Masc.Keeper_access.caller_of_keeper_turn member_keeper with
          | Masc.Keeper_access.Person_keeper_turn en ->
            String.equal (Authz_types.Engine_name.to_string en) member_keeper
          | Masc.Keeper_access.Caller _
          | Masc.Keeper_access.Operator_keeper_turn
          | Masc.Keeper_access.Unresolved_turn -> false);
       check bool "unknown keeper resolves to Unresolved_turn" true
         (match Masc.Keeper_access.caller_of_keeper_turn "kp-never-made" with
          | Masc.Keeper_access.Unresolved_turn -> true
          | Masc.Keeper_access.Caller _
          | Masc.Keeper_access.Person_keeper_turn _
          | Masc.Keeper_access.Operator_keeper_turn -> false);
       (* 2. Member's Person Keeper turn *)
       check bool "member turn messages sibling keeper" true
         (tool_result_passed_auth
            (call_ref ~caller:member_turn ~name:"masc_keeper_msg" ~args:(msg_args sibling_keeper)));
       check bool "member turn delegates to sibling keeper" true
         (tool_result_passed_auth
            (call_ref ~caller:member_turn ~name:"masc_keeper_delegate" ~args:(delegate_args sibling_keeper)));
       check bool "member turn reads sibling timeline via tag dispatch" true
         (tool_result_passed_auth
            (call_tag ~keeper_name:member_keeper ~tag:Tool_dispatch.Mod_agent_timeline
               ~name:"masc_agent_timeline" ~args:(timeline_args sibling_keeper)));
       check bool "member turn schedules sibling keeper via tag dispatch" true
         (tool_result_passed_auth
            (call_tag ~keeper_name:member_keeper ~tag:Tool_dispatch.Mod_schedule
               ~name:"masc_schedule_create" ~args:(schedule_args sibling_keeper)));
       check bool "member turn refused masc_keeper_up on own keeper (Operator_admin)" true
         (tool_result_denied
            (call_ref ~caller:member_turn ~name:"masc_keeper_up" ~args:(`Assoc [ "name", `String member_keeper ])));
       check bool "member turn refused masc_keeper_clear on own keeper" true
         (tool_result_denied
            (call_ref ~caller:member_turn ~name:"masc_keeper_clear" ~args:(`Assoc [ "name", `String member_keeper ])));
       check bool "member turn refused masc_keeper_reset on own keeper" true
         (tool_result_denied
            (call_ref ~caller:member_turn ~name:"masc_keeper_reset" ~args:(`Assoc [ "name", `String member_keeper ])));
       check bool "member turn refused on operator keeper msg" true
         (tool_result_denied
            (call_ref ~caller:member_turn ~name:"masc_keeper_msg" ~args:(msg_args operator_keeper)));
       check bool "member turn refused on admin person keeper timeline" true
         (tool_result_denied
            (call_tag ~keeper_name:member_keeper ~tag:Tool_dispatch.Mod_agent_timeline
               ~name:"masc_agent_timeline" ~args:(timeline_args admin_keeper)));
       check bool "member turn refused on operator schedule" true
         (tool_result_denied
            (call_tag ~keeper_name:member_keeper ~tag:Tool_dispatch.Mod_schedule
               ~name:"masc_schedule_create" ~args:(schedule_args operator_keeper)));
       check bool "member turn refused on operator lane_evidence delivery" true
         (tool_result_denied
            (call_tag ~keeper_name:member_keeper ~tag:Tool_dispatch.Mod_misc
               ~name:"masc_lane_evidence"
               ~args:(`Assoc [ "keeper_name", `String operator_keeper; "instance_id", `String "i1"; "row_ids", `List [] ])));
       (* 3. Admin's Person Keeper turn acts as a PERSON, never as Admin *)
       check bool "admin person turn refused masc_keeper_up on operator keeper" true
         (tool_result_denied
            (call_ref ~caller:admin_person_turn ~name:"masc_keeper_up" ~args:(`Assoc [ "name", `String operator_keeper ])));
       check bool "admin person turn refused msg on operator keeper under admins" true
         (tool_result_denied
            (call_ref ~caller:admin_person_turn ~name:"masc_keeper_msg" ~args:(msg_args operator_keeper)));
       check bool "admin person turn refused sandbox_start on member keeper" true
         (tool_result_denied
            (call_ref ~caller:admin_person_turn ~name:"masc_keeper_sandbox_start" ~args:(sandbox_start_args member_keeper)));
       check bool "admin person turn refused down on member keeper" true
         (tool_result_denied
            (call_ref ~caller:admin_person_turn ~name:"masc_keeper_down" ~args:(`Assoc [ "name", `String member_keeper ])));
       (* 4. Operator Keeper turn uses Admin-session rules *)
       check bool "operator turn messages operator keeper" true
         (tool_result_passed_auth
            (call_ref ~caller:operator_turn ~name:"masc_keeper_msg" ~args:(msg_args operator_keeper)));
       check bool "operator turn allowed allow_unregistered_keeper schedule" true
         (tool_result_passed_auth
            (call_tag ~keeper_name:operator_keeper ~tag:Tool_dispatch.Mod_schedule
               ~name:"masc_schedule_create" ~args:(schedule_args ~allow_unregistered:true "kp-fresh-from-op")));
       check bool "operator turn refused msg on unpooled member keeper" true
         (tool_result_denied
            (call_ref ~caller:operator_turn ~name:"masc_keeper_msg" ~args:(msg_args member_keeper)));
       check bool "operator turn refused timeline on unpooled member keeper" true
         (tool_result_denied
            (call_tag ~keeper_name:operator_keeper ~tag:Tool_dispatch.Mod_agent_timeline
               ~name:"masc_agent_timeline" ~args:(timeline_args member_keeper)));
       check bool "operator turn refused masc_keeper_clear on member keeper" true
         (tool_result_denied
            (call_ref ~caller:operator_turn ~name:"masc_keeper_clear" ~args:(`Assoc [ "name", `String member_keeper ])));
       check bool "operator turn allowed sandbox_start on member keeper (passes auth)" true
         (tool_result_passed_auth
            (call_ref ~caller:operator_turn ~name:"masc_keeper_sandbox_start" ~args:(sandbox_start_args member_keeper)));
       check bool "operator turn allowed down on member keeper (passes auth)" true
         (tool_result_passed_auth
            (call_ref ~caller:operator_turn ~name:"masc_keeper_down" ~args:(`Assoc [ "name", `String member_keeper ])));
       check int "member shares own keeper into pool" 200
         (fst (set_readers fx ~by:fx.worker_user_id "member-own" "shared_pool"));
       check bool "operator turn reads pooled member keeper timeline" true
         (tool_result_passed_auth
            (call_tag ~keeper_name:operator_keeper ~tag:Tool_dispatch.Mod_agent_timeline
               ~name:"masc_agent_timeline" ~args:(timeline_args member_keeper)));
       check bool "operator turn still refused msg on pooled member keeper" true
         (tool_result_denied
            (call_ref ~caller:operator_turn ~name:"masc_keeper_msg" ~args:(msg_args member_keeper)));
       (* 5. Unresolved_turn & disabled owner fail closed *)
       check bool "unresolved turn refused delegate_list on own keeper" true
         (tool_result_denied
            (call_ref ~caller:unresolved_turn ~name:"masc_keeper_delegate_list" ~args:(delegate_list_args member_keeper)));
       check bool "unresolved turn refused msg on operator keeper" true
         (tool_result_denied
            (call_ref ~caller:unresolved_turn ~name:"masc_keeper_msg" ~args:(msg_args operator_keeper)));
       commit_as_admin
         fx
         ~kind:Authz_record.Kind.Principal
         (Authz_principal_event.to_body (Authz_principal_event.Disabled { user_id = fx.worker_user_id }));
       check bool "disabled owner's keeper resolves to Unresolved_turn" true
         (match Masc.Keeper_access.caller_of_keeper_turn member_keeper with
          | Masc.Keeper_access.Unresolved_turn -> true
          | Masc.Keeper_access.Caller _
          | Masc.Keeper_access.Person_keeper_turn _
          | Masc.Keeper_access.Operator_keeper_turn -> false);
       check bool "disabled owner's existing Turn_caller refused on sibling" true
         (tool_result_denied
            (call_ref ~caller:member_turn ~name:"masc_keeper_msg" ~args:(msg_args sibling_keeper))))
;;

(* RFC keeper-events-reach-their-readers D7 layer 9d-1: Resolves_keeper core
   tools (delegate_status_many, sandbox_stop, operator_confirm + HTTP,
   schedule Keeper_wake get/notes_list/note_add/cancel/update + HTTP). *)
let mcp_tool_payload resp =
  let open Yojson.Safe.Util in
  match resp |> member "result" |> member "content" with
  | `List (first :: _) -> first |> member "text" |> to_string |> Yojson.Safe.from_string
  | `List [] | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
    failf "unexpected MCP tool response: %s" (Yojson.Safe.to_string resp)
;;

let test_delegate_status_many_per_element_auth () =
  with_mcp_workspace (Published (keeper_readers "admins"))
    (fun ~env:_ ~sw ~clock ~config:_ ~state ~router:_ ~member_keeper ~admin_keeper fx ->
       let call = call_mcp ~clock ~sw ~state fx in
       let member_session = Masc_test_rbac_fixture.worker_headers ~unsafe:true fx in
       let admin_session = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
       let ref_json target =
         `Assoc [ "target", `String target; "operation_id", `String "op-never-submitted" ]
       in
       let args =
         `Assoc
           [ ( "operations"
             , `List [ ref_json member_keeper; ref_json admin_keeper; ref_json operator_keeper ] )
           ]
       in
       let error_code entry =
         Yojson.Safe.Util.(entry |> member "error" |> member "error" |> to_string_option)
       in
       let error_msg entry =
         Yojson.Safe.Util.(entry |> member "error" |> member "message" |> to_string_option)
       in
       let member_resp = call member_session (jsonrpc_tool_call "masc_keeper_delegate_status_many" args) in
       check bool "member delegate_status_many envelope succeeds" false (mcp_is_error member_resp);
       (match Yojson.Safe.Util.(mcp_tool_payload member_resp |> member "results") with
        | `List [ r_member; r_admin; r_op ] ->
          check bool "member own element passes Keeper auth" true
            (error_code r_member <> Some "operation_forbidden");
          check (option string) "member refused on admin person keeper"
            (Some "operation_forbidden") (error_code r_admin);
          check (option string) "member refusal text on admin keeper"
            (Some denied_keeper_text) (error_msg r_admin);
          check (option string) "member refused on operator keeper under admins"
            (Some "operation_forbidden") (error_code r_op)
        | other -> failf "unexpected member results: %s" (Yojson.Safe.to_string other));
       let admin_resp = call admin_session (jsonrpc_tool_call "masc_keeper_delegate_status_many" args) in
       check bool "admin delegate_status_many envelope succeeds" false (mcp_is_error admin_resp);
       (match Yojson.Safe.Util.(mcp_tool_payload admin_resp |> member "results") with
        | `List [ r_member; r_admin; r_op ] ->
          check (option string) "admin refused on unpooled member keeper"
            (Some "operation_forbidden") (error_code r_member);
          check bool "admin own person keeper passes Keeper auth" true
            (error_code r_admin <> Some "operation_forbidden");
          check bool "admin operator keeper passes Keeper auth" true
            (error_code r_op <> Some "operation_forbidden")
        | other -> failf "unexpected admin results: %s" (Yojson.Safe.to_string other));
       check int "member shares own keeper into pool" 200
         (fst (set_readers fx ~by:fx.worker_user_id "member-own" "shared_pool"));
       let admin_pooled = call admin_session (jsonrpc_tool_call "masc_keeper_delegate_status_many" args) in
       (match Yojson.Safe.Util.(mcp_tool_payload admin_pooled |> member "results") with
        | `List [ r_member; _; _ ] ->
          check bool "admin reads pooled member keeper element" true
            (error_code r_member <> Some "operation_forbidden")
        | other -> failf "unexpected pooled admin results: %s" (Yojson.Safe.to_string other)))
;;

let test_sandbox_stop_named_and_stop_all_auth () =
  with_mcp_workspace (Published (keeper_readers "admins"))
    (fun ~env:_ ~sw ~clock ~config ~state ~router:_ ~member_keeper ~admin_keeper fx ->
       let module E = Authz_types.Effect in
       let call = call_mcp ~clock ~sw ~state fx in
       let member_session = Masc_test_rbac_fixture.worker_headers ~unsafe:true fx in
       let admin_session = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
       let member_no_own_pat =
         Masc_test_rbac_fixture.pat_headers
           (issue_pat fx ~owner:fx.worker_user_id E.[ Read_state; Use_tool ])
       in
       let fake_dir = Filename.temp_dir "fake-docker-" "" in
       let ps_log = Filename.concat fake_dir "ps.log" in
       let rm_log = Filename.concat fake_dir "rm.log" in
       let fake_docker = Filename.concat fake_dir "docker" in
       let clear_logs () =
         List.iter (fun p -> if Sys.file_exists p then Sys.remove p) [ ps_log; rm_log ]
       in
       let script =
         Printf.sprintf
           "#!/bin/sh\ncmd=\"$1\"\ncase \"$cmd\" in\n\
           \  ps)\n    printf 'ps\\n' >> %s\n    printf 'cid-member\\ncid-op\\n'\n    ;;\n\
           \  inspect)\n    printf 'cid-member\\t/c-member\\timg:1\\trunning\\ttrue\\t2026-01-01T00:00:00Z\\t%s\\tmanaged\\tnone\\t1\\t100.0\\t60.0\\n'\n\
           \    printf 'cid-op\\t/c-op\\timg:1\\trunning\\ttrue\\t2026-01-01T00:00:00Z\\t%s\\tmanaged\\tnone\\t1\\t100.0\\t60.0\\n'\n\
           \    ;;\n\
           \  rm)\n    printf '%%s\\n' \"$*\" >> %s\n    ;;\n\
           \  *) exit 1 ;;\nesac\n"
           (Filename.quote ps_log)
           member_keeper
           operator_keeper
           (Filename.quote rm_log)
       in
       write fake_docker script;
       Unix.chmod fake_docker 0o755;
       let orig_path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
       Fun.protect ~finally:(fun () -> remove_tree fake_dir) @@ fun () ->
       Masc_test_deps.with_process_env Env_config_core.test_fake_docker_path_env (Some fake_docker) @@ fun () ->
       Masc_test_deps.with_process_env "PATH" (Some (fake_dir ^ ":" ^ orig_path)) @@ fun () ->
       let stop_named name =
         `Assoc [ "name", `String name; "timeout_sec", `Float 5.0 ]
       in
       let stop_all = `Assoc [ "timeout_sec", `Float 5.0 ] in
       (* Named checks: unauthorized / uncanonical / duplicate / PAT fail before docker. *)
       clear_logs ();
       let r_other = call member_session (jsonrpc_tool_call "masc_keeper_sandbox_stop" (stop_named admin_keeper)) in
       check bool "member refused sandbox_stop on admin keeper" true
         (mcp_is_error r_other && mcp_has_text r_other denied_keeper_text);
       let r_pat = call member_no_own_pat (jsonrpc_tool_call "masc_keeper_sandbox_stop" (stop_named member_keeper)) in
       check bool "owner PAT without Manage_own_keeper refused named sandbox_stop" true
         (mcp_is_error r_pat && mcp_has_text r_pat lacks_own_keeper_text);
       let r_bad = call member_session (jsonrpc_tool_call "masc_keeper_sandbox_stop" (stop_named (" " ^ member_keeper))) in
       check bool "uncanonical name refused on sandbox_stop" true
         (mcp_is_error r_bad && mcp_has_text r_bad "invalid keeper name");
       let r_dup =
         call member_session
           (jsonrpc_tool_call
              "masc_keeper_sandbox_stop"
              (`Assoc [ "name", `String member_keeper; "name", `String operator_keeper; "timeout_sec", `Float 5.0 ]))
       in
       check bool "duplicate name refused on sandbox_stop" true
         (mcp_is_error r_dup && mcp_has_text r_dup "duplicate argument");
       let provider = Masc.Mcp_server.publication_recovery_availability_provider state in
       let admin_person_turn =
         Masc.Keeper_dispatch_ref.Turn_caller.of_running_turn (keeper_meta admin_keeper)
       in
       let r_admin_pt =
         !Masc.Keeper_dispatch_ref.dispatch
           ~config ~caller:admin_person_turn ~publication_recovery_provider:provider
           ~sw ~clock ~name:"masc_keeper_sandbox_stop" ~args:(stop_named member_keeper) ()
       in
       check bool "admin person turn refused sandbox_stop on member keeper" true
         (tool_result_denied r_admin_pt);
       check bool "no docker ps invoked on pre-docker refusals" false (Sys.file_exists ps_log);
       (* Owner and Operator_keeper_turn pass named Sandbox_or_stop. *)
       let r_own = call member_session (jsonrpc_tool_call "masc_keeper_sandbox_stop" (stop_named member_keeper)) in
       check bool "member owner allowed named sandbox_stop" false (mcp_is_error r_own);
       let operator_turn =
         Masc.Keeper_dispatch_ref.Turn_caller.of_running_turn (keeper_meta operator_keeper)
       in
       let r_op_turn =
         !Masc.Keeper_dispatch_ref.dispatch
           ~config ~caller:operator_turn ~publication_recovery_provider:provider
           ~sw ~clock ~name:"masc_keeper_sandbox_stop" ~args:(stop_named member_keeper) ()
       in
       check bool "operator keeper turn allowed named sandbox_stop on member keeper" true
         (tool_result_passed_auth r_op_turn);
       (* Stop-all checks: PAT without Manage_own_keeper fails before docker;
          member fails with 0 rm calls when operator_keeper container exists;
          admin session succeeds and removes both. *)
       clear_logs ();
       let r_pat_all = call member_no_own_pat (jsonrpc_tool_call "masc_keeper_sandbox_stop" stop_all) in
       check bool "owner PAT without Manage_own_keeper refused stop-all" true
         (mcp_is_error r_pat_all && mcp_has_text r_pat_all lacks_own_keeper_text);
       check bool "PAT stop-all refused before touching docker" false (Sys.file_exists ps_log);
       clear_logs ();
       let r_member_all = call member_session (jsonrpc_tool_call "masc_keeper_sandbox_stop" stop_all) in
       check bool "member refused stop-all when foreign container exists" true
         (mcp_is_error r_member_all && mcp_has_text r_member_all denied_keeper_text);
       check bool "member stop-all removed zero containers" false (Sys.file_exists rm_log);
       clear_logs ();
       let r_admin_all = call admin_session (jsonrpc_tool_call "masc_keeper_sandbox_stop" stop_all) in
       check bool "admin session allowed stop-all" false (mcp_is_error r_admin_all);
       let rm_text = if Sys.file_exists rm_log then read rm_log else "" in
       check bool "admin stop-all removed cid-member" true
         (String_util.contains_substring rm_text "cid-member");
       check bool "admin stop-all removed cid-op" true
         (String_util.contains_substring rm_text "cid-op"))
;;

let test_operator_confirm_mcp_and_http_auth () =
  with_mcp_workspace (Published (keeper_readers "admins"))
    (fun ~env:_ ~sw ~clock ~config:_ ~state ~router ~member_keeper ~admin_keeper:_ fx ->
       let call = call_mcp ~clock ~sw ~state fx in
       let admin_session = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
       let post_admin path json =
         send_json
           ~router
           ~headers:(("Content-Type", "application/json") :: admin_session)
           ~meth:"POST"
           ~body:(Yojson.Safe.to_string json)
           path
       in
       let stage_http ~action_type ~target_id ~payload =
         let status, body =
           post_admin "/api/v1/operator/action"
             (`Assoc
                 [ "action_type", `String action_type
                 ; "target_id", `String target_id
                 ; "payload", payload
                 ])
         in
         check int ("stage " ^ action_type ^ " returns 200") 200 status;
         Yojson.Safe.Util.(body |> member "confirm_token" |> to_string)
       in
       let probe_tok = stage_http ~action_type:"keeper_probe" ~target_id:member_keeper ~payload:(`Assoc []) in
       let msg_tok =
         stage_http ~action_type:"keeper_message" ~target_id:member_keeper
           ~payload:(`Assoc [ "message", `String "ping" ])
       in
       let recover_action = Masc.Operator_action_catalog.(to_string Keeper_recover) in
       let recover_tok =
         stage_http ~action_type:recover_action ~target_id:member_keeper ~payload:(`Assoc [])
       in
       (* Admin is refused 403 over HTTP for all three actions on unpooled member_keeper,
          leaving each pending confirm unconsumed. *)
       List.iter
         (fun (label, token) ->
            let status, body =
              post_admin "/api/v1/operator/confirm" (`Assoc [ "confirm_token", `String token ])
            in
            check int ("HTTP unpooled " ^ label ^ " returns 403") 403 status;
            check bool ("HTTP unpooled " ^ label ^ " carries denial text") true
              (String_util.contains_substring (Yojson.Safe.to_string body) denied_keeper_text))
         [ "probe", probe_tok; "message", msg_tok; "recover", recover_tok ];
       (* Operator tools are off the MCP surface: neither masc_operator_action
          nor masc_operator_confirm has a schema in Config.raw_all_tool_schemas,
          so the profile gate refuses both with -32601 before any Keeper
          judgment (RFC outsider-reads, the two-filter paragraph, #56695;
          profile-gate origin #1378). The stage/confirm gate pair — refused
          before confirm, passing after — lives on the HTTP route below. *)
       let mcp_staged =
         call admin_session
           (jsonrpc_tool_call
              "masc_operator_action"
              (`Assoc
                  [ "action_type", `String "keeper_message"
                  ; "target_id", `String member_keeper
                  ; "payload", `Assoc [ "message", `String "via-mcp" ]
                  ]))
       in
       check (option int) "MCP masc_operator_action is off the MCP surface (-32601)" (Some (-32601))
         (mcp_error_code mcp_staged);
       check bool "MCP masc_operator_action refusal names the endpoint contract" true
         (mcp_has_text mcp_staged "not available on this MCP endpoint");
       let mcp_confirm_off_surface =
         call admin_session
           (jsonrpc_tool_call
              "masc_operator_confirm"
              (`Assoc [ "confirm_token", `String "unused-off-mcp-surface" ]))
       in
       check (option int) "MCP masc_operator_confirm is off the MCP surface (-32601)" (Some (-32601))
         (mcp_error_code mcp_confirm_off_surface);
       (* Sharing member_keeper into shared_pool lets Admin reuse the UNCONSUMED
          probe_tok (Private_read), while message (Private_mutate) and recover
          (Operator_admin) remain 403. *)
       check int "member shares own keeper into pool" 200
         (fst (set_readers fx ~by:fx.worker_user_id "member-own" "shared_pool"));
       let probe_status, probe_body =
         post_admin "/api/v1/operator/confirm" (`Assoc [ "confirm_token", `String probe_tok ])
       in
       check bool "HTTP pooled probe passes Keeper auth with unconsumed token" true
         (probe_status <> 403
          && not (String_util.contains_substring (Yojson.Safe.to_string probe_body) denied_keeper_text));
       let msg_status, _ =
         post_admin "/api/v1/operator/confirm" (`Assoc [ "confirm_token", `String msg_tok ])
       in
       check int "HTTP pooled message stays 403" 403 msg_status;
       let rec_status, _ =
         post_admin "/api/v1/operator/confirm" (`Assoc [ "confirm_token", `String recover_tok ])
       in
       check int "HTTP pooled recover stays 403" 403 rec_status)
;;

let test_schedule_keeper_wake_resolves_keeper () =
  with_mcp_workspace (Published (keeper_readers "admins"))
    (fun ~env:_ ~sw ~clock ~config ~state ~router ~member_keeper ~admin_keeper:_ fx ->
       let module E = Authz_types.Effect in
       let router = router |> Server_routes_http_routes_activity.add_routes ~sw ~clock in
       let call = call_mcp ~clock ~sw ~state fx in
       let member_session = Masc_test_rbac_fixture.worker_headers ~unsafe:true fx in
       let admin_session = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
       let member_no_own_pat =
         Masc_test_rbac_fixture.pat_headers
           (issue_pat fx ~owner:fx.worker_user_id E.[ Read_state; Use_tool ])
       in
       let post hdrs path json =
         send_json
           ~router
           ~headers:(("Content-Type", "application/json") :: hdrs)
           ~meth:"POST"
           ~body:(Yojson.Safe.to_string json)
           path
       in
       let sched_id = "sched-m-secret-1234" in
       let created =
         call member_session
           (jsonrpc_tool_call
              "masc_schedule_create"
              (`Assoc
                  [ "schedule_id", `String sched_id
                  ; "keeper_name", `String member_keeper
                  ; "message", `String "member wake"
                  ; "due_in_sec", `Int 600
                  ; "recurrence_kind", `String "one_shot"
                  ]))
       in
       check bool "member creates own schedule" false (mcp_is_error created);
       let noted =
         call member_session
           (jsonrpc_tool_call
              "masc_schedule_note_add"
              (`Assoc [ "schedule_id", `String sched_id; "body", `String "private-note" ]))
       in
       check bool "member adds note to own schedule" false (mcp_is_error noted);
       let update_args target =
         `Assoc
           [ "schedule_id", `String sched_id
           ; "keeper_name", `String target
           ; "message", `String "updated wake"
           ; "due_in_sec", `Int 900
           ; "recurrence_kind", `String "one_shot"
           ]
       in
       let cancel_args =
         `Assoc [ "schedule_id", `String sched_id; "reason", `String "no longer needed" ]
       in
       (* Admin refused on all 5 Resolves_keeper schedule tools over MCP & HTTP. *)
       List.iter
         (fun (tool, args) ->
            let r = call admin_session (jsonrpc_tool_call tool args) in
            check bool ("admin refused MCP " ^ tool) true
              (mcp_is_error r && mcp_has_text r denied_keeper_text))
         [ "masc_schedule_get", `Assoc [ "schedule_id", `String sched_id ]
         ; "masc_schedule_notes_list", `Assoc [ "schedule_id", `String sched_id ]
         ; "masc_schedule_note_add", `Assoc [ "schedule_id", `String sched_id; "body", `String "intrude" ]
         ; "masc_schedule_cancel", cancel_args
         ; "masc_schedule_update", update_args member_keeper
         ];
       let upd_status, _ = post admin_session "/api/v1/tools/masc_schedule_update" (update_args member_keeper) in
       check int "admin refused HTTP masc_schedule_update with 403" 403 upd_status;
       let can_status, _ = post admin_session "/api/v1/tools/masc_schedule_cancel" cancel_args in
       check int "admin refused HTTP masc_schedule_cancel with 403" 403 can_status;
       (* Prefix probe: Admin must NOT learn sched-m-secret-1234; Member owner does. *)
       let admin_probe =
         call admin_session
           (jsonrpc_tool_call "masc_schedule_get" (`Assoc [ "schedule_id", `String "sched-m" ]))
       in
       check bool "admin prefix probe does not leak unreadable schedule id" false
         (mcp_has_text admin_probe sched_id);
       let member_probe =
         call member_session
           (jsonrpc_tool_call "masc_schedule_get" (`Assoc [ "schedule_id", `String "sched-m" ]))
       in
       check bool "member owner prefix probe names own schedule id" true
         (mcp_has_text member_probe sched_id);
       (* Retargeting: Member cannot update own schedule to wake operator_keeper. *)
       let retarget_mcp =
         call member_session (jsonrpc_tool_call "masc_schedule_update" (update_args operator_keeper))
       in
       check bool "member refused retargeting to operator keeper over MCP" true
         (mcp_is_error retarget_mcp && mcp_has_text retarget_mcp denied_keeper_text);
       let retarget_status, _ =
         post member_session "/api/v1/tools/masc_schedule_update" (update_args operator_keeper)
       in
       check int "member refused retargeting over HTTP with 403" 403 retarget_status;
       (* Owner PAT without Manage_own_keeper reads get/notes_list, refused on mutations. *)
       check bool "owner PAT without Manage_own_keeper reads schedule get" false
         (mcp_is_error (call member_no_own_pat (jsonrpc_tool_call "masc_schedule_get" (`Assoc [ "schedule_id", `String sched_id ]))));
       check bool "owner PAT without Manage_own_keeper reads schedule notes_list" false
         (mcp_is_error (call member_no_own_pat (jsonrpc_tool_call "masc_schedule_notes_list" (`Assoc [ "schedule_id", `String sched_id ]))));
       List.iter
         (fun (tool, args) ->
            let r = call member_no_own_pat (jsonrpc_tool_call tool args) in
            check bool ("owner PAT without Manage_own_keeper refused " ^ tool) true
              (mcp_is_error r && mcp_has_text r lacks_own_keeper_text))
         [ "masc_schedule_note_add", `Assoc [ "schedule_id", `String sched_id; "body", `String "x" ]
         ; "masc_schedule_update", update_args member_keeper
         ; "masc_schedule_cancel", cancel_args
         ];
       (* Shared pool: Admin gets Private_read (get, notes_list), still refused Private_mutate. *)
       check int "member shares own keeper into pool" 200
         (fst (set_readers fx ~by:fx.worker_user_id "member-own" "shared_pool"));
       check bool "admin reads pooled schedule get" false
         (mcp_is_error (call admin_session (jsonrpc_tool_call "masc_schedule_get" (`Assoc [ "schedule_id", `String sched_id ]))));
       let pooled_notes =
         call admin_session
           (jsonrpc_tool_call "masc_schedule_notes_list" (`Assoc [ "schedule_id", `String sched_id ]))
       in
       check bool "admin reads pooled schedule notes_list" false (mcp_is_error pooled_notes);
       check bool "pooled notes_list carries private-note" true
         (mcp_has_text pooled_notes "private-note");
       check bool "admin still refused note_add on pooled schedule" true
         (mcp_has_text
            (call admin_session
               (jsonrpc_tool_call "masc_schedule_note_add"
                  (`Assoc [ "schedule_id", `String sched_id; "body", `String "nope" ])))
            denied_keeper_text);
       (* Pruned schedule row: notes_list MUST refuse even for the owner (RFC L499). *)
       check bool "member cancels own schedule" false
         (mcp_is_error (call member_session (jsonrpc_tool_call "masc_schedule_cancel" cancel_args)));
       (match Schedule_store.prune_completed config with
        | Ok (_, 1) -> ()
        | Ok (_, n) -> failf "expected 1 pruned schedule, got %d" n
        | Error err -> fail (Schedule_store.store_error_to_string err));
       let pruned_notes =
         call member_session
           (jsonrpc_tool_call "masc_schedule_notes_list" (`Assoc [ "schedule_id", `String sched_id ]))
       in
       check bool "pruned schedule notes_list is refused" true (mcp_is_error pruned_notes))
;;

(* RFC keeper-events-reach-their-readers D7 layer 9d-2: Resolves_keeper Lane
   Add-on tools (observe, action_status, detach, act, attach, updates + HTTP)
   and masc_schedule_lane_act_{create,update} + Lane_act schedule rows. *)
let persist_keeper_lane_binding config ~instance_id ~installation_id ~run_id ~keeper =
  let store = Masc.Lane_addon_store.of_config config in
  let binding =
    `Assoc
      [ "instance_id", `String instance_id
      ; "incarnation", `String instance_id
      ; "run_id", `String run_id
      ; "observation_seq", `Int 1
      ; "phase", Masc.Lane_addon_types.phase_to_json Masc.Lane_addon_types.Attached
      ; ( "lifecycle"
        , Masc.Lane_addon_lifecycle.state_to_json Masc.Lane_addon_lifecycle.Attached )
      ; "execution_authority", `Null
      ; (* Every retained record a live entry persists carries [resource]
         (entry_fields_with), even when it is [Null]. A record without the
         field is a fault before the authorization gate runs, which would
         hide the refusal this fixture is here to assert. *)
        "resource", `Null
      ; "visibility", `Assoc [ "kind", `String "keeper"; "keeper", `String keeper ]
      ; ( "source_access"
        , Masc.Lane_addon_sources.access_to_json (Masc.Lane_addon_sources.Keeper keeper) )
      ; ( "configuration"
        , `Assoc
            [ "id", `String installation_id
            ; "source_path", `String (installation_id ^ ".toml")
            ; "revision", `String "r1"
            ] )
      ; ( "package"
        , `Assoc
            [ "id", `String "pkg-fixture"
            ; "outputs", `Assoc [ "out-1", `Assoc [ "all_lanes", `Bool true ] ]
            ; "resources", `Assoc [ "max_reply_bytes", `Int 4096 ]
            ] )
      ]
  in
  (match Masc.Lane_addon_store.save_binding store ~instance_id binding with
   | Ok () -> ()
   | Error detail -> failf "save_binding %s: %s" instance_id detail);
  let output : Masc.Lane_addon_types.output =
    { rows =
        [ { id = "row-1"
          ; lane_id = "fixture/obs"
          ; kind = Masc.Lane_addon_types.Event
          ; title = "Private lane row for " ^ keeper
          ; observed_at = 1.0
          ; subject_id = "target"
          ; clock = None
          ; actor = None
          ; fields = []
          ; evidence = []
          ; related_ids = []
          }
        ]
    ; coverage =
        [ { source_id = "fixture"
          ; incarnation = run_id
          ; cursor = Some "1"
          ; complete = true
          ; detail = None
          }
        ]
    }
  in
  match
    Masc.Lane_addon_store.append_observation
      store ~instance_id ~seq:1 ~sources:(`List []) output
  with
  | Ok () -> ()
  | Error err ->
    failf
      "append_observation %s: %s"
      instance_id
      (Masc.Lane_addon_store.observation_write_error_to_string err)
;;

let test_lane_instance_and_attach_resolves_keeper () =
  with_mcp_workspace (Published (keeper_readers "admins"))
    (fun ~env:_ ~sw ~clock ~config ~state ~router ~member_keeper ~admin_keeper:_ fx ->
       Fun.protect ~finally:Masc.Lane_addon_runtime.For_testing.reset @@ fun () ->
       let module E = Authz_types.Effect in
       let router = router |> Server_routes_http_routes_lane_addons.add_routes ~sw ~clock in
       let call = call_mcp ~clock ~sw ~state fx in
       let member_session = Masc_test_rbac_fixture.worker_headers ~unsafe:true fx in
       let admin_session = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
       let member_no_own_pat =
         Masc_test_rbac_fixture.pat_headers
           (issue_pat fx ~owner:fx.worker_user_id E.[ Read_state; Use_tool ])
       in
       let post hdrs path json =
         send_json
           ~router
           ~headers:(("Content-Type", "application/json") :: hdrs)
           ~meth:"POST"
           ~body:(Yojson.Safe.to_string json)
           path
       in
       let call_op_turn ~name ~args =
         Masc.Keeper_tag_dispatch.dispatch
           ~config
           ~keeper_name:operator_keeper
           ~agent_name:("keeper-" ^ operator_keeper ^ "-agent")
           ~tag:Tool_dispatch.Mod_misc
           ~name
           ~args
       in
       let inst_id = "inst-rec-member-1" in
       persist_keeper_lane_binding
         config ~instance_id:inst_id ~installation_id:"inst-member"
         ~run_id:"lane-run-m" ~keeper:member_keeper;
       let observe_args = `Assoc [ "instance_id", `String inst_id ] in
       let detach_args = `Assoc [ "instance_id", `String inst_id ] in
       let status_args =
         `Assoc [ "instance_id", `String inst_id; "request_id", `String "req-1" ]
       in
       let act_args =
         `Assoc
           [ "instance_id", `String inst_id
           ; "expected_incarnation", `String inst_id
           ; "request_id", `String "req-1"
           ; "action", `Assoc [ "kind", `String "noop" ]
           ]
       in
       (* Admin session & Operator_keeper_turn refused on unpooled member instance. *)
       List.iter
         (fun (tool, args) ->
            let r = call admin_session (jsonrpc_tool_call tool args) in
            check bool ("admin refused MCP " ^ tool) true
              (mcp_is_error r && mcp_has_text r denied_keeper_text);
            check bool ("operator turn refused " ^ tool) true
              (tool_result_denied (call_op_turn ~name:tool ~args)))
         [ "masc_lane_observe", observe_args
         ; "masc_lane_action_status", status_args
         ; "masc_lane_detach", detach_args
         ; "masc_lane_act", act_args
         ];
       let get_status, _ =
         send_json
           ~router
           ~headers:admin_session
           ("/api/v1/lane-addons/actions?instance_id=" ^ inst_id ^ "&request_id=req-1")
       in
       check int "admin refused HTTP GET /api/v1/lane-addons/actions with 403" 403 get_status;
       check int "admin refused HTTP observe with 403" 403
         (fst (post admin_session "/api/v1/lane-addons/observe" observe_args));
       check int "admin refused HTTP detach with 403" 403
         (fst (post admin_session "/api/v1/lane-addons/detach" detach_args));
       check int "admin refused HTTP act with 403" 403
         (fst (post admin_session "/api/v1/lane-addons/actions" act_args));
       (* Member owner passes Keeper auth over MCP & HTTP. *)
       List.iter
         (fun (tool, args) ->
            let r = call member_session (jsonrpc_tool_call tool args) in
            check bool ("member passes Keeper auth on " ^ tool) false
              (mcp_has_text r denied_keeper_text || mcp_has_text r lacks_own_keeper_text))
         [ "masc_lane_observe", observe_args
         ; "masc_lane_action_status", status_args
         ; "masc_lane_act", act_args
         ];
       let member_get_status, _ =
         send_json
           ~router
           ~headers:member_session
           ("/api/v1/lane-addons/actions?instance_id=" ^ inst_id ^ "&request_id=req-1")
       in
       check bool "member GET action status is not 403" true (member_get_status <> 403);
       (* Owner PAT without Manage_own_keeper: read allowed, mutate refused with Pat_scope_lacks_own_keeper. *)
       let pat_status = call member_no_own_pat (jsonrpc_tool_call "masc_lane_action_status" status_args) in
       check bool "owner PAT without Manage_own_keeper passes action_status" false
         (mcp_has_text pat_status denied_keeper_text || mcp_has_text pat_status lacks_own_keeper_text);
       List.iter
         (fun (tool, args) ->
            let r = call member_no_own_pat (jsonrpc_tool_call tool args) in
            check bool ("owner PAT without Manage_own_keeper refused " ^ tool) true
              (mcp_is_error r && mcp_has_text r lacks_own_keeper_text))
         [ "masc_lane_detach", detach_args; "masc_lane_act", act_args ];
       (* Attach: Admin, Operator_keeper_turn, and Owner PAT without Manage_own_keeper
          refused on unpooled member_keeper's fusion_run before worker spawn. *)
       let fusion_run_id = "fusion-lane-member-1" in
       Fusion_run_registry.register_running
         (Fusion_run_registry.global ())
         ~run_id:fusion_run_id
         ~keeper:member_keeper
         ~preset:"test"
         ~roster:Fusion_types.preset_roster
         ~topology:Fusion_types.Simple
         ~started_at:2.0;
       let manifest_path = Filename.concat config.Masc.Workspace.base_path "lane-fixture.toml" in
       write
         manifest_path
         {|id = "lane-fixture"
revision = "fixture-1"
title = "Lane auth fixture"
image = "fixture/image"
command = ["observer"]
contributions = ["observe"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
|};
       let attach_args =
         `Assoc
           [ "manifest_path", `String manifest_path
           ; "run_id", `String "attach-run-1"
           ; ( "binding"
             , `Assoc
                 [ ( "sources"
                   , `List
                       [ `Assoc
                           [ "source_id", `String "s1"
                           ; "kind", `String "fusion_run"
                           ; "run_id", `String fusion_run_id
                           ]
                       ] )
                 ] )
           ]
       in
       let r_admin_attach = call admin_session (jsonrpc_tool_call "masc_lane_attach" attach_args) in
       check bool "admin refused MCP masc_lane_attach on unpooled member fusion run" true
         (mcp_is_error r_admin_attach && mcp_has_text r_admin_attach denied_keeper_text);
       check int "admin refused HTTP attach with 403" 403
         (fst (post admin_session "/api/v1/lane-addons/attach" attach_args));
       check bool "operator turn refused masc_lane_attach on member fusion run" true
         (tool_result_denied (call_op_turn ~name:"masc_lane_attach" ~args:attach_args));
       let r_pat_attach = call member_no_own_pat (jsonrpc_tool_call "masc_lane_attach" attach_args) in
       check bool "owner PAT without Manage_own_keeper refused masc_lane_attach" true
         (mcp_is_error r_pat_attach && mcp_has_text r_pat_attach lacks_own_keeper_text);
       (* Shared pool: Admin gets Private_read (observe, action_status), still refused Private_mutate. *)
       check int "member shares own keeper into pool" 200
         (fst (set_readers fx ~by:fx.worker_user_id "member-own" "shared_pool"));
       check bool "admin passes Keeper auth on pooled observe" false
         (mcp_has_text (call admin_session (jsonrpc_tool_call "masc_lane_observe" observe_args)) denied_keeper_text);
       check bool "admin passes Keeper auth on pooled GET action status" true
         (fst
            (send_json
               ~router
               ~headers:admin_session
               ("/api/v1/lane-addons/actions?instance_id=" ^ inst_id ^ "&request_id=req-1"))
          <> 403);
       check int "admin still refused 403 on pooled HTTP detach" 403
         (fst (post admin_session "/api/v1/lane-addons/detach" detach_args));
       check int "admin still refused 403 on pooled HTTP act" 403
         (fst (post admin_session "/api/v1/lane-addons/actions" act_args)))
;;

let test_lane_updates_and_lane_act_schedule_resolves_keeper () =
  with_mcp_workspace (Published (keeper_readers "admins"))
    (fun ~env:_ ~sw ~clock ~config ~state ~router ~member_keeper ~admin_keeper fx ->
       Fun.protect ~finally:Masc.Lane_addon_runtime.For_testing.reset @@ fun () ->
       let module E = Authz_types.Effect in
       let router =
         router
         |> Server_routes_http_routes_lane_addons.add_routes ~sw ~clock
         |> Server_routes_http_routes_activity.add_routes ~sw ~clock
       in
       let call = call_mcp ~clock ~sw ~state fx in
       let member_session = Masc_test_rbac_fixture.worker_headers ~unsafe:true fx in
       let admin_session = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
       let member_no_own_pat =
         Masc_test_rbac_fixture.pat_headers
           (issue_pat fx ~owner:fx.worker_user_id E.[ Read_state; Use_tool ])
       in
       let post hdrs path json =
         send_json
           ~router
           ~headers:(("Content-Type", "application/json") :: hdrs)
           ~meth:"POST"
           ~body:(Yojson.Safe.to_string json)
           path
       in
       persist_keeper_lane_binding
         config ~instance_id:"inst-rec-member-sub" ~installation_id:"inst-member"
         ~run_id:"lane-run-m" ~keeper:member_keeper;
       persist_keeper_lane_binding
         config ~instance_id:"inst-rec-admin-sub" ~installation_id:"inst-admin"
         ~run_id:"lane-run-a" ~keeper:admin_keeper;
       (* 1. masc_lane_updates + HTTP /api/v1/lane-addons/subscriptions *)
       let sub_json ~keeper ~run_id ~installation_id =
         `Assoc
           [ "keeper_name", `String keeper
           ; "run_id", `String run_id
           ; "installation_id", `String installation_id
           ; "output_id", `String "out-1"
           ]
       in
       let op_sub = sub_json ~keeper:operator_keeper ~run_id:"lane-run-op" ~installation_id:"inst-op" in
       let mem_sub = sub_json ~keeper:member_keeper ~run_id:"lane-run-m" ~installation_id:"inst-member" in
       let st_op_save, body_op_save =
         post admin_session "/api/v1/lane-addons/subscriptions"
           (`Assoc
               [ "operation", `String "save"
               ; "expected_source_revision", `Null
               ; "subscriptions", `List [ op_sub ]
               ])
       in
       check int "admin saves operator keeper subscription" 200 st_op_save;
       let rev1 = Yojson.Safe.Util.(body_op_save |> member "source_revision") in
       let st_m_insp, body_m_insp =
         post member_session "/api/v1/lane-addons/subscriptions"
           (`Assoc [ "operation", `String "inspect" ])
       in
       check int "member inspects subscriptions" 200 st_m_insp;
       check bool "member inspect hides operator keeper subscription" false
         (String_util.contains_substring (Yojson.Safe.to_string body_m_insp) operator_keeper);
       (* Guessing Admin's hidden subscription verbatim in Save must return 403 (no existence oracle). *)
       check int "member refused 403 echoing hidden operator subscription in save" 403
         (fst
            (post member_session "/api/v1/lane-addons/subscriptions"
               (`Assoc
                   [ "operation", `String "save"
                   ; "expected_source_revision", rev1
                   ; "subscriptions", `List [ op_sub ]
                   ])));
       let st_m_save, body_m_save =
         post member_session "/api/v1/lane-addons/subscriptions"
           (`Assoc
               [ "operation", `String "save"
               ; "expected_source_revision", rev1
               ; "subscriptions", `List [ mem_sub ]
               ])
       in
       check int "member saves own subscription" 200 st_m_save;
       let rev2 = Yojson.Safe.Util.(body_m_save |> member "source_revision") in
       let st_a_insp, body_a_insp =
         post admin_session "/api/v1/lane-addons/subscriptions"
           (`Assoc [ "operation", `String "inspect" ])
       in
       check int "admin inspects subscriptions after member save" 200 st_a_insp;
       check bool "member save preserved admin hidden operator subscription" true
         (String_util.contains_substring (Yojson.Safe.to_string body_a_insp) operator_keeper);
       check bool "admin inspect hides unpooled member subscription" false
         (String_util.contains_substring (Yojson.Safe.to_string body_a_insp) member_keeper);
       let read_req =
         `Assoc
           [ "operation", `String "read"
           ; "run_id", `String "lane-run-m"
           ; "installation_id", `String "inst-member"
           ; "output_id", `String "out-1"
           ]
       in
       check int "admin refused 403 reading unpooled member subscription" 403
         (fst (post admin_session "/api/v1/lane-addons/subscriptions" read_req));
       let r_admin_save_mem =
         post admin_session "/api/v1/lane-addons/subscriptions"
           (`Assoc
               [ "operation", `String "save"
               ; "expected_source_revision", rev2
               ; "subscriptions", `List [ op_sub; sub_json ~keeper:member_keeper ~run_id:"other" ~installation_id:"inst-member" ]
               ])
       in
       check int "admin refused 403 adding subscription for unpooled member keeper" 403
         (fst r_admin_save_mem);
       (* Owner PAT without Manage_own_keeper: read ok, save & acknowledge refused 403. *)
       let st_pat_read, body_pat_read =
         post member_no_own_pat "/api/v1/lane-addons/subscriptions" read_req
       in
       check int "owner PAT without Manage_own_keeper reads own subscription" 200 st_pat_read;
       let receipt = Yojson.Safe.Util.(body_pat_read |> member "receipt") in
       let ack_req =
         `Assoc
           [ "operation", `String "acknowledge"
           ; "run_id", `String "lane-run-m"
           ; "installation_id", `String "inst-member"
           ; "output_id", `String "out-1"
           ; "receipt", receipt
           ]
       in
       let st_pat_ack, body_pat_ack =
         post member_no_own_pat "/api/v1/lane-addons/subscriptions" ack_req
       in
       check int "owner PAT without Manage_own_keeper refused 403 on acknowledge" 403 st_pat_ack;
       check bool "ack refusal names Pat_scope_lacks_own_keeper" true
         (String_util.contains_substring (Yojson.Safe.to_string body_pat_ack) lacks_own_keeper_text);
       check int "owner PAT without Manage_own_keeper refused 403 on save" 403
         (fst
            (post member_no_own_pat "/api/v1/lane-addons/subscriptions"
               (`Assoc
                   [ "operation", `String "save"
                   ; "expected_source_revision", rev2
                   ; "subscriptions", `List [ mem_sub ]
                   ])));
       (* Shared pool: Admin reads, still refused acknowledge & removal save. *)
       check int "member shares own keeper into pool" 200
         (fst (set_readers fx ~by:fx.worker_user_id "member-own" "shared_pool"));
       check int "admin reads pooled member subscription" 200
         (fst (post admin_session "/api/v1/lane-addons/subscriptions" read_req));
       check int "admin still refused 403 acknowledging pooled subscription" 403
         (fst (post admin_session "/api/v1/lane-addons/subscriptions" ack_req));
       check int "admin still refused 403 removing pooled subscription" 403
         (fst
            (post admin_session "/api/v1/lane-addons/subscriptions"
               (`Assoc
                   [ "operation", `String "save"
                   ; "expected_source_revision", rev2
                   ; "subscriptions", `List [ op_sub ]
                   ])));
       (* Member owner acknowledges with receipt successfully. *)
       check int "member owner acknowledges own subscription" 200
         (fst (post member_session "/api/v1/lane-addons/subscriptions" ack_req));
       (* Restore owner_only before Lane_act schedule checks. *)
       check int "member returns keeper to owner_only" 200
         (fst (set_readers fx ~by:fx.worker_user_id "member-own" "owner_only"));
       (* 2. masc_schedule_lane_act_{create,update} + get/cancel on Lane_act row *)
       let lane_sched_id = "sched-lane-m-1" in
       let lane_create_args installation_id =
         `Assoc
           [ "schedule_id", `String lane_sched_id
           ; "installation_id", `String installation_id
           ; "action", `Assoc [ "kind", `String "ping" ]
           ; "due_in_sec", `Int 600
           ; "recurrence_kind", `String "one_shot"
           ]
       in
       let r_admin_lc =
         call admin_session
           (jsonrpc_tool_call "masc_schedule_lane_act_create" (lane_create_args "inst-member"))
       in
       check bool "admin refused MCP masc_schedule_lane_act_create on unpooled member installation" true
         (mcp_is_error r_admin_lc && mcp_has_text r_admin_lc denied_keeper_text);
       check int "admin refused HTTP masc_schedule_lane_act_create with 403" 403
         (fst (post admin_session "/api/v1/tools/masc_schedule_lane_act_create" (lane_create_args "inst-member")));
       let r_member_lc =
         call member_session
           (jsonrpc_tool_call "masc_schedule_lane_act_create" (lane_create_args "inst-member"))
       in
       check bool "member creates Lane_act schedule for own installation" false
         (mcp_is_error r_member_lc);
       check bool "admin refused get on unpooled Lane_act schedule" true
         (mcp_has_text
            (call admin_session
               (jsonrpc_tool_call "masc_schedule_get" (`Assoc [ "schedule_id", `String lane_sched_id ])))
            denied_keeper_text);
       check int "admin refused HTTP cancel on unpooled Lane_act schedule with 403" 403
         (fst
            (post admin_session "/api/v1/tools/masc_schedule_cancel"
               (`Assoc [ "schedule_id", `String lane_sched_id; "reason", `String "stop" ])));
       let lane_update_args installation_id =
         `Assoc
           [ "schedule_id", `String lane_sched_id
           ; "installation_id", `String installation_id
           ; "action", `Assoc [ "kind", `String "pong" ]
           ; "due_in_sec", `Int 900
           ; "recurrence_kind", `String "one_shot"
           ]
       in
       check int "admin refused HTTP lane_act_update on unpooled schedule with 403" 403
         (fst (post admin_session "/api/v1/tools/masc_schedule_lane_act_update" (lane_update_args "inst-member")));
       let r_retarget =
         call member_session
           (jsonrpc_tool_call "masc_schedule_lane_act_update" (lane_update_args "inst-admin"))
       in
       check bool "member refused retargeting Lane_act schedule to admin installation" true
         (mcp_is_error r_retarget && mcp_has_text r_retarget denied_keeper_text);
       check int "member refused HTTP retargeting Lane_act schedule with 403" 403
         (fst (post member_session "/api/v1/tools/masc_schedule_lane_act_update" (lane_update_args "inst-admin"))))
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
      , [ test_case "with nothing published only the Admin session reads" `Quick
            test_with_nothing_published_only_the_admin_session_reads
        ; test_case "a Member reads an Operator Keeper only with everyone" `Quick
            test_a_member_reads_an_operator_keeper_only_with_everyone
        ; test_case "a PAT without Read_state stays outside the pool" `Quick
            test_a_pat_without_read_state_stays_outside_the_pool
        ; test_case "a Player stays outside the pool" `Quick
            test_a_player_stays_outside_the_pool
        ; test_case "a PAT naming the operator Keeper effect acts like an Admin session" `Quick
            test_a_pat_naming_the_operator_keeper_effect_acts_like_an_admin_session
        ; test_case "demoting the owner ends the effect" `Quick
            test_demoting_the_owner_ends_the_effect
        ; test_case "a Person Keeper joins the pool when its owner puts it there" `Quick
            test_a_person_keeper_joins_the_pool_when_its_owner_puts_it_there
        ; test_case "a Person Keeper's turn asks as its owner" `Quick
            test_a_person_keepers_turn_asks_as_its_owner
        ; test_case "a Member without CanReadState leaves the pool" `Quick
            test_a_member_without_can_read_state_leaves_the_pool
        ] )
    ; ( "routes"
      , [ test_case "the routes read with the request's caller" `Quick
            test_the_routes_read_with_the_request_caller
        ; test_case "a PAT without Manage_own_keeper sends no turn over HTTP" `Quick
            test_a_pat_without_manage_own_keeper_sends_no_turn_over_http
        ] )
    ; ( "mcp_names_keeper"
      , [ test_case "member, canonicalization, duplicates, and resources" `Quick
            test_mcp_names_keeper_member_and_canonicalization
        ; test_case "shared pool and unregistered keeper CanAdmin rule" `Quick
            test_mcp_shared_pool_and_unregistered_admin
        ; test_case "PAT effects across HTTP MCP, stdio, and HTTP turn routes" `Quick
            test_mcp_and_stdio_and_http_pat_effects
        ] )
    ; ( "keeper_turn_caller"
      , [ test_case "turn caller resolution and dispatch rules" `Quick
            test_keeper_turn_caller_resolution_and_dispatch
        ] )
    ; ( "resolves_keeper_core"
      , [ test_case "delegate_status_many per-element Private_read" `Quick
            test_delegate_status_many_per_element_auth
        ; test_case "sandbox_stop named and stop-all Sandbox_or_stop" `Quick
            test_sandbox_stop_named_and_stop_all_auth
        ; test_case "operator_confirm MCP and HTTP per-action scope" `Quick
            test_operator_confirm_mcp_and_http_auth
        ; test_case "schedule Keeper_wake get/notes/cancel/update and prefix probing" `Quick
            test_schedule_keeper_wake_resolves_keeper
        ] )
    ; ( "resolves_keeper_lane"
      , [ test_case "lane instance observe/action_status/detach/act and attach auth" `Quick
            test_lane_instance_and_attach_resolves_keeper
        ; test_case "lane updates subscriptions and lane_act schedule auth" `Quick
            test_lane_updates_and_lane_act_schedule_resolves_keeper
        ] )
    ]
;;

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
   check bool "an Operator Keeper's turn is not judged" true
     (judge Masc.Keeper_access.Operator_keeper_turn Ctx.Private_mutate "kp-turn-admin");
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
    ]
;;

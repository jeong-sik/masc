(** Detaching one Keeper from one provider, over the route the TUI calls.

    The operator asked how to disconnect a service and there was no road: the
    five identity routes only ever wrote credentials. This suite drives the
    route the same way the TUI does -- an authenticated POST with the Keeper
    and the provider -- and reads the world afterwards: the refresh token is
    gone from the Keeper's secret scope, the tool catalog written for that
    provider is gone, and a receipt records what was removed and what the
    provider was asked to revoke. *)

open Alcotest

module Http = Masc.Http_server_eio

let check = Alcotest.check

let https url =
  match Https_address.of_string url with
  | Some address -> address
  | None -> Alcotest.failf "%s is not an https address" url

let base_path () =
  let path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-disconnect-route-%d-%d" (Unix.getpid ())
         (Random.int 1_000_000))
  in
  Unix.mkdir path 0o700;
  path

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct loopback request authority"
;;

let dispatch_response ?(meth = "POST") ?(headers = []) ~router ~path ~body () =
  Server_request_authority.with_current
    (loopback_request_authority ())
    (fun () ->
      let output = Buffer.create 1024 in
      let connection =
        Httpun.Server_connection.create (fun reqd ->
          Http.Router.dispatch router (Httpun.Reqd.request reqd) (Masc.Http_reqd.of_httpun reqd))
      in
      let has_origin =
        List.exists (fun (k, _) -> String.equal (String.lowercase_ascii k) "origin") headers
      in
      let origin_line = if has_origin then "" else "Origin: http://127.0.0.1:8935\r\n" in
      let extra_headers =
        List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers |> String.concat ""
      in
      let raw_request =
        Printf.sprintf
          "%s %s HTTP/1.1\r\n\
           Host: 127.0.0.1:8935\r\n\
           %s\
           %s\
           Content-Type: application/json\r\n\
           Content-Length: %d\r\n\
           \r\n\
           %s"
          meth path origin_line extra_headers (String.length body) body
      in
      let input =
        Bigstringaf.of_string ~off:0 ~len:(String.length raw_request) raw_request
      in
      ignore
        (Httpun.Server_connection.read_eof connection input ~off:0
           ~len:(Bigstringaf.length input));
      let rec drain () =
        match Httpun.Server_connection.next_write_operation connection with
        | `Write iovecs ->
          let bytes =
            List.fold_left
              (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
                Buffer.add_string output
                  (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
                total + iov.len)
              0 iovecs
          in
          Httpun.Server_connection.report_write_result connection (`Ok bytes);
          drain ()
        | `Yield | `Close _ -> ()
      in
      drain ();
      let raw = Buffer.contents output in
      let status = int_of_string (List.nth (String.split_on_char ' ' raw) 1) in
      let rec body_offset index =
        if index + 4 > String.length raw then fail ("no HTTP body: " ^ raw)
        else if String.sub raw index 4 = "\r\n\r\n" then index + 4
        else body_offset (index + 1)
      in
      let offset = body_offset 0 in
      status, String.sub raw offset (String.length raw - offset))
;;

let dispatch_json ?meth ?headers ~router ~path ~body () =
  let status, body = dispatch_response ?meth ?headers ~router ~path ~body () in
  status, Yojson.Safe.from_string body
;;

let member json key =
  match json with
  | `Assoc pairs -> List.assoc_opt key pairs
  | _ -> Alcotest.fail "the answer is not an object"
;;

let provider_or_fail id =
  match Keeper_oauth_declarations.find id with
  | Some (Keeper_oauth_declarations.Declared provider) -> provider
  | Some (Keeper_oauth_declarations.Unreadable { problem; _ }) ->
    Alcotest.failf "the %s declaration does not read: %s" id problem
  | None -> Alcotest.failf "no provider is declared as %s" id
;;

let keeper = "disconnect-route-fixture"

let detach_message = function
  | Masc.Keeper_identity_tools.Detach_refused message -> message
  | Masc.Keeper_identity_tools.Detach_unconfirmed message -> "incomplete: " ^ message
;;

(* The identity routes, with the accounts that call them. *)
let with_identity_router f =
  let base_path = base_path () in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Fs_compat.remove_tree base_path)
    (fun () ->
      Eio_main.run
      @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ keeper ]
      @@ fun fx ->
      Eio.Switch.run
      @@ fun _sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path in
      let config = Masc.Mcp_server.workspace_config state in
      ignore (Masc.Workspace.init config ~agent_name:(Some "test"));
      Server_auth.For_testing.restore_server_state (Some state);
      let clock = Eio.Stdenv.clock env in
      let router =
        Server_keeper_oauth_http.add_routes ~clock (Http.Router.create ())
      in
      f ~fx ~base_path ~clock ~router)
;;

let with_disconnect_router f =
  with_identity_router
  @@ fun ~fx ~base_path ~clock ~router ->
  let headers =
    Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
  in
  f ~base_path ~clock ~router ~headers
;;

(* Put a Keeper in the state the login route would have left it in: a refresh
   token on file, an access token in the environment scope, and the tool
   catalog written for the provider. *)
let seed_attachment ?(account = Keeper_oauth_account.default) ?(name = keeper) base_path provider =
  let scope = Masc.Keeper_secret_projection.Keeper_secret in
  let places = Keeper_oauth_provider.places provider ~account in
  (match
     Masc.Keeper_secret_projection.set_file_entry ~base_path ~keeper_name:name ~scope
       ~container_path:places.Keeper_oauth_provider.refresh_file
       ~value:"a-refresh-token"
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "seeding the refresh token failed: %s" message);
  (match
     Masc.Keeper_secret_projection.set_env_entry ~base_path ~keeper_name:name ~scope
       ~name:places.Keeper_oauth_provider.token_env
       ~value:"an-access-token"
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "seeding the access token failed: %s" message);
  let attachment = Keeper_oauth_pending.capture_attachment ~account
    (Keeper_oauth_pending.for_base_path base_path) ~keeper:name
    ~provider_id:provider.Keeper_oauth_provider.id in
  let publication = match Keeper_oauth_pending.begin_catalog attachment with
    | Some publication -> publication
    | None -> Alcotest.fail "seeding the catalog was superseded" in
  match
    Masc.Keeper_identity_tools.save ~publication
      { Masc.Keeper_identity_tools.provider_id = provider.Keeper_oauth_provider.id
      ; provider_label = provider.Keeper_oauth_provider.label
      ; discovered_at = 0.
      ; tools = []
      }
  with
  | Keeper_oauth_pending.Published () -> ()
  | Keeper_oauth_pending.Publication_superseded -> Alcotest.fail "seeding the catalog was superseded"
  | Keeper_oauth_pending.Publication_failed message -> Alcotest.failf "seeding the catalog failed: %s" message
;;

let test_the_route_removes_the_token_the_catalog_and_writes_a_receipt () =
  with_disconnect_router
  @@ fun ~base_path ~clock:_ ~router ~headers ->
  let provider = provider_or_fail "slack" in
  seed_attachment base_path provider;
  let status, answer =
    dispatch_json ~router ~headers
      ~path:"/api/v1/keepers/oauth/disconnect"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
             [ "keeper", `String keeper
             ; "provider", `String provider.Keeper_oauth_provider.id
             ]))
      ()
  in
  check int "the route answers 200" 200 status;
  check bool "and says the service was not asked to revoke" true
    (member answer "revocation" = Some (`Assoc [ "kind", `String "not_asked" ]));
  check bool "and the answer names the provider" true
    (member answer "provider" = Some (`String provider.Keeper_oauth_provider.id));
  (* The refresh token is gone from the Keeper's secret scope. *)
  (match
     Masc.Keeper_secret_projection.read_file_entry ~base_path ~keeper_name:keeper
       ~scope:Masc.Keeper_secret_projection.Keeper_secret
       ~container_path:provider.Keeper_oauth_provider.refresh_token_file
   with
   | Ok None -> ()
   | Ok (Some _) -> Alcotest.fail "the refresh token is still on file"
   | Error message -> Alcotest.failf "reading the refresh token failed: %s" message);
  (* The tool catalog is gone, so the next turn stops offering its tools. *)
  (match
     Masc.Keeper_identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name:keeper
       ~provider_id:provider.Keeper_oauth_provider.id
   with
   | Ok None -> ()
   | Ok (Some _) -> Alcotest.fail "the tool catalog is still on file"
   | Error message -> Alcotest.failf "reading the catalog failed: %s" message);
  (* A receipt records what was removed. *)
  let receipt_path =
    Filename.concat
      (Filename.concat
         (Filename.concat
            (Filename.concat
               (Filename.concat base_path ".masc")
               "identity")
            "disconnects")
         keeper)
      (provider.Keeper_oauth_provider.id ^ ".json")
  in
  check bool "a receipt was written" true (Sys.file_exists receipt_path);
  check bool "response confirms the receipt" true
    (member answer "receipt_status" = Some (`String "recorded"));
  let receipt =
    Yojson.Safe.from_file receipt_path
  in
  check bool "the saved receipt records the same operation" true (Yojson.Safe.equal receipt answer);
  check bool "it names the provider" true
    (member receipt "provider" = Some (`String provider.Keeper_oauth_provider.id));
  check bool "and says the refresh token was deleted" true
    (match member receipt "deleted" with
     | Some (`Assoc fields) -> List.assoc_opt "refresh_token" fields = Some (`Bool true)
     | _ -> false)
;;

let test_an_unknown_keeper_or_provider_is_refused () =
  with_disconnect_router
  @@ fun ~base_path:_ ~clock:_ ~router ~headers ->
  let status, answer =
    dispatch_json ~router ~headers
      ~path:"/api/v1/keepers/oauth/disconnect"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc [ "keeper", `String keeper; "provider", `String "not-a-provider" ]))
      ()
  in
  check int "an undeclared provider is a bad request" 400 status;
  check bool "with a reason" true (member answer "error" <> None)
;;

(* The secrets every Keeper reads lie beside the folders of the Keepers, in one
   whose name no Keeper can have. *)
let test_the_shared_secrets_are_no_keepers_login () =
  with_disconnect_router
  @@ fun ~base_path ~clock:_ ~router ~headers ->
  let module Secrets = Masc.Keeper_secret_projection in
  let provider = provider_or_fail "slack" in
  let places = Keeper_oauth_provider.places provider ~account:Keeper_oauth_account.default in
  let token = places.Keeper_oauth_provider.token_env in
  (match
     Secrets.set_env_entry ~base_path ~keeper_name:keeper ~scope:Secrets.Shared_secret
       ~name:token ~value:"a-shared-token"
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "seeding the shared token failed: %s" message);
  let status, _ =
    dispatch_json ~router ~headers
      ~path:"/api/v1/keepers/oauth/disconnect"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
             [ "keeper", `String (Filename.basename (Secrets.shared_secret_root ~base_path))
             ; "provider", `String provider.Keeper_oauth_provider.id
             ]))
      ()
  in
  check int "a bad request" 400 status;
  check bool "the shared token is still filed" true
    (Secrets.env_entry_in_scope ~base_path ~keeper_name:keeper ~scope:Secrets.Shared_secret token
     = Ok (Some "a-shared-token"))
;;

(* A choice that is not a yes or a no stops the request before anything is
   deleted: read as "no" it would keep a token alive at the service that the
   operator asked to have revoked. *)
let test_a_malformed_revoke_choice_deletes_nothing () =
  with_disconnect_router
  @@ fun ~base_path ~clock:_ ~router ~headers ->
  let provider = provider_or_fail "slack" in
  seed_attachment base_path provider;
  let status, _ =
    dispatch_json ~router ~headers
      ~path:"/api/v1/keepers/oauth/disconnect"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
             [ "keeper", `String keeper
             ; "provider", `String provider.Keeper_oauth_provider.id
             ; "revoke", `String "yes"
             ]))
      ()
  in
  check int "a bad request" 400 status;
  check bool "the attachment is still there" true
    (match
       Masc.Keeper_identity_tools.load ~account:Keeper_oauth_account.default ~base_path
         ~keeper_name:keeper ~provider_id:provider.Keeper_oauth_provider.id
     with
     | Ok (Some _) -> true
     | Ok None | Error _ -> false)
;;

(* A Keeper with no token to revoke, so that no service is asked: the answer
   still tells whether the choice arrived. *)
let test_the_route_hands_over_the_revoke_choice () =
  with_disconnect_router
  @@ fun ~base_path:_ ~clock:_ ~router ~headers ->
  let provider = provider_or_fail "slack" in
  let revocation choice =
    let status, answer =
      dispatch_json ~router ~headers
        ~path:"/api/v1/keepers/oauth/disconnect"
        ~body:
          (Yojson.Safe.to_string
             (`Assoc
               [ "keeper", `String keeper
               ; "provider", `String provider.Keeper_oauth_provider.id
               ; "revoke", `Bool choice
               ]))
        ()
    in
    check int "the route answers 200" 200 status;
    member answer "revocation"
  in
  check bool "a yes looks for a token to revoke" true
    (revocation true = Some (`Assoc [ "kind", `String "not_published" ]));
  check bool "a no does not" true
    (revocation false = Some (`Assoc [ "kind", `String "not_asked" ]))
;;

(* ---- a login that several Keepers use ---- *)

(* By hand: [Masc_test_deps] has a builder, but a program that links it
   publishes the single-user access, and this one runs with real roles. *)
let new_keeper_meta name =
  let module Schema = Masc.Keeper_meta_json_current_schema in
  let value = function
    | Schema.Schema -> `String "masc.keeper_meta.v2"
    | Schema.Name -> `String name
    | Schema.Trace_id -> `String ("trace-" ^ name)
    | Schema.Created_at | Schema.Updated_at -> `String "1970-01-01T00:00:00Z"
    | Schema.Last_proactive_outcome -> `String "never_started"
    | Schema.Instructions | Schema.Last_proactive_reason | Schema.Last_proactive_preview ->
      `String ""
    | Schema.Paused -> `Bool false
    | Schema.Total_cost_usd | Schema.Last_turn_ts | Schema.Last_proactive_ts
    | Schema.Last_visible_proactive_ts -> `Float 0.
    | Schema.Message_scope_ack_id | Schema.Usage_cursor | Schema.Last_usage_resolution
    | Schema.Latched_reason | Schema.Current_task_id | Schema.Keeper_id -> `Null
    | Schema.Total_turns | Schema.Total_input_tokens | Schema.Total_output_tokens
    | Schema.Total_tokens | Schema.Last_input_tokens | Schema.Last_output_tokens
    | Schema.Last_total_tokens | Schema.Last_latency_ms | Schema.Proactive_count_total
    | Schema.Proactive_visible_count_total | Schema.Last_turn_id -> `Int 0
  in
  Masc.Keeper_meta_json_parse.meta_of_json
    (Schema.object_of_field_values
       (List.map (fun field -> field, value field) Schema.all_fields))
;;

let make_keeper name =
  let config =
    match Server_auth.current_server_state () with
    | Some state -> Masc.Mcp_server.workspace_config state
    | None -> Alcotest.fail "the fixture server state is not installed"
  in
  match
    Result.bind (new_keeper_meta name) (Masc.Keeper_meta_store.replace_snapshot config)
  with
  | Ok () -> ()
  | Error message -> Alcotest.failf "the Keeper %s was not made: %s" name message
;;

let strings = function
  | Some (`List values) ->
    List.map (function `String value -> value | _ -> Alcotest.fail "not a string") values
  | Some _ | None -> Alcotest.fail "the answer has no such list"
;;

let strings_at row field =
  match member row field with
  | Some (`String value) -> [ value ]
  | Some _ | None -> []
;;

let test_the_routes_share_a_login_and_delete_it () =
  with_disconnect_router
  @@ fun ~base_path ~clock:_ ~router ~headers ->
  let provider = provider_or_fail "slack" in
  let provider_id = provider.Keeper_oauth_provider.id in
  let account = Keeper_oauth_account.default in
  seed_attachment base_path provider;
  (match
     Keeper_oauth_client_store.save_binding ~issuer:"https://auth.example.com"
       ~path:
         (Masc.Keeper_identity_tools.client_binding_path ~account ~base_path ~keeper_name:keeper
            ~provider_id)
       (Keeper_oauth_client_store.Bound_to_registered
          { client_id = "the-client"; client_secret = None; secret_expires_at = None })
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "seeding the client failed: %s" message);
  make_keeper keeper;
  make_keeper "second";
  let post path fields =
    dispatch_json ~router ~headers
      ~path:("/api/v1/keepers/oauth/" ^ path)
      ~body:(Yojson.Safe.to_string (`Assoc (("provider", `String provider_id) :: fields)))
      ()
  in
  let share keepers =
    post "share"
      [ "keeper", `String keeper; "keepers", `List (List.map (fun name -> `String name) keepers) ]
  in
  let status, answer =
    dispatch_json ~meth:"GET" ~router ~headers
      ~path:("/api/v1/keepers/oauth/share-choices?provider=" ^ provider_id)
      ~body:"" ()
  in
  check int "whom it can be given to is answered" 200 status;
  check (list (pair string string)) "with what each of them holds"
    [ keeper, "its_own"; "second", "none" ]
    (match member answer "keepers" with
     | Some (`List rows) ->
       List.concat_map
         (fun row -> List.combine (strings_at row "keeper") (strings_at row "login"))
         rows
     | Some _ | None -> []);
  let status, answer = share [ "nobody" ] in
  check int "a Keeper that is not there gets no login" 400 status;
  check bool "and the reason names it" true
    (match member answer "error" with
     | Some (`String reason) -> Str.string_match (Str.regexp ".*nobody") reason 0
     | Some _ | None -> false);
  let definitions = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.mkdir_p definitions;
  Out_channel.with_open_bin (Filename.concat definitions "somebodys.toml") (fun file ->
    Out_channel.output_string file "[keeper]\nowned_by_person = true\n");
  make_keeper "somebodys";
  check int "a person's own Keeper gets no login of the operator's" 400
    (fst (share [ "second"; "somebodys" ]));
  check bool "and with one such name nobody gets it" true
    (Keeper_shared_login.users ~base_path ~provider_id ~account = Ok []);
  check int "keepers that are not names are refused" 400
    (fst (post "share" [ "keeper", `String keeper; "keepers", `String "second" ]));
  let status, answer = share [ "second" ] in
  check int "sharing answers 200" 200 status;
  check (list string) "with the Keepers that use the login" [ keeper; "second" ]
    (strings (member answer "keepers"));
  check (list string) "and nobody left out" [] (strings (member answer "not_added"));
  check bool "the second Keeper has the tool list, without asking the service" true
    (match
       Masc.Keeper_identity_tools.load ~account ~base_path ~keeper_name:"second" ~provider_id
     with
     | Ok (Some _) -> true
     | Ok None | Error _ -> false);
  let row =
    match
      Server_keeper_oauth.attached_tools_json ~base_path ~reads_keeper:(Fun.const true)
        ~keeper:"second" ()
    with
    | `List rows ->
      List.find (fun row -> member row "provider" = Some (`String provider_id)) rows
    | _ -> Alcotest.fail "the listing is not a list"
  in
  check bool "the screen is told that its login is shared" true
    (match member row "accounts" with
     | Some (`List [ held ]) -> member held "shared" = Some (`Bool true)
     | Some _ | None -> false);
  check bool "and with whom" true
    (match member row "shared_logins" with
     | Some (`List [ shared ]) -> strings (member shared "keepers") = [ keeper; "second" ]
     | Some _ | None -> false);
  let status, _ =
    post "disconnect" [ "keeper", `String "second"; "revoke", `Bool true ]
  in
  check int "one Keeper cannot have it revoked for the others" 400 status;
  let status, answer = post "logins/delete" [] in
  check int "deleting it answers 200" 200 status;
  check (list string) "with the Keepers that lost it" [ keeper; "second" ]
    (strings (member answer "keepers"));
  check bool "the service was not asked to revoke" true
    (member answer "revocation" = Some (`Assoc [ "kind", `String "not_asked" ]));
  check bool "no token is in the answer" false
    (Str.string_match (Str.regexp ".*a-refresh-token") (Yojson.Safe.to_string answer) 0);
  check int "there is nothing to delete then" 400 (fst (post "logins/delete" []))
;;

(* Which services a Keeper is signed in to, and who else holds the login, is
   for the readers of each of those Keepers. Three hold the service here: the
   Admin may read the two that share a login, and the Member only the third. *)
let test_attached_tools_name_only_keepers_the_reader_may_read () =
  with_identity_router
  @@ fun ~(fx : Masc_test_rbac_fixture.t) ~base_path ~clock:_ ~router ->
  let previous_startup = Masc.Server_startup_state.snapshot () in
  Fun.protect
    ~finally:(fun () -> Masc.Server_startup_state.For_testing.restore previous_startup)
  @@ fun () ->
  (* The route answers 503 until the server says it is ready. *)
  Masc.Server_startup_state.mark_state_ready ();
  let provider = provider_or_fail "slack" in
  let provider_id = provider.Keeper_oauth_provider.id in
  let account = Keeper_oauth_account.default in
  let colleague = "colleague-fixture" in
  let members_own = "members-own-fixture" in
  Masc_test_rbac_fixture.register_operator_keeper fx colleague;
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"members-own-id" ~engine_name:members_own;
  List.iter
    (fun name -> seed_attachment ~name base_path provider)
    [ keeper; colleague; members_own ];
  let written = function
    | Ok () -> ()
    | Error message -> Alcotest.failf "the shared login was not written: %s" message
  in
  written
    (Keeper_shared_login.save ~base_path ~provider_id ~account
       { Keeper_shared_login.access_token = "a-shared-token"
       ; expires_at = None
       ; refresh_token = None
       ; client =
           { Keeper_oauth_client_store.binding =
               Keeper_oauth_client_store.Bound_to_metadata_document
                 { client_id = "https://masc.example.org/client" }
           ; issuer = None
           }
       ; moving = false
       });
  List.iter
    (fun keeper ->
      written (Keeper_shared_login.write_use ~base_path ~keeper ~provider_id ~account))
    [ keeper; colleague ];
  let read headers name =
    dispatch_json ~meth:"GET" ~router ~headers
      ~path:("/api/v1/keepers/oauth/attached-tools?keeper=" ^ name)
      ~body:"" ()
  in
  let service_in answer =
    match member answer "providers" with
    | Some (`List rows) ->
      List.find (fun row -> member row "provider" = Some (`String provider_id)) rows
    | Some _ | None -> Alcotest.fail "the answer lists no service"
  in
  let shared_login_in answer =
    match member (service_in answer) "shared_logins" with
    | Some (`List [ shared ]) -> shared
    | Some _ | None -> Alcotest.fail "the service has no shared login"
  in
  let others_on answer =
    ( strings (member (service_in answer) "also_on")
    , strings (member (shared_login_in answer) "keepers") )
  in
  let mentions name json =
    match Str.search_forward (Str.regexp_string name) (Yojson.Safe.to_string json) 0 with
    | (_ : int) -> true
    | exception Not_found -> false
  in
  List.iter
    (fun (reader, headers, readable, others, refused) ->
      let status, answer = read headers readable in
      check int (reader ^ " reads a Keeper they may read") 200 status;
      check (pair (list string) (list string))
        (reader ^ " sees who else holds the service, and who uses the shared login")
        others (others_on answer);
      check bool (reader ^ " does not hear of the other Keeper") false (mentions refused answer);
      let refusal = read headers refused in
      check int (reader ^ " is refused the other Keeper") 403 (fst refusal);
      check bool (reader ^ " is told no more than of a name nobody has") true
        (refusal = read headers "nobody"))
    [ ( "the Admin", Masc_test_rbac_fixture.admin_headers fx, keeper
      , ([ colleague ], [ colleague; keeper ]), members_own )
    ; ( "the Member", Masc_test_rbac_fixture.worker_headers fx, members_own
      , ([], []), keeper )
    ];
  (* Interleave a detach with rendering the shared login. The service
     and its account chip must use the same default catalog, even if its
     file disappears while the other users of the login are checked. *)
  let removed = ref false in
  let reads_keeper name =
    if not !removed && String.equal name colleague then (
      Sys.remove
        (Masc.Keeper_identity_tools.catalog_path ~base_path ~keeper_name:keeper
           ~provider_id ~account);
      removed := true);
    String.equal name colleague || String.equal name keeper
  in
  let providers = Server_keeper_oauth.attached_tools_json ~base_path ~reads_keeper ~keeper () in
  let row = service_in (`Assoc [ "providers", providers ]) in
  check bool "the detach ran during the listing" true !removed;
  let has_default =
    match member row "accounts" with
    | Some (`List accounts) ->
      List.exists (fun item -> member item "account" = Some (`String "default")) accounts
    | _ -> Alcotest.fail "the listing did not return the accounts"
  in
  check bool "the service and default account agree" true
    (member row "attached" = Some (`Bool has_default));
  let _, next = read (Masc_test_rbac_fixture.admin_headers fx) keeper in
  check bool "the next request observes the detach" true
    (member (service_in next) "attached" = Some (`Bool false));
  (* A record of who uses the login is filed in a folder with its Keeper's
     name. One that does not read is told without saying whose it is. *)
  Out_channel.with_open_bin
    (Filename.concat
       (Keeper_shared_login.uses_dir ~base_path ~keeper:colleague)
       (provider_id ^ ".json"))
    (fun channel -> Out_channel.output_string channel "[]");
  let status, answer = read (Masc_test_rbac_fixture.worker_headers fx) members_own in
  check int "the Member still reads their Keeper" 200 status;
  check bool "the Member hears that the users cannot be read" true
    (Option.is_some (member (shared_login_in answer) "problem"));
  check bool "the Member does not hear whose record it is" false (mentions colleague answer)
;;

let refresh_token_of base_path provider ~account =
  match
    Masc.Keeper_secret_projection.read_file_entry ~base_path ~keeper_name:keeper
      ~scope:Masc.Keeper_secret_projection.Keeper_secret
      ~container_path:(Keeper_oauth_provider.places provider ~account).Keeper_oauth_provider.refresh_file
  with
  | Ok value -> value
  | Error message -> Alcotest.failf "reading the refresh token failed: %s" message
;;

let catalog_of base_path provider ~account =
  match
    Masc.Keeper_identity_tools.load ~base_path ~keeper_name:keeper
      ~provider_id:provider.Keeper_oauth_provider.id ~account
  with
  | Ok catalog -> catalog
  | Error message -> Alcotest.failf "reading the catalog failed: %s" message
;;

let workspace_config_of_fixture () =
  match Server_auth.current_server_state () with
  | Some state -> Masc.Mcp_server.workspace_config state
  | None -> Alcotest.fail "the fixture server state is not installed"
;;

let work_account () =
  match Keeper_oauth_account.of_string "work" with
  | Ok account -> account
  | Error problem -> Alcotest.failf "work is not an account name: %s" problem
;;

(* The request names the account; the other account's token and catalog
   stay, and the receipt is written under the account it describes. *)
let test_disconnecting_one_account_leaves_the_other () =
  with_disconnect_router
  @@ fun ~base_path ~clock:_ ~router ~headers ->
  let provider = provider_or_fail "slack" in
  let work = work_account () in
  seed_attachment base_path provider;
  seed_attachment ~account:work base_path provider;
  let status, answer =
    dispatch_json ~router ~headers
      ~path:"/api/v1/keepers/oauth/disconnect"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
             [ "keeper", `String keeper
             ; "provider", `String provider.Keeper_oauth_provider.id
             ; "account", `String "work"
             ]))
      ()
  in
  check int "the route answers 200" 200 status;
  check bool "and the answer names the account" true
    (member answer "account" = Some (`String "work"));
  check bool "the work account's refresh token is gone" true
    (refresh_token_of base_path provider ~account:work = None);
  check bool "and its catalog" true (catalog_of base_path provider ~account:work = None);
  check bool "the default account's refresh token stays" true
    (refresh_token_of base_path provider ~account:Keeper_oauth_account.default
     = Some "a-refresh-token");
  check bool "and so does its catalog" true
    (Option.is_some (catalog_of base_path provider ~account:Keeper_oauth_account.default));
  let receipts =
    Filename.concat
      (Filename.concat (Masc.Keeper_identity_tools.identity_dir ~base_path) "disconnects")
      keeper
  in
  check bool "the receipt is the work account's" true
    (Sys.file_exists
       (Filename.concat (Filename.concat receipts "work")
          (provider.Keeper_oauth_provider.id ^ ".json")));
  check bool "and no receipt says the default account was disconnected" false
    (Sys.file_exists
       (Filename.concat receipts (provider.Keeper_oauth_provider.id ^ ".json")))
;;

(* A name that is there and malformed is refused before anything is deleted,
   not read as the default account. *)
let test_a_malformed_account_is_refused () =
  with_disconnect_router
  @@ fun ~base_path ~clock:_ ~router ~headers ->
  let provider = provider_or_fail "slack" in
  seed_attachment base_path provider;
  List.iter
    (fun (why, account) ->
      let status, answer =
        dispatch_json ~router ~headers
          ~path:"/api/v1/keepers/oauth/disconnect"
          ~body:
            (Yojson.Safe.to_string
               (`Assoc
                 [ "keeper", `String keeper
                 ; "provider", `String provider.Keeper_oauth_provider.id
                 ; "account", account
                 ]))
          ()
      in
      check int (why ^ " is a bad request") 400 status;
      check bool (why ^ " says why") true (member answer "error" <> None))
    [ "an uppercase name", `String "Work"
    ; "a path", `String "../default"
    ; "a number", `Int 3
    ];
  List.iter
    (fun extra ->
       let body = Yojson.Safe.to_string
         (`Assoc ([ "keeper", `String keeper; "provider", `String provider.Keeper_oauth_provider.id ]
                  @ extra)) in
       let status, _ = dispatch_json ~router ~headers
         ~path:"/api/v1/keepers/oauth/disconnect" ~body () in
       check int "ambiguous disconnect rejected before deletion" 400 status)
    [ [ "account", `String "default"; "account", `String "work" ]
    ; [ "keeper", `String "other" ]
    ; [ "provider", `String "other" ]
    ; [ "revoke", `Bool false; "revoke", `Bool true ]
    ; [ "revoke", `Null ]
    ; [ "acount", `String "work" ]
    ];
  check bool "the default account's refresh token is untouched" true
    (refresh_token_of base_path provider ~account:Keeper_oauth_account.default
     = Some "a-refresh-token")
;;

let test_disconnect_incomplete_or_unrecorded () =
  let run failure =
    with_disconnect_router
    @@ fun ~base_path ~clock:_ ~router ~headers ->
    let provider = provider_or_fail "slack" in
    let provider_id = provider.Keeper_oauth_provider.id in
    let account = Keeper_oauth_account.default in
    seed_attachment base_path provider;
    let catalog = Masc.Keeper_identity_tools.catalog_path ~base_path
      ~keeper_name:keeper ~account ~provider_id in
    let receipt =
      Filename.concat (Masc.Keeper_identity_tools.identity_dir ~base_path)
        (Filename.concat "disconnects" (Filename.concat keeper (provider_id ^ ".json")))
    in
    (* Use directories as file targets so even a privileged runner gets
       a real unlink or rename failure, independent of mode bits. *)
    (match failure with
     | `Catalog -> Sys.remove catalog; Unix.mkdir catalog 0o700
     | `Receipt -> Fs_compat.mkdir_p receipt
     | `Marker ->
         Fs_compat.mkdir_p (Filename.concat (Masc.Keeper_identity_tools.identity_dir ~base_path)
           (Filename.concat "cimd-rejected" (provider_id ^ ".json"))));
    let status, answer =
      dispatch_json ~router ~headers ~path:"/api/v1/keepers/oauth/disconnect"
        ~body:(Yojson.Safe.to_string
          (`Assoc [ "keeper", `String keeper; "provider", `String provider_id ])) ()
    in
    check bool "the token was already removed" true
      (refresh_token_of base_path provider ~account = None);
    if failure = `Catalog then (
      check int "failure after deletion began is not a request refusal" 500 status;
      check bool "unconfirmed outcome" true
        (member answer "error_code" = Some (`String "disconnect_unconfirmed"));
      check bool "no receipt claims a complete deletion" false (Sys.file_exists receipt))
    else (
      check int "the completed local detach is still reported" 200 status;
      check bool "the tool catalog was removed" false (Sys.file_exists catalog);
      let expected_status = if failure = `Receipt then "unconfirmed" else "recorded" in
      let expected_reset = if failure = `Marker then "unconfirmed" else "cleared" in
      check bool "receipt storage and registration reset have separate results" true
        (member answer "receipt_status" = Some (`String expected_status)
         && member answer "registration_reset" = Some (`String expected_reset));
      check bool "local deletion facts are preserved" true
        (match member answer "deleted" with
         | Some deleted ->
           member deleted "tool_catalog" = Some (`Bool true)
           && member deleted "refresh_token" = Some (`Bool true)
         | None -> false))
  in
  List.iter run [ `Catalog; `Receipt; `Marker ]
;;

(* gh holds one login per host. Every door that would capture a GitHub
   login under another account refuses with the provider's own reason --
   compared exactly, because the gh lookup behind the door also fails in a
   test and would otherwise pass for the refusal. *)
let test_a_gh_service_refuses_another_account_at_every_door () =
  with_disconnect_router
  @@ fun ~base_path:_ ~clock ~router:_ ~headers:_ ->
  let config = workspace_config_of_fixture () in
  let github = provider_or_fail "github" in
  let work = work_account () in
  let expected =
    match Keeper_oauth_provider.accepts_account github work with
    | Error reason -> reason
    | Ok () -> Alcotest.fail "github accepted a second account"
  in
  let refused door = function
    | Ok _ -> Alcotest.failf "%s accepted a second GitHub account" door
    | Error reason -> check string (door ^ " refuses with the provider's reason") expected reason
  in
  refused "start"
    (Server_keeper_oauth.start ~clock ~config ~keeper ~provider_id:"github" ~account:work
       ~now:(fun () -> 0.) ());
  refused "refresh_tools"
    (Server_keeper_oauth.refresh_tools ~clock ~config ~keeper ~provider_id:"github"
       ~account:work ~now:0.);
  refused "disconnect"
    (Server_keeper_oauth.disconnect ~clock ~config ~keeper ~provider_id:"github"
       ~account:work ~revoke:false ~now:0. () |> Result.map_error detach_message)
;;

(* The status read names its account in the query. A malformed one is a bad
   request; a well-formed one with no such attempt is an ordinary answer. *)
let test_attempt_status_refuses_a_malformed_account () =
  with_disconnect_router
  @@ fun ~base_path:_ ~clock:_ ~router ~headers ->
  let status account =
    fst
      (dispatch_json ~meth:"GET" ~router ~headers
         ~path:
           (Printf.sprintf
              "/api/v1/keepers/oauth/attempt-status?keeper=%s&provider=slack&attempt_id=none&account=%s"
              keeper account)
         ~body:"" ())
  in
  check int "an uppercase account is a bad request" 400 (status "Work");
  check int "a well-formed one is answered" 200 (status "work")
;;

module Store = Keeper_oauth_client_store

let binding_path base_path provider =
  Masc.Keeper_identity_tools.client_binding_path ~account:Keeper_oauth_account.default ~base_path ~keeper_name:keeper
    ~provider_id:provider.Keeper_oauth_provider.id

let registered ?secret client_id =
  { Store.Registered.client_id; client_secret = secret; secret_expires_at = None }

let workspace_config () =
  match Server_auth.current_server_state () with
  | Some state -> Masc.Mcp_server.workspace_config state
  | None -> Alcotest.fail "the fixture server state is not installed"

(* What the callback stores, stage by stage. The record of the client the
   last login used goes away with the old refresh token, so a publication
   cut between the token and the client leaves no client record -- never the
   new token beside the old client -- and the client stage records the
   client that redeemed this code. *)
let test_a_finished_login_records_the_client_that_redeemed_it () =
  with_disconnect_router
  @@ fun ~base_path ~clock:_ ~router:_ ~headers:_ ->
  let provider = provider_or_fail "slack" in
  (match Store.save_binding ~path:(binding_path base_path provider)
           (Store.Bound_to_registered (registered "previous-login"))
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "seeding the previous binding failed: %s" message);
  let finished =
    { Keeper_oauth_session.keeper
    ; provider_id = provider.Keeper_oauth_provider.id
    ; account = Keeper_oauth_account.default
    ; issuer = "https://auth.example.com"
    ; access_token = "new-access"
    ; expiry = Keeper_oauth_session.Renewable { expires_at = Some 100.; refresh_token = "new-refresh" }
    ; client = Store.Registered (registered "this-login")
    ; others = []
    }
  in
  let write stage =
    match Server_keeper_oauth.write_finished_credential ~base_path ~provider ~finished stage with
    | Ok () -> ()
    | Error message -> Alcotest.failf "the write failed: %s" message
  in
  write Keeper_oauth_pending.Refresh_token;
  check bool "the previous login's client is gone with its token" true
    (Store.load_binding ~path:(binding_path base_path provider) = Ok None);
  check bool "and the new refresh token is on file" true
    (Masc.Keeper_secret_projection.read_file_entry ~base_path ~keeper_name:keeper
       ~scope:Masc.Keeper_secret_projection.Keeper_secret
       ~container_path:provider.Keeper_oauth_provider.refresh_token_file
     = Ok (Some "new-refresh"));
  write Keeper_oauth_pending.Client;
  check bool "the client that redeemed this code is recorded" true
    (Store.load_binding ~path:(binding_path base_path provider)
     = Ok (Some (Store.Bound_to_registered (registered "this-login"))))
;;

(* Revocation names the client the token was issued to, not the install's
   app, and the record goes with the token. *)
let test_disconnect_revokes_with_the_logins_client_and_forgets_it () =
  with_disconnect_router
  @@ fun ~base_path ~clock ~router:_ ~headers:_ ->
  let provider = provider_or_fail "slack" in
  seed_attachment base_path provider;
  let identity_dir = Masc.Keeper_identity_tools.identity_dir ~base_path in
  (match
     Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default
       { Store.App.client_id = "someone-elses-app"; client_secret = None; scopes = [] }
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "seeding the app failed: %s" message);
  (match Store.save_binding ~path:(binding_path base_path provider)
           (Store.Bound_to_registered (registered "per-login-client"))
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "seeding the binding failed: %s" message);
  let revoked = ref [] in
  let transports =
    { Masc.Keeper_identity_tools.mcp_post =
        { Mcp_client.deadline_s = 60.
        ; send =
            (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ ->
              Alcotest.fail "disconnect reached the MCP server")
        }
    ; endpoint_post = (fun _ -> Alcotest.fail "reached a Remote_ssh endpoint")
    ; token_post = (fun ~url ~headers:_ ~body ->
          revoked := (url, body) :: !revoked;
          Ok (200, "{}"))
    ; discover = (fun ~mcp_url:_ ->
          Ok
            { Keeper_oauth_discovery.resource = "https://mcp.example.com/mcp"
            ; issuer = "https://auth.example.com"
            ; authorize_url = https "https://auth.example.com/authorize"
            ; token_url = https "https://auth.example.com/token"
            ; registration_url = Not_offered
            ; revocation_endpoint = Offered (https "https://auth.example.com/revoke")
            ; scopes_supported = []
            ; token_endpoint_auth_methods_supported = []
            ; iss_parameter_supported = false
            ; supports_public_cimd = false
            ; supports_pkce_s256 = true
            })
    }
  in
  (match
     Server_keeper_oauth.disconnect ~account:Keeper_oauth_account.default ~transports ~clock ~config:(workspace_config ())
       ~keeper ~provider_id:provider.Keeper_oauth_provider.id ~revoke:true ~now:0. ()
   with
   | Ok _ -> ()
   | Error message -> Alcotest.failf "disconnect failed: %s" (detach_message message));
  let form body =
    List.map (fun (key, values) -> key, String.concat "," values) (Uri.query_of_encoded body)
  in
  (match !revoked with
   | [ (url, body) ] ->
     check string "sent to the revocation endpoint" "https://auth.example.com/revoke" url;
     check (option string) "named the client the token was issued to"
       (Some "per-login-client") (List.assoc_opt "client_id" (form body))
   | revocations ->
     Alcotest.failf "expected one revocation, saw %d" (List.length revocations));
  check bool "the record of the login's client is gone" true
    (Store.load_binding ~path:(binding_path base_path provider) = Ok None)
;;

(* When the client the token was issued to cannot be named, nothing is sent
   to the provider and the receipt says why: an empty client_id would only
   come back as the provider's refusal. The same holds when the provider names
   a revocation address the token cannot go to. *)
let test_disconnect_sends_no_revoke_it_cannot_make () =
  let disconnect_with
        ?(revocation_endpoint =
          Keeper_oauth_discovery.Offered (https "https://auth.example.com/revoke"))
        binding =
    with_disconnect_router
    @@ fun ~base_path ~clock ~router:_ ~headers:_ ->
    let provider = provider_or_fail "slack" in
    seed_attachment base_path provider;
    let path = binding_path base_path provider in
    (match binding with
     | `Absent -> ()
     | `Named ->
       (match Store.save_binding ~path (Store.Bound_to_registered (registered "named")) with
        | Ok () -> ()
        | Error message -> Alcotest.failf "seeding the binding failed: %s" message)
     | `Unreadable ->
       (* Saved first so the directory is the store's own, then torn. *)
       (match Store.save_binding ~path (Store.Bound_to_registered (registered "torn")) with
        | Ok () -> ()
        | Error message -> Alcotest.failf "seeding the binding failed: %s" message);
       Out_channel.with_open_bin path (fun oc -> output_string oc "{not json"));
    let posted = ref 0 in
    let transports =
      { Masc.Keeper_identity_tools.mcp_post =
          { Mcp_client.deadline_s = 60.
          ; send =
              (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ ->
                Alcotest.fail "disconnect reached the MCP server")
          }
      ; endpoint_post = (fun _ -> Alcotest.fail "reached a Remote_ssh endpoint")
      ; token_post = (fun ~url:_ ~headers:_ ~body:_ ->
            incr posted;
            Ok (200, "{}"))
      ; discover = (fun ~mcp_url:_ ->
            Ok
              { Keeper_oauth_discovery.resource = "https://mcp.example.com/mcp"
              ; issuer = "https://auth.example.com"
              ; authorize_url = https "https://auth.example.com/authorize"
              ; token_url = https "https://auth.example.com/token"
              ; registration_url = Not_offered
              ; revocation_endpoint
              ; scopes_supported = []
              ; token_endpoint_auth_methods_supported = []
              ; iss_parameter_supported = false
              ; supports_public_cimd = false
              ; supports_pkce_s256 = true
              })
      }
    in
    let receipt =
      match
        Server_keeper_oauth.disconnect ~account:Keeper_oauth_account.default ~transports ~clock ~config:(workspace_config ())
          ~keeper ~provider_id:provider.Keeper_oauth_provider.id ~revoke:true ~now:0. ()
      with
      | Ok receipt -> receipt
      | Error message -> Alcotest.failf "disconnect failed: %s" (detach_message message)
    in
    let kind, detail =
      match receipt with
      | `Assoc fields ->
        (match List.assoc_opt "revocation" fields with
         | Some (`Assoc revocation) ->
           (match List.assoc_opt "kind" revocation, List.assoc_opt "detail" revocation with
            | Some (`String kind), Some (`String detail) -> kind, detail
            | _ -> Alcotest.fail "the revocation has no kind and detail")
         | _ -> Alcotest.fail "the receipt has no revocation")
      | _ -> Alcotest.fail "the receipt is not an object"
    in
    !posted, kind, detail
  in
  let posted, kind, _ =
    disconnect_with
      ~revocation_endpoint:(Keeper_oauth_discovery.Unusable "http://auth.example.com/revoke")
      `Named
  in
  check int "a plaintext revocation address: nothing was sent to the provider" 0 posted;
  check string "a plaintext revocation address: the receipt says it was not sent" "not_sent" kind;
  let outcomes =
    List.map
      (fun (label, binding) ->
         let posted, kind, detail = disconnect_with binding in
         check int (label ^ ": nothing was sent to the provider") 0 posted;
         check string (label ^ ": the receipt says it was not sent") "not_sent" kind;
         detail)
      [ "no record of the login's client", `Absent
      ; "an unreadable record", `Unreadable
      ]
  in
  match outcomes with
  | [ absent; unreadable ] ->
    check bool "a torn record is not reported as a missing one" false
      (String.equal absent unreadable)
  | _ -> Alcotest.fail "expected two outcomes"
;;

let test_disconnect_records_not_sent_when_discovery_fails () =
  with_disconnect_router
  @@ fun ~base_path ~clock ~router:_ ~headers:_ ->
  let provider = provider_or_fail "slack" in
  seed_attachment base_path provider;
  let posted = ref 0 in
  let transports =
    { Masc.Keeper_identity_tools.mcp_post =
        { Mcp_client.deadline_s = 60.
        ; send =
            (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ ->
              Alcotest.fail "disconnect reached the MCP server")
        }
    ; endpoint_post = (fun _ -> Alcotest.fail "reached a Remote_ssh endpoint")
    ; token_post =
        (fun ~url:_ ~headers:_ ~body:_ ->
          incr posted;
          Ok (200, "{}"))
    ; discover =
        (fun ~mcp_url ->
          Error
            (Keeper_oauth_discovery.Transport
               { url = mcp_url; detail = "connect timeout" }))
    }
  in
  let receipt =
    match
      Server_keeper_oauth.disconnect ~account:Keeper_oauth_account.default ~transports ~clock ~config:(workspace_config ())
        ~keeper ~provider_id:provider.Keeper_oauth_provider.id ~revoke:true ~now:0. ()
    with
    | Ok receipt -> receipt
    | Error message -> Alcotest.failf "disconnect failed: %s" (detach_message message)
  in
  check int "nothing was sent to the provider" 0 !posted;
  match receipt with
  | `Assoc fields ->
    (match List.assoc_opt "revocation" fields with
     | Some (`Assoc revocation) ->
       (match
          List.assoc_opt "kind" revocation, List.assoc_opt "detail" revocation
        with
        | Some (`String kind), Some (`String detail) ->
          let expected_detail =
            Printf.sprintf "could not discover revocation endpoint: %s"
              (Keeper_oauth_discovery.error_to_string
                 (Keeper_oauth_discovery.Transport
                    { url = provider.Keeper_oauth_provider.mcp_url
                    ; detail = "connect timeout"
                    }))
          in
          check string "discovery failure is recorded as not_sent, not not_published"
            "not_sent" kind;
          check string "detail names the discovery transport error"
            expected_detail detail
        | _ -> Alcotest.fail "revocation missing kind or detail")
     | _ -> Alcotest.fail "receipt missing revocation")
  | _ -> Alcotest.fail "receipt is not an object"
;;

(* A provider that enforces the two rules real ones were measured to enforce
   on 2026-11-02: the authorize step accepts only a redirect URI registered
   for that client, and a refresh token is redeemed only by the client it was
   issued to. *)
module Fake_provider = struct
  type t =
    { mutable registrations : (string * string) list (* client_id, redirect_uri *)
    ; mutable codes : (string * string) list (* code, client_id *)
    ; mutable refresh_tokens : (string * string) list (* token, client_id *)
    ; mutable refused : string list
    }

  let create () = { registrations = []; codes = []; refresh_tokens = []; refused = [] }

  let register t ~registration_url:_ ~client_name:_ ~redirect_uri =
    let client_id = Printf.sprintf "client-%d" (List.length t.registrations + 1) in
    t.registrations <- (client_id, redirect_uri) :: t.registrations;
    Ok
      { Keeper_oauth_registration.client_id
      ; client_secret = None
      ; secret_expires_at = None
      ; issued_at = 0.
      }

  (* What the browser would come back with: a code, when the client and the
     redirect URI in the authorize URL were registered together. *)
  let authorize t url =
    let query = Uri.query (Uri.of_string url) in
    let one name =
      match List.assoc_opt name query with
      | Some [ value ] -> value
      | Some _ | None -> Alcotest.failf "authorize URL has no single %s" name
    in
    let client_id = one "client_id" and redirect_uri = one "redirect_uri" in
    if List.mem (client_id, redirect_uri) t.registrations
    then (
      let code = "code-for-" ^ client_id in
      t.codes <- (code, client_id) :: t.codes;
      Ok code)
    else (
      t.refused <- ("authorize:" ^ client_id) :: t.refused;
      Error "invalid redirect_uri")

  let token_post t ~url:_ ~headers:_ ~body =
    let form =
      List.map (fun (key, values) -> key, String.concat "," values) (Uri.query_of_encoded body)
    in
    let field name = Option.value (List.assoc_opt name form) ~default:"" in
    let client_id = field "client_id" in
    let issue () =
      let refresh = Printf.sprintf "refresh-%s-%d" client_id (List.length t.refresh_tokens) in
      t.refresh_tokens <- (refresh, client_id) :: t.refresh_tokens;
      Ok
        ( 200
        , Printf.sprintf {|{"access_token":"access-%s","refresh_token":%S,"expires_in":100}|}
            client_id refresh )
    in
    match field "grant_type" with
    | "authorization_code" when List.assoc_opt (field "code") t.codes = Some client_id -> issue ()
    | "refresh_token" when List.assoc_opt (field "refresh_token") t.refresh_tokens = Some client_id ->
      issue ()
    | grant ->
      t.refused <- (grant ^ ":" ^ client_id) :: t.refused;
      Ok (400, {|{"error":"invalid_grant"}|})

  let discover ~mcp_url:_ =
    Ok
      { Keeper_oauth_discovery.resource = "https://mcp.example.com/mcp"
      ; issuer = "https://auth.example.com"
      ; authorize_url = https "https://auth.example.com/authorize"
      ; token_url = https "https://auth.example.com/token"
      ; registration_url = Offered (https "https://auth.example.com/register")
      ; revocation_endpoint = Not_offered
      ; scopes_supported = []
      ; token_endpoint_auth_methods_supported = []
      ; iss_parameter_supported = false
      ; supports_public_cimd = false
      ; supports_pkce_s256 = true
      }
end

(* The live failure, end to end: the server's callback moves from loopback to
   a public URL between two Keepers' logins. The second login must still
   attach, and the first Keeper must still renew with the client its token
   was issued to. Reusing one install-wide client fails the first at the
   authorize step; renewing with the install's newest client fails the
   second at the token endpoint. *)
let test_logins_survive_a_moved_callback_and_each_keeper_renews () =
  with_disconnect_router
  @@ fun ~base_path ~clock:_ ~router:_ ~headers:_ ->
  let provider = provider_or_fail "linear" in
  let provider_id = provider.Keeper_oauth_provider.id in
  let fake = Fake_provider.create () in
  let pending = Keeper_oauth_pending.for_base_path base_path in
  let login ~keeper ~redirect_uri =
    let started =
      match
        Keeper_oauth_session.start ~account:Keeper_oauth_account.default ~discover:Fake_provider.discover
          ~register:(Fake_provider.register fake) ~provider ~app:None ~client_name:"masc"
          ~redirect_uri ~keeper ~pending ~now:(fun () -> 0.) ~ttl_sec:600. ()
      with
      | Ok started -> started
      | Error err ->
        Alcotest.failf "start failed: %s" (Keeper_oauth_session.start_error_to_string err)
    in
    let code =
      match Fake_provider.authorize fake started.Keeper_oauth_session.authorize_url with
      | Ok code -> code
      | Error why -> Alcotest.failf "%s: the provider refused the authorize step: %s" keeper why
    in
    let finished =
      match
        Keeper_oauth_session.finish ~post:(Fake_provider.token_post fake) ~pending
          ~state:started.Keeper_oauth_session.state ~code ~now:0. ()
      with
      | Ok finished -> finished
      | Error err ->
        Alcotest.failf "%s: finish failed: %s" keeper
          (Keeper_oauth_session.finish_error_to_string err)
    in
    match
      Keeper_oauth_pending.publish_login pending ~state:started.Keeper_oauth_session.state
        ~decide:(fun () ->
          Masc.Keeper_login_sharing.store_finished ~base_path ~provider ~finished
            ~may_use:(fun _ -> Alcotest.fail "a login for one Keeper asked about the operator")
            ~its_own:(Server_keeper_oauth.write_finished_credential ~base_path ~provider ~finished))
    with
    | Keeper_oauth_pending.Published _ ->
      ignore
        (Keeper_oauth_pending.finish pending ~state:started.Keeper_oauth_session.state
           (Ok (Keeper_oauth_pending.Tools_discovered 0)))
    | Keeper_oauth_pending.Publication_superseded -> Alcotest.fail "publication superseded"
    | Keeper_oauth_pending.Publication_failed why -> Alcotest.failf "publication failed: %s" why
  in
  login ~keeper:"first" ~redirect_uri:"http://127.0.0.1:8935/api/v1/keepers/oauth/callback";
  login ~keeper:"second"
    ~redirect_uri:"https://masc.example.org/api/v1/keepers/oauth/callback";
  check (list string) "each login registered its own client" [ "client-1"; "client-2" ]
    (List.rev_map fst fake.Fake_provider.registrations);
  let renew keeper_name =
    Masc.Keeper_identity_tools.renew_if_needed
      ~attachment:(Keeper_oauth_pending.capture_attachment ~account:Keeper_oauth_account.default pending ~keeper:keeper_name ~provider_id)
      ~token_post:(Fake_provider.token_post fake) ~discover:Fake_provider.discover ~base_path
      ~keeper_name ~provider ~now:0. ~access_token:"stale" ()
  in
  List.iter
    (fun (keeper_name, client_id) ->
      match renew keeper_name with
      | Ok credential ->
        check string (keeper_name ^ " renews through its own client")
          ("access-" ^ client_id) credential.Masc.Keeper_identity_tools.access_token
      | Error err ->
        Alcotest.failf "%s did not renew: %s" keeper_name
          (Masc.Keeper_identity_tools.renewal_error_message err))
    [ "first", "client-1"; "second", "client-2" ];
  check (list string) "the provider refused nothing" [] fake.Fake_provider.refused
;;

let with_env name value f =
  let previous = Sys.getenv_opt name in
  Unix.putenv name value;
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some previous -> Unix.putenv name previous
      | None -> Unix.unsetenv name)
    f

(* transport.http_base_url as the load of runtime.toml leaves it in the boot
   store ([None]: absent). A case that has not loaded runtime.toml still reads
   a variable of the slot's name, so the variable is absent while [f] runs.
   Both go back afterwards. *)
let with_base_url value f =
  let name = Env_config_core.http_base_url_name in
  let inherited = Sys.getenv_opt name in
  Unix.unsetenv name;
  Fun.protect ~finally:(fun () -> Option.iter (Unix.putenv name) inherited) @@ fun () ->
  let previous = Config_boot_overrides.get_typed_opt name in
  let install = function
    | Some typed -> Config_boot_overrides.set_typed name typed
    | None -> Config_boot_overrides.clear name
  in
  install (Option.map (fun url -> Config_boot_overrides.String url) value);
  Fun.protect ~finally:(fun () -> install previous) f

(* The login route's own call: a loopback provider registers and authorizes
   with 127.0.0.1 on the bound port, and a provider without one with the base
   URL. Putting the base URL back at that call site fails here. *)
let test_a_login_names_the_callback_its_provider_accepts () =
  with_disconnect_router
  @@ fun ~base_path:_ ~clock ~router:_ ~headers:_ ->
  with_base_url (Some "https://masc.example.org") @@ fun () ->
  with_env "MASC_HOST" "127.0.0.1" @@ fun () ->
  with_env "MASC_HTTP_PORT" "55137" @@ fun () ->
  let registered_for = ref [] in
  let registration_post ~url:_ ~headers:_ ~body =
    let json = Yojson.Safe.from_string body in
    (match member json "redirect_uris", member json "application_type" with
     | Some (`List [ `String uri ]), Some (`String kind) ->
       registered_for := (uri, kind) :: !registered_for
     | _ -> Alcotest.fail "expected one callback and its application type");
    Ok (201, {|{"client_id":"client-for-test"}|})
  in
  let transports =
    { Masc.Keeper_identity_tools.mcp_post =
        { Mcp_client.deadline_s = 60.
        ; send =
            (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ ->
              Alcotest.fail "a login start reached the MCP server")
        }
    ; endpoint_post = (fun _ -> Alcotest.fail "reached a Remote_ssh endpoint")
    ; token_post = (fun ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "a login start redeemed a token")
    ; discover = Fake_provider.discover
    }
  in
  let authorize_redirect ?request_authority provider_id =
    match
      Server_keeper_oauth.start ~account:Keeper_oauth_account.default ?request_authority ~transports ~registration_post ~clock
        ~config:(workspace_config ()) ~keeper ~provider_id ~now:(fun () -> 0.) ()
    with
    | Error message -> Alcotest.failf "%s start failed: %s" provider_id message
    | Ok answer ->
      (match member answer "authorize_url" with
       | Some (`String url) ->
         (match List.assoc_opt "redirect_uri" (Uri.query (Uri.of_string url)) with
          | Some [ value ] -> value
          | Some _ | None -> Alcotest.failf "%s authorize URL has no redirect_uri" provider_id)
       | _ -> Alcotest.failf "%s answered no authorize_url" provider_id)
  in
  let loopback = "http://127.0.0.1:55137/api/v1/keepers/oauth/callback" in
  let local_request_cb = "http://127.0.0.1:8935/api/v1/keepers/oauth/callback" in
  let public = "https://masc.example.org/api/v1/keepers/oauth/callback" in
  let local_authority = loopback_request_authority () in
  check string "canva authorizes with the loopback callback" loopback (authorize_redirect "canva");
  check string "linear authorizes with the base URL callback without request authority" public
    (authorize_redirect "linear");
  check string "linear authorizes with the local request callback when started locally"
    local_request_cb (authorize_redirect ~request_authority:local_authority "linear");
  check string "calendly still authorizes with the https base URL when started locally"
    public (authorize_redirect ~request_authority:local_authority "calendly");
  check (list (pair string string)) "registration follows the callback in use"
    [ loopback, "native"; public, "web"; local_request_cb, "native"; public, "web" ]
    (List.rev !registered_for)
;;

(* Inspect the actual registration JSON. A name is a choice for this login,
   never a change to the account's filed app or the next login's scopes. *)
let test_a_login_registers_under_the_name_its_provider_declares () =
  with_disconnect_router
  @@ fun ~base_path ~clock ~router ~headers:_ ->
  with_base_url (Some "https://masc.example.org") @@ fun () ->
  with_env "MASC_HOST" "127.0.0.1" @@ fun () ->
  with_env "MASC_HTTP_PORT" "8935" @@ fun () ->
  let cimd = ref false in
  let registered_as = ref [] in
  let registration_post ~url ~headers:_ ~body =
    check string "uses the discovered registration endpoint" "https://auth.example.com/register" url;
    let request = Yojson.Safe.from_string body in
    (match member request "client_name" with
     | Some (`String name) -> registered_as := name :: !registered_as
     | Some _ | None -> Alcotest.fail "registration missing client_name");
    match member request "token_endpoint_auth_method", member request "scope" with
    | Some (`String "client_secret_post"), Some (`String "mcp:connect") ->
      Ok (201, {|{"client_id":"figma-client","client_secret":"fixture-secret"}|})
    | Some (`String "none"), None -> Ok (201, {|{"client_id":"public-client"}|})
    | _ -> Alcotest.fail "wrong registration metadata"
  in
  let discovered = ref false in
  let discover ~mcp_url =
    discovered := true;
    Fake_provider.discover ~mcp_url
    |> Result.map (fun (metadata : Keeper_oauth_discovery.t) ->
         { metadata with scopes_supported = [ "published" ]; supports_public_cimd = !cimd })
  in
  let transports =
    { Masc.Keeper_identity_tools.mcp_post =
        { Mcp_client.deadline_s = 60.
        ; send =
            (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ ->
              Alcotest.fail "a login start reached the MCP server")
        }
    ; endpoint_post = (fun _ -> Alcotest.fail "reached a Remote_ssh endpoint")
    ; token_post = (fun ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "a login start redeemed a token")
    ; discover
    }
  in
  let start ?registration_client_name ~account provider_id =
    discovered := false;
    registered_as := [];
    Server_keeper_oauth.start ~account ?registration_client_name
      ~request_authority:(loopback_request_authority ()) ~transports ~registration_post ~clock
      ~config:(workspace_config ()) ~keeper ~provider_id ~now:(fun () -> 0.) ()
  in
  let login ?registration_client_name ~account provider_id expected_name =
    match start ?registration_client_name ~account provider_id with
    | Error message -> Alcotest.failf "%s start failed: %s" provider_id message
    | Ok answer ->
      check (list string) "outgoing registrations" (Option.to_list expected_name) !registered_as;
      check bool "receipt identifies the registration only when one was made" true
        (member answer "registration_client_name" = Option.map (fun s -> `String s) expected_name);
      check bool "login remains scoped to the requested account" true
        (member answer "account" = Some (`String (Keeper_oauth_account.to_string account)));
      let url =
        match member answer "authorize_url" with
        | Some (`String url) -> Uri.of_string url
        | Some _ | None -> Alcotest.fail "missing authorize_url"
      in
      let client_id, scope =
        match provider_id, expected_name with
        | "figma", Some _ -> "figma-client", "mcp:connect"
        | _, Some _ -> "public-client", "published"
        | _, None -> "work-app", "limited"
      in
      check (option string) "authorizing client" (Some client_id) (Uri.get_query_param url "client_id");
      check (option string) "scopes of that client" (Some scope) (Uri.get_query_param url "scope");
      check (option string) "name stays out of the consent query" None (Uri.get_query_param url "client_name")
  in
  let default = Keeper_oauth_account.default and work = work_account () in
  login ~account:default "figma" (Some "Claude Code");
  login ~account:default "linear" (Some "MASC");
  (match Server_keeper_oauth.set_client ~base_path ~provider_id:"figma" ~account:work
           ~client_id:"work-app" ~client_secret:None ~scopes:(Some "limited") with
   | Ok _ -> ()
   | Error message -> Alcotest.fail message);
  login ~account:work "figma" None;
  cimd := true;
  let path = Server_keeper_oauth.client_metadata_path () in
  let status, document = dispatch_json ~meth:"GET" ~router ~path ~body:"" () in
  check int "the issuer can read the document without signing in" 200 status;
  let client_id = "https://masc.example.org" ^ path in
  check bool "only the configured origin identifies the client" true
    (member document "client_id" = Some (`String client_id));
  check bool "MASC public client" true
    (member document "client_name" = Some (`String "MASC")
     && member document "token_endpoint_auth_method" = Some (`String "none")
     && member document "client_secret" = None);
  (match start ~account:default "linear" with
   | Error detail -> fail detail
   | Ok answer ->
     check (list string) "no registration request" [] !registered_as;
     check bool "no registration receipt" true (member answer "registration_client_name" = None);
     let open Yojson.Safe.Util in
     let consent = member "authorize_url" answer |> to_string |> Uri.of_string in
     check (option string) "document URL on consent" (Some client_id)
       (Uri.get_query_param consent "client_id");
     let callbacks = member "redirect_uris" document |> to_list |> List.map to_string in
     check bool "exact callback in the published document" true
       (List.exists (fun value -> Some value = Uri.get_query_param consent "redirect_uri") callbacks));
  (* Both choices continue to work when the issuer also accepts CIMD. *)
  login ~account:work "figma" None;
  login ~account:work ~registration_client_name:"MASC" "figma" (Some "MASC");
  login ~account:work "figma" None;
  with_env "MASC_HTTP_PORT" "55137" (fun () ->
    login ~account:default "linear" (Some "MASC"));
  with_base_url (Some "http://localhost:8935") (fun () ->
    let status, _ = dispatch_response ~meth:"GET" ~router ~path ~body:"" () in
    check int "no document on a local-only installation" 404 status;
    login ~account:default "linear" (Some "MASC"));
  cimd := false;
  login ~account:default "figma" (Some "Claude Code");
  List.iter
    (fun (provider, name) ->
      check bool "undeclared choice refused" true
        (Result.is_error (start ~registration_client_name:name ~account:work provider));
      check bool "refused before discovery" false !discovered;
      check (list string) "no registration on refusal" [] !registered_as)
    [ "figma", "Cursor"; "figma", "Codex"; "linear", "unknown" ]
;;

let test_a_refused_registration_names_provider_client_and_next_steps () =
  with_disconnect_router
  @@ fun ~base_path:_ ~clock ~router:_ ~headers:_ ->
  let contains haystack needle =
    let nlen = String.length needle and hlen = String.length haystack in
    let rec loop i =
      if i + nlen > hlen then false
      else if String.sub haystack i nlen = needle then true
      else loop (i + 1)
    in
    loop 0
  in
  let transports =
    { Masc.Keeper_identity_tools.mcp_post =
        { Mcp_client.deadline_s = 60.
        ; send = (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "unexpected MCP call")
        }
    ; endpoint_post = (fun _ -> Alcotest.fail "unexpected endpoint call")
    ; token_post = (fun ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "unexpected token call")
    ; discover = Fake_provider.discover
    }
  in
  let check_refusal ~provider_id ~status ~body ~expected =
    let registration_post ~url:_ ~headers:_ ~body:_ = Ok (status, body) in
    match
      Server_keeper_oauth.start ~account:Keeper_oauth_account.default
        ~request_authority:(loopback_request_authority ()) ~transports ~registration_post ~clock
        ~config:(workspace_config ()) ~keeper ~provider_id ~now:(fun () -> 0.) ()
    with
    | Ok _ -> Alcotest.failf "%s registration unexpectedly succeeded" provider_id
    | Error msg ->
      List.iter
        (fun needle ->
          check bool (Printf.sprintf "%s message mentions %S" provider_id needle) true
            (contains msg needle))
        expected
  in
  check_refusal ~provider_id:"figma" ~status:403 ~body:"Forbidden"
    ~expected:[ "Figma"; "client_name=\"Claude Code\""; "redirect_uri="; "HTTP 403"; "pre-approved or allowlisted" ];
  check_refusal ~provider_id:"linear" ~status:404 ~body:"Not Found"
    ~expected:[ "Linear"; "client_name=\"MASC\""; "redirect_uri="; "HTTP 404"; "does not support RFC 7591" ]
;;

(* An MCP server that answers the handshake and lists one tool, and keeps
   the URL and headers of every request it was sent. *)
let fake_mcp_server () =
  let sent = ref [] in
  let rpc_field body key =
    match Yojson.Safe.from_string body with
    | `Assoc pairs -> List.assoc_opt key pairs
    | _ -> None
  in
  let rpc_id body = match rpc_field body "id" with Some (`Int id) -> id | _ -> 0 in
  let rpc_method body = match rpc_field body "method" with Some (`String name) -> name | _ -> "" in
  let json body =
    Ok { Masc_http_client.status = 200; headers = [ "content-type", "application/json" ]; body }
  in
  let send ~deadline:_ ~url ~headers ~body =
    sent := (url, headers) :: !sent;
    match rpc_method body with
    | "initialize" ->
      json
        (Printf.sprintf
           {|{"jsonrpc":"2.0","id":%d,"result":{"protocolVersion":%S,"capabilities":{"tools":{}},"serverInfo":{"name":"Fixture","version":"1"}}}|}
           (rpc_id body) Mcp_transport_protocol.default_protocol_version)
    | "tools/list" ->
      json
        (Printf.sprintf
           {|{"jsonrpc":"2.0","id":%d,"result":{"tools":[{"name":"get_screenshot","description":"A screenshot of the selected node.","inputSchema":{"type":"object","properties":{}}}]}}|}
           (rpc_id body))
    | _ -> json "{}"
  in
  let transports =
    { Masc.Keeper_identity_tools.mcp_post = { Mcp_client.deadline_s = 60.; send }
    ; endpoint_post = (fun _ -> Alcotest.fail "reached a Remote_ssh endpoint")
    ; token_post = (fun ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "redeemed a token")
    ; discover = (fun ~mcp_url:_ -> Alcotest.fail "ran OAuth discovery for a provider with no login")
    }
  in
  transports, sent

let no_registration ~url:_ ~headers:_ ~body:_ =
  Alcotest.fail "registered a client for a provider with no login"

let attach_without_login ~clock ~transports ~provider_id =
  Server_keeper_oauth.start ~account:Keeper_oauth_account.default ~transports
    ~registration_post:no_registration ~clock ~config:(workspace_config ()) ~keeper
    ~provider_id ~now:(fun () -> 1_000.) ()

let authorizations sent = List.map (fun (_, headers) -> List.assoc_opt "Authorization" headers) !sent

(* A server that takes no credential is attached by listing its tools: no
   discovery, no registration, no token, and no Authorization header on any
   request. The shipped Figma desktop declaration is that case. *)
let test_a_no_credential_server_attaches_without_a_login () =
  with_disconnect_router
  @@ fun ~base_path:_ ~clock ~router:_ ~headers:_ ->
  let transports, sent = fake_mcp_server () in
  let answer =
    match attach_without_login ~clock ~transports ~provider_id:"figmadesktop" with
    | Ok answer -> answer
    | Error message -> Alcotest.failf "attach failed: %s" message
  in
  check bool "attached at once" true (member answer "attached" = Some (`Bool true));
  check bool "one tool listed" true (member answer "tool_count" = Some (`Int 1));
  check bool "no login link" true (member answer "authorize_url" = None);
  check bool "the desktop server was asked" true
    (List.exists (fun (url, _) -> String.equal url "http://127.0.0.1:3845/mcp") !sent);
  List.iter (check (option string) "authorization" None) (authorizations sent)

(* A provider the operator holds a token for, declared beside the shipped
   ones the way an operator adds one: a file in the override folder. *)
let operator_bearer_id = "apikeyfixture"
let operator_bearer_env = "APIKEYFIXTURE_TOKEN"

let with_operator_bearer_provider f =
  let root = Filename.temp_dir "masc-operator-bearer-" "" in
  let overrides_dir = Filename.concat root "identity-overrides" in
  Unix.mkdir overrides_dir 0o755;
  let declaration =
    Printf.sprintf
      {|
id = %S
label = "API Key Fixture"
mcp_url = "https://mcp.apikey.example/mcp"
credential_source = "operator_bearer"
access_token_env = %S
expires_at_env = "APIKEYFIXTURE_TOKEN_EXPIRES_AT"
refresh_token_file = "/home/keeper/.apikeyfixture/refresh_token"
renew_before_sec = 600
|}
      operator_bearer_id operator_bearer_env
  in
  Out_channel.with_open_bin (Filename.concat overrides_dir (operator_bearer_id ^ ".toml"))
    (fun channel -> Out_channel.output_string channel declaration);
  let previous = Keeper_oauth_declarations.runtime_dirs () in
  Fun.protect
    ~finally:(fun () ->
      (match previous with
       | Some dirs -> Keeper_oauth_declarations.set_runtime_dirs dirs
       | None -> Keeper_oauth_declarations.clear_runtime_dirs ());
      Fs_compat.remove_tree root)
    (fun () ->
      Keeper_oauth_declarations.set_runtime_dirs
        { Keeper_oauth_declarations.identity_dir = None; overrides_dir; client_setup_dir = None };
      f ())

let file_operator_token base_path =
  match
    Masc.Keeper_secret_projection.set_env_entry ~base_path ~keeper_name:keeper
      ~scope:Masc.Keeper_secret_projection.Keeper_secret ~name:operator_bearer_env
      ~value:"the-operators-token"
  with
  | Ok () -> ()
  | Error message -> Alcotest.failf "filing the operator's token failed: %s" message

let operator_token_filed base_path =
  match Masc.Keeper_secret_projection.local_env_for_keeper ~base_path ~keeper_name:keeper () with
  | Ok (Some entries) ->
    Array.exists (String.equal (operator_bearer_env ^ "=the-operators-token")) entries
  | Ok None -> false
  | Error message -> Alcotest.failf "reading the Keeper's secrets failed: %s" message

(* The token the operator filed is what every request carries, and attaching
   needs no browser. *)
let test_an_operator_bearer_attaches_with_the_filed_token () =
  with_disconnect_router
  @@ fun ~base_path ~clock ~router:_ ~headers:_ ->
  with_operator_bearer_provider
  @@ fun () ->
  file_operator_token base_path;
  let transports, sent = fake_mcp_server () in
  let answer =
    match attach_without_login ~clock ~transports ~provider_id:operator_bearer_id with
    | Ok answer -> answer
    | Error message -> Alcotest.failf "attach failed: %s" message
  in
  check bool "attached at once" true (member answer "attached" = Some (`Bool true));
  check bool "requests were sent" true (!sent <> []);
  List.iter
    (check (option string) "authorization" (Some "Bearer the-operators-token"))
    (authorizations sent)

(* With nothing filed the attach names the place to file it, and the server
   is not asked anything. *)
let test_an_operator_bearer_without_a_token_names_where_it_goes () =
  with_disconnect_router
  @@ fun ~base_path:_ ~clock ~router:_ ~headers:_ ->
  with_operator_bearer_provider
  @@ fun () ->
  let transports, sent = fake_mcp_server () in
  (match attach_without_login ~clock ~transports ~provider_id:operator_bearer_id with
   | Ok _ -> Alcotest.fail "attached with no token filed"
   | Error message ->
     let mentions needle =
       let n = String.length needle and m = String.length message in
       let rec from i = i + n <= m && (String.equal (String.sub message i n) needle || from (i + 1)) in
       from 0
     in
     check bool "names the env to file" true (mentions operator_bearer_env));
  check int "the server was not asked" 0 (List.length !sent)

(* Detaching takes the Keeper's tools away. The token is the operator's, so
   it stays where the operator put it. *)
let test_detaching_an_operator_bearer_keeps_the_operators_token () =
  with_disconnect_router
  @@ fun ~base_path ~clock ~router:_ ~headers:_ ->
  with_operator_bearer_provider
  @@ fun () ->
  file_operator_token base_path;
  let transports, _ = fake_mcp_server () in
  (match attach_without_login ~clock ~transports ~provider_id:operator_bearer_id with
   | Ok _ -> ()
   | Error message -> Alcotest.failf "attach failed: %s" message);
  (match
     Server_keeper_oauth.disconnect ~transports ~clock ~config:(workspace_config ()) ~keeper
       ~provider_id:operator_bearer_id ~account:Keeper_oauth_account.default ~revoke:true ~now:2_000. ()
   with
   | Ok receipt ->
       let places = Keeper_oauth_provider.places (provider_or_fail operator_bearer_id)
           ~account:Keeper_oauth_account.default in
       check bool "the receipt omits the operator's retained environment entry" true
         (member receipt "cleared_env" = Some (`List [ `String places.Keeper_oauth_provider.expiry_env ])
          && not (String.equal operator_bearer_env places.Keeper_oauth_provider.expiry_env))
   | Error message -> Alcotest.failf "disconnect failed: %s" (detach_message message));
  check bool "the operator's token is still filed" true (operator_token_filed base_path)

let start_a_linear_login ~clock ~registered_at =
  let now = ref 0. in
  let registration_post ~url:_ ~headers:_ ~body:_ =
    now := registered_at;
    Ok (201, {|{"client_id":"client-for-test"}|})
  in
  let transports =
    { Masc.Keeper_identity_tools.mcp_post =
        { Mcp_client.deadline_s = 60.
        ; send =
            (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ ->
              Alcotest.fail "a login start reached the MCP server")
        }
    ; endpoint_post = (fun _ -> Alcotest.fail "reached a Remote_ssh endpoint")
    ; token_post = (fun ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "a login start redeemed a token")
    ; discover = Fake_provider.discover
    }
  in
  match
    Server_keeper_oauth.start ~account:Keeper_oauth_account.default ~transports ~registration_post ~clock ~config:(workspace_config ())
      ~keeper ~provider_id:"linear" ~now:(fun () -> !now) ()
  with
  | Ok answer -> answer
  | Error message -> Alcotest.failf "start failed: %s" message
;;

let word json key =
  match member json key with
  | Some (`String word) -> word
  | _ -> Alcotest.failf "the answer has no %s" key
;;

(* The consent window is also given as the seconds left, so a reader on
   another clock waits it out without comparing clocks; once it has passed,
   the attempt reads as expired. *)
let test_a_login_gives_the_seconds_left_to_consent () =
  with_disconnect_router
  @@ fun ~base_path ~clock ~router:_ ~headers:_ ->
  with_base_url (Some "https://masc.example.org") @@ fun () ->
  let started_at = 1_000. in
  let answer = start_a_linear_login ~clock ~registered_at:started_at in
  let number json key =
    match member json key with
    | Some (`Float value) -> value
    | _ -> Alcotest.failf "the answer has no number %s" key
  in
  let attempt_id = word answer "attempt_id" in
  let window = number answer "expires_in" in
  check bool "the window is open" true (window > 0.);
  check bool "no time on this server's clock is given" true (member answer "expires_at" = None);
  let status now =
    Server_keeper_oauth.attempt_status_json ~account:Keeper_oauth_account.default ~base_path ~now ~keeper ~provider_id:"linear" ~attempt_id
  in
  let waiting = status (started_at +. 10.) in
  check bool "it still awaits consent" true
    (member waiting "kind" = Some (`String "awaiting_consent"));
  check (float 0.) "with the seconds left counted from the read" (window -. 10.)
    (number waiting "expires_in");
  check bool "and no time on this server's clock" true (member waiting "expires_at" = None);
  check bool "and once they have passed it has expired" true
    (member (status (started_at +. window)) "kind" = Some (`String "expired"))
;;

(* The page that the service sends the browser back to is one the dashboard
   closes, and a blocked popup never shows it. Whoever watches the attempt
   learns from its status who else got the login. *)
let test_an_ended_login_says_who_shares_it () =
  with_disconnect_router
  @@ fun ~base_path ~clock ~router:_ ~headers:_ ->
  with_base_url (Some "https://masc.example.org") @@ fun () ->
  let pending = Keeper_oauth_pending.for_base_path base_path in
  let ended ?shared outcome =
    let answer = start_a_linear_login ~clock ~registered_at:0. in
    let state =
      match Uri.get_query_param (Uri.of_string (word answer "authorize_url")) "state" with
      | Some state -> state
      | None -> Alcotest.fail "the authorize address has no state"
    in
    check bool "the callback is admitted" true
      (Option.is_some (Keeper_oauth_pending.take pending ~now:1. ~state));
    check bool "its outcome is recorded" true
      (Keeper_oauth_pending.finish ?shared pending ~state outcome = Keeper_oauth_pending.Recorded);
    Server_keeper_oauth.attempt_status_json ~account:Keeper_oauth_account.default ~base_path ~now:2.
      ~keeper ~provider_id:"linear" ~attempt_id:(word answer "attempt_id")
  in
  let shared =
    { Keeper_oauth_pending.users = [ "beta" ]
    ; not_added = [ "gamma" ]
    ; stopped = Some "disk full"
    ; without_tools = [ "beta", "no room" ]
    }
  in
  let names keepers = `List (List.map (fun name -> `String name) keepers) in
  let rest =
    [ "not_added", names [ "gamma" ]
    ; "without_tools", `List [ `Assoc [ "keeper", `String "beta"; "reason", `String "no room" ] ]
    ; "stopped", `String "disk full"
    ]
  in
  let found = Ok (Keeper_oauth_pending.Tools_discovered 3) in
  let completed = ended ~shared found in
  check string "it is attached" "completed" (word completed "kind");
  check bool "with everybody on the login, and what did not go through" true
    (member completed "shared" = Some (`Assoc (("keepers", names [ keeper; "beta" ]) :: rest)));
  let left_out = ended ~shared (Error ()) in
  check string "a login that this Keeper did not get has failed for it" "failed" (word left_out "kind");
  check bool "but is stored, and says for whom" true
    (member left_out "shared" = Some (`Assoc (("keepers", names [ "beta" ]) :: rest)));
  check bool "a login of one Keeper says nothing of others" true (member (ended found) "shared" = None)
;;

(* The app route files an app under the account it names, and a login
   starts with its account's own app or, without one, the default account's.
   A Google app made in personal mode signs in only the account that made it,
   so the second Google account's login must not quietly use the first's. *)
let test_a_login_starts_with_the_app_filed_for_its_account () =
  with_disconnect_router
  @@ fun ~base_path:_ ~clock ~router ~headers ->
  with_base_url (Some "https://masc.example.org") @@ fun () ->
  let file fields =
    dispatch_json ~router ~headers ~path:"/api/v1/keepers/oauth/client"
      ~body:(Yojson.Safe.to_string (`Assoc ((("provider", `String "linear")) :: fields)))
      ()
  in
  let status, _ = file [ "client_id", `String "default-app" ] in
  check int "the default app is filed" 200 status;
  let status, _ = file [ "account", `String "work"; "client_id", `String "work-app" ] in
  check int "the work app is filed" 200 status;
  let status, _ = file [ "account", `String "Work!"; "client_id", `String "stray-app" ] in
  check int "a malformed account is refused, not filed as default" 400 status;
  let status, _ = file [ "client_id", `String "default-app"; "scopes", `List [ `String "read" ] ] in
  check int "scopes that are not a string are refused, not read as left out" 400 status;
  let registration_post ~url:_ ~headers:_ ~body:_ =
    Alcotest.fail "a login with an app on file registered a client"
  in
  let transports =
    { Masc.Keeper_identity_tools.mcp_post =
        { Mcp_client.deadline_s = 60.
        ; send =
            (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ ->
              Alcotest.fail "a login start reached the MCP server")
        }
    ; endpoint_post = (fun _ -> Alcotest.fail "reached a Remote_ssh endpoint")
    ; token_post = (fun ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "a login start redeemed a token")
    ; discover = Fake_provider.discover
    }
  in
  let authorizing_client name =
    let account =
      match Keeper_oauth_account.of_string name with
      | Ok account -> account
      | Error problem -> Alcotest.fail problem
    in
    match
      Server_keeper_oauth.start ~account ~transports ~registration_post ~clock
        ~config:(workspace_config ()) ~keeper ~provider_id:"linear" ~now:(fun () -> 0.) ()
    with
    | Error message -> Alcotest.failf "%s start failed: %s" name message
    | Ok answer ->
      (match member answer "authorize_url" with
       | Some (`String url) ->
         (match List.assoc_opt "client_id" (Uri.query (Uri.of_string url)) with
          | Some [ value ] -> value
          | Some _ | None -> Alcotest.failf "%s authorize URL has no client_id" name)
       | _ -> Alcotest.failf "%s answered no authorize_url" name)
  in
  check string "the work login uses the work app" "work-app" (authorizing_client "work");
  check string "an account without its own uses the default app" "default-app"
    (authorizing_client "home");
  check string "the default login keeps the default app" "default-app"
    (authorizing_client "default")
;;

(* Only a browser login reads an app. A save for a service that signs in
   another way answered that the app was on file, and nobody ever read it. *)
let test_an_app_is_refused_for_a_service_that_signs_in_without_one () =
  with_disconnect_router
  @@ fun ~base_path ~clock:_ ~router ~headers ->
  with_operator_bearer_provider
  @@ fun () ->
  List.iter
    (fun provider_id ->
      let provider = provider_or_fail provider_id in
      let status, answer =
        dispatch_json ~router ~headers ~path:"/api/v1/keepers/oauth/client"
          ~body:
            (Yojson.Safe.to_string
               (`Assoc [ "provider", `String provider_id; "client_id", `String "an-app" ]))
          ()
      in
      check int (provider_id ^ ": the save is refused") 400 status;
      check bool (provider_id ^ ": by the service's name") true
        (match member answer "error" with
         | Some (`String sentence) ->
           String.starts_with ~prefix:provider.Keeper_oauth_provider.label sentence
         | Some _ | None -> false);
      check bool (provider_id ^ ": no app is on file") true
        (Store.load_app
           ~identity_dir:(Masc.Keeper_identity_tools.identity_dir ~base_path)
           ~provider ~account:Keeper_oauth_account.default
         = Ok None))
    [ "figmadesktop"; "github"; operator_bearer_id ]
;;

(* The settings screen shows an app form, and starts a gh login before it
   attaches the service, by these two fields. GitHub's row did not say that it
   uses a gh login, so the screen went by the service's name. *)
let test_the_row_of_a_service_says_how_it_signs_in () =
  with_disconnect_router
  @@ fun ~base_path ~clock:_ ~router:_ ~headers:_ ->
  with_operator_bearer_provider
  @@ fun () ->
  let rows =
    match
      Server_keeper_oauth.attached_tools_json ~base_path ~reads_keeper:(String.equal keeper)
        ~keeper ()
    with
    | `List rows -> rows
    | _ -> Alcotest.fail "the listing is not a list"
  in
  List.iter
    (fun (provider_id, browser_login, gh_hostname) ->
      let row =
        List.find (fun row -> member row "provider" = Some (`String provider_id)) rows
      in
      check bool (provider_id ^ ": whether it uses an app") true
        (member row "login_kept_here" = Some (`Bool browser_login));
      check bool (provider_id ^ ": the host of its gh login") true
        (member row "gh_hostname" = Option.map (fun host -> `String host) gh_hostname))
    [ "linear", true, None
    ; "github", false, Some "github.com"
    ; "figmadesktop", false, None
    ; operator_bearer_id, false, None
    ]
;;

let test_google_drive_quota_route_and_cache () =
  with_disconnect_router
  @@ fun ~base_path ~clock ~router ~headers ->
  let config = workspace_config () in
  let status_missing, _ =
    dispatch_json ~meth:"GET" ~router ~headers
      ~path:"/api/v1/keepers/oauth/google-drive-quota" ~body:"" ()
  in
  check int "missing keeper returns 400" 400 status_missing;
  let status_bad_acct, _ =
    dispatch_json ~meth:"GET" ~router ~headers
      ~path:(Printf.sprintf "/api/v1/keepers/oauth/google-drive-quota?keeper=%s&account=Bad!" keeper)
      ~body:"" ()
  in
  check int "malformed account returns 400" 400 status_bad_acct;
  let status_unattached, body_unattached =
    dispatch_json ~meth:"GET" ~router ~headers
      ~path:(Printf.sprintf "/api/v1/keepers/oauth/google-drive-quota?keeper=%s" keeper)
      ~body:"" ()
  in
  check int "unattached keeper returns 200" 200 status_unattached;
  check bool "unattached keeper reports not_attached" true
    (member body_unattached "status" = Some (`String "not_attached"));
  let provider = provider_or_fail "googledrive" in
  seed_attachment base_path provider;
  let fetch_calls = ref 0 in
  let seen_token = ref "" in
  let fetch ~access_token =
    incr fetch_calls;
    seen_token := access_token;
    Ok
      ( 200
      , {|{"storageQuota":{"limit":"32985348833280","usage":"177533083345","usageInDrive":"121591883199","usageInDriveTrash":"0"},"user":{"displayName":"Example User","emailAddress":"default@example.com"}}|}
      )
  in
  let transports =
    { Masc.Keeper_identity_tools.mcp_post =
        { Mcp_client.deadline_s = 60.
        ; send = (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "unexpected mcp send")
        }
    ; endpoint_post = (fun _ -> Alcotest.fail "unexpected endpoint call")
    ; token_post = (fun ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "unexpected token_post")
    ; discover = Fake_provider.discover
    }
  in
  let first =
    Server_keeper_oauth.google_drive_quota_json ~transports ~fetch ~clock ~config
      ~keeper ~account:Keeper_oauth_account.default ~now:1000. ()
  in
  check int "first read hits fetch once" 1 !fetch_calls;
  check string "fetch receives the seeded bearer token" "an-access-token" !seen_token;
  check bool "status is ok" true (member first "status" = Some (`String "ok"));
  check bool "30 TiB limit preserved as exact decimal string" true
    (member first "limit_bytes" = Some (`String "32985348833280"));
  check bool "usage preserved as exact decimal string" true
    (member first "usage_bytes" = Some (`String "177533083345"));
  check bool "email surfaced" true
    (member first "email" = Some (`String "default@example.com"));
  check bool "finite plan is not unlimited" true
    (member first "unlimited" = Some (`Bool false));
  let contains_token json =
    let rendered = Yojson.Safe.to_string json in
    let needle = "an-access-token" in
    let rec has i =
      i + String.length needle <= String.length rendered
      && (String.equal (String.sub rendered i (String.length needle)) needle || has (i + 1))
    in
    has 0
  in
  check bool "bearer token never leaks into JSON" false (contains_token first);
  let cached =
    Server_keeper_oauth.google_drive_quota_json ~transports ~fetch ~clock ~config
      ~keeper ~account:Keeper_oauth_account.default ~now:1030. ()
  in
  check int "second read within 60s uses cache" 1 !fetch_calls;
  check bool "cached payload stays ok" true (member cached "status" = Some (`String "ok"));
  let forced =
    Server_keeper_oauth.google_drive_quota_json ~transports ~fetch ~refresh:true
      ~clock ~config ~keeper ~account:Keeper_oauth_account.default ~now:1035. ()
  in
  check int "refresh=true bypasses cache" 2 !fetch_calls;
  check bool "refreshed payload stays ok" true (member forced "status" = Some (`String "ok"));
  let unlimited =
    Server_keeper_oauth.google_drive_quota_json ~transports ~refresh:true
      ~fetch:(fun ~access_token:_ ->
        Ok (200, {|{"storageQuota":{"usage":"512"},"user":{"emailAddress":"corp@example.com"}}|}))
      ~clock ~config ~keeper ~account:Keeper_oauth_account.default ~now:1040. ()
  in
  check bool "missing limit marks unlimited=true" true
    (member unlimited "unlimited" = Some (`Bool true));
  check bool "missing limit emits null limit_bytes" true
    (member unlimited "limit_bytes" = Some `Null);
  let api_error =
    Server_keeper_oauth.google_drive_quota_json ~transports ~refresh:true
      ~fetch:(fun ~access_token:_ ->
        Ok (403, {|{"error":{"message":"Insufficient Permission"}}|}))
      ~clock ~config ~keeper ~account:Keeper_oauth_account.default ~now:1045. ()
  in
  check bool "HTTP 403 maps to status=error" true
    (member api_error "status" = Some (`String "error"));
  let malformed_limit =
    Server_keeper_oauth.google_drive_quota_json ~transports ~refresh:true
      ~fetch:(fun ~access_token:_ ->
        Ok (200, {|{"storageQuota":{"usage":"10","limit":"not-a-number"}}|}))
      ~clock ~config ~keeper ~account:Keeper_oauth_account.default ~now:1046. ()
  in
  check bool "malformed limit is rejected, never treated as unlimited" true
    (member malformed_limit "status" = Some (`String "error"));
  let zero_limit =
    Server_keeper_oauth.google_drive_quota_json ~transports ~refresh:true
      ~fetch:(fun ~access_token:_ ->
        Ok (200, {|{"storageQuota":{"usage":"0","limit":"0"}}|}))
      ~clock ~config ~keeper ~account:Keeper_oauth_account.default ~now:1047. ()
  in
  check bool "zero limit stays finite (unlimited=false)" true
    (member zero_limit "unlimited" = Some (`Bool false)
     && member zero_limit "limit_bytes" = Some (`String "0"));
  (* Concurrent disconnect/retire during in-flight fetch must neither return
     stale ok data nor poison the cache. *)
  let superseded =
    Server_keeper_oauth.google_drive_quota_json ~transports ~refresh:true
      ~fetch:(fun ~access_token:_ ->
        (match
           Keeper_oauth_pending.retire_scope
             (Keeper_oauth_pending.for_base_path base_path)
             ~keeper ~provider_id:"googledrive" ~account:Keeper_oauth_account.default
             ~local_delete:(fun () -> Ok ())
         with
         | Ok () -> ()
         | Error msg -> Alcotest.failf "retire_scope failed: %s" msg);
        Ok
          ( 200
          , {|{"storageQuota":{"limit":"100","usage":"50"},"user":{"emailAddress":"old@example.com"}}|}
          ))
      ~clock ~config ~keeper ~account:Keeper_oauth_account.default ~now:1048. ()
  in
  check bool "superseded in-flight fetch returns error instead of stale ok" true
    (member superseded "status" = Some (`String "error"));
  (* Re-fetch succeeds with current attachment and fills the cache. *)
  let _ =
    Server_keeper_oauth.google_drive_quota_json ~transports ~fetch ~clock ~config
      ~keeper ~account:Keeper_oauth_account.default ~now:1049. ()
  in
  let calls_before_disconnect = !fetch_calls in
  let _ =
    Server_keeper_oauth.disconnect ~transports ~clock ~config ~keeper
      ~provider_id:"googledrive" ~account:Keeper_oauth_account.default ~revoke:false ~now:1050. ()
  in
  let after_disconnect =
    Server_keeper_oauth.google_drive_quota_json ~transports ~fetch ~clock ~config
      ~keeper ~account:Keeper_oauth_account.default ~now:1051. ()
  in
  check bool "after disconnect quota returns not_attached" true
    (member after_disconnect "status" = Some (`String "not_attached"));
  (* Re-attaching within the 60s cache TTL must hit fetch again and serve the
     new account instead of stale cached Account A data. *)
  seed_attachment base_path provider;
  let second_account_calls = ref 0 in
  let after_reattach =
    Server_keeper_oauth.google_drive_quota_json ~transports
      ~fetch:(fun ~access_token:_ ->
        incr second_account_calls;
        Ok
          ( 200
          , {|{"storageQuota":{"limit":"2048","usage":"256"},"user":{"emailAddress":"fresh@example.com"}}|}
          ))
      ~clock ~config ~keeper ~account:Keeper_oauth_account.default ~now:1052. ()
  in
  check int "previous fetch count stayed unchanged across disconnect" calls_before_disconnect !fetch_calls;
  check int "re-attached account bypasses invalidated cache" 1 !second_account_calls;
  check bool "re-attached account returns fresh email" true
    (member after_reattach "email" = Some (`String "fresh@example.com"))
;;

let test_google_drive_quota_401_refreshes_and_rbac_enforced () =
  let base_path = base_path () in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Fs_compat.remove_tree base_path)
    (fun () ->
      Eio_main.run
      @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ keeper ]
      @@ fun fx ->
      Eio.Switch.run
      @@ fun _sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path in
      let config = Masc.Mcp_server.workspace_config state in
      ignore (Masc.Workspace.init config ~agent_name:(Some "test"));
      Server_auth.For_testing.restore_server_state (Some state);
      let clock = Eio.Stdenv.clock env in
      let router =
        Server_keeper_oauth_http.add_routes ~clock (Http.Router.create ())
      in
      let worker_headers = Masc_test_rbac_fixture.worker_headers fx in
      let worker_status, _ =
        dispatch_response ~meth:"GET" ~router ~headers:worker_headers
          ~path:(Printf.sprintf "/api/v1/keepers/oauth/google-drive-quota?keeper=%s" keeper)
          ~body:"" ()
      in
      check int "non-admin worker receives 403" 403 worker_status;
      (* Verify 401 -> force_refresh -> retry path using a bound operator app. *)
      let provider = provider_or_fail "googledrive" in
      let identity_dir = Filename.concat (Filename.concat base_path ".masc") "identity" in
      (match
         Keeper_oauth_client_store.save_app ~identity_dir ~provider
           ~account:Keeper_oauth_account.default
           { Keeper_oauth_client_store.App.client_id = "google-app-1"
           ; client_secret = Some "secret-1"
           ; scopes = []
           }
       with
       | Ok () -> ()
       | Error msg -> Alcotest.failf "save_app failed: %s" msg);
      seed_attachment base_path provider;
      (match
         Keeper_oauth_client_store.save_binding
           ~path:
             (Masc.Keeper_identity_tools.client_binding_path ~base_path
                ~keeper_name:keeper ~provider_id:"googledrive"
                ~account:Keeper_oauth_account.default)
           (Keeper_oauth_client_store.Bound_to_app
              { client_id = "google-app-1"; app_account = Keeper_oauth_account.default })
       with
       | Ok () -> ()
       | Error msg -> Alcotest.failf "save_binding failed: %s" msg);
      let token_refresh_calls = ref 0 in
      let transports =
        { Masc.Keeper_identity_tools.mcp_post =
            { Mcp_client.deadline_s = 60.
            ; send = (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "unexpected mcp")
            }
        ; endpoint_post = (fun _ -> Alcotest.fail "unexpected endpoint")
        ; token_post =
            (fun ~url:_ ~headers:_ ~body:_ ->
              incr token_refresh_calls;
              Ok (200, {|{"access_token":"refreshed-access-token","expires_in":3600}|}))
        ; discover = Fake_provider.discover
        }
      in
      let seen_tokens = ref [] in
      let answer =
        Server_keeper_oauth.google_drive_quota_json ~transports ~refresh:true
          ~fetch:(fun ~access_token ->
            seen_tokens := !seen_tokens @ [ access_token ];
            if String.equal access_token "an-access-token"
            then Ok (401, {|{"error":{"message":"Invalid Credentials"}}|})
            else
              Ok
                ( 200
                , {|{"storageQuota":{"limit":"4096","usage":"1024"},"user":{"emailAddress":"retry@example.com"}}|}
                ))
          ~clock ~config ~keeper ~account:Keeper_oauth_account.default ~now:2000. ()
      in
      check int "401 triggers exactly one token refresh" 1 !token_refresh_calls;
      check (list string) "fetches with stale token then refreshed token"
        [ "an-access-token"; "refreshed-access-token" ] !seen_tokens;
      check bool "retried fetch succeeds" true
        (member answer "status" = Some (`String "ok")
         && member answer "email" = Some (`String "retry@example.com")))
;;

let test_cimd_rejection_triggers_automatic_dcr_fallback_and_clears_on_disconnect () =
  with_disconnect_router
  @@ fun ~base_path ~clock ~router ~headers:_ ->
  with_base_url (Some "https://masc.example.org") @@ fun () ->
  with_env "MASC_HOST" "127.0.0.1" @@ fun () ->
  with_env "MASC_HTTP_PORT" "8935" @@ fun () ->
  let dcr_calls = ref 0 in
  let registration_post ~url:_ ~headers:_ ~body:_ =
    incr dcr_calls;
    Ok (201, Printf.sprintf {|{"client_id":"dcr-fallback-%d"}|} !dcr_calls)
  in
  let registers = Keeper_oauth_discovery.Offered (https "https://auth.example.com/register") in
  let reg_url = ref registers in
  let discover ~mcp_url =
    Fake_provider.discover ~mcp_url
    |> Result.map (fun (metadata : Keeper_oauth_discovery.t) ->
         { metadata with supports_public_cimd = true; registration_url = !reg_url })
  in
  let transports =
    { Masc.Keeper_identity_tools.mcp_post =
        { Mcp_client.deadline_s = 60.
        ; send = (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "unexpected mcp")
        }
    ; endpoint_post = (fun _ -> Alcotest.fail "unexpected endpoint")
    ; token_post = (fun ~url:_ ~headers:_ ~body:_ -> Ok (200, "{}"))
    ; discover
    }
  in
  let start_linear () =
    match
      Server_keeper_oauth.start ~account:Keeper_oauth_account.default
        ~request_authority:(loopback_request_authority ()) ~transports ~registration_post
        ~clock ~config:(workspace_config ()) ~keeper ~provider_id:"linear"
        ~now:(fun () -> 10.0) ()
    with
    | Ok answer ->
      let open Yojson.Safe.Util in
      let url = member "authorize_url" answer |> to_string |> Uri.of_string in
      ( Uri.get_query_param url "client_id"
      , Uri.get_query_param url "state" )
    | Error msg -> Alcotest.failf "start failed: %s" msg
  in
  let expected_cimd = "https://masc.example.org" ^ Server_keeper_oauth.client_metadata_path () in
  (* 1. First start picks CIMD. *)
  let cid1, state1_opt = start_linear () in
  check (option string) "first start picks CIMD" (Some expected_cimd) cid1;
  check int "no DCR on first start" 0 !dcr_calls;
  let state1 =
    match state1_opt with
    | Some s -> s
    | None -> Alcotest.fail "missing state in authorize_url"
  in
  (* 2. Token endpoint rejects CIMD with invalid_client -> finish records the rejection. *)
  let reject_post ~url:_ ~headers:_ ~body:_ =
    Ok (400, {|{"error":"invalid_client","error_description":"CIMD rejected"}|})
  in
  (match
     Server_keeper_oauth.finish ~token_post:reject_post ~clock ~config:(workspace_config ())
       ~state:state1 ~code:"c1" ~now:11.0 ()
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "finish succeeded on invalid_client");
  (* 3. Next start skips CIMD and falls back to DCR automatically. *)
  let cid2, _ = start_linear () in
  check (option string) "second start falls back to DCR" (Some "dcr-fallback-1") cid2;
  check int "DCR invoked once" 1 !dcr_calls;
  (* 4. Disconnect clears the CIMD rejection marker so CIMD is tried again. *)
  (match
     Server_keeper_oauth.disconnect ~account:Keeper_oauth_account.default ~transports ~clock
       ~config:(workspace_config ()) ~keeper ~provider_id:"linear" ~revoke:false ~now:12.0 ()
   with
   | Ok _ -> ()
   | Error msg -> Alcotest.failf "disconnect failed: %s" (detach_message msg));
  (* 5. Forged ?iss= on reject_callback must NOT poison the CIMD marker. *)
  let cid3, state3_opt = start_linear () in
  check (option string) "after disconnect CIMD is tried again" (Some expected_cimd) cid3;
  let state3 =
    match state3_opt with
    | Some s -> s
    | None -> Alcotest.fail "missing state after disconnect"
  in
  check bool "forged iss does not record CIMD rejection" false
    (Server_keeper_oauth.reject_callback ~provider_error:"invalid_client"
       ~iss:"https://evil.example.com" ~base_path ~state:state3 ~now:13.0 ());
  (* 6. A CIMD-only provider (registration_url = Not_offered) never records CIMD lockout. *)
  reg_url := Keeper_oauth_discovery.Not_offered;
  let cid_only, state_only_opt = start_linear () in
  check (option string) "CIMD-only start picks CIMD" (Some expected_cimd) cid_only;
  let state_only =
    match state_only_opt with
    | Some s -> s
    | None -> Alcotest.fail "missing state for CIMD-only"
  in
  (match
     Server_keeper_oauth.finish ~token_post:reject_post ~clock ~config:(workspace_config ())
       ~state:state_only ~code:"c2" ~now:13.5 ()
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "finish succeeded on invalid_client");
  let cid_only_again, state_mismatch_opt = start_linear () in
  check (option string) "CIMD-only provider is not permanently locked out"
    (Some expected_cimd) cid_only_again;
  (* 7. Mismatched ?iss= fails finish AND transitions pending state so replay is rejected. *)
  let state_mismatch =
    match state_mismatch_opt with
    | Some s -> s
    | None -> Alcotest.fail "missing state for iss mismatch"
  in
  (match
     Server_keeper_oauth.finish ~iss:"https://evil.example.com" ~token_post:reject_post
       ~clock ~config:(workspace_config ()) ~state:state_mismatch ~code:"c3" ~now:14.0 ()
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "finish succeeded on mismatched iss");
  (match
     Server_keeper_oauth.finish ~iss:"https://auth.example.com"
       ~token_post:(fun ~url:_ ~headers:_ ~body:_ ->
         Alcotest.fail "replayed state reached token endpoint")
       ~clock ~config:(workspace_config ()) ~state:state_mismatch ~code:"c3" ~now:14.1 ()
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "replayed state succeeded after iss mismatch");
  (* 8. Valid callback ?error=invalid_client with DCR available records CIMD rejection. *)
  reg_url := registers;
  let _, state4_opt = start_linear () in
  let state4 =
    match state4_opt with
    | Some s -> s
    | None -> Alcotest.fail "missing state for valid reject_callback"
  in
  check bool "reject_callback flags valid CIMD invalid_client" true
    (Server_keeper_oauth.reject_callback ~provider_error:"invalid_client"
       ~iss:"https://auth.example.com" ~base_path ~state:state4 ~now:15.0 ());
  let cid4, _ = start_linear () in
  check (option string) "next start after callback invalid_client falls back to DCR"
    (Some "dcr-fallback-2") cid4;
  (* 9. HTTP callback rejects duplicate OAuth query parameters (RFC 9207 §2 / RFC 6749 §3.1). *)
  let dup_status, _ =
    dispatch_response ~meth:"GET" ~router
      ~path:"/api/v1/keepers/oauth/callback?code=c1&state=s1&iss=https://auth.example.com&iss=https://evil.example.com"
      ~body:"" ()
  in
  check int "duplicate iss query parameter returns 400" 400 dup_status
;;

(* A provider that cannot read masc's client document stops on its own
   authorize page and never sends the browser back (RFC 6749 4.1.2.1), so the
   operator reports it. The report is checked against the waiting attempt and
   moves the next login to registration. *)
let test_an_operator_report_of_a_refused_client_document_moves_the_next_login_to_registration () =
  with_disconnect_router
  @@ fun ~base_path ~clock ~router ~headers ->
  with_base_url (Some "https://masc.example.org") @@ fun () ->
  with_env "MASC_HOST" "127.0.0.1" @@ fun () ->
  with_env "MASC_HTTP_PORT" "8935" @@ fun () ->
  let registrations = ref 0 in
  let registration_post ~url:_ ~headers:_ ~body:_ =
    incr registrations;
    Ok (201, Printf.sprintf {|{"client_id":"registered-%d"}|} !registrations)
  in
  let registration_url = ref Keeper_oauth_discovery.Not_offered in
  let discover ~mcp_url =
    Fake_provider.discover ~mcp_url
    |> Result.map (fun (metadata : Keeper_oauth_discovery.t) ->
         { metadata with supports_public_cimd = true; registration_url = !registration_url })
  in
  let transports =
    { Masc.Keeper_identity_tools.mcp_post =
        { Mcp_client.deadline_s = 60.
        ; send = (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "unexpected mcp")
        }
    ; endpoint_post = (fun _ -> Alcotest.fail "unexpected endpoint")
    ; token_post = (fun ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "a login start redeemed a token")
    ; discover
    }
  in
  let start () =
    match
      Server_keeper_oauth.start ~account:Keeper_oauth_account.default
        ~request_authority:(loopback_request_authority ()) ~transports ~registration_post
        ~clock ~config:(workspace_config ()) ~keeper ~provider_id:"linear"
        ~now:Unix.gettimeofday ()
    with
    | Error message -> Alcotest.failf "start failed: %s" message
    | Ok answer ->
      let open Yojson.Safe.Util in
      let consent = member "authorize_url" answer |> to_string |> Uri.of_string in
      ( member "client" answer |> to_string
      , Uri.get_query_param consent "client_id"
      , member "attempt_id" answer |> to_string )
  in
  let report ?(as_keeper = keeper) ?(provider = "linear") ?account attempt_id =
    dispatch_json ~router ~headers ~path:"/api/v1/keepers/oauth/client-document-refused"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
             ([ "keeper", `String as_keeper
              ; "provider", `String provider
              ; "attempt_id", `String attempt_id
              ]
              @ Option.to_list
                  (Option.map
                     (fun account -> "account", `String (Keeper_oauth_account.to_string account))
                     account))))
      ()
  in
  let refused_marker provider_id =
    Keeper_oauth_client_store.cimd_rejected
      ~identity_dir:(Masc.Keeper_identity_tools.identity_dir ~base_path)
      ~provider:(provider_or_fail provider_id)
      ~client_id:("https://masc.example.org" ^ Server_keeper_oauth.client_metadata_path ())
  in
  let document = "https://masc.example.org" ^ Server_keeper_oauth.client_metadata_path () in
  (* A provider with no registration endpoint has no other client to fall to. *)
  let kind, client_id, only_document = start () in
  check string "the answer names the client document" "document" kind;
  check (option string) "consent names the document" (Some document) client_id;
  let status, _ = report only_document in
  check int "no registration to fall to: refused" 409 status;
  let kind, _, _ = start () in
  check string "the refused report left the document in use" "document" kind;
  (* With registration offered, the report moves the next login to it. *)
  registration_url :=
    Keeper_oauth_discovery.Offered (https "https://auth.example.com/register");
  let _, _, superseded_attempt = start () in
  let _, _, refused = start () in
  let status, answer = report "not-an-attempt" in
  check int "an unknown attempt is refused" 409 status;
  check bool "and says no login is waiting" true (Option.is_some (member answer "error"));
  List.iter
    (fun (name, (status, _)) -> check int name 409 status)
    [ "a superseded attempt is refused", report superseded_attempt
    ; "another Keeper's name is refused", report ~as_keeper:"another-keeper" refused
    ; "another provider is refused", report ~provider:"slack" refused
    ; "another account is refused", report ~account:(work_account ()) refused
    ];
  check bool "no record for the provider named in error" false (refused_marker "slack");
  check bool "nothing recorded yet for the login's provider" false (refused_marker "linear");
  let status, answer = report refused in
  check int "the report is recorded" 200 status;
  check bool "the answer says so" true (member answer "recorded" = Some (`Bool true));
  let kind, client_id, registered = start () in
  check string "the next login registers" "registered" kind;
  check (option string) "consent names the registered client" (Some "registered-1") client_id;
  let status, _ = report registered in
  check int "a registered login has no document to refuse" 409 status;
  check int "one registration in all" 1 !registrations
;;

let test_disconnect_refuses_revoke_when_discovered_issuer_changes () =
  with_disconnect_router
  @@ fun ~base_path ~clock ~router:_ ~headers:_ ->
  let provider = provider_or_fail "slack" in
  seed_attachment base_path provider;
  let binding_file = binding_path base_path provider in
  (match
     Store.save_binding ~path:binding_file ~issuer:"https://auth.example.com"
       (Store.Bound_to_registered (registered ~secret:"s3cret" "bound-client"))
   with
   | Ok () -> ()
   | Error msg -> Alcotest.failf "save_binding failed: %s" msg);
  let posted = ref 0 in
  let transports =
    { Masc.Keeper_identity_tools.mcp_post =
        { Mcp_client.deadline_s = 60.
        ; send = (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "unexpected mcp")
        }
    ; endpoint_post = (fun _ -> Alcotest.fail "unexpected endpoint")
    ; token_post =
        (fun ~url:_ ~headers:_ ~body:_ ->
          incr posted;
          Ok (200, "{}"))
    ; discover =
        (fun ~mcp_url:_ ->
          Ok
            { Keeper_oauth_discovery.resource = "https://mcp.example.com/mcp"
            ; issuer = "https://different-auth.example.com"
            ; authorize_url = https "https://different-auth.example.com/authorize"
            ; token_url = https "https://different-auth.example.com/token"
            ; registration_url = Not_offered
            ; revocation_endpoint = Offered (https "https://different-auth.example.com/revoke")
            ; scopes_supported = []
            ; token_endpoint_auth_methods_supported = []
            ; iss_parameter_supported = false
            ; supports_public_cimd = false
            ; supports_pkce_s256 = true
            })
    }
  in
  let receipt =
    match
      Server_keeper_oauth.disconnect ~account:Keeper_oauth_account.default ~transports ~clock
        ~config:(workspace_config ()) ~keeper ~provider_id:provider.Keeper_oauth_provider.id
        ~revoke:true ~now:0. ()
    with
    | Ok r -> r
    | Error msg -> Alcotest.failf "disconnect failed: %s" (detach_message msg)
  in
  check int "never posts revoke to a changed issuer" 0 !posted;
  let open Yojson.Safe.Util in
  let revocation = member "revocation" receipt in
  check string "revocation is not_sent" "not_sent" (member "kind" revocation |> to_string);
  check bool "local binding was still removed" true
    (Store.load_binding ~path:binding_file = Ok None)
;;

let () =
  Alcotest.run "server_keeper_oauth_disconnect"
    [ ( "detaching a Keeper from a provider",
        [ Alcotest.test_case
            "the route removes the token, the catalog and writes a receipt"
            `Quick test_the_route_removes_the_token_the_catalog_and_writes_a_receipt;
          Alcotest.test_case "a failed deletion and a lost receipt are different outcomes"
            `Quick test_disconnect_incomplete_or_unrecorded;
          Alcotest.test_case "an undeclared provider is refused" `Quick
            test_an_unknown_keeper_or_provider_is_refused;
          Alcotest.test_case "the shared secrets are no Keeper's login" `Quick
            test_the_shared_secrets_are_no_keepers_login;
          Alcotest.test_case "a malformed revoke choice deletes nothing" `Quick
            test_a_malformed_revoke_choice_deletes_nothing;
          Alcotest.test_case "the route hands over the revoke choice" `Quick
            test_the_route_hands_over_the_revoke_choice;
          Alcotest.test_case "the routes share a login and delete it" `Quick
            test_the_routes_share_a_login_and_delete_it;
          Alcotest.test_case "attached tools name only Keepers the reader may read" `Quick
            test_attached_tools_name_only_keepers_the_reader_may_read;
          Alcotest.test_case "a finished login records the client that redeemed it" `Quick
            test_a_finished_login_records_the_client_that_redeemed_it;
          Alcotest.test_case "disconnect revokes with the login's client and forgets it"
            `Quick test_disconnect_revokes_with_the_logins_client_and_forgets_it;
          Alcotest.test_case "disconnect sends no revoke it cannot make"
            `Quick test_disconnect_sends_no_revoke_it_cannot_make;
          Alcotest.test_case "disconnect records not_sent when discovery fails"
            `Quick test_disconnect_records_not_sent_when_discovery_fails;
          Alcotest.test_case "logins survive a moved callback and each keeper renews"
            `Quick test_logins_survive_a_moved_callback_and_each_keeper_renews;
          Alcotest.test_case "a login names the callback its provider accepts" `Quick
            test_a_login_names_the_callback_its_provider_accepts;
          Alcotest.test_case "a login registers under the name its provider declares" `Quick
            test_a_login_registers_under_the_name_its_provider_declares;
          Alcotest.test_case "a refused registration names provider, client and next steps" `Quick
            test_a_refused_registration_names_provider_client_and_next_steps;
          Alcotest.test_case "a no-credential server attaches without a login" `Quick
            test_a_no_credential_server_attaches_without_a_login;
          Alcotest.test_case "an operator bearer attaches with the filed token" `Quick
            test_an_operator_bearer_attaches_with_the_filed_token;
          Alcotest.test_case "an operator bearer without a token names where it goes" `Quick
            test_an_operator_bearer_without_a_token_names_where_it_goes;
          Alcotest.test_case "detaching an operator bearer keeps the operator's token" `Quick
            test_detaching_an_operator_bearer_keeps_the_operators_token;
          Alcotest.test_case "a login gives the seconds left to consent" `Quick
            test_a_login_gives_the_seconds_left_to_consent;
          Alcotest.test_case "an ended login says who shares it" `Quick
            test_an_ended_login_says_who_shares_it;
          Alcotest.test_case "a login starts with the app filed for its account" `Quick
            test_a_login_starts_with_the_app_filed_for_its_account;
          Alcotest.test_case "an app is refused for a service that signs in without one" `Quick
            test_an_app_is_refused_for_a_service_that_signs_in_without_one;
          Alcotest.test_case "the row of a service says how it signs in" `Quick
            test_the_row_of_a_service_says_how_it_signs_in;
          Alcotest.test_case "disconnecting one account leaves the other" `Quick
            test_disconnecting_one_account_leaves_the_other;
          Alcotest.test_case "a malformed account is refused" `Quick
            test_a_malformed_account_is_refused;
          Alcotest.test_case "a gh service refuses another account at every door" `Quick
            test_a_gh_service_refuses_another_account_at_every_door;
          Alcotest.test_case "attempt status refuses a malformed account" `Quick
            test_attempt_status_refuses_a_malformed_account;
          Alcotest.test_case "google drive quota route, 30 TiB parsing, cache, and invalidation"
            `Quick test_google_drive_quota_route_and_cache;
          Alcotest.test_case "google drive quota refreshes on 401 and enforces CanAdmin RBAC"
            `Quick test_google_drive_quota_401_refreshes_and_rbac_enforced;
          Alcotest.test_case "CIMD invalid_client falls back to DCR and clears on disconnect"
            `Quick test_cimd_rejection_triggers_automatic_dcr_fallback_and_clears_on_disconnect;
          Alcotest.test_case "an operator report of a refused client document moves the next login to registration"
            `Quick test_an_operator_report_of_a_refused_client_document_moves_the_next_login_to_registration;
          Alcotest.test_case "disconnect refuses revoke when discovered issuer changes"
            `Quick test_disconnect_refuses_revoke_when_discovered_issuer_changes;
        ] );
    ]

(** One login that several Keepers use.

    The tokens are in one file and each Keeper has a record that says it uses
    it. These tests read a token through that record, renew it from two
    Keepers at once, take a Keeper off in the middle of a renewal, and check
    that the Keepers left keep working. *)

open Alcotest

module Account = Keeper_oauth_account
module Provider = Keeper_oauth_provider
module Pending = Keeper_oauth_pending
module Store = Keeper_oauth_client_store
module Shared = Keeper_shared_login
module Session = Keeper_oauth_session
module Sharing = Masc.Keeper_login_sharing
module Files = Masc.Keeper_login_files
module Identity_tools = Masc.Keeper_identity_tools
module Projection = Masc.Keeper_secret_projection

let account = Account.default
let provider_id = "atlassian"

let ok = function
  | Ok value -> value
  | Error problem -> Alcotest.fail problem
;;

let provider () =
  match Keeper_oauth_declarations.find provider_id with
  | Some (Keeper_oauth_declarations.Declared provider) -> provider
  | Some (Keeper_oauth_declarations.Unreadable { problem; _ }) -> Alcotest.fail problem
  | None -> Alcotest.failf "no provider is declared as %s" provider_id
;;

let rec remove_tree path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | _ -> Unix.unlink path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let with_base_path f =
  let base_path = Filename.temp_dir "masc-shared-login-" "" in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
      Eio_main.run
      @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      f base_path)
;;

let client =
  { Store.binding =
      Store.Bound_to_registered
        { Store.Registered.client_id = "shared-client"
        ; client_secret = None
        ; secret_expires_at = None
        }
  ; issuer = Some "https://auth.example.com"
  }
;;

(* Expired at the moment every call in this file is made, so it is renewed. *)
let now = 100.

let login =
  { Shared.access_token = "shared-access"
  ; expires_at = Some now
  ; refresh_token = Some "shared-refresh"
  ; client
  ; moving = false
  }
;;

let share_with ~base_path keepers =
  ok (Shared.save ~base_path ~provider_id ~account login);
  List.iter
    (fun keeper -> ok (Shared.write_use ~base_path ~keeper ~provider_id ~account))
    keepers
;;

let shared_now ~base_path =
  match ok (Shared.load ~base_path ~provider_id ~account) with
  | Some login -> login
  | None -> Alcotest.fail "the shared login is not on file"
;;

let write_its_own ~base_path keeper =
  let provider = provider () in
  let places = Provider.places provider ~account in
  let scope = Projection.Keeper_secret in
  ok
    (Projection.set_env_entry ~base_path ~keeper_name:keeper ~scope
       ~name:places.Provider.token_env ~value:"its-own-access");
  ok
    (Projection.set_file_entry ~base_path ~keeper_name:keeper ~scope
       ~container_path:places.Provider.refresh_file ~value:"its-own-refresh")
;;

let its_own_access ~base_path keeper =
  let name = (Provider.places (provider ()) ~account).Provider.token_env in
  List.assoc_opt name
    (ok (Projection.env_entries_named ~base_path ~keeper_name:keeper ~names:[ name ]))
;;

(* As a login leaves it: the client beside the tokens. *)
let log_in_alone ?expires_at ~base_path keeper =
  write_its_own ~base_path keeper;
  Option.iter
    (fun value ->
      ok
        (Projection.set_env_entry ~base_path ~keeper_name:keeper ~scope:Projection.Keeper_secret
           ~name:(Provider.places (provider ()) ~account).Provider.expiry_env ~value))
    expires_at;
  ok
    (Store.save_binding ?issuer:client.Store.issuer client.Store.binding
       ~path:(Files.client_binding_path ~base_path ~keeper_name:keeper ~provider_id ~account))
;;

let its_own_refresh ~base_path keeper =
  ok
    (Projection.read_file_entry ~base_path ~keeper_name:keeper ~scope:Projection.Keeper_secret
       ~container_path:(Provider.places (provider ()) ~account).Provider.refresh_file)
;;

let discover ~mcp_url:_ =
  Ok
    { Keeper_oauth_discovery.resource = "https://mcp.example.com/v1/mcp"
    ; issuer = "https://auth.example.com"
    ; authorize_url = "https://auth.example.com/authorize"
    ; token_url = "https://auth.example.com/oauth/token"
    ; registration_url = None
    ; revocation_endpoint = None
    ; scopes_supported = []
    ; token_endpoint_auth_methods_supported = []
    ; iss_parameter_supported = false
    ; supports_public_cimd = false
    ; supports_pkce_s256 = true
    }
;;

let transports token_post =
  let post : Mcp_client.post =
    { deadline_s = 60.
    ; send = (fun ~deadline:_ ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "an MCP request was sent")
    }
  in
  { Identity_tools.mcp_post = post
  ; endpoint_post = (fun _ -> post)
  ; token_post
  ; discover
  }
;;

let renewed_answer =
  Ok (200, {|{"access_token":"new-access","refresh_token":"new-refresh","expires_in":3600}|})
;;

(* The token a call by [keeper] is made with. *)
let token_for ?(token_post = fun ~url:_ ~headers:_ ~body:_ -> Alcotest.fail "a renewal was sent")
      ?(now = now) ~base_path keeper =
  Identity_tools.with_fresh_bearer_token ~transports:(transports token_post)
    ~config:(Masc.Workspace.default_config base_path) ~keeper_name:keeper ~provider:(provider ())
    ~account ~now
    (fun ~access_token -> `Ok access_token)
  |> Result.map fst
;;

let token = result string string

let refused name = function
  | Ok token -> Alcotest.failf "%s: a call was made with %s" name token
  | Error _ -> ()
;;

let mentions name needle text =
  check bool (name ^ ": " ^ text) true
    (Re.execp (Re.compile (Re.str needle)) text)
;;

let capture ~base_path keeper =
  Pending.capture_attachment (Pending.for_base_path base_path) ~keeper ~provider_id ~account
;;

let take_off ~base_path ?(revoke = false) keeper =
  Identity_tools.detach_local ~base_path ~keeper_name:keeper ~provider:(provider ()) ~account
    ~revoke
;;

(* ---- the files ---- *)

let test_a_login_and_its_users_read_back () =
  with_base_path
  @@ fun base_path ->
  let work = ok (Account.of_string "work") in
  let users account = ok (Shared.users ~base_path ~provider_id ~account) in
  check bool "nothing is there yet" true
    (Shared.load ~base_path ~provider_id ~account = Ok None && users account = []);
  share_with ~base_path [ "beta"; "Alpha One" ];
  check bool "what was written reads back" true (shared_now ~base_path = login);
  check (list string) "each record carries the Keeper's own name" [ "Alpha One"; "beta" ]
    (users account);
  check bool "another name of the same service is another login" true
    (Shared.load ~base_path ~provider_id ~account:work = Ok None && users work = []);
  ok (Shared.save ~base_path ~provider_id ~account:work { login with Shared.access_token = "w" });
  check (list string) "both names are listed" [ "default"; "work" ]
    (List.map Account.to_string (ok (Shared.accounts ~base_path ~provider_id)));
  let hidden =
    List.concat_map
      (fun path -> Shared.secret_values (In_channel.with_open_bin path In_channel.input_all))
      (Shared.login_files ~base_path)
  in
  check (list string) "and the values to hide are found, without the names beside them"
    [ "shared-access"; "shared-refresh"; "w" ]
    (List.sort_uniq String.compare hidden);
  ok (Shared.clear_use ~base_path ~keeper:"beta" ~provider_id ~account);
  ok (Shared.clear_use ~base_path ~keeper:"beta" ~provider_id ~account);
  check (list string) "a cleared record is gone, and clearing twice is no error" [ "Alpha One" ]
    (users account)
;;

(* The tokens are in no Keeper's secrets, so a Keeper that does not use the
   login must not print them either. *)
let test_its_values_are_masked_for_every_keeper () =
  with_base_path
  @@ fun base_path ->
  let client =
    { client with
      Store.binding =
        Store.Bound_to_registered
          { Store.Registered.client_id = "shared-client"
          ; client_secret = Some "shared-client-secret"
          ; secret_expires_at = None
          }
    }
  in
  ok (Shared.save ~base_path ~provider_id ~account { login with Shared.client });
  let masked text =
    Masc.Keeper_secret_redaction.redact_text
      (Masc.Keeper_secret_redaction.snapshot ~base_path ~keeper_name:"another")
      text
  in
  List.iter
    (fun value ->
      check bool (value ^ " is masked") false (Re.execp (Re.compile (Re.str value)) (masked value)))
    [ "shared-access"; "shared-refresh"; "shared-client-secret" ];
  check string "the address of the service is not" "https://auth.example.com"
    (masked "https://auth.example.com")
;;

(* A path that cannot be looked at, whoever runs the test. *)
let make_unreadable path =
  remove_tree path;
  Unix.symlink path path
;;

let test_a_record_that_cannot_be_read_is_not_its_own () =
  with_base_path
  @@ fun base_path ->
  share_with ~base_path [ "alpha"; "beta" ];
  write_its_own ~base_path "alpha";
  make_unreadable (Shared.uses_dir ~base_path ~keeper:"alpha");
  check bool "who uses the login is not known then" true
    (Result.is_error (Shared.users ~base_path ~provider_id ~account));
  refused "alpha does not fall back to the token it once had" (token_for ~base_path "alpha");
  check bool "and nothing of it is deleted" true
    (Result.is_error (take_off ~base_path "alpha")
     && its_own_refresh ~base_path "alpha" = Some "its-own-refresh")
;;

let test_the_record_decides_which_token_is_used () =
  with_base_path
  @@ fun base_path ->
  let before = capture ~base_path "alpha" in
  write_its_own ~base_path "alpha";
  check token "without a record it is the Keeper's own" (Ok "its-own-access")
    (token_for ~base_path "alpha");
  ok
    (Shared.save ~base_path ~provider_id ~account { login with Shared.expires_at = Some (now +. 90_000.) });
  ok (Shared.write_use ~base_path ~keeper:"alpha" ~provider_id ~account);
  check token "with one it is the shared login's, whatever else is there" (Ok "shared-access")
    (token_for ~base_path "alpha");
  check bool "what was opened with the Keeper's own token does not go on" false
    (Pending.login_goes_on before);
  ok (Shared.delete ~base_path ~provider_id ~account);
  refused "a login that is gone is not replaced by the old token" (token_for ~base_path "alpha")
;;

(* ---- renewing ---- *)

let test_two_keepers_renew_with_one_request () =
  with_base_path
  @@ fun base_path ->
  share_with ~base_path [ "alpha"; "beta" ];
  let requests = ref 0 in
  let asked, first_request = Eio.Promise.create () in
  let answer, let_it_answer = Eio.Promise.create () in
  let token_post ~url:_ ~headers:_ ~body:_ =
    incr requests;
    ignore (Eio.Promise.try_resolve first_request ());
    Eio.Promise.await answer;
    renewed_answer
  in
  let alpha = ref (Error "") and beta = ref (Error "") in
  Eio.Fiber.all
    [ (fun () -> alpha := token_for ~token_post ~base_path "alpha")
    ; (fun () ->
        Eio.Promise.await asked;
        beta := token_for ~token_post ~base_path "beta")
    ; (fun () ->
        Eio.Promise.await asked;
        Eio.Fiber.yield ();
        Eio.Fiber.yield ();
        Eio.Promise.resolve let_it_answer ())
    ];
  check int "the refresh token was sent once" 1 !requests;
  check token "the Keeper that asked has the new token" (Ok "new-access") !alpha;
  check token "and so has the one that waited" (Ok "new-access") !beta;
  let stored = shared_now ~base_path in
  check (option string) "the new refresh token replaced the old one" (Some "new-refresh")
    stored.Shared.refresh_token;
  check bool "and the client stayed" true (stored.Shared.client = client)
;;

let test_a_keeper_taken_off_does_not_lose_the_answer () =
  with_base_path
  @@ fun base_path ->
  share_with ~base_path [ "alpha"; "beta" ];
  let beta = capture ~base_path "beta" in
  let token_post ~url:_ ~headers:_ ~body:_ =
    ignore (ok (take_off ~base_path "alpha"));
    renewed_answer
  in
  refused "the Keeper that was taken off makes no call"
    (token_for ~token_post ~base_path "alpha");
  check (option string) "the token it asked for is stored for the others" (Some "new-refresh")
    (shared_now ~base_path).Shared.refresh_token;
  check bool "what another Keeper had open goes on" true (Pending.login_goes_on beta);
  check token "and it calls with the new token" (Ok "new-access") (token_for ~base_path "beta")
;;

exception The_turn_is_cancelled

let test_a_cancelled_turn_does_not_lose_the_answer () =
  with_base_path
  @@ fun base_path ->
  share_with ~base_path [ "alpha"; "beta" ];
  let asked, first_request = Eio.Promise.create () in
  let answer, let_it_answer = Eio.Promise.create () in
  let token_post ~url:_ ~headers:_ ~body:_ =
    Eio.Promise.resolve first_request ();
    Eio.Promise.await answer;
    renewed_answer
  in
  let cancelled = ref false in
  Eio.Fiber.both
    (fun () ->
      try
        Eio.Cancel.sub (fun turn ->
          Eio.Fiber.both
            (fun () ->
              Eio.Promise.await asked;
              Eio.Cancel.cancel turn The_turn_is_cancelled)
            (fun () ->
              ignore (token_for ~token_post ~base_path "alpha");
              Eio.Fiber.check ()))
      with
      | Eio.Cancel.Cancelled _ | The_turn_is_cancelled -> cancelled := true)
    (fun () ->
      Eio.Promise.await asked;
      Eio.Fiber.yield ();
      Eio.Fiber.yield ();
      Eio.Promise.resolve let_it_answer ());
  check bool "the turn was cancelled" true !cancelled;
  check (option string) "what the service answered is stored" (Some "new-refresh")
    (shared_now ~base_path).Shared.refresh_token;
  check token "and the next call needs no renewal" (Ok "new-access") (token_for ~base_path "beta")
;;

let test_an_ended_login_shows_on_every_keeper () =
  with_base_path
  @@ fun base_path ->
  share_with ~base_path [ "alpha"; "beta" ];
  let ended keeper =
    Pending.login_ended_at (Pending.for_base_path base_path) ~keeper ~provider_id ~account
  in
  check bool "before a refusal nothing says so" true (ended "alpha" = None && ended "beta" = None);
  (match
     token_for ~base_path "alpha" ~token_post:(fun ~url:_ ~headers:_ ~body:_ ->
       Ok (400, {|{"error":"invalid_grant"}|}))
   with
   | Ok token -> Alcotest.failf "a refused renewal: a call was made with %s" token
   | Error message ->
     mentions "the Keeper can say that one login is enough" "2 keepers share this login" message);
  check (option (float 0.)) "the Keeper that asked" (Some now) (ended "alpha");
  check (option (float 0.)) "and the one that did not" (Some now) (ended "beta")
;;

(* ---- taking a Keeper off ---- *)

let test_taking_one_keeper_off_leaves_the_login () =
  with_base_path
  @@ fun base_path ->
  share_with ~base_path [ "alpha"; "beta" ];
  write_its_own ~base_path "alpha";
  let alpha = capture ~base_path "alpha" and beta = capture ~base_path "beta" in
  check bool "revoking it from one Keeper is refused" true
    (Result.is_error (take_off ~base_path ~revoke:true "alpha"));
  check bool "with nothing changed" true
    (Pending.attachment_current alpha
     && Shared.users ~base_path ~provider_id ~account = Ok [ "alpha"; "beta" ]
     && its_own_refresh ~base_path "alpha" = Some "its-own-refresh");
  let taken_off = ok (take_off ~base_path "alpha") in
  check bool "the answer says that the login was shared" true
    taken_off.Identity_tools.left_a_shared_login;
  check (list string) "only the other Keeper uses it now" [ "beta" ]
    (ok (Shared.users ~base_path ~provider_id ~account));
  check bool "the login is as it was" true (shared_now ~base_path = login);
  check (option string) "a token left from before does not come back" None
    (its_own_refresh ~base_path "alpha");
  check bool "only the Keeper that was taken off is cut" true
    ((not (Pending.login_goes_on alpha)) && Pending.attachment_current beta)
;;

(* A new login may be another user, so nothing opened before it goes on. *)
let test_a_replaced_login_is_not_taken_up () =
  with_base_path
  @@ fun base_path ->
  share_with ~base_path [ "alpha"; "beta" ];
  let alpha = capture ~base_path "alpha" and beta = capture ~base_path "beta" in
  let heard = ref [] in
  Pending.install_change_observer (fun ~base_path:_ ~keeper -> heard := keeper :: !heard);
  Fun.protect
    ~finally:(fun () -> Pending.install_change_observer (fun ~base_path:_ ~keeper:_ -> ()))
    (fun () ->
      Pending.change (Pending.for_base_path base_path) ~provider_id ~account
        ~decide:(fun ~renewing:_ ->
          Ok
            { Pending.taken_off = []
            ; joining = []
            ; write =
                (fun () ->
                  Shared.save ~base_path ~provider_id ~account
                    { login with Shared.access_token = "another-user" })
            ; shared_login = Pending.Replaced_if Result.is_ok
            })
      |> Result.join |> ok);
  List.iter
    (fun (name, attachment) ->
      check bool (name ^ " does not go on") false (Pending.login_goes_on attachment);
      check bool (name ^ " does not take the new one up") true
        (Pending.renewed_since attachment = None))
    [ "alpha", alpha; "beta", beta ];
  check (list string) "both Keepers' screens are told" [ "alpha"; "beta" ]
    (List.sort String.compare !heard)
;;

(* An exception in the middle says nothing about a login that was not to be
   written: its renewal may be on its way. *)
let test_a_change_that_raises_leaves_a_login_it_does_not_write () =
  with_base_path
  @@ fun base_path ->
  share_with ~base_path [ "alpha"; "beta" ];
  let raising shared_login =
    match
      Pending.change (Pending.for_base_path base_path) ~provider_id ~account
        ~decide:(fun ~renewing:_ ->
          Ok
            { Pending.taken_off = [ "alpha" ]
            ; joining = []
            ; write = (fun () -> raise Exit)
            ; shared_login
            })
    with
    | exception Exit -> ()
    | Ok () | Error () -> Alcotest.fail "the exception was swallowed"
  in
  let beta = capture ~base_path "beta" in
  raising Pending.Left_alone;
  check bool "beta goes on with it" true (Pending.attachment_current beta);
  raising (Pending.Replaced_if (fun () -> false));
  check bool "one that was to be written may be another one now" false
    (Pending.login_goes_on beta)
;;

let test_a_refused_change_changes_nothing () =
  with_base_path
  @@ fun base_path ->
  let alpha = capture ~base_path "alpha" in
  check (result unit string) "the refusal is returned" (Error "no")
    (Pending.change (Pending.for_base_path base_path) ~provider_id ~account
       ~decide:(fun ~renewing:_ -> Error "no"));
  check bool "and the connection is current" true (Pending.attachment_current alpha)
;;

(* ---- sharing ---- *)

let users ~base_path = ok (Shared.users ~base_path ~provider_id ~account)
let anyone (_ : string) = Ok ()

let share ?(may_use = anyone) ~base_path source keepers =
  Sharing.share ~base_path ~may_use ~source ~provider:(provider ()) ~account ~keepers
;;

let refusal name = function
  | Ok (_ : Sharing.joined) -> Alcotest.failf "%s: it was not refused" name
  | Error reason -> reason
;;

let test_a_keepers_own_login_becomes_the_shared_one () =
  with_base_path
  @@ fun base_path ->
  log_in_alone ~base_path "alpha";
  log_in_alone ~base_path "beta";
  let beta = capture ~base_path "beta" in
  let joined = ok (share ~base_path (Sharing.The_login_of "alpha") [ "beta"; "gamma"; "beta" ]) in
  check (list string) "all three use it" [ "alpha"; "beta"; "gamma" ] joined.Sharing.users;
  check (list string) "as their records say" joined.Sharing.users (users ~base_path);
  check (list string) "and all of them came to it now" [ "alpha"; "beta"; "gamma" ]
    joined.Sharing.came;
  check bool "the shared login is the first Keeper's, with its client, and has moved" true
    (shared_now ~base_path
     = { Shared.access_token = "its-own-access"
       ; expires_at = None
       ; refresh_token = Some "its-own-refresh"
       ; client
       ; moving = false
       });
  List.iter
    (fun keeper ->
      check bool (keeper ^ " has no copy of its own left") true
        (its_own_access ~base_path keeper = None && its_own_refresh ~base_path keeper = None);
      check token (keeper ^ " calls with the shared one") (Ok "its-own-access")
        (token_for ~base_path keeper))
    [ "alpha"; "beta"; "gamma" ];
  check bool "what beta had open with its other account does not go on" false
    (Pending.login_goes_on beta);
  let alpha = capture ~base_path "alpha" in
  let joined = ok (share ~base_path Sharing.The_shared_login [ "delta"; "alpha" ]) in
  check (list string) "one more joins" [ "delta" ] joined.Sharing.came;
  check bool "and who used it already is not disturbed" true (Pending.attachment_current alpha)
;;

let test_a_refused_sharing_changes_nothing () =
  with_base_path
  @@ fun base_path ->
  let unchanged name =
    check bool (name ^ ": nothing is shared") true
      (Shared.load ~base_path ~provider_id ~account = Ok None && users ~base_path = []);
    check (option string) (name ^ ": alpha has its login") (Some "its-own-refresh")
      (its_own_refresh ~base_path "alpha")
  in
  mentions "nothing to share" "log in first"
    (refusal "no login" (share ~base_path (Sharing.The_login_of "alpha") [ "beta" ]));
  write_its_own ~base_path "alpha";
  mentions "a login without its client could not be renewed" "client"
    (refusal "no client" (share ~base_path (Sharing.The_login_of "alpha") [ "beta" ]));
  unchanged "no client";
  log_in_alone ~base_path "alpha";
  let current = capture ~base_path "alpha" in
  let may_use = function
    | "beta" -> Error "somebody's own keeper"
    | _ -> Ok ()
  in
  let reason =
    refusal "not the operator's" (share ~may_use ~base_path (Sharing.The_login_of "alpha") [ "beta" ])
  in
  mentions "it names the Keeper" "beta" reason;
  mentions "and says why" "somebody's own keeper" reason;
  unchanged "not the operator's";
  mentions "nobody joins a login that is not there" "log in"
    (refusal "no shared login" (share ~base_path Sharing.The_shared_login [ "beta" ]));
  unchanged "no shared login";
  check bool "and what alpha has open goes on" true (Pending.attachment_current current);
  share_with ~base_path [ "beta" ];
  mentions "another login has the name" "beta"
    (refusal "name taken" (share ~base_path (Sharing.The_login_of "alpha") [ "gamma" ]));
  check bool "that login is as it was" true (shared_now ~base_path = login);
  check (list string) "with the Keepers it had" [ "beta" ] (users ~base_path)
;;

let test_sharing_waits_for_a_renewal () =
  with_base_path
  @@ fun base_path ->
  log_in_alone ~expires_at:"100" ~base_path "alpha";
  let asked, first_request = Eio.Promise.create () in
  let answer, let_it_answer = Eio.Promise.create () in
  let token_post ~url:_ ~headers:_ ~body:_ =
    Eio.Promise.resolve first_request ();
    Eio.Promise.await answer;
    renewed_answer
  in
  let joined = ref None in
  Eio.Fiber.all
    [ (fun () -> ignore (token_for ~token_post ~base_path "alpha"))
    ; (fun () ->
        Eio.Promise.await asked;
        joined := Some (ok (share ~base_path (Sharing.The_login_of "alpha") [ "beta" ])))
    ; (fun () ->
        Eio.Promise.await asked;
        Eio.Fiber.yield ();
        Eio.Fiber.yield ();
        check bool "nothing is shared while the service has not answered" true
          (!joined = None && Shared.load ~base_path ~provider_id ~account = Ok None);
        Eio.Promise.resolve let_it_answer ())
    ];
  check (list string) "both use it" [ "alpha"; "beta" ] (users ~base_path);
  check (option string) "and it holds the token that the service still takes" (Some "new-refresh")
    (shared_now ~base_path).Shared.refresh_token
;;

(* The process stopped after the copy and before the first record: alpha
   renews the login by itself, so nobody else may. *)
let test_a_copy_that_a_stopped_change_left_is_not_used () =
  with_base_path
  @@ fun base_path ->
  log_in_alone ~base_path "alpha";
  let left_behind () =
    ok (Shared.save ~base_path ~provider_id ~account { login with Shared.moving = true })
  in
  left_behind ();
  ignore (refusal "joining the copy" (share ~base_path Sharing.The_shared_login [ "beta" ]));
  check (list string) "nobody came to it" [] (users ~base_path);
  let deleted = ok (Sharing.delete ~base_path ~provider:(provider ()) ~account) in
  check bool "deleting it names no login to revoke: alpha still uses that one" true
    (deleted.Sharing.outcome = Sharing.Deleted (Ok None) && deleted.Sharing.former_users = []);
  check (option string) "and alpha has its login" (Some "its-own-refresh")
    (its_own_refresh ~base_path "alpha");
  left_behind ();
  ignore (ok (share ~base_path (Sharing.The_login_of "alpha") [ "beta" ]));
  check (list string) "sharing again starts over" [ "alpha"; "beta" ] (users ~base_path);
  check bool "with the login that alpha has" true
    ((shared_now ~base_path).Shared.refresh_token = Some "its-own-refresh");
  left_behind ();
  make_unreadable (Shared.uses_dir ~base_path ~keeper:"omega");
  ignore
    (refusal "a copy, or not: who uses it is not known"
       (share ~base_path Sharing.The_shared_login [ "gamma" ]));
  check bool "so nobody came to it" true
    (Shared.used_by ~base_path ~keeper:"gamma" ~provider_id ~account = Ok false)
;;

(* The process stopped after the first record and before the mark went. The
   login has moved, and stays one that can be joined and revoked. *)
let test_a_mark_left_on_a_moved_login_does_not_lose_it () =
  let after_everybody_left leave =
    with_base_path
    @@ fun base_path ->
    share_with ~base_path [ "alpha" ];
    ok (Shared.save ~base_path ~provider_id ~account { login with Shared.moving = true });
    leave ~base_path;
    check (list string) "nobody uses it" [] (users ~base_path);
    check bool "the login is there, and no copy" true (shared_now ~base_path = login);
    let joined = ok (share ~base_path Sharing.The_shared_login [ "beta" ]) in
    check (list string) "another Keeper can join it" [ "beta" ] joined.Sharing.users
  in
  after_everybody_left (fun ~base_path -> ignore (ok (take_off ~base_path "alpha")));
  after_everybody_left (fun ~base_path ->
    ok (Shared.end_moves_of ~base_path ~keeper:"alpha");
    ok (Shared.clear_use ~base_path ~keeper:"alpha" ~provider_id ~account))
;;

let without_readable_secrets ~base_path keeper =
  match Projection.keeper_secret_purge_target ~base_path ~keeper_name:keeper with
  | Projection.Workspace_keeper_root root -> make_unreadable root
  | Projection.Shared_base_scope -> Alcotest.failf "%s is an ordinary Keeper" keeper
;;

(* gamma asked for a new token before the change, and the change stopped before
   it reached gamma. The service has spent the refresh token that gamma has. *)
let test_a_keeper_that_was_not_reached_keeps_its_renewal () =
  with_base_path
  @@ fun base_path ->
  log_in_alone ~base_path "alpha";
  log_in_alone ~expires_at:"100" ~base_path "gamma";
  without_readable_secrets ~base_path "beta";
  let asked, first_request = Eio.Promise.create () in
  let answer, let_it_answer = Eio.Promise.create () in
  let token_post ~url:_ ~headers:_ ~body:_ =
    Eio.Promise.resolve first_request ();
    Eio.Promise.await answer;
    renewed_answer
  in
  let gamma_called_with = ref (Error "no call was made") in
  let chosen = [ "beta"; "gamma" ] in
  Eio.Fiber.both
    (fun () -> gamma_called_with := token_for ~token_post ~base_path "gamma")
    (fun () ->
      Eio.Promise.await asked;
      let joined = ok (share ~base_path (Sharing.The_login_of "alpha") chosen) in
      check (list string) "gamma was not reached" [ "gamma" ] (Sharing.not_joined joined chosen);
      Eio.Promise.resolve let_it_answer ());
  check token "gamma's call is made with its new token" (Ok "new-access") !gamma_called_with;
  check (option string) "and the token for the next renewal is kept" (Some "new-refresh")
    (its_own_refresh ~base_path "gamma")
;;

let test_a_change_that_stops_says_who_was_not_added () =
  with_base_path
  @@ fun base_path ->
  log_in_alone ~base_path "alpha";
  without_readable_secrets ~base_path "beta";
  let chosen = [ "beta"; "gamma" ] in
  let joined = ok (share ~base_path (Sharing.The_login_of "alpha") chosen) in
  check bool "it says that it stopped" true (Option.is_some joined.Sharing.stopped);
  check (list string) "beta's record was written before its old copy failed to go"
    [ "alpha"; "beta" ] joined.Sharing.users;
  check (list string) "gamma was not reached" [ "gamma" ] (Sharing.not_joined joined chosen);
  check (list string) "and the files say the same" [ "alpha"; "beta" ] (users ~base_path)
;;

(* ---- signing in for several ---- *)

let finished ?(others = []) ?(access_token = "signed-in") keeper =
  { Session.keeper
  ; provider_id
  ; account
  ; issuer = "https://auth.example.com"
  ; access_token
  ; expiry = Session.Renewable { expires_at = Some 900.; refresh_token = "signed-in-refresh" }
  ; client =
      Store.Registered
        { Store.Registered.client_id = "shared-client"
        ; client_secret = None
        ; secret_expires_at = None
        }
  ; others
  }
;;

type stored =
  | Its_own
  | For_several of Sharing.joined

let store ?(may_use = anyone) ~base_path finished =
  let alone = ref false in
  let decide ~renewing:_ =
    match
      Sharing.store_finished ~base_path ~may_use ~provider:(provider ()) ~finished
        ~its_own:(fun _ -> Ok ())
    with
    | Error reason -> Error reason
    | Ok (Pending.A_shared_login change) -> Ok change
    | Ok (Pending.Its_own_login _) ->
      alone := true;
      Error "its own"
  in
  match Pending.change (Pending.for_base_path base_path) ~provider_id ~account ~decide with
  | Ok written -> Result.map (fun joined -> For_several joined) written
  | Error _ when !alone -> Ok Its_own
  | Error reason -> Error reason
;;

let several name = function
  | Ok (For_several joined) -> joined
  | Ok Its_own -> Alcotest.failf "%s: it was stored for one Keeper" name
  | Error problem -> Alcotest.failf "%s: %s" name problem
;;

let before ~base_path keeper others =
  Sharing.before_login ~base_path ~may_use:anyone ~keeper ~provider:(provider ()) ~account ~others
;;

let test_a_login_for_several_is_shared_at_once () =
  with_base_path
  @@ fun base_path ->
  check bool "a login for one Keeper stays its own" true
    (store ~base_path (finished "alpha") = Ok Its_own);
  check bool "naming the Keeper itself is still for one" true
    (store ~base_path (finished "alpha" ~others:[ "alpha" ]) = Ok Its_own);
  check bool "with others it may start" true (before ~base_path "alpha" [ "beta" ] = Ok ());
  let joined = several "new" (store ~base_path (finished "alpha" ~others:[ "beta" ])) in
  check (list string) "both use it" [ "alpha"; "beta" ] joined.Sharing.users;
  check bool "with what the service gave and the client that got it" true
    (shared_now ~base_path
     = { Shared.access_token = "signed-in"
       ; expires_at = Some 900.
       ; refresh_token = Some "signed-in-refresh"
       ; client
       ; moving = false
       })
;;

let test_a_new_login_replaces_the_shared_one_for_everybody () =
  with_base_path
  @@ fun base_path ->
  share_with ~base_path [ "alpha"; "beta" ];
  let beta = capture ~base_path "beta" in
  let joined =
    several "again" (store ~base_path (finished "alpha" ~others:[ "gamma" ] ~access_token:"again"))
  in
  check (list string) "the Keepers that had it, and the new one" [ "alpha"; "beta"; "gamma" ]
    joined.Sharing.users;
  check (list string) "only the new one came" [ "gamma" ] joined.Sharing.came;
  check token "beta calls with the new login" (Ok "again") (token_for ~base_path "beta");
  check bool "but what it had open does not take it up" false (Pending.login_goes_on beta)
;;

let test_a_login_does_not_take_the_name_of_another () =
  with_base_path
  @@ fun base_path ->
  share_with ~base_path [ "alpha" ];
  check bool "it is refused before anybody signs in" true
    (Result.is_error (before ~base_path "beta" [ "gamma" ]));
  check bool "and again when the login is stored" true
    (Result.is_error (store ~base_path (finished "beta" ~others:[ "gamma" ])));
  check bool "alpha's login is as it was" true (shared_now ~base_path = login);
  let may_use = function
    | "alpha" -> Error "somebody's own keeper"
    | _ -> Ok ()
  in
  check bool "who may not change a Keeper does not replace its shared login" true
    (Result.is_error (store ~may_use ~base_path (finished "alpha")));
  check bool "and nothing changed" true (shared_now ~base_path = login)
;;

(* ---- deleting ---- *)

let test_a_deleted_login_reaches_nobody_later () =
  with_base_path
  @@ fun base_path ->
  share_with ~base_path [ "alpha"; "beta" ];
  write_its_own ~base_path "alpha";
  let table = Pending.for_base_path base_path in
  let catalog =
    { Identity_tools.provider_id; provider_label = "Fixture"; discovered_at = 1.; tools = [] }
  in
  check bool "both get the tool list, and a Keeper that does not use the login gets none" true
    (List.map fst
       (Sharing.give_tools ~base_path ~account ~catalog [ "alpha"; "beta"; "gamma" ])
     = [ "gamma" ]);
  check bool "it can be found again" true
    (Sharing.tools_of ~base_path ~provider:(provider ()) ~account [ "gamma"; "beta" ]
     = Some catalog);
  let beta = Pending.capture_attachment table ~keeper:"beta" ~provider_id ~account in
  let deleted = ok (Sharing.delete ~base_path ~provider:(provider ()) ~account) in
  check (list string) "it names who used it" [ "alpha"; "beta" ] deleted.Sharing.former_users;
  check bool "and what to revoke" true
    (deleted.Sharing.outcome = Sharing.Deleted (Ok (Some login)));
  check bool "no Keeper goes on with it" false (Pending.login_goes_on beta);
  check bool "the tool lists are gone" true
    (Sharing.tools_of ~base_path ~provider:(provider ()) ~account [ "alpha"; "beta" ] = None);
  check (option string) "a token left from before does not come back" None
    (its_own_refresh ~base_path "alpha");
  ok (Shared.save ~base_path ~provider_id ~account login);
  check (list string) "a later login of this name is nobody's" [] (users ~base_path);
  ignore (ok (Sharing.delete ~base_path ~provider:(provider ()) ~account));
  check bool "one that nobody uses can be deleted, and then there is none" true
    (Result.is_error (Sharing.delete ~base_path ~provider:(provider ()) ~account))
;;

(* alpha is taken off, and beta cannot be. beta asked for a new token before. *)
let test_a_deletion_that_stops_leaves_the_login_to_the_rest () =
  with_base_path
  @@ fun base_path ->
  share_with ~base_path [ "alpha"; "beta" ];
  write_its_own ~base_path "alpha";
  let asked, first_request = Eio.Promise.create () in
  let answer, let_it_answer = Eio.Promise.create () in
  let token_post ~url:_ ~headers:_ ~body:_ =
    Eio.Promise.resolve first_request ();
    Eio.Promise.await answer;
    renewed_answer
  in
  let delete () = ok (Sharing.delete ~base_path ~provider:(provider ()) ~account) in
  Eio.Fiber.both
    (fun () -> ignore (token_for ~token_post ~base_path "beta"))
    (fun () ->
      Eio.Promise.await asked;
      without_readable_secrets ~base_path "beta";
      let deleted = delete () in
      check (list string) "it names the Keeper that it took off" [ "alpha" ]
        deleted.Sharing.former_users;
      (match deleted.Sharing.outcome with
       | Sharing.Still_there { users; why = _ } ->
         check (list string) "and the one that still uses the login" [ "beta" ] users
       | Sharing.Deleted _ -> Alcotest.fail "the login was deleted under beta");
      Eio.Promise.resolve let_it_answer ());
  check (option string) "the answer to the renewal is kept" (Some "new-refresh")
    (shared_now ~base_path).Shared.refresh_token;
  (match Projection.keeper_secret_purge_target ~base_path ~keeper_name:"beta" with
   | Projection.Workspace_keeper_root root -> Unix.unlink root
   | Projection.Shared_base_scope -> Alcotest.fail "beta is an ordinary Keeper");
  let deleted = delete () in
  check (list string) "deleting it again goes on" [ "beta" ] deleted.Sharing.former_users;
  check bool "and names the login as it is now" true
    (match deleted.Sharing.outcome with
     | Sharing.Deleted (Ok (Some login)) -> login.Shared.refresh_token = Some "new-refresh"
     | Sharing.Deleted (Ok None | Error _) | Sharing.Still_there _ -> false)
;;

(* A list that is left makes the account look attached with no login behind it,
   so its Keeper must still be found when the deletion is asked for again. *)
let test_a_tool_list_that_cannot_go_is_tried_again () =
  with_base_path
  @@ fun base_path ->
  share_with ~base_path [ "alpha"; "beta" ];
  let list_of_alpha =
    Identity_tools.catalog_path ~base_path ~keeper_name:"alpha" ~provider_id ~account
  in
  Fs_compat.mkdir_p list_of_alpha;
  let delete () = ok (Sharing.delete ~base_path ~provider:(provider ()) ~account) in
  check (list string) "nobody is taken off yet" [] (delete ()).Sharing.former_users;
  check (list string) "alpha is still counted" [ "alpha"; "beta" ] (users ~base_path);
  Unix.rmdir list_of_alpha;
  check (list string) "the next deletion takes both off" [ "alpha"; "beta" ]
    (delete ()).Sharing.former_users
;;

let () =
  Alcotest.run "keeper_shared_login"
    [ ( "files"
      , [ test_case "a login and its users read back" `Quick test_a_login_and_its_users_read_back
        ; test_case "its values are masked for every Keeper" `Quick
            test_its_values_are_masked_for_every_keeper
        ; test_case "an unreadable record is not the Keeper's own" `Quick
            test_a_record_that_cannot_be_read_is_not_its_own
        ; test_case "the record decides which token is used" `Quick
            test_the_record_decides_which_token_is_used
        ] )
    ; ( "renewing"
      , [ test_case "two Keepers send one request" `Quick test_two_keepers_renew_with_one_request
        ; test_case "a Keeper taken off does not lose the answer" `Quick
            test_a_keeper_taken_off_does_not_lose_the_answer
        ; test_case "a cancelled turn does not lose the answer" `Quick
            test_a_cancelled_turn_does_not_lose_the_answer
        ; test_case "an ended login shows on every Keeper" `Quick
            test_an_ended_login_shows_on_every_keeper
        ] )
    ; ( "leaving"
      , [ test_case "taking one Keeper off leaves the login" `Quick
            test_taking_one_keeper_off_leaves_the_login
        ; test_case "a replaced login is not taken up" `Quick test_a_replaced_login_is_not_taken_up
        ; test_case "a change that raises leaves a login it does not write" `Quick
            test_a_change_that_raises_leaves_a_login_it_does_not_write
        ; test_case "a refused change changes nothing" `Quick test_a_refused_change_changes_nothing
        ] )
    ; ( "sharing"
      , [ test_case "a Keeper's own login becomes the shared one" `Quick
            test_a_keepers_own_login_becomes_the_shared_one
        ; test_case "a refused sharing changes nothing" `Quick test_a_refused_sharing_changes_nothing
        ; test_case "sharing waits for a renewal" `Quick test_sharing_waits_for_a_renewal
        ; test_case "a copy that a stopped change left is not used" `Quick
            test_a_copy_that_a_stopped_change_left_is_not_used
        ; test_case "a mark left on a moved login does not lose it" `Quick
            test_a_mark_left_on_a_moved_login_does_not_lose_it
        ; test_case "a Keeper that was not reached keeps its renewal" `Quick
            test_a_keeper_that_was_not_reached_keeps_its_renewal
        ; test_case "a change that stops says who was not added" `Quick
            test_a_change_that_stops_says_who_was_not_added
        ] )
    ; ( "signing in for several"
      , [ test_case "a login for several is shared at once" `Quick
            test_a_login_for_several_is_shared_at_once
        ; test_case "a new login replaces the shared one for everybody" `Quick
            test_a_new_login_replaces_the_shared_one_for_everybody
        ; test_case "a login does not take the name of another" `Quick
            test_a_login_does_not_take_the_name_of_another
        ] )
    ; ( "deleting"
      , [ test_case "a deleted login reaches nobody later" `Quick
            test_a_deleted_login_reaches_nobody_later
        ; test_case "a deletion that stops leaves the login to the rest" `Quick
            test_a_deletion_that_stops_leaves_the_login_to_the_rest
        ; test_case "a tool list that cannot go is tried again" `Quick
            test_a_tool_list_that_cannot_go_is_tried_again
        ] )
    ]
;;

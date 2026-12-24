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
  check int "and both logins are found for hiding their values" 2
    (List.length (ok (Shared.every_login ~base_path)));
  ok (Shared.clear_use ~base_path ~keeper:"beta" ~provider_id ~account);
  ok (Shared.clear_use ~base_path ~keeper:"beta" ~provider_id ~account);
  check (list string) "a cleared record is gone, and clearing twice is no error" [ "Alpha One" ]
    (users account)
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
  refused "a refused renewal"
    (token_for ~base_path "alpha" ~token_post:(fun ~url:_ ~headers:_ ~body:_ ->
       Ok (400, {|{"error":"invalid_grant"}|})));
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
            { Pending.relinked = []
            ; replaces_shared_login = true
            ; write =
                (fun () ->
                  Shared.save ~base_path ~provider_id ~account
                    { login with Shared.access_token = "another-user" })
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

let test_a_refused_change_changes_nothing () =
  with_base_path
  @@ fun base_path ->
  let alpha = capture ~base_path "alpha" in
  check (result unit string) "the refusal is returned" (Error "no")
    (Pending.change (Pending.for_base_path base_path) ~provider_id ~account
       ~decide:(fun ~renewing:_ -> Error "no"));
  check bool "and the connection is current" true (Pending.attachment_current alpha)
;;

let () =
  Alcotest.run "keeper_shared_login"
    [ ( "files"
      , [ test_case "a login and its users read back" `Quick test_a_login_and_its_users_read_back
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
        ; test_case "a refused change changes nothing" `Quick test_a_refused_change_changes_nothing
        ] )
    ]
;;

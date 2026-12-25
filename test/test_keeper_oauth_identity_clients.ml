open Test_keeper_oauth_identity_fixture

module Store = Keeper_oauth_client_store

let test_no_app_until_one_is_entered () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  match Store.load_app ~identity_dir ~provider ~account:Keeper_oauth_account.default with
  | Ok None -> ()
  | Ok (Some found) ->
      Alcotest.failf "found an app nobody entered: %s" found.Store.App.client_id
  | Error message -> Alcotest.failf "reading an empty directory failed: %s" message

let test_an_app_comes_back_and_stays_private () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  (match
     Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default
       (operator_app ~secret:"s3cret" ~scopes:[ "read"; "write" ] "operators-app")
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "saving failed: %s" message);
  (match Store.load_app ~identity_dir ~provider ~account:Keeper_oauth_account.default with
  | Ok (Some found) ->
      check str "the id that was saved" "operators-app" found.Store.App.client_id;
      check (Alcotest.option Alcotest.string) "the secret" (Some "s3cret")
        found.Store.App.client_secret;
      check Alcotest.(list string) "the scopes" [ "read"; "write" ] found.Store.App.scopes
  | Ok None -> Alcotest.fail "the saved app did not come back"
  | Error message -> Alcotest.failf "reading back failed: %s" message);
  check Alcotest.int "readable only by this user" 0o600
    (Unix.stat (Store.app_path ~identity_dir ~provider ~account:Keeper_oauth_account.default)).Unix.st_perm

let test_an_unreadable_app_is_not_no_app () =
  (* Reading a damaged file as "no app" would invite the operator to type a
     new one over credentials that may still be good. *)
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  let path = Store.app_path ~identity_dir ~provider ~account:Keeper_oauth_account.default in
  Unix.mkdir (Filename.dirname path) 0o700;
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc {|{"client_id":"  "}|});
  match Store.load_app ~identity_dir ~provider ~account:Keeper_oauth_account.default with
  | Error _ -> ()
  | Ok None -> Alcotest.fail "a damaged app file read as no app"
  | Ok (Some found) -> Alcotest.failf "read a blank id as an app: %S" found.Store.App.client_id

let account_or_fail name =
  match Keeper_oauth_account.of_string name with
  | Ok account -> account
  | Error problem -> Alcotest.failf "%s is not an account name: %s" name problem

let registered ?secret ?secret_expires_at client_id =
  { Store.Registered.client_id; client_secret = secret; secret_expires_at }

let test_a_binding_comes_back_as_written () =
  let dir = temp_dir () in
  List.iter
    (fun binding ->
      let path = Filename.concat (Filename.concat dir "keeper") "atlassian.json" in
      (match Store.save_binding ~path binding with
       | Ok () -> ()
       | Error message -> Alcotest.failf "saving failed: %s" message);
      check Alcotest.bool "the same binding comes back" true
        (Store.load_binding ~path = Ok (Some binding)))
    [ Store.Bound_to_app { client_id = "operators-app"; app_account = Keeper_oauth_account.default }
    ; Store.Bound_to_app { client_id = "work-app"; app_account = account_or_fail "work" }
    ; Store.Bound_to_registered
        (registered ~secret:"s3cret" ~secret_expires_at:1.7e9 "per-login")
    ; Store.Bound_to_registered (registered "public-per-login")
    ]

let test_binding_issuer_roundtrip_and_fail_closed_redemption () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  let path = Filename.concat identity_dir "binding-issuer.json" in
  let binding =
    Store.Bound_to_registered (registered ~secret:"s3cret" "issuer-bound-client")
  in
  (match Store.save_binding ~path ~issuer:"https://auth.example.com" binding with
   | Ok () -> ()
   | Error message -> Alcotest.failf "saving issuer-bound binding failed: %s" message);
  check Alcotest.bool "load_binding remains backwards-compatible" true
    (Store.load_binding ~path = Ok (Some binding));
  let record =
    match Store.load_binding_record ~path with
    | Ok (Some r) -> r
    | Ok None -> Alcotest.fail "missing saved binding record"
    | Error message -> Alcotest.failf "load_binding_record failed: %s" message
  in
  check (Alcotest.option str) "saved issuer round-trips"
    (Some "https://auth.example.com") record.Store.issuer;
  (match
     Store.redeeming_client_for_issuer ~identity_dir ~provider ~stored:record
       ~expected_issuer:"https://auth.example.com/" ~now:100.
   with
   | Ok (cid, secret) ->
     check str "matching issuer (trailing slash normalized) redeems" "issuer-bound-client" cid;
     check (Alcotest.option str) "secret preserved" (Some "s3cret") secret
   | Error err -> Alcotest.fail (Store.redeem_error_to_string err));
  (match
     Store.redeeming_client_for_issuer ~identity_dir ~provider ~stored:record
       ~expected_issuer:"https://attacker.example.com" ~now:100.
   with
   | Error (Store.Issuer_changed { bound; current }) ->
     check str "reports bound issuer" "https://auth.example.com" bound;
     check str "reports current issuer" "https://attacker.example.com" current
   | Error other -> Alcotest.failf "wrong error: %s" (Store.redeem_error_to_string other)
   | Ok _ -> Alcotest.fail "redeemed client credentials against a different issuer");
  (* Entra {tenantid} template binding MUST NOT expand to an arbitrary single-tenant issuer on refresh. *)
  (match
     Store.redeeming_client_for_issuer ~identity_dir ~provider
       ~stored:{ Store.binding; issuer = Some "https://login.microsoftonline.com/{tenantid}/v2.0" }
       ~expected_issuer:"https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/v2.0"
       ~now:100.
   with
   | Error (Store.Issuer_changed _) -> ()
   | Error other -> Alcotest.failf "wrong error: %s" (Store.redeem_error_to_string other)
   | Ok _ -> Alcotest.fail "Entra template binding expanded to a single tenant on refresh");
  (* Legacy bindings without an issuer field keep working cleanly. *)
  (match
     Store.redeeming_client_for_issuer ~identity_dir ~provider
       ~stored:{ Store.binding; issuer = None }
       ~expected_issuer:"https://auth.example.com" ~now:100.
   with
   | Ok (cid, _) -> check str "legacy binding without issuer still redeems" "issuer-bound-client" cid
   | Error err -> Alcotest.fail (Store.redeem_error_to_string err))

let test_a_binding_that_says_something_else_is_refused () =
  (* Each of these, read leniently, would become a different client: a
     public one where a secret was meant, or a kind nobody wrote. *)
  let dir = temp_dir () in
  List.iter
    (fun contents ->
      let path = Filename.concat dir "binding.json" in
      Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc contents);
      check Alcotest.bool (contents ^ " is refused") true
        (match Store.load_binding ~path with Error _ -> true | Ok _ -> false))
    [ {|{"kind":"shared","client_id":"x"}|}
    ; {|{"kind":"client_id_metadata_document","client_id":"https://masc.example.org/client.json","client_secret":"s"}|}
    ; {|{"kind":"registered","client_id":"x","client_secret":null}|}
    ; {|{"kind":"registered","client_id":"x","clientSecret":"s"}|}
    ; {|{"kind":"registered","client_id":"  "}|}
    ; {|{"kind":"operator_app","client_id":"x","app_account":"Work"}|}
    ; {|{"kind":"operator_app","client_id":"x","app_account":7}|}
    ; {|{"kind":"operator_app","client_id":"x","app_account":"default"}|}
    ; {|{"kind":"registered","client_id":"x","issuer":7}|}
    ; {|{"kind":"registered","client_id":"x","issuer":"  "}|}
    ]

(* The record of the default account's app has no app_account. *)
let test_the_default_apps_record_names_no_account () =
  let path = Filename.concat (temp_dir ()) "binding.json" in
  Out_channel.with_open_bin path (fun oc ->
    Out_channel.output_string oc {|{"kind":"operator_app","client_id":"old"}|});
  check Alcotest.bool "an old record is the default app's" true
    (Store.load_binding ~path
     = Ok (Some (Store.Bound_to_app
                   { client_id = "old"; app_account = Keeper_oauth_account.default })));
  ignore
    (Store.save_binding ~path
       (Store.Bound_to_app { client_id = "old"; app_account = Keeper_oauth_account.default }));
  check str "written the same way" {|{"kind":"operator_app","client_id":"old"}|}
    (In_channel.with_open_bin path In_channel.input_all)

(* A Google app made in personal mode signs in only the account that made it,
   so a second Google account files an app of its own. One without its own
   logs in with the default account's. *)
let test_a_login_starts_with_its_accounts_own_app () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  let work = account_or_fail "work" in
  let picked account =
    match Store.app_for_login ~identity_dir ~provider ~account with
    | Ok (Some filed) ->
      Some (Keeper_oauth_account.to_string filed.Store.account,
            filed.Store.app.Store.App.client_id)
    | Ok None -> None
    | Error problem -> Alcotest.failf "picking an app failed: %s" problem
  in
  check Alcotest.(option (pair string string)) "no app anywhere registers instead" None
    (picked work);
  ignore (Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default
            (operator_app "default-app"));
  check Alcotest.(option (pair string string)) "without its own, the default app" (Some ("default", "default-app"))
    (picked work);
  ignore (Store.save_app ~identity_dir ~provider ~account:work (operator_app "work-app"));
  check Alcotest.(option (pair string string)) "its own once filed" (Some ("work", "work-app"))
    (picked work);
  check Alcotest.(option (pair string string)) "the default account keeps its own" (Some ("default", "default-app"))
    (picked Keeper_oauth_account.default);
  check str "filed beside, not over, the default app"
    (Filename.concat (Filename.concat (Filename.concat identity_dir "apps") "work") "atlassian.json")
    (Store.app_path ~identity_dir ~provider ~account:work);
  check Alcotest.(result (list string) string) "both accounts are listed, default first"
    (Ok [ "default"; "work" ])
    (Result.map (List.map Keeper_oauth_account.to_string) (Store.app_accounts ~identity_dir ~provider));
  (* An apps directory that cannot be listed is not "no other apps". A file
     in its place fails the listing even for root, where a denied mode does
     not. *)
  let apps_dir = Filename.concat identity_dir "apps" in
  Sys.rename apps_dir (apps_dir ^ ".aside");
  Out_channel.with_open_bin apps_dir (fun oc -> Out_channel.output_string oc "");
  let unlisted = Store.app_accounts ~identity_dir ~provider in
  Sys.remove apps_dir;
  Sys.rename (apps_dir ^ ".aside") apps_dir;
  check Alcotest.(result (list string) string) "an unlistable apps directory is an error, not a shorter list"
    (Error "not a directory")
    (Result.map (List.map Keeper_oauth_account.to_string) unlisted);
  check Alcotest.bool "a login on the work app records the work account" true
    (match Store.app_for_login ~identity_dir ~provider ~account:work with
     | Ok (Some filed) ->
       Store.binding_of_login_client (Store.Operator_app filed)
       = Store.Bound_to_app { client_id = "work-app"; app_account = work }
     | Ok None | Error _ -> false)

(* Falling through to the default app would bind the login to an app the
   operator did not file for this account, and say nothing. *)
let test_an_unreadable_account_app_stops_the_login () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  let work = account_or_fail "work" in
  ignore (Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default
            (operator_app "default-app"));
  let path = Store.app_path ~identity_dir ~provider ~account:work in
  Unix.mkdir (Filename.dirname path) 0o700;
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc {|{"client_id":"  "}|});
  check Alcotest.bool "the damaged file is the answer" true
    (match Store.app_for_login ~identity_dir ~provider ~account:work with
     | Error _ -> true
     | Ok _ -> false);
  (* A path that cannot be reached is not a path with nothing at it. *)
  let home = account_or_fail "home" in
  let home_dir = Filename.dirname (Store.app_path ~identity_dir ~provider ~account:home) in
  Out_channel.with_open_bin home_dir (fun oc -> Out_channel.output_string oc "not a directory");
  check Alcotest.bool "an account directory that is a file is not no app" true
    (match Store.app_for_login ~identity_dir ~provider ~account:home with
     | Error _ -> true
     | Ok _ -> false)

(* Renewal follows the app the login recorded, never the one a new login
   would pick: filing a work app does not strand a work login made with the
   default app, and replacing the default app does not touch a login made
   with the work app. *)
let test_renewal_uses_the_app_the_login_recorded () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  let work = account_or_fail "work" in
  let redeem binding = Store.redeeming_client ~identity_dir ~provider ~binding ~now:0. in
  let on_default_app = Store.Bound_to_app { client_id = "default-app"; app_account = Keeper_oauth_account.default } in
  let on_work_app = Store.Bound_to_app { client_id = "work-app"; app_account = work } in
  ignore (Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default
            (operator_app ~secret:"d" "default-app"));
  ignore (Store.save_app ~identity_dir ~provider ~account:work (operator_app ~secret:"w" "work-app"));
  check Alcotest.bool "a login on the default app keeps it after a work app is filed" true
    (redeem on_default_app = Ok ("default-app", Some "d"));
  check Alcotest.bool "a login on the work app uses the work app" true
    (redeem on_work_app = Ok ("work-app", Some "w"));
  ignore (Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default
            (operator_app "default-app-2"));
  check Alcotest.bool "replacing the default app leaves the work login alone" true
    (redeem on_work_app = Ok ("work-app", Some "w"));
  check Alcotest.bool "and refuses the login that used it" true
    (redeem on_default_app
     = Error (Store.App_replaced { bound = "default-app"; current = "default-app-2" }));
  Sys.remove (Store.app_path ~identity_dir ~provider ~account:work);
  check Alcotest.bool "a work app gone from file is named, not replaced by the default" true
    (redeem on_work_app = Error (Store.App_gone { client_id = "work-app" }))

(* A refresh token is bound to the client it was issued to. Renewal follows
   the login's own record, whatever the install's app is now. *)
let test_renewal_redeems_with_the_logins_own_client () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  let redeem binding ~now = Store.redeeming_client ~identity_dir ~provider ~binding ~now in
  check Alcotest.bool "an app gone from file is named, not guessed" true
    (redeem (Store.Bound_to_app { client_id = "app-1"; app_account = Keeper_oauth_account.default }) ~now:0.
     = Error (Store.App_gone { client_id = "app-1" }));
  ignore (Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default (operator_app ~secret:"rotated" "app-1"));
  check Alcotest.bool "the app the login used, with its current secret" true
    (redeem (Store.Bound_to_app { client_id = "app-1"; app_account = Keeper_oauth_account.default }) ~now:0.
     = Ok ("app-1", Some "rotated"));
  ignore (Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default (operator_app "app-2"));
  check Alcotest.bool "a replaced app is refused by name" true
    (redeem (Store.Bound_to_app { client_id = "app-1"; app_account = Keeper_oauth_account.default }) ~now:0.
     = Error (Store.App_replaced { bound = "app-1"; current = "app-2" }));
  check Alcotest.bool "a registered login ignores the install's app" true
    (redeem (Store.Bound_to_registered (registered ~secret:"s" ~secret_expires_at:0. "per-login"))
       ~now:1.7e9
     = Ok ("per-login", Some "s"));
  check Alcotest.bool "a lapsed registration is named" true
    (redeem (Store.Bound_to_registered (registered ~secret:"s" ~secret_expires_at:100. "old"))
       ~now:101.
     = Error (Store.Registration_lapsed { client_id = "old" }));
  check Alcotest.bool "a secret with no stated deadline is left to the provider" true
    (redeem (Store.Bound_to_registered (registered ~secret:"s" "undated")) ~now:1.7e9
     = Ok ("undated", Some "s"));
  check Alcotest.bool "a public client never lapses" true
    (redeem (Store.Bound_to_registered (registered "public")) ~now:1.7e9
     = Ok ("public", None))

(* Where a provider sends the browser back to is a declared fact, measured
   per provider: absent is this server's callback, "loopback" is RFC 8252's
   127.0.0.1 form, "https" requires an https:// callback, and anything else is
   a declaration error, not a default. *)
let test_a_declaration_names_its_callback () =
  let with_callback value =
    Str.global_replace (Str.regexp_string "renew_before_sec = 600")
      ("renew_before_sec = 600\ncallback = " ^ value) atlassian_toml
  in
  check Alcotest.bool "absent is the server's own callback" true
    ((load_or_fail atlassian_toml).Keeper_oauth_provider.callback
     = Keeper_oauth_provider.Server_callback);
  check Alcotest.bool "loopback is the RFC 8252 form" true
    ((load_or_fail (with_callback {|"loopback"|})).Keeper_oauth_provider.callback
     = Keeper_oauth_provider.Loopback_callback);
  check Alcotest.bool "https requires an https callback" true
    ((load_or_fail (with_callback {|"https"|})).Keeper_oauth_provider.callback
     = Keeper_oauth_provider.Https_callback);
  expect_rejected ~why:"names a callback kind nobody defined" (with_callback {|"public"|});
  expect_rejected ~why:"gives the callback as a number" (with_callback "1")

(* The providers that name the loopback callback ship declaring it: the ten
   measured on 2026-11-02 to refuse a public callback and take the loopback
   one, and the ones whose authorize step goes to sign-in before it looks at
   the redirect, where Atlassian and Datadog refused the public callback after
   sign-in on 2026-11-03. One measured to take the public callback before
   sign-in does not. *)
let test_the_shipped_loopback_providers_declare_it () =
  let callback id =
    match Keeper_oauth_declarations.find id with
    | Some (Keeper_oauth_declarations.Declared provider) -> provider.Keeper_oauth_provider.callback
    | Some (Keeper_oauth_declarations.Unreadable { problem; _ }) ->
      Alcotest.failf "the shipped %s declaration does not read: %s" id problem
    | None -> Alcotest.failf "no shipped declaration %s" id
  in
  List.iter
    (fun id ->
      check Alcotest.bool (id ^ " names the loopback callback") true
        (callback id = Keeper_oauth_provider.Loopback_callback))
    [ "airtable"; "algolia"; "apify"; "atlassian"; "betterstack"; "braze"
    ; "canva"; "circleci"; "datadog"; "flagsmith"; "incidentio"
    ; "make"; "mintlify"; "mixpanel"; "monday"; "netlify"; "posthog"; "prisma"
    ; "prismic"; "ramp"; "rootly"; "rudderstack"; "shortcut"; "square"
    ; "storyblok"; "stripe"; "turso"; "upstash"; "vercel"; "webflow" ];
  check Alcotest.bool "calendly requires HTTPS" true
    (callback "calendly" = Keeper_oauth_provider.Https_callback);
  check Alcotest.bool "slack prefers HTTPS and accepts local MCP callbacks" true
    (callback "slack" = Keeper_oauth_provider.Https_or_loopback_callback);
  check Alcotest.bool "linear keeps the server's callback" true
    (callback "linear" = Keeper_oauth_provider.Server_callback);
  check Alcotest.bool "asana v2 uses the server's callback" true
    (callback "asana" = Keeper_oauth_provider.Server_callback)

let test_the_id_has_to_be_one_path_component () =
  (* [t] is private and the client store joins the id onto a directory
     without checking, so the check has to be here. *)
  let escaping =
    Str.global_replace
      (Str.regexp_string {|id = "atlassian"|})
      {|id = "../elsewhere"|} atlassian_toml
  in
  expect_rejected ~why:"names a path rather than a provider"
    ~file_name:"../elsewhere" escaping

let suites =
  [ ( "which client redeems"
    , [ Alcotest.test_case "no app until one is entered" `Quick
            test_no_app_until_one_is_entered
      ; Alcotest.test_case "an app comes back and stays private" `Quick
            test_an_app_comes_back_and_stays_private
      ; Alcotest.test_case "an unreadable app is not no app" `Quick
            test_an_unreadable_app_is_not_no_app
      ; Alcotest.test_case "a binding comes back as written" `Quick
            test_a_binding_comes_back_as_written
      ; Alcotest.test_case "issuer-bound bindings fail closed on issuer change" `Quick
            test_binding_issuer_roundtrip_and_fail_closed_redemption
      ; Alcotest.test_case "a binding that says something else is refused" `Quick
            test_a_binding_that_says_something_else_is_refused
      ; Alcotest.test_case "renewal redeems with the login's own client" `Quick
            test_renewal_redeems_with_the_logins_own_client
      ; Alcotest.test_case "the default app's record names no account" `Quick
            test_the_default_apps_record_names_no_account
      ; Alcotest.test_case "a login starts with its account's own app" `Quick
            test_a_login_starts_with_its_accounts_own_app
      ; Alcotest.test_case "an unreadable account app stops the login" `Quick
            test_an_unreadable_account_app_stops_the_login
      ; Alcotest.test_case "renewal uses the app the login recorded" `Quick
            test_renewal_uses_the_app_the_login_recorded
      ; Alcotest.test_case "the id has to be one path component" `Quick
            test_the_id_has_to_be_one_path_component
      ; Alcotest.test_case "a declaration names its callback" `Quick
            test_a_declaration_names_its_callback
      ; Alcotest.test_case "the shipped loopback providers declare it" `Quick
            test_the_shipped_loopback_providers_declare_it
      ] )
  ]

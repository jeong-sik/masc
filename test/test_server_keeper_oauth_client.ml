(** Recording an app an operator made themselves.

    Services including Slack and Asana require an operator-created app.
    The secret goes to disk and never back out. *)

module Store = Keeper_oauth_client_store
module Oauth = Server_keeper_oauth

let check = Alcotest.check

let base_path () =
  let path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-own-app-%d-%d" (Unix.getpid ()) (Random.int 1_000_000))
  in
  Unix.mkdir path 0o700;
  path

let with_env name value f =
  let previous = Sys.getenv_opt name in
  Unix.putenv name value;
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some previous -> Unix.putenv name previous
      | None -> Unix.unsetenv name)
    f

let without_env name f =
  let previous = Sys.getenv_opt name in
  Unix.unsetenv name;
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

let identity_dir base_path =
  Filename.concat (Filename.concat base_path ".masc") "identity"

let provider_or_fail id =
  match Keeper_oauth_declarations.find id with
  | Some (Keeper_oauth_declarations.Declared provider) -> provider
  | Some (Keeper_oauth_declarations.Unreadable { problem; _ }) ->
    Alcotest.failf "the %s declaration does not read: %s" id problem
  | None -> Alcotest.failf "no provider is declared as %s" id

let member json key =
  match json with
  | `Assoc pairs -> List.assoc_opt key pairs
  | _ -> Alcotest.fail "the answer is not an object"

let set ?(provider_id = "slack") ?scopes ?(client_id = "an-app") base_path ~client_secret =
  match
    Oauth.set_client ~base_path ~account:Keeper_oauth_account.default ~provider_id ~client_id
      ~client_secret ~scopes
  with
  | Ok payload -> payload
  | Error message -> Alcotest.failf "set_client failed: %s" message

let test_the_secret_never_comes_back () =
  (* A screen needs to know whether one is on file. It has no use for the
     value, and an answer that carried it would put a credential in every
     log and proxy between here and the browser. *)
  let base_path = base_path () in
  let payload = set base_path ~client_secret:(Some "s3cret") in
  check Alcotest.bool "it says one is on file" true
    (member payload "has_client_secret" = Some (`Bool true));
  let rendered = Yojson.Safe.to_string payload in
  check Alcotest.bool "and the value is nowhere in the answer" false
    (Str.string_match (Str.regexp ".*s3cret") rendered 0)

let test_what_was_set_is_what_start_would_use () =
  let base_path = base_path () in
  let _ = set base_path ~client_secret:(Some "s3cret") in
  match Store.load_app ~identity_dir:(identity_dir base_path) ~provider:(provider_or_fail "slack") ~account:Keeper_oauth_account.default with
  | Ok (Some app) ->
    check Alcotest.string "the id" "an-app" app.Store.App.client_id;
    check
      (Alcotest.option Alcotest.string)
      "the secret" (Some "s3cret") app.Store.App.client_secret
  | Ok None -> Alcotest.fail "nothing was written"
  | Error message -> Alcotest.failf "reading back failed: %s" message

let test_an_app_without_a_secret_is_allowed () =
  (* Some providers issue one without. Absent has to stay absent: an empty
     client_secret on the exchange is refused by a server that issued none. *)
  let base_path = base_path () in
  let payload = set ~provider_id:"figma" base_path ~client_secret:None in
  check Alcotest.bool "it says none is on file" true
    (member payload "has_client_secret" = Some (`Bool false))

let test_a_blank_secret_is_the_same_as_none () =
  (* A secret given blank says "this app has none". Writing an empty string
     would put one on file that no server will accept. *)
  let base_path = base_path () in
  let payload = set ~provider_id:"figma" base_path ~client_secret:(Some "   ") in
  check Alcotest.bool "still none on file" true
    (member payload "has_client_secret" = Some (`Bool false))

let test_a_blank_client_id_is_refused () =
  let base_path = base_path () in
  match
    Oauth.set_client ~base_path ~account:Keeper_oauth_account.default ~provider_id:"slack" ~client_id:"  "
      ~client_secret:None ~scopes:(Some "")
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "a blank client id was written"

let test_an_undeclared_provider_is_refused () =
  (* The id names a directory. A provider nobody declared has no directory
     to name, and inventing one would leave a client nothing ever reads. *)
  let base_path = base_path () in
  match
    Oauth.set_client ~base_path ~account:Keeper_oauth_account.default ~provider_id:"not-a-provider"
      ~client_id:"an-app" ~client_secret:None ~scopes:(Some "")
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "a client was written for a provider nobody declared"

let test_the_listing_says_whether_an_app_is_on_file () =
  let listing_base = base_path () in
  let client_state ~key id = function
    | `List rows ->
      let row =
        match List.find_opt (fun row -> member row key = Some (`String id)) rows with
        | Some row -> row
        | None -> Alcotest.failf "%s missing from %s listing" id key
      in
      let required = if String.equal id "slack" then Some (`Bool true) else None in
      List.iter
        (fun field ->
          check Alcotest.bool (id ^ " " ^ field) true (member row field = required))
        [ "app_required"; "client_secret_required" ];
      let state = member row "app_state" in
      (match member row "apps" with
       | Some (`List (first :: _)) ->
         check Alcotest.bool (id ^ " default account uses the reported state") true
           (member first "account" = Some (`String "default") && member first "app_state" = state)
       | _ -> Alcotest.fail "missing default app");
      state
    | _ -> Alcotest.fail "the listing is not a list"
  in
  let check_state ?scope_state id kind =
    let expect key json =
      match client_state ~key id json with
      | Some state ->
        check Alcotest.bool (id ^ " " ^ key ^ " " ^ kind) true
          (member state "kind" = Some (`String kind));
        check Alcotest.bool (id ^ " scope policy without values") true
          (member state "scope_state" = Option.map (fun value -> `String value) scope_state
           && member state "scopes" = None && member state "client_secret" = None)
      | None -> Alcotest.fail "missing app_state"
    in
    expect "id" (Oauth.declarations_json ~base_path:listing_base ());
    expect "provider"
      (Oauth.attached_tools_json ~base_path:listing_base ~reads_keeper:(Fun.const true)
         ~keeper:"alpha" ())
  in
  check_state "slack" "none";
  let provider = provider_or_fail "slack" in
  (* A legacy installation can contain an app saved before the service
     declared that it only accepts confidential clients. *)
  (match Store.save_app ~identity_dir:(identity_dir listing_base) ~provider
           ~account:Keeper_oauth_account.default
           { Store.App.client_id = "old"; client_secret = None; scopes = [ "files:read" ] } with
   | Ok () -> ()
   | Error message -> Alcotest.fail message);
  check_state ~scope_state:"restricted" "slack" "problem";
  let _ = set listing_base ~client_id:"old" ~client_secret:(Some "fixture") in
  check_state ~scope_state:"restricted" "slack" "on_file";
  let _ = set listing_base ~client_id:"old" ~client_secret:None ~scopes:"" in
  check_state ~scope_state:"published" "slack" "on_file";
  check_state "figma" "none";
  let unreadable_base = base_path () in
  let app_path = Store.app_path ~identity_dir:(identity_dir unreadable_base) ~provider ~account:Keeper_oauth_account.default in
  let masc_dir = Filename.concat unreadable_base ".masc" in
  List.iter (fun path -> Unix.mkdir path 0o700)
    [ masc_dir; Filename.dirname (Filename.dirname app_path); Filename.dirname app_path ];
  Unix.mkdir app_path 0o700;
  check Alcotest.bool "an unreadable store says what failed rather than none" true
    (match
       client_state ~key:"id" "slack" (Oauth.declarations_json ~base_path:unreadable_base ())
     with
     | Some (`Assoc fields) ->
       List.assoc_opt "kind" fields = Some (`String "problem")
       && List.assoc_opt "scope_state" fields = Some (`String "unreadable")
       && (match List.assoc_opt "problem" fields with
           | Some (`String problem) -> String.trim problem <> ""
           | Some _ | None -> false)
     | _ -> false)

let test_one_google_app_answers_for_all_of_them () =
  (* Google's Workspace resources use the same Cloud app per account. *)
  let base_path = base_path () in
  match
    Oauth.set_client ~base_path ~account:Keeper_oauth_account.default ~provider_id:"googlesheets"
      ~client_id:"one-cloud-project" ~client_secret:(Some "s3cret") ~scopes:(Some "")
  with
  | Error message -> Alcotest.failf "set_client failed: %s" message
  | Ok _ ->
    let seen id =
      match Store.load_app ~identity_dir:(identity_dir base_path) ~provider:(provider_or_fail id) ~account:Keeper_oauth_account.default with
      | Ok (Some app) -> Some app.Store.App.client_id
      | Ok None -> None
      | Error message -> Alcotest.failf "reading %s back failed: %s" id message
    in
    List.iter
      (fun id ->
        check
          (Alcotest.option Alcotest.string)
          (id ^ " reads the same app")
          (Some "one-cloud-project") (seen id))
      [ "gmail"; "googledrive"; "googledocs"; "googlesheets"; "googleslides"
      ; "googlecalendar"; "googlecontacts"; "googlechat"; "googletasks" ];
    (* And no further than the group: a provider behind another
       authorization server has nothing on file. *)
    check
      (Alcotest.option Alcotest.string)
      "slack is untouched" None (seen "slack")

let test_google_import_keeps_existing_scopes () =
  let base_path = base_path () and account = Keeper_oauth_account.default in
  let file provider_id client_secret scopes =
    match Oauth.set_client ~base_path ~account ~provider_id ~client_id:"google-web-app"
            ~client_secret:(Some client_secret) ~scopes with
    | Ok result -> result
    | Error message -> Alcotest.fail message
  in
  let scope = "https://www.googleapis.com/auth/tasks.readonly" in
  ignore (file "googletasks" "first" (Some scope));
  let result = file "googledrive" "replacement" None in
  check Alcotest.bool "a secret-only import keeps the group's scope restriction" true
    (member result "scopes" = Some (`List [ `String scope ]));
  let cleared = file "googledrive" "replacement" (Some "") in
  check Alcotest.bool "explicitly clearing scopes restores service defaults" true
    (member cleared "scopes" = Some (`List []))

let test_intercom_apps_are_regional () =
  let base_path = base_path () and account = Keeper_oauth_account.default in
  let us = provider_or_fail "intercom" and eu = provider_or_fail "intercomeu" in
  List.iter (fun (provider : Keeper_oauth_provider.t) ->
    check (Alcotest.list Alcotest.string) "only request MCP access"
      [ "mcp" ] provider.oauth.scopes) [ us; eu ];
  check Alcotest.string "US endpoint" "https://mcp.intercom.com/mcp" us.mcp_url;
  check Alcotest.string "EU endpoint" "https://mcp.eu.intercom.com/mcp" eu.mcp_url;
  (match Oauth.set_client ~base_path ~account ~provider_id:us.id ~client_id:"us-app"
           ~client_secret:None ~scopes:(Some "mcp") with
   | Ok _ -> ()
   | Error message -> Alcotest.fail message);
  match Store.app_for_login ~identity_dir:(identity_dir base_path) ~provider:eu ~account with
  | Ok None -> ()
  | Ok (Some _) -> Alcotest.fail "an EU login picked the US workspace's app"
  | Error message -> Alcotest.fail message

(* A Google app made in personal mode signs in only the Google account that
   made it, so each further account files its own. Filing one must neither
   replace the default account's app nor hide which account has which. *)
let apps_in_rows ~key rows provider_id =
  let apps =
    match rows with
    | `List rows ->
      List.find_map
        (function
          | `Assoc pairs when List.assoc_opt key pairs = Some (`String provider_id) ->
            List.assoc_opt "apps" pairs
          | _ -> None)
        rows
    | _ -> Alcotest.fail "the listing is not a list"
  in
  match apps with
  | Some (`List entries) ->
    List.map
      (function
        | `Assoc pairs ->
          (match List.assoc_opt "account" pairs, List.assoc_opt "app_state" pairs with
           | Some (`String account), Some (`Assoc state) ->
             (match List.assoc_opt "kind" state with
              | Some (`String kind) -> account ^ ":" ^ kind
              | _ -> Alcotest.fail "an app_state without a kind")
           | _ -> Alcotest.fail "an apps entry without account and app_state")
        | _ -> Alcotest.fail "an apps entry is not an object")
      entries
  | _ -> Alcotest.failf "the %s row has no apps list" provider_id

let apps_listed ~base_path provider_id =
  apps_in_rows ~key:"id" (Oauth.declarations_json ~base_path ()) provider_id

let test_an_account_files_its_own_app_beside_the_default () =
  let base_path = base_path () in
  let work =
    match Keeper_oauth_account.of_string "work" with
    | Ok account -> account
    | Error problem -> Alcotest.fail problem
  in
  let file account client_id =
    match
      Oauth.set_client ~base_path ~account ~provider_id:"googledrive" ~client_id
        ~client_secret:(Some "s") ~scopes:(Some "")
    with
    | Ok answer ->
      check (Alcotest.option Alcotest.string) "the answer names the account"
        (Some (Keeper_oauth_account.to_string account))
        (match member answer "account" with Some (`String name) -> Some name | _ -> None)
    | Error message -> Alcotest.failf "set_client failed: %s" message
  in
  file Keeper_oauth_account.default "default-project";
  file work "work-project";
  let read account =
    match
      Store.load_app ~identity_dir:(identity_dir base_path)
        ~provider:(provider_or_fail "gmail") ~account
    with
    | Ok (Some app) -> app.Store.App.client_id
    | Ok None -> "none"
    | Error message -> Alcotest.failf "reading back failed: %s" message
  in
  check Alcotest.string "the default app stays" "default-project"
    (read Keeper_oauth_account.default);
  check Alcotest.string "the work app is its own, for every Google service" "work-project"
    (read work);
  check Alcotest.(list string) "both accounts are listed, default first"
    [ "default:on_file"; "work:on_file" ] (apps_listed ~base_path "googledrive");
  (* A Keeper's service row says the same, so its screen can tell an
     attached account which app it logs in with. *)
  check Alcotest.(list string) "a Keeper's service row lists them too"
    [ "default:on_file"; "work:on_file" ]
    (apps_in_rows ~key:"provider"
       (Oauth.attached_tools_json ~base_path ~reads_keeper:(Fun.const true) ~keeper:"alpha" ())
       "googledrive")

(* The default account is listed even with no app, so a screen can say the
   others have nothing to fall back to; an unreadable app says so. *)
let test_the_apps_list_keeps_default_and_names_a_problem () =
  let base_path = base_path () in
  let work =
    match Keeper_oauth_account.of_string "work" with
    | Ok account -> account
    | Error problem -> Alcotest.fail problem
  in
  check Alcotest.(list string) "nothing filed lists the default as none" [ "default:none" ]
    (apps_listed ~base_path "googledrive");
  (match
     Oauth.set_client ~base_path ~account:work ~provider_id:"googledrive" ~client_id:"work-project"
       ~client_secret:(Some "s") ~scopes:(Some "")
   with
   | Ok _ -> ()
   | Error message -> Alcotest.failf "set_client failed: %s" message);
  check Alcotest.(list string) "a work app alone still lists the default first"
    [ "default:none"; "work:on_file" ] (apps_listed ~base_path "googledrive");
  let path =
    Store.app_path ~identity_dir:(identity_dir base_path) ~provider:(provider_or_fail "googledrive")
      ~account:work
  in
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc "{");
  check Alcotest.(list string) "an unreadable work app is a problem, not none"
    [ "default:none"; "work:problem" ] (apps_listed ~base_path "googledrive")

(* An apps directory that cannot be listed keeps the default account on the
   row and says why the others may be missing, rather than a shorter list. *)
let test_an_unlistable_apps_directory_is_named () =
  let base_path = base_path () in
  let work =
    match Keeper_oauth_account.of_string "work" with
    | Ok account -> account
    | Error problem -> Alcotest.fail problem
  in
  (match
     Oauth.set_client ~base_path ~account:work ~provider_id:"googledrive" ~client_id:"work-project"
       ~client_secret:(Some "s") ~scopes:(Some "")
   with
   | Ok _ -> ()
   | Error message -> Alcotest.failf "set_client failed: %s" message);
  let apps_dir = Filename.concat (identity_dir base_path) "apps" in
  let problem_of rows =
    match rows with
    | `List rows ->
      List.find_map
        (function
          | `Assoc pairs when List.assoc_opt "id" pairs = Some (`String "googledrive") ->
            (match List.assoc_opt "apps_problem" pairs with
             | Some (`String problem) -> Some problem
             | _ -> None)
          | _ -> None)
        rows
    | _ -> Alcotest.fail "the listing is not a list"
  in
  (* A file in its place fails the listing even for root. *)
  Sys.rename apps_dir (apps_dir ^ ".aside");
  Out_channel.with_open_bin apps_dir (fun oc -> Out_channel.output_string oc "");
  let rows = Oauth.declarations_json ~base_path () in
  Sys.remove apps_dir;
  Sys.rename (apps_dir ^ ".aside") apps_dir;
  check Alcotest.bool "the row says the apps could not be listed" true
    (Option.is_some (problem_of rows));
  check Alcotest.(list string) "the default account is still there, its app unreadable too"
    [ "default:problem" ] (apps_in_rows ~key:"id" rows "googledrive");
  check Alcotest.(option string) "a listable directory names no problem" None
    (problem_of (Oauth.declarations_json ~base_path ()))

let test_recorded_scopes_are_what_gets_asked_for () =
  (* An app an operator brought is the authority on what it may be granted.
     Asking for a scope it does not declare is refused, and adding that scope
     means reinstalling an app other people may depend on -- so what they
     recorded here has to be what the authorize call carries. *)
  let base_path = base_path () in
  let payload =
    set ~scopes:"channels:read  chat:write " base_path ~client_secret:(Some "fixture")
  in
  check Alcotest.bool "split and trimmed, blanks dropped" true
    (member payload "scopes"
     = Some (`List [ `String "channels:read"; `String "chat:write" ]));
  match Store.load_app ~identity_dir:(identity_dir base_path) ~provider:(provider_or_fail "slack") ~account:Keeper_oauth_account.default with
  | Ok (Some app) ->
    check
      (Alcotest.list Alcotest.string)
      "and they come back" [ "channels:read"; "chat:write" ]
      app.Store.App.scopes
  | Ok None -> Alcotest.fail "nothing was written"
  | Error message -> Alcotest.failf "reading back failed: %s" message

let test_no_scopes_means_ask_for_what_the_service_publishes () =
  (* Empty is not "ask for nothing" -- it is the absence of an override. *)
  let base_path = base_path () in
  let payload = set base_path ~client_secret:(Some "fixture") in
  check Alcotest.bool "nothing recorded" true
    (member payload "scopes" = Some (`List []))

let test_clearing_an_app_removes_old_secret_and_scopes () =
  (* Clearing is said with blank fields: a blank secret says the app has
     none, and blank scopes ask for what the service publishes. *)
  let base_path = base_path () in
  let _ =
    set ~provider_id:"figma" ~scopes:"channels:read chat:write" base_path
      ~client_secret:(Some "old-secret")
  in
  let _ = set ~provider_id:"figma" ~scopes:"" base_path ~client_secret:(Some "") in
  match Store.load_app ~identity_dir:(identity_dir base_path) ~provider:(provider_or_fail "figma") ~account:Keeper_oauth_account.default with
  | Ok (Some app) ->
    check
      (Alcotest.option Alcotest.string)
      "the old secret is gone" None app.Store.App.client_secret;
    check
      (Alcotest.list Alcotest.string)
      "the old scope override is gone" [] app.Store.App.scopes
  | Ok None -> Alcotest.fail "clearing optional fields removed the client id"
  | Error message -> Alcotest.failf "reading cleared app failed: %s" message

let app_on_file ?(provider_id = "slack") base_path =
  match
    Store.load_app ~identity_dir:(identity_dir base_path) ~provider:(provider_or_fail provider_id)
      ~account:Keeper_oauth_account.default
  with
  | Ok (Some app) -> app
  | Ok None -> Alcotest.fail "nothing is on file"
  | Error message -> Alcotest.failf "reading the app back failed: %s" message

let test_saving_the_same_app_again_keeps_its_secret_and_scopes () =
  (* The secret never comes back out, so a form that edits an app opens with
     the field empty, and the Storage form has no scope field at all. Saving
     the same client id from such a form must not take either away: one
     Google app answers for every Workspace service. *)
  let base_path = base_path () in
  let _ = set ~scopes:"channels:read chat:write" base_path ~client_secret:(Some "s3cret") in
  let payload = set base_path ~client_secret:None in
  check Alcotest.bool "the answer says a secret is on file" true
    (member payload "has_client_secret" = Some (`Bool true));
  let app = app_on_file base_path in
  check
    (Alcotest.option Alcotest.string)
    "the secret stays" (Some "s3cret") app.Store.App.client_secret;
  check
    (Alcotest.list Alcotest.string)
    "the scopes stay" [ "channels:read"; "chat:write" ] app.Store.App.scopes;
  let _ = set ~scopes:"" base_path ~client_secret:None in
  let cleared = app_on_file base_path in
  check (Alcotest.list Alcotest.string) "only explicit empty scopes remove the limit" []
    cleared.Store.App.scopes;
  check (Alcotest.option Alcotest.string) "clearing scopes keeps Slack's secret"
    app.Store.App.client_secret cleared.Store.App.client_secret

let test_incomplete_registration_preserves_existing_app () =
  let base_path = base_path () in
  let account = Keeper_oauth_account.default in
  let provider_id = "slack" in
  let refuse client_id client_secret =
    match Oauth.set_client ~base_path ~provider_id ~account ~client_id ~client_secret
            ~scopes:(Some "chat:write") with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "a confidential app was saved without a secret"
  in
  refuse "new" None;
  (match Store.load_app ~identity_dir:(identity_dir base_path)
           ~provider:(provider_or_fail provider_id) ~account with
   | Ok None -> ()
   | Ok (Some _) -> Alcotest.fail "a partial app was created"
   | Error message -> Alcotest.fail message);
  let _ = set ~scopes:"files:read" base_path ~client_secret:(Some "first") in
  let before = app_on_file base_path in
  List.iter (fun (id, secret) ->
    refuse id secret;
    check Alcotest.bool "client id, secret and scopes are unchanged" true
      (before = app_on_file base_path))
    ["new", None; "new", Some " "; "an-app", Some ""];
  let _ = set ~client_id:"new" base_path ~client_secret:(Some "second") in
  let after = app_on_file base_path in
  check Alcotest.string "replaced by a complete app" "new" after.client_id;
  check Alcotest.bool "new app uses its own secret" true (after.client_secret = Some "second");
  check (Alcotest.list Alcotest.string) "scopes belong to the old app" [] after.scopes

let test_a_new_client_id_starts_from_what_the_save_gives () =
  (* Another app's secret is no use to this one, and each app is the
     authority on the scopes it may be granted. *)
  let base_path = base_path () in
  let _ = set ~provider_id:"figma" ~scopes:"channels:read chat:write" base_path ~client_secret:(Some "s3cret") in
  let _ = set ~provider_id:"figma" ~client_id:"another-app" base_path ~client_secret:None in
  let app = app_on_file ~provider_id:"figma" base_path in
  check Alcotest.string "the new id" "another-app" app.Store.App.client_id;
  check
    (Alcotest.option Alcotest.string)
    "no secret carried over" None app.Store.App.client_secret;
  check (Alcotest.list Alcotest.string) "no scopes carried over" [] app.Store.App.scopes

let test_a_save_that_leaves_something_out_keeps_an_unreadable_app_as_it_is () =
  (* What is left out is kept, and what cannot be read cannot be kept. A save
     that gives both fields says everything the app is, so it is written. *)
  let base_path = base_path () in
  let _ = set ~scopes:"" base_path ~client_secret:(Some "s3cret") in
  let path =
    Store.app_path ~identity_dir:(identity_dir base_path) ~provider:(provider_or_fail "slack")
      ~account:Keeper_oauth_account.default
  in
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc "{");
  List.iter
    (fun (client_secret, scopes) ->
      (match Oauth.set_client ~base_path ~account:Keeper_oauth_account.default
               ~provider_id:"slack" ~client_id:"replacement" ~client_secret ~scopes with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "a partial save replaced an unreadable app");
      check Alcotest.string "the file is as it was" "{"
        (In_channel.with_open_bin path In_channel.input_all))
    [ None, None; Some "new-secret", None; None, Some "" ];
  let _ = set ~client_id:"replacement" ~scopes:"" base_path ~client_secret:(Some "new-secret") in
  let replaced = app_on_file base_path in
  check Alcotest.string "the replacement app" "replacement" replaced.client_id;
  check (Alcotest.list Alcotest.string) "explicitly selected published scopes" [] replaced.scopes;
  check
    (Alcotest.option Alcotest.string)
    "a save that gives both is written" (Some "new-secret")
    replaced.client_secret

(* A provider declared [callback = "loopback"] names 127.0.0.1 on the port the
   server bound, whatever the public base URL says; a provider declared
   [callback = "https"] requires an https:// callback; every other provider
   names the base URL (or the admitted request authority when present). A
   server bound where a browser cannot reach it as 127.0.0.1 gets an error
   rather than a callback that lands nowhere. *)
let test_client_document_uses_the_configured_origin_and_callbacks () =
  let module Settings = Env_config_runtime.Keeper_oauth in
  let module Boot = Config_boot_overrides in
  let configured (type a) (field : a Settings.setting) value run =
    let previous = Boot.get_typed_opt field.store_name in
    Boot.set_typed field.store_name value;
    Fun.protect run ~finally:(fun () ->
      match previous with
      | None -> Boot.clear field.store_name
      | Some old -> Boot.set_typed field.store_name old)
  in
  let document () =
    match Oauth.client_metadata_json () with
    | Some json -> json
    | None -> Alcotest.fail "public HTTPS origin did not publish the client document"
  in
  let check_unpublished () =
    check Alcotest.bool "no document" true (Oauth.client_metadata_json () = None)
  in
  with_base_url None check_unpublished;
  List.iter (fun origin -> with_base_url (Some origin) check_unpublished)
    [ "http://masc.example.org"; "https://localhost"; "https://127.0.0.1"; "https://[::1]" ];
  with_base_url (Some "https://masc.example.org:443/") @@ fun () ->
  with_env "MASC_HOST" "127.0.0.1" @@ fun () ->
  with_env "MASC_HTTP_PORT" "55137" @@ fun () ->
  configured Settings.cimd_enabled (Boot.Bool false) check_unpublished;
  configured Settings.cimd_path (Boot.String "/oauth/public.json") @@ fun () ->
  configured Settings.cimd_name (Boot.String "MASC Desktop") @@ fun () ->
  configured Settings.callback_path (Boot.String "/oauth/return") @@ fun () ->
  let open Yojson.Safe.Util in
  let json = document () in
  check Alcotest.string "canonical public ID" "https://masc.example.org/oauth/public.json"
    (member "client_id" json |> to_string);
  check Alcotest.string "configured client name" "MASC Desktop" (member "client_name" json |> to_string);
  let redirects json = member "redirect_uris" json |> to_list |> List.map to_string in
  let public = [ "https://masc.example.org/oauth/return"; "https://masc.example.org:443/oauth/return" ] in
  check (Alcotest.list Alcotest.string) "callback addresses follow the listener"
    (public @ [ "http://127.0.0.1:55137/oauth/return"; "http://localhost:55137/oauth/return" ])
    (redirects json);
  configured Settings.cimd_loopback (Boot.Bool false) @@ fun () ->
  check (Alcotest.list Alcotest.string) "loopback omitted by policy" public (redirects (document ()))
;;

let test_slack_guide_scope_example () =
  let base_path = base_path () in
  let example =
    let open Yojson.Safe.Util in
    Oauth.declarations_json ~base_path ()
    |> to_list
    |> List.find (fun p -> member "id" p = `String "slack")
    |> member "client_setup"
    |> member "steps"
    |> to_list
    |> List.find_map (fun step ->
           if member "field" step = `String "OAuth Scopes"
           then Some (member "value" step)
           else None)
  in
  match example with
  | Some (`String scopes) ->
    let _ = set ~scopes base_path ~client_secret:(Some "example") in
    let app = app_on_file base_path in
    check (Alcotest.list Alcotest.string)
      "the copyable example stores just public channel, file and people reads"
      [ "channels:history"; "files:read"; "search:read.files"; "search:read.public";
        "search:read.users"; "users:read" ]
      (List.sort String.compare app.Store.App.scopes)
  | _ -> Alcotest.fail "no copyable scope example in the Slack app guide"
;;

let test_each_provider_names_the_callback_it_accepts () =
  let canva = provider_or_fail "canva"
  and linear = provider_or_fail "linear"
  and slack = provider_or_fail "slack"
  and calendly = provider_or_fail "calendly" in
  let loopback = "http://127.0.0.1:55137/api/v1/keepers/oauth/callback" in
  let public = "https://masc.example.org/api/v1/keepers/oauth/callback" in
  with_base_url (Some "https://masc.example.org") (fun () ->
    with_env "MASC_HTTP_PORT" "55137" (fun () ->
      check (Alcotest.result Alcotest.string Alcotest.pass) "the public base URL for linear"
        (Ok public)
        (Oauth.redirect_uri_for linear);
      check (Alcotest.result Alcotest.string Alcotest.pass) "the https base URL for slack"
        (Ok public)
        (Oauth.redirect_uri_for slack);
      check (Alcotest.result Alcotest.string Alcotest.pass) "the https base URL for calendly"
        (Ok public)
        (Oauth.redirect_uri_for calendly);
      List.iter
        (fun (host, expected) ->
          with_env "MASC_HOST" host (fun () ->
            check
              (Alcotest.result Alcotest.string Alcotest.pass)
              ("canva with the server bound on " ^ host) expected
              (Oauth.redirect_uri_for canva)))
        [ "0.0.0.0", Ok loopback
        ; "::", Ok loopback
        ; "127.0.0.1", Ok loopback
        ; "::1", Ok "http://[::1]:55137/api/v1/keepers/oauth/callback"
        ; "127.0.0.2", Error ""
        ; "192.168.0.5", Error ""
        ];
      (* The providers listing names the same callback per row. *)
      with_env "MASC_HOST" "127.0.0.1" (fun () ->
        let row id =
          match Oauth.declarations_json ~base_path:(base_path ()) () with
          | `List rows ->
            List.find_map
              (function
                | `Assoc pairs when List.assoc_opt "id" pairs = Some (`String id) -> Some pairs
                | _ -> None)
              rows
          | _ -> Alcotest.fail "the listing is not a list"
        in
        check Alcotest.bool "canva's row names its loopback callback" true
          (Option.bind (row "canva") (List.assoc_opt "callback")
           = Some (`Assoc [ "kind", `String "loopback"; "url", `String loopback ]));
        check Alcotest.bool "slack's row names its https callback" true
          (Option.bind (row "slack") (List.assoc_opt "callback")
           = Some (`Assoc [ "kind", `String "https"; "url", `String public ]));
        check Alcotest.bool "calendly's row names its https callback" true
          (Option.bind (row "calendly") (List.assoc_opt "callback")
           = Some (`Assoc [ "kind", `String "https"; "url", `String public ]));
        check Alcotest.bool "linear's row names none of its own" true
          (Option.bind (row "linear") (List.assoc_opt "callback") = None);
        (* The listing a screen reads before a Keeper is picked also says
           where to make the app, so the first app can be made from it. *)
        let setup_url id =
          match Option.bind (row id) (List.assoc_opt "client_setup") with
          | Some (`Assoc fields) ->
            (match List.assoc_opt "url" fields with
             | Some (`String url) -> Some url
             | Some _ | None -> None)
          | Some _ | None -> None
        in
        check Alcotest.bool "googledrive's row names where to make its app" true
          (match setup_url "googledrive" with
           | Some url -> String.starts_with ~prefix:"https://console.cloud.google.com/" url
           | None -> false);
        (* The callback step names where its value comes from rather than a
           value, so the screen fills in the address it shows beside it. *)
        check Alcotest.bool "googledrive's steps ask for the callback by name" true
          (match Option.bind (row "googledrive") (List.assoc_opt "client_setup") with
           | Some (`Assoc fields) ->
             (match List.assoc_opt "steps" fields with
              | Some (`List steps) ->
                List.exists
                  (function
                    | `Assoc step ->
                      List.assoc_opt "look" step = Some (`String "type_in")
                      && List.assoc_opt "value_from" step = Some (`String "callback_url")
                      && List.assoc_opt "value" step = None
                    | _ -> false)
                  steps
              | Some _ | None -> false)
           | Some _ | None -> false);
        check (Alcotest.option Alcotest.string) "linear's row names no app page" None
          (setup_url "linear");
        check (Alcotest.option Alcotest.string) "Slack app page" (Some "https://api.slack.com/apps")
          (setup_url "slack");
        check (Alcotest.option Alcotest.string) "Asana app page" (Some "https://app.asana.com/0/my-apps")
          (setup_url "asana"))))

let contains_sub ~sub text =
  let sub_len = String.length sub in
  let text_len = String.length text in
  let rec loop i =
    i + sub_len <= text_len
    && (String.equal (String.sub text i sub_len) sub || loop (i + 1))
  in
  loop 0

let test_server_callback_falls_back_to_loopback_zero_config () =
  let linear = provider_or_fail "linear" and slack = provider_or_fail "slack"
  and calendly = provider_or_fail "calendly" in
  let expected = "http://127.0.0.1:55138/api/v1/keepers/oauth/callback" in
  with_base_url None (fun () ->
    without_env "MASC_HOST" (fun () ->
      with_env "MASC_HTTP_PORT" "55138" (fun () ->
        check (Alcotest.result Alcotest.string Alcotest.pass)
          "unset transport.http_base_url and MASC_HOST falls back to local loopback"
          (Ok expected)
          (Oauth.redirect_uri_for linear);
        check Alcotest.bool "https-only provider refuses missing https base URL" true
          (Result.is_error (Oauth.redirect_uri_for calendly));
        check (Alcotest.result Alcotest.string Alcotest.pass) "local fallback for Slack"
          (Ok expected) (Oauth.redirect_uri_for slack);
        check Alcotest.bool "callback_json reports loopback url without problem" true
          (Oauth.callback_json () = `Assoc [ "url", `String expected ]))));
  with_base_url None (fun () ->
    with_env "MASC_HTTP_PORT" "55138" (fun () ->
      List.iter
        (fun host ->
          with_env "MASC_HOST" host (fun () ->
            check (Alcotest.result Alcotest.string Alcotest.pass)
              ("wildcard MASC_HOST=" ^ host ^ " falls back to 127.0.0.1")
              (Ok expected)
              (Oauth.redirect_uri_for linear)))
        [ "0.0.0.0"; "::" ]));
  with_base_url (Some "https://masc.example.org") (fun () ->
    without_env "MASC_HOST" (fun () ->
      check (Alcotest.result Alcotest.string Alcotest.pass)
        "explicit transport.http_base_url takes precedence over loopback fallback"
        (Ok "https://masc.example.org/api/v1/keepers/oauth/callback")
        (Oauth.redirect_uri_for linear)))

let test_request_authority_keeps_local_callbacks_local () =
  let linear = provider_or_fail "linear"
  and canva = provider_or_fail "canva"
  and slack = provider_or_fail "slack"
  and calendly = provider_or_fail "calendly" in
  let local_authority =
    match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:55137 with
    | Ok authority -> authority
    | Error `Malformed -> Alcotest.fail "failed to construct local authority"
  in
  let public_authority =
    match
      Server_request_authority.make_trust_policy
        ~bind_host:"127.0.0.1"
        ~bind_port:55137
        ~https_port:None
        ~explicit_base_url:
          (Some (Result.get_ok (Public_base_url.parse "https://masc.example.org")))
    with
    | Ok policy -> Server_request_authority.projection_context policy
    | Error err ->
      Alcotest.failf "failed to build trust policy: %s"
        (Server_request_authority.trust_policy_error_to_string err)
  in
  let local_cb = "http://127.0.0.1:55137/api/v1/keepers/oauth/callback" in
  let public_cb = "https://masc.example.org/api/v1/keepers/oauth/callback" in
  let row_callback ~request_authority id =
    match Oauth.declarations_json ~request_authority ~base_path:(base_path ()) () with
    | `List rows ->
      List.find_map
        (function
          | `Assoc pairs when List.assoc_opt "id" pairs = Some (`String id) ->
            List.assoc_opt "callback" pairs
          | _ -> None)
        rows
    | _ -> Alcotest.fail "the listing is not a list"
  in
  with_base_url (Some "https://masc.example.org") (fun () ->
    with_env "MASC_HOST" "127.0.0.1" (fun () ->
      with_env "MASC_HTTP_PORT" "55137" (fun () ->
        check (Alcotest.result Alcotest.string Alcotest.pass)
          "local request uses local callback for Server_callback even with transport.http_base_url"
          (Ok local_cb)
          (Oauth.redirect_uri_for ~request_authority:local_authority linear);
        check Alcotest.bool "callback_json follows local request authority" true
          (Oauth.callback_json ~request_authority:local_authority ()
           = `Assoc [ "url", `String local_cb ]);
        check (Alcotest.result Alcotest.string Alcotest.pass)
          "local request keeps loopback callback for Loopback_callback"
          (Ok local_cb)
          (Oauth.redirect_uri_for ~request_authority:local_authority canva);
        check (Alcotest.result Alcotest.string Alcotest.pass)
          "local request uses configured https base URL for slack"
          (Ok public_cb)
          (Oauth.redirect_uri_for ~request_authority:local_authority slack);
        check (Alcotest.result Alcotest.string Alcotest.pass)
          "local request uses configured https base URL for calendly"
          (Ok public_cb)
          (Oauth.redirect_uri_for ~request_authority:local_authority calendly);
        check Alcotest.bool "slack row carries https callback on local request" true
          (row_callback ~request_authority:local_authority "slack"
           = Some (`Assoc [ "kind", `String "https"; "url", `String public_cb ]));
        check Alcotest.bool "linear row inherits top-level local callback" true
          (row_callback ~request_authority:local_authority "linear" = None);
        check (Alcotest.result Alcotest.string Alcotest.pass)
          "public request uses public callback for Server_callback"
          (Ok public_cb)
          (Oauth.redirect_uri_for ~request_authority:public_authority linear);
        check Alcotest.bool "callback_json follows public request authority" true
          (Oauth.callback_json ~request_authority:public_authority ()
           = `Assoc [ "url", `String public_cb ]);
        check (Alcotest.result Alcotest.string Alcotest.pass)
          "public request uses public callback for Slack"
          (Ok public_cb)
          (Oauth.redirect_uri_for ~request_authority:public_authority slack);
        check (Alcotest.result Alcotest.string Alcotest.pass)
          "public request still uses loopback for Loopback_callback"
          (Ok local_cb)
          (Oauth.redirect_uri_for ~request_authority:public_authority canva))));
  with_base_url None (fun () ->
    with_env "MASC_HOST" "127.0.0.1" (fun () ->
      with_env "MASC_HTTP_PORT" "55137" (fun () ->
        check (Alcotest.result Alcotest.string Alcotest.pass)
          "local request succeeds for Server_callback without transport.http_base_url"
          (Ok local_cb)
          (Oauth.redirect_uri_for ~request_authority:local_authority linear);
        check (Alcotest.result Alcotest.string Alcotest.pass) "Slack accepts the local callback"
          (Ok local_cb) (Oauth.redirect_uri_for ~request_authority:local_authority slack);
        check Alcotest.bool "Slack shows the same local callback as the login" true
          (row_callback ~request_authority:local_authority "slack"
           = Some (`Assoc [ "kind", `String "loopback"; "url", `String local_cb ]));
        (match Server_request_authority.of_host_port ~host:"localhost" ~port:55137 with
         | Error `Malformed -> Alcotest.fail "invalid localhost fixture"
         | Ok request_authority ->
           check (Alcotest.result Alcotest.string Alcotest.pass) "preserve Slack's exact local hostname"
             (Ok "http://localhost:55137/api/v1/keepers/oauth/callback")
             (Oauth.redirect_uri_for ~request_authority slack));
        List.iter
          (fun host ->
             match Server_request_authority.of_host_port ~host ~port:55137 with
             | Error `Malformed -> Alcotest.failf "invalid fixture authority %s" host
             | Ok request_authority ->
               check Alcotest.bool "Slack rejects nonlocal HTTP callback" true
                 (Result.is_error (Oauth.redirect_uri_for ~request_authority slack)))
          [ "192.168.0.5"; "localhost.example.org"; "127.0.0.2" ];
        check Alcotest.bool "local http request fails for Https_callback without https base URL" true
          (Result.is_error (Oauth.redirect_uri_for ~request_authority:local_authority calendly));
        (match row_callback ~request_authority:local_authority "calendly" with
         | Some (`Assoc fields) ->
           check Alcotest.bool "calendly row reports kind=https" true
             (List.assoc_opt "kind" fields = Some (`String "https"));
           check Alcotest.bool "calendly row omits url when https is unavailable" true
             (List.assoc_opt "url" fields = None);
           (match List.assoc_opt "problem" fields with
            | Some (`String text) when String.trim text <> "" -> ()
            | Some _ | None -> Alcotest.fail "calendly row missing problem description")
         | Some _ | None -> Alcotest.fail "calendly row missing callback object"))))

let test_callback_completion_page_signals_opener_under_csp () =
  let headers, body =
    Server_keeper_oauth_http.For_testing.render_page
      ~completion:
        { Server_keeper_oauth_http.For_testing.ok = true
        ; keeper = "keeper-\"<1>"
        ; provider = "linear"
        ; auto_close = true
        }
      ~title:"masc"
      ~heading:"Attached"
      ~detail:"3 tools discovered."
      ()
  in
  check (Alcotest.option Alcotest.string) "nonce page cache policy" (Some "no-store, no-transform")
    (List.assoc_opt "cache-control" headers);
  check (Alcotest.option Alcotest.string) "no-referrer header" (Some "no-referrer")
    (List.assoc_opt "referrer-policy" headers);
  let csp =
    match List.assoc_opt "content-security-policy" headers with
    | Some value -> value
    | None -> Alcotest.fail "missing content-security-policy header"
  in
  check Alcotest.bool "CSP enables nonce script-src" true
    (contains_sub ~sub:"script-src 'nonce-" csp);
  check Alcotest.bool "CSP enables nonce style-src" true
    (contains_sub ~sub:"style-src 'nonce-" csp);
  check Alcotest.bool "escaped keeper in data attribute" true
    (contains_sub ~sub:{|data-keeper="keeper-&quot;&lt;1&gt;"|} body);
  check Alcotest.bool "provider in data attribute" true
    (contains_sub ~sub:{|data-provider="linear"|} body);
  check Alcotest.bool "auto_close=true enables auto-close" true
    (contains_sub ~sub:{|data-auto-close="true"|} body
     && contains_sub ~sub:{|el.getAttribute("data-auto-close")==="true"|} body);
  check Alcotest.bool "same-origin postMessage completion signal" true
    (contains_sub ~sub:{|masc:oauth-complete|} body
     && contains_sub ~sub:{|window.opener.postMessage(payload,window.location.origin)|} body);
  check Alcotest.bool "auto-closes popup window when gated" true
    (contains_sub ~sub:{|window.close()|} body);
  let _warn_headers, warn_body =
    Server_keeper_oauth_http.For_testing.render_page
      ~completion:
        { Server_keeper_oauth_http.For_testing.ok = true
        ; keeper = "keeper-1"
        ; provider = "linear"
        ; auto_close = false
        }
      ~title:"masc"
      ~heading:"Attached with warning"
      ~detail:"Token expires without renewal."
      ()
  in
  check Alcotest.bool "warning/discovery-failure disables auto-close while still signaling opener"
    true
    (contains_sub ~sub:{|data-auto-close="false"|} warn_body
     && contains_sub ~sub:{|masc:oauth-complete|} warn_body);
  let err_headers, err_body =
    Server_keeper_oauth_http.For_testing.render_page
      ~title:"masc"
      ~heading:"Refused"
      ~detail:"access_denied"
      ()
  in
  let err_csp =
    match List.assoc_opt "content-security-policy" err_headers with
    | Some value -> value
    | None -> Alcotest.fail "missing error CSP header"
  in
  check Alcotest.bool "error page omits script-src" false
    (contains_sub ~sub:"script-src" err_csp);
  check Alcotest.bool "error page emits no script element" false
    (contains_sub ~sub:"<script" err_body)

(* The add list groups by what this answer says of a service nobody has
   connected yet. *)
let test_an_offered_service_names_its_category () =
  let category id =
    match
      Oauth.attached_tools_json ~base_path:(base_path ()) ~reads_keeper:(Fun.const true)
        ~keeper:"alpha" ()
    with
    | `List rows ->
      (match List.find_opt (fun row -> member row "provider" = Some (`String id)) rows with
       | Some row ->
         check Alcotest.bool (id ^ " is not connected") true
           (member row "attached" = Some (`Bool false));
         member row "category"
       | None -> Alcotest.failf "%s missing from attached_tools_json" id)
    | _ -> Alcotest.fail "attached_tools_json is not a list"
  in
  check Alcotest.bool "stripe" true (category "stripe" = Some (`String "payments"));
  check Alcotest.bool "linear" true (category "linear" = Some (`String "planning"))

let test_listings_expose_client_group () =
  let base_path = base_path () in
  let find_row key id = function
    | `List rows ->
      List.find_opt (fun row -> member row key = Some (`String id)) rows
    | _ -> None
  in
  let decls = Oauth.declarations_json ~base_path () in
  let attached =
    Oauth.attached_tools_json ~base_path ~reads_keeper:(Fun.const true) ~keeper:"alpha" ()
  in
  List.iter
    (fun id ->
      (match find_row "id" id decls with
       | Some row ->
         check (Alcotest.option Alcotest.string) (id ^ " declaration client_group")
           (Some "google")
           (match member row "client_group" with Some (`String s) -> Some s | _ -> None)
       | None -> Alcotest.failf "%s missing from declarations_json" id);
      match find_row "provider" id attached with
      | Some row ->
        check (Alcotest.option Alcotest.string) (id ^ " attached_tools client_group")
          (Some "google")
          (match member row "client_group" with Some (`String s) -> Some s | _ -> None)
      | None -> Alcotest.failf "%s missing from attached_tools_json" id)
    [ "googledrive"; "googledocs"; "googlesheets"; "googleslides"
    ; "gmail"; "googlecalendar"; "googlecontacts"; "googlechat"; "googletasks" ]

let test_github_account_request () =
  let decode fields = Oauth.login_options_in_body
    (`Assoc ["oauth", `Assoc ["github_login", `Assoc fields]]) in
  let fields = ["login", `String "reader"; "hostname", `String "git.example"] in
  (match decode fields with
   | Ok (None, Some account) ->
     Alcotest.(check string) "expected host" "git.example" account.host;
     Alcotest.(check string) "expected login" "reader" account.login
   | Ok _ | Error _ -> Alcotest.fail "expected a bound GitHub account");
  List.iter (fun malformed ->
    Alcotest.(check bool) "never drop a malformed constraint" true
      (Result.is_error (decode malformed)))
    [ []; ["hostname", `String "git.example"]; ("login", `String "other") :: fields;
      ["login", `String ""; "hostname", `String "git.example"] ]
;;

let () =
  Alcotest.run "server_keeper_oauth_client"
    [ ( "recording an operator's own app",
        [ Alcotest.test_case "GitHub attachment preserves a checked account" `Quick
            test_github_account_request;
          Alcotest.test_case "the secret never comes back" `Quick
            test_the_secret_never_comes_back;
          Alcotest.test_case "what was set is what start would use" `Quick
            test_what_was_set_is_what_start_would_use;
          Alcotest.test_case "an app without a secret is allowed" `Quick
            test_an_app_without_a_secret_is_allowed;
          Alcotest.test_case "a blank secret is the same as none" `Quick
            test_a_blank_secret_is_the_same_as_none;
          Alcotest.test_case "a blank client id is refused" `Quick
            test_a_blank_client_id_is_refused;
          Alcotest.test_case "an undeclared provider is refused" `Quick
            test_an_undeclared_provider_is_refused;
          Alcotest.test_case "the listing says whether an app is on file"
            `Quick test_the_listing_says_whether_an_app_is_on_file;
          Alcotest.test_case "one Google app answers for all of them" `Quick
            test_one_google_app_answers_for_all_of_them;
          Alcotest.test_case "Google JSON imports preserve restrictions on the same app" `Quick
            test_google_import_keeps_existing_scopes;
          Alcotest.test_case "Intercom regional login isolation" `Quick
            test_intercom_apps_are_regional;
          Alcotest.test_case "an account files its own app beside the default" `Quick
            test_an_account_files_its_own_app_beside_the_default;
          Alcotest.test_case "the apps list keeps default and names a problem" `Quick
            test_the_apps_list_keeps_default_and_names_a_problem;
          Alcotest.test_case "an unlistable apps directory is named" `Quick
            test_an_unlistable_apps_directory_is_named;
          Alcotest.test_case "recorded scopes are what gets asked for" `Quick
            test_recorded_scopes_are_what_gets_asked_for;
          Alcotest.test_case "no scopes means what the service publishes"
            `Quick test_no_scopes_means_ask_for_what_the_service_publishes;
          Alcotest.test_case "clearing removes old secret and scopes" `Quick
            test_clearing_an_app_removes_old_secret_and_scopes;
          Alcotest.test_case "saving the same app again keeps its secret and scopes" `Quick
            test_saving_the_same_app_again_keeps_its_secret_and_scopes;
          Alcotest.test_case "an incomplete Slack registration preserves the previous app" `Quick
            test_incomplete_registration_preserves_existing_app;
          Alcotest.test_case "a new client id starts from what the save gives" `Quick
            test_a_new_client_id_starts_from_what_the_save_gives;
          Alcotest.test_case "a partial save keeps an unreadable app as it is" `Quick
            test_a_save_that_leaves_something_out_keeps_an_unreadable_app_as_it_is;
          Alcotest.test_case "the public client document follows workspace settings" `Quick
            test_client_document_uses_the_configured_origin_and_callbacks;
          Alcotest.test_case "each provider names the callback it accepts" `Quick
            test_each_provider_names_the_callback_it_accepts;
          Alcotest.test_case "the Slack app guide saves a limited set of user scopes" `Quick
            test_slack_guide_scope_example;
          Alcotest.test_case "zero-config local loopback fallback for server_callback providers"
            `Quick test_server_callback_falls_back_to_loopback_zero_config;
          Alcotest.test_case "request authority keeps local callbacks local and respects https-only providers"
            `Quick test_request_authority_keeps_local_callbacks_local;
          Alcotest.test_case "callback completion HTML emits CSP-safe opener signal and close"
            `Quick test_callback_completion_page_signals_opener_under_csp;
          Alcotest.test_case "an offered service names its category"
            `Quick test_an_offered_service_names_its_category;
          Alcotest.test_case "listings expose client_group for Google Workspace services"
            `Quick test_listings_expose_client_group;
        ] );
    ]

(** One Keeper holding several accounts of one service.

    An account is a name the operator gives a login: [default] is the one
    every login was before, [work] or [home] another. Each account keeps its
    own refresh token, access token, expiry, client record and tool catalog,
    so a second login never lands on the first one's places. This suite
    writes two accounts side by side and reads each back, retires one and
    checks the other is still current, and lists what a Keeper holds. *)

open Alcotest

module Account = Keeper_oauth_account
module Provider = Keeper_oauth_provider
module Pending = Keeper_oauth_pending
module Store = Keeper_oauth_client_store
module Identity_tools = Masc.Keeper_identity_tools
module Projection = Masc.Keeper_secret_projection

let check = Alcotest.check
let keeper = "account-fixture"

let account_or_fail name =
  match Account.of_string name with
  | Ok account -> account
  | Error problem -> Alcotest.failf "%S is not an account name: %s" name problem
;;

let work = lazy (account_or_fail "work")

let with_base_path f =
  let base_path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-accounts-%d-%d" (Unix.getpid ()) (Random.int 1_000_000))
  in
  Unix.mkdir base_path 0o700;
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      Eio_main.run
      @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      f base_path)
;;

let provider_or_fail id =
  match Keeper_oauth_declarations.find id with
  | Some (Keeper_oauth_declarations.Declared provider) -> provider
  | Some (Keeper_oauth_declarations.Unreadable { problem; _ }) ->
    Alcotest.failf "the %s declaration does not read: %s" id problem
  | None -> Alcotest.failf "no provider is declared as %s" id
;;

(* ---- names ---- *)

let test_account_names () =
  List.iter
    (fun name ->
      check bool (Printf.sprintf "%S is a name" name) true
        (Result.is_ok (Account.of_string name)))
    [ "default"; "work"; "home-2"; "0"; String.make 24 'a' ];
  List.iter
    (fun name ->
      check bool (Printf.sprintf "%S is refused" name) true
        (Result.is_error (Account.of_string name)))
    [ ""; "Work"; "-work"; "work_2"; "work.2"; "../work"; "a/b"; " work";
      String.make 25 'a' ]
;;

(* The default account keeps the declared places, so a Keeper attached before
   there were accounts keeps working; every other account derives its own. *)
let test_places_follow_the_account () =
  let provider = provider_or_fail "slack" in
  let declared = Provider.places provider ~account:Account.default in
  check string "the default token is the declared env"
    provider.Provider.access_token_env declared.Provider.token_env;
  check string "the default refresh file is the declared file"
    provider.Provider.refresh_token_file declared.Provider.refresh_file;
  let other = Provider.places provider ~account:(account_or_fail "home-2") in
  check string "another account's token env carries its name"
    (provider.Provider.access_token_env ^ "__HOME_2") other.Provider.token_env;
  check string "and so does its expiry env"
    (provider.Provider.expires_at_env ^ "__HOME_2") other.Provider.expiry_env;
  check string "its refresh file sits beside the declared one"
    (provider.Provider.refresh_token_file ^ ".home-2") other.Provider.refresh_file
;;

(* Over every declaration masc ships -- declarations come only from the
   binary -- no two (provider, account) pairs can share an env name or a
   file, for any account name. Another account's name is the declared one,
   then [__] (env) or [.] (file), then the account; so two pairs meet only
   if one declared name is another's plus that separator plus more, or two
   declared names are equal. Neither may happen. *)
let test_no_two_accounts_share_a_place () =
  let declared =
    Keeper_oauth_declarations.all ()
    |> List.filter_map (function
         | Keeper_oauth_declarations.Unreadable _ -> None
         | Keeper_oauth_declarations.Declared provider -> Some provider)
  in
  let envs =
    List.concat_map
      (fun provider -> [ provider.Provider.access_token_env; provider.Provider.expires_at_env ])
      declared
  in
  let files = List.map (fun provider -> provider.Provider.refresh_token_file) declared in
  let meets ~separator names =
    List.concat_map
      (fun name ->
        List.filter_map
          (fun other ->
            if String.starts_with ~prefix:(name ^ separator) other
            then Some (other ^ " extends " ^ name)
            else None)
          names)
      names
  in
  let duplicates names =
    let rec walk = function
      | first :: (second :: _ as rest) ->
        if String.equal first second then first :: walk rest else walk rest
      | [ _ ] | [] -> []
    in
    walk (List.sort String.compare names)
  in
  check bool "the shipped declarations are read" true (List.length declared > 1);
  check (list string) "no two declared env names are equal" [] (duplicates envs);
  check (list string) "no two declared files are equal" [] (duplicates files);
  check (list string) "no declared env name extends another with __" []
    (meets ~separator:"__" envs);
  check (list string) "no declared file extends another with ." []
    (meets ~separator:"." files)
;;

(* gh holds one login per host, so a second GitHub account would have
   nowhere of its own: the start refuses it rather than attaching the
   default login under another name. *)
let test_a_gh_service_takes_only_the_default_account () =
  let github = provider_or_fail "github" in
  let slack = provider_or_fail "slack" in
  let work = Lazy.force work in
  check bool "github takes the default account" true
    (Result.is_ok (Provider.accepts_account github Account.default));
  check bool "github refuses another" true
    (Result.is_error (Provider.accepts_account github work));
  check bool "an OAuth service takes another" true
    (Result.is_ok (Provider.accepts_account slack work));
  (* A screen offers to add an account from the same answer. *)
  check bool "github keeps one account" false (Provider.takes_several_accounts github);
  check bool "an OAuth service keeps several apart" true (Provider.takes_several_accounts slack)
;;

(* ---- credentials ---- *)

let registered client_id =
  { Store.Registered.client_id; client_secret = None; secret_expires_at = None }
;;

let finished ~provider ~account ~tag =
  { Keeper_oauth_session.keeper
  ; provider_id = provider.Provider.id
  ; account
  ; issuer = "https://auth.example.com"
  ; access_token = tag ^ "-access"
  ; expiry =
      Keeper_oauth_session.Renewable
        { expires_at = Some 100.; refresh_token = tag ^ "-refresh" }
  ; client = Store.Registered (registered (tag ^ "-client"))
  ; others = []
  }
;;

let write_login ~base_path ~provider ~account ~tag =
  let finished = finished ~provider ~account ~tag in
  List.iter
    (fun stage ->
      match Server_keeper_oauth.write_finished_credential ~base_path ~provider ~finished stage with
      | Ok () -> ()
      | Error message -> Alcotest.failf "writing %s's login failed: %s" tag message)
    [ Pending.Refresh_token; Pending.Client; Pending.Access_token; Pending.Expiry ]
;;

let env_value ~base_path name =
  match Projection.local_env_for_keeper ~host_env:[||] ~base_path ~keeper_name:keeper () with
  | Error problem -> Alcotest.failf "reading the env failed: %s" problem
  | Ok None -> None
  | Ok (Some entries) ->
    let prefix = name ^ "=" in
    Array.to_list entries
    |> List.find_map (fun entry ->
         if String.starts_with ~prefix entry
         then
           Some
             (String.sub entry (String.length prefix)
                (String.length entry - String.length prefix))
         else None)
;;

let refresh_on_file ~base_path ~provider ~account =
  match
    Projection.read_file_entry ~base_path ~keeper_name:keeper
      ~scope:Projection.Keeper_secret
      ~container_path:(Provider.places provider ~account).Provider.refresh_file
  with
  | Ok value -> value
  | Error problem -> Alcotest.failf "reading the refresh token failed: %s" problem
;;

let client_on_file ~base_path ~provider ~account =
  Store.load_binding
    ~path:
      (Identity_tools.client_binding_path ~base_path ~keeper_name:keeper
         ~provider_id:provider.Provider.id ~account)
;;

let test_two_logins_keep_their_own_credentials () =
  with_base_path
  @@ fun base_path ->
  let provider = provider_or_fail "slack" in
  let work = Lazy.force work in
  write_login ~base_path ~provider ~account:Account.default ~tag:"first";
  write_login ~base_path ~provider ~account:work ~tag:"second";
  let token account = env_value ~base_path (Provider.places provider ~account).Provider.token_env in
  check (option string) "the default account keeps its access token"
    (Some "first-access") (token Account.default);
  check (option string) "the work account has its own" (Some "second-access") (token work);
  check (option string) "the default refresh token is untouched" (Some "first-refresh")
    (refresh_on_file ~base_path ~provider ~account:Account.default);
  check (option string) "the work refresh token is beside it" (Some "second-refresh")
    (refresh_on_file ~base_path ~provider ~account:work);
  check bool "each account records the client that redeemed its code" true
    (client_on_file ~base_path ~provider ~account:Account.default
     = Ok (Some (Store.Bound_to_registered (registered "first-client")))
     && client_on_file ~base_path ~provider ~account:work
        = Ok (Some (Store.Bound_to_registered (registered "second-client"))))
;;

(* A login writes three places in order and stops at the first refusal, so
   a refused env name would leave a refresh token with no access token. The
   names are valid by construction -- an account name is [a-z0-9-], which
   maps onto the projection's [A-Za-z0-9_] -- and this writes each place of
   every shipped declaration under the longest name to show it. *)
let test_every_declaration_takes_the_longest_name () =
  with_base_path
  @@ fun base_path ->
  let account = account_or_fail "a-0123456789-01234567890" in
  let scope = Projection.Keeper_secret in
  Keeper_oauth_declarations.all ()
  |> List.iter (function
       | Keeper_oauth_declarations.Unreadable _ -> ()
       | Keeper_oauth_declarations.Declared provider ->
         let places = Provider.places provider ~account in
         let refused what = function
           | Ok () -> ()
           | Error problem ->
             Alcotest.failf "%s refuses %s: %s" provider.Provider.id what problem
         in
         refused places.Provider.token_env
           (Projection.set_env_entry ~base_path ~keeper_name:keeper ~scope
              ~name:places.Provider.token_env ~value:"v");
         refused places.Provider.expiry_env
           (Projection.set_env_entry ~base_path ~keeper_name:keeper ~scope
              ~name:places.Provider.expiry_env ~value:"1");
         refused places.Provider.refresh_file
           (Projection.set_file_entry ~base_path ~keeper_name:keeper ~scope
              ~container_path:places.Provider.refresh_file ~value:"v"))
;;

(* ---- pending scopes ---- *)

(* Retiring is how disconnect stops a login in flight from writing after the
   delete. It reaches the account it names and no other: the other
   account's captured attachment stays current. *)
let test_retiring_one_account_leaves_the_other_current () =
  let pending = Pending.create ~base_path:"/accounts-fixture" () in
  let work = Lazy.force work in
  let capture account =
    Pending.capture_attachment pending ~keeper ~provider_id:"slack" ~account
  in
  let first = capture Account.default in
  let second = capture work in
  (match
     Pending.retire_scope pending ~keeper ~provider_id:"slack" ~account:work
       ~local_delete:(fun () -> Ok ())
   with
   | Ok () -> ()
   | Error problem -> Alcotest.failf "retiring failed: %s" problem);
  check bool "the default account's attachment is still current" true
    (Pending.attachment_current first);
  check bool "the work account's is not" false (Pending.attachment_current second)
;;

(* ---- listing ---- *)

let save_catalog ?(tools = []) ~base_path ~keeper_name ~provider ~account () =
  let attachment =
    Pending.capture_attachment (Pending.for_base_path base_path) ~keeper:keeper_name
      ~provider_id:provider.Provider.id ~account
  in
  match Pending.begin_catalog attachment with
  | None -> Alcotest.fail "the catalog publication was superseded"
  | Some publication ->
    (match
       Identity_tools.save ~publication
         { Identity_tools.provider_id = provider.Provider.id
         ; provider_label = provider.Provider.label
         ; discovered_at = 0.
         ; tools
         }
     with
     | Pending.Published () -> ()
     | Pending.Publication_superseded -> Alcotest.fail "the catalog was superseded"
     | Pending.Publication_failed problem -> Alcotest.failf "saving failed: %s" problem)
;;

let test_listing_names_every_account () =
  with_base_path
  @@ fun base_path ->
  let provider = provider_or_fail "slack" in
  let work = Lazy.force work in
  let accounts keeper_name =
    match
      Identity_tools.attached_accounts ~base_path ~keeper_name
        ~provider_id:provider.Provider.id
    with
    | Ok accounts -> List.map Account.to_string accounts
    | Error problem -> Alcotest.failf "listing the accounts failed: %s" problem
  in
  save_catalog ~base_path ~keeper_name:keeper ~provider ~account:Account.default ();
  save_catalog ~base_path ~keeper_name:keeper ~provider ~account:work ();
  check (list string) "default first, then the others" [ "default"; "work" ] (accounts keeper);
  let only_work = "account-fixture-only-work" in
  save_catalog ~base_path ~keeper_name:only_work ~provider ~account:work ();
  check (list string) "a Keeper attached under another name only" [ "work" ]
    (accounts only_work);
  check (result (list string) string) "has the service among its attachments"
    (Ok [ provider.Provider.id ])
    (Identity_tools.attached_provider_ids ~base_path ~keeper_name:only_work);
  let holders () = Identity_tools.keepers_with ~base_path ~excluding:keeper in
  let before = holders () in
  let other = "account-fixture-also" in
  let figma = provider_or_fail "figma" in
  save_catalog ~base_path ~keeper_name:other ~provider ~account:Account.default ();
  save_catalog ~base_path ~keeper_name:other ~provider ~account:work ();
  save_catalog ~base_path ~keeper_name:only_work ~provider:figma ~account:work ();
  let after = holders () in
  check (list string) "the previous listing saw only a named account"
    [only_work] (before ~provider_id:provider.id);
  check (list string) "a different service cannot enter the previous listing"
    [] (before ~provider_id:figma.id);
  check (list string) "the next listing names the other Keepers once each, sorted"
    [other; only_work] (after ~provider_id:provider.id);
  check (list string) "only one also holds Figma" [only_work] (after ~provider_id:figma.id);
  Sys.remove
    (Identity_tools.catalog_path ~base_path ~keeper_name:only_work ~provider_id:figma.id ~account:work);
  check (list string) "a new request observes a detach" [] (holders () ~provider_id:figma.id);
  (* A directory masc did not write, under a name an account cannot have,
     holding a file that would be a catalog if the name were an account. *)
  let stray =
    Filename.concat
      (Filename.dirname
         (Identity_tools.catalog_path ~base_path ~keeper_name:keeper
            ~provider_id:provider.Provider.id ~account:Account.default))
      "Not_An_Account"
  in
  Unix.mkdir stray 0o700;
  Out_channel.with_open_bin
    (Filename.concat stray (provider.Provider.id ^ ".json"))
    (fun channel -> Out_channel.output_string channel "{}");
  check (list string) "a directory that is not an account name is not listed"
    [ "default"; "work" ] (accounts keeper)
;;

(* The service row a screen draws its account chips from: each account with
   its tool count, and one whose catalog does not read with why. *)
let test_the_service_row_has_each_account () =
  with_base_path
  @@ fun base_path ->
  let provider = provider_or_fail "slack" in
  let work = Lazy.force work in
  let tool name =
    { Mcp_client.name; output = Mcp_output_contract.empty; description = ""; input_schema = `Assoc []; read_only = None }
  in
  save_catalog ~base_path ~keeper_name:keeper ~provider ~account:Account.default ();
  save_catalog ~tools:[ tool "search"; tool "post" ] ~base_path ~keeper_name:keeper ~provider
    ~account:work ();
  let home = account_or_fail "home" in
  let broken =
    Identity_tools.catalog_path ~base_path ~keeper_name:keeper ~provider_id:provider.Provider.id
      ~account:home
  in
  Unix.mkdir (Filename.dirname broken) 0o700;
  Out_channel.with_open_bin broken (fun channel -> Out_channel.output_string channel "{ not");
  let row () =
    match
      Server_keeper_oauth.attached_tools_json ~base_path ~reads_keeper:(Fun.const true) ~keeper ()
    with
    | `List rows ->
      (match
         List.find_opt
           (fun row ->
             Yojson.Safe.Util.member "provider" row = `String provider.Provider.id)
           rows
       with
       | Some row -> row
       | None -> Alcotest.fail "no row for the service")
    | _ -> Alcotest.fail "the listing is not a list"
  in
  let accounts row =
    match Yojson.Safe.Util.member "accounts" row with
    | `List accounts ->
      List.map
        (fun account ->
          let open Yojson.Safe.Util in
          let name = to_string (member "account" account) in
          match member "tool_count" account, member "problem" account with
          | `Int count, `Null -> Printf.sprintf "%s:%d" name count
          | `Null, `String _ -> name ^ ":problem"
          | _ -> name ^ ":?")
        accounts
    | _ -> Alcotest.fail "the row has no accounts"
  in
  check (list string) "default first, then by name, each with its tools or its problem"
    [ "default:0"; "home:problem"; "work:2" ] (accounts (row ()));
  Keeper_oauth_pending.note_login_ended ~at:1_798_110_180.
    (Keeper_oauth_pending.capture_attachment (Keeper_oauth_pending.for_base_path base_path) ~keeper
       ~provider_id:provider.Provider.id ~account:(account_or_fail "work"));
  check (list string) "the account whose login ended says since when, and no other"
    [ "default:null"; "home:null"; "work:1798110180." ]
    (match Yojson.Safe.Util.member "accounts" (row ()) with
     | `List accounts ->
       List.map
         (fun account ->
           let open Yojson.Safe.Util in
           to_string (member "account" account)
           ^ ":"
           ^
           match member "login_ended_at" account with
           | `Float at -> string_of_float at
           | `Null -> "null"
           | _ -> "?")
         accounts
     | _ -> Alcotest.fail "the row has no accounts");
  check bool "the row says the service keeps several accounts apart" true
    (Yojson.Safe.Util.member "several_accounts" (row ()) = `Bool true);
  (* The default account's catalog breaks: the row is a problem row, and the
     other accounts are still on it to be seen and detached. *)
  Out_channel.with_open_bin
    (Identity_tools.catalog_path ~base_path ~keeper_name:keeper ~provider_id:provider.Provider.id
       ~account:Account.default)
    (fun channel -> Out_channel.output_string channel "{ not");
  let broken_row = row () in
  check bool "the row says what is wrong" true
    (Yojson.Safe.Util.member "problem" broken_row <> `Null);
  check (list string) "and still lists every account"
    [ "default:problem"; "home:problem"; "work:2" ] (accounts broken_row);
  check bool "and still says which app each account logs in with" true
    (match Yojson.Safe.Util.member "apps" broken_row with `List (_ :: _) -> true | _ -> false);
  (* The switch is the service's: off drops every account's tools, so each
     row held under any account says where it stands. *)
  (match
     Masc.Keeper_identity_switch.set (Masc.Workspace.default_config base_path) ~actor:"test"
       ~keeper_name:keeper ~provider_id:provider.Provider.id ~enabled:false
   with
   | Ok () -> ()
   | Error problem -> Alcotest.fail problem);
  let enabled row = Yojson.Safe.Util.member "enabled" row in
  check bool "a row whose default catalog breaks says off" true (enabled (row ()) = `Bool false);
  Sys.remove
    (Identity_tools.catalog_path ~base_path ~keeper_name:keeper ~provider_id:provider.Provider.id
       ~account:Account.default);
  let held_elsewhere = row () in
  check bool "a row held only under other accounts says off" true
    (enabled held_elsewhere = `Bool false);
  check bool "and is not attached under default" true
    (Yojson.Safe.Util.member "attached" held_elsewhere = `Bool false);
  (* A service held under no account has no switch to show. *)
  List.iter
    (fun name ->
      Sys.remove
        (Identity_tools.catalog_path ~base_path ~keeper_name:keeper
           ~provider_id:provider.Provider.id ~account:(account_or_fail name)))
    [ "home"; "work" ];
  check bool "a row held under no account says nothing of the switch" true
    (enabled (row ()) = `Null)
;;

let () =
  Alcotest.run "keeper_oauth_accounts"
    [ ( "names and places",
        [ Alcotest.test_case "account names" `Quick test_account_names;
          Alcotest.test_case "places follow the account" `Quick test_places_follow_the_account;
          Alcotest.test_case "no two accounts share a place" `Quick
            test_no_two_accounts_share_a_place;
          Alcotest.test_case "a gh service takes only the default account" `Quick
            test_a_gh_service_takes_only_the_default_account
        ] );
      ( "credentials",
        [ Alcotest.test_case "two logins keep their own credentials" `Quick
            test_two_logins_keep_their_own_credentials;
          Alcotest.test_case "every declaration takes the longest name" `Quick
            test_every_declaration_takes_the_longest_name
        ] );
      ( "pending scopes",
        [ Alcotest.test_case "retiring one account leaves the other current" `Quick
            test_retiring_one_account_leaves_the_other_current
        ] );
      ( "listing",
        [ Alcotest.test_case "listing names every account" `Quick
            test_listing_names_every_account;
          Alcotest.test_case "the service row has each account" `Quick
            test_the_service_row_has_each_account
        ] )
    ]
;;

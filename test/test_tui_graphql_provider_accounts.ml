(** TUI GraphQL [Query.providerAccounts] contract test.

    Runs the query generated from
    [lib/masc_tui/protocol/provider_accounts_graphql/provider_accounts_graphql.atd]
    against the live [Masc_test_graphql.handle_query] and decodes the server's
    answer through
    [Masc_tui_protocol.Wire_account.decode_provider_accounts_snapshot]. A field
    the ATD selects that the schema does not have fails the first case. An enum
    value one side renames or adds fails the second: it reads every value of
    the three enums out of the schema's own SDL and decodes one row for each. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Wire_account = Masc_tui_protocol.Wire_account
module Accounts_query = Masc_tui_protocol.Provider_accounts_graphql_query

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_provider_accounts_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with _ -> ()

(* A zone with an admitted Worker, whose membership [Query.providerAccounts]
   needs to find the person's runtime root. *)
let with_person f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
          let config = Workspace_utils.default_config base_path in
          ignore (Workspace.init config ~agent_name:None);
          f ~config fx))

let test_query_fits_get_budget () =
  Alcotest.(check bool)
    "auth_provider_accounts_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query="
       Wire_account.auth_provider_accounts_path);
  Alcotest.(check bool)
    "auth_provider_accounts_path well under the 7500-char GET limit" true
    (String.length Wire_account.auth_provider_accounts_path < 7500);
  Alcotest.(check string)
    "operation_name" "TuiProviderAccountsQuery" Accounts_query.operation_name

(* The server accepts the generated query and its answer decodes: a person who
   linked no provider account reads two empty lists, not an error. *)
let test_live_roundtrip_via_atdgen () =
  with_person @@ fun ~config fx ->
  let caller =
    { (Masc_test_deps.operator_caller ()) with
      Masc.Auth_gate.principal = Authz_types.Principal.Human fx.worker_user_id
    ; role = Masc_domain.Worker
    }
  in
  let resp =
    Masc_test_graphql.handle_query ~config ~caller
      ~authz_state:(Authz_zone.snapshot fx.zone).Authz_zone.state
      ~allow_mutations:false ~query:Accounts_query.compact_query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  match
    Wire_account.decode_provider_accounts_snapshot
      (Yojson.Safe.from_string resp.body)
  with
  | Ok { provider_accounts = []; runtimes = [] } -> ()
  | Ok snap ->
      Alcotest.failf "expected no account and no runtime, got %d and %d"
        (List.length snap.provider_accounts)
        (List.length snap.runtimes)
  | Error msg ->
      Alcotest.failf "decode_provider_accounts_snapshot failed: %s" msg

(* The value names of [enum <name> { ... }] in the schema. *)
let enum_values sdl name =
  let header = "enum " ^ name ^ " {" in
  let rec skip = function
    | [] -> Alcotest.failf "enum %s is not in the schema" name
    | line :: rest when String.equal line header -> take [] rest
    | _ :: rest -> skip rest
  and take acc = function
    | [] -> Alcotest.failf "enum %s is not closed in the schema" name
    | "}" :: _ -> List.rev acc
    | line :: rest -> take (String.trim line :: acc) rest
  in
  skip (String.split_on_char '\n' sdl)

(* Each schema value with the label the Accounts overlay shows for what it
   decodes to. *)
let account_kinds =
  [ ("LOGIN", "login")
  ; ("KEY_READABLE", "key:readable")
  ; ("KEY_MISSING", "key:key_missing")
  ; ("KEY_UNREADABLE", "key:key_unreadable")
  ; ("KEY_NOT_LOOKED_AT", "key:not_looked_at")
  ]

let blocked_values =
  [ ("REMOVAL_START_GIVEN_UP", "removal=start_given_up")
  ; ("REMOVAL_KEY_NOT_REMOVED", "removal=key_not_removed")
  ; ("REMOVAL_HOME_NOT_REMOVED", "removal=home_not_removed")
  ; ("REPLACEMENT_START_GIVEN_UP", "replacement=start_given_up")
  ]

let unread_values =
  [ ("CONFIGURATION_UNAVAILABLE", Wire_account.Unread_configuration_unavailable)
  ; ("TEMPLATE_NOT_DECLARED", Wire_account.Unread_template_not_declared)
  ; ("NOT_MATERIALIZED", Wire_account.Unread_not_materialized)
  ]

let kind_label = function
  | Wire_account.Provider_login -> "login"
  | Wire_account.Provider_key state ->
      "key:" ^ Wire_account.provider_key_state_to_string state

let answer ~accounts ~runtimes =
  `Assoc
    [ ( "data"
      , `Assoc
          [ ( "providerAccounts"
            , `Assoc [ ("accounts", `List accounts); ("runtimes", `List runtimes) ]
            )
          ] )
    ]

let account ~id ~kind ~blocked =
  `Assoc
    [ ("providerAccountId", `String id)
    ; ("integrationId", `String "claude_code")
    ; ("kind", `String kind)
    ; ("blocked", blocked)
    ]

let runtime ~id ?(effort = `Null) ?(thinking = `Null) ?(unread = `Null) model =
  `Assoc
    [ ("runtimeId", `String id)
    ; ("providerAccountId", `String "acct")
    ; ("model", `String model)
    ; ("effort", effort)
    ; ("thinking", thinking)
    ; ("unread", unread)
    ]

let test_every_enum_value_decodes () =
  let sdl = Graphql_api.sdl () in
  let names pairs = List.map fst pairs in
  Alcotest.(check (list string))
    "ProviderAccountKind in the schema" (names account_kinds)
    (enum_values sdl "ProviderAccountKind");
  Alcotest.(check (list string))
    "ProviderAccountBlocked in the schema" (names blocked_values)
    (enum_values sdl "ProviderAccountBlocked");
  Alcotest.(check (list string))
    "ProviderRuntimeUnread in the schema" (names unread_values)
    (enum_values sdl "ProviderRuntimeUnread");
  let accounts =
    List.mapi
      (fun i (kind, _) -> account ~id:(Printf.sprintf "k%d" i) ~kind ~blocked:`Null)
      account_kinds
    @ List.mapi
        (fun i (blocked, _) ->
          account ~id:(Printf.sprintf "b%d" i) ~kind:"LOGIN"
            ~blocked:(`String blocked))
        blocked_values
  in
  let runtimes =
    runtime ~id:"known" ~effort:(`String "high") ~thinking:(`Bool true) "asked"
    :: List.mapi
         (fun i (reason, _) ->
           runtime ~id:(Printf.sprintf "u%d" i) ~unread:(`String reason) "held")
         unread_values
  in
  let snap =
    match
      Wire_account.decode_provider_accounts_snapshot
        (answer ~accounts ~runtimes)
    with
    | Ok snap -> snap
    | Error msg ->
        Alcotest.failf "every schema value should decode: %s" msg
  in
  let blocked_label (a : Wire_account.provider_account) =
    Option.map Wire_account.provider_blocked_to_string a.blocked
  in
  Alcotest.(check (list string))
    "kinds"
    (List.map snd account_kinds)
    (List.take (List.length account_kinds) snap.provider_accounts
     |> List.map (fun (a : Wire_account.provider_account) -> kind_label a.kind));
  Alcotest.(check (list string))
    "account ids"
    (List.mapi (fun i _ -> Printf.sprintf "k%d" i) account_kinds
     @ List.mapi (fun i _ -> Printf.sprintf "b%d" i) blocked_values)
    (List.map
       (fun (a : Wire_account.provider_account) -> a.provider_account_id)
       snap.provider_accounts);
  Alcotest.(check (list string))
    "integration ids"
    (List.map (fun _ -> "claude_code") snap.provider_accounts)
    (List.map
       (fun (a : Wire_account.provider_account) -> a.integration_id)
       snap.provider_accounts);
  Alcotest.(check (list (option string)))
    "blocked, then none for the kind rows"
    (List.map (fun _ -> None) account_kinds
     @ List.map (fun (_, label) -> Some label) blocked_values)
    (List.map blocked_label snap.provider_accounts);
  Alcotest.(check (list (pair string string)))
    "runtime ids and the account each is on"
    (("known", "acct")
     :: List.mapi (fun i _ -> (Printf.sprintf "u%d" i, "acct")) unread_values)
    (List.map
       (fun (r : Wire_account.provider_runtime) ->
         (r.runtime_id, r.provider_account_id))
       snap.runtimes);
  Alcotest.(check bool)
    "each runtime has what its record asks for, and why it is unread" true
    (List.map
       (fun (r : Wire_account.provider_runtime) ->
         (r.model, r.effort, r.thinking, r.unread))
       snap.runtimes
     = ("asked", Some "high", Some true, None)
       :: List.map
            (fun (_, reason) -> ("held", None, None, Some reason))
            unread_values)

(* A value the TUI does not know fails the whole read. *)
let test_account_ids () =
  let row id = account ~id ~kind:"KEY_READABLE" ~blocked:`Null in
  let accepts accounts =
    Result.is_ok (Wire_account.decode_provider_accounts_snapshot (answer ~accounts ~runtimes:[])) in
  List.iter (fun id ->
      Alcotest.(check bool) "same ID rule as the service"
        (Result.is_ok (Authz_types.Provider_account_id.of_string id))
        (accepts [row id]))
    ["a:b.c_1-2"; "."; ".."; "a/b"; ""; " a"; "a "; String.make 255 'a'; String.make 256 'a'];
  Alcotest.(check bool) "one removal target" false
    (accepts [row "mine"; account ~id:"mine" ~kind:"LOGIN" ~blocked:`Null])

let test_unknown_value_is_rejected () =
  let decode ~kind =
    Wire_account.decode_provider_accounts_snapshot
      (answer
         ~accounts:[ account ~id:"a" ~kind ~blocked:`Null ]
         ~runtimes:[])
  in
  (match decode ~kind:"LOGIN" with
   | Ok _ -> ()
   | Error msg -> Alcotest.failf "a known kind should decode: %s" msg);
  match decode ~kind:"KEY_GONE" with
  | Ok _ -> Alcotest.fail "an unknown kind should be rejected"
  | Error _ -> ()

let () =
  let open Alcotest in
  run "Tui_graphql_provider_accounts"
    [ ( "query"
      , [ test_case "generated query fits the GET budget" `Quick
            test_query_fits_get_budget
        ] )
    ; ( "roundtrip"
      , [ test_case "live Graphql_api providerAccounts decodes via atdgen"
            `Quick test_live_roundtrip_via_atdgen
        ; test_case "every schema enum value decodes to its overlay label"
            `Quick test_every_enum_value_decodes
        ; test_case "account rows are unambiguous server IDs" `Quick test_account_ids
        ; test_case "an unknown kind is rejected" `Quick
            test_unknown_value_is_rejected
        ] )
    ]

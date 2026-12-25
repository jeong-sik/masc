(** TUI GraphQL [Query.runtimeAccounts] contract test.

    Runs the query generated from
    [lib/masc_tui/protocol/runtime_accounts_graphql/runtime_accounts_graphql.atd]
    against the live [Masc_test_graphql.handle_query] and decodes the server's
    answer through
    [Masc_tui_protocol.Wire_account_usage.decode_provider_usage_windows]. A field or
    union member the ATD selects that the schema does not have fails the
    first case. An enum value one side renames or adds fails the second: it
    reads every value of the usage enums out of the schema's own SDL and
    decodes one window for each. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Wire_account_usage = Masc_tui_protocol.Wire_account_usage
module Accounts_query = Masc_tui_protocol.Runtime_accounts_graphql_query
module Format_val = Masc_tui_core.Format_val
module Say = Masc_tui_core.Say
module U = Runtime_provider_usage_window

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_runtime_accounts_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path
  in
  try rm dir with _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~base_path ~config)

let write_raw path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

(* The usage table is process-wide and has no reset, so the provider ids here
   are this test's own. *)
let runtime_toml =
  "[providers.tr_claude]\n\
   protocol = \"claude-code\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [providers.tr_codex]\n\
   protocol = \"codex-app-server\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [runtime]\n\
   default = \"main\"\n\
   \n\
   [runtime.orders.main]\n\
   steps = [{ service = \"claude-code\", model = \"sonnet\" }]\n\
   \n\
   [runtime.orders.sol]\n\
   steps = [{ service = \"codex\", model = \"gpt-5.6-sol\" }]\n\
   \n\
   [runtime.services.claude-code.models.sonnet]\n\
   max-context = 200000\n\
   \n\
   [runtime.services.codex.models.\"gpt-5.6-sol\"]\n\
   max-context = 400000\n"

let test_query_fits_get_budget () =
  Alcotest.(check bool)
    "runtime_accounts_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_account_usage.runtime_accounts_path);
  Alcotest.(check bool)
    "runtime_accounts_path well under the 7500-char GET limit" true
    (String.length Wire_account_usage.runtime_accounts_path < 7500);
  Alcotest.(check string)
    "operation_name" "TuiRuntimeAccountsQuery" Accounts_query.operation_name

(* The server accepts the generated query and its answer decodes: the Claude
   account that reported carries its two windows as variants, the Codex
   account that has not reported reads as silent and draws as unreported. *)
let test_live_roundtrip_via_atdgen () =
  with_workspace @@ fun ~base_path ~config ->
  let saved = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved)
    (fun () ->
      let config_path = Filename.concat base_path "runtime.toml" in
      write_raw config_path runtime_toml;
      (match Runtime.init_default ~config_path with
       | Ok () -> ()
       | Error detail ->
           Alcotest.failf "fixture runtime.toml should load: %s" detail);
      let claude_scope =
        match Runtime.quota_scope_of_runtime_id "tr_claude.sonnet" with
        | Some scope -> scope
        | None -> Alcotest.fail "tr_claude.sonnet has no quota scope"
      in
      let ninety_minutes =
        match U.Positive_minutes.of_int 90 with
        | Some minutes -> minutes
        | None -> Alcotest.fail "90 is a positive number of minutes"
      in
      U.record ~scope:claude_scope ~observed_at:1790180000.0
        { U.source = U.Claude_code_rate_limit_event
        ; windows =
            [ { U.limit_id = None
              ; model_group = None
              ; kind = U.Five_hour
              ; role = U.Gates_model_calls
              ; utilization = U.Fraction 1.0
              ; resets_at = Some 1790187000
              }
            ; { U.limit_id = Some "extra"
              ; model_group = None
              ; kind = U.Duration_minutes ninety_minutes
              ; role = U.Counts_other_use
              ; utilization = U.Credit_unlimited
              ; resets_at = None
              }
            ; { U.limit_id = None
              ; model_group = None
              ; kind = U.Provider_label "seven_day_overage_included"
              ; role = U.Gates_model_calls
              ; utilization = U.Fraction 0.2
              ; resets_at = None
              }
            ; { U.limit_id = None
              ; model_group = None
              ; kind = U.Provider_label "a word masc does not know"
              ; role = U.Unclassified_limit
              ; utilization = U.Fraction 0.1
              ; resets_at = None
              }
            ]
        };
      let resp =
        Masc_test_graphql.handle_query ~config
          ~caller:(Masc_test_deps.operator_caller ())
          ~allow_mutations:false ~query:Accounts_query.compact_query ()
      in
      (match resp.status with
       | `OK -> ()
       | `Bad_request ->
           Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
      let accounts =
        match
          Wire_account_usage.decode_provider_usage_windows
            (Yojson.Safe.from_string resp.body)
        with
        | Ok u -> u.accounts
        | Error msg ->
            Alcotest.failf "decode_provider_usage_windows failed: %s" msg
      in
      let account id =
        match
          List.find_opt
            (fun (a : Wire_account_usage.account_usage) ->
              List.mem id a.runtime_ids)
            accounts
        with
        | Some a -> a
        | None -> Alcotest.failf "no account lists runtime %s" id
      in
      let claude = account "tr_claude.sonnet" in
      (* The windows come by limit id, those without one first, then by kind. *)
      (match claude.state with
       | Wire_account_usage.Account_reported
           [ five_hour; unknown; extra; ninety ] ->
           Alcotest.(check bool) "the first window is the five-hour window" true
             (five_hour.kind = Wire_account_usage.Window_five_hour);
           Alcotest.(check bool) "its utilization is the recorded fraction" true
             (five_hour.utilization = Wire_account_usage.Util_fraction 1.0);
           Alcotest.(check bool) "it gates model calls" true
             (five_hour.role = Wire_account_usage.Role_gates_model_calls);
           Alcotest.(check bool) "its source is a Claude Code report, not Antigravity"
             true (five_hour.source = Some Wire_account_usage.Other_usage);
           Alcotest.(check bool) "it carries the reset" true
             (five_hour.resets_at_unix = Some 1790187000.0);
           Alcotest.(check bool) "the last window is the 90-minute one" true
             (ninety.kind = Wire_account_usage.Window_duration_minutes 90);
           Alcotest.(check bool) "its limit id and unlimited credit survive" true
             (ninety.limit_id = Some "extra"
              && ninety.utilization = Wire_account_usage.Util_credit_unlimited);
           Alcotest.(check bool) "a limit masc knows arrives as its kind" true
             (extra.kind
              = Wire_account_usage.Window_own_limit
                  Masc_tui_protocol.Runtime_accounts_graphql_t.Seven_day_extra);
           Alcotest.(check bool) "one it does not know keeps the provider's word" true
             (unknown.kind
              = Wire_account_usage.Window_provider_label "a word masc does not know")
       | _ -> Alcotest.fail "expected the Claude account to carry four windows");
      let codex = account "tr_codex.gpt-5.6-sol" in
      Alcotest.(check bool) "the Codex account has not reported" true
        (codex.state = Wire_account_usage.Account_not_reported_since_start);
      Alcotest.(check string) "an unreported account draws as unreported"
        "? Unreported"
        (Format_val.format_cost codex.cost_state ~lang:Say.Lang_en))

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

(* Every value the server can send for the enums a window carries decodes:
   one window per value of each enum, so a value the TUI does not know fails
   here and not on the Runtime screen. *)
let test_every_schema_enum_value_decodes () =
  let sdl = Graphql_api.sdl () in
  let usage_sources = enum_values sdl "UsageSource" in
  let roles = enum_values sdl "UsageWindowRole" in
  let names = enum_values sdl "UsageWindowName" in
  let limits = enum_values sdl "UsageOwnLimit" in
  let marks = enum_values sdl "UsageCreditMark" in
  let states = enum_values sdl "RuntimeCredentialState" in
  let standing_states = enum_values sdl "RuntimeStandingState" in
  let causes = enum_values sdl "RuntimeStandingCause" in
  let untils = enum_values sdl "RuntimeStandingUntilBy" in
  let window ~source ~role ~kind ~utilization =
    `Assoc
      [ ("limitId", `Null)
      ; ("window", kind)
      ; ("utilization", utilization)
      ; ("resetsAt", `Null)
      ; ("observedAt", `Float 1.0)
      ; ("source", `String source)
      ; ("role", `String role)
      ]
  in
  let named name =
    `Assoc [ ("__typename", `String "UsageWindowKindNamed"); ("name", `String name) ]
  in
  let own limit =
    `Assoc
      [ ("__typename", `String "UsageWindowKindLabel")
      ; ("label", `String "a word of the provider")
      ; ("limit", `String limit)
      ]
  in
  let mark m =
    `Assoc
      [ ("__typename", `String "UsageUtilizationCreditMark"); ("mark", `String m) ]
  in
  let fraction =
    `Assoc
      [ ("__typename", `String "UsageUtilizationFraction"); ("fraction", `Float 0.5) ]
  in
  let windows =
    List.map
      (fun source ->
        window ~source ~role:(List.hd roles) ~kind:(named (List.hd names))
          ~utilization:fraction)
      usage_sources
    @ List.map
        (fun role ->
          window ~source:(List.hd usage_sources) ~role ~kind:(named (List.hd names))
            ~utilization:fraction)
        roles
    @ List.map
        (fun name ->
          window ~source:(List.hd usage_sources) ~role:(List.hd roles)
            ~kind:(named name) ~utilization:fraction)
        names
    @ List.map
        (fun limit ->
          window ~source:(List.hd usage_sources) ~role:(List.hd roles)
            ~kind:(own limit) ~utilization:fraction)
        limits
    @ List.map
        (fun m ->
          window ~source:(List.hd usage_sources) ~role:(List.hd roles)
            ~kind:(named (List.hd names)) ~utilization:(mark m))
        marks
  in
  let account ~state ~standing =
    `Assoc
      [ ("label", `String "account")
      ; ("scopeId", `String "s")
      ; ( "credentialSource"
        , `Assoc
            [ ("__typename", `String "RuntimeAccountCredentialEnv")
            ; ("name", `String "K")
            ] )
      ; ("runtimeIds", `List [])
      ; ("credentialState", `String state)
      ; ("providers", `List [])
      ; ( "usage"
        , `Assoc
            [ ("__typename", `String "RuntimeAccountUsageReported")
            ; ("windows", `List windows)
            ] )
      ; ("standing", standing)
      ]
  in
  let standing ~state ~cause ~until =
    `Assoc
      [ ("state", `String state)
      ; ("cause", (match cause with Some c -> `String c | None -> `Null))
      ; ( "until"
        , match until with
          | Some by -> `Assoc [ ("at", `Float 2.0); ("by", `String by) ]
          | None -> `Null )
      ]
  in
  let accounts =
    List.map
      (fun state -> account ~state ~standing:`Null)
      states
    @ List.map
        (fun state ->
          account ~state:(List.hd states)
            ~standing:(standing ~state ~cause:None ~until:None))
        standing_states
    @ List.map
        (fun cause ->
          account ~state:(List.hd states)
            ~standing:
              (standing ~state:(List.hd standing_states) ~cause:(Some cause)
                 ~until:None))
        causes
    @ List.map
        (fun by ->
          account ~state:(List.hd states)
            ~standing:
              (standing ~state:(List.hd standing_states) ~cause:None
                 ~until:(Some by)))
        untils
  in
  let answer =
    `Assoc [ ("data", `Assoc [ ("runtimeAccounts", `List accounts) ]) ]
  in
  match Wire_account_usage.decode_provider_usage_windows answer with
  | Ok u ->
      Alcotest.(check int) "one account per enum value read"
        (List.length accounts) (List.length u.accounts);
      List.iter
        (fun (a : Wire_account_usage.account_usage) ->
          match a.state with
          | Wire_account_usage.Account_reported ws ->
              Alcotest.(check int) "every window survives"
                (List.length windows) (List.length ws)
          | Wire_account_usage.Account_not_reported_since_start
          | Wire_account_usage.Account_reported_no_windows _ ->
              Alcotest.fail "expected a reported account")
        u.accounts
  | Error msg ->
      Alcotest.failf "an enum value the schema lists did not decode: %s" msg

let () =
  let open Alcotest in
  run "Tui_graphql_runtime_accounts"
    [ ( "query"
      , [ test_case "generated query fits the GET budget" `Quick
            test_query_fits_get_budget
        ] )
    ; ( "roundtrip"
      , [ test_case "live Graphql_api runtimeAccounts decodes via atdgen"
            `Quick test_live_roundtrip_via_atdgen
        ] )
    ; ( "enums"
      , [ test_case "every schema enum value decodes" `Quick
            test_every_schema_enum_value_decodes
        ] )
    ]

(* Provider usage windows, end to end on the operator surface: a report as the
   CLI sent it is decoded, recorded against the runtime's quota scope, and
   read back from the operator's accounts. *)

open Alcotest
open Masc
module Usage = Runtime_provider_usage_window
module View = Runtime_resolved_view

(* Claude Code 2.1.280 stream-json, captured 2026-09-23 from a real turn. *)
let claude_fixture_path = "fixtures/claude-code-2.1.280-rate-limit-event.jsonl"

(* Shape from codex-cli 0.156.0's generated schema
   (v2/AccountRateLimitsUpdatedNotification.json): both windows used up. *)
let codex_exhausted_params =
  {|{"rateLimits":{"limitId":"codex","limitName":null,"primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790200000},"secondary":{"usedPercent":100,"windowDurationMins":10080,"resetsAt":1790640000},"credits":null,"planType":"pro","rateLimitReachedType":null}}|}
;;

(* A sparse update: null windows carry no value this time. *)
let codex_sparse_params =
  {|{"rateLimits":{"limitId":"codex","primary":null,"secondary":null}}|}
;;

let runtime_toml =
  "[providers.usage_claude]\n\
   display-name = \"Claude usage fixture\"\n\
   protocol = \"claude-code\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [providers.usage_codex]\n\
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
;;

let with_temp_file ~suffix content f =
  let path = Filename.temp_file "provider-usage-windows" suffix in
  Out_channel.with_open_bin path (fun oc -> output_string oc content);
  Fun.protect ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ()) (fun () -> f path)
;;

(* The table is process-wide and has no reset. This binary is the only one
   that records into it, and its provider ids are its own, so the scopes it
   reads start empty. *)
let with_runtimes ?(toml = runtime_toml) f =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       with_temp_file ~suffix:".toml" toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "fixture runtime.toml should load: %s" msg
         | Ok () -> f ()))
;;

let scope_of runtime_id =
  match Runtime.quota_scope_of_runtime_id runtime_id with
  | Some scope -> scope
  | None -> failf "runtime %s has no quota scope" runtime_id
;;

let decode_ok = function
  | Ok (report : Usage.report) -> report
  | Error error -> fail (Usage.decode_error_to_string error)
;;

let decode_codex_read json =
  Result.map (fun (read : Usage.codex_read) -> read.report) (Usage.decode_codex_rate_limits_read json)
;;

let kind_to_string : Usage.window_kind -> string = function
  | Five_hour -> "five_hour"
  | Seven_day -> "seven_day"
  | Duration_minutes minutes -> Printf.sprintf "%d minutes" (Usage.Positive_minutes.to_int minutes)
  | Provider_label label -> Printf.sprintf "label %S" label
;;

let utilization_to_string : Usage.utilization -> string = function
  | Fraction value -> Printf.sprintf "fraction %g" value
  | Percent value -> Printf.sprintf "percent %d" value
  | Usd { used; limit } -> Printf.sprintf "usd %g limit=%s" used
      (Option.fold ~none:"none" ~some:(Printf.sprintf "%g") limit)
  | Credit_balance { currency; total; remaining } ->
      Printf.sprintf "credit %s total=%s remaining=%g" currency
        (Option.fold ~none:"none" ~some:(Printf.sprintf "%g") total)
        remaining
  | Credit_unlimited -> "credit_unlimited"
  | Credit_overage { in_use } -> Printf.sprintf "credit_overage in_use=%b" in_use
  | Credit_retracted -> "credit_retracted"
;;

let role_to_string : Usage.window_role -> string = function
  | Gates_model_calls -> "gates"
  | Counts_other_use -> "other"
  | Display_only_credit -> "display_only_credit"
  | Unclassified_limit -> "unclassified"
;;

(* The public window fields. Report-local groups are checked on restart. *)
let window_to_string (window : Usage.window) =
  Printf.sprintf
    "limit=%s %s %s resets=%s role=%s"
    (Option.value ~default:"-" window.limit_id)
    (kind_to_string window.kind)
    (utilization_to_string window.utilization)
    (Option.fold ~none:"-" ~some:string_of_int window.resets_at)
    (role_to_string window.role)
;;

let config () = Workspace.default_config (Filename.get_temp_dir_name ())

let runtime_row ~now id =
  match
    List.find_opt (fun (row : View.runtime) -> row.runtime_id = id)
      (View.load ~now ~config:(config ())).runtimes
  with
  | Some row -> row
  | None -> failf "no row for runtime %s" id
;;

let accounts () = (Runtime_accounts_view.load ~now:(Unix.gettimeofday ())).accounts

(* The account that lists [id] among its runtimes. *)
let account_of accounts id =
  match
    List.find_opt
      (fun (account : Runtime_accounts_view.account) -> List.mem id account.runtime_ids)
      accounts
  with
  | Some account -> account
  | None -> failf "no account lists runtime %s" id
;;

let account_label accounts id = (account_of accounts id).label

(* Two bindings of one HTTP provider and key, each with an allowance of 4. *)
let admission_toml = runtime_toml ^ {|
[providers.usage_admission]
protocol = "openai-compatible-http"
kind = "openai_compat"
endpoint = "https://provider-admission-fixture.invalid/v1"
max-concurrent = 4
[providers.usage_admission.credentials]
type = "inline"
value = "admission-fixture-key"
[runtime.orders.first_admission]
steps = [{ service = "usage_admission", model = "first_admission" }]
[runtime.orders.second_admission]
steps = [{ service = "usage_admission", model = "second_admission" }]
[runtime.services.usage_admission.models.first_admission]
max-context = 4096
tools-support = false
[runtime.services.usage_admission.models.second_admission]
max-context = 4096
tools-support = false
|}
;;

let test_admission_counts_do_not_change_standing () =
  with_runtimes ~toml:admission_toml @@ fun () ->
  let binding = "usage_admission.first_admission" in
  let runtime_config =
    match Runtime.get_runtime_by_id binding with
    | Some {execution = Runtime_execution.Agent_core sealed; _} ->
      let config = Runtime_account_access.api_declaration sealed in
      {config with api_key = Llm_provider.Secret.of_string "admission-fixture-key"}
    | Some _ | None -> fail "HTTP admission fixture missing"
  in
  let standings () = View.load_standings ~now:0. ~config:(config ()) in
  let before = standings () in
  let check_active expected id =
    match (runtime_row ~now:0. id).admission with
    | Some { slots = Some { active; available; queue_length; max_slots = _ }; _ } ->
      check int "active permits" expected active;
      check int "free permits" (4 - expected) available;
      check int "observed zero waiters" 0 queue_length
    | Some { slots = None; _ } | None -> failf "no admission slots for %s" id
  in
  Llm_provider.Provider_admission.with_admission ~config:runtime_config (fun () ->
    check_active 1 binding;
    check_active 1 "usage_admission.second_admission";
    check bool "standing unchanged while a permit is held" true (before = standings ()));
  check_active 0 binding
;;

let provider_ids (account : Runtime_accounts_view.account) =
  List.map (fun (provider : Runtime_accounts_view.provider_ref) -> provider.id) account.providers
;;

let recorded_windows (account : Runtime_accounts_view.account) =
  match account.usage with
  | Reported (first, rest) -> first :: rest
  | Not_reported_since_start | Reported_no_windows _ -> []
;;

let is_unreported (account : Runtime_accounts_view.account) =
  match account.usage with
  | Not_reported_since_start -> true
  | Reported _ | Reported_no_windows _ -> false
;;

(* The failed attempt the lane walk orders by reaches the runtime detail, with
   the Keeper that saw it, and an answer takes it away again. *)
let test_failed_attempt_reaches_the_runtime_row () =
  with_runtimes @@ fun () ->
  let runtime =
    match Runtime.get_runtime_by_id "usage_claude.sonnet" with
    | Some runtime -> runtime
    | None -> fail "fixture runtime missing"
  in
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  let failed () = (runtime_row ~now:0. runtime.id).failed_attempt in
  Runtime_candidate_backpressure.For_testing.reset ~candidate;
  check bool "clear before any failure" true (Option.is_none (failed ()));
  let noted_at = Unix.gettimeofday () in
  Runtime_candidate_backpressure.note_failed_attempt_at ~noted_at ~candidate
    ~failure:Runtime_candidate_backpressure.Provider_timeout
    ~recorded_by:(Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"alpha");
  (match failed () with
   | Some (Failed_attempt { failure = Provider_timeout; recorded_by; noted_at = _ }) ->
     check string "failed attempt recorder" "alpha"
       (Runtime_candidate_backpressure.recorder_keeper_name recorded_by)
   | Some (Failed_attempt _) -> fail "the failure kind changed on the way"
   | None -> fail "the failed attempt did not reach the row");
  Runtime_candidate_backpressure.note_candidate_success ~started_at:(Float.succ noted_at) ~candidate;
  check bool "an answer clears it" true (Option.is_none (failed ()))
;;

let test_reports_reach_the_accounts () =
  with_runtimes @@ fun () ->
  let claude_id = "usage_claude.sonnet" and codex_id = "usage_codex.gpt-5.6-sol" in
  let claude_scope = scope_of claude_id and codex_scope = scope_of codex_id in
  check (float 0.) "since is the process start" Usage.recording_since
    (Runtime_accounts_view.load ~now:(Unix.gettimeofday ())).since;
  (* Before any report both scopes are listed, and say so. *)
  List.iter
    (fun id ->
       check bool (id ^ " is listed with no report") true
         (is_unreported (account_of (accounts ()) id)))
    [ claude_id; codex_id ];
  let claude_line = In_channel.with_open_bin claude_fixture_path In_channel.input_all in
  let claude_report =
    decode_ok (Usage.decode_claude_rate_limit_event (Yojson.Safe.from_string claude_line))
  in
  Usage.record ~scope:claude_scope ~observed_at:1790180000.0 claude_report;
  let codex_report =
    decode_ok (Usage.decode_codex_rate_limits_updated (Yojson.Safe.from_string codex_exhausted_params))
  in
  Usage.record ~scope:codex_scope ~observed_at:1790180100.0 codex_report;
  (* A later sparse update names no window; what was heard stands. *)
  Usage.record
    ~scope:codex_scope
    ~observed_at:1790180200.0
    (decode_ok (Usage.decode_codex_rate_limits_updated (Yojson.Safe.from_string codex_sparse_params)));
  let after = accounts () in
  let reported account =
    List.map
      (fun ({ window; source; observed_at } : Usage.recorded) ->
         Printf.sprintf "%s source=%s at=%.0f" (window_to_string window)
           (Usage.source_to_string source) observed_at)
      (recorded_windows account)
  in
  let claude = account_of after claude_id in
  check (list string) "claude windows as reported"
    [ "limit=- five_hour fraction 0.67 resets=1790187000 role=gates source=claude_code.rate_limit_event at=1790180000"
    ; "limit=- seven_day fraction 0.44 resets=1790640000 role=gates source=claude_code.rate_limit_event at=1790180000"
    ]
    (reported claude);
  check (list (pair string string)) "claude providers carry the display name"
    [ "usage_claude", "Claude usage fixture" ]
    (List.map
       (fun (provider : Runtime_accounts_view.provider_ref) -> provider.id, provider.display_name)
       claude.providers);
  (* The account carries the id the usage history stores its points under, so
     a reader joins the two by comparing, never by hashing the scope again. *)
  check string "the claude account names the history's scope id"
    (Server_provider_usage_history.scope_id claude_scope) claude.scope_id;
  check (list string) "codex windows as reported, and the sparse update kept them"
    [ "limit=codex five_hour percent 100 resets=1790200000 role=gates source=codex.account_rate_limits_updated at=1790180100"
    ; "limit=codex seven_day percent 100 resets=1790640000 role=gates source=codex.account_rate_limits_updated at=1790180100"
    ]
    (reported (account_of after codex_id));
  (* An observation, not a gate: 100 % used leaves the runtime's quota state
     untouched. *)
  check bool "codex runtime is not held back by a usage report" true
    (Option.is_none (runtime_row ~now:(Unix.gettimeofday ()) codex_id).quota_rest)
;;

let test_malformed_window_is_a_typed_error () =
  let line =
    {|{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{"five_hour":{"utilization":"67%","resetsAt":1790187000}}},"session_id":"s"}|}
  in
  match Usage.decode_claude_rate_limit_event (Yojson.Safe.from_string line) with
  | Error (Usage.Wrong_type { path; expected = _ }) ->
    check string "names the field"
      "rate_limit_event.rate_limit_info.unifiedWindows.five_hour.utilization" path
  | Error error -> failf "unexpected error: %s" (Usage.decode_error_to_string error)
  | Ok _ -> fail "a string utilization was accepted"
;;

let test_official_client_home_owns_usage_across_provider_rows () =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let temp = Filename.get_temp_dir_name () in
  let home_a = Filename.concat temp "masc-usage-home-a" in
  let home_b = Filename.concat temp "masc-usage-home-b" in
  let config first_home second_home =
    Printf.sprintf
      {|[providers.usage_shared_one]
protocol = "claude-code"
command = "/usr/bin/true"
account-home = %S

[providers.usage_shared_two]
protocol = "claude-code"
command = "/usr/bin/true"
account-home = %S

[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "sonnet", accounts = ["usage_shared_one"] }]

[runtime.orders.usage_shared_two]
steps = [{ service = "claude-code", model = "sonnet", accounts = ["usage_shared_two"] }]

[runtime.services.claude-code.models.sonnet]
max-context = 200000
|}
      first_home second_home
  in
  let load source =
    with_temp_file ~suffix:".toml" source (fun path ->
      match Runtime.init_default ~config_path:path with
      | Ok () -> ()
      | Error msg -> failf "fixture runtime.toml should load: %s" msg)
  in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       load (config home_a home_a);
       let old_scope = scope_of "usage_shared_one.sonnet" in
       let shared_scope = scope_of "usage_shared_two.sonnet" in
       check bool "same CLI home shares one quota scope" true
         (Runtime_quota_window.scope_equal old_scope shared_scope);
       let report =
         In_channel.with_open_bin claude_fixture_path In_channel.input_all
         |> Yojson.Safe.from_string
         |> Usage.decode_claude_rate_limit_event
         |> decode_ok
       in
       Usage.record ~scope:old_scope ~observed_at:1790180000.0 report;
       let first = accounts () in
       let shared = account_of first "usage_shared_one.sonnet" in
       check string "same CLI home has one account" shared.label
         (account_label first "usage_shared_two.sonnet");
       check (option string) "the account names the shared home"
         (Runtime_quota_window.official_client_home old_scope)
         (match shared.credential_source with
          | Source_official_client_home { home; client = _ } -> Some home
          | Source_provider_row _ | Source_env _ | Source_file _ -> None);
       check (list string) "the shared account lists both runtimes"
         [ "usage_shared_one.sonnet"; "usage_shared_two.sonnet" ] shared.runtime_ids;
       check (list string) "both provider ids share the reported account"
         [ "usage_shared_one"; "usage_shared_two" ]
         (provider_ids shared);
       load (config home_b home_a);
       let new_scope = scope_of "usage_shared_one.sonnet" in
       check bool "changed home has a different scope" false
         (Runtime_quota_window.scope_equal old_scope new_scope);
       let after = accounts () in
       let fresh = account_of after "usage_shared_one.sonnet" in
       let retained = account_of after "usage_shared_two.sonnet" in
       check bool "distinct CLI homes are distinct accounts" false
         (String.equal fresh.label retained.label);
       check bool "changed home has no report" true (is_unreported fresh);
       check (list string) "old report belongs only to the unchanged home"
         [ "usage_shared_two" ]
         (provider_ids retained);
       let unconfigured accounts =
         List.length
           (List.filter
              (fun (account : Runtime_accounts_view.account) -> List.is_empty account.providers)
              accounts)
       in
       let before_retirement = unconfigured after in
       load (config home_b home_b);
       check int "retired account keeps one unconfigured report"
         (before_retirement + 1) (unconfigured (accounts ())))
;;

let test_default_and_explicit_home_share_scope
    ~client ~service ~protocol ~model ~max_context ~resolve_home () =
  let home =
    match resolve_home None with
    | Some path -> path
    | None -> failf "%s default home cannot be resolved" client
  in
  let implicit_id = "usage_" ^ client ^ "_default" in
  let explicit_id = "usage_" ^ client ^ "_explicit" in
  let source =
    Printf.sprintf
      {|[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = %S, model = %S }]

[runtime.services.%s]
accounts = [%S, %S]

[runtime.services.%s.models.%S]
max-context = %d

[providers.%s]
protocol = %S
command = "/usr/bin/true"

[providers.%s]
protocol = %S
command = "/usr/bin/true"
account-home = %S
|}
      service model service implicit_id explicit_id service model max_context
      implicit_id protocol explicit_id protocol home
  in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       with_temp_file ~suffix:".toml" source (fun path ->
         match Runtime.init_default ~config_path:path with
         | Ok () -> ()
         | Error msg -> failf "fixture runtime.toml should load: %s" msg);
       let implicit = scope_of (implicit_id ^ "." ^ model) in
       let explicit = scope_of (explicit_id ^ "." ^ model) in
       check bool (client ^ " implicit and explicit same home share scope") true
         (Runtime_quota_window.scope_equal implicit explicit);
       let accounts = accounts () in
       let account = account_of accounts (implicit_id ^ "." ^ model) in
       check string "implicit and explicit home have one account" account.label
         (account_label accounts (explicit_id ^ "." ^ model));
       check (list string) "one account names both providers"
         [ implicit_id; explicit_id ]
         (provider_ids account))
;;

let test_codex_default_and_explicit_home_share_scope =
  test_default_and_explicit_home_share_scope
    ~client:"codex" ~service:"codex" ~protocol:"codex-app-server"
    ~model:"gpt-5.6-sol" ~max_context:400000
    ~resolve_home:(fun declaration ->
      Runtime_official_account.resolve_home ~client:Codex ~declaration
      |> Result.to_option)
;;

let test_claude_default_and_explicit_home_share_scope =
  test_default_and_explicit_home_share_scope
    ~client:"claude" ~service:"claude-code" ~protocol:"claude-code"
    ~model:"sonnet" ~max_context:200000
    ~resolve_home:(fun declaration ->
      Runtime_official_account.resolve_home ~client:Claude_code ~declaration
      |> Result.to_option)
;;

(* A read without the per-limit map falls back to the single [rateLimits];
   a map of the wrong type is refused with its path, not skipped. *)
let test_codex_read_falls_back_and_refuses_a_bad_map () =
  let read json = decode_codex_read (Yojson.Safe.from_string json) in
  let single =
    decode_ok
      (read
         {|{"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790300000}},"rateLimitsByLimitId":null}|})
  in
  check string "source" "codex.account_rate_limits_read" (Usage.source_to_string single.source);
  check int "the single snapshot is read" 1 (List.length single.windows);
  match read {|{"rateLimits":{"primary":null},"rateLimitsByLimitId":[1]}|} with
  | Error (Usage.Wrong_type { path; expected = _ }) ->
    check string "names the map" "account/rateLimits/read.rateLimitsByLimitId" path
  | Error error -> failf "unexpected error: %s" (Usage.decode_error_to_string error)
  | Ok _ -> fail "a list map was accepted"
;;

let test_durable_sink_receives_only_accepted_report () =
  with_runtimes (fun () ->
    let scope = scope_of "usage_codex.gpt-5.6-sol" in
    let report =
      decode_ok (Usage.decode_codex_rate_limits_updated
                   (Yojson.Safe.from_string codex_exhausted_params))
    in
    let received = ref [] in
    Fun.protect
      ~finally:(fun () ->
        Usage.set_record_observer (fun ~scope:_ ~observed_at:_ _ -> ()))
      (fun () ->
        Usage.set_record_observer (fun ~scope:_ ~observed_at report ->
          received := (observed_at, List.length report.Usage.windows) :: !received);
        Usage.record ~scope ~observed_at:1790400000.0 report;
        Usage.record ~scope ~observed_at:1790400000.0 report;
        check (list (pair (float 0.0) int))
          "one durable report for one accepted observation"
          [1790400000.0, 2] !received))
;;

let test_sink_failure_marks_history_gap () =
  with_runtimes (fun () ->
    let scope = scope_of "usage_codex.gpt-5.6-sol" in
    let report =
      decode_ok (Usage.decode_codex_rate_limits_updated
                   (Yojson.Safe.from_string codex_exhausted_params))
    in
    Fun.protect
      ~finally:(fun () ->
        Usage.set_record_observer (fun ~scope:_ ~observed_at:_ _ -> ()))
      (fun () ->
        Usage.set_record_observer (fun ~scope:_ ~observed_at:_ _ ->
          failwith "synthetic sink failure");
        Usage.record ~scope ~observed_at:1790500000.0 report;
        check (option (float 0.0)) "failed report time is retained"
          (Some 1790500000.0) (Usage.record_observer_failure_at ())))
;;

(* --- HTTP usage endpoints: responses captured 2026-09-24, identifiers
   removed. --- *)

let openrouter_key_response =
  {|{"data":{"label":"k","limit":100,"limit_reset":null,"limit_remaining":0,"usage":100.034,"usage_daily":0,"usage_weekly":33.86,"usage_monthly":100.03,"is_free_tier":false,"free_model_daily_requests":{"used":0,"limit":1000,"remaining":1000}}}|}
;;

let zai_quota_limit_response =
  {|{"code":200,"msg":"Operation successful","success":true,"data":{"level":"max","limits":[{"type":"TIME_LIMIT","unit":5,"number":1,"usage":4000,"currentValue":270,"remaining":3730,"percentage":6,"nextResetTime":1790326488997,"usageDetails":[{"modelCode":"search-prime","usage":270}]},{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":4,"nextResetTime":1790259391823}]}}|}
;;

let kimi_coding_usages_response =
  {|{"usage":{"limit":"100","used":"15","remaining":"85","resetTime":"2026-09-30T10:10:16.485718Z"},"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"20","remaining":"80","resetTime":"2026-09-24T15:10:16.485718Z"}}],"usages":{"limit_5h":{"used_ratio":0,"reset_time":"2026-09-24T15:10:15Z"},"limit_7d":{"used_ratio":0,"reset_time":"2026-09-30T10:10:15Z"}},"booster_wallet":{"balance":"0"}}|}
;;

(* Live shape recorded in MoonshotAI/kimi-code#3836. The fixed-point balance
   values are 10^-6 cents; monthlyUsed names the wallet's currency. *)
let kimi_coding_booster_response =
  {|{"limits":[],"booster_wallet":{"balance":{"type":"BOOSTER","amount":"17500000000","amountLeft":"10336703900","unit":"UNIT_CURRENCY"},"status":"STATUS_ACTIVE","monthlyUsed":{"currency":"CNY","priceInCents":"9663"}}}|}
;;

(* The body in MoonshotAI/kimi-code#3951, the same shape the live endpoint
   answered on 2026-09-25: a count whose value is zero is left out, so the
   5-hour [detail] has no [used] and the weekly [usage] no [remaining]. *)
let kimi_coding_usages_zero_counts_left_out =
  {|{"usage":{"limit":"100","used":"100","resetTime":"2026-09-24T02:09:07.465054Z"},"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","remaining":"100","resetTime":"2026-09-21T01:09:07.465054Z"}}],"usages":{"limit_5h":{"used_ratio":0,"reset_time":"2026-09-21T01:09:06Z"},"limit_7d":{"used_ratio":0,"reset_time":"2026-09-24T02:09:06Z"}}}|}
;;

(* ollama/ollama docs/api/balance.mdx's legacy-plan example (2026-10-07). *)
let ollama_balance_response =
  {|{"included":{"session":{"remaining_percent":75,"resets_at":"2026-10-01T07:00:00Z"},"weekly":{"remaining_percent":40,"resets_at":"2026-10-05T00:00:00Z"}},"purchased":{"balance_usd":25}}|}
;;

let decoded_windows decode ~source body =
  let report = decode_ok (decode (Yojson.Safe.from_string body)) in
  check string "source" source (Usage.source_to_string report.source);
  List.map window_to_string report.windows
;;

let refused decode body =
  match decode (Yojson.Safe.from_string body) with
  | Error error -> Usage.decode_error_to_string error
  | Ok (_ : Usage.report) -> failf "accepted: %s" body
;;

let test_codex_credits () =
  check (list string) "a finite Codex balance is retained in credit units"
    [ "limit=codex label \"credit balance\" credit credits total=none remaining=2500.75 resets=- role=other" ]
    (decoded_windows decode_codex_read ~source:"codex.account_rate_limits_read"
       {|{"rateLimits":{"limitId":"codex","primary":null,"credits":{"hasCredits":true,"unlimited":false,"balance":"2500.75"}},"rateLimitsByLimitId":null}|});
  check (list string) "unlimited Codex credits are explicit"
    [ "limit=codex label \"credit balance\" credit_unlimited resets=- role=other" ]
    (decoded_windows decode_codex_read ~source:"codex.account_rate_limits_read"
       {|{"rateLimits":{"limitId":"codex","primary":null,"credits":{"hasCredits":false,"unlimited":true,"balance":null}},"rateLimitsByLimitId":null}|});
  check (list string) "a disabled balance retracts the earlier balance"
    [ "limit=codex label \"credit balance\" credit_retracted resets=- role=other" ]
    (decoded_windows decode_codex_read ~source:"codex.account_rate_limits_read"
       {|{"rateLimits":{"limitId":"codex","primary":null,"credits":{"hasCredits":false,"unlimited":false,"balance":"2500"}},"rateLimitsByLimitId":null}|});
  check (list string) "an unavailable balance retracts the earlier balance"
    [ "limit=codex label \"credit balance\" credit_retracted resets=- role=other" ]
    (decoded_windows decode_codex_read ~source:"codex.account_rate_limits_read"
       {|{"rateLimits":{"limitId":"codex","primary":null,"credits":{"hasCredits":true,"unlimited":false,"balance":null}},"rateLimitsByLimitId":null}|});
  let retracted = [ "limit=- label \"credit balance\" credit_retracted resets=- role=other" ] in
  check (list string) "a negative Codex balance revokes the earlier balance and does not fail the read"
    retracted
    (decoded_windows decode_codex_read ~source:"codex.account_rate_limits_read"
       {|{"rateLimits":{"primary":null,"credits":{"hasCredits":true,"unlimited":false,"balance":"-1"}},"rateLimitsByLimitId":null}|});
  check (list string) "a numeric balance is outside the wire schema and revokes the earlier balance"
    retracted
    (decoded_windows decode_codex_read ~source:"codex.account_rate_limits_read"
       {|{"rateLimits":{"primary":null,"credits":{"hasCredits":true,"unlimited":false,"balance":25}},"rateLimitsByLimitId":null}|});
  List.iter
    (fun malformed ->
      check (list string) "non-JSON decimal forms revoke the earlier balance"
        retracted
        (decoded_windows decode_codex_read ~source:"codex.account_rate_limits_read"
           (Printf.sprintf
              {|{"rateLimits":{"primary":null,"credits":{"hasCredits":true,"unlimited":false,"balance":%S}},"rateLimitsByLimitId":null}|}
              malformed)))
    [ "0x10"; "1_000" ];
  check (list string) "credits out of shape keep the plan window of the same read"
    [ "limit=codex five_hour percent 40 resets=1790200000 role=gates"
    ; "limit=codex label \"credit balance\" credit_retracted resets=- role=other"
    ]
    (decoded_windows decode_codex_read ~source:"codex.account_rate_limits_read"
       {|{"rateLimits":{"limitId":"codex","primary":{"usedPercent":40,"windowDurationMins":300,"resetsAt":1790200000},"credits":{"hasCredits":true,"unlimited":false,"balance":"-1"}},"rateLimitsByLimitId":null}|})
;;

let test_codex_credit_retraction () =
  let scope = Runtime_quota_window.scope_of_credential ~provider_id:"codex_credit_retraction" None in
  let read json = decode_ok (decode_codex_read (Yojson.Safe.from_string json)) in
  let finite =
    read {|{"rateLimits":{"limitId":"codex","primary":null,"credits":{"hasCredits":true,"unlimited":false,"balance":"2500.75"}},"rateLimitsByLimitId":null}|}
  in
  let disabled =
    read {|{"rateLimits":{"limitId":"codex","primary":null,"credits":{"hasCredits":false,"unlimited":false,"balance":null}},"rateLimitsByLimitId":null}|}
  in
  let hidden =
    read {|{"rateLimits":{"limitId":"codex","primary":null,"credits":{"hasCredits":true,"unlimited":false,"balance":null}},"rateLimitsByLimitId":null}|}
  in
  let no_credit () =
    match Usage.state ~scope with
    | Usage.Reported_no_windows { source = Usage.Codex_account_rate_limits_read; _ } -> true
    | Usage.Reported _ | Usage.Not_reported_since_start | Usage.Reported_no_windows _ -> false
  in
  Usage.record ~scope ~observed_at:100.0 finite;
  (match Usage.state ~scope with
   | Usage.Reported ({ window = { utilization = Usage.Credit_balance { remaining; _ }; _ }; _ }, []) ->
     check (float 0.0001) "finite balance before retraction" 2500.75 remaining
   | Usage.Reported
       ({ window =
            { utilization = Usage.Fraction _ | Usage.Percent _ | Usage.Usd _
                          | Usage.Credit_unlimited | Usage.Credit_overage _ | Usage.Credit_retracted
            ; _
            }
        ; _
        }, [])
   | Usage.Reported (_, _ :: _)
   | Usage.Reported_no_windows _ | Usage.Not_reported_since_start ->
     fail "finite balance was not recorded");
  Usage.record ~scope ~observed_at:101.0 disabled;
  check bool "disabled retracts the numeric balance" true (no_credit ());
  Usage.record ~scope ~observed_at:100.5 finite;
  check bool "an older balance cannot return after retraction" true (no_credit ());
  Usage.record ~scope ~observed_at:102.0 finite;
  check bool "a newer balance is accepted" false (no_credit ());
  Usage.record ~scope ~observed_at:103.0 hidden;
  check bool "a hidden balance also retracts the numeric balance" true (no_credit ())
;;

let test_codex_credit_retraction_across_sources () =
  let scope = Runtime_quota_window.scope_of_credential ~provider_id:"codex_credit_retraction_sources" None in
  let read json = decode_ok (decode_codex_read (Yojson.Safe.from_string json)) in
  let updated json = decode_ok (Usage.decode_codex_rate_limits_updated (Yojson.Safe.from_string json)) in
  let finite_read =
    read {|{"rateLimits":{"limitId":"codex","primary":null,"credits":{"hasCredits":true,"unlimited":false,"balance":"2500.75"}},"rateLimitsByLimitId":null}|}
  in
  let disabled_update =
    updated {|{"rateLimits":{"limitId":"codex","primary":null,"credits":{"hasCredits":false,"unlimited":false,"balance":null}}}|}
  in
  let finite_update =
    updated {|{"rateLimits":{"limitId":"codex","primary":null,"credits":{"hasCredits":true,"unlimited":false,"balance":"2500.75"}}}|}
  in
  let hidden_read =
    read {|{"rateLimits":{"limitId":"codex","primary":null,"credits":{"hasCredits":true,"unlimited":false,"balance":null}},"rateLimitsByLimitId":null}|}
  in
  let no_credit () =
    match Usage.state ~scope with
    | Usage.Reported_no_windows _ -> true
    | Usage.Reported _ | Usage.Not_reported_since_start -> false
  in
  let assert_codex_reported_no_windows ~msg ~expected_at s =
    match Usage.state ~scope:s with
    | Usage.Reported_no_windows { source; observed_at } ->
      check string (msg ^ " source") "codex.account_rate_limits_updated"
        (Usage.source_to_string source);
      check (float 0.001) msg expected_at observed_at
    | Usage.Reported _ | Usage.Not_reported_since_start ->
      fail msg
  in
  Usage.record ~scope ~observed_at:99.0 disabled_update;
  assert_codex_reported_no_windows
    ~msg:"first Codex retraction reports Reported_no_windows live"
    ~expected_at:99.0
    scope;
  Usage.record ~scope ~observed_at:98.0 finite_read;
  assert_codex_reported_no_windows
    ~msg:"older read stays Reported_no_windows after first retraction"
    ~expected_at:99.0
    scope;
  let replay_scope =
    Runtime_quota_window.scope_of_credential ~provider_id:"codex_first_retraction_replay" None
  in
  Usage.restore ~scope:replay_scope ~now:100.0 [ 99.0, disabled_update; 98.0, finite_read ];
  assert_codex_reported_no_windows
    ~msg:"replayed first Codex retraction restores Reported_no_windows"
    ~expected_at:99.0
    replay_scope;
  Usage.record ~scope ~observed_at:100.0 finite_read;
  (match Usage.state ~scope with
   | Usage.Reported _ -> ()
   | Usage.Not_reported_since_start | Usage.Reported_no_windows _ ->
     fail "a newer read did not restore credit");
  Usage.record ~scope ~observed_at:101.0 disabled_update;
  check bool "a read balance retracts on a disabled update" true (no_credit ());
  Usage.record ~scope ~observed_at:102.0 finite_update;
  check bool "a newer update balance is accepted" false (no_credit ());
  Usage.record ~scope ~observed_at:103.0 hidden_read;
  check bool "an update balance retracts on a hidden read" true (no_credit ())
;;

let test_openrouter_key () =
  check (list string) "windows"
    [ "limit=- label \"API key credit limit\" usd 100 limit=100 resets=- role=gates"
    ; "limit=- label \"free model requests, daily\" fraction 0 resets=- role=other"
    ]
    (decoded_windows Usage.decode_openrouter_key ~source:"openrouter.key"
       openrouter_key_response);
  check (list string) "a stated reset period is not part of the label, which keys the row"
    [ "limit=- label \"API key credit limit\" usd 5 limit=20 resets=- role=gates" ]
    (decoded_windows Usage.decode_openrouter_key ~source:"openrouter.key"
       {|{"data":{"limit":20,"limit_reset":"monthly","limit_remaining":15}}|});
  check (list string) "a null limit has no credit window" []
    (decoded_windows Usage.decode_openrouter_key ~source:"openrouter.key"
       {|{"data":{"limit":null,"limit_remaining":null}}|});
  check (list string) "uncapped all-time USD usage is retained"
    [ "limit=- label \"API key usage (all time)\" usd 12.3456 limit=none resets=- role=other" ]
    (decoded_windows Usage.decode_openrouter_key ~source:"openrouter.key"
       {|{"data":{"limit":null,"limit_remaining":null,"usage":12.3456}}|});
  check string "invalid USD totals do not become zero"
    "openrouter-key.data.usage must be a finite nonnegative USD amount"
    (refused Usage.decode_openrouter_key {|{"data":{"limit":null,"usage":-1}}|});
  check string "limit_remaining as a string is refused with its path"
    "openrouter-key.data.limit_remaining must be a number"
    (refused Usage.decode_openrouter_key
       {|{"data":{"limit":100,"limit_remaining":"0"}}|});
  check string "limit_remaining above limit is refused"
    "openrouter-key.data.limit_remaining must be a finite number <= 100"
    (refused Usage.decode_openrouter_key {|{"data":{"limit":100,"limit_remaining":150}}|});
  check (list string) "a negative limit_remaining (daily overspend) clamps remaining to 0 and preserves effective_budget.resets_at"
    [ "limit=- label \"API key credit limit\" usd 100 limit=100 resets=1795305600 role=gates" ]
    (decoded_windows Usage.decode_openrouter_key ~source:"openrouter.key"
       {|{"data":{"limit":100,"limit_remaining":-0.04,"effective_budget":{"resets_at":"2026-11-22T00:00:00.000Z"}}}|});
  check string "free requests used above limit is refused"
    "openrouter-key.data.free_model_daily_requests.used must be within 0..1000"
    (refused Usage.decode_openrouter_key
       {|{"data":{"limit":null,"free_model_daily_requests":{"used":1001,"limit":1000}}}|})
;;

let test_openrouter_credits () =
  check (list string) "the account's remaining credit is preserved"
    [ "limit=- label \"account credit balance\" credit USD total=100.5 remaining=74.75 resets=- role=other" ]
    (decoded_windows Usage.decode_openrouter_credits ~source:"openrouter.credits"
       {|{"data":{"total_credits":100.5,"total_usage":25.75}}|});
  check (list string) "an empty account balance is still reported"
    [ "limit=- label \"account credit balance\" credit USD total=0 remaining=0 resets=- role=other" ]
    (decoded_windows Usage.decode_openrouter_credits ~source:"openrouter.credits"
       {|{"data":{"total_credits":0,"total_usage":0}}|});
  check string "usage above the purchased total is refused"
    "openrouter-credits.data.total_usage must be within 0..100.5"
    (refused Usage.decode_openrouter_credits
       {|{"data":{"total_credits":100.5,"total_usage":101}}|});
  check string "a negative purchased total is refused"
    "openrouter-credits.data.total_credits must be 0 or more"
    (refused Usage.decode_openrouter_credits
       {|{"data":{"total_credits":-1,"total_usage":0}}|})
;;

let test_openrouter_amounts_reach_the_accounts () =
  with_runtimes (fun () ->
    let scope = Runtime_quota_window.scope_of_credential
        ~provider_id:"usage_openrouter_amounts" None in
    let report = decode_ok (Usage.decode_openrouter_key (Yojson.Safe.from_string
        {|{"data":{"limit":20,"limit_remaining":15}}|})) in
    Usage.record ~scope ~observed_at:1790600000.0 report;
    let scope_id = Server_provider_usage_history.scope_id scope in
    match
      List.find_opt
        (fun (account : Runtime_accounts_view.account) -> String.equal account.scope_id scope_id)
        (accounts ())
    with
    | None -> fail "an account that only reported usage is listed too"
    | Some account ->
      check (list string) "the USD use and its cap"
        [ "limit=- label \"API key credit limit\" usd 5 limit=20 resets=- role=gates" ]
        (List.map (fun (recorded : Usage.recorded) -> window_to_string recorded.window)
           (recorded_windows account)))
;;

let test_zai_quota_limit () =
  check (list string) "windows"
    [ "limit=TIME_LIMIT label \"1 x unit 5\" percent 6 resets=1790326488 role=other"
    ; "limit=TOKENS_LIMIT five_hour percent 4 resets=1790259391 role=gates"
    ]
    (decoded_windows Usage.decode_zai_quota_limit ~source:"zai.quota_limit"
       zai_quota_limit_response);
  check bool "the count of tool calls is known, whatever its length is called" true
    (match Usage.decode_zai_quota_limit (Yojson.Safe.from_string zai_quota_limit_response) with
     | Ok { windows; source = _ } -> List.map (fun (w : Usage.window) -> Usage.own_limit ~limit_id:w.limit_id w.kind) windows = [ Some Usage.Tool_calls; None ]
     | Error _ -> false);
  check (list string) "same limit type with known and unknown unit codes stays distinct"
    [ "limit=CREDIT_LIMIT five_hour percent 12 resets=- role=unclassified"
    ; "limit=CREDIT_LIMIT label \"1 x unit 6\" percent 34 resets=- role=unclassified"
    ]
    (decoded_windows Usage.decode_zai_quota_limit ~source:"zai.quota_limit"
       {|{"success":true,"data":{"limits":[{"type":"CREDIT_LIMIT","unit":3,"number":5,"percentage":12},{"type":"CREDIT_LIMIT","unit":6,"number":1,"percentage":34}]}}|});
  check string "success false is refused with its msg"
    "zai-quota-limit.success is not true: Unauthorized"
    (refused Usage.decode_zai_quota_limit
       {|{"code":401,"msg":"Unauthorized","success":false,"data":null}|});
  check string "a missing percentage is refused with its path"
    "zai-quota-limit.data.limits[0].percentage is missing"
    (refused Usage.decode_zai_quota_limit
       {|{"success":true,"data":{"limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5}]}}|});
  check string "a percentage above 100 is refused"
    "zai-quota-limit.data.limits[0].percentage must be within 0..100"
    (refused Usage.decode_zai_quota_limit
       {|{"success":true,"data":{"limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":101}]}}|});
  check string "a negative percentage is refused"
    "zai-quota-limit.data.limits[0].percentage must be within 0..100"
    (refused Usage.decode_zai_quota_limit
       {|{"success":true,"data":{"limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":-1}]}}|});
  check string "a number of 0 is refused"
    "zai-quota-limit.data.limits[0].number must be greater than 0"
    (refused Usage.decode_zai_quota_limit
       {|{"success":true,"data":{"limits":[{"type":"TOKENS_LIMIT","unit":3,"number":0,"percentage":4}]}}|});
  check string "two rows with one (limit_id, kind) are refused, not last-wins"
    "zai-quota-limit.data states the window (limit TOKENS_LIMIT, 5h) twice"
    (refused Usage.decode_zai_quota_limit
       {|{"success":true,"data":{"limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":4},{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":90}]}}|})
;;

let test_kimi_coding_usages () =
  check (list string) "windows; usages.*.used_ratio is not read"
    [ "limit=- five_hour fraction 0.2 resets=1790262616 role=gates"
    ; "limit=- label \"usage (provider reset time)\" fraction 0.15 resets=1790763016 role=gates"
    ]
    (decoded_windows Usage.decode_kimi_coding_usages ~source:"kimi_coding.usages"
       kimi_coding_usages_response);
  check (list string) "10080 minutes is seven_day"
    [ "limit=- seven_day fraction 0.5 resets=- role=gates" ]
    (decoded_windows Usage.decode_kimi_coding_usages ~source:"kimi_coding.usages"
       {|{"limits":[{"window":{"duration":10080,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"10","used":"5"}}]}|});
  check string "an hour unit is refused, not converted"
    "kimi-coding-usages.limits[0].window.timeUnit must be TIME_UNIT_MINUTE"
    (refused Usage.decode_kimi_coding_usages
       {|{"limits":[{"window":{"duration":5,"timeUnit":"TIME_UNIT_HOUR"},"detail":{"limit":"100","used":"20"}}]}|});
  check string "a count that is not all digits is refused"
    "kimi-coding-usages.limits[0].detail.used must be a decimal integer string"
    (refused Usage.decode_kimi_coding_usages
       {|{"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"12a"}}]}|});
  check string "used above limit is refused"
    "kimi-coding-usages.limits[0].detail.used must be within 0..100"
    (refused Usage.decode_kimi_coding_usages
       {|{"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"101"}}]}|});
  check string "plan usage above limit is refused"
    "kimi-coding-usages.usage.used must be within 0..10"
    (refused Usage.decode_kimi_coding_usages
       {|{"limits":[],"usage":{"limit":"10","used":"11"}}|});
  check (list string) "a count left out is read from the other one"
    [ "limit=- five_hour fraction 0 resets=1789952947 role=gates"
    ; "limit=- label \"usage (provider reset time)\" fraction 1 resets=1790215747 role=gates"
    ]
    (decoded_windows Usage.decode_kimi_coding_usages ~source:"kimi_coding.usages"
       kimi_coding_usages_zero_counts_left_out);
  check string "used and remaining that do not add up to the limit are refused"
    "kimi-coding-usages.limits[0].detail.remaining must be 80 (limit - used)"
    (refused Usage.decode_kimi_coding_usages
       {|{"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"20","remaining":"70"}}]}|});
  check string "neither used nor remaining is refused"
    "kimi-coding-usages.limits[0].detail.used or remaining is missing"
    (refused Usage.decode_kimi_coding_usages
       {|{"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100"}}]}|});
  check string "remaining above limit is refused"
    "kimi-coding-usages.limits[0].detail.remaining must be within 0..100"
    (refused Usage.decode_kimi_coding_usages
       {|{"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","remaining":"101"}}]}|});
  check (list string) "a null count is a count left out"
    [ "limit=- five_hour fraction 0.25 resets=- role=gates" ]
    (decoded_windows Usage.decode_kimi_coding_usages ~source:"kimi_coding.usages"
       {|{"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":null,"remaining":"75"}}]}|});
  check (list string) "no remaining is all of the limit used"
    [ "limit=- five_hour fraction 1 resets=- role=gates" ]
    (decoded_windows Usage.decode_kimi_coding_usages ~source:"kimi_coding.usages"
       {|{"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","remaining":"0"}}]}|});
  check string "used above limit is refused when remaining is present too"
    "kimi-coding-usages.limits[0].detail.used must be within 0..100"
    (refused Usage.decode_kimi_coding_usages
       {|{"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"101","remaining":"0"}}]}|});
  check string "a duration of 0 is refused"
    "kimi-coding-usages.limits[0].window.duration must be greater than 0"
    (refused Usage.decode_kimi_coding_usages
       {|{"limits":[{"window":{"duration":0,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"20"}}]}|});
  check string "two limits of one length are refused, not last-wins"
    "kimi-coding-usages states the window (5h) twice"
    (refused Usage.decode_kimi_coding_usages
       {|{"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"20"}},{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"90"}}]}|})
;;

let test_what_an_account_spent_or_has_left_is_named () =
  let limits report = List.map (fun (w : Usage.window) -> Usage.own_limit ~limit_id:w.limit_id w.kind) (decode_ok report).Usage.windows in
  check bool "what an OpenRouter key without a limit has spent" true
    (limits
       (Usage.decode_openrouter_key
          (Yojson.Safe.from_string {|{"data":{"limit":null,"limit_remaining":null,"usage":12.3456}}|}))
     = [ Some Usage.Key_spend ]);
  check bool "what is left in the Kimi wallet" true
    (limits
       (Usage.decode_kimi_coding_usages (Yojson.Safe.from_string kimi_coding_booster_response))
     = [ Some Usage.Balance ])
;;

let test_kimi_booster_wallet () =
  check (list string) "the real wallet shape retains its CNY balance"
    [ "limit=- label \"booster credit balance\" credit CNY total=175 remaining=103.367 resets=- role=display_only_credit" ]
    (decoded_windows Usage.decode_kimi_coding_usages ~source:"kimi_coding.usages"
       kimi_coding_booster_response);
  check string "window_role_to_string for Display_only_credit"
    "display_only_credit" (Usage.window_role_to_string Usage.Display_only_credit);
  check bool "window_role_of_string roundtrips display_only_credit" true
    (Usage.window_role_of_string "display_only_credit" = Some Usage.Display_only_credit);
  (match decode_ok (Usage.decode_kimi_coding_usages (Yojson.Safe.from_string kimi_coding_booster_response)) with
   | { Usage.windows = [{ utilization = Credit_balance { currency = "CNY"; total = Some 175.0; remaining }; _ }]; _ } ->
       check (float 0.0000001) "fixed-point precision is retained" 103.367039 remaining
   | { Usage.windows =
         [{ utilization =
              Usage.Fraction _ | Usage.Percent _ | Usage.Usd _
            | Usage.Credit_unlimited | Usage.Credit_overage _ | Usage.Credit_retracted | Usage.Credit_balance _
          ; _
          }]
     ; _
       }
   | { Usage.windows = [] | _ :: _ :: _; _ } ->
     fail "the booster wallet did not decode as one Credit_balance");
  check (list string) "missing amountLeft means an exhausted wallet"
    [ "limit=- label \"booster credit balance\" credit CNY total=175 remaining=0 resets=- role=display_only_credit" ]
    (decoded_windows Usage.decode_kimi_coding_usages ~source:"kimi_coding.usages"
       {|{"limits":[],"booster_wallet":{"balance":{"type":"BOOSTER","amount":"17500000000","unit":"UNIT_CURRENCY"},"monthlyUsed":{"currency":"CNY","priceInCents":"17500"}}}|});
  check (list string) "an empty wallet or another balance type adds no credit" []
    (decoded_windows Usage.decode_kimi_coding_usages ~source:"kimi_coding.usages"
       {|{"limits":[],"booster_wallet":{"balance":{"type":"SUBSCRIPTION"}}}|});
  let latest_seq () =
    match Log.Ring.recent ~limit:1 () with
    | entry :: _ -> entry.Log.Ring.seq
    | [] -> -1
  in
  let has_booster_warn since_seq =
    Log.Ring.recent ~limit:Log.Ring.capacity ~since_seq ()
    |> List.exists (fun (entry : Log.Ring.entry) ->
      String_util.contains_substring entry.message "Kimi booster wallet not read")
  in
  let read_wallet ?(balance_extra = []) metadata =
    let wallet =
      `Assoc
        (("balance", `Assoc ([ "type", `String "BOOSTER"; "unit", `String "UNIT_CURRENCY"
                            ; "amount", `String "200000000"; "amountLeft", `String "100000000" ] @ balance_extra))
         :: metadata)
    in
    let base = `Assoc [ "limit", `String "100"; "used", `String "15"; "remaining", `String "85"
                      ; "resetTime", `String "2026-09-30T10:10:16.485718Z" ] in
    let report =
      decode_ok
        (Usage.decode_kimi_coding_usages
           (`Assoc [ "limits", `List []; "usage", base; "booster_wallet", wallet ]))
    in
    report.Usage.windows
  in
  let money code = `Assoc [ "currency", `String code ] in
  let plan_only = read_wallet [] in
  check bool "missing currencies leave the plan as the only window" true
    (match plan_only with
     | [ w ] ->
       w.Usage.role = Usage.Gates_model_calls && w.utilization = Usage.Fraction 0.15
     | [] | _ :: _ :: _ -> false);
  List.iter (fun (label, metadata) ->
    let before = latest_seq () in
    let windows = read_wallet metadata in
    check bool (label ^ " retains only the identical plan") true (windows = plan_only);
    check bool (label ^ " emits a wallet warning") true (has_booster_warn before))
    [ "no currency", []
    ; "blank currency", [ "monthlyUsed", money "  " ]
    ; "one whitespace currency", [ "monthlyChargeLimit", money "  "; "monthlyUsed", money "JPY" ]
    ; "two balances", [ "monthlyUsed", money "JPY"; "balance", `Null ]
    ; "conflicting currencies", [ "monthlyChargeLimit", money "USD"; "monthlyUsed", money "CNY" ]
    ; "malformed currency", [ "monthlyChargeLimit", money "USD"; "monthlyUsed", money "$" ]
    ; "duplicate field", [ "monthlyUsed", money "USD"; "monthlyUsed", money "CNY" ]
    ; "duplicate code", [ "monthlyUsed", `Assoc [ "currency", `String "USD"; "currency", `String "CNY" ] ]
    ];
  List.iter
    (fun name ->
      check bool ("ambiguous " ^ name ^ " removes only the wallet") true
        (read_wallet ~balance_extra:[name, `String "0"] ["monthlyUsed", money "JPY"] = plan_only))
    [ "unit"; "type"; "amount"; "amountLeft" ];
  let module History = Runtime_provider_usage_history_projection in
  let replay currency =
    let balance =
      { Usage.limit_id = None; model_group = None; kind = Provider_label "booster credit balance"
      ; role = Display_only_credit; resets_at = None
      ; utilization = Credit_balance { currency; total = Some 2.0; remaining = 1.0 }
      }
    in
    let encoded =
      History.record_json ~scope_id:"scope" ~observed_at:12345.
        { Usage.source = Kimi_coding_usages_read; windows = plan_only @ [balance] }
    in
    let stored, errors = History.consume_report (History.unbounded ()) encoded in
    errors, (History.stored_reports stored).reports
  in
  check bool "history restores a genuine currency" true
    (match replay "JPY" with
     | [], [_, History.Report { report; _ }] ->
       let expected = read_wallet ["monthlyUsed", money "JPY"] in
       List.length report.windows = List.length expected
       && List.for_all (fun w -> List.mem w report.windows) expected
     | _ -> false);
  check bool "blank credit cannot become a balance after restart" true
    (match replay "  " with
     | _ :: _, [_, History.Unreadable_complete_report _] -> true
     | _ -> false);
  List.iter (fun (currency, metadata) ->
    let expected =
      { Usage.limit_id = None; model_group = None; kind = Provider_label "booster credit balance"
      ; role = Display_only_credit; resets_at = None
      ; utilization = Credit_balance { currency; total = Some 2.0; remaining = 1.0 }
      }
    in
    check bool ("plan and explicit " ^ currency ^ " booster") true
      (read_wallet metadata = plan_only @ [expected]))
    [ "CNY", [ "monthlyChargeLimit", money "CNY" ]
    ; "EUR", [ "monthlyUsed", money "EUR" ]
    ; "USD", [ "monthlyChargeLimit", money " usd "; "monthlyUsed", money "USD" ]
    ; "JPY", [ "monthlyChargeLimit", money ""; "monthlyUsed", money "JPY" ]
    ];
  let before_omitted = latest_seq () in
  check (list string) "proto3-omitted zero BOOSTER amount adds no credit and no warning" []
    (decoded_windows Usage.decode_kimi_coding_usages ~source:"kimi_coding.usages"
       {|{"limits":[],"booster_wallet":{"balance":{"type":"BOOSTER","unit":"UNIT_CURRENCY"}}}|});
  check bool "no warning logged when BOOSTER amount is omitted with zero amountLeft" false
    (has_booster_warn before_omitted);
  let before_contradiction = latest_seq () in
  check (list string) "missing amount with positive amountLeft warns and keeps plan window"
    [ "limit=- label \"usage (provider reset time)\" fraction 0.15 resets=1790763016 role=gates" ]
    (decoded_windows Usage.decode_kimi_coding_usages ~source:"kimi_coding.usages"
       {|{"limits":[],"usage":{"limit":"100","used":"15","remaining":"85","resetTime":"2026-09-30T10:10:16.485718Z"},"booster_wallet":{"balance":{"type":"BOOSTER","amountLeft":"100","unit":"UNIT_CURRENCY"}}}|});
  check bool "warning logged when amountLeft is positive but amount is missing" true
    (has_booster_warn before_contradiction);
  let before_zero_contradiction = latest_seq () in
  check (list string) "zero amount with positive amountLeft warns and keeps plan window"
    [ "limit=- label \"usage (provider reset time)\" fraction 0.15 resets=1790763016 role=gates" ]
    (decoded_windows Usage.decode_kimi_coding_usages ~source:"kimi_coding.usages"
       {|{"limits":[],"usage":{"limit":"100","used":"15","remaining":"85","resetTime":"2026-09-30T10:10:16.485718Z"},"booster_wallet":{"balance":{"type":"BOOSTER","amount":"0","amountLeft":"100","unit":"UNIT_CURRENCY"}}}|});
  check bool "warning logged when amountLeft is positive but amount is zero" true
    (has_booster_warn before_zero_contradiction);
  List.iter
    (fun (name, wallet) ->
      check (list string) name
        [ "limit=- label \"usage (provider reset time)\" fraction 0.15 resets=1790763016 role=gates" ]
        (decoded_windows Usage.decode_kimi_coding_usages ~source:"kimi_coding.usages"
           (Printf.sprintf
              {|{"limits":[],"usage":{"limit":"100","used":"15","remaining":"85","resetTime":"2026-09-30T10:10:16.485718Z"},"booster_wallet":%s}|}
              wallet)))
    [ ( "a non-currency fixed-point balance adds no row and keeps the plan window"
      , {|{"balance":{"type":"BOOSTER","amount":"100000000","amountLeft":"0","unit":"UNIT_TOKEN"}}|} )
    ; ( "an amountLeft above amount adds no row and keeps the plan window"
      , {|{"balance":{"type":"BOOSTER","amount":"100","amountLeft":"200","unit":"UNIT_CURRENCY"}}|} )
    ; ( "a wallet that is not an object adds no row and keeps the plan window"
      , {|"closed"|} )
    ]
;;

let test_ollama_balance () =
  check (list string) "a purchased balance pays past both windows and remains visible"
    [ "limit=- label \"session\" fraction 0.25 resets=1790838000 role=other"
    ; "limit=- seven_day fraction 0.6 resets=1791158400 role=other"
    ; "limit=- label \"purchased credit balance\" credit USD total=none remaining=25 resets=- role=other"
    ]
    (decoded_windows Usage.decode_ollama_balance ~source:"ollama.balance" ollama_balance_response);
  check (list string) "without a purchased balance both windows refuse model calls"
    [ "limit=- label \"session\" fraction 0.1614 resets=1791360000 role=gates"
    ; "limit=- seven_day fraction 0.9919 resets=1791763200 role=gates"
    ; "limit=- label \"purchased credit balance\" credit USD total=none remaining=0 resets=- role=other"
    ]
    (decoded_windows Usage.decode_ollama_balance ~source:"ollama.balance"
       {|{"included":{"session":{"remaining_percent":83.86,"resets_at":"2026-10-07T08:00:00Z"},"weekly":{"remaining_percent":0.81,"resets_at":"2026-10-12T00:00:00Z"}},"purchased":{"balance_usd":0}}|});
  check (list string) "nothing left is a spent window; a missing entry is no window"
    [ "limit=- seven_day fraction 1 resets=- role=gates"
    ; "limit=- label \"purchased credit balance\" credit USD total=none remaining=0 resets=- role=other"
    ]
    (decoded_windows Usage.decode_ollama_balance ~source:"ollama.balance"
       {|{"included":{"weekly":{"remaining_percent":0}},"purchased":{"balance_usd":0}}|});
  check string "a missing purchased balance is refused" "ollama-balance.purchased is missing"
    (refused Usage.decode_ollama_balance {|{"included":{"weekly":{"remaining_percent":0}}}|});
  check string "a negative purchased balance is refused"
    "ollama-balance.purchased.balance_usd must be 0 or more"
    (refused Usage.decode_ollama_balance
       {|{"included":{"weekly":{"remaining_percent":0}},"purchased":{"balance_usd":-1}}|});
  check string "a missing included object is refused" "ollama-balance.included is missing"
    (refused Usage.decode_ollama_balance {|{"range":"7d","totals":{"request_count":1}}|});
  check (list string) "a credit plan states included and purchased balances"
    [ "limit=- label \"included credit period\" credit USD total=100 remaining=72.5 resets=1792056600 role=other"
    ; "limit=- label \"purchased credit balance\" credit USD total=none remaining=25 resets=- role=other"
    ]
    (decoded_windows Usage.decode_ollama_balance ~source:"ollama.balance"
       {|{"included":{"balance_usd":72.5,"allowance_usd":100,"period":{"from":"2026-09-15T09:30:00Z","until":"2026-10-15T09:30:00Z"}},"purchased":{"balance_usd":25}}|});
  check (list string) "an exhausted purchased balance leaves included credit gating"
    [ "limit=- label \"included credit period\" credit USD total=100 remaining=72.5 resets=1792056600 role=gates"
    ; "limit=- label \"purchased credit balance\" credit USD total=none remaining=0 resets=- role=other"
    ]
    (decoded_windows Usage.decode_ollama_balance ~source:"ollama.balance"
       {|{"included":{"balance_usd":72.5,"allowance_usd":100,"period":{"from":"2026-09-15T09:30:00Z","until":"2026-10-15T09:30:00Z"}},"purchased":{"balance_usd":0}}|});
  check string "included credit above its allowance is refused"
    "ollama-balance.included.balance_usd must be within 0..100"
    (refused Usage.decode_ollama_balance
       {|{"included":{"balance_usd":101,"allowance_usd":100,"period":{"until":"2026-10-15T09:30:00Z"}},"purchased":{"balance_usd":0}}|});
  check string "an unreadable included period end is refused"
    "ollama-balance.included.period.until must be an RFC 3339 timestamp"
    (refused Usage.decode_ollama_balance
       {|{"included":{"balance_usd":72.5,"allowance_usd":100,"period":{"until":"soon"}},"purchased":{"balance_usd":0}}|});
  check string "more than 100 percent left is refused"
    "ollama-balance.included.weekly.remaining_percent must be within 0..100"
    (refused Usage.decode_ollama_balance
       {|{"included":{"weekly":{"remaining_percent":101}},"purchased":{"balance_usd":0}}|});
  check string "an unreadable reset time is refused"
    "ollama-balance.included.session.resets_at must be an RFC 3339 timestamp"
    (refused Usage.decode_ollama_balance
       {|{"included":{"session":{"remaining_percent":5,"resets_at":"soon"}},"purchased":{"balance_usd":0}}|})
;;

let test_deepseek_balance () =
  check (list string) "DeepSeek multi-currency balance preserves each currency"
    [ "limit=USD label \"account credit balance\" credit USD total=none remaining=18.5 resets=- role=gates"
    ; "limit=CNY label \"account credit balance\" credit CNY total=none remaining=0 resets=- role=gates"
    ]
    (decoded_windows Usage.decode_deepseek_balance ~source:"deepseek.balance"
       {|{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"18.50","granted_balance":"5.00","topped_up_balance":"13.50"},{"currency":"CNY","total_balance":"0.00","granted_balance":"0.00","topped_up_balance":"0.00"}]}|});
  check (list string) "unavailable account with empty balance_infos emits a spent account window"
    [ "limit=- label \"account balance\" percent 100 resets=- role=gates" ]
    (decoded_windows Usage.decode_deepseek_balance ~source:"deepseek.balance"
       {|{"is_available":false,"balance_infos":[]}|});
  check (list string) "unavailable account clamps positive balance_infos to 0"
    [ "limit=USD label \"account credit balance\" credit USD total=none remaining=0 resets=- role=gates" ]
    (decoded_windows Usage.decode_deepseek_balance ~source:"deepseek.balance"
       {|{"is_available":false,"balance_infos":[{"currency":"USD","total_balance":"0.05"}]}|});
  check (list string) "negative arrears and negative zero clamp cleanly to 0 without failing decode"
    [ "limit=USD label \"account credit balance\" credit USD total=none remaining=0 resets=- role=gates"
    ; "limit=CNY label \"account credit balance\" credit CNY total=none remaining=12.5 resets=- role=gates"
    ]
    (decoded_windows Usage.decode_deepseek_balance ~source:"deepseek.balance"
       {|{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"-1.00","topped_up_balance":"-1.00"},{"currency":"CNY","total_balance":"12.50","granted_balance":"-0.00"}]}|});
  check (list string) "negative zero total_balance normalizes to positive 0.0"
    [ "limit=USD label \"account credit balance\" credit USD total=none remaining=0 resets=- role=gates" ]
    (decoded_windows Usage.decode_deepseek_balance ~source:"deepseek.balance"
       {|{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"-0.00"}]}|});
  check string "duplicate currency is refused"
    "deepseek-balance states the window (limit USD, label \"account credit balance\") twice"
    (refused Usage.decode_deepseek_balance
       {|{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"1.00"},{"currency":"USD","total_balance":"2.00"}]}|});
  check string "NaN balance string is refused as wrong type"
    "deepseek-balance.balance_infos[0].total_balance must be a decimal number string"
    (refused Usage.decode_deepseek_balance
       {|{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"NaN"}]}|});
  check string "non-decimal balance string is refused"
    "deepseek-balance.balance_infos[0].total_balance must be a decimal number string"
    (refused Usage.decode_deepseek_balance
       {|{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"0x10"}]}|});
  check string "missing is_available is refused"
    "deepseek-balance.is_available is missing"
    (refused Usage.decode_deepseek_balance
       {|{"balance_infos":[]}|})
;;

(* The body is the example in opencode.ai/docs/go/ for the usage endpoint. *)
let opencode_go_usage_response =
  {|{"usage":{"rolling":{"status":"ok","percent":30,"resetsAt":"2026-11-21T15:00:00.000Z"},"weekly":{"status":"rate-limited","percent":100,"resetsAt":"2026-11-23T00:00:00.000Z"},"monthly":{"status":"ok","percent":50,"resetsAt":"2026-12-01T00:00:00.000Z"}}}|}
;;

let test_opencode_go_usage () =
  check (list string) "the three meters are the 5-hour, weekly and monthly windows"
    [ "limit=- five_hour percent 30 resets=1795273200 role=unclassified"
    ; "limit=- seven_day percent 100 resets=1795392000 role=unclassified"
    ; "limit=- label \"monthly\" percent 50 resets=1796083200 role=unclassified"
    ]
    (decoded_windows Usage.decode_opencode_go_usage ~source:"opencode_go.usage"
       opencode_go_usage_response);
  check string "a percent above 100 is refused"
    "opencode-go-usage.usage.rolling.percent must be within 0..100"
    (refused Usage.decode_opencode_go_usage
       {|{"usage":{"rolling":{"status":"ok","percent":101,"resetsAt":"2026-11-21T15:00:00.000Z"},"weekly":{"status":"ok","percent":0,"resetsAt":"2026-11-23T00:00:00.000Z"},"monthly":{"status":"ok","percent":0,"resetsAt":"2026-12-01T00:00:00.000Z"}}}|});
  check string "a percent that is not a whole number is refused"
    "opencode-go-usage.usage.weekly.percent must be an integer"
    (refused Usage.decode_opencode_go_usage
       {|{"usage":{"rolling":{"status":"ok","percent":0,"resetsAt":"2026-11-21T15:00:00.000Z"},"weekly":{"status":"ok","percent":30.5,"resetsAt":"2026-11-23T00:00:00.000Z"},"monthly":{"status":"ok","percent":0,"resetsAt":"2026-12-01T00:00:00.000Z"}}}|});
  check string "a meter the answer leaves out is refused"
    "opencode-go-usage.usage.monthly is missing"
    (refused Usage.decode_opencode_go_usage
       {|{"usage":{"rolling":{"status":"ok","percent":0,"resetsAt":"2026-11-21T15:00:00.000Z"},"weekly":{"status":"ok","percent":0,"resetsAt":"2026-11-23T00:00:00.000Z"}}}|});
  check string "a reset time that is not RFC 3339 is refused"
    "opencode-go-usage.usage.rolling.resetsAt must be an RFC 3339 timestamp"
    (refused Usage.decode_opencode_go_usage
       {|{"usage":{"rolling":{"status":"ok","percent":0,"resetsAt":"soon"},"weekly":{"status":"ok","percent":0,"resetsAt":"2026-11-23T00:00:00.000Z"},"monthly":{"status":"ok","percent":0,"resetsAt":"2026-12-01T00:00:00.000Z"}}}|})
;;

let test_claude_overage_status () =
  check (list string) "rejected overage without unifiedWindows decodes to a retraction"
    [ "limit=- label \"overage credits\" credit_retracted resets=- role=other" ]
    (decoded_windows Usage.decode_claude_rate_limit_event ~source:"claude_code.rate_limit_event"
       {|{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","overageStatus":"rejected"}}|});
  check (list string) "allowed overage emits credit_overage beside unifiedWindows"
    [ "limit=- five_hour fraction 1 resets=1790187000 role=gates"
    ; "limit=- label \"overage credits\" credit_overage in_use=true resets=1790640000 role=other"
    ]
    (decoded_windows Usage.decode_claude_rate_limit_event ~source:"claude_code.rate_limit_event"
       {|{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","overageStatus":"allowed","isUsingOverage":true,"overageResetsAt":1790640000,"unifiedWindows":{"five_hour":{"utilization":1.0,"resetsAt":1790187000}}}}|});
  check (list string) "malformed overage retracts without dropping plan windows"
    [ "limit=- five_hour fraction 0.5 resets=1790187000 role=gates"
    ; "limit=- label \"overage credits\" credit_retracted resets=- role=other"
    ]
    (decoded_windows Usage.decode_claude_rate_limit_event ~source:"claude_code.rate_limit_event"
       {|{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","overageStatus":"unknown_state","unifiedWindows":{"five_hour":{"utilization":0.5,"resetsAt":1790187000}}}}|});
  let has_any_overage rows =
    List.exists
      (fun (r : Usage.recorded) ->
        match r.window.utilization with
        | Usage.Credit_overage _ -> true
        | Usage.Fraction _ | Usage.Percent _ | Usage.Usd _
        | Usage.Credit_balance _ | Usage.Credit_unlimited
        | Usage.Credit_retracted -> false)
      rows
  in
  (* Path 1: standalone rejection leaves a previously unreported scope hidden. *)
  let untouched_scope =
    Runtime_quota_window.scope_of_credential ~provider_id:"claude_overage_never_held" None
  in
  let bare_rejected =
    decode_ok (Usage.decode_claude_rate_limit_event (Yojson.Safe.from_string
      {|{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","overageStatus":"rejected"}}|}))
  in
  Usage.record ~scope:untouched_scope ~observed_at:199.0 bare_rejected;
  (match Usage.state ~scope:untouched_scope with
   | Usage.Not_reported_since_start -> ()
   | Usage.Reported_no_windows _ | Usage.Reported _ ->
     fail "bare rejected overage must leave untouched scope Not_reported_since_start");
  check bool "untouched scope is not added to recorded_scopes on bare rejected" false
    (List.exists (Runtime_quota_window.scope_equal untouched_scope) (Usage.recorded_scopes ()));
  (* Path 2: allowed -> standalone rejected (no unifiedWindows) retracts held overage
     while preserving plan windows and rejecting stale out-of-order allowed frames *)
  let standalone_scope =
    Runtime_quota_window.scope_of_credential ~provider_id:"claude_overage_standalone_retract" None
  in
  let active =
    decode_ok (Usage.decode_claude_rate_limit_event (Yojson.Safe.from_string
      {|{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","overageStatus":"allowed","isUsingOverage":false,"unifiedWindows":{"five_hour":{"utilization":0.5,"resetsAt":1790187000}}}}|}))
  in
  Usage.record ~scope:standalone_scope ~observed_at:200.0 active;
  (match Usage.state ~scope:standalone_scope with
   | Usage.Reported (first, rest) ->
     check bool "overage recorded when allowed before standalone reject" true
       (has_any_overage (first :: rest))
   | Usage.Reported_no_windows _ | Usage.Not_reported_since_start ->
     fail "expected reported windows with overage before standalone reject");
  Usage.record ~scope:standalone_scope ~observed_at:201.0 bare_rejected;
  (match Usage.state ~scope:standalone_scope with
   | Usage.Reported (first, rest) ->
     check bool "standalone rejected retracts held overage without unifiedWindows" false
       (has_any_overage (first :: rest))
   | Usage.Reported_no_windows _ | Usage.Not_reported_since_start ->
     fail "expected five_hour window to stand after standalone overage retraction");
  Usage.record ~scope:standalone_scope ~observed_at:200.5 active;
  (match Usage.state ~scope:standalone_scope with
   | Usage.Reported (first, rest) ->
     check bool "older allowed frame cannot resurrect retracted overage" false
       (has_any_overage (first :: rest))
   | Usage.Reported_no_windows _ | Usage.Not_reported_since_start ->
     fail "expected five_hour window to stand after stale allowed frame");
  (* Path 3: allowed -> rejected WITH unifiedWindows also retracts held overage *)
  let scope = Runtime_quota_window.scope_of_credential ~provider_id:"claude_overage_retract" None in
  let disabled =
    decode_ok (Usage.decode_claude_rate_limit_event (Yojson.Safe.from_string
      {|{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","overageStatus":"rejected","isUsingOverage":false,"unifiedWindows":{"five_hour":{"utilization":0.6,"resetsAt":1790187000}}}}|}))
  in
  Usage.record ~scope ~observed_at:200.0 active;
  (match Usage.state ~scope with
   | Usage.Reported (first, rest) ->
     let has_inactive_overage =
       List.exists
         (fun (r : Usage.recorded) ->
           match r.window.utilization with
           | Usage.Credit_overage { in_use = false } -> true
           | Usage.Credit_overage { in_use = true }
           | Usage.Fraction _ | Usage.Percent _ | Usage.Usd _
           | Usage.Credit_balance _ | Usage.Credit_unlimited
           | Usage.Credit_retracted -> false)
         (first :: rest)
     in
     check bool "overage recorded when allowed" true has_inactive_overage
   | Usage.Reported_no_windows _ | Usage.Not_reported_since_start ->
     fail "expected reported windows with overage");
  Usage.record ~scope ~observed_at:201.0 disabled;
  (match Usage.state ~scope with
   | Usage.Reported (first, rest) ->
     check bool "overage retracted when rejected" false (has_any_overage (first :: rest))
   | Usage.Reported_no_windows _ | Usage.Not_reported_since_start ->
     fail "expected five_hour window to stand after overage retraction")
;;

let test_claude_first_retraction_orders_allowances () =
  let scope =
    Runtime_quota_window.scope_of_credential ~provider_id:"claude_overage_first_retraction" None
  in
  let present () =
    List.exists (Runtime_quota_window.scope_equal scope) (Usage.recorded_scopes ())
  in
  let event raw = decode_ok (Usage.decode_claude_rate_limit_event (Yojson.Safe.from_string raw)) in
  let rejected =
    event {|{"type":"rate_limit_event","rate_limit_info":{"overageStatus":"rejected"}}|}
  in
  let allowed =
    event {|{"type":"rate_limit_event","rate_limit_info":{"overageStatus":"allowed_warning","isUsingOverage":true}}|}
  in
  let with_plan =
    event {|{"type":"rate_limit_event","rate_limit_info":{"overageStatus":"allowed","unifiedWindows":{"five_hour":{"utilization":0.5}}}}|}
  in
  let observations = ref [] in
  Fun.protect
    ~finally:(fun () -> Usage.set_record_observer (fun ~scope:_ ~observed_at:_ _ -> ()))
    (fun () ->
      Usage.set_record_observer (fun ~scope:reported ~observed_at (accepted : Usage.report) ->
        if Runtime_quota_window.scope_equal scope reported then
          observations := (observed_at, accepted.windows) :: !observations);
      Usage.record ~scope ~observed_at:201. rejected;
      Usage.record ~scope ~observed_at:200. allowed;
      Usage.record ~scope ~observed_at:201. allowed;
      check bool "older and equal allowances leave the scope unreported" true
        (Usage.state ~scope = Not_reported_since_start);
      check bool "ordering alone does not list a scope" false (present ());
      check int "no ordering-only report reaches history" 0 (List.length !observations);

      Usage.record ~scope ~observed_at:200. with_plan;
      let is_five_hour_half (w : Usage.window) =
        w.kind = Usage.Five_hour && w.utilization = Usage.Fraction 0.5
      in
      let is_active_overage (w : Usage.window) =
        w.utilization = Usage.Credit_overage { in_use = true }
      in
      (match Usage.state ~scope with
       | Usage.Reported ({ window; _ }, []) when is_five_hour_half window -> ()
       | Usage.Reported _ | Usage.Reported_no_windows _ | Usage.Not_reported_since_start ->
         fail "the overage ordering must not discard or duplicate an unrelated plan row");
      (match !observations with
       | [ (at, [ window ]) ] when Float.equal at 200.0 && is_five_hour_half window -> ()
       | [] | _ :: _ ->
         fail "the overage ordering must not discard or duplicate an unrelated plan row");

      Usage.record ~scope ~observed_at:202. allowed;
      (match Usage.state ~scope with
       | Usage.Reported (_, [ { window; _ } ]) when is_active_overage window -> ()
       | Usage.Reported _ | Usage.Reported_no_windows _ | Usage.Not_reported_since_start ->
         fail "a later allowance should be public and reach history");
      (match !observations with
       | (at, [ window ]) :: _ when Float.equal at 202.0 && is_active_overage window -> ()
       | [] | _ :: _ ->
         fail "a later allowance should be public and reach history");
      check bool "a public plan or allowance lists the scope" true (present ()))
;;

let test_resolved_credential_state () =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let missing_env = "MASC_TEST_CRED_STATE_MISSING_9F2A" in
  let present_env = "MASC_TEST_CRED_STATE_PRESENT_9F2A" in
  Masc_test_deps.with_process_env present_env (Some "test-secret-value") @@ fun () ->
  Masc_test_deps.with_process_env missing_env None @@ fun () ->
  with_temp_file ~suffix:".key" "sk-file-secret" (fun key_file ->
    Unix.chmod key_file 0o600;
    Fun.protect
      ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
      (fun () ->
         let config =
           Printf.sprintf
             {|[providers.cred_configured]
display-name = "Configured HTTP"
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com/v1"
[providers.cred_configured.credentials]
type = "env"
key = %S

[providers.cred_missing]
display-name = "Missing HTTP"
protocol = "openai-compatible-http"
endpoint = "https://api.deepseek.com"
[providers.cred_missing.credentials]
type = "env"
key = %S

[providers.cred_file_http]
display-name = "File HTTP"
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com/v1"
[providers.cred_file_http.credentials]
type = "file"
path = %S

[providers.ollama]
display-name = "Local Ollama"
protocol = "ollama-http"
endpoint = "http://127.0.0.1:11434"

[providers.cred_cli]
display-name = "Claude CLI"
protocol = "claude-code"
command = "/usr/bin/true"

[providers.cred_cli_file_ok]
display-name = "Claude CLI File OK"
protocol = "claude-code"
command = "/usr/bin/true"
[providers.cred_cli_file_ok.credentials]
type = "file"
path = %S

[providers.cred_cli_only]
protocol = "claude-code"
command = "/usr/bin/true"
account-home = %S

[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "cred_configured", model = "m_http" }]

[runtime.orders.cred_missing]
steps = [{ service = "cred_missing", model = "m_http" }]

[runtime.orders.cred_file_http]
steps = [{ service = "cred_file_http", model = "m_http" }]

[runtime.orders.m_local]
steps = [{ service = "ollama", model = "m_local" }]

[runtime.orders.cred_cli]
steps = [{ service = "claude-code", model = "sonnet", accounts = ["cred_cli"] }]

[runtime.orders.cred_cli_file_ok]
steps = [{ service = "claude-code", model = "sonnet", accounts = ["cred_cli_file_ok"] }]

[runtime.orders.cred_cli_only]
steps = [{ service = "claude-code", model = "sonnet", accounts = ["cred_cli_only"] }]

[runtime.services.cred_configured.models.m_http]
max-context = 128000
tools-support = false

[runtime.services.cred_missing.models.m_http]
max-context = 128000
tools-support = false

[runtime.services.cred_file_http.models.m_http]
max-context = 128000
tools-support = false

[runtime.services.ollama.models.m_local]
max-context = 32768
tools-support = false

[runtime.services.claude-code.models.sonnet]
max-context = 200000
|}
             present_env
             missing_env
             key_file
             key_file
             (key_file ^ ".claude-home")
         in
         with_temp_file ~suffix:".toml" config (fun path ->
           match Runtime.init_default ~config_path:path with
           | Error msg -> failf "fixture runtime.toml should load: %s" msg
           | Ok () ->
             let accounts = accounts () in
             List.iter
               (fun (id, (expected : Runtime_credential_state.t)) ->
                  check bool (id ^ ": its runtime") true
                    ((runtime_row ~now:(Unix.gettimeofday ()) id).credential_state = expected);
                  check bool (id ^ ": its account") true
                    ((account_of accounts id).credential_state = expected))
               [ "cred_configured.m_http", Runtime_credential_state.Configured
               ; "cred_missing.m_http", Missing
               ; "cred_file_http.m_http", Configured
               ; "ollama.m_local", Not_required
               ; "cred_cli.sonnet", Client_managed
               ; "cred_cli_file_ok.sonnet", Configured
               ; "cred_cli_only.sonnet", Client_managed
               ];
             (* A Claude CLI row with a key file is charged to that key file
                (#56432), so it shares the account of the HTTP row reading the
                same file; the CLI row without one keeps its client home. *)
             let cli_home = account_label accounts "cred_cli.sonnet" in
             let key_file = account_of accounts "cred_file_http.m_http" in
             check string "a CLI row with a key file shares the key file's account"
               key_file.label (account_label accounts "cred_cli_file_ok.sonnet");
             check bool "the key file account names a file source" true
               (match key_file.credential_source with
                | Source_file _ -> true
                | Source_provider_row _ | Source_env _ | Source_official_client_home _ -> false);
             check bool "the CLI row without a key file keeps its own account" false
               (String.equal cli_home key_file.label);
             check bool "the managed-only CLI has a separate account home" false
               (String.equal cli_home (account_label accounts "cred_cli_only.sonnet")))))
;;

(* agy 1.2.11's answer to [agy -p "/usage" --output-format json], taken on
   2026-09-26. The last bucket is disabled: the weekly limit of its group is
   spent, so the 5-hour one does not apply. *)
let antigravity_usage_response =
  {|{"conversation_id":"","status":"SUCCESS","response":"Gemini Models\tWeekly Limit Remaining\t10%\t2026-09-30T02:25:23Z\nGemini Models\tFive Hour Limit Remaining\t75%\t2026-09-26T06:57:49Z\nClaude and GPT models\tWeekly Limit Remaining\t0%\t2026-09-28T07:40:27Z\nClaude and GPT models\tFive Hour Limit Remaining\tdisabled\t\n","duration_seconds":0,"num_turns":0,"usage":{"input_tokens":0,"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":0},"command":{"name":"usage","data":{"description":"Within each group, models share a weekly limit and a 5-hour limit. Quota is consumed proportionally to the cost of the tokens. Thus, limits will last longer with shorter tasks or using more cost-effective models. The 5-hour limit smooths out aggregate demand to fairly distribute global capacity across all users, while your weekly limit is tied directly to your individual tier.","groups":[{"name":"Gemini Models","description":"Models within this group: Gemini Flash, Gemini Pro","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","description":"You have used some of your weekly limit, it will fully refresh in 3 days, 23 hours.","window":"weekly","remaining_fraction":0.10123226791620255,"reset_time":"2026-09-30T02:25:23Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","description":"You have used some of your 5-hour limit, it will fully refresh in 4 hours, 28 minutes.","window":"5h","remaining_fraction":0.7511405348777771,"reset_time":"2026-09-26T06:57:49Z"}]},{"name":"Claude and GPT models","description":"Models within this group: Claude Opus, Claude Sonnet, GPT-OSS","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","description":"You have hit your weekly limit, it refreshes in 2 days, 5 hours. If on a supported paid plan, you can use AI credits in the interim or upgrade to a higher tier.","window":"weekly","remaining_fraction":0,"reset_time":"2026-09-28T07:40:27Z"},{"id":"3p-5h","name":"Five Hour Limit Remaining","description":"You have hit your weekly limit, the 5-hour limit does not currently apply. Your weekly limit will fully refresh in 2 days, 5 hours.","window":"5h","disabled":true,"remaining_fraction":0.41568121314048767}]}]}}}|}
;;

(* One bucket inside the envelope [agy] prints, for the refusals. *)
let antigravity_answer ?(status = "SUCCESS") ?(num_turns = 0) buckets =
  Printf.sprintf
    {|{"status":%S,"num_turns":%d,"command":{"name":"usage","data":{"groups":[{"name":"g","buckets":[%s]}]}}}|}
    status
    num_turns
    (String.concat "," buckets)
;;

let test_antigravity_history_groups () =
  let module History = Server_provider_usage_history in
  let scope provider_id = Runtime_quota_window.scope_of_credential ~provider_id None in
  let original = scope "groups-live" and restored = scope "groups-restored" in
  let legacy = scope "groups-legacy" and invalid = scope "groups-invalid" in
  Eio_main.run @@ fun env ->
  let base = Filename.temp_dir "masc-usage-groups-" "" in
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect
    ~finally:(fun () ->
      Usage.set_record_observer (fun ~scope:_ ~observed_at:_ _ -> ());
      Fs_compat.clear_fs ();
      Fs_compat.remove_tree base)
    (fun () ->
      let config = Workspace.default_config base in
      History.install config;
      let report =
        decode_ok (Usage.decode_antigravity_usage (Yojson.Safe.from_string antigravity_usage_response))
      in
      Usage.record ~scope:original ~observed_at:(Unix.gettimeofday ()) report;
      let store =
        Dated_jsonl.open_store
          (Dated_jsonl.Store.at (Workspace_utils.dated_store_root config) Provider_usage_history)
      in
      let rows = match Dated_jsonl.read_recent store 1 with
        | [ `List rows ] -> rows
        | _ -> fail "missing stored usage report"
      in
      (* Replay under fresh scopes so the in-memory report cannot answer. *)
      let copy scope change =
        let row json =
          let fields = List.remove_assoc "scope_id" (Yojson.Safe.Util.to_assoc json) in
          let fields = if List.mem_assoc "model_group" fields then change fields else fields in
          `Assoc (("scope_id", `String (History.scope_id scope)) :: fields)
        in
        Dated_jsonl.append store (`List (List.map row rows))
      in
      copy restored Fun.id;
      copy legacy (List.remove_assoc "model_group");
      copy invalid (fun fields ->
        if List.assoc_opt "limit_id" fields = Some (`String "gemini-5h") then
          ("model_group", `Assoc [ "index", `Int 2; "count", `Int 2 ])
          :: List.remove_assoc "model_group" fields
        else fields);
      (match History.restore config ~now:(Unix.gettimeofday ()) ~scopes:[restored; legacy; invalid] with
       | Ok () -> ()
       | Error err -> fail err);
      let groups scope =
        match Usage.state ~scope with
        | Reported (first, rest) ->
            List.map (fun (r : Usage.recorded) ->
              r.window.limit_id,
              Option.map (fun (g : Usage.Model_group.t) -> g.index, g.count) r.window.model_group)
              (first :: rest)
        | Not_reported_since_start | Reported_no_windows _ -> fail "missing model groups"
      in
      let expected =
        [ Some "3p-weekly", Some (1, 2)
        ; Some "gemini-5h", Some (0, 2)
        ; Some "gemini-weekly", Some (0, 2) ]
      in
      let grouped = list (pair (option string) (option (pair int int))) in
      check grouped "group membership survives window sorting" expected (groups restored);
      check grouped "a legacy row has no inferred group"
        (List.map (fun (id, _) -> id, None) expected) (groups legacy);
      check bool "an out-of-range group leaves the entire report out" true
        (Usage.state ~scope:invalid = Not_reported_since_start))
;;

let test_antigravity_usage () =
  check (list string) "every bucket that applies; used is 1 - remaining_fraction"
    [ "limit=gemini-weekly seven_day fraction 0.898768 resets=1790735123 role=gates"
    ; "limit=gemini-5h five_hour fraction 0.248859 resets=1790405869 role=gates"
    ; "limit=3p-weekly seven_day fraction 1 resets=1790581227 role=gates"
    ]
    (decoded_windows Usage.decode_antigravity_usage ~source:"antigravity.usage"
       antigravity_usage_response);
  check (list string) "a bucket without a reset time keeps none"
    [ "limit=b five_hour fraction 0.5 resets=- role=gates" ]
    (decoded_windows Usage.decode_antigravity_usage ~source:"antigravity.usage"
       (antigravity_answer [ {|{"id":"b","window":"5h","remaining_fraction":0.5}|} ]));
  check string "an answer that ran a turn is refused"
    "antigravity-usage.num_turns must be 0 (a usage answer runs no turn)"
    (refused Usage.decode_antigravity_usage (antigravity_answer ~num_turns:1 []));
  check string "a failed answer is refused"
    "antigravity-usage.status must be SUCCESS"
    (refused Usage.decode_antigravity_usage (antigravity_answer ~status:"ERROR" []));
  check string "another command's answer is refused"
    "antigravity-usage.command.name must be usage"
    (refused Usage.decode_antigravity_usage
       {|{"status":"SUCCESS","num_turns":0,"command":{"name":"quota","data":{"groups":[]}}}|});
  check string "a window other than 5h or weekly is refused, not guessed"
    "antigravity-usage.command.data.groups[0].buckets[0].window must be \"5h\" or \"weekly\""
    (refused Usage.decode_antigravity_usage
       (antigravity_answer [ {|{"id":"b","window":"daily","remaining_fraction":0.5}|} ]));
  check string "a remaining fraction above 1 is refused"
    "antigravity-usage.command.data.groups[0].buckets[0].remaining_fraction must be within 0..1"
    (refused Usage.decode_antigravity_usage
       (antigravity_answer [ {|{"id":"b","window":"5h","remaining_fraction":1.5}|} ]));
  check string "a reset time that is not RFC 3339 is refused"
    "antigravity-usage.command.data.groups[0].buckets[0].reset_time must be an RFC 3339 time"
    (refused Usage.decode_antigravity_usage
       (antigravity_answer
          [ {|{"id":"b","window":"5h","remaining_fraction":0.5,"reset_time":"tomorrow"}|} ]));
  check string "first malformed bucket keeps both nonzero indices"
    "antigravity-usage.command.data.groups[1].buckets[1].remaining_fraction must be within 0..1"
    (refused Usage.decode_antigravity_usage
       {|{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[
         {"name":"first","buckets":[{"id":"a","window":"5h","remaining_fraction":0.7}]},
         {"name":"second","buckets":[
           {"id":"b","window":"weekly","remaining_fraction":0.3},
           {"id":"c","window":"5h","remaining_fraction":2},
           {"id":"d","window":"daily","remaining_fraction":0.4}]}
       ]}}}|});
  check string "one bucket id stated twice is refused"
    "antigravity-usage.command.data states the window (limit b, 5h) twice"
    (refused Usage.decode_antigravity_usage
       (antigravity_answer
          [ {|{"id":"b","window":"5h","remaining_fraction":0.5}|}
          ; {|{"id":"b","window":"5h","remaining_fraction":0.4}|}
          ]))
;;

let test_antigravity_version () =
  let version = Alcotest.(option (triple int int int)) in
  check version "the CLI's own line" (Some (1, 2, 11))
    (Runtime_antigravity_usage.parse_version "1.2.11\n");
  check version "a prefix is not a version" None
    (Runtime_antigravity_usage.parse_version "v1.2.11");
  check version "two parts are not a version" None
    (Runtime_antigravity_usage.parse_version "1.2");
  check version "a suffix is not a version" None
    (Runtime_antigravity_usage.parse_version "1.2.11-beta");
  check (triple int int int) "the first print-mode /usage without a turn" (1, 1, 11)
    Runtime_antigravity_usage.minimum_version
;;

(* muse 1.4.25's answer to [muse usage --json], taken on 2026-11-30. *)
let muse_usage_response =
  {|{"schemaVersion":1,"allowance":{"tier":"Muse Code Power Usage","window":{"usedPercent":55,"resetsAtMs":1796029379000},"weekly":{"usedPercent":24,"resetsAtMs":1796601600000},"asOfMs":1796028986836,"source":"mint"},"reason":null,"hint":null}|}
;;

let muse_answer ?(schema_version = 1) ~window ~weekly () =
  Printf.sprintf
    {|{"schemaVersion":%d,"allowance":{"window":%s,"weekly":%s,"asOfMs":1796028986836},"reason":null,"hint":null}|}
    schema_version
    window
    weekly
;;

let muse_window_of ~used ~resets_ms = Printf.sprintf {|{"usedPercent":%d,"resetsAtMs":%d}|} used resets_ms
let decode_muse_report json = Result.map snd (Usage.decode_muse_usage json)

let test_muse_usage () =
  check (list string) "the current window keeps its key, weekly is seven days, both gate"
    [ {|limit=- label "window" percent 55 resets=1796029379 role=gates|}
    ; "limit=- seven_day percent 24 resets=1796601600 role=gates"
    ]
    (decoded_windows decode_muse_report ~source:"muse.usage" muse_usage_response);
  (match Usage.decode_muse_usage (Yojson.Safe.from_string muse_usage_response) with
   | Ok (observed_at, (_ : Usage.report)) ->
     check (float 1e-6) "observed at the host's asOfMs" 1796028986.836 observed_at
   | Error error -> failf "refused: %s" (Usage.decode_error_to_string error));
  check (list string) "over quota above 100 percent is kept as stated"
    [ {|limit=- label "window" percent 130 resets=1796029379 role=gates|}
    ; "limit=- seven_day percent 100 resets=1796601600 role=gates"
    ]
    (decoded_windows decode_muse_report ~source:"muse.usage"
       (muse_answer
          ~window:(muse_window_of ~used:130 ~resets_ms:1796029379000)
          ~weekly:(muse_window_of ~used:100 ~resets_ms:1796601600000)
          ()));
  check string "a withheld allowance keeps the CLI's reason"
    "muse-usage.allowance is not stated: not signed in"
    (refused decode_muse_report
       {|{"schemaVersion":1,"allowance":null,"reason":"not signed in","hint":null}|});
  check string "a withheld allowance without a reason"
    "muse-usage.allowance is not stated"
    (refused decode_muse_report {|{"schemaVersion":1,"reason":null}|});
  check string "another schema version is refused"
    "muse-usage.schemaVersion must be 1"
    (refused decode_muse_report
       (muse_answer ~schema_version:2
          ~window:(muse_window_of ~used:1 ~resets_ms:1)
          ~weekly:(muse_window_of ~used:1 ~resets_ms:1)
          ()));
  check string "a negative percent is refused"
    "muse-usage.allowance.window.usedPercent must be 0 or more"
    (refused decode_muse_report
       (muse_answer
          ~window:(muse_window_of ~used:(-1) ~resets_ms:1)
          ~weekly:(muse_window_of ~used:1 ~resets_ms:1)
          ()));
  check string "a reset of 0 is refused"
    "muse-usage.allowance.weekly.resetsAtMs must be greater than 0"
    (refused decode_muse_report
       (muse_answer
          ~window:(muse_window_of ~used:1 ~resets_ms:1)
          ~weekly:(muse_window_of ~used:1 ~resets_ms:0)
          ()));
  check string "a missing weekly window is refused"
    "muse-usage.allowance.weekly is missing"
    (refused decode_muse_report
       {|{"schemaVersion":1,"allowance":{"window":{"usedPercent":1,"resetsAtMs":1},"asOfMs":1}}|})
;;

let test_muse_version () =
  let version = Alcotest.(option (triple int int int)) in
  check version "the CLI's own line" (Some (1, 4, 25))
    (Runtime_muse_usage.parse_version "Muse Code 1.4.25 (1.4.25-R9361.1)\n");
  check version "a line without the build" (Some (1, 4, 25))
    (Runtime_muse_usage.parse_version "Muse Code 1.4.25");
  check version "a bare version is not the CLI's line" None
    (Runtime_muse_usage.parse_version "1.4.25");
  check version "another product is not muse" None
    (Runtime_muse_usage.parse_version "Grok Build 1.4.25");
  check version "a build word outside parentheses is refused" None
    (Runtime_muse_usage.parse_version "Muse Code 1.4.25 beta");
  check version "a suffix is not a version" None
    (Runtime_muse_usage.parse_version "Muse Code 1.4.25-rc1");
  check (triple int int int) "the release measured to answer usage without a turn" (1, 4, 25)
    Runtime_muse_usage.minimum_version
;;

(* A fake muse that logs its working folder, the update switch it was given
   and its arguments, then answers [--version] with [version_line] and
   [usage --json] with [muse_usage_response]. *)
let fake_muse ~version_line =
  let dir = Filename.temp_dir "masc-test-fake-muse-" "" in
  let path = Filename.concat dir "muse" in
  let log = Filename.concat dir "calls.log" in
  Out_channel.with_open_text path (fun oc ->
    Printf.fprintf oc
      "#!/bin/sh\n\
       echo \"$(pwd) update=$MUSE_NO_AUTO_UPDATE args=$*\" >> %s\n\
       case \"$1\" in\n\
      \  --version) echo %s ;;\n\
      \  usage) printf '%%s' %s ;;\n\
      \  *) exit 3 ;;\n\
       esac\n"
      (Filename.quote log)
      (Filename.quote version_line)
      (Filename.quote muse_usage_response));
  Unix.chmod path 0o755;
  path, log
;;

let remove_fake_muse cli_path =
  let dir = Filename.dirname cli_path in
  Array.iter (fun name -> Sys.remove (Filename.concat dir name)) (Sys.readdir dir);
  Sys.rmdir dir
;;

let logged_calls log =
  In_channel.with_open_text log In_channel.input_all
  |> String.split_on_char '\n'
  |> List.filter (fun line -> not (String.equal line ""))
  |> List.map (fun line ->
    match String.index_opt line ' ' with
    | Some i -> String.sub line 0 i, String.sub line (i + 1) (String.length line - i - 1)
    | None -> line, "")
;;

let test_muse_read () =
  let cli_path, log = fake_muse ~version_line:"Muse Code 1.4.25 (1.4.25-R9361.1)" in
  (match Runtime_muse_usage.read ~cli_path ~strip_env:[] with
   | Ok (observed_at, (report : Usage.report)) ->
     check (float 1e-6) "the host's asOfMs" 1796028986.836 observed_at;
     check int "both windows" 2 (List.length report.windows)
   | Error error -> failf "read failed: %s" (Runtime_muse_usage.error_to_string error));
  let calls = logged_calls log in
  check (list string) "the version first, then usage, each with the host's update switch"
    [ "update=1 args=--version"; "update=1 args=usage --json" ]
    (List.map snd calls);
  List.iter
    (fun (folder, (_ : string)) ->
       check bool "the working folder is removed after the read" false (Sys.file_exists folder))
    calls;
  Masc_test_deps.with_process_env "PATH" (Some "/usr/bin:/bin") (fun () ->
    Masc_test_deps.with_process_env "MUSE_INSTALL_DIR" (Some (Filename.dirname cli_path))
      (fun () ->
         check bool "a bare command is looked for as a turn looks for it" true
           (Result.is_ok (Runtime_muse_usage.read ~cli_path:"muse" ~strip_env:[]))));
  let old_cli, old_log = fake_muse ~version_line:"Muse Code 1.4.24 (1.4.24-R1)" in
  (match Runtime_muse_usage.read ~cli_path:old_cli ~strip_env:[] with
   | Error (Runtime_muse_usage.Version_too_old "1.4.24") -> ()
   | Error error -> failf "unexpected error: %s" (Runtime_muse_usage.error_to_string error)
   | Ok _ -> fail "an older muse was asked for its usage");
  check (list string) "an older muse is never sent usage, which it could take as a prompt"
    [ "update=1 args=--version" ]
    (List.map snd (logged_calls old_log));
  let odd_cli, odd_log = fake_muse ~version_line:"muse dev build" in
  (match Runtime_muse_usage.read ~cli_path:odd_cli ~strip_env:[] with
   | Error (Runtime_muse_usage.Version_unreadable "muse dev build") -> ()
   | Error error -> failf "unexpected error: %s" (Runtime_muse_usage.error_to_string error)
   | Ok _ -> fail "a muse with an unreadable version was asked for its usage");
  check int "an unreadable version is never sent usage" 1 (List.length (logged_calls odd_log));
  List.iter remove_fake_muse [ cli_path; old_cli; odd_cli ]
;;

(* --- Reading scopes: the fetch is injected, so no request leaves. --- *)

module Read = Runtime_provider_usage_read

let http_readable ~provider_id ~url ~key ~refresh_s =
  { Read.scope = Runtime_quota_window.scope_of_credential ~provider_id None
  ; how =
      Http
        { credential = Llm_provider.Provider_config.Static_credential, Llm_provider.Secret.of_string key
        ; usage_read = { shape = Runtime_schema.Ollama_balance; url; refresh_s; credit_url = None }
        }
  }
;;

let reported scope =
  match Usage.state ~scope with
  | Usage.Reported _ -> true
  | Usage.Reported_no_windows _ -> true
  | Usage.Not_reported_since_start -> false
;;

let codex_exec : Runtime_execution.codex_app_server =
  { Runtime_execution.cli_path = "/usr/bin/true"; account_home = Masc_test_deps.codex_account (); model = None; speed = None; timeout_s = 1.0 }

let antigravity_read : Read.antigravity_read =
  { Read.cli_path = "/usr/bin/true"; oauth_source = "/nonexistent/oauth" }

let no_antigravity ~scope:_ _ = fail "an Antigravity read was asked for"
let no_muse ~scope:_ _ = fail "a Muse Code read was asked for"

let muse_exec : Runtime_execution.acp_client =
  { driver = Runtime_acp_driver.Muse_code
  ; cli_path = "/usr/bin/true"
  ; args = [ "acp" ]
  ; strip_env = []
  ; skills_dirs = []
  ; model = Runtime_acp_driver.keep_cli_default
  ; effort = None
  ; mode = None
  ; contributor_mode = Runtime_acp_driver.default_contributor_mode
  ; oauth_source = None
  }

(* agy answers [/usage] for the account whose OAuth file an ACP binding of
   the Antigravity driver declares. A binding that declares none has no
   account to read. *)
let test_an_antigravity_read_takes_the_acp_binding () =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  with_temp_file ~suffix:".json" (Masc_test_deps.antigravity_oauth_fixture "usage-fixture")
  @@ fun oauth_file ->
  Unix.chmod oauth_file 0o600;
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       let config =
         Printf.sprintf
           {|[providers.agy_signed_in]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"
args = ["acp"]
credentials = { type = "file", path = %S }

[providers.agy_no_account]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"
args = ["acp"]

[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "antigravity", model = "m_agy", accounts = ["agy_signed_in"] }]

[runtime.orders.agy_no_account]
steps = [{ service = "antigravity", model = "m_agy", accounts = ["agy_no_account"] }]

[runtime.services.antigravity.models.m_agy]
max-context = 128000
|}
           oauth_file
       in
       with_temp_file ~suffix:".toml" config (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "fixture runtime.toml should load: %s" msg
         | Ok () ->
           let how id =
             match Runtime.get_runtime_by_id id with
             | None -> failf "runtime %s should load" id
             | Some runtime -> Read.For_testing.how_of_runtime runtime
           in
           (match how "agy_signed_in.m_agy" with
            | Some (Read.Antigravity { cli_path; oauth_source }) ->
              check string "the read runs the binding's agy" "/usr/bin/true" cli_path;
              check string "on the binding's OAuth file" oauth_file oauth_source
            | Some (Read.Codex _ | Read.Muse _ | Read.Http _) | None ->
              fail "an ACP Antigravity binding with an OAuth file is read through agy");
           check bool "a binding without an OAuth file has no account to read" true
             (Option.is_none (how "agy_no_account.m_agy"))))

let test_http_empty_report_replaces_old_limit () =
  let account =
    { Read.scope = Runtime_quota_window.scope_of_credential
        ~provider_id:"usage_http_empty_report" None
    ; how = Read.Http
        { credential = Llm_provider.Provider_config.Static_credential, Llm_provider.Secret.of_string "fixture-key"
        ; usage_read = { shape = Runtime_schema.Openrouter_key;
            url = "https://usage.invalid/key"; refresh_s = None; credit_url = None }
        }
    } in
  let read body =
    Read.read_scopes ~codex:(fun ~scope:_ _ -> fail "unexpected Codex read")
      ~antigravity:no_antigravity ~muse:no_muse ~fetch:(fun ~api_key:_ _ -> Ok body) [account] in
  read {|{"data":{"limit":20,"limit_remaining":0}}|};
  (match Usage.state ~scope:account.scope with
   | Usage.Reported ({ window = { utilization = Usd { used; limit = Some limit }; _ }; _ }, []) ->
       check (float 0.) "initial HTTP report has a spent credit cap" limit used
   | _ -> fail "initial HTTP credit report was not recorded");
  read {|{"data":{"limit":null}}|};
  match Usage.state ~scope:account.scope with
  | Usage.Reported_no_windows { source = Openrouter_key_read; _ } -> ()
  | _ -> fail "successful empty HTTP report left its old credit cap behind"
;;

let test_openrouter_primary_and_credit_reads_are_independent () =
  let run ~provider_id ~bad_url ?(raise_on_bad = false) () =
    let key_url = "https://usage.invalid/key" in
    let credits_url = "https://usage.invalid/credits" in
    let account =
      { Read.scope = Runtime_quota_window.scope_of_credential ~provider_id None
      ; how = Read.Http
          { credential = Llm_provider.Provider_config.Static_credential, Llm_provider.Secret.of_string "fixture-key"
          ; usage_read =
              { shape = Runtime_schema.Openrouter_key
              ; url = key_url
              ; refresh_s = None
              ; credit_url = Some credits_url
              }
          }
      }
    in
    let fetched = ref [] in
    let fetch ~api_key:_ url =
      fetched := url :: !fetched;
      if String.equal url bad_url && raise_on_bad then failwith "connection closed by peer"
      else if String.equal url bad_url then Ok "not-json"
      else if String.equal url key_url then Ok {|{"data":{"limit":20,"limit_remaining":15}}|}
      else Ok {|{"data":{"total_credits":100.5,"total_usage":25.75}}|}
    in
    Read.read_scopes ~codex:(fun ~scope:_ _ -> fail "unexpected Codex read")
      ~antigravity:no_antigravity ~muse:no_muse ~fetch [account];
    check (list string) "both declared endpoints were attempted" [credits_url; key_url] !fetched;
    match Usage.state ~scope:account.scope with
    | Usage.Reported (first, rest) ->
        List.map (fun (row : Usage.recorded) -> Usage.source_to_string row.source) (first :: rest)
    | Usage.Not_reported_since_start | Usage.Reported_no_windows _ -> []
  in
  check (list string) "a key-read failure leaves the account Credit report"
    ["openrouter.credits"]
    (run ~provider_id:"usage_openrouter_primary_failed" ~bad_url:"https://usage.invalid/key" ());
  check (list string) "a credit-read failure leaves the API key usage report"
    ["openrouter.key"]
    (run ~provider_id:"usage_openrouter_credit_failed" ~bad_url:"https://usage.invalid/credits" ());
  check (list string) "a raising key read still attempts the account Credit read"
    ["openrouter.credits"]
    (run ~provider_id:"usage_openrouter_primary_raised" ~bad_url:"https://usage.invalid/key"
       ~raise_on_bad:true ())
;;

let test_failed_background_schedule_releases_scope () =
  Eio_main.run (fun _env ->
    let scope =
      Runtime_quota_window.scope_of_credential
        ~provider_id:"usage_read_fork_failure" None
    in
    let reads = ref 0 in
    let read () = incr reads in
    let closed_switch = Eio.Switch.run (fun sw -> sw) in
    let failed =
      Read.For_testing.start_background ~scope
        ~fork:(Eio.Fiber.fork ~sw:closed_switch) ~read
    in
    check bool "closed root cannot schedule a read" true
      (failed = Read.Scheduling_failed);
    check int "failed fork started no read" 0 !reads;
    let retried =
      Eio.Switch.run (fun sw ->
        Read.For_testing.start_background ~scope
          ~fork:(Eio.Fiber.fork ~sw) ~read)
    in
    check bool "released account can schedule a later read" true
      (retried = Read.Started);
    check int "later read ran once" 1 !reads)
;;

(* One scope raising, over HTTP or through an official client, is logged
   and the scopes after it are still read. *)
let test_a_raising_scope_does_not_stop_the_rest () =
  let raising = http_readable ~provider_id:"usage_read_raises" ~url:"https://raise.invalid" ~key:"k" ~refresh_s:None in
  let codex_raising =
    { Read.scope = Runtime_quota_window.scope_of_credential ~provider_id:"usage_read_codex_raises" None
    ; how = Codex codex_exec
    }
  in
  let antigravity_raising =
    { Read.scope =
        Runtime_quota_window.scope_of_credential ~provider_id:"usage_read_antigravity_raises" None
    ; how = Antigravity antigravity_read
    }
  in
  let muse_raising =
    { Read.scope = Runtime_quota_window.scope_of_credential ~provider_id:"usage_read_muse_raises" None
    ; how = Muse muse_exec
    }
  in
  let after = http_readable ~provider_id:"usage_read_after" ~url:"https://ok.invalid" ~key:"k" ~refresh_s:None in
  let fetch ~api_key:_ url =
    if String.equal url "https://ok.invalid"
    then Ok ollama_balance_response
    else failwith "connection closed by peer"
  in
  let codex ~scope:_ _ = failwith "codex app-server died" in
  let antigravity ~scope:_ _ = failwith "agy died" in
  let muse_asked = ref false in
  let muse ~scope:_ (_ : Runtime_execution.acp_client) =
    muse_asked := true;
    failwith "muse died"
  in
  Read.read_scopes ~codex ~antigravity ~muse ~fetch
    [ raising; codex_raising; antigravity_raising; muse_raising; after ];
  check bool "the Muse Code scope went to the muse read" true !muse_asked;
  check bool "the raising scope recorded nothing" false (reported raising.scope);
  check bool "the scope after it was read" true (reported after.scope)
;;

(* An empty key is refused before any request. *)
let test_an_empty_key_sends_no_request () =
  let empty = http_readable ~provider_id:"usage_read_empty_key" ~url:"https://ok.invalid" ~key:"" ~refresh_s:None in
  let fetch ~api_key:_ _ = fail "a request was sent with an empty key" in
  Read.read_scopes ~codex:(fun ~scope:_ _ -> Ok ()) ~antigravity:no_antigravity ~muse:no_muse ~fetch
    [ empty ];
  check bool "nothing recorded" false (reported empty.scope)
;;

(* After a 403 only a window that gates model calls may rest the account:
   Z.AI's TIME_LIMIT counts MCP and tool calls, OpenRouter's free-model daily
   requests count free models only. *)
let refusal_read decode body =
  match
    Runtime_provider_usage_read.account_refusal_read_of_report
      (decode_ok (decode (Yojson.Safe.from_string body)))
  with
  | Runtime_provider_usage_read.Spent_until resets_at ->
    Printf.sprintf "spent until %.0f" resets_at
  | Spent_without_reset -> "spent without reset"
  | No_window_spent -> "no window spent"
;;

let test_only_gating_windows_explain_a_refusal () =
  check string "a spent Z.AI TIME_LIMIT with token headroom is not a spent quota"
    "no window spent"
    (refusal_read Usage.decode_zai_quota_limit
       {|{"success":true,"data":{"limits":[{"type":"TIME_LIMIT","unit":5,"number":1,"percentage":100,"nextResetTime":1790326488000},{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":4,"nextResetTime":1790259391000}]}}|});
  check string "the reset comes from the spent gating window only"
    "spent until 1790259391"
    (refusal_read Usage.decode_zai_quota_limit
       {|{"success":true,"data":{"limits":[{"type":"TIME_LIMIT","unit":5,"number":1,"percentage":100,"nextResetTime":1790999999000},{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":100,"nextResetTime":1790259391000}]}}|});
  check string "an unknown Z.AI limit type rests nothing"
    "no window spent"
    (refusal_read Usage.decode_zai_quota_limit
       {|{"success":true,"data":{"limits":[{"type":"CREDIT_LIMIT","unit":3,"number":5,"percentage":100,"nextResetTime":1790259391000}]}}|});
  check string "spent free-model requests are not a spent quota"
    "no window spent"
    (refusal_read Usage.decode_openrouter_key
       {|{"data":{"limit":100,"limit_remaining":40,"free_model_daily_requests":{"used":50,"limit":50}}}|});
  check string "a spent Ollama weekly window with no purchased balance rests until its reset"
    "spent until 1791763200"
    (refusal_read Usage.decode_ollama_balance
       {|{"included":{"session":{"remaining_percent":83.86,"resets_at":"2026-10-07T08:00:00Z"},"weekly":{"remaining_percent":0,"resets_at":"2026-10-12T00:00:00Z"}},"purchased":{"balance_usd":0}}|});
  check string "a spent Ollama window that the purchased balance pays past is not a spent quota"
    "no window spent"
    (refusal_read Usage.decode_ollama_balance
       {|{"included":{"session":{"remaining_percent":0,"resets_at":"2026-10-07T08:00:00Z"},"weekly":{"remaining_percent":0,"resets_at":"2026-10-12T00:00:00Z"}},"purchased":{"balance_usd":4.5}}|});
  check string "a spent OpenRouter API key credit limit states no reset"
    "spent without reset"
    (refusal_read Usage.decode_openrouter_key
       {|{"data":{"limit":100,"limit_remaining":0}}|});
  check string "a spent Kimi 5-hour count rests until its reset"
    "spent until 1790262616"
    (refusal_read Usage.decode_kimi_coding_usages
       {|{"usage":{"limit":"100","used":"85","resetTime":"2026-09-30T10:10:16Z"},"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"100","resetTime":"2026-09-24T15:10:16Z"}}]}|});
  check string "one short of the limit is headroom"
    "no window spent"
    (refusal_read Usage.decode_kimi_coding_usages
       {|{"usage":{"limit":"100","used":"85","resetTime":"2026-09-30T10:10:16Z"},"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"99","resetTime":"2026-09-24T15:10:16Z"}}]}|});
  (* A Codex spent-usage refusal does not name the limit that refused it. The
     read lists every metered limit, so a bucket that resets in a week must not
     hold a call whose bucket resets in an hour: the rest ends when the first
     spent limit has room again. *)
  check string "spent buckets of two Codex limits rest until the earliest has room"
    "spent until 1790300000"
    (refusal_read decode_codex_read
       {|{"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790300000}},"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790300000},"secondary":null},"codex_other":{"primary":{"usedPercent":100,"windowDurationMins":10080,"resetsAt":1790900000},"secondary":null}}}|});
  check string "an unrepresentable Codex date leaves the refusal undated"
    "spent without reset"
    (refusal_read decode_codex_read
       {|{"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790300000000}}}|});
  check string "two spent windows of one Codex limit rest until the later reset"
    "spent until 1790900000"
    (refusal_read decode_codex_read
       {|{"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790300000}},"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790300000},"secondary":{"usedPercent":100,"windowDurationMins":10080,"resetsAt":1790900000}},"codex_other":{"primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1790301000},"secondary":null}}}|});
  (* A spent limit that states no reset has an unknown bound, and it may be
     the limit that refused the call, so the earliest of the others is not a
     rest the call can count on. *)
  check string "a spent limit without a reset among several names no rest"
    "spent without reset"
    (refusal_read decode_codex_read
       {|{"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790300000}},"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790300000},"secondary":null},"codex_other":{"primary":{"usedPercent":100,"windowDurationMins":10080},"secondary":null}}}|});
  check string "one limit with a spent window without a reset names no rest"
    "spent without reset"
    (refusal_read decode_codex_read
       {|{"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790300000},"secondary":{"usedPercent":100,"windowDurationMins":10080}},"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790300000},"secondary":{"usedPercent":100,"windowDurationMins":10080}}}}|})
;;

(* --- Repeating a read: [run_full]'s clock moves only when every fiber
   waits, so periods of minutes cost no real time. The catalogue is a ref
   that a fetch changes, the way a config save changes the runtime
   catalogue between two repeats. --- *)

let start_period_s = 600.0
let changed_period_s = 60.0
let second_account_period_s = 900.0

let fetch_counting counts ~on_fetch ~api_key:_ url =
  let count = 1 + Option.value ~default:0 (Hashtbl.find_opt counts url) in
  Hashtbl.replace counts url count;
  on_fetch url count;
  Ok ollama_balance_response
;;

let fetched counts url = Option.value ~default:0 (Hashtbl.find_opt counts url)

(* The first read changes the declared period and the second removes the
   account. The period a lookup finds is the wait after that read, so the
   waits are the start period, the start period again (found before the
   change), then the changed period; the lookup after it finds nothing and
   the repeats end. *)
let test_repeats_follow_the_catalogue_and_end_when_it_drops_the_account () =
  Eio_mock.Backend.run_full
  @@ fun env ->
  let clock = env#clock in
  let url = "https://ok.invalid/follow" in
  let account refresh_s =
    http_readable ~provider_id:"usage_refresh_follows" ~url ~key:"k" ~refresh_s
  in
  let catalogue = ref [ account (Some start_period_s) ] in
  let counts = Hashtbl.create 1 in
  let on_fetch _url = function
    | 1 -> catalogue := [ account (Some changed_period_s) ]
    | _ -> catalogue := []
  in
  let started = Eio.Time.now clock in
  Read.refresh_readables
    ~clock
    ~fetch:(fetch_counting counts ~on_fetch)
    ~catalogue:(fun () -> !catalogue);
  check int "two repeats before the account left" 2 (fetched counts url);
  check (float 1e-6) "the waits the catalogue declared"
    (start_period_s +. start_period_s +. changed_period_s)
    (Eio.Time.now clock -. started);
  check bool "a repeat recorded its answer" true
    (reported (account None).scope)
;;

(* Two accounts repeat side by side on their own periods. An account whose
   static key is empty, and one that declares no refresh, never repeat. *)
let test_only_accounts_that_can_answer_repeat_each_on_its_period () =
  Eio_mock.Backend.run_full
  @@ fun env ->
  let clock = env#clock in
  let first = "https://ok.invalid/first" in
  let second = "https://ok.invalid/second" in
  let empty_key = "https://ok.invalid/empty-key" in
  let no_refresh = "https://ok.invalid/no-refresh" in
  let catalogue =
    ref
      [ http_readable ~provider_id:"usage_refresh_first" ~url:first ~key:"k"
          ~refresh_s:(Some start_period_s)
      ; http_readable ~provider_id:"usage_refresh_second" ~url:second ~key:"k"
          ~refresh_s:(Some second_account_period_s)
      ; http_readable ~provider_id:"usage_refresh_empty_key" ~url:empty_key ~key:""
          ~refresh_s:(Some start_period_s)
      ; http_readable ~provider_id:"usage_refresh_none" ~url:no_refresh ~key:"k"
          ~refresh_s:None
      ]
  in
  let counts = Hashtbl.create 4 in
  let total = ref 0 in
  (* Reads land at 600 (first), 900 (second) and 1200 (first); the third
     empties the catalogue, so both accounts stop at their next lookup. *)
  let on_fetch _url _count =
    incr total;
    if !total = 3 then catalogue := []
  in
  Read.refresh_readables
    ~clock
    ~fetch:(fetch_counting counts ~on_fetch)
    ~catalogue:(fun () -> !catalogue);
  check int "the first account, every 600 s" 2 (fetched counts first);
  check int "the second account, every 900 s" 1 (fetched counts second);
  check int "an empty static key is never repeated" 0 (fetched counts empty_key);
  check int "an account without refresh-s is never repeated" 0 (fetched counts no_refresh)
;;

(* A repeat whose read raises is logged, and the next repeat still reads. *)
let test_a_raising_repeat_does_not_end_the_repeats () =
  Eio_mock.Backend.run_full
  @@ fun env ->
  let clock = env#clock in
  let readable =
    http_readable ~provider_id:"usage_refresh_raises_once" ~url:"https://ok.invalid" ~key:"k"
      ~refresh_s:(Some changed_period_s)
  in
  let catalogue = ref [ readable ] in
  let fetches = ref 0 in
  let fetch ~api_key:_ _ =
    incr fetches;
    if !fetches = 1
    then failwith "connection reset by peer"
    else (
      catalogue := [];
      Ok ollama_balance_response)
  in
  Read.refresh_readables ~clock ~fetch ~catalogue:(fun () -> !catalogue);
  check int "the repeat after the raising one still read" 2 !fetches;
  check bool "the later read recorded its answer" true (reported readable.scope)
;;

let test_catalogue_publication_wakes_usage_reads () =
  Eio_mock.Backend.run_full @@ fun env ->
  let clock = env#clock in
  let current = ref [] and revision = ref 0 in
  let changed = Eio.Condition.create () and read_done = Eio.Condition.create () in
  let http_count = ref 0 and codex_count = ref 0 in
  let publish accounts =
    current := accounts;
    incr revision;
    Eio.Condition.broadcast changed
  in
  let await_change ~after = Eio.Condition.loop_no_mutex changed (fun () ->
    if !revision > after then Some !revision else None) in
  let await_count count expected = Eio.Condition.loop_no_mutex read_done (fun () ->
    if !count >= expected then Some () else None) in
  let codex ~scope:_ _ =
    incr codex_count;
    Eio.Condition.broadcast read_done;
    Ok () in
  let fetch ~api_key:_ _ =
    incr http_count;
    Eio.Condition.broadcast read_done;
    Ok ollama_balance_response in
  let http = http_readable ~provider_id:"usage_added_after_setup"
      ~url:"https://ok.invalid/added" ~key:"k" ~refresh_s:(Some changed_period_s) in
  let codex_account =
    { Read.scope = Runtime_quota_window.scope_of_credential ~provider_id:"usage_added_codex" None
    ; how = Codex codex_exec } in
  Eio.Fiber.first
    (fun () -> Read.watch_readables ~clock ~codex ~antigravity:no_antigravity ~muse:no_muse ~fetch
      ~resting_period_s:(fun () -> second_account_period_s)
      ~catalogue:(fun () -> !current) ~revision:(fun () -> !revision) ~await_change)
    (fun () ->
      Eio.Fiber.yield ();
      check int "an empty initial catalogue makes no HTTP request" 0 !http_count;
      publish [codex_account];
      await_count codex_count 1;
      publish [http];
      await_count http_count 1;
      await_count http_count 2;
      check int "new HTTP account repeats without restarting the worker" 2 !http_count;
      publish [];
      Eio.Fiber.yield ();
      publish [http];
      await_count http_count 3;
      check int "restored account gets an immediate read" 3 !http_count)
;;

(* A resting account gets no turn, so nothing else would say that its limit
   opened before the stated reset. An account that does not rest is not read
   again, and neither is the resting one once it has room. *)
let test_a_resting_account_is_read_until_it_has_room () =
  let module Q = Runtime_quota_window in
  Q.reset_for_testing ();
  Fun.protect ~finally:Q.reset_for_testing @@ fun () ->
  Eio_mock.Backend.run_full @@ fun env ->
  let clock = env#clock in
  let account provider_id =
    { Read.scope = Q.scope_of_credential ~provider_id None; how = Codex codex_exec } in
  let resting = account "usage_resting_codex" and serving = account "usage_serving_codex" in
  let reset = 432_000 in
  Q.note_read_spent_until_at ~now:(Eio.Time.now clock) ~scope:resting.scope
    ~resets_at:(float_of_int reset);
  let window utilization =
    { Usage.limit_id = Some "codex"; model_group = None; kind = Usage.Seven_day
    ; role = Usage.Gates_model_calls; utilization; resets_at = Some reset } in
  let opens_at = 2.5 *. second_account_period_s in
  let reads = ref [] in
  let codex ~scope (_ : Runtime_execution.codex_app_server) =
    let now = Eio.Time.now clock in
    reads := (Q.scope_equal scope resting.scope, now) :: !reads;
    let used = if now < opens_at && Q.scope_equal scope resting.scope then 100 else 0 in
    Usage.record_codex_read ~scope ~asked_at:now ~observed_at:now
      { report =
          { source = Codex_account_rate_limits_read; windows = [ window (Usage.Percent used) ] }
      ; usage_allowed = Some (used < 100)
      };
    Ok () in
  let fetch ~api_key:_ _ = fail "no HTTP account was declared" in
  Eio.Fiber.first
    (fun () ->
      Read.watch_readables ~clock ~codex ~antigravity:no_antigravity ~muse:no_muse ~fetch
        ~resting_period_s:(fun () -> second_account_period_s)
        ~catalogue:(fun () -> [ resting; serving ]) ~revision:(fun () -> 0)
        ~await_change:(fun ~after:_ -> Eio.Fiber.await_cancel ()))
    (fun () -> Eio.Time.sleep clock (5.5 *. second_account_period_s));
  check (list (pair bool (float 0.))) "both at the start, then the resting one until it has room"
    [ true, 0.; false, 0.
    ; true, second_account_period_s
    ; true, 2. *. second_account_period_s
    ; true, 3. *. second_account_period_s
    ]
    (List.rev !reads);
  check bool "the account is called again" false
    (Q.is_exhausted ~scope:resting.scope ~now:(Eio.Time.now clock))
;;

let test_runtime_publication_is_visible_before_wait () =
  Eio_mock.Backend.run_full @@ fun _env ->
  let before = Runtime.catalogue_revision () in
  with_runtimes (fun () ->
    let published = Runtime.catalogue_revision () in
    check bool "runtime publication advances revision" true (published > before);
    check int "a publication before subscribe is not lost" published
      (Runtime.await_catalogue_change ~after:before))
;;

let test_nonpositive_window_durations_rejected () =
  Runtime_quota_window.reset_for_testing ();
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
    check bool "Positive_minutes refuses 0" true (Usage.Positive_minutes.of_int 0 = None);
    check bool "Positive_minutes refuses negative" true (Usage.Positive_minutes.of_int (-5) = None);
    check (option int) "Positive_minutes accepts 1" (Some 1)
      (Option.map Usage.Positive_minutes.to_int (Usage.Positive_minutes.of_int 1));
    check (option int) "Positive_minutes accepts 90" (Some 90)
      (Option.map Usage.Positive_minutes.to_int (Usage.Positive_minutes.of_int 90));
    List.iter
      (fun bad_mins ->
         let updated_json =
           Printf.sprintf
             {|{"rateLimits":{"limitId":"codex","primary":{"usedPercent":50,"windowDurationMins":%d,"resetsAt":1790200000}}}|}
             bad_mins
         in
         (match Usage.decode_codex_rate_limits_updated (Yojson.Safe.from_string updated_json) with
          | Error (Usage.Unexpected_value _) -> ()
          | Error err -> failf "expected Unexpected_value for update %d, got %s" bad_mins (Usage.decode_error_to_string err)
          | Ok _ -> failf "expected Codex update with windowDurationMins=%d to be rejected" bad_mins);
         let read_json =
           Printf.sprintf
             {|{"rateLimits":{"limitId":"codex","secondary":{"usedPercent":25,"windowDurationMins":%d,"resetsAt":1790200000}},"rateLimitsByLimitId":null}|}
             bad_mins
         in
         match decode_codex_read (Yojson.Safe.from_string read_json) with
         | Error (Usage.Unexpected_value _) -> ()
         | Error err -> failf "expected Unexpected_value for read %d, got %s" bad_mins (Usage.decode_error_to_string err)
         | Ok _ -> failf "expected Codex read with windowDurationMins=%d to be rejected" bad_mins)
      [ 0; -15 ])
;;

(* A complete usage read can say a scope refuses calls, and the quota table
   then orders it behind its siblings. Antigravity answers a spent quota as
   turn text, so its usage read is the only typed word that the account has no
   room. *)
let room_now = 1790000000.0
let in_one_hour = 1790000000 + 3600
let in_two_hours = 1790000000 + 7200

let gating
    ?(limit_id = None)
    ?(role = Usage.Gates_model_calls)
    ?resets_at
    utilization
  : Usage.window
  =
  { Usage.limit_id; model_group = None; kind = Usage.Seven_day; role; utilization; resets_at }
;;

let held ?(observed_at = room_now -. 3600.0) window : Usage.recorded =
  { Usage.window; source = Usage.Antigravity_usage_read; observed_at }
;;

let room_testable =
  testable
    (fun formatter -> function
       | Usage.No_gating_window -> Format.pp_print_string formatter "no gating window"
       | Usage.Groups_incomplete -> Format.pp_print_string formatter "groups incomplete"
       | Usage.Room_left -> Format.pp_print_string formatter "room left"
       | Usage.Spent_until at -> Format.fprintf formatter "spent until %.0f" at
       | Usage.Spent_without_reset -> Format.pp_print_string formatter "spent without reset")
    ( = )
;;

let spent = Usage.Fraction 1.0
let open_ = Usage.Fraction 0.4
let hour = Float.of_int in_one_hour
let two_hours = Float.of_int in_two_hours

let read ~coverage label expected windows =
  check room_testable label expected
    (Usage.scope_room ~coverage ~now:room_now (List.map (fun window -> held window) windows))
;;

let quota_after_decode decode body =
  let report = decode_ok (decode (Yojson.Safe.from_string body)) in
  let module History = Runtime_provider_usage_history_projection in
  let scope = Runtime_quota_window.scope_of_credential ~provider_id:"boundary" None in
  let encoded =
    History.record_json ~scope_id:(Runtime_quota_window.scope_id scope) ~observed_at:room_now report
    |> List.map (fun row -> Yojson.Safe.from_string (Yojson.Safe.to_string row))
  in
  let projection, errors = History.consume_report (History.unbounded ()) encoded in
  check (list string) "read back every row" [] errors;
  let report =
    match (History.stored_reports projection).reports with
    | [ _, History.Report { report; _ } ] -> report
    | _ -> fail "could not replay the usage report"
  in
  let coverage = Option.get (Usage.gate_coverage report.source) in
  let rows =
    List.map
      (fun window -> { Usage.window; source = report.source; observed_at = room_now })
      report.windows
  in
  Usage.scope_room ~coverage ~now:room_now rows
;;

let test_small_positive_balance () =
  let readings remaining =
    [ quota_after_decode Usage.decode_antigravity_usage
        (antigravity_answer
           [ Printf.sprintf {|{"id":"3p-5h","window":"5h","remaining_fraction":%s}|} remaining ])
    ; quota_after_decode Usage.decode_ollama_balance
        (Printf.sprintf
           {|{"included":{"weekly":{"remaining_percent":%s}},"purchased":{"balance_usd":0}}|}
           remaining)
    ; quota_after_decode Usage.decode_openrouter_key
        (Printf.sprintf {|{"data":{"limit":1,"limit_remaining":%s}}|} remaining)
    ]
  in
  check (list room_testable) "a positive balance still permits the call"
    [ Usage.Room_left; Room_left; Room_left ] (readings "1e-20");
  check (list room_testable) "zero spends all three"
    [ Usage.Spent_without_reset; Spent_without_reset; Spent_without_reset ] (readings "0")
;;

let kimi_counts ~limit ~used =
  Printf.sprintf {|{"usage":{"limit":"%d","used":"%d"},"limits":[]}|} limit used
;;

let test_last_count_before_limit () =
  let room used =
    quota_after_decode Usage.decode_kimi_coding_usages (kimi_counts ~limit:max_int ~used)
  in
  check room_testable "one remaining unit permits a call" Usage.Room_left (room (max_int - 1));
  check room_testable "the last unit was spent" Usage.Spent_without_reset (room max_int)
;;

let test_count_over_limit () =
  let counts = kimi_counts ~limit:(max_int - 1) ~used:max_int in
  check bool "used exceeds the stated integer limit" true
    (Result.is_error (Usage.decode_kimi_coding_usages (Yojson.Safe.from_string counts)))
;;

let test_gate_coverage_by_source () =
  let coverage_testable =
    testable
      (fun formatter -> function
         | None -> Format.pp_print_string formatter "none"
         | Some Usage.One_spent_window_refuses ->
           Format.pp_print_string formatter "one spent window refuses"
         | Some Usage.Every_model_group_must_be_spent ->
           Format.pp_print_string formatter "every model group must be spent"
         | Some Usage.Every_window_must_be_spent ->
           Format.pp_print_string formatter "every window must be spent")
      ( = )
  in
  List.iter
    (fun (source, expected) ->
       check coverage_testable (Usage.source_to_string source) expected
         (Usage.gate_coverage source))
    [ Usage.Antigravity_usage_read, Some Usage.Every_model_group_must_be_spent
    ; Usage.Muse_usage_read, Some Usage.One_spent_window_refuses
    ; Usage.Openrouter_key_read, Some Usage.One_spent_window_refuses
    ; Usage.Openrouter_credits_read, None
    ; Usage.Zai_quota_limit_read, Some Usage.One_spent_window_refuses
    ; Usage.Kimi_coding_usages_read, Some Usage.One_spent_window_refuses
    ; Usage.Ollama_balance_read, Some Usage.One_spent_window_refuses
    ; Usage.Deepseek_balance_read, Some Usage.Every_window_must_be_spent
    ; Usage.Opencode_go_usage_read, None
    ; Usage.Claude_code_rate_limit_event, None
    ; Usage.Codex_account_rate_limits_updated, None
    ; Usage.Codex_account_rate_limits_read, None
    ]
;;

let test_scope_room_when_every_window_must_be_spent () =
  let read = read ~coverage:Usage.Every_window_must_be_spent in
  read "nothing held says nothing" Usage.No_gating_window [];
  read "windows that count other use say nothing" Usage.No_gating_window
    [ gating ~role:Usage.Counts_other_use spent
    ; gating ~role:Usage.Unclassified_limit spent
    ];
  read "an unrepresentable reset cannot pin a spent account" Usage.Spent_without_reset
    [ gating ~resets_at:(in_one_hour * 1000) spent ];
  read "one spent window with its reset ahead" (Usage.Spent_until hour)
    [ gating ~resets_at:in_one_hour spent ];
  read "the first reset is when some window has room again" (Usage.Spent_until hour)
    [ gating ~limit_id:(Some "gemini-weekly") ~resets_at:in_two_hours spent
    ; gating ~limit_id:(Some "3p-weekly") ~resets_at:in_one_hour spent
    ];
  read "one window with room means the scope may still answer" Usage.Room_left
    [ gating ~limit_id:(Some "gemini-weekly") ~resets_at:in_one_hour spent
    ; gating ~limit_id:(Some "3p-weekly") open_
    ];
  read "a window that counts other use is not read" (Usage.Spent_until hour)
    [ gating ~resets_at:in_one_hour spent; gating ~role:Usage.Counts_other_use open_ ];
  read "a spent window that counts other use does not refuse the scope" Usage.Room_left
    [ gating open_; gating ~role:Usage.Counts_other_use spent ];
  read "a spent window that states no reset" Usage.Spent_without_reset [ gating spent ];
  read "one open end makes the whole answer open" Usage.Spent_without_reset
    [ gating ~limit_id:(Some "a") ~resets_at:in_one_hour spent
    ; gating ~limit_id:(Some "b") spent
    ];
  (* The reset passed after the window was seen spent: it has reset since. *)
  check room_testable "a window seen spent before a reset that has passed has room"
    Usage.Room_left
    (Usage.scope_room ~coverage:Usage.Every_window_must_be_spent ~now:room_now
       [ held ~observed_at:(room_now -. 3600.0)
           (gating ~resets_at:(Float.to_int room_now - 60) spent) ]);
  (* Seen spent after its own stated reset: the stated end cannot be trusted. *)
  check room_testable "a window seen spent after its own reset names no end"
    Usage.Spent_without_reset
    (Usage.scope_room ~coverage:Usage.Every_window_must_be_spent ~now:room_now
       [ held ~observed_at:(room_now -. 10.0)
           (gating ~resets_at:(Float.to_int room_now - 60) spent) ]);
  read "a percentage at 100 is spent" Usage.Spent_without_reset
    [ gating (Usage.Percent 100) ];
  read "a percentage at 99 is not" Usage.Room_left [ gating (Usage.Percent 99) ];
  read "USD at the key limit is spent" Usage.Spent_without_reset
    [ gating (Usage.Usd { used = 10.0; limit = Some 10.0 }) ];
  read "USD without a limit is never spent" Usage.Room_left
    [ gating (Usage.Usd { used = 10.0; limit = None }) ];
  read "zero remaining Credit is spent"
    Usage.Spent_without_reset
    [ gating (Usage.Credit_balance { currency = "USD"; total = Some 100.0; remaining = 0.0 }) ];
  read "remaining Credit without a total still has room"
    Usage.Room_left
    [ gating (Usage.Credit_balance { currency = "USD"; total = None; remaining = 25.0 }) ]
;;

let test_scope_room_when_one_spent_window_refuses () =
  let read = read ~coverage:Usage.One_spent_window_refuses in
  read "nothing held says nothing" Usage.No_gating_window [];
  read "no spent window leaves room" Usage.Room_left [ gating open_; gating open_ ];
  (* Ollama: the session allowance has room, the weekly one is spent. *)
  read "one spent window refuses even beside a window with room"
    (Usage.Spent_until two_hours)
    [ gating ~limit_id:(Some "session") open_
    ; gating ~limit_id:(Some "weekly") ~resets_at:in_two_hours spent
    ];
  read "refused until the last spent window resets" (Usage.Spent_until two_hours)
    [ gating ~limit_id:(Some "a") ~resets_at:in_one_hour spent
    ; gating ~limit_id:(Some "b") ~resets_at:in_two_hours spent
    ];
  read "a spent window with no reset leaves the end open" Usage.Spent_without_reset
    [ gating ~limit_id:(Some "a") ~resets_at:in_one_hour spent
    ; gating ~limit_id:(Some "b") spent
    ];
  read "a spent window that counts other use refuses nothing" Usage.Room_left
    [ gating open_; gating ~role:Usage.Counts_other_use spent ]
;;

let report_of source windows : Usage.report = { Usage.source; windows }

let fresh_scope provider_id =
  Runtime_quota_window.scope_of_credential ~provider_id None
;;

let test_model_group_coverage () =
  let group ?(count = 2) index window =
    { window with Usage.model_group = Usage.Model_group.of_position ~index ~count }
  in
  let room = read ~coverage:Usage.Every_model_group_must_be_spent in
  let short = group 0 (gating ~resets_at:in_one_hour spent) in
  let long = group 0 (gating ~resets_at:in_two_hours spent) in
  let other = group 1 (gating ~resets_at:(in_two_hours + 3600) spent) in
  let auxiliary = gating ~role:Usage.Counts_other_use spent in
  room "a missing group says nothing of the account" Usage.Groups_incomplete
    [ short; long; auxiliary ];
  room "an incomplete persisted range is not a group inventory" Usage.Groups_incomplete
    [ group ~count:max_int 0 (gating spent) ];
  room "the first group to reopen must clear both windows" (Usage.Spent_until two_hours)
    [ auxiliary; short; other; auxiliary; long ];
  room "a repeated position in a different range is not the missing group" Usage.Groups_incomplete
    [ short; group ~count:3 1 (gating spent); other ];
  check room_testable "groups from different reads say nothing of the account"
    Usage.Groups_incomplete
    (Usage.scope_room ~coverage:Every_model_group_must_be_spent ~now:room_now
       [ held short; held ~observed_at:room_now other ])
;;

let test_interleaved_refused_limits () =
  let bucket id resets_at = gating ~limit_id:(Some id) ~resets_at spent in
  let a = bucket "a" in_one_hour and b = bucket "b" (in_two_hours + 3600) in
  let c = bucket "a" in_two_hours in
  let refusal windows =
    Read.account_refusal_read_of_report (report_of Usage.Codex_account_rate_limits_read windows)
  in
  List.iter
    (fun order ->
       check bool "the account must wait for the later window of a" true
         (refusal order = Read.Spent_until two_hours))
    [ [ a; b; c ]; [ b; a; c ]; [ c; a; b ]; [ b; c; a ] ];
  check bool "an undated window in a repeated limit keeps its end open" true
    (refusal [ a; b; gating ~limit_id:(Some "a") spent ] = Read.Spent_without_reset)
;;

(* The build knows which group the models it ships belong to. It knows nothing
   of the CLI's own choice, or of a name it does not ship. *)
let acp_catalog ~oauth_file ~other_file =
  Printf.sprintf
    {|[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "antigravity", model = "claude-opus-5-5-high", accounts = ["usage_pool"] }]

[runtime.orders.others]
steps = [
  { service = "antigravity", model = "claude-sonnet-5-5-high", accounts = ["usage_pool"] },
  { service = "antigravity", model = "gemini-4-neon-high", accounts = ["usage_pool"] },
  { service = "antigravity", model = "default", accounts = ["usage_pool"] },
  { service = "antigravity", model = "claude-opus-5-5-high-future", accounts = ["usage_pool"] },
  { service = "antigravity", model = "claude-opus-5-5-high", accounts = ["usage_other", "usage_unsigned"] },
  { service = "muse_code", model = "claude-opus-5-5-high" },
]

[providers.usage_pool]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"
credentials = { type = "file", path = %S }

[providers.usage_other]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"
credentials = { type = "file", path = %S }

[providers.usage_unsigned]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"

[providers.usage_muse]
protocol = "acp"
driver = "muse_code"
command = "/usr/bin/true"

[runtime.services.antigravity.models.claude-opus-5-5-high]
max-context = 128000

[runtime.services.antigravity.models.claude-sonnet-5-5-high]
max-context = 128000

[runtime.services.antigravity.models.gemini-4-neon-high]
max-context = 128000

[runtime.services.antigravity.models.default]
max-context = 128000

[runtime.services.antigravity.models.claude-opus-5-5-high-future]
max-context = 128000

[runtime.services.muse_code.models.claude-opus-5-5-high]
max-context = 128000
|}
    oauth_file other_file
;;

let require_runtime id =
  match Runtime.get_runtime_by_id id with
  | Some runtime -> runtime
  | None -> failf "missing runtime %s" id
;;

let permitted name result = check bool name true (Result.is_ok result)

(* The usage of the account holds the model of [expected_id] until
   [expected_end]. *)
let refused name expected_id expected_end = function
  | Ok () -> failf "%s: spent model would have been called" name
  | Error error ->
    match Keeper_internal_error.classify_masc_internal_error error with
    | Some (Provider_paths_waiting { runtime_id; release_at }) ->
      check string name expected_id runtime_id;
      check (float 0.) name expected_end release_at
    | _ -> failf "%s: wrong refusal %s" name (Agent_core.Error.to_string error)
;;

let test_acp_model_admission () =
  let fixture = Masc_test_deps.antigravity_oauth_fixture in
  with_temp_file ~suffix:".json" (fixture "usage-pool-primary") @@ fun oauth_file ->
  with_temp_file ~suffix:".json" (fixture "usage-pool-other") @@ fun other_file ->
  with_runtimes ~toml:(acp_catalog ~oauth_file ~other_file) @@ fun () ->
  let claude = "usage_pool.claude-opus-5-5-high" and gemini = "usage_pool.gemini-4-neon-high" in
  let scope = scope_of claude in
  let now = room_now and reset = 1790581227. in
  let check_model ?(at = now) id =
    Runtime_acp_admission.check_quota ~now:at (require_runtime id)
  in
  let record observed_at body =
    let report = decode_ok (Usage.decode_antigravity_usage (Yojson.Safe.from_string body)) in
    Usage.record ~scope ~observed_at report
  in
  permitted "no evidence before the first read" (check_model claude);
  record now antigravity_usage_response;
  refused "spent weekly group" claude reset (check_model claude);
  let sonnet = "usage_pool.claude-sonnet-5-5-high" in
  refused "other member of the same group" sonnet reset (check_model sonnet);
  permitted "Gemini still has room" (check_model gemini);
  permitted "different account" (check_model "usage_other.claude-opus-5-5-high");
  let permitted_on_a_spent_report name id =
    let report =
      decode_ok
        (Usage.decode_antigravity_usage (Yojson.Safe.from_string antigravity_usage_response))
    in
    Usage.record ~scope:(scope_of id) ~observed_at:now report;
    permitted name (check_model id)
  in
  permitted_on_a_spent_report "different host" "usage_muse.claude-opus-5-5-high";
  permitted_on_a_spent_report "no declared account" "usage_unsigned.claude-opus-5-5-high";
  permitted "unknown model" (check_model "usage_pool.claude-opus-5-5-high-future");
  permitted "unknown CLI default" (check_model "usage_pool.default");
  permitted "at the reported reset" (check_model ~at:reset claude);
  check bool "no account-wide refusal" false (Runtime_quota_window.is_exhausted ~scope ~now);
  record (now +. 1.) (antigravity_answer [
    {|{"id":"gemini-5h","window":"5h","remaining_fraction":0,"reset_time":"2026-09-26T06:57:49Z"}|};
    {|{"id":"gemini-weekly","window":"weekly","remaining_fraction":0,"reset_time":"2026-09-30T02:25:23Z"}|} ]);
  refused "both buckets must reset" gemini 1790735123.
    (check_model ~at:(now +. 2.) gemini);
  permitted "a complete read replaced the earlier pool" (check_model ~at:(now +. 2.) claude);
  record (now +. 3.) (antigravity_answer [
    {|{"id":"3p-weekly","window":"weekly","remaining_fraction":0}|} ]);
  permitted "no dated reset for this slot" (check_model ~at:(now +. 4.) claude);
  record (now +. 5.) (antigravity_answer [
    {|{"id":"3p-weekly","window":"weekly","remaining_fraction":0,"reset_time":"2026-09-28T07:40:27Z"}|};
    {|{"id":"3p-5h","window":"5h","remaining_fraction":0}|} ]);
  refused "undated refusal cannot cancel the weekly refusal" claude reset
    (check_model ~at:(now +. 6.) claude);
  permitted "no remaining dated refusal" (check_model ~at:reset claude)
;;

(* A usage read races with the selected candidate's preflight. It can
   hold this model, but is neither a sent message nor a second, independent
   refusal that should survive the next read. *)
let test_model_group_preflight () =
  let fixture = Masc_test_deps.antigravity_oauth_fixture "usage-walk" in
  with_temp_file ~suffix:".json" fixture @@ fun oauth_file ->
  with_runtimes ~toml:(acp_catalog ~oauth_file ~other_file:oauth_file) @@ fun () ->
  let claude = "usage_pool.claude-opus-5-5-high" and gemini = "usage_pool.gemini-4-neon-high" in
  let scope = scope_of claude and now = Unix.gettimeofday () in
  let reset = int_of_float now + 600 in
  let report =
    decode_ok (Usage.decode_antigravity_usage (Yojson.Safe.from_string antigravity_usage_response))
  in
  let record remaining observed_at =
    let update (window : Usage.window) =
      if window.limit_id = Some "3p-weekly"
      then { window with utilization = Fraction (1. -. remaining); resets_at = Some reset }
      else window
    in
    Usage.record ~scope ~observed_at { report with windows = List.map update report.windows }
  in
  let walk ~on_check candidates =
    let sent = ref [] and waits = ref [] in
    let result =
      Lane_walk_fixture.walk
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn { keeper_name = "model-group-test" })
        ~runtime_id:"usage_pool" ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~composed_request_of:(fun ~attempt:_ -> Keeper_composed_request.Not_composed)
        ~on_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch error ->
          check bool "no request left the host" true
            (dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch);
          waits := (runtime_id, Keeper_internal_error.classify_masc_internal_error error) :: !waits)
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          on_check runtime_id;
          let result = Runtime_acp_admission.check_quota ~now (require_runtime runtime_id) in
          let dispatch =
            match result with
            | Ok () ->
              sent := runtime_id :: !sent;
              Keeper_attempt_dispatch.Dispatched
            | Error _ -> Keeper_attempt_dispatch.Rejected_before_dispatch
          in
          result, None, Keeper_provider_attempt_effect.No_effect_observed, dispatch)
        candidates
    in
    check bool "the turn completed" true (Result.is_ok result);
    !sent, !waits
  in
  let on_check id = if id = claude then record 0. now in
  let sent, initial = walk ~on_check [claude; gemini] in
  check (list string) "the other model took the turn" [gemini] sent;
  record 1. (now +. 1.);
  let sent, waits = walk ~on_check:ignore [claude] in
  check (list string) "available again before the old reset" [claude] sent;
  check bool "no synthetic rate limit remains" true (waits = []);
  match initial with
  | [id, Some (Provider_paths_waiting { runtime_id; release_at })] ->
    check string "first candidate" claude id;
    check string "waiting on that candidate" id runtime_id;
    check (float 0.) "the report owns the wait" (float_of_int reset) release_at
  | _ -> fail "an unsent turn became a provider error"
;;

let test_pool_changes_the_selected_path () =
  let module Candidate = Runtime_candidate_standing in
  let module Standing = Runtime_standing_laws in
  let fixture = Masc_test_deps.antigravity_oauth_fixture in
  with_temp_file ~suffix:".json" (fixture "usage-pool-path") @@ fun oauth_file ->
  with_temp_file ~suffix:".json" (fixture "usage-pool-path-other") @@ fun other_file ->
  with_runtimes ~toml:(acp_catalog ~oauth_file ~other_file) @@ fun () ->
  let selected = require_runtime "usage_pool.claude-opus-5-5-high" in
  let sibling = require_runtime "usage_pool.gemini-4-neon-high" in
  let scope = Runtime_instance.quota_scope_of_runtime selected in
  let candidate = selected.candidate_backpressure in
  let now = room_now and reset = 1790581227. in
  let observe observed_at body =
    let report = decode_ok (Usage.decode_antigravity_usage (Yojson.Safe.from_string body)) in
    Usage.record ~scope ~observed_at report
  in
  let scope_of rt = Some (Runtime_instance.quota_scope_of_runtime rt) in
  let pressure_of (rt : Runtime_instance.t) = Some rt.candidate_backpressure in
  let stated now =
    Candidate.stated_until ~now ~quota_scope_of:scope_of ~candidate_backpressure_of:pressure_of
  in
  let rest_sec = Keeper_walk_order.rate_limit_rest_sec in
  let order now =
    let policy = Candidate.Keeper_walk { start = Every_mark_demotes; rest_sec } in
    Candidate.order ~now ~policy ~quota_scope_of:scope_of ~candidate_backpressure_of:pressure_of
      [ selected; sibling; selected ]
    |> List.map (fun (rt : Runtime_instance.t) -> rt.id)
  in
  let view now rt = Runtime_resolved_view.runtime_of ~now rt in
  observe now antigravity_usage_response;
  check bool "the preflight refuses the spent model" true
    (Result.is_error (Runtime_acp_admission.check_quota ~now selected));
  check (option (float 0.)) "model hold before the first attempt" (Some reset)
    (stated now selected);
  check (option (float 0.)) "another pool still serves" None (stated now sibling);
  check (list string) "promote the usable sibling and keep every occurrence"
    [ sibling.id; selected.id; selected.id ] (order now);
  let split =
    Candidate.split_exact ~now ~quota_scope_of:scope_of ~candidate_backpressure_of:pressure_of
      [ selected; sibling ]
  in
  check bool "Exact holds only the constrained model" true
    (match split.ready, split.resting, split.held with
     | [ ready ], [], [ held, until ] -> ready == sibling && held == selected && until = reset
     | _ -> false);
  let row = view now selected in
  check bool "the model's wait is visible without resting the whole account" true
    (row.quota_rest = None && row.standing.st_state = Standing.Deferred
     && row.standing.st_cause = Some Cause_window
     && row.standing.st_until = Some (reset, By_provider));
  check bool "no derived hold on sibling" true ((view now sibling).standing.st_until = None);
  check (option (float 0.)) "expiry triggers a new read" (Some reset)
    (Runtime_standing.next_change ~now ~rest_sec ~scope candidate);
  check bool "release time comes from the model" true
    (Candidate.path_release ~now ~scope ~candidate = Some (reset, By_provider));
  check (option (float 0.)) "exact provider boundary" None (stated reset selected);
  check (list string) "declaration order returns at the boundary"
    [ selected.id; sibling.id; selected.id ] (order reset);
  let reading = Runtime_standing.reader ~now ~rest_sec in
  let read candidate = reading ~credential:Runtime_standing.Usable ~scope candidate in
  ignore (read sibling.candidate_backpressure);
  let cleared = antigravity_answer [ {|{"id":"3p-weekly","window":"weekly","remaining_fraction":1}|} ] in
  observe (now +. 1.) cleared;
  check bool "one response retains the usage snapshot of the first sibling" true
    ((read candidate).standing.st_until = Some (reset, By_provider));
  check (option (float 0.)) "fresh usage releases the model before the old deadline"
    None (stated (now +. 1.) selected);
  check bool "the derived wait did not become a candidate refusal" true
    ((view (now +. 1.) selected).standing.st_until = None);
  (* A later local backoff sets the displayed rest, but cannot erase an
     earlier stated model hold or turn a local estimate into an Exact gate. *)
  let at = Float.pred reset in
  observe at antigravity_usage_response;
  Runtime_quota_window.note_observed_exhausted_at ~now:at ~scope ~source:Payment_refused;
  let local =
    match Runtime_quota_window.standing_at ~now:at ~scope with
    | Some { sr_by = By_masc; sr_until; _ } when sr_until > reset -> sr_until
    | Some _ | None -> fail "missing account observation"
  in
  check (option (float 0.)) "the provider still holds just this model" (Some reset)
    (stated at selected);
  check (option (float 0.)) "local estimate does not gate a sibling" None (stated at sibling);
  check bool "last rest wins for the displayed path" true
    ((view at selected).standing.st_until = Some (local, By_masc)
     && Candidate.path_release ~now:at ~scope ~candidate = Some (local, By_masc));
  check (option (float 0.)) "first change includes the earlier model reset"
    (Some reset) (Candidate.next_path_change ~now:at ~scope ~candidate);
  check (option (float 0.)) "the local estimate alone no longer forbids dispatch"
    None (stated reset selected)
;;

let test_model_wait_recovery ?(account = false) ~preflight () =
  let module Direct = Keeper_direct_runtime_continuation.For_testing in
  let module Failure = Keeper_unified_turn_failure in
  let keeper_name = "pool-wait" and assignment_id = "pool_lane" in
  let fixture = Masc_test_deps.antigravity_oauth_fixture in
  with_temp_file ~suffix:".json" (fixture "pool-wait-a") @@ fun oauth_file ->
  with_temp_file ~suffix:".json" (fixture "pool-wait-b") @@ fun other_file ->
  let current_model =
    if account then "claude-opus-5-5-high-future" else "claude-opus-5-5-high"
  in
  let current = "usage_pool." ^ current_model in
  let toml = acp_catalog ~oauth_file ~other_file ^ Printf.sprintf {|
[runtime.orders.pool_lane]
steps = [
  { service = "antigravity", model = %S, accounts = ["usage_pool"] },
  { service = "antigravity", model = "claude-opus-5-5-high", accounts = ["usage_other"] },
  { service = "antigravity", model = "gemini-4-neon-high", accounts = ["usage_pool"] },
]
[runtime.assignments]
pool-wait = "pool_lane"
|} current_model in
  with_runtimes ~toml @@ fun () ->
  let now = Float.ceil (Unix.gettimeofday ()) in
  let other = "usage_other.claude-opus-5-5-high" in
  let report =
    decode_ok (Usage.decode_antigravity_usage (Yojson.Safe.from_string antigravity_usage_response))
  in
  let record id at reset =
    if account && String.equal id current then
      Runtime_quota_window.note_read_spent_until ~scope:(scope_of id)
        ~resets_at:(Option.get reset)
    else
    let update (w : Usage.window) =
      match w.limit_id, reset with
      | Some "3p-weekly", None -> { w with utilization = Fraction 0. }
      | Some "3p-weekly", Some t -> { w with resets_at = Some (int_of_float t) }
      | (Some _ | None), _ -> w
    in
    Usage.record ~scope:(scope_of id) ~observed_at:at
      { report with windows = List.map update report.windows }
  in
  let first = now +. 300. in
  record current now (Some first);
  let second_wait () = record other now (Some (now +. 600.)) in
  let host_wait () =
    Runtime_candidate_backpressure.note_rate_limit_at ~noted_at:now ~retry_after:(Some 20.)
      ~candidate:(require_runtime other).candidate_backpressure
  in
  if not preflight then (second_wait (); host_wait ());
  let operation_id = Keeper_operation_id.of_string "kmsg-pool-wait" |> Result.get_ok in
  let dispatch_snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
  let deferred = ref None and terminal = ref None in
  let retry_deferral =
    { Keeper_walk_deferral.continuation =
        Keeper_walk_deferral.Resume_operation_checkpoint { operation_id; start = Keeper_walk_deferral.From_runtime_retry }
    ; on_deferred = (fun lane -> deferred := Some lane) }
  in
  let err =
    match Lane_walk_fixture.walk
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn { keeper_name })
        ~runtime_id:assignment_id ~runtime_id_of:Fun.id ~retry_deferral
        ~on_lane_terminal_error:(fun t -> terminal := Some t)
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          check bool "only the preflight saw a new report" true preflight;
          check string "preflight on the second path" other runtime_id;
          second_wait ();
          let check = Runtime_acp_admission.check_quota ~now (require_runtime other) in
          check, None, Keeper_provider_attempt_effect.No_effect_observed,
          Keeper_attempt_dispatch.Rejected_before_dispatch)
        [current; other]
    with
    | Error error -> error
    | Ok _ -> fail "the narrowed walk has no callable candidate"
  in
  let lane = Option.get !deferred in
  let basis =
    match Failure.rest_of_turn_failure ~stated_paths:(Option.get !terminal).stated_paths
      ~keeper_name ~now ~assignment_id
      ~route:(Failure.failure_route err) ~err None with
    | Quota_rest { release_at; basis; _ } ->
      check (float 0.) "earliest stated deadline" first release_at;
      basis
    | Seat_contention_rest _ | Not_a_rest -> fail "expected the model wait"
  in
  let interrupt =
    Keeper_heartbeat_loop.For_testing.provider_wait_interrupt ~keeper_name ~dispatch_snapshot
      ~assignment_id ~deferred_runtime_lane:None ~basis
  in
  let checkpoint =
    Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "pool-wait" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "pool-wait")
    |> Result.get_ok
  in
  let observed =
    Keeper_semantic_execution.runtime_retry ~not_before:(Some first) ~checkpoint
      ~assignment_id ~failed_runtime_id:current ~next_runtime_id:current ~later_runtime_ids:[other]
    |> Result.get_ok
  in
  let retry = Direct.retry_wait ~keeper_name ~dispatch_snapshot ~lane in
  check bool "the wider Gemini candidate cannot wake this walk" false (interrupt ~now);
  check bool "keep the narrowed retry" true
    (match retry ~now ~observed with Ok Keeper_owner.Keep_retry_wait -> true | _ -> false);
  let decision at =
    Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only
      ~now:at ~assignment_id ~route:(Failure.failure_route err) (Some lane)
  in
  (* Changing the path which releases first need not change the time.
     The original owner now waits longer, while only its peer opens. *)
  record current (now +. 0.25) (Some (now +. 900.));
  record other (now +. 0.25) (Some first);
  (match decision (now +. 0.5) with
   | Some (Keeper_walk_rest.Wait_until { waiting_on; release_at; _ }) ->
     check (float 0.) "keep the original wake time" first release_at;
     check string "the other path owns the unchanged reset" other waiting_on
   | Some (Keeper_walk_rest.Dispatch_now _) | None -> fail "neither path is open");
  (match decision first with
   | Some (Keeper_walk_rest.Dispatch_now { runtime_id }) ->
     check string "only the replacement path opened" other runtime_id
   | Some (Keeper_walk_rest.Wait_until _) | None -> fail "the replacement path can serve");
  record current (now +. 0.75) (Some first);
  let earlier = now +. 60. in
  record other (now +. 1.) (Some earlier);
  let expect_owner id =
    match decision (now +. 2.) with
    | Some (Keeper_walk_rest.Wait_until { waiting_on; release_at; _ }) ->
      check (float 0.) "the new reset" earlier release_at;
      check string "name the candidate that owns the earlier reset" id waiting_on
    | Some (Keeper_walk_rest.Dispatch_now _) | None -> fail "the models still wait"
  in
  expect_owner other;
  if not account then (
    record current (now +. 1.) (Some earlier);
    expect_owner (if preflight then other else current);
    record current (now +. 2.) (Some first));
  let replacement, next =
    match retry ~now:(now +. 2.) ~observed with
    | Ok (Keeper_owner.Update_retry_wait { replacement; next_wait }) -> replacement, next_wait
    | Ok Keep_retry_wait | Error _ -> fail "the second model now recovers first"
  in
  check (option (float 0.)) "persist the earlier time" (Some earlier) replacement.not_before;
  check bool "both models are still held" false (interrupt ~now:(now +. 2.));
  record other (now +. 3.) None;
  let release, observed_retry, next =
    if preflight then now +. 4., replacement, next
    else (
      check bool "a host wait survives the report" false (interrupt ~now:(now +. 4.));
      match next ~now:(now +. 4.) ~observed:replacement with
      | Ok (Keeper_owner.Update_retry_wait { replacement; next_wait }) ->
        check (option (float 0.)) "the host keeps its deadline"
          (Some (now +. 20.)) replacement.not_before;
        now +. 20., replacement, next_wait
      | Ok Keep_retry_wait | Error _ -> fail "the earlier host release was lost")
  in
  check bool "wake the heartbeat on recovery" true (interrupt ~now:release);
  List.iter
    (fun deferred ->
       match Failure.rest_of_turn_failure ~stated_paths:(Option.get !terminal).stated_paths
               ~keeper_name ~now:release ~assignment_id ~route:(Failure.failure_route err)
               ~err deferred with
       | Quota_rest { release_at; waiting_on; _ } ->
         check (float 0.) "no time remains" release release_at;
         check string "the recovered path owns the zero-duration rest" other waiting_on
       | Seat_contention_rest _ | Not_a_rest -> fail "a zero-call walk is never a crash")
    [None; Some lane];
  (match decision release with
   | Some (Keeper_walk_rest.Dispatch_now { runtime_id }) ->
     check string "dispatch the released path" other runtime_id
   | Some (Keeper_walk_rest.Wait_until _) | None -> fail "the second model is serving");
  match next ~now:release ~observed:observed_retry with
  | Ok (Keeper_owner.Update_retry_wait { replacement = ready; _ }) ->
    check (option (float 0.)) "release direct operation" None ready.not_before;
    check bool "keep the checkpoint and narrowed candidates" true
      (ready.checkpoint = observed.checkpoint && ready.assignment_id = observed.assignment_id
       && ready.failed_runtime_id = observed.failed_runtime_id
       && ready.next_runtime_id = observed.next_runtime_id
       && ready.later_runtime_ids = observed.later_runtime_ids)
  | Ok Keep_retry_wait | Error _ -> fail "a fresh report released the direct retry"
;;

let test_record_rests_a_scope_by_its_source () =
  Runtime_quota_window.reset_for_testing ();
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
    let scope = fresh_scope "scope-room-antigravity" in
    Usage.record ~scope ~observed_at:room_now
      (report_of Usage.Antigravity_usage_read
         [ gating ~limit_id:(Some "gemini-weekly") ~resets_at:in_one_hour spent
         ; gating ~limit_id:(Some "3p-weekly") ~resets_at:in_two_hours spent
         ]);
    check bool "every Antigravity window spent rests the scope" true
      (Runtime_quota_window.is_exhausted ~scope ~now:room_now);
    check (option (float 0.0)) "until the first reset" (Some hour)
      (Runtime_quota_window.active_until ~scope ~now:room_now);
    check bool "and not past it" false
      (Runtime_quota_window.is_exhausted ~scope ~now:hour);
    let partly = fresh_scope "scope-room-antigravity-one-open" in
    Usage.record ~scope:partly ~observed_at:room_now
      (report_of Usage.Antigravity_usage_read
         [ gating ~limit_id:(Some "gemini-weekly") ~resets_at:in_one_hour spent
         ; gating ~limit_id:(Some "3p-weekly") (Usage.Fraction 0.2)
         ]);
    check bool "one Antigravity window with room leaves the scope in place" false
      (Runtime_quota_window.is_exhausted ~scope:partly ~now:room_now);
    let ollama = fresh_scope "scope-room-ollama" in
    Usage.record ~scope:ollama ~observed_at:room_now
      (report_of Usage.Ollama_balance_read
         [ gating ~limit_id:(Some "session") open_
         ; gating ~limit_id:(Some "weekly") ~resets_at:in_two_hours spent
         ]);
    check bool "one spent Ollama window rests the scope beside one with room" true
      (Runtime_quota_window.is_exhausted ~scope:ollama ~now:room_now);
    check (option (float 0.0)) "until the spent window resets" (Some two_hours)
      (Runtime_quota_window.active_until ~scope:ollama ~now:room_now);
    let other_use = fresh_scope "scope-room-other-use" in
    Usage.record ~scope:other_use ~observed_at:room_now
      (report_of Usage.Zai_quota_limit_read
         [ gating ~role:Usage.Counts_other_use ~resets_at:in_one_hour spent ]);
    check bool "a window that counts other use rests nothing" false
      (Runtime_quota_window.is_exhausted ~scope:other_use ~now:room_now))
;;

let test_late_report_keeps_its_observation_time () =
  let module Q = Runtime_quota_window in
  Q.reset_for_testing ();
  Fun.protect ~finally:Q.reset_for_testing @@ fun () ->
  let scope = fresh_scope "late-spent-report" in
  let spent = report_of Usage.Ollama_balance_read [ gating (Usage.Percent 100) ] in
  Q.note_succeeded_at ~scope ~answered_at:11.;
  Usage.record ~scope ~observed_at:10. spent;
  check bool "a delayed report cannot overtake the sibling's answer" false
    (Q.is_exhausted ~scope ~now:11.);
  Usage.record ~scope ~observed_at:12. spent;
  check bool "a newer report rests the account" true (Q.is_exhausted ~scope ~now:12.);
  let cap = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
  check bool "the rest expires relative to the report" false
    (Q.is_exhausted ~scope ~now:(12. +. cap))
;;

let test_record_without_a_reset_rests_until_a_success () =
  Runtime_quota_window.reset_for_testing ();
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
    let scope = fresh_scope "scope-room-no-reset" in
    Usage.record ~scope ~observed_at:room_now
      (report_of Usage.Ollama_balance_read [ gating spent ]);
    check bool "a spent window with no reset rests the scope" true
      (Runtime_quota_window.is_exhausted ~scope ~now:room_now);
    check (option (float 0.0)) "and names no end" None
      (Runtime_quota_window.active_until ~scope ~now:room_now);
    Runtime_quota_window.note_succeeded ~scope;
    check bool "an answer on the scope clears it" false
      (Runtime_quota_window.is_exhausted ~scope ~now:room_now))
;;

(* Codex says itself whether the account may be used. Low percentages without
   that word say nothing, and neither does the word beside a limit the same
   answer states as spent. *)
let test_codex_read_with_room_ends_a_stated_rest () =
  let module Q = Runtime_quota_window in
  let reset = int_of_float room_now + 432_000 in
  let limit id used =
    id, `Assoc [ "primary", `Assoc [ "usedPercent", `Int used; "windowDurationMins", `Int 10080
                                   ; "resetsAt", `Int reset ] ] in
  let answer ?allowed limits =
    let allowed = Option.to_list (Option.map (fun word -> "ordinaryUsageAllowed", word) allowed) in
    match
      Usage.decode_codex_rate_limits_read
        (`Assoc (allowed @ [ "rateLimits", snd (List.hd limits); "rateLimitsByLimitId", `Assoc limits ]))
    with
    | Ok read -> read
    | Error error -> fail (Usage.decode_error_to_string error) in
  List.iter
    (fun (label, read, rests) ->
      Q.reset_for_testing ();
      Fun.protect ~finally:Q.reset_for_testing @@ fun () ->
      let scope = fresh_scope ("codex-room " ^ label) in
      Q.note_read_spent_until_at ~now:room_now ~scope ~resets_at:(float_of_int reset);
      let read_at = room_now +. 900. in
      Usage.record_codex_read ~scope ~asked_at:read_at ~observed_at:(read_at +. 1.) read;
      check bool label rests (Q.is_exhausted ~scope ~now:(read_at +. 1.));
      check bool (label ^ ", so it waits for room") rests
        (Usage.waits_for_room ~scope ~now:(read_at +. 1.)))
    [ "usage is allowed", answer ~allowed:(`Bool true) [ limit "codex" 1 ], false
    ; ( "usage is allowed beside a limit that is spent"
      , answer ~allowed:(`Bool true) [ limit "codex" 1; limit "premium" 100 ]
      , true )
    ; "usage is not allowed", answer ~allowed:(`Bool false) [ limit "codex" 1 ], true
    ; "the backend does not know", answer ~allowed:`Null [ limit "codex" 1 ], true
    ; "an older client does not say", answer [ limit "codex" 1 ], true
    ; ( "the answer lists one limit instead of all"
      , (match
           Usage.decode_codex_rate_limits_read
             (`Assoc
                 [ "ordinaryUsageAllowed", `Bool true
                 ; "rateLimits", snd (limit "codex" 1)
                 ; "rateLimitsByLimitId", `Null
                 ])
         with
         | Ok read -> read
         | Error error -> fail (Usage.decode_error_to_string error))
      , true )
    ]
;;

let test_record_with_room_settles_a_spent_report () =
  let module Q = Runtime_quota_window in
  Q.reset_for_testing ();
  Fun.protect ~finally:Q.reset_for_testing @@ fun () ->
  let scope = fresh_scope "scope-room-refilled" in
  let read ~observed_at utilization =
    Usage.record_read ~scope ~asked_at:observed_at ~observed_at
      (report_of Usage.Deepseek_balance_read [ gating utilization ]);
    (Q.read ~scope ~now:observed_at).Q.unanswered
  in
  check bool "a spent balance stays on the account" true
    (read ~observed_at:room_now spent = [ Q.Usage_read, room_now ]);
  let refilled = room_now +. 1. in
  check bool "a refilled balance takes it back" true (read ~observed_at:refilled open_ = []);
  check bool "and ends the rest" false (Q.is_exhausted ~scope ~now:refilled);
  let scope = fresh_scope "scope-room-group-left-out" in
  let group index =
    { (gating ~limit_id:(Some (string_of_int index)) spent) with
      Usage.model_group = Usage.Model_group.of_position ~index ~count:2
    }
  in
  let read ~observed_at windows =
    Usage.record_read ~scope ~asked_at:observed_at ~observed_at
      (report_of Usage.Antigravity_usage_read windows);
    (Q.read ~scope ~now:observed_at).Q.unanswered
  in
  check bool "every model group spent stays on the account" true
    (read ~observed_at:room_now [ group 0; group 1 ] = [ Q.Usage_read, room_now ]);
  check bool "a read that leaves a group out finds no room" true
    (read ~observed_at:refilled [ group 0 ] = [ Q.Usage_read, room_now ]);
  check bool "nor in the group it lists" true
    (read ~observed_at:(refilled +. 1.) [ { (group 0) with Usage.utilization = open_ } ]
     = [ Q.Usage_read, room_now ])
;;

let test_record_leaves_sparse_sources_to_their_refusals () =
  Runtime_quota_window.reset_for_testing ();
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
    List.iter
      (fun (source, provider_id) ->
         let scope = fresh_scope provider_id in
         Usage.record ~scope ~observed_at:room_now
           (report_of source
              [ gating ~limit_id:(Some "codex") ~resets_at:in_two_hours (Usage.Percent 100) ]);
         check bool
           (Usage.source_to_string source ^ " states one limit and rests nothing")
           false
           (Runtime_quota_window.is_exhausted ~scope ~now:room_now))
      [ Usage.Codex_account_rate_limits_updated, "scope-room-codex-update"
      ; Usage.Codex_account_rate_limits_read, "scope-room-codex-read"
      ; Usage.Claude_code_rate_limit_event, "scope-room-claude"
      ])
;;

(* A call can be refused while a read is under way. The answer then arrives
   after the refusal and still says what held before it. *)
let test_room_counts_from_when_the_read_was_sent () =
  let module Q = Runtime_quota_window in
  let answered = room_now +. 10. in
  let weekly = gating ~limit_id:(Some "weekly") in
  let room = report_of Usage.Ollama_balance_read [ weekly open_ ] in
  List.iter
    (fun (label, record, rests) ->
      Q.reset_for_testing ();
      Fun.protect ~finally:Q.reset_for_testing @@ fun () ->
      let scope = fresh_scope ("room-order " ^ label) in
      Usage.record ~scope ~observed_at:room_now
        (report_of Usage.Ollama_balance_read [ weekly ~resets_at:in_two_hours spent ]);
      check bool (label ^ ": the spent window rests the scope") true
        (Q.is_exhausted ~scope ~now:room_now);
      record ~scope;
      check bool label rests (Q.is_exhausted ~scope ~now:answered))
    [ ( "a read sent after the window was spent"
      , (fun ~scope ->
          Usage.record_read ~scope ~asked_at:(room_now +. 1.) ~observed_at:answered room)
      , false )
    ; ( "a read sent before it"
      , (fun ~scope ->
          Usage.record_read ~scope ~asked_at:(room_now -. 1.) ~observed_at:answered room)
      , true )
    ; ( "an answer that repeats a reading from before it"
      , (fun ~scope ->
          (* A limit of its own: an older reading of a held one is dropped. *)
          Usage.record_read ~scope ~asked_at:answered ~observed_at:(room_now -. 1.)
            (report_of Usage.Muse_usage_read [ gating open_ ]))
      , true )
    ; ( "a report that does not say when it was asked for"
      , (fun ~scope -> Usage.record ~scope ~observed_at:answered room)
      , true )
    ]
;;

let () =
  run
    "provider_usage_windows"
    [ ( "resolved"
      , [ test_case "admission observations do not change standing" `Quick
            test_admission_counts_do_not_change_standing
        ; test_case "failed attempt reaches the runtime row" `Quick
            test_failed_attempt_reaches_the_runtime_row
        ; test_case "reports reach the accounts" `Quick
            test_reports_reach_the_accounts
        ; test_case "malformed window is a typed error" `Quick
            test_malformed_window_is_a_typed_error
        ; test_case "official client home owns usage" `Quick
            test_official_client_home_owns_usage_across_provider_rows
        ; test_case "Codex default and explicit home share scope" `Quick
            test_codex_default_and_explicit_home_share_scope
        ; test_case "Claude default and explicit home share scope" `Quick
            test_claude_default_and_explicit_home_share_scope
        ; test_case "codex read falls back and refuses a bad map" `Quick
            test_codex_read_falls_back_and_refuses_a_bad_map
        ; test_case "Codex Credit balances and unlimited state" `Quick test_codex_credits
        ; test_case "Codex Credit retraction is durable" `Quick test_codex_credit_retraction
        ; test_case "Codex Credit retraction spans read and update" `Quick
            test_codex_credit_retraction_across_sources
        ; test_case "sink receives accepted reports once" `Quick
            test_durable_sink_receives_only_accepted_report
        ; test_case "sink failure marks history gap" `Quick
            test_sink_failure_marks_history_gap
        ] )
    ; ( "http usage endpoints"
      , [ test_case "openrouter-key" `Quick test_openrouter_key
        ; test_case "openrouter-credits" `Quick test_openrouter_credits
        ; test_case "OpenRouter USD reaches the accounts" `Quick test_openrouter_amounts_reach_the_accounts
        ; test_case "zai-quota-limit" `Quick test_zai_quota_limit
        ; test_case "kimi-coding-usages" `Quick test_kimi_coding_usages
        ; test_case "what an account spent or has left is named" `Quick test_what_an_account_spent_or_has_left_is_named
        ; test_case "kimi booster wallet" `Quick test_kimi_booster_wallet
        ; test_case "ollama-balance" `Quick test_ollama_balance
        ; test_case "deepseek-balance" `Quick test_deepseek_balance
        ; test_case "opencode-go-usage" `Quick test_opencode_go_usage
        ; test_case "Claude Code overage status" `Quick test_claude_overage_status
        ; test_case "Claude overage first retraction orders allowances" `Quick
            test_claude_first_retraction_orders_allowances
        ; test_case "resolved credential_state projection" `Quick test_resolved_credential_state
        ; test_case "only gating windows explain a refusal" `Quick
            test_only_gating_windows_explain_a_refusal
        ] )
    ; ( "window durations"
      , [ test_case "nonpositive window durations are rejected" `Quick
            test_nonpositive_window_durations_rejected
        ] )
    ; ( "scope room"
      , [ test_case "gate coverage by source" `Quick test_gate_coverage_by_source
        ; test_case "positive balance after projection" `Quick test_small_positive_balance
        ; test_case "last count before the limit" `Quick test_last_count_before_limit
        ; test_case "count over the limit" `Quick test_count_over_limit
        ; test_case "every window must be spent" `Quick
            test_scope_room_when_every_window_must_be_spent
        ; test_case "one spent window refuses" `Quick
            test_scope_room_when_one_spent_window_refuses
        ; test_case "record rests a scope by its source" `Quick
            test_record_rests_a_scope_by_its_source
        ; test_case "a late report keeps its observation time" `Quick
            test_late_report_keeps_its_observation_time
        ; test_case "a spent window with no reset rests until a success" `Quick
            test_record_without_a_reset_rests_until_a_success
        ; test_case "a Codex read with room ends a stated rest" `Quick
            test_codex_read_with_room_ends_a_stated_rest
        ; test_case "a report with room settles a spent one" `Quick
            test_record_with_room_settles_a_spent_report
        ; test_case "sparse sources are left to their refusals" `Quick
            test_record_leaves_sparse_sources_to_their_refusals
        ; test_case "room counts from when the read was sent" `Quick
            test_room_counts_from_when_the_read_was_sent
        ] )
    ; ( "antigravity /usage"
      , [ test_case "antigravity-usage" `Quick test_antigravity_usage
        ; test_case "complete model groups" `Quick test_model_group_coverage
        ; test_case "interleaved refused limits" `Quick test_interleaved_refused_limits
        ; test_case "a new group reading supersedes a preflight wait" `Quick
            test_model_group_preflight
        ; test_case "pool changes the selected path" `Quick test_pool_changes_the_selected_path
        ; test_case "a newer reading can release an already sleeping walk" `Quick
            (test_model_wait_recovery ~preflight:false)
        ; test_case "a model wait learned during preflight can end early" `Quick
            (test_model_wait_recovery ~preflight:true)
        ; test_case "an extended account wait yields to the other model" `Quick
            (test_model_wait_recovery ~preflight:false ~account:true)
        ; test_case "ACP refuses only the spent model group" `Quick test_acp_model_admission
        ; test_case "model groups survive restart" `Quick test_antigravity_history_groups
        ; test_case "version" `Quick test_antigravity_version
        ]
      )
    ; ( "muse usage"
      , [ test_case "muse-usage" `Quick test_muse_usage
        ; test_case "version" `Quick test_muse_version
        ; test_case "read asks the version before usage" `Quick test_muse_read
        ] )
    ; ( "reading scopes"
      , [ test_case "empty HTTP report removes old API key credit limits" `Quick
            test_http_empty_report_replaces_old_limit
        ; test_case "OpenRouter primary and credit reads are independent" `Quick
            test_openrouter_primary_and_credit_reads_are_independent
        ; test_case "a raising scope does not stop the rest" `Quick
            test_a_raising_scope_does_not_stop_the_rest
        ; test_case "an Antigravity read takes the ACP binding" `Quick
            test_an_antigravity_read_takes_the_acp_binding
        ; test_case "failed background schedule releases the account" `Quick
            test_failed_background_schedule_releases_scope
        ; test_case "an empty key sends no request" `Quick test_an_empty_key_sends_no_request
        ] )
    ; ( "repeating a read"
      , [ test_case "new and restored catalogue accounts start reading" `Quick
            test_catalogue_publication_wakes_usage_reads
        ; test_case "a resting account is read until it has room" `Quick
            test_a_resting_account_is_read_until_it_has_room
        ; test_case "runtime publication has no lost wake" `Quick
            test_runtime_publication_is_visible_before_wait
        ; test_case "repeats follow the catalogue and end when it drops the account" `Quick
            test_repeats_follow_the_catalogue_and_end_when_it_drops_the_account
        ; test_case "only accounts that can answer repeat, each on its period" `Quick
            test_only_accounts_that_can_answer_repeat_each_on_its_period
        ; test_case "a raising repeat does not end the repeats" `Quick
            test_a_raising_repeat_does_not_end_the_repeats
        ] )
    ]
;;

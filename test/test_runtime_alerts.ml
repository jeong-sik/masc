(* The operator alerts: an account only a person can clear, an assignment whose walk has
   no candidate it may call, and the notice the server sends when that list
   changes. *)

open Alcotest
open Masc

let own_id = "own_a.wide-model"
let spare_id = "spare_c.wide-model"

(* Three providers, so three account scopes. Inline keys keep every account
   configured: only the facts a case writes can raise an account alert. The
   capabilities table keeps the model known to the catalog check that a
   config commit runs, so a commit keeps all three runtimes. *)
let runtime_toml =
  {|
[runtime]
default = "main"
spare = "reserve"

[providers.own_a]
display-name = "Own A"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
credentials = { type = "inline", value = "alerts-own-key" }

[providers.spare_c]
display-name = "Spare C"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:3"
credentials = { type = "inline", value = "alerts-spare-key" }

[providers.elsewhere_e]
display-name = "Elsewhere E"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:5"
credentials = { type = "inline", value = "alerts-elsewhere-key" }

[runtime.orders.main]
steps = [{ service = "own_a", model = "wide-model" }]

[runtime.orders.reserve]
steps = [{ service = "spare_c", model = "wide-model" }]

[runtime.orders.elsewhere_e]
steps = [{ service = "elsewhere_e", model = "wide-model" }]

[runtime.services.own_a.models.wide-model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.own_a.models.wide-model.capabilities]
supports-tool-choice = true

[runtime.services.spare_c.models.wide-model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.spare_c.models.wide-model.capabilities]
supports-tool-choice = true

[runtime.services.elsewhere_e.models.wide-model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.elsewhere_e.models.wide-model.capabilities]
supports-tool-choice = true
|}
;;

(* Long enough for the fiber to wake on an idle machine. *)
let signal_wait_s = 5.0

(* How long a case listens to show that nothing was announced. *)
let quiet_wait_s = 0.5

(* Long enough that a rest written in a case does not end during it. *)
let rest_s = 3600.0

let scope_of runtime_id =
  match Runtime.quota_scope_of_runtime_id runtime_id with
  | Some scope -> scope
  | None -> failf "%s has no quota scope" runtime_id
;;

let cause_name = function
  | Server_runtime_alerts.Credential_rejected -> "credential_rejected"
  | Payment_refused -> "payment_refused"
  | Every_request_refused -> "every_request_refused"
  | Key_unreadable -> "key_unreadable"
  | Home_unusable -> "home_unusable"
;;

let current_alerts ~config =
  match Server_runtime_alerts.current ~config ~now:(Unix.gettimeofday ()) with
  | Ok alerts -> alerts
  | Error Server_runtime_alerts.(Authorization_unreadable | Lane_registry_being_replaced) ->
    fail "the alert list could not be read"
;;

let accounts_needing_a_person ~config =
  current_alerts ~config
  |> List.filter_map (function
    | Server_runtime_alerts.Account_needs_person { scope_id; runtime_ids; cause } ->
      Some (scope_id, (runtime_ids, cause_name cause))
    | No_callable_candidate _ | Verifier_lane_blocked _ | Outside_mac_login _ -> None)
;;

(* Each assignment with the candidate whose stated release comes first. *)
let assignments_with_nothing_to_call ~config =
  current_alerts ~config
  |> List.filter_map (function
    | Server_runtime_alerts.No_callable_candidate
        { assignment_id; release_runtime_id; keepers; release_at = (_ : float) } ->
      Some (assignment_id, release_runtime_id, keepers)
    | Account_needs_person _ | Verifier_lane_blocked _ | Outside_mac_login _ -> None)
;;

let observed_refusal scope =
  match Runtime_credential_refusal.refused ~scope with
  | Some observed -> observed
  | None -> fail "no refusal to probe"
;;

let load_runtime ?(toml = runtime_toml) ?(init = Runtime.init_default) path =
  Out_channel.with_open_bin path (fun oc -> output_string oc toml);
  match init ~config_path:path with
  | Ok () -> ()
  | Error detail -> failf "runtime.toml did not load: %s" detail
;;

let with_runtime ?toml ?init f =
  let saved = Runtime_config_commit.For_testing.snapshot () in
  let base_path = Unix.realpath (Filename.temp_dir "runtime-alerts-" "") in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore saved;
      Runtime_quota_window.reset_for_testing ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      load_runtime ?toml ?init (Filename.concat base_path "runtime.toml");
      f ~config:(Workspace.default_config base_path))
;;

let accounts = list (pair string (pair (list string) string))

(* The way production learns it: a reasonless 400, then the probe's smallest
   request refused the same way. *)
let test_a_refused_smallest_request_holds_its_account_until_an_answer () =
  with_runtime @@ fun ~config ->
  let scope = scope_of own_id in
  let held = [ Runtime_quota_window.scope_id scope, ([ own_id ], "every_request_refused") ] in
  check accounts "nothing holds the account yet" [] (accounts_needing_a_person ~config);
  Runtime_credential_refusal.note_refused ~scope ~at:1. Refused_without_reason;
  Runtime_credential_refusal.probe_refused ~scope ~at:2. (observed_refusal scope);
  check accounts "a refused smallest request holds it" held (accounts_needing_a_person ~config);
  Runtime_credential_refusal.note_refused ~scope ~at:3. Refused_without_reason;
  check accounts "a reasonless 400 after it keeps it held" held
    (accounts_needing_a_person ~config);
  Runtime_credential_refusal.note_answered_at ~answered_at:4. ~scope;
  check accounts "an answer releases it" [] (accounts_needing_a_person ~config)
;;

(* A probe answers for the refusal it observed. A refusal noted while it ran
   is newer than that answer. *)
let test_a_probe_answer_releases_only_the_refusal_it_observed () =
  with_runtime @@ fun ~config ->
  let scope = scope_of own_id in
  Runtime_credential_refusal.note_refused ~scope ~at:1. Refused_without_reason;
  Runtime_credential_refusal.probe_refused ~scope ~at:2. (observed_refusal scope);
  let observed = observed_refusal scope in
  Runtime_credential_refusal.note_refused ~scope ~at:3. Credential_rejected;
  Runtime_credential_refusal.probe_answered ~scope observed;
  check accounts "a refusal noted while the probe ran keeps it held"
    [ Runtime_quota_window.scope_id scope, ([ own_id ], "credential_rejected") ]
    (accounts_needing_a_person ~config);
  Runtime_credential_refusal.probe_answered ~scope (observed_refusal scope);
  check accounts "a probe answer releases it" [] (accounts_needing_a_person ~config)
;;

(* Reports can arrive late, so the table orders answers and refusals by the
   time each was noted. A hold goes with its own 401: an answer noted before
   the 401 leaves it, a 401 noted before the last answer holds nothing, and an
   answer after the 401 releases it even when a newer reasonless 400 stays the
   last refusal. *)
let test_a_hold_goes_with_the_time_of_its_own_refusal () =
  with_runtime @@ fun ~config ->
  let scope = scope_of own_id in
  let held = [ Runtime_quota_window.scope_id scope, ([ own_id ], "credential_rejected") ] in
  Runtime_credential_refusal.note_refused ~scope ~at:10. Credential_rejected;
  Runtime_credential_refusal.note_answered_at ~answered_at:5. ~scope;
  check accounts "an answer noted before the 401" held (accounts_needing_a_person ~config);
  Runtime_credential_refusal.note_refused ~scope ~at:30. Refused_without_reason;
  Runtime_credential_refusal.note_answered_at ~answered_at:20. ~scope;
  check accounts "an answer after the 401, reported after a newer reasonless 400" []
    (accounts_needing_a_person ~config);
  check bool "the reasonless 400 stays the last refusal" true
    (Option.is_some (Runtime_credential_refusal.refused ~scope));
  Runtime_credential_refusal.note_refused ~scope ~at:15. Credential_rejected;
  check accounts "a 401 noted before the last answer" [] (accounts_needing_a_person ~config)
;;

(* Reports can reach the table in any order, and the hold ends the same: the
   latest 401 that no answer has met holds the account, here the one at 15. *)
let test_a_hold_ends_the_same_whatever_order_the_reports_arrive_in () =
  let module R = Runtime_credential_refusal in
  let in_time_order =
    [ `Refused (10., R.Credential_rejected); `Answered 12.
    ; `Refused (15., R.Credential_rejected); `Refused (20., R.Refused_without_reason) ]
  and out_of_order =
    [ `Refused (10., R.Credential_rejected); `Refused (20., R.Refused_without_reason)
    ; `Refused (15., R.Credential_rejected); `Answered 12. ]
  in
  List.iter
    (fun (name, reports) ->
       with_runtime @@ fun ~config ->
       let scope = scope_of own_id in
       List.iter
         (function
           | `Refused (at, refusal) -> R.note_refused ~scope ~at refusal
           | `Answered at -> R.note_answered_at ~answered_at:at ~scope)
         reports;
       let held = [ Runtime_quota_window.scope_id scope, ([ own_id ], "credential_rejected") ] in
       check accounts (name ^ ": the 401 at 15 holds it") held (accounts_needing_a_person ~config);
       R.note_answered_at ~answered_at:14. ~scope;
       check accounts (name ^ ": an answer before 15 leaves it") held
         (accounts_needing_a_person ~config);
       R.note_answered_at ~answered_at:15. ~scope;
       check accounts (name ^ ": an answer at 15 releases it") [] (accounts_needing_a_person ~config))
    [ "in time order", in_time_order; "out of order", out_of_order ]
;;

(* The cases a last-refusal read cannot tell apart once several changes reach
   the reader in one wake. *)
let test_a_reasonless_refusal_holds_no_account_by_itself () =
  with_runtime @@ fun ~config ->
  let scope = scope_of own_id in
  Runtime_credential_refusal.note_refused ~scope ~at:1. Refused_without_reason;
  check accounts "a reasonless 400 alone holds nothing" [] (accounts_needing_a_person ~config);
  Runtime_credential_refusal.note_refused ~scope ~at:2. Credential_rejected;
  Runtime_credential_refusal.note_refused ~scope ~at:3. Refused_without_reason;
  check accounts "a 401 and then a reasonless 400 hold it"
    [ Runtime_quota_window.scope_id scope, ([ own_id ], "credential_rejected") ]
    (accounts_needing_a_person ~config);
  Runtime_credential_refusal.note_answered_at ~answered_at:4. ~scope;
  Runtime_credential_refusal.note_refused ~scope ~at:5. Refused_without_reason;
  check accounts "an answer and then a reasonless 400 hold nothing" []
    (accounts_needing_a_person ~config)
;;

let test_a_payment_refusal_holds_its_account_until_an_answer () =
  with_runtime @@ fun ~config ->
  let scope = scope_of own_id in
  let held = [ Runtime_quota_window.scope_id scope, ([ own_id ], "payment_refused") ] in
  let refused at source = Runtime_quota_window.note_observed_exhausted_at ~now:at ~scope ~source in
  refused 1. Provider_quota_refused;
  check accounts "a spent limit opens again by itself" [] (accounts_needing_a_person ~config);
  refused 2. Payment_refused;
  check bool "the rest of the refusal is long over" false
    (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ()));
  check accounts "and the account still waits for a person" held (accounts_needing_a_person ~config);
  Runtime_credential_refusal.note_refused ~scope ~at:3. Every_request_refused;
  check accounts "a refused smallest request says less" held (accounts_needing_a_person ~config);
  Runtime_credential_refusal.note_refused ~scope ~at:4. Credential_rejected;
  check accounts "a refused credential comes first"
    [ Runtime_quota_window.scope_id scope, ([ own_id ], "credential_rejected") ]
    (accounts_needing_a_person ~config);
  Runtime_credential_refusal.note_answered_at ~answered_at:5. ~scope;
  Runtime_quota_window.note_succeeded_at ~answered_at:5. ~scope;
  check accounts "an answer releases it" [] (accounts_needing_a_person ~config);
  refused 4.5 Payment_refused;
  check accounts "a refusal from before the answer, reported late" []
    (accounts_needing_a_person ~config);
  refused 6. Payment_refused;
  check accounts "a refusal after the answer" held (accounts_needing_a_person ~config);
  Runtime_quota_window.note_exhausted ~scope ~source:Payment_refused ~resets_at:7.;
  check accounts "a stated release clears it" [] (accounts_needing_a_person ~config);
  refused 8. Payment_refused;
  check accounts "a refusal after that release" held (accounts_needing_a_person ~config)
;;

(* Two Claude Code sign-ins, one Codex sign-in and one inline API key. *)
let signed_in_toml =
  {|
[runtime]
default = "main"

[providers.first_login]
display-name = "First login"
protocol = "claude-code"
command = "/usr/bin/true"
account-home = "/nowhere/first"

[providers.second_login]
display-name = "Second login"
protocol = "claude-code"
command = "/usr/bin/true"
account-home = "/nowhere/second"

[providers.codex_login]
display-name = "Codex login"
protocol = "codex-app-server"
command = "/usr/bin/true"
account-home = "/nowhere/codex"

[providers.own_a]
display-name = "Own A"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
credentials = { type = "inline", value = "alerts-own-key" }

[runtime.orders.main]
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
  { service = "codex", model = "gpt-6.2-sol" },
  { service = "own_a", model = "wide-model" },
]

[runtime.services.claude-code]
accounts = ["first_login", "second_login"]

[runtime.services.claude-code.models.claude-opus-5-6]
max-context = 1000000

[runtime.services.own_a.models.wide-model]
max-context = 200000
tools-support = true
streaming = true
|}
;;

(* 2026-12-23: the operator logged out of the Mac and in again under a running
   server, and every Claude Code account read as not signed in. *)
let test_a_server_outside_the_mac_login_says_so_in_place_of_its_accounts () =
  with_runtime ~toml:signed_in_toml @@ fun ~config:_ ->
  let first = "first_login.claude-opus-5-6-high"
  and second = "second_login.claude-opus-5-6-high"
  and codex = "codex_login.gpt-6.2-sol" in
  let told mac_login =
    let now = Unix.gettimeofday () in
    Server_runtime_alerts.accounts_needing_a_person ~mac_login
      ~accounts:(Runtime_accounts_view.load ~now).accounts ~now
    |> List.map (function
      | Server_runtime_alerts.Outside_mac_login { runtime_ids } ->
        "outside " ^ String.concat "," runtime_ids
      | Account_needs_person { runtime_ids; cause; scope_id = (_ : string) } ->
        String.concat "," runtime_ids ^ " " ^ cause_name cause
      | No_callable_candidate _ | Verifier_lane_blocked _ -> fail "not an account alert")
    |> List.sort String.compare
  in
  let refuse runtime_id =
    Runtime_credential_refusal.note_refused ~scope:(scope_of runtime_id) ~at:1. Credential_rejected
  in
  refuse own_id;
  refuse codex;
  check (list string) "an API key's 401 and a Codex sign-in say nothing about the login"
    [ codex ^ " credential_rejected"; own_id ^ " credential_rejected" ]
    (told (fun () -> fail "the login was asked about a key or a sign-in kept in a file"));
  refuse first;
  refuse second;
  check (list string) "outside the login, one alert stands for both keychain sign-ins"
    [ codex ^ " credential_rejected"; "outside " ^ first ^ "," ^ second
    ; own_id ^ " credential_rejected" ]
    (told (fun () -> Mac_login_session.Outside));
  let each_account =
    [ codex ^ " credential_rejected"; first ^ " credential_rejected"
    ; own_id ^ " credential_rejected"
    ; second ^ " credential_rejected" ]
  in
  check (list string) "inside it, each account needs its own sign-in" each_account
    (told (fun () -> Mac_login_session.Inside));
  check (list string) "on another system too" each_account
    (told (fun () -> Mac_login_session.Not_mac));
  let alerts mac_login =
    let now = Unix.gettimeofday () in
    Server_runtime_alerts.accounts_needing_a_person ~mac_login
      ~accounts:(Runtime_accounts_view.load ~now).accounts ~now
  in
  let inside = alerts (fun () -> Mac_login_session.Inside)
  and outside = alerts (fun () -> Mac_login_session.Outside) in
  check (list string) "a login that ends clears no account whose refusal still holds"
    [ "raised outside" ]
    (Server_runtime_alerts.changes ~before:inside ~after:outside
     |> List.map (function
       | Server_runtime_alerts.Raised (Outside_mac_login _) -> "raised outside"
       | Raised (Account_needs_person _ | No_callable_candidate _ | Verifier_lane_blocked _) ->
         "raised another"
       | Cleared _ -> "cleared"
       | Open_at_start _ -> "open at start"));
  check int "the accounts that are gone with the alert are cleared" 4
    (List.length (Server_runtime_alerts.changes ~before:inside ~after:[]))
;;

(* An account whose program goes is still blocked by what blocked it, so the
   operator is not told that its alert cleared. They are once that is repaired. *)
let test_an_alert_outlives_the_program_of_its_account () =
  let computer = Unix.realpath (Filename.temp_dir "runtime-alerts-programs-" "") in
  Fun.protect
    ~finally:(fun () ->
      ignore (Runtime_exact_output_registry.unpublish ());
      Fs_compat.remove_tree computer)
  @@ fun () ->
  let at name = Filename.concat computer name in
  let programs = [ at "claude"; at "codex" ] in
  List.iter (Unix.symlink "/usr/bin/true") programs;
  Unix.mkdir (at "codex-home") 0o700;
  Out_channel.with_open_bin
    (Filename.concat (at "codex-home") "config.toml")
    (fun oc -> output_string oc "model_providers = ");
  let toml =
    Printf.sprintf
      {|
[runtime]
default = "main"

[providers.working]
display-name = "Working"
protocol = "claude-code"
command = %S
account-home = "/nowhere/working"

[providers.refused]
display-name = "Refused"
protocol = "claude-code"
command = %S
account-home = "/nowhere/refused"

[providers.keyless]
display-name = "Keyless"
protocol = "claude-code"
command = %S
account-home = "/nowhere/keyless"

[providers.keyless.credentials]
type = "file"
path = %S

[providers.homeless]
display-name = "Homeless"
protocol = "codex-app-server"
command = %S
account-home = %S

[runtime.orders.main]
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
  { service = "codex", model = "gpt-6.2-sol" },
]

[runtime.services.claude-code]
accounts = ["working", "refused", "keyless"]

[runtime.services.claude-code.models.claude-opus-5-6]
max-context = 1000000
|}
      (at "claude") (at "claude") (at "claude") (at "no-such-key") (at "codex")
      (at "codex-home")
  in
  (* The server comes up past an account it cannot use. A strict load refuses it. *)
  with_runtime ~toml ~init:Runtime.init_default_degraded_report @@ fun ~config ->
  let refused = scope_of "refused.claude-opus-5-6-high" in
  Runtime_credential_refusal.note_refused ~scope:refused ~at:1. Credential_rejected;
  (* The refused account alone checks finished work. *)
  (match
     Agent_core.Exact_output.load_resolver_snapshot
       ~target_binding_policy:Agent_core.Exact_output.Exclude_unbound_targets ()
   with
   | Error _ -> fail "the embedded catalog did not load"
   | Ok snapshot ->
     let slot_ids = [ "refused.claude-opus-5-6-high" ] in
     (match
        Runtime.publish_exact_output_registry ~cli_runtime_ids:slot_ids
          ~lanes:
            [ { Runtime_schema.owner = Runtime_schema.Builtin Standalone_lane.Verifier
              ; enabled = true
              ; steps = Own []
              ; slot_ids
              ; max_output_tokens = Some 4096
              }
            ]
          snapshot
      with
      | Error detail -> failf "publish exact output registry failed: %s" detail
      | Ok _ -> ()));
  let work_goes_unchecked () =
    current_alerts ~config
    |> List.exists (function
      | Server_runtime_alerts.Verifier_lane_blocked _ -> true
      | Account_needs_person _ | No_callable_candidate _ | Outside_mac_login _ -> false)
  in
  let read mac_login =
    let now = Unix.gettimeofday () in
    let accounts = (Runtime_accounts_view.load ~now).accounts in
    ( List.length
        (List.filter
           (fun (account : Runtime_accounts_view.account) ->
              match account.declared_credential with
              | Runtime_standing.No_program -> true
              | Usable | No_key | No_login -> false)
           accounts)
    , Server_runtime_alerts.accounts_needing_a_person
        ~mac_login:(fun () -> mac_login)
        ~accounts ~now )
  in
  let names alerts =
    alerts
    |> List.map (function
      | Server_runtime_alerts.Account_needs_person { runtime_ids; cause; scope_id = (_ : string) } ->
        String.concat "," runtime_ids ^ " " ^ cause_name cause
      | Outside_mac_login { runtime_ids } -> "outside " ^ String.concat "," runtime_ids
      | No_callable_candidate _ | Verifier_lane_blocked _ -> fail "not an account alert")
    |> List.sort String.compare
  in
  let blocked =
    [ "homeless.gpt-6.2-sol home_unusable"
    ; "keyless.claude-opus-5-6-high key_unreadable"
    ; "refused.claude-opus-5-6-high credential_rejected"
    ]
  in
  let blocked_outside =
    [ "homeless.gpt-6.2-sol home_unusable"
    ; "keyless.claude-opus-5-6-high key_unreadable"
    ; "outside refused.claude-opus-5-6-high"
    ]
  in
  let missing, before = read Mac_login_session.Inside in
  let (_ : int), before_outside = read Mac_login_session.Outside in
  check int "every program is here" 0 missing;
  check (list string) "three accounts need a person" blocked (names before);
  check (list string) "outside the Mac login, the sign-in of one cannot be read" blocked_outside
    (names before_outside);
  check bool "nobody checks finished work" true (work_goes_unchecked ());
  List.iter Sys.remove programs;
  let missing, after = read Mac_login_session.Inside in
  let (_ : int), after_outside = read Mac_login_session.Outside in
  check int "no program is here" 4 missing;
  check (list string) "the same three do, and the working one is not added" blocked (names after);
  check (list string) "nor has the login changed" blocked_outside (names after_outside);
  check bool "nor is there anybody to check finished work" true (work_goes_unchecked ());
  List.iter
    (fun (before, after) ->
       check int "so the operator is told nothing" 0
         (List.length (Server_runtime_alerts.changes ~before ~after)))
    [ before, after; before_outside, after_outside ];
  List.iter (Unix.symlink "/usr/bin/true") programs;
  Runtime_credential_refusal.note_answered_at ~answered_at:2. ~scope:refused;
  let (_ : int), answered = read Mac_login_session.Inside in
  check bool "an account that answers again checks it" false (work_goes_unchecked ());
  match Server_runtime_alerts.changes ~before:after ~after:answered with
  | [ Server_runtime_alerts.Cleared alert ] ->
    check (list string) "an account that answers again is told as cleared, once"
      [ "refused.claude-opus-5-6-high credential_rejected" ]
      (names [ alert ])
  | _ -> fail "not one alert that cleared"
;;

let register_keeper ~base_path name =
  match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
  | Ok meta -> ignore (Keeper_registry.For_testing.register ~base_path name meta)
  | Error error -> failf "meta fixture: %s" error
;;

let rest runtime_id =
  Runtime_quota_window.note_exhausted ~scope:(scope_of runtime_id)
    ~source:Provider_quota_refused ~resets_at:(Unix.gettimeofday () +. rest_s)
;;

(* The fiber the server runs, on a fresh runtime with one running operator
   Keeper, [alpha], on the default assignment. [before_install] runs before
   the fiber reads its first list. *)
let with_fiber ?(before_install = fun () -> ()) f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  let base_path = Unix.realpath (Filename.temp_dir "runtime-alerts-fiber-" "") in
  let original = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore original;
      Runtime_candidate_backpressure.install_rest_observer ignore;
      Runtime_config_commit.install_config_commit_observer (fun ~runtime_config_path:_ -> ());
      Runtime_quota_window.reset_for_testing ();
      Keeper_registry.For_testing.clear ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let path = Filename.concat base_path "runtime.toml" in
      load_runtime path;
      let config = Workspace.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      register_keeper ~base_path "alpha";
      let notices = Eio.Stream.create max_int in
      let alerts_name =
        Workspace_dataset_event.dataset_to_wire Workspace_dataset_event.Runtime_alerts
      in
      let id = "runtime-alerts" in
      Sse.subscribe_external ~may_read:(fun _ -> true) ~id
        ~callback:(fun (event : Sse.external_event) ->
          match
            ( Json_util.assoc_string_opt "type" event.ext_payload
            , Json_util.assoc_string_opt "dataset" event.ext_payload )
          with
          | Some kind, Some dataset
            when String.equal kind Workspace_dataset_event.event_type
                 && String.equal dataset alerts_name ->
            Eio.Stream.add notices ()
          | (Some _ | None), (Some _ | None) -> ())
        ();
      Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () ->
        before_install ();
        let told = Eio.Stream.create max_int in
        Eio.Switch.run @@ fun sw ->
        Server_provider_rest_broadcast.install ~sw ~clock ~config
          ~tell_operator:(Eio.Stream.add told);
        let take label stream ~what =
          match Eio.Time.with_timeout clock signal_wait_s (fun () -> Ok (Eio.Stream.take stream)) with
          | Ok value -> value
          | Error `Timeout -> failf "%s: no %s" label what
        in
        let expect_notice label = take label notices ~what:"alerts notice" in
        let expect_quiet label =
          match
            Eio.Time.with_timeout clock quiet_wait_s (fun () -> Ok (Eio.Stream.take notices))
          with
          | Ok () -> failf "%s: an alerts notice" label
          | Error `Timeout -> ()
        in
        let expect_told label = take label told ~what:"desktop notice" in
        f ~config ~path ~expect_notice ~expect_quiet ~expect_told ~told))
;;

(* What the operator's desktop is told, without the release, which two rests
   written a moment apart can order either way. *)
let alert_name = function
  | Server_runtime_alerts.Account_needs_person { scope_id; cause } ->
    Printf.sprintf "account %s %s" scope_id (cause_name cause)
  | No_callable_candidate
      { assignment_id; keepers; release_at = (_ : float); release_runtime_id = (_ : string) } ->
    Printf.sprintf "assignment %s [%s]" assignment_id (String.concat "," keepers)
  | Verifier_lane_blocked { lane_id; slot_ids; release_at = (_ : float option); release_runtime_id = (_ : string option) } ->
    Printf.sprintf "verifier_lane %s [%s]" lane_id (String.concat "," slot_ids)
  | Outside_mac_login { runtime_ids } ->
    Printf.sprintf "outside the Mac login [%s]" (String.concat "," runtime_ids)
;;

let change_name = function
  | Server_runtime_alerts.Open_at_start alerts ->
    "open at start: " ^ String.concat "; " (List.map alert_name alerts)
  | Raised alert -> "raised: " ^ alert_name alert
  | Cleared alert -> "cleared: " ^ alert_name alert
;;

let test_an_assignment_alerts_while_nothing_can_be_called_and_stops_when_its_keepers_move () =
  with_fiber @@ fun ~config ~path ~expect_notice ~expect_quiet ~expect_told ~told ->
  let walks = list (triple string string (list string)) in
  rest own_id;
  expect_quiet "the spare candidate can still be called";
  check walks "nothing to tell while the spare answers" []
    (assignments_with_nothing_to_call ~config);
  rest spare_id;
  expect_notice "every account of the order rests";
  check walks "the assignment the Keeper walks, released first by its own candidate"
    [ "main", own_id, [ "alpha" ] ]
    (assignments_with_nothing_to_call ~config);
  check string "the operator is told" "raised: assignment main [alpha]"
    (change_name (expect_told "every account of the order rests"));
  Runtime_candidate_backpressure.notify_rest_recorded ();
  expect_quiet "the same list read again";
  (match
     Runtime_models_commit.edit_models ~runtime_config_path:path
       ~expected_source_revision:
         (Runtime_config_projection.config_source_revision_to_string
            (Runtime_config_projection.config_observation ~path runtime_toml).source_revision)
       [ Runtime_models_edit.Set_default "elsewhere_e" ]
   with
   | Ok (_ : Runtime_models_commit.models_edit) -> ()
   | Error (Runtime_models_commit.Models_refused _ | Models_source_conflict _ | Models_edit_failed _) ->
     fail "the default did not move");
  expect_notice "the commit that moves the Keeper";
  check string "the operator is told it cleared" "cleared: assignment main [alpha]"
    (change_name (expect_told "the commit that moves the Keeper"));
  check bool "the old assignment still rests" true
    (Runtime_quota_window.is_exhausted ~scope:(scope_of own_id) ~now:(Unix.gettimeofday ()));
  check walks "the Keeper's new walk can be called" []
    (assignments_with_nothing_to_call ~config);
  check int "nothing else is told" 0 (Eio.Stream.length told)
;;

(* A server that starts while a walk already rests tells it once, together,
   and a start tells nothing as cleared. *)
let test_the_first_read_since_start_tells_what_already_holds_once () =
  with_fiber ~before_install:(fun () -> rest own_id; rest spare_id)
  @@ fun ~config:_ ~path:_ ~expect_notice:_ ~expect_quiet ~expect_told ~told ->
  check string "what held at the start" "open at start: assignment main [alpha]"
    (change_name (expect_told "the start"));
  Runtime_candidate_backpressure.notify_rest_recorded ();
  expect_quiet "the same list read again";
  check int "nothing else is told" 0 (Eio.Stream.length told)
;;

(* A person knows the account and its model by the names in the settings. *)
let test_an_alert_goes_by_the_names_of_the_settings () =
  with_runtime @@ fun ~config:_ ->
  Runtime_credential_refusal.note_refused ~scope:(scope_of own_id) ~at:1. Credential_rejected;
  let now = Unix.gettimeofday () in
  let refused =
    Server_runtime_alerts.accounts_needing_a_person
      ~mac_login:(fun () -> Mac_login_session.Inside)
      ~accounts:(Runtime_accounts_view.load ~now).accounts ~now
  and nobody_answers =
    Server_runtime_alerts.No_callable_candidate
      { assignment_id = "main"; release_at = now; release_runtime_id = own_id; keepers = [ "alpha" ] }
  in
  let open Yojson.Safe.Util in
  match
    Server_runtime_alerts.to_json ~instance_id:"inst" (refused @ [ nobody_answers ])
    |> member "alerts" |> to_list
  with
  | [ account; order ] ->
    check (list string) "the account" [ "Own A" ]
      (account |> member "accounts" |> to_list |> List.map to_string);
    check string "the model that is back first" "wide-model (Own A)"
      (order |> member "release_model" |> to_string)
  | alerts -> failf "%d alerts in place of 2" (List.length alerts)
;;

let test_verifier_lane_blocked_wire_and_changes () =
  let blocked_no_release =
    Server_runtime_alerts.Verifier_lane_blocked
      { lane_id = "verifier_exact"
      ; slot_ids = [ "claude.a"; "openai.b" ]
      ; release_at = None
      ; release_runtime_id = None
      }
  in
  let blocked_with_release =
    Server_runtime_alerts.Verifier_lane_blocked
      { lane_id = "verifier_exact"
      ; slot_ids = [ "claude.a"; "openai.b" ]
      ; release_at = Some 1797897600.0
      ; release_runtime_id = Some "claude.a"
      }
  in
  check bool "distinct release states are not equal" false
    (Server_runtime_alerts.equal blocked_no_release blocked_with_release);
  check int "same lane subject produces no duplicate raise/clear" 0
    (List.length
       (Server_runtime_alerts.changes
          ~before:[ blocked_no_release ]
          ~after:[ blocked_with_release ]));
  let json = Server_runtime_alerts.to_json ~instance_id:"inst-v" [ blocked_no_release ] in
  (match Yojson.Safe.Util.member "alerts" json with
   | `List [ `Assoc fields ] ->
     check (option string) "kind" (Some "verifier_lane_blocked")
       (match List.assoc_opt "kind" fields with Some (`String s) -> Some s | _ -> None);
     check bool "release_at is null" true (List.assoc_opt "release_at" fields = Some `Null);
     check bool "release_model is null" true
       (List.assoc_opt "release_model" fields = Some `Null)
   | _ -> fail "expected single verifier_lane_blocked JSON alert");
  (match Server_runtime_alerts.changes ~before:[] ~after:[ blocked_no_release ] with
   | [ Server_runtime_alerts.Raised alert ] ->
     check string "raised name" "verifier_lane verifier_exact [claude.a,openai.b]" (alert_name alert)
   | _ -> fail "expected single Raised verifier_lane_blocked change")
;;

let test_verifier_lane_blocked_when_observed_exhausted () =
  let saved = Runtime_config_commit.For_testing.snapshot () in
  let base_path = Unix.realpath (Filename.temp_dir "runtime-alerts-verifier-" "") in
  Fun.protect
    ~finally:(fun () ->
      Completion_authority_agent.clear_verifier_lane_blocked ();
      ignore (Runtime_exact_output_registry.unpublish ());
      Runtime_config_commit.For_testing.restore saved;
      Fs_compat.remove_tree base_path)
    (fun () ->
      load_runtime (Filename.concat base_path "runtime.toml");
      let config = Workspace.default_config base_path in
      let catalog_toml =
        {|
[[providers]]
id = "own_a"
kind = "openai_compat"
base_url = "http://127.0.0.1:1"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat_extended"

[[models]]
model_id = "wide-model"
provider_name = "own_a"
max_context_tokens = 200000
max_output_tokens = 4096
supports_response_format_json = true
supports_structured_output = false
input_per_million = 1.0

[[targets]]
id = "own_a.wide-model"
provider_ref = "own_a"
model_id = "wide-model"
|}
      in
      (match
         Agent_core.Exact_output.load_resolver_snapshot
           ~target_binding_policy:Agent_core.Exact_output.Exclude_unbound_targets
           ~catalog:
             (Agent_core.Exact_output.Full_replacement
                { source = "alerts-test"; contents = catalog_toml })
           ()
       with
       | Error _ -> fail "verifier alerts catalog should load"
       | Ok snapshot ->
         (match
            Runtime.publish_exact_output_registry
              ~cli_runtime_ids:[]
              ~lanes:
                [ { Runtime_schema.owner = Runtime_schema.Builtin Standalone_lane.Verifier
                  ; enabled = true
                  ; steps = Own []
                  ; slot_ids = [ "own_a.wide-model" ]
                  ; max_output_tokens = Some 4096
                  }
                ]
              snapshot
          with
          | Error detail -> failf "publish exact output registry failed: %s" detail
          | Ok _ -> ()));
      let verifier_alerts () =
        current_alerts ~config
        |> List.filter_map (function
          | Server_runtime_alerts.Verifier_lane_blocked { lane_id; slot_ids; _ } ->
            Some (lane_id, slot_ids)
          | Account_needs_person _ | No_callable_candidate _ | Outside_mac_login _ -> None)
      in
      check (list (pair string (list string))) "healthy lane raises no alert" [] (verifier_alerts ());
      Completion_authority_agent.set_verifier_lane_blocked_for_testing (Some [ "own_a.wide-model" ]);
      check (list (pair string (list string))) "exhausted lane raises alert"
        [ "verifier_exact", [ "own_a.wide-model" ] ] (verifier_alerts ());
      Completion_authority_agent.clear_verifier_lane_blocked ();
      check (list (pair string (list string))) "cleared lane drops alert" [] (verifier_alerts ()))
;;

(* The catalog has no provider for the accounts of [runtime_toml], so none of
   them does an internal job. The lane that checks finished work follows the
   default order, and a boot publishes it with no slot. *)
let test_a_lane_nobody_can_do_alerts_until_it_is_off () =
  with_fiber @@ fun ~config ~path ~expect_notice ~expect_quiet ~expect_told ~told ->
  Fun.protect ~finally:(fun () -> ignore (Runtime_exact_output_registry.unpublish ()))
  @@ fun () ->
  let expect_change label expected =
    expect_notice label;
    check string label expected (change_name (expect_told label))
  in
  Server_runtime_bootstrap.publish_exact_output_registry ();
  expect_change "a boot publishes it" "raised: verifier_lane verifier_exact []";
  let kept =
    match Runtime_exact_output_registry.prepare_retention () with
    | Some kept -> kept
    | None -> fail "no registry is published"
  in
  (match
     Runtime_exact_output_registry.transact_replacement kept ~apply_write:(fun () ->
       (match Server_runtime_alerts.current ~config ~now:(Unix.gettimeofday ()) with
        | Error Server_runtime_alerts.Lane_registry_being_replaced -> ()
        | Error Server_runtime_alerts.Authorization_unreadable | Ok _ ->
          fail "a list was read while the lanes were being replaced");
       Runtime_candidate_backpressure.notify_rest_recorded ();
       expect_quiet "a wake during the write";
       Runtime_exact_output_registry.Not_committed ())
   with
   | Ok (Runtime_exact_output_registry.Not_committed ()) -> ()
   | Ok (Runtime_exact_output_registry.Committed ()) | Error _ -> fail "the write did not run");
  expect_quiet "the same list once the write ended";
  load_runtime
    ~toml:(runtime_toml ^ "\n[runtime.exact_output_lanes.verifier_exact]\nenabled = false\n")
    path;
  Server_runtime_bootstrap.publish_exact_output_registry ();
  expect_change "the lane is turned off" "cleared: verifier_lane verifier_exact []";
  check int "nothing else is told" 0 (Eio.Stream.length told)
;;

let test_review_admission_error_lane_blocking () =
  let check_blocking label expected refusal =
    let core = Keeper_review_admission_error.core_error refusal in
    (match Keeper_review_admission_error.of_core_error core with
     | None -> fail ("roundtrip failed for " ^ label)
     | Some decoded ->
       check bool (label ^ " equal") true (Keeper_review_admission_error.equal refusal decoded);
       check bool (label ^ " is_lane_blocking") expected
         (Keeper_review_admission_error.is_lane_blocking decoded));
    check string (label ^ " terminal code") "config_error"
      (Keeper_terminal_reason.code_of_core_error core);
    check bool (label ^ " failure class") true
      (Keeper_terminal_reason.failure_class core = Keeper_terminal_reason.Config_invalid);
    check bool (label ^ " turn failure cause") true
      (Keeper_turn_failure_cause.of_core_error core = Keeper_turn_failure_cause.Config_invalid);
    check bool (label ^ " request failure cause") true
      ((Keeper_request_failure.of_core_error core).cause
       = Keeper_request_failure.Configuration_refused
           { field = Keeper_review_admission_error.field refusal
           ; detail = Keeper_review_admission_error.detail refusal
           });
    check bool (label ^ " runtime failure route") true
      (Keeper_runtime_failure_route.route_of_error
         ~boundary:Keeper_runtime_failure_route.Masc_execution
         core
       = Keeper_runtime_failure_route.Exhausted_visible_alive
           { terminal = Keeper_runtime_failure_route.Config_mismatch })
  in
  check_blocking "verifier_exact_slot_unadmitted" true
    (Keeper_review_admission_error.Verifier_exact_slot_unadmitted { detail = "no slot" });
  check_blocking "verifier_runtime_unsuitable" false
    (Keeper_review_admission_error.Verifier_runtime_unsuitable { detail = "deferred lane" });
  check_blocking "review_execution_owner_unavailable" false
    (Keeper_review_admission_error.Review_execution_owner_unavailable { detail = "fs unavailable" })
;;

let () =
  run
    "runtime_alerts"
    [ ( "accounts"
      , [ test_case "a refused smallest request holds its account until an answer" `Quick
            test_a_refused_smallest_request_holds_its_account_until_an_answer
        ; test_case "a probe answer releases only the refusal it observed" `Quick
            test_a_probe_answer_releases_only_the_refusal_it_observed
        ; test_case "a hold goes with the time of its own refusal" `Quick
            test_a_hold_goes_with_the_time_of_its_own_refusal
        ; test_case "a hold ends the same whatever order the reports arrive in" `Quick
            test_a_hold_ends_the_same_whatever_order_the_reports_arrive_in
        ; test_case "a reasonless refusal holds no account by itself" `Quick
            test_a_reasonless_refusal_holds_no_account_by_itself
        ; test_case "a payment refusal holds its account until an answer" `Quick
            test_a_payment_refusal_holds_its_account_until_an_answer
        ; test_case "an alert goes by the names of the settings" `Quick
            test_an_alert_goes_by_the_names_of_the_settings
        ; test_case "an alert outlives the program of its account" `Quick
            test_an_alert_outlives_the_program_of_its_account
        ; test_case "a server outside the Mac login says so in place of its accounts" `Quick
            test_a_server_outside_the_mac_login_says_so_in_place_of_its_accounts
        ] )
    ; ( "assignments"
      , [ test_case
            "an assignment alerts while nothing can be called and stops when its Keepers move"
            `Quick
            test_an_assignment_alerts_while_nothing_can_be_called_and_stops_when_its_keepers_move
        ; test_case "the first read since the start tells what already holds, once" `Quick
            test_the_first_read_since_start_tells_what_already_holds_once
        ] )
    ; ( "verifier_lane"
      , [ test_case "verifier_lane_blocked wire JSON and subject changes" `Quick
            test_verifier_lane_blocked_wire_and_changes
        ; test_case "verifier_exact alerts while observed exhausted and clears" `Quick
            test_verifier_lane_blocked_when_observed_exhausted
        ; test_case "a lane nobody can do alerts until it is off" `Quick
            test_a_lane_nobody_can_do_alerts_until_it_is_off
        ; test_case "typed review admission errors classify lane blocking without strings" `Quick
            test_review_admission_error_lane_blocking
        ] )
    ]
;;

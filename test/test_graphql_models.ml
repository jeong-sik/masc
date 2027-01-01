(* Query.modelSettings: who answers each order and each internal job now, what
   every Keeper calls next and what it passes over (RFC
   models-are-accounts-and-orders, D7). Query.modelConnections: what of this
   computer can be connected (D10). The screens show these answers and work none
   of them out again. *)

open Alcotest
open Masc
open Yojson.Safe.Util

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_models_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  dir
;;

let settings_text =
  {|[runtime]
default = "main"
spare = "backup"
max-context = 300000

[providers.first]
display-name = "First login"
protocol = "claude-code"
command = "/usr/bin/true"
account-home = "/nowhere/first"

[providers.second]
display-name = "Second login"
protocol = "claude-code"
command = "/usr/bin/true"
account-home = "/nowhere/second"
max-concurrent = 2

[providers.apart]
display-name = "Kept apart"
protocol = "claude-code"
command = "/usr/bin/true"
account-home = "/nowhere/apart"

[providers.resting]
display-name = "Turned off"
protocol = "claude-code"
command = "/usr/bin/true"
account-home = "/nowhere/resting"
enabled = false

[providers.own]
display-name = "Own server"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"

[runtime.services.claude-code]
accounts = ["first", "second", "resting"]

[runtime.services.claude-code.models.claude-opus-5-6]
max-context = 1000000

[runtime.services.own.models."big/model:1"]
max-context = 524288
tools-support = true

[runtime.orders.main]
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
]

[runtime.orders.backup]
steps = [
  { service = "own", model = "big/model:1", temperature = 0.5 },
]

[runtime.assignments]
assigned = "backup"
follower = "main"
|}
;;

let with_part ?(text = settings_text) part by =
  match Astring.String.cut ~sep:part text with
  | Some (before, after) -> before ^ by ^ after
  | None -> failf "the settings have no %s" part
;;

let first = "first.claude-opus-5-6-high"
and second = "second.claude-opus-5-6-high"
and own = "own.big-model-1-temperature-0.5"

let write path text = Out_channel.with_open_bin path (fun out -> output_string out text)

(* The server comes up on the file, as it does in production. *)
let with_settings_env ?(text = settings_text) f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  let saved = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Runtime_quota_window.reset_for_testing ();
      Runtime_config_commit.For_testing.restore saved;
      Fs_compat.clear_fs ())
    (fun () ->
       Masc_test_deps.with_workspace base_path
       @@ fun () ->
       let config = Workspace_utils.default_config base_path in
       ignore (Workspace.init config ~agent_name:None);
       let config_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
       Fs_compat.mkdir_p (Filename.dirname config_path);
       write config_path text;
       (match Runtime.init_default_degraded_report ~config_path with
        | Ok () -> ()
        | Error error -> failf "the server did not come up: %s" error);
       f ~env ~config ~config_path)
;;

let with_settings ?text f = with_settings_env ?text (fun ~env:_ -> f)

(* The same settings with internal jobs. A client does a job only in the seats
   its account declares. *)
let settings_with_jobs =
  with_part
    {|account-home = "/nowhere/first"
|}
    {|account-home = "/nowhere/first"
max-concurrent = 2
|}
  ^ {|
[runtime.exact_output_lanes.board_attention_exact]
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
]
max_output_tokens = 4000

[runtime.exact_output_lanes.hitl_auto_judge]
steps = [
  { service = "own", model = "big/model:1" },
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
]

[runtime.exact_output_lanes.librarian_exact]
enabled = false
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
]

[runtime.exact_output_lanes.librarian_memory]
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "high", accounts = ["second"] },
]
max_output_tokens = 4000

[runtime.addon_exact_lanes.quiz.grade]
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "minimal" },
  { service = "claude-code", model = "claude-opus-5-6", effort = "high", accounts = ["second"] },
]
|}
;;

(* The server publishes the jobs once the settings are loaded. *)
let with_jobs ?(text = settings_with_jobs) f =
  with_settings ~text
  @@ fun ~config ~config_path:_ ->
  Fun.protect
    ~finally:(fun () -> ignore (Runtime_exact_output_registry.unpublish () : (unit, _) result))
  @@ fun () ->
  Server_runtime_bootstrap.publish_exact_output_registry ();
  f config
;;

let query =
  {|{ modelSettings {
      generatedAt revision running changedRevision refusal contextCap defaultOrder spareOrder
      orders { name contextLimit window resumesAt takesSpare goesOnToSpare spareUnreached
        steps { service model effort thinking ownAccounts window refusal
          request { key valueJson }
          calls { account runtimeId enabled standing { state cause until { at by } } } }
        answersNow { step account runtimeId } }
      services { name label kind start undecided
        accounts { name label place enabled billing login loginCommand sameLoginAs scopeId routeRevision maxConcurrent listsModels
          standing { state } accountFactNotedAt usage { window minutes label usedFraction resetsAt observedAt } }
        offers { model window efforts unverifiedEfforts thinkingSwitch takesTools takesImages makesImages described }
        unknownModelEfforts }
      keepers { name order followsDefault resumesAt
        next { order step account runtimeId }
        nextAfter { order step account runtimeId }
        skipped { order step account standing { state cause } }
        lastAnswered { runtimeId model effort at } }
      jobs { name description required enabled maxOutputTokens followsDefault lacks resumesAt
        steps { refusal calls { account runtimeId } }
        answersNow { step account runtimeId } }
      media { seat step { refusal calls { account runtimeId } }
        answersNow { step account runtimeId }
        picked { model effort account } }
      patches { id name orders followsDefault }
    } }|}
;;

let answer ?(caller = Masc_test_deps.operator_caller ()) ?(query = query) config =
  let response = Masc_test_graphql.handle_query ~config ~caller ~allow_mutations:false ~query () in
  Yojson.Safe.from_string response.body
;;

let read field json =
  (match member "errors" json with
   | `Null -> ()
   | errors -> failf "the query answered with errors: %s" (Yojson.Safe.to_string errors));
  json |> member "data" |> member field
;;

let settings config = read "modelSettings" (answer config)

let named name rows =
  match
    List.find_opt (fun row -> String.equal (row |> member "name" |> to_string) name) (to_list rows)
  with
  | Some row -> row
  | None -> failf "nothing is called %s in %s" name (Yojson.Safe.to_string rows)
;;

let json = testable Yojson.Safe.pp Yojson.Safe.equal
let parsed text = Yojson.Safe.from_string text

let runtime id =
  match Runtime.get_runtime_by_id id with
  | Some runtime -> runtime
  | None -> failf "%s is not loaded" id
;;

let scope id = Runtime_instance.quota_scope_of_runtime (runtime id)

let refuse_credential id =
  Runtime_credential_refusal.note_refused
    ~scope:(scope id)
    ~at:(Unix.gettimeofday ())
    Runtime_credential_refusal.Credential_rejected
;;

let forgive id = Runtime_credential_refusal.note_answered ~scope:(scope id)
let order_of settings name = settings |> member "orders" |> named name
let keeper_of settings name = settings |> member "keepers" |> named name
let job_of settings name = settings |> member "jobs" |> named name

let position ?(step = 0) account id =
  parsed (Printf.sprintf {|{"step":%d,"account":%S,"runtimeId":%S}|} step account id)
;;

let place ?(step = 0) order account id =
  parsed (Printf.sprintf {|{"order":%S,"step":%d,"account":%S,"runtimeId":%S}|} order step account id)
;;

let test_a_keeper_says_whom_it_calls_one_after_another () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  let settings = settings config in
  let calls name =
    let keeper = keeper_of settings name in
    member "next" keeper, member "nextAfter" keeper
  in
  check (pair json json) "each account of its order, and then the spare order"
    (place "main" "first" first, `List [ place "main" "second" second; place "backup" "own" own ])
    (calls "follower");
  check (pair json json) "a Keeper on the spare order has nobody after it"
    (place "backup" "own" own, `List [])
    (calls "assigned");
  check
    (list (pair string bool))
    "only the order that is not the spare one goes on in it"
    [ "main", true; "backup", false ]
    (settings
     |> member "orders"
     |> to_list
     |> List.map (fun order ->
       order |> member "name" |> to_string, order |> member "goesOnToSpare" |> to_bool))
;;

let test_a_keeper_not_turned_on_yet_is_listed () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  let keepers =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.Workspace.base_path
  in
  Fs_compat.mkdir_p keepers;
  write
    (Filename.concat keepers "newcomer.toml")
    {|[keeper]
name = "newcomer"
instructions = "Read the open issues."
activation_mode = "manual"
|};
  let newcomer = keeper_of (settings config) "newcomer" in
  check (option string) "it takes the default order" (Some "main")
    (newcomer |> member "order" |> to_string_option);
  check bool "it follows the default" true (newcomer |> member "followsDefault" |> to_bool)
;;

let test_the_account_that_cannot_answer_is_passed_over () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  refuse_credential first;
  Fun.protect ~finally:(fun () -> forgive first)
  @@ fun () ->
  let settings = settings config in
  let main = settings |> member "orders" |> named "main" in
  check
    json
    "the next account of the step answers"
    (parsed (Printf.sprintf {|{"step":0,"account":"second","runtimeId":%S}|} second))
    (member "answersNow" main);
  check int "an order runs in the cap, not in the window of its model" 300000 (main |> member "window" |> to_int);
  let step = main |> member "steps" |> index 0 in
  check
    (list (triple string bool (option string)))
    "every account of the step is there, and one that is off has no standing"
    [ "first", true, Some "BLOCKED_ACCOUNT"
    ; "second", true, Some "UNVERIFIED"
    ; "resting", false, None
    ]
    (step
     |> member "calls"
     |> to_list
     |> List.map (fun call ->
       ( call |> member "account" |> to_string
       , call |> member "enabled" |> to_bool
       , match member "standing" call with
         | `Null -> None
         | standing -> Some (standing |> member "state" |> to_string) )));
  check
    (list string)
    "the account that refused says when"
    [ "first" ]
    (settings
     |> member "services"
     |> named "claude-code"
     |> member "accounts"
     |> to_list
     |> List.filter (fun account -> member "accountFactNotedAt" account <> `Null)
     |> List.map (fun account -> account |> member "name" |> to_string));
  let follower = settings |> member "keepers" |> named "follower" in
  check
    json
    "a Keeper on the order starts where the order answers"
    (parsed (Printf.sprintf {|{"order":"main","step":0,"account":"second","runtimeId":%S}|} second))
    (member "next" follower);
  check
    json
    "and says whom it passes over, and why"
    (parsed
       {|[{"order":"main","step":0,"account":"first","standing":{"state":"BLOCKED_ACCOUNT","cause":"CREDENTIAL"}}]|})
    (member "skipped" follower)
;;

let spend ~resets_at id =
  Runtime_quota_window.note_exhausted
    ~scope:(scope id)
    ~source:Runtime_quota_window.Provider_quota_refused
    ~resets_at
;;

let test_a_keeper_goes_on_in_the_spare_order () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  let now = Unix.gettimeofday () in
  spend ~resets_at:(now +. 7200.) first;
  spend ~resets_at:(now +. 3600.) second;
  let read = settings config in
  let main = read |> member "orders" |> named "main" in
  check json "an order whose accounts all rest answers nobody" `Null (member "answersNow" main);
  check
    (float 1.)
    "and says when the first of them is called again"
    (now +. 3600.)
    (main |> member "resumesAt" |> to_float);
  (* The view asked who answers at that time. The rest lasts until then. *)
  check json "reading it ended no rest" main (order_of (settings config) "main");
  let follower = read |> member "keepers" |> named "follower" in
  check
    json
    "its Keeper starts in the spare order"
    (parsed (Printf.sprintf {|{"order":"backup","step":0,"account":"own","runtimeId":%S}|} own))
    (member "next" follower);
  check json "though its own order is still the one it was given" (`String "main")
    (member "order" follower);
  check
    (list (pair string string))
    "and it names each account it passed over"
    [ "first", "DEFERRED"; "second", "DEFERRED" ]
    (follower
     |> member "skipped"
     |> to_list
     |> List.map (fun skip ->
       ( skip |> member "account" |> to_string
       , skip |> member "standing" |> member "state" |> to_string )))
;;

(* A walk holds back only what a provider dated (RFC-provider-path-rest, K1 and
   K4). *)
let test_an_undated_rest_only_puts_an_account_last () =
  with_settings (fun ~config ~config_path:_ ->
    let throttle id =
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(runtime id).Runtime_instance.candidate_backpressure
        ~retry_after:None
    in
    throttle first;
    check json "its sibling is called before it" (position "second" second)
      (order_of (settings config) "main" |> member "answersNow");
    throttle second;
    let main = order_of (settings config) "main" in
    check json "with nobody else it is called all the same" (position "first" first)
      (member "answersNow" main);
    check json "so there is nothing to wait for" `Null (member "resumesAt" main));
  with_settings
  @@ fun ~config ~config_path:_ ->
  let yesterday = Unix.gettimeofday () -. 86400. in
  List.iter
    (fun id ->
       Runtime_quota_window.note_observed_exhausted_at
         ~now:yesterday
         ~scope:(scope id)
         ~source:Runtime_quota_window.Provider_quota_refused)
    [ first; second ];
  let main = order_of (settings config) "main" in
  check json "a quota refused without a date is asked again after its rest" (position "first" first)
    (member "answersNow" main);
  check string "though the account has not answered since" "BLOCKED_ACCOUNT"
    (main |> member "steps" |> index 0 |> member "calls" |> index 0 |> member "standing"
     |> member "state" |> to_string)
;;

let test_an_account_that_needs_a_person_is_not_waited_for () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  let release = Unix.gettimeofday () +. 3600. in
  refuse_credential first;
  Fun.protect ~finally:(fun () -> List.iter forgive [ first; second ])
  @@ fun () ->
  spend ~resets_at:release second;
  check (float 1.) "the account with a date is waited for" release
    (order_of (settings config) "main" |> member "resumesAt" |> to_float);
  refuse_credential second;
  let main = order_of (settings config) "main" in
  check json "one that has to log in again does not come back by itself" `Null
    (member "resumesAt" main);
  check json "and answers nobody" `Null (member "answersNow" main)
;;

(* What a turn on the account of [id] gets before its client starts. A client
   that started without the key of its account would run on the login in its
   home, and somebody else would pay. *)
let check_no_client_starts id =
  let goes_past = function
    | Ok _ -> failf "%s started without the credential of its account" id
    | Error refusal ->
      check bool "the turn goes on to the next account" true
        (Keeper_lane_walk.another_may_serve
           ~dispatch:Keeper_attempt_dispatch.Rejected_before_dispatch
           (Keeper_turn_account.account_refused refusal))
  in
  let ask account =
    Runtime_account_access.authorize Runtime_account_access.Operator_call account
  in
  match (runtime id).execution with
  | Runtime_execution.Claude_code { account_home; _ } -> goes_past (ask account_home)
  | Codex_app_server { account_home; _ } -> goes_past (ask account_home)
  | Agent_core _ | Acp _ -> ()
;;

let causes_the_operator_is_told config =
  match Server_runtime_alerts.current ~config ~now:(Unix.gettimeofday ()) with
  | Error Server_runtime_alerts.(Authorization_unreadable | Lane_registry_being_replaced) ->
    fail "the alerts could not be read"
  | Ok alerts ->
    Server_runtime_alerts.to_json ~instance_id:"" alerts
    |> member "alerts"
    |> to_list
    |> List.map (fun alert -> alert |> member "cause" |> to_string)
;;

(* A key nobody set, a key the file says nothing of, a key file somebody moved,
   and a Codex home whose settings do not parse. The server comes up on each. *)
let test_an_account_nothing_can_call_is_passed_over () =
  let home = temp_dir () in
  write (Filename.concat home "config.toml") "model_providers = ";
  let key_file =
    Printf.sprintf "type = \"file\"\npath = %S" (Filename.concat home "no-such-key")
  in
  let over_http credentials =
    Printf.sprintf
      {|protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"

[providers.broken.credentials]
%s

[runtime.services.broken.models.some-model]
max-context = 200000
tools-support = true
|}
      credentials
  in
  let login protocol =
    Printf.sprintf
      {|protocol = %S
command = "/usr/bin/true"
account-home = %S
|}
      protocol
      home
  in
  List.iter
    (fun (label, service, tables, cause, told) ->
       with_settings
         ~text:
           (with_part
              {|{ service = "own", model = "big/model:1", temperature = 0.5 },|}
              (Printf.sprintf
                 {|{ service = %S, model = "some-model", accounts = ["broken"] },
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },|}
                 service)
            ^ "\n[providers.broken]\n"
            ^ tables)
       @@ fun ~config ~config_path:_ ->
       let assigned = keeper_of (settings config) "assigned" in
       check json (label ^ ": the next step answers") (place ~step:1 "backup" "first" first)
         (member "next" assigned);
       check
         json
         (label ^ ": the Keeper says what is wrong with the account")
         (parsed
            (Printf.sprintf
               {|[{"order":"backup","step":0,"account":"broken","standing":{"state":"BLOCKED_ACCOUNT","cause":%S}}]|}
               cause))
         (member "skipped" assigned);
       check (list string) (label ^ ": the operator is told") [ told ]
         (causes_the_operator_is_told config);
       check_no_client_starts "broken.some-model")
    [ ( "a key nobody set"
      , "broken"
      , over_http "type = \"env\"\nkey = \"MASC_TEST_A_KEY_NOBODY_SET\""
      , "KEY_MISSING"
      , "key_unreadable" )
    ; ( "a key the file says nothing of"
      , "deepseek"
      , {|protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"
catalog-provider = "deepseek"

[runtime.services.deepseek.models.some-model]
max-context = 200000
tools-support = true
|}
      , "KEY_MISSING"
      , "key_unreadable" )
    ; "an API key file", "broken", over_http key_file, "KEY_MISSING", "key_unreadable"
    ; ( "a Claude Code key file"
      , "claude-code"
      , login "claude-code"
        ^ Printf.sprintf
            {|
[providers.broken.credentials]
%s

[runtime.services.claude-code.models.some-model]
max-context = 200000
|}
            key_file
      , "KEY_MISSING"
      , "key_unreadable" )
    ; ( "a Codex home"
      , "codex"
      , login "codex-app-server"
        ^ {|
[runtime.services.codex.models.some-model]
max-context = 200000
|}
      , "CREDENTIAL"
      , "home_unusable" )
    ]
;;

(* A Keeper calls again itself what it saw fail, and the others call it last. *)
let test_a_failure_is_read_as_the_keeper_reads_it () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  Runtime_candidate_backpressure.note_failed_attempt
    ~candidate:(runtime first).Runtime_instance.candidate_backpressure
    ~failure:Server_error
    ~recorded_by:(Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"follower");
  let settings = settings config in
  check json "the order is answered by the next account" (position "second" second)
    (order_of settings "main" |> member "answersNow");
  check json "the Keeper that saw it fail starts there again" (place "main" "first" first)
    (keeper_of settings "follower" |> member "next")
;;

let test_a_failure_puts_the_rest_in_order_again () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  Runtime_candidate_backpressure.note_failed_attempt
    ~candidate:(runtime second).Runtime_instance.candidate_backpressure
    ~failure:Server_error
    ~recorded_by:(Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"follower");
  let follower = keeper_of (settings config) "follower" in
  check json "the first account answers" (place "main" "first" first) (member "next" follower);
  check json "and once it fails, the one this Keeper saw fail comes last"
    (`List [ place "backup" "own" own; place "main" "second" second ])
    (member "nextAfter" follower)
;;

(* What an account that refuses a turn leaves is put in order as any walk puts
   it, with the Keeper's own marks. *)
let test_a_refusal_ends_the_favour_of_its_own_marks () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  refuse_credential first;
  Fun.protect ~finally:(fun () -> forgive first)
  @@ fun () ->
  Runtime_candidate_backpressure.note_failed_attempt
    ~candidate:(runtime second).Runtime_instance.candidate_backpressure
    ~failure:Server_error
    ~recorded_by:(Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"follower");
  let follower = keeper_of (settings config) "follower" in
  check json "the spare order answers before the account it saw fail" (place "backup" "own" own)
    (member "next" follower);
  check json "which is called after that" (`List [ place "main" "second" second ])
    (member "nextAfter" follower);
  check (list string) "and both accounts of its order are passed over" [ "first"; "second" ]
    (follower
     |> member "skipped"
     |> to_list
     |> List.map (fun skip -> skip |> member "account" |> to_string))
;;

let test_the_last_answer_names_the_model_while_the_settings_have_it () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  let last_answer runtime_id ~at =
    Keeper_turn_pulse.note_answer
      ~base_path:config.Workspace.base_path
      ~keeper_name:"follower"
      ~at
      ~runtime_id;
    let answer = keeper_of (settings config) "follower" |> member "lastAnswered" in
    List.map (fun field -> member field answer) [ "runtimeId"; "model"; "effort" ]
  in
  let now = Unix.gettimeofday () in
  check
    (list json)
    "a runtime the settings have"
    [ `String first; `String "claude-opus-5-6"; `String "high" ]
    (last_answer first ~at:now);
  check
    (list json)
    "one they no longer have is only its id"
    [ `String "gone.model-high"; `Null; `Null ]
    (last_answer "gone.model-high" ~at:(now +. 1.))
;;

(* A tool call is judged by the first judge. No cable asks the second one. *)
let judging ~name ~enabled ~asked ~not_asked =
  Printf.sprintf
    {|[patch]
name = %S
enabled = %b
operator_authority = true

[[judges]]
id = "asked"
order = %S
instructions = "Read it."

[[judges]]
id = "not-asked"
order = %S
instructions = "Read it."

[[cables]]
id = "calls"
from = "keeper:follower.out.tool_input"
to = "keeper:follower.in.tool_run"
judge = "asked"
|}
    name
    enabled
    asked
    not_asked
;;

(* The two connected models share an explicit order. Only the comparison
   follows the workspace default. The unused model asks for neither. *)
let deliberating =
  {|[patch]
name = "Council"
enabled = true
operator_authority = true

[[utilities]]
id = "input"
kind = "panel_input"
preset = "council"

[[utilities]]
id = "reader"
kind = "model"
preset = "council"
order = "backup"
instructions = "Find faults."

[[utilities]]
id = "left-out"
kind = "model"
preset = "council"
order = "gone"
instructions = "Find faults."

[[utilities]]
id = "reviews"
kind = "collect"
preset = "council"
min_answered = 1

[[utilities]]
id = "compare"
kind = "compare"
preset = "council"
instructions = "Weigh the reviews."

[[utilities]]
id = "writer"
kind = "model"
preset = "council"
order = "backup"
instructions = "Report the findings."

[[utilities]]
id = "output"
kind = "panel_output"
preset = "council"

[[cables]]
id = "ask"
from = "domain:tasks.out.task_submitted"
to = "panel:council.in.deliberate"

[[cables]]
id = "read"
from = "utility:input.out.fire"
to = "utility:reader.in.trigger"

[[cables]]
id = "include-question"
from = "utility:input.out.fire"
to = "utility:reviews.in.trigger"

[[cables]]
id = "include-answer"
from = "utility:reader.out.fire"
to = "utility:reviews.in.trigger"

[[cables]]
id = "weigh"
from = "utility:reviews.out.fire"
to = "utility:compare.in.trigger"

[[cables]]
id = "report"
from = "utility:compare.out.fire"
to = "utility:writer.in.trigger"

[[cables]]
id = "done"
from = "utility:writer.out.fire"
to = "utility:output.in.trigger"
|}
;;

let test_the_patches_that_call_an_order () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  let folder = Filename.concat (Patchbay_patch_store.config_root_of config) "patches" in
  Fs_compat.mkdir_p folder;
  let patch id text = write (Filename.concat folder (id ^ ".toml")) text in
  patch "council" deliberating;
  patch "gone" (judging ~name:"Names one that is gone" ~enabled:true ~asked:"gone" ~not_asked:"backup");
  patch "off" (judging ~name:"Turned off" ~enabled:false ~asked:"backup" ~not_asked:"backup");
  patch "plain" "[patch]\nname = \"Asks no model\"\nenabled = true\n";
  check
    json
    "those that are on, with the orders whose models they call"
    (parsed
       {|[{"id":"council","name":"Council","orders":["backup"],"followsDefault":true},
          {"id":"gone","name":"Names one that is gone","orders":["gone"],"followsDefault":false}]|})
    (settings config |> member "patches")
;;

let test_a_spare_with_nobody_new_is_not_gone_on_into () =
  with_settings
    ~text:
      (with_part
         {|{ service = "own", model = "big/model:1", temperature = 0.5 }|}
         {|{ service = "claude-code", model = "claude-opus-5-6", effort = "high" }|})
  @@ fun ~config ~config_path:_ ->
  let settings = settings config in
  let main = order_of settings "main" in
  check json "the order has called them all" (`Bool false) (member "goesOnToSpare" main);
  check json "and none of them for want of a window" (`List []) (member "spareUnreached" main);
  check json "so its Keeper calls each once" (`List [ place "main" "second" second ])
    (keeper_of settings "follower" |> member "nextAfter")
;;

let test_an_order_off_the_spare_waits_for_its_own () =
  with_settings ~text:(with_part "[runtime.orders.main]\n" "[runtime.orders.main]\nspare = false\n")
  @@ fun ~config ~config_path:_ ->
  let now = Unix.gettimeofday () in
  List.iter (spend ~resets_at:(now +. 3600.)) [ first; second ];
  let settings = settings config in
  let main = order_of settings "main" in
  check json "the order says so" (`Bool false) (member "takesSpare" main);
  check json "no turn goes on" (`Bool false) (member "goesOnToSpare" main);
  check json "and not for want of a window" (`List []) (member "spareUnreached" main);
  let follower = keeper_of settings "follower" in
  check json "its Keeper calls nobody else" `Null (member "next" follower);
  check (float 1.) "and waits for its own" (now +. 3600.) (follower |> member "resumesAt" |> to_float)
;;

(* A turn is built for the windows of its own order. *)
let test_a_narrow_spare_is_not_gone_on_into () =
  let unreached settings order =
    settings
    |> member "orders"
    |> named order
    |> member "spareUnreached"
    |> to_list
    |> List.map to_int
  in
  with_settings (fun ~config ~config_path:_ ->
    check (list int) "a spare as wide as the order is" [] (unreached (settings config) "main"));
  with_settings ~text:(with_part "max-context = 524288" "max-context = 262144")
  @@ fun ~config ~config_path:_ ->
  let now = Unix.gettimeofday () in
  List.iter (spend ~resets_at:(now +. 3600.)) [ first; second ];
  let settings = settings config in
  check (list int) "the step of the spare a turn of the order does not fit" [ 0 ]
    (unreached settings "main");
  check json "so no turn goes on there" (`Bool false)
    (order_of settings "main" |> member "goesOnToSpare");
  check (list int) "which the spare order itself walks" [] (unreached settings "backup");
  let follower = settings |> member "keepers" |> named "follower" in
  check json "its Keeper waits" `Null (member "next" follower);
  check (float 1.) "for its own order" (now +. 3600.) (follower |> member "resumesAt" |> to_float)
;;

let test_the_route_of_an_account () =
  let http ?(endpoint = "http://127.0.0.1:9/v1") ?(label = "Own server") path =
    let text =
      with_part
        {|display-name = "Own server"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"|}
        (Printf.sprintf
           {|display-name = %S
protocol = "openai-compatible-http"
endpoint = %S
request-path = %S|}
           label endpoint path)
    in
    with_settings ~text
    @@ fun ~config ~config_path:_ ->
    let account =
      settings config |> member "services" |> named "own" |> member "accounts" |> named "own"
    in
    let route = account |> member "routeRevision" |> to_string in
    check bool "each route is identified" true (String.length route > 0);
    route
  in
  let path = "/v1/chat/completions" in
  let original = http path in
  check string "a label does not change the route" original (http ~label:"New label" path);
  check bool "a different request path under the same account" false
    (String.equal original (http "/other/chat/completions"));
  check bool "a different endpoint under the same account" false
    (String.equal original (http ~endpoint:"http://127.0.0.1:8/v1" path))
;;

let test_acp_route () =
  let route ~args ~strip =
    let text =
      settings_text
      ^ Printf.sprintf
          {|
[providers.muse]
protocol = "acp"
driver = "muse_code"
command = "/usr/bin/true"
args = [%s]
strip-env = [%S]
|}
          args strip
    in
    with_settings ~text
    @@ fun ~config ~config_path:_ ->
    let accounts =
      settings config
      |> member "services"
      |> to_list
      |> List.concat_map (fun service -> service |> member "accounts" |> to_list)
    in
    `List accounts |> named "muse" |> member "routeRevision" |> to_string
  in
  let args = {|"--profile", "one"|} and strip = "EXAMPLE_A" in
  let original = route ~args ~strip in
  check bool "argument boundaries on the same executable" false
    (String.equal original (route ~args:{|"--profile one"|} ~strip));
  check bool "removed environment names are part of the route" false
    (String.equal original (route ~args ~strip:"EXAMPLE_B"))
;;

let test_what_the_file_says_of_accounts_and_models () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  let settings = settings config in
  let claude = settings |> member "services" |> named "claude-code" in
  check string "a client is called by its own name" "Claude Code" (claude |> member "label" |> to_string);
  check string "and is one" "CLIENT" (claude |> member "kind" |> to_string);
  check
    (list (triple string (option int) string))
    "the accounts come in their order, and the one no order takes comes last"
    [ "first", Some 0, "SUBSCRIPTION"
    ; "second", Some 1, "SUBSCRIPTION"
    ; "resting", Some 2, "SUBSCRIPTION"
    ; "apart", None, "SUBSCRIPTION"
    ]
    (claude
     |> member "accounts"
     |> to_list
     |> List.map (fun account ->
       ( account |> member "name" |> to_string
       , account |> member "place" |> to_int_option
       , account |> member "billing" |> to_string )));
  let own_service = settings |> member "services" |> named "own" in
  let scopes =
    claude |> member "accounts" |> to_list
    |> List.map (fun account -> account |> member "scopeId" |> to_string)
  in
  check int "each account of a client says which login it is" 4
    (List.length (List.sort_uniq String.compare scopes));
  check
    string
    "a server on this machine costs nothing"
    "LOCAL"
    (own_service |> member "accounts" |> index 0 |> member "billing" |> to_string);
  check
    json
    "a model only the file knows is offered as the file describes it"
    (parsed
       {|[{"model":"big/model:1","window":524288,"efforts":null,"unverifiedEfforts":null,"thinkingSwitch":false,"takesTools":true,"takesImages":null,"makesImages":null,"described":true}]|})
    (member "offers" own_service);
  let of_a_typed_name service =
    service |> member "unknownModelEfforts" |> to_option (fun levels -> List.map to_string (to_list levels))
  in
  check
    (option (list string))
    "nobody says what else that server takes"
    None
    (of_a_typed_name own_service);
  check
    (list bool)
    "Claude Code has a flag for a high effort, and none that turns thinking off"
    [ true; false ]
    (let levels = Option.get (of_a_typed_name claude) in
     List.map (Fun.flip List.mem levels) [ "high"; "none" ]);
  check
    (list bool)
    "a server can be asked which models it has, and an official client cannot"
    [ true; false ]
    (List.map
       (fun service ->
          service |> member "accounts" |> index 0 |> member "listsModels" |> to_bool)
       [ own_service; claude ]);
  let backup = settings |> member "orders" |> named "backup" in
  check
    json
    "a step gives back the values it sends"
    (parsed {|[{"key":"temperature","valueJson":"0.5"}]|})
    (backup |> member "steps" |> index 0 |> member "request");
  let assigned = settings |> member "keepers" |> named "assigned" in
  check bool "a Keeper given an order does not follow the default" false
    (assigned |> member "followsDefault" |> to_bool);
  check string "and starts in it" own
    (assigned |> member "next" |> member "runtimeId" |> to_string)
;;

(* Two limits can run over the same length of time. *)
let test_a_limit_is_named_only_beside_another_one () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  let now = Unix.gettimeofday () in
  let ended = int_of_float now - 60
  and open_still = int_of_float now + 3600 in
  let window limit_id (role : Runtime_provider_usage_window.window_role) resets_at
    : Runtime_provider_usage_window.window
    =
    { limit_id = Some limit_id
    ; model_group = None
    ; kind = Five_hour
    ; role
    ; utilization = Percent 40
    ; resets_at = Some resets_at
    }
  in
  let names observed_at windows =
    Runtime_provider_usage_window.record
      ~scope:(scope first)
      ~observed_at
      { source = Zai_quota_limit_read; windows };
    settings config
    |> member "services"
    |> named "claude-code"
    |> member "accounts"
    |> named "first"
    |> member "usage"
    |> to_list
    |> List.map (fun line -> line |> member "label" |> to_string_option)
    |> List.sort (Option.compare String.compare)
  in
  check
    (list (option string))
    "one that counts something else is not shown, and gives no reason for a name"
    [ None ]
    (names (now -. 3.) [ window "calls" Gates_model_calls open_still; window "tools" Counts_other_use open_still ]);
  check
    (list (option string))
    "two of them are told apart"
    [ Some "calls"; Some "one-model" ]
    (names (now -. 2.) [ window "calls" Gates_model_calls open_still; window "one-model" Gates_model_calls open_still ]);
  check
    (list (option string))
    "the one that is left once the other has ended is still not the limit on every call"
    [ Some "one-model" ]
    (names (now -. 1.) [ window "calls" Gates_model_calls ended; window "one-model" Gates_model_calls open_still ])
;;

let test_a_limit_masc_knows_needs_no_word_of_the_provider () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  let now = Unix.gettimeofday () in
  let window label : Runtime_provider_usage_window.window =
    { limit_id = None
    ; model_group = None
    ; kind = Provider_label label
    ; role = Gates_model_calls
    ; utilization = Percent 40
    ; resets_at = Some (int_of_float now + 3600)
    }
  in
  Runtime_provider_usage_window.record
    ~scope:(scope first)
    ~observed_at:now
    { source = Zai_quota_limit_read; windows = List.map window [ "monthly"; "a new one" ] };
  check
    (slist (pair string (option string)) compare)
    "a kind for the one, and the word itself for the other"
    [ "MONTH", None; "OTHER", Some "a new one" ]
    (settings config
     |> member "services"
     |> named "claude-code"
     |> member "accounts"
     |> named "first"
     |> member "usage"
     |> to_list
     |> List.map (fun line ->
       line |> member "window" |> to_string, line |> member "label" |> to_string_option))
;;

let test_an_account_says_how_to_sign_in_again () =
  let set = Masc_test_deps.with_process_env in
  set "HOME" (Some (temp_dir ()))
  @@ fun () ->
  set "CLAUDE_CONFIG_DIR" None
  @@ fun () ->
  with_settings
    ~text:
      (settings_text
       ^ {|
[providers.here]
display-name = "The login of this computer"
protocol = "claude-code"
command = "/usr/bin/true"

[providers.keyed]
display-name = "On a key"
protocol = "claude-code"
command = "/usr/bin/true"
credentials = { type = "file", path = "/nowhere/key" }

[providers.muse]
protocol = "acp"
driver = "muse_code"
command = "/usr/bin/true"
|})
  @@ fun ~config ~config_path:_ ->
  let commands () =
    let accounts =
      settings config
      |> member "services"
      |> to_list
      |> List.concat_map (fun service -> service |> member "accounts" |> to_list)
    in
    List.map
      (fun name -> name, `List accounts |> named name |> member "loginCommand" |> to_string_option)
      [ "here"; "first"; "muse"; "keyed"; "own" ]
  in
  let expected here =
    [ "here", here; "first", None; "muse", Some "muse login"; "keyed", None; "own", None ]
  in
  let rows = list (pair string (option string)) in
  check rows "an account whose login window cannot be opened here names a command"
    (expected (Some "claude auth login"))
    (commands ());
  set "ANTHROPIC_API_KEY" (Some "not-a-real-key")
  @@ fun () ->
  check rows "a key of the server is used before the login of this computer" (expected None)
    (commands ())
;;

(* The catalog of a new build can refuse a step the file has. *)
let test_a_step_the_server_goes_past_says_why () =
  let steps effort =
    Printf.sprintf {|{ service = "claude-code", model = "claude-opus-5-6", effort = %S },|} effort
  in
  with_settings ~text:(with_part (steps "high") (steps "minimal" ^ "\n  " ^ steps "high"))
  @@ fun ~config ~config_path:_ ->
  let settings = settings config in
  let main = order_of settings "main" in
  match main |> member "steps" |> to_list with
  | [ refused; good ] ->
    (match member "refusal" refused with
     | `String reason ->
       check bool ("the reason lists supported effort values: " ^ reason) true
         (Astring.String.is_infix ~affix:"claude-opus-5-6" reason
          && Astring.String.is_infix ~affix:"high" reason)
     | other -> failf "no reason: %s" (Yojson.Safe.to_string other));
    check json "a job that follows the order is told the same" (member "refusal" refused)
      (job_of settings "candle_appraiser" |> member "steps" |> index 0 |> member "refusal");
    check json "nobody runs it, so it has no window" `Null (member "window" refused);
    check
      (list json)
      "and no account of it can be called"
      [ `Null; `Null; `Null ]
      (refused |> member "calls" |> to_list |> List.map (member "standing"));
    check json "the next step has none" `Null (member "refusal" good);
    check int "and answers" 1 (main |> member "answersNow" |> member "step" |> to_int)
  | steps -> failf "%d steps" (List.length steps)
;;

let test_a_job_is_answered_where_it_calls () =
  with_jobs
  @@ fun config ->
  let judge = job_of (settings config) "hitl_auto_judge" in
  check bool "a server the catalog does not know cannot do a job, and its step says so" true
    (judge |> member "steps" |> index 0 |> member "refusal" <> `Null);
  check json "so the next step does" (position ~step:1 "first" first) (member "answersNow" judge);
  Runtime_candidate_backpressure.note_failed_attempt
    ~candidate:(runtime first).Runtime_instance.candidate_backpressure
    ~failure:Server_error
    ~recorded_by:(Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"follower");
  let settings = settings config in
  check json "a failure puts the account last in an order" (position "second" second)
    (order_of settings "main" |> member "answersNow");
  check json "and not in a job" (position "first" first)
    (job_of settings "board_attention_exact" |> member "answersNow")
;;

(* MASC needs the job, and nobody it names can do it. *)
let test_a_job_nobody_can_do_stops_alone () =
  with_jobs
    ~text:
      (with_part
         ~text:settings_with_jobs
         {|  { service = "own", model = "big/model:1" },
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
|}
         {|  { service = "own", model = "big/model:1" },
|})
  @@ fun config ->
  let settings = settings config in
  check json "nobody answers it" `Null
    (job_of settings "hitl_auto_judge" |> member "answersNow");
  check json "and the others are answered" (position "first" first)
    (job_of settings "board_attention_exact" |> member "answersNow")
;;

let test_a_job_waits_for_the_time_a_provider_stated () =
  with_jobs
  @@ fun config ->
  let now = Unix.gettimeofday () in
  let read () = job_of (settings config) "board_attention_exact" in
  spend ~resets_at:(now +. 7200.) first;
  check json "the next account answers" (position "second" second) (member "answersNow" (read ()));
  spend ~resets_at:(now +. 3600.) second;
  let job = read () in
  check json "with both held nobody does" `Null (member "answersNow" job);
  check (float 1.) "until the first of them is called again" (now +. 3600.)
    (job |> member "resumesAt" |> to_float)
;;

(* An account that rests with no stated time is called last, except by a review:
   that one takes its accounts as the steps list them. *)
let test_a_review_takes_its_accounts_as_listed () =
  with_jobs
    ~text:
      (settings_with_jobs
       ^ {|
[runtime.exact_output_lanes.verifier_exact]
steps = [{ service = "claude-code", model = "claude-opus-5-6", effort = "high" }]
|})
  @@ fun config ->
  Runtime_candidate_backpressure.note_rate_limit
    ~candidate:(runtime first).Runtime_instance.candidate_backpressure
    ~retry_after:None;
  let settings = settings config in
  check json "another job calls its sibling first" (position "second" second)
    (job_of settings "board_attention_exact" |> member "answersNow");
  check json "the review does not" (position "first" first)
    (job_of settings "verifier_exact" |> member "answersNow")
;;

(* A file that says nothing of jobs: a new operator with a server of their own
   that the catalog does not know, and one with a Codex subscription. *)
let test_a_job_nobody_of_the_default_order_can_do () =
  (with_jobs
    ~text:
      {|
[runtime]
default = "main"

[providers.own]
display-name = "Own server"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"
exact-body-timeout-s = 60.0

[runtime.services.own.models."big/model:1"]
max-context = 524288
tools-support = true

[runtime.orders.main]
steps = [{ service = "own", model = "big/model:1" }]
|}
  @@ fun config ->
  let settings = settings config in
  check json "it answers Keepers" (position "own" "own.big-model-1")
    (order_of settings "main" |> member "answersNow");
  check
    (list string)
    "and does no job that is on, those MASC needs among them"
    (List.filter Standalone_lane.on_by_default Standalone_lane.all |> List.map Standalone_lane.to_id)
    (settings
     |> member "jobs"
     |> to_list
     |> List.filter (fun job -> member "lacks" job <> `Null)
     |> List.map (fun job -> job |> member "name" |> to_string)));
  with_jobs
    ~text:
      {|
[runtime]
default = "main"

[providers.coder]
display-name = "Coder"
protocol = "codex-app-server"
command = "/usr/bin/true"
account-home = "/nowhere/coder"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "codex", model = "gpt-6.2-sol" }]
|}
  @@ fun config ->
  let job = job_of (settings config) in
  check json "the order does a job" (position "coder" "coder.gpt-6.2-sol")
    (job "librarian_exact" |> member "answersNow");
  check json "and a review" (position "coder" "coder.gpt-6.2-sol")
    (job "verifier_exact" |> member "answersNow");
  check json "a job that needs a limit asks for it" (`String "OUTPUT_LIMIT")
    (job "librarian_memory" |> member "lacks");
  match Server_runtime_alerts.current ~config ~now:(Unix.gettimeofday ()) with
  | Ok alerts -> check int "and no account is said to need a person" 0 (List.length alerts)
  | Error Server_runtime_alerts.(Authorization_unreadable | Lane_registry_being_replaced) ->
    fail "the alerts could not be read"
;;

let test_the_jobs_of_masc_and_of_its_add_ons () =
  with_jobs
  @@ fun config ->
  let settings = settings config in
  check
    (list (pair string (pair (triple bool bool bool) int)))
    "whether MASC needs it, whether it is on, whether it follows the default order, how many steps \
     it has"
    [ "librarian_exact", ((false, false, false), 1)
    ; "hitl_auto_judge", ((true, true, false), 2)
    ; "board_attention_exact", ((true, true, false), 1)
    ; "verifier_exact", ((false, true, true), 1)
    ; "candle_appraiser", ((false, true, true), 1)
    ; "librarian_memory", ((false, true, false), 1)
    ; "workspace_memory_curator", ((false, true, true), 1)
    ; "workspace_memory_reader", ((false, false, true), 1)
    ; "quiz/grade", ((false, true, false), 2)
    ]
    (settings
     |> member "jobs"
     |> to_list
     |> List.map (fun job ->
       ( job |> member "name" |> to_string
       , ( ( job |> member "required" |> to_bool
           , job |> member "enabled" |> to_bool
           , job |> member "followsDefault" |> to_bool )
         , job |> member "steps" |> to_list |> List.length ) )));
  check json "one that follows is answered where the default order is" (position "first" first)
    (job_of settings "candle_appraiser" |> member "answersNow");
  check int "the longest answer a job takes" 4000
    (job_of settings "board_attention_exact" |> member "maxOutputTokens" |> to_int);
  check json "nobody answers one that is off" `Null
    (job_of settings "librarian_exact" |> member "answersNow");
  check json "which lacks nothing" `Null (job_of settings "librarian_exact" |> member "lacks");
  let grade = job_of settings "quiz/grade" in
  check bool "a step the catalog refuses says why" true
    (grade |> member "steps" |> index 0 |> member "refusal" <> `Null);
  check json "and the next one answers" (position ~step:1 "second" second)
    (member "answersNow" grade)
;;

(* The server has read the declaration of [quiz], whose package asks two models
   and says what one of them does. *)
let declare_quiz ?(enabled = true) (config : Workspace.config) =
  let base = config.base_path in
  let package = Filename.concat base "quiz-package" in
  let directory = Filename.concat base "quiz-declarations" in
  List.iter Fs_compat.mkdir_p [ package; directory ];
  List.iter
    (fun schema ->
       write (Filename.concat package schema)
         {|{"type":"object","properties":{},"additionalProperties":false}|})
    [ "grade.json"; "author.json" ];
  write (Filename.concat package "lane.toml")
    {|id = "quiz-package"
revision = "1"
title = "Quiz"
image = "quiz:1"
command = ["quiz"]
contributions = ["observe"]
[resources]
cpus = 0.5
memory_bytes = 134217728
pids = 16
max_reply_bytes = 4194304
[world]
exact_protocol = 1
[world.exact_outputs.grade]
description = "Grades the answer"
schema = "grade.json"
[world.exact_outputs.author]
schema = "author.json"
|};
  write (Filename.concat directory "quiz.toml")
    (Printf.sprintf
       {|id = "quiz"
enabled = %b
run_id = "study"
manifest_path = "../quiz-package/lane.toml"
[binding]
sources = [{ source_id = "machine", kind = "msx_capture" }]
|}
       enabled);
  let snapshot =
    Lane_addon_config.load ~packages:(Filename.concat base "packages") ~workspace:base ~directory
  in
  check (list string) "the declaration loads" []
    (List.map (fun (issue : Lane_addon_config.issue) -> issue.message) snapshot.issues);
  (Lane_addon_instance.manager config).Lane_addon_instance.configuration_status
  <- Some
       { Lane_addon_instance.directory
       ; snapshot
       ; issues = []
       ; superseded = None
       ; cleanup_failed = []
       }
;;

let test_an_add_on_says_what_its_job_does () =
  with_jobs
  @@ fun config ->
  let says name = job_of (settings config) name |> member "description" in
  check json "nothing before its declaration is read" `Null (says "quiz/grade");
  declare_quiz config;
  check json "the words of the package" (`String "Grades the answer") (says "quiz/grade");
  check json "a job of MASC is left to the screens" `Null (says "verifier_exact")
;;

let test_an_add_on_asks_for_a_model () =
  with_jobs
  @@ fun config ->
  let of_quiz () =
    settings config
    |> member "jobs"
    |> to_list
    |> List.map (fun job -> job |> member "name" |> to_string)
    |> List.filter (String.starts_with ~prefix:"quiz/")
  in
  declare_quiz ~enabled:false config;
  check (list string) "one that is off asks for none" [ "quiz/grade" ] (of_quiz ());
  declare_quiz config;
  check (list string) "each of its jobs is there once, with a table or without"
    [ "quiz/grade"; "quiz/author" ]
    (of_quiz ());
  let author = job_of (settings config) "quiz/author" in
  check json "the one without a table says so" (`String "TABLE") (member "lacks" author);
  check json "and the default order does not do it" (`Bool false) (member "followsDefault" author)
;;

let test_the_media_seats () =
  let seats ?(is_spent = false) reader =
    with_settings
      ~text:(Printf.sprintf "%s\n[runtime.media]\nvision_reader = %s\n" settings_text reader)
    @@ fun ~config ~config_path:_ ->
    if is_spent then spend ~resets_at:(Unix.gettimeofday () +. 3600.) first;
    settings config
    |> member "media"
    |> to_list
    |> List.map (fun seat ->
      ( seat |> member "seat" |> to_string
      , match member "step" seat with
        | `Null -> None
        | step ->
          Some
            ( step |> member "calls" |> to_list
              |> List.map (fun call -> call |> member "runtimeId" |> to_string)
            , seat |> member "answersNow" |> to_option (fun at -> at |> member "runtimeId" |> to_string) ) ))
  in
  let seat = pair string (option (pair (list string) (option string))) in
  check (list seat) "nobody says that this model reads images, and MASC chooses for the other seat"
    [ "READS_IMAGES", Some ([ own ], None); "MAKES_IMAGES", None ]
    (seats {|{ service = "own", model = "big/model:1", temperature = 0.5 }|});
  let opus = {|{ service = "claude-code", model = "claude-opus-5-6", effort = "high" }|} in
  let calls = [ first; "resting.claude-opus-5-6-high" ] in
  check (list seat) "the first account that is on is called, and no other"
    [ "READS_IMAGES", Some (calls, Some first); "MAKES_IMAGES", None ]
    (seats opus);
  check (list seat) "nor while that one rests"
    [ "READS_IMAGES", Some (calls, None); "MAKES_IMAGES", None ]
    (seats ~is_spent:true opus)
;;

let test_what_reads_images_when_nobody_chose () =
  let picked ?text spent =
    with_settings ?text
    @@ fun ~config ~config_path:_ ->
    List.iter (spend ~resets_at:(Unix.gettimeofday () +. 3600.)) spent;
    settings config
    |> member "media"
    |> to_list
    |> List.map (fun seat -> member "picked" seat)
  in
  let opus account =
    `Assoc
      [ "model", `String "claude-opus-5-6"; "effort", `String "high"; "account", `String account ]
  in
  check (list json) "the first account whose model reads them" [ opus "first"; `Null ] (picked []);
  check (list json) "the next one while that rests" [ opus "second"; `Null ] (picked [ first ]);
  check (list json) "nobody while all of them rest" [ `Null; `Null ] (picked [ first; second ]);
  check (list json) "and nothing is said of a seat that has a model" [ `Null; `Null ]
    (picked
       ~text:
         (settings_text
          ^ "\n[runtime.media]\nvision_reader = { service = \"claude-code\", model = \"claude-opus-5-6\", effort = \"high\" }\n")
       [])
;;

let test_what_makes_images_while_the_chosen_model_is_away () =
  let account name =
    Printf.sprintf
      {|
[providers.%s]
protocol = "openai-compatible-http"
endpoint = "https://%s.example.com/v1"

[runtime.orders.%s]
steps = [{ service = %S, model = "gpt-image-2" }]

[runtime.services.%s.models.gpt-image-2]
max-context = 32000
tools-support = false

[runtime.services.%s.models.gpt-image-2.capabilities]
supports-image-output = true
|}
      name name name name name name
  in
  let picked ?(chosen = "") accounts resting =
    with_settings
      ~text:(String.concat "" ((settings_text :: List.map account accounts) @ [ chosen ]))
    @@ fun ~config ~config_path:_ ->
    List.iter
      (fun name ->
         spend ~resets_at:(Unix.gettimeofday () +. 3600.) (name ^ ".gpt-image-2"))
      resting;
    settings config
    |> member "media"
    |> to_list
    |> List.find (fun seat -> member "seat" seat = `String "MAKES_IMAGES")
    |> member "picked"
  in
  let by name =
    `Assoc [ "model", `String "gpt-image-2"; "effort", `Null; "account", `String name ]
  in
  let choose service =
    Printf.sprintf
      "\n[runtime.media]\nimage_generator = { service = %S, model = \"gpt-image-2\" }\n"
      service
  in
  let chosen = choose "brush" in
  check json "the first that makes them, when nobody chose one" (by "brush")
    (picked [ "brush"; "pen" ] []);
  check json "nothing while the chosen one answers" `Null (picked ~chosen [ "brush"; "pen" ] []);
  check json "another while that one rests" (by "pen")
    (picked ~chosen [ "brush"; "pen" ] [ "brush" ]);
  check json "and nobody when there is no other" `Null (picked ~chosen [ "brush" ] [ "brush" ]);
  let acp =
    {|
[providers.muse]
protocol = "acp"
driver = "muse_code"
command = "/usr/bin/true"

[runtime.orders.muse]
steps = [{ service = "muse_code", model = "gpt-image-2" }]

[runtime.services.muse_code.models.gpt-image-2]
max-context = 200000

[runtime.services.muse_code.models.gpt-image-2.capabilities]
supports-image-output = true
|}
  in
  let chosen = acp ^ choose "muse_code" in
  check json "an ACP client answers for itself" `Null (picked ~chosen [ "pen" ] []);
  check json "and nobody after it, since its refusal ends the request" `Null
    (picked ~chosen [ "pen" ] [ "muse" ]);
  check json "though one that nobody chose stands in for another" (by "muse")
    (picked ~chosen:(acp ^ choose "brush") [ "brush" ] [ "brush" ])
;;

let revision text =
  Runtime_config_projection.config_source_revision_to_string (Runtime_config_projection.config_source_revision_of_text text)
;;

let test_a_file_changed_outside_says_so () =
  with_settings
  @@ fun ~config ~config_path ->
  let before = settings config in
  check string "the text the server runs" (revision settings_text) (before |> member "revision" |> to_string);
  check json "is the one on disk" `Null (member "changedRevision" before);
  let edited = settings_text ^ "# written by hand\n" in
  write config_path edited;
  let after = settings config in
  check string "the server goes on with what it loaded" (revision settings_text)
    (after |> member "revision" |> to_string);
  check json "and names the text it has not read" (`String (revision edited))
    (member "changedRevision" after);
  check json "while it runs the other one" (`Bool true) (member "running" after)
;;

(* The server refused its file and waits for another. *)
let with_a_server_that_waits f =
  with_settings
  @@ fun ~config ~config_path ->
  let started = Runtime_startup_state.get () in
  Fun.protect ~finally:(fun () -> Runtime_startup_state.set started)
  @@ fun () ->
  Runtime.enter_setup_required
    ~reason:(Runtime_startup_state.Config_invalid { detail = "what was wrong at boot" })
    ();
  f ~config ~config_path
;;

let test_a_server_that_waits_names_a_file_it_would_load () =
  with_a_server_that_waits
  @@ fun ~config ~config_path ->
  let shown text =
    write config_path text;
    settings config
  in
  let given settings =
    List.map
      (fun name ->
         let keeper = keeper_of settings name in
         List.map
           (fun field -> member field keeper)
           [ "order"; "followsDefault"; "next"; "nextAfter"; "skipped" ])
      [ "assigned"; "follower" ]
  in
  let nothing_to_follow =
    with_part ~text:(with_part {|default = "main"|} "") {|follower = "main"|} {|follower = ""|}
  in
  let refused = shown nothing_to_follow in
  check json "it runs nothing" (`Bool false) (member "running" refused);
  check json "a file it refuses stays open to the change that corrects it" `Null
    (member "changedRevision" refused);
  let refusal = refused |> member "refusal" |> to_string in
  check string "and says what is wrong with this text, not with the one it came up on"
    (match
       Runtime_config_commit.validate_config_text
         ~runtime_config_path:config_path
         ~called:"runtime.toml"
         nothing_to_follow
     with
     | Ok () -> fail "a Keeper has no order to follow"
     | Error why -> why)
    refusal;
  check bool "without where the file is" false
    (Astring.String.is_infix ~affix:(Filename.dirname config_path) refusal);
  check
    (list (list json))
    "the Keepers have what the file gives them, and one has nothing"
    [ [ `String "backup"; `Bool false; `Null; `List []; `List [] ]
    ; [ `Null; `Bool false; `Null; `List []; `List [] ]
    ]
    (given refused);
  let corrected = shown settings_text in
  check json "the corrected one is there to be read in" (`String (revision settings_text))
    (member "changedRevision" corrected);
  check json "and nothing is wrong with it" `Null (member "refusal" corrected);
  check json "but it does not run yet" (`Bool false) (member "running" corrected);
  check
    (list json)
    "the other one is on an order again, and nobody answers yet"
    [ `String "main"; `Bool false; `Null; `List []; `List [] ]
    (List.nth (given corrected) 1)
;;

let shipped_settings () =
  match Embedded_config.read Shipped_runtime_toml.file with
  | Some text -> text
  | None -> fail "this build has no settings to ship"
;;

(* These saves start what waits for a model, the jobs inside the server too. *)
let with_a_server_that_a_save_starts f =
  with_a_server_that_waits
  @@ fun ~config ~config_path ->
  Fun.protect
    ~finally:(fun () -> ignore (Runtime_exact_output_registry.unpublish () : (unit, _) result))
    (fun () -> f ~config ~config_path)
;;

let saved ~config_path save =
  let revision =
    Runtime_config_projection.config_source_revision_of_text
      (In_channel.with_open_bin config_path In_channel.input_all)
  in
  match save ~runtime_config_path:config_path ~expected_source_revision:revision with
  | Ok _ -> ()
  | Error (Runtime_models_commit.Models_refused refusals) ->
    failf "the save was refused: %s"
      (String.concat "; " (List.map Runtime_models_wire.refusal_text refusals))
  | Error (Models_edit_failed detail) -> failf "the save failed: %s" detail
  | Error (Models_source_conflict _) -> fail "the file on disk is another"
;;

let orders_of settings =
  settings |> member "orders" |> to_list
  |> List.map (fun order -> order |> member "name" |> to_string)
;;

(* What the server says of its file: whether it runs one, and what else there is
   to say of the file on disk. *)
let file_state settings =
  List.map (fun field -> member field settings) [ "running"; "changedRevision"; "refusal" ]
;;

(* A server of one's own names its models once it is connected, so its account
   is saved before there is an order. *)
let test_a_new_workspace_waits_for_its_first_model () =
  with_a_server_that_a_save_starts
  @@ fun ~config ~config_path ->
  write config_path (shipped_settings ());
  let nothing_wrong = [ `Bool false; `Null; `Null ] in
  let fresh = settings config in
  check (list json) "nothing runs, and nothing is wrong" nothing_wrong (file_state fresh);
  check (list json) "no service is connected yet" [] (fresh |> member "services" |> to_list);
  check (list string) "there is no order" [] (orders_of fresh);
  check json "and no default" `Null (member "defaultOrder" fresh);
  (* A limit alone does not make a job run. *)
  check (list json) "a job with a limit, and one without"
    [ `String "MODEL"; `String "MODEL" ]
    (List.map
       (fun name -> job_of fresh name |> member "lacks")
       [ "librarian_memory"; "librarian_exact" ]);
  let own_server config =
    Runtime_new_account.of_address
      config
      ~address:"http://127.0.0.1:9/v1"
      ~label:"Study PC"
      Unstated
    |> Result.map (fun account -> { Runtime_models_edit.account; call = None })
    |> Result.map_error (fun message -> [ Runtime_models_edit.Invalid { path = ""; message } ])
  in
  saved ~config_path (fun ~runtime_config_path ~expected_source_revision ->
    Runtime_models_commit.connect_accounts
      ~runtime_config_path
      ~expected_source_revision
      [ own_server ]
      []);
  let connected = settings config in
  check (list json) "an account alone starts nothing" nothing_wrong (file_state connected);
  let service =
    match connected |> member "services" |> to_list with
    | [ service ] ->
      check (list string) "only the account just connected belongs to the service"
        [ "Study PC" ]
        (service |> member "accounts" |> to_list
         |> List.map (fun account -> account |> member "label" |> to_string));
      Runtime_service.of_name (service |> member "name" |> to_string)
    | services -> failf "expected one service, got %d" (List.length services)
  in
  saved ~config_path (fun ~runtime_config_path ~expected_source_revision ->
    Runtime_models_commit.edit_models
      ~runtime_config_path
      ~expected_source_revision
      [ Runtime_models_edit.Describe_model
          { service
          ; model = "tiny"
          ; max_context = Some 32768
          ; tools_support = Some true
          ; efforts = None
          ; images_support = None
          }
      ; Set_order
          { id = "main"
          ; steps =
              [ { service
                ; model = "tiny"
                ; effort = None
                ; thinking = None
                ; accounts = None
                ; request = []
                }
              ]
          ; max_context = None
          }
      ; Set_default "main"
      ]);
  let started = settings config in
  check (list json) "the first order starts it" [ `Bool true; `Null; `Null ] (file_state started);
  check json "and every Keeper goes by it" (`String "main") (member "defaultOrder" started)
;;

(* A person wrote the name of the order wrong. The screen opens on the file all
   the same, and one save on it is enough. *)
let test_one_save_repairs_a_default_that_is_no_order () =
  with_a_server_that_a_save_starts
  @@ fun ~config ~config_path ->
  write config_path
    (with_part
       ~text:(Masc_test_deps.with_a_model (shipped_settings ()))
       {|default = "main"|}
       {|default = "mian"|});
  let refused = settings config in
  check (list string) "the orders there are" [ "main" ] (orders_of refused);
  check string "the default is what is wrong"
    {|runtime.toml: [runtime].default: no order is called "mian"; the orders are main|}
    (refused |> member "refusal" |> to_string);
  saved ~config_path (fun ~runtime_config_path ~expected_source_revision ->
    Runtime_models_commit.edit_models
      ~runtime_config_path
      ~expected_source_revision
      [ Runtime_models_edit.Set_default "main" ]);
  let repaired = settings config in
  check (list json) "nothing is wrong any longer" [ `Bool true; `Null; `Null ] (file_state repaired);
  check json "every Keeper has an order" (`String "main") (member "defaultOrder" repaired)
;;

let test_only_the_operator_reads_it () =
  with_settings
  @@ fun ~config ~config_path:_ ->
  let worker =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    ; narrowing = Auth.Unnarrowed
    }
  in
  check
    (list string)
    "a worker is refused"
    [ "FORBIDDEN" ]
    (answer ~caller:worker config
     |> member "errors"
     |> to_list
     |> List.map (fun error -> error |> member "extensions" |> member "code" |> to_string))
;;

(* --- What can be connected --- *)

let connections_query =
  {|{ modelConnections {
      found { service label source keptLogin variable login sameLoginAs }
      services { service label billing by command installed misdirectedAccounts page connected
        takesAnother
        suggested { model effort } offers { model } }
    } }|}
;;

(* The folder a login of Claude Code leaves. *)
let sign_in folder ~person =
  Unix.mkdir folder 0o700;
  write
    (Filename.concat folder ".claude.json")
    (Printf.sprintf
       {|{"oauthAccount":{"emailAddress":"%s@example.com","accountUuid":"%s","organizationUuid":"team"}}|}
       person
       person)
;;

let program folder name =
  let path = Filename.concat folder name in
  write path "#!/bin/sh\n";
  Unix.chmod path 0o700
;;

(* The settings came from another computer, and this one has neither program. *)
let test_an_account_whose_program_is_not_here_answers_nobody () =
  let computer = temp_dir () in
  let text =
    {|[runtime]
default = "main"

[providers.claude-code]
protocol = "claude-code"
command = "claude"
max-concurrent = 2

[providers.codex]
protocol = "codex-app-server"
command = "codex"
max-concurrent = 2

[runtime.orders.main]
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
  { service = "codex", model = "gpt-6.2-sol", effort = "medium" },
]

[runtime.assignments]
planner = "main"
|}
  in
  let set = Masc_test_deps.with_process_env in
  set "PATH" (Some computer)
  @@ fun () ->
  set "HOME" (Some computer)
  @@ fun () ->
  set "CODEX_INSTALL_DIR" None
  @@ fun () ->
  with_settings ~text
  @@ fun ~config ~config_path:_ ->
  let read_now () =
    let settings = settings config in
    let main = order_of settings "main" in
    let standings =
      main
      |> member "steps"
      |> to_list
      |> List.concat_map (fun step -> step |> member "calls" |> to_list)
      |> List.map (fun call -> call |> member "account" |> to_string, member "standing" call)
    in
    standings, member "answersNow" main, member "next" (keeper_of settings "planner")
  in
  let missing = parsed {|{"state":"BLOCKED_ACCOUNT","cause":"PROGRAM_MISSING","until":null}|} in
  let standings, answers_now, next = read_now () in
  check (list (pair string json)) "it says so of both"
    [ "claude-code", missing; "codex", missing ]
    standings;
  check json "nobody answers in the order" `Null answers_now;
  check json "nor a Keeper that is on it" `Null next;
  program computer "claude";
  let standings, answers_now, _ = read_now () in
  check (list (pair string json)) "one that is installed later is found by the next reading"
    [ "claude-code", parsed {|{"state":"UNVERIFIED","cause":null,"until":null}|}
    ; "codex", missing
    ]
    standings;
  check string "and answers" "claude-code" (answers_now |> member "account" |> to_string)
;;

(* A new account is called by the name of its client, whatever the accounts of
   the file say. *)
let test_a_client_that_only_its_account_finds_starts_no_new_account () =
  let computer = temp_dir () in
  List.iter (program computer) [ "my-codex"; "my-grok" ];
  let text =
    settings_text
    ^ Printf.sprintf
        {|
[providers.coder]
protocol = "codex-app-server"
command = %S
account-home = "/nowhere/coder"

[providers.grok]
protocol = "acp"
driver = "grok_build"
command = %S
|}
        (Filename.concat computer "my-codex")
        (Filename.concat computer "my-grok")
  in
  let set = Masc_test_deps.with_process_env in
  set "PATH" (Some computer)
  @@ fun () ->
  set "HOME" (Some computer)
  @@ fun () ->
  set "CODEX_INSTALL_DIR" None
  @@ fun () ->
  with_settings ~text
  @@ fun ~config ~config_path:_ ->
  let row service =
    read "modelConnections" (answer ~query:connections_query config)
    |> member "services"
    |> to_list
    |> List.find (fun row -> Yojson.Safe.equal (member "service" row) (`String service))
    |> fun row ->
    `List (List.map (Fun.flip member row) [ "installed"; "takesAnother"; "misdirectedAccounts" ])
  in
  check json "Codex would start no new account, though the one there is does start"
    (parsed "[false, true, []]") (row "codex");
  check json "Grok keeps one login, which starts" (parsed "[true, false, []]") (row "grok_build");
  program computer "codex";
  check json "Codex found by its name starts one" (parsed "[true, true, []]") (row "codex")
;;

let test_what_this_computer_has_can_be_connected () =
  let computer = temp_dir () in
  let folder name = Filename.concat computer name in
  let bin = folder "bin" in
  let apart = folder "apart" in
  List.iter (fun folder -> Unix.mkdir folder 0o700) [ bin; apart ];
  List.iter (program bin) [ "claude"; "muse" ];
  program apart "grok";
  sign_in (folder "declared") ~person:"ann";
  sign_in (folder "inherited") ~person:"ann";
  let text =
    with_part
      {|account-home = "/nowhere/first"|}
      (Printf.sprintf "account-home = %S" (folder "declared"))
    ^ {|
[providers.openrouter]
display-name = "OpenRouter"
protocol = "openai-compatible-http"
endpoint = "https://openrouter.ai/api/v1"

[providers.openrouter.credentials]
type = "env"
key = "OPENROUTER_API_KEY"

[providers.vibe]
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"
|}
    ^ Printf.sprintf
        {|
[providers.grok]
protocol = "acp"
driver = "grok_build"
command = %S

[providers.moved]
protocol = "claude-code"
command = %S
account-home = "/nowhere/moved"

[providers.moved-and-off]
protocol = "claude-code"
command = %S
account-home = "/nowhere/moved-and-off"
enabled = false
|}
        (Filename.concat apart "grok")
        (Filename.concat apart "claude")
        (Filename.concat apart "claude")
  in
  let set = Masc_test_deps.with_process_env in
  set "PATH" (Some (bin ^ ":" ^ Option.value (Sys.getenv_opt "PATH") ~default:""))
  @@ fun () ->
  set "HOME" (Some computer)
  @@ fun () ->
  set "CLAUDE_CONFIG_DIR" (Some (folder "inherited"))
  @@ fun () ->
  set "OPENROUTER_API_KEY" (Some "not-a-real-key-1")
  @@ fun () ->
  set "DEEPSEEK_API_KEY" (Some "not-a-real-key-2")
  @@ fun () ->
  set "ZAI_API_KEY" (Some "not-a-real-key-3")
  @@ fun () ->
  with_settings ~text
  @@ fun ~config ~config_path:_ ->
  let kept =
    List.fold_left
      (fun parent name ->
         Fs_compat.mkdir_p parent;
         Unix.mkdir (Filename.concat parent name) 0o700;
         Filename.concat parent name)
      (Common.masc_dir_from_base_path ~base_path:config.Workspace.base_path)
      [ Runtime_account_home_layout.clients_dir; "claude" ]
  in
  let older = Filename.concat kept "older-bob" in
  let newer = Filename.concat kept "bobs" in
  sign_in older ~person:"bob";
  sign_in newer ~person:"bob";
  Unix.utimes older 1. 1.;
  Unix.utimes newer 2. 2.;
  let read_now () = read "modelConnections" (answer ~query:connections_query config) in
  let connections = read_now () in
  let found ?(connections = connections) source =
    connections
    |> member "found"
    |> to_list
    |> List.filter (fun row -> String.equal (row |> member "source" |> to_string) source)
    |> List.map (fun row ->
      `List
        (List.map (Fun.flip member row) [ "service"; "keptLogin"; "variable"; "login"; "sameLoginAs" ]))
  in
  check (list json) "the login of a client, and the account that is the same person"
    [ parsed {|["claude-code", null, null, "ann@example.com", ["first"]]|} ]
    (found "OWN_LOGIN");
  check (list json) "a login made here that nothing uses"
    [ parsed {|["claude-code", "bobs", null, "bob@example.com", []]|} ]
    (found "KEPT_LOGIN");
  (* The client itself is signed in as the person of those folders now. *)
  sign_in (folder "bobs own") ~person:"bob";
  set "CLAUDE_CONFIG_DIR" (Some (folder "bobs own")) (fun () ->
    let connections = read_now () in
    check (list json) "the login of a client that no account has"
      [ parsed {|["claude-code", null, null, "bob@example.com", []]|} ]
      (found ~connections "OWN_LOGIN");
    check (list json) "is not offered a second time" [] (found ~connections "KEPT_LOGIN"));
  check (list json) "a key of the environment, once, unless an account has it"
    [ parsed {|["glm-coding", null, "ZAI_API_KEY", null, []]|}
    ; parsed {|["deepseek", null, "DEEPSEEK_API_KEY", null, []]|}
    ]
    (found "ENVIRONMENT");
  let services = connections |> member "services" |> to_list in
  let row service =
    match List.find_opt (fun row -> Yojson.Safe.equal (member "service" row) service) services with
    | Some row -> row
    | None -> failf "%s is not listed" (Yojson.Safe.to_string service)
  in
  (* Grok is found only by the command of its account. The client of the account
     that moved is there by its name, and nobody calls the one that is off. *)
  List.iter
    (fun (service, expected) ->
       let row = row service in
       check json (Yojson.Safe.to_string service) (parsed expected)
         (`Assoc
             (List.map
                (fun key -> key, member key row)
                [ "billing"
                ; "by"
                ; "command"
                ; "installed"
                ; "misdirectedAccounts"
                ; "connected"
                ; "takesAnother"
                ])))
    [ ( `String "claude-code"
      , {|{"billing":"SUBSCRIPTION","by":"LOGIN","command":null,"installed":true,"misdirectedAccounts":["moved"],"connected":6,"takesAnother":true}|} )
    ; ( `String "muse_code"
      , {|{"billing":"SUBSCRIPTION","by":"TERMINAL","command":"muse login","installed":true,"misdirectedAccounts":[],"connected":0,"takesAnother":true}|} )
    ; ( `String "kimi_code"
      , {|{"billing":"SUBSCRIPTION","by":"LOGIN","command":null,"installed":false,"misdirectedAccounts":[],"connected":0,"takesAnother":true}|} )
    ; ( `String "grok_build"
      , {|{"billing":"SUBSCRIPTION","by":"TERMINAL","command":"grok login","installed":true,"misdirectedAccounts":[],"connected":1,"takesAnother":false}|} )
    ; ( `String "mistral_vibe"
      , {|{"billing":"SUBSCRIPTION","by":"LOGIN","command":null,"installed":false,"misdirectedAccounts":["vibe"],"connected":1,"takesAnother":false}|} )
    ; ( `String "glm-coding"
      , {|{"billing":"SUBSCRIPTION","by":"KEY","command":null,"installed":null,"misdirectedAccounts":[],"connected":0,"takesAnother":true}|} )
    ; ( `String "openrouter"
      , {|{"billing":"API_KEY","by":"KEY","command":null,"installed":null,"misdirectedAccounts":[],"connected":1,"takesAnother":true}|} )
    ; ( `String "ollama"
      , {|{"billing":"LOCAL","by":"OPEN","command":null,"installed":null,"misdirectedAccounts":[],"connected":0,"takesAnother":true}|} )
    ; `Null, {|{"billing":"LOCAL","by":"ADDRESS","command":null,"installed":null,"misdirectedAccounts":[],"connected":1,"takesAnother":true}|}
    ];
  List.iter
    (fun row ->
       match member "suggested" row with
       | `Null -> ()
       | suggested ->
         let model = suggested |> member "model" |> to_string in
         check bool (model ^ " can be picked") true
           (row
            |> member "offers"
            |> to_list
            |> List.exists (fun offer -> String.equal (offer |> member "model" |> to_string) model)))
    services
;;

let graphql_pool_jobs () =
  let waits = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> waits |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.equal "Graphql_api.execute" (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
;;

(* The jobs the lanes declare are the server domain's to read. A query that runs
   on a worker asks that domain and waits, while the request's fiber waits for
   the worker. [generatedAt] is the time of the answer, so it is not asked for. *)
let test_the_settings_are_answered_on_a_worker () =
  with_settings_env
  @@ fun ~env ~config ~config_path:_ ->
  let query = with_part ~text:query "generatedAt revision" "revision" in
  let settings () = read "modelSettings" (answer ~query config) in
  let expected = settings () in
  let process = Eio_context.snapshot_state () in
  Fun.protect ~finally:(fun () -> Eio_context.restore_state process)
  @@ fun () ->
  Eio.Switch.run
  @@ fun sw ->
  Eio_context.set_switch sw;
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests
  @@ fun () ->
  let jobs = graphql_pool_jobs () in
  check json "a worker gives the same answer" expected (settings ());
  check int "in one job" 1 (graphql_pool_jobs () - jobs)
;;

let () =
  run
    "graphql_models"
    [ ( "modelSettings"
      , [ test_case
            "the settings are answered on a worker"
            `Quick
            test_the_settings_are_answered_on_a_worker
        ; test_case
            "a Keeper says whom it calls one after another"
            `Quick
            test_a_keeper_says_whom_it_calls_one_after_another
        ; test_case
            "a Keeper not turned on yet is listed"
            `Quick
            test_a_keeper_not_turned_on_yet_is_listed
        ; test_case
            "the account that cannot answer is passed over"
            `Quick
            test_the_account_that_cannot_answer_is_passed_over
        ; test_case
            "a Keeper goes on in the spare order"
            `Quick
            test_a_keeper_goes_on_in_the_spare_order
        ; test_case
            "an undated rest only puts an account last"
            `Quick
            test_an_undated_rest_only_puts_an_account_last
        ; test_case
            "an account that needs a person is not waited for"
            `Quick
            test_an_account_that_needs_a_person_is_not_waited_for
        ; test_case
            "an account nothing can call is passed over"
            `Quick
            test_an_account_nothing_can_call_is_passed_over
        ; test_case
            "an account whose program is not here answers nobody"
            `Quick
            test_an_account_whose_program_is_not_here_answers_nobody
        ; test_case
            "a failure is read as the Keeper reads it"
            `Quick
            test_a_failure_is_read_as_the_keeper_reads_it
        ; test_case
            "a failure puts the rest in order again"
            `Quick
            test_a_failure_puts_the_rest_in_order_again
        ; test_case
            "a refusal ends the favour of its own marks"
            `Quick
            test_a_refusal_ends_the_favour_of_its_own_marks
        ; test_case
            "the last answer names the model while the settings have it"
            `Quick
            test_the_last_answer_names_the_model_while_the_settings_have_it
        ; test_case
            "the patches that call an order"
            `Quick
            test_the_patches_that_call_an_order
        ; test_case
            "a spare with nobody new is not gone on into"
            `Quick
            test_a_spare_with_nobody_new_is_not_gone_on_into
        ; test_case
            "an order off the spare waits for its own"
            `Quick
            test_an_order_off_the_spare_waits_for_its_own
        ; test_case
            "a narrow spare is not gone on into"
            `Quick
            test_a_narrow_spare_is_not_gone_on_into
        ; test_case "ACP arguments identify a route" `Quick test_acp_route
        ; test_case "a model route follows the endpoint and path" `Quick test_the_route_of_an_account
        ; test_case
            "what the file says of accounts and models"
            `Quick
            test_what_the_file_says_of_accounts_and_models
        ; test_case
            "a limit is named only beside another one"
            `Quick
            test_a_limit_is_named_only_beside_another_one
        ; test_case
            "a limit masc knows needs no word of the provider"
            `Quick
            test_a_limit_masc_knows_needs_no_word_of_the_provider
        ; test_case
            "an account says how to sign in again"
            `Quick
            test_an_account_says_how_to_sign_in_again
        ; test_case
            "a step the server goes past says why"
            `Quick
            test_a_step_the_server_goes_past_says_why
        ; test_case "a job is answered where it calls" `Quick test_a_job_is_answered_where_it_calls
        ; test_case "a job nobody can do stops alone" `Quick test_a_job_nobody_can_do_stops_alone
        ; test_case
            "a job waits for the time a provider stated"
            `Quick
            test_a_job_waits_for_the_time_a_provider_stated
        ; test_case "a job nobody of the default order can do" `Quick
            test_a_job_nobody_of_the_default_order_can_do
        ; test_case
            "a review takes its accounts as listed"
            `Quick
            test_a_review_takes_its_accounts_as_listed
        ; test_case
            "the jobs of MASC and of its add-ons"
            `Quick
            test_the_jobs_of_masc_and_of_its_add_ons
        ; test_case "an add-on says what its job does" `Quick test_an_add_on_says_what_its_job_does
        ; test_case "an add-on asks for a model" `Quick test_an_add_on_asks_for_a_model
        ; test_case "the media seats" `Quick test_the_media_seats
        ; test_case
            "what reads images when nobody chose"
            `Quick
            test_what_reads_images_when_nobody_chose
        ; test_case
            "what makes images while the chosen model is away"
            `Quick
            test_what_makes_images_while_the_chosen_model_is_away
        ; test_case
            "a file changed outside says so"
            `Quick
            test_a_file_changed_outside_says_so
        ; test_case
            "a server that waits names a file it would load"
            `Quick
            test_a_server_that_waits_names_a_file_it_would_load
        ; test_case
            "a new workspace waits for its first model"
            `Quick
            test_a_new_workspace_waits_for_its_first_model
        ; test_case
            "one save repairs a default that is no order"
            `Quick
            test_one_save_repairs_a_default_that_is_no_order
        ; test_case "only the operator reads it" `Quick test_only_the_operator_reads_it
        ] )
    ; ( "modelConnections"
      , [ test_case
            "what this computer has can be connected"
            `Quick
            test_what_this_computer_has_can_be_connected
        ; test_case
            "a client that only its account finds starts no new account"
            `Quick
            test_a_client_that_only_its_account_finds_starts_no_new_account
        ] )
    ]
;;

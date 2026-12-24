(* The standing the Quotas now tab draws, read back from the runtime and the
   account view after the writes the dispatcher's callers make (RFC
   quotas-says-who-works-what-is-usable-and-when-limits-free, D4). The
   decision itself is proved in proofs/runtime_standing; this checks the
   stores reach it. *)

open Alcotest
open Masc
module Backpressure = Runtime_candidate_backpressure
module L = Runtime_standing_laws
module View = Runtime_resolved_view

(* A provider id no other suite in this binary uses, so the process-wide
   quota window and refusal table start empty for its scope. *)
let runtime_id = "standing_claude.sonnet"

(* A second runtime on the same account: an official client with no declared
   home shares the process's CLI home, so both land in one quota scope. *)
let sibling_id = "standing_claude.haiku"

(* A provider whose declared key is not in the environment. Loading leaves out
   an HTTP runtime whose capabilities the model catalogue cannot name, so the
   provider names the catalogue's row and a model that row has. *)
let keyed_id = "standing_keyed.claude-haiku-5-5"
let absent_key = "MASC_RUNTIME_STANDING_TEST_ABSENT_KEY"

let runtime_toml =
  "[providers.standing_claude]\n\
   display-name = \"Standing fixture\"\n\
   protocol = \"claude-code\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [providers.standing_keyed]\n\
   protocol = \"messages-http\"\n\
   endpoint = \"https://api.anthropic.com\"\n\
   catalog-provider = \"claude\"\n\
   \n\
   [providers.standing_keyed.credentials]\n\
   type = \"env\"\n\
   key = \"MASC_RUNTIME_STANDING_TEST_ABSENT_KEY\"\n\
   \n\
   [runtime]\n\
   default = \"main\"\n\
   \n\
   [runtime.orders.main]\n\
   steps = [{ service = \"claude-code\", model = \"sonnet\" }]\n\
   \n\
   [runtime.orders.haiku]\n\
   steps = [{ service = \"claude-code\", model = \"haiku\" }]\n\
   \n\
   [runtime.orders.catalogued_haiku]\n\
   steps = [{ service = \"claude\", model = \"claude-haiku-5-5\" }]\n\
   \n\
   [runtime.services.claude-code.models.sonnet]\n\
   max-context = 200000\n\
   \n\
   [runtime.services.claude-code.models.haiku]\n\
   max-context = 200000\n\
   \n\
   [runtime.services.claude.models.claude-haiku-5-5]\n\
   max-context = 200000\n\
   tools-support = false\n"

let with_temp_file ~suffix content f =
  let path = Filename.temp_file "runtime-standing-projection" suffix in
  Out_channel.with_open_bin path (fun oc -> output_string oc content);
  Fun.protect ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ()) (fun () -> f path)

(* Each case loads the catalogue again, so the runtime's observation cell is
   new; the window and the refusal table are cleared for its scope. *)
let with_runtime f =
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_temp_file ~suffix:".toml" runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "fixture runtime.toml should load: %s" msg
         | Ok () ->
           let runtime =
             match Runtime.get_runtime_by_id runtime_id with
             | Some runtime -> runtime
             | None -> fail "fixture runtime missing"
           in
           let scope = Runtime_instance.quota_scope_of_runtime runtime in
           Runtime_quota_window.reset_for_testing ();
           Runtime_credential_refusal.note_answered ~scope;
           f runtime scope))

let config () = Workspace.default_config (Filename.get_temp_dir_name ())

let row_of id (view : _ View.projection) =
  match List.find_opt (fun (row : View.runtime) -> row.runtime_id = id) view.runtimes with
  | Some row -> row
  | None -> failf "no row for %s" id

let row ?(id = runtime_id) ~now () = row_of id (View.load ~now ~config:(config ()))
let compared ~now = View.load_standings ~now ~config:(config ())

let runtime_of id =
  match Runtime.get_runtime_by_id id with
  | Some runtime -> runtime
  | None -> failf "fixture runtime %s missing" id

let account_standing ?(id = runtime_id) () =
  match
    List.find_opt
      (fun (account : Runtime_accounts_view.account) -> List.mem id account.runtime_ids)
      (Runtime_accounts_view.load ~now:(Unix.gettimeofday ())).accounts
  with
  | Some { standing = Some standing; _ } -> standing
  | Some { standing = None; _ } | None -> failf "no account standing for %s" id

let state_name : L.state -> string = function
  | Blocked_account -> "blocked_account"
  | Deferred -> "deferred"
  | Blocked -> "blocked"
  | Verified -> "verified"
  | Unverified -> "unverified"

let cause_name : L.cause -> string = function
  | Cause_rate -> "rate"
  | Cause_window -> "window"
  | Cause_payment -> "payment"
  | Cause_credential -> "credential"
  | Cause_provider -> "provider"
  | Cause_connection -> "connection"
  | Cause_request -> "request"
  | Cause_key_missing -> "key_missing"
  | Cause_program_missing -> "program_missing"

let owner_name : L.until_by -> string = function
  | By_provider -> "provider"
  | By_masc -> "masc"

let check_standing label ?cause ?until ?until_by state (standing : Runtime_standing.standing) =
  check string (label ^ ": state") state (state_name standing.st_state);
  check (option string) (label ^ ": cause") cause (Option.map cause_name standing.st_cause);
  check (option (float 0.)) (label ^ ": until") until (Option.map fst standing.st_until);
  check (option string) (label ^ ": until_by") until_by
    (Option.map (fun (_, owner) -> owner_name owner) standing.st_until)

let noted_rate_limit candidate =
  match Backpressure.candidate_backpressure ~now:0. ~candidate with
  | Some { rate_limit = Some (Backpressure.Unknown_scope_rate_limit { noted_at; retry_after }); _ } ->
    noted_at, retry_after
  | Some { rate_limit = None; _ } | None -> fail "the rate limit was not kept"

let test_captured_view_is_stable_across_an_answer () =
  with_runtime @@ fun runtime scope ->
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  Backpressure.note_rate_limit_at ~noted_at:10. ~candidate ~retry_after:(Some 5.);
  Backpressure.note_failed_attempt_at ~noted_at:11. ~candidate
    ~failure:Backpressure.Network_transient ~recorded_by:(Backpressure.keeper_recorder ~keeper_name:"beta");
  Runtime_credential_refusal.note_refused ~scope ~at:11. Runtime_credential_refusal.Credential_rejected;
  Runtime_quota_window.note_observed_exhausted_at ~scope ~now:11.
    ~source:Runtime_quota_window.Payment_refused;
  let view = View.load ~now:12. ~config:(config ()) in
  Runtime_candidate_standing.observe_at ~now:13. ~candidate:(Some candidate)
    ~quota_scope:(Some scope) (Runtime_candidate_standing.Answered { started_at = Some 12. });
  let original = row_of runtime_id view in
  check bool "default and listed row agree" true (view.default_runtime = Some original);
  check (option string) "recording Keeper" (Some "beta")
    (Option.map
       (fun (Backpressure.Failed_attempt { recorded_by; _ }) ->
          Backpressure.recorder_keeper_name recorded_by)
       original.failed_attempt);
  check bool "answer came later" true (Option.is_none original.last_answered);
  List.iter (fun (row : View.runtime) ->
    check (option (float 0.)) "scope refusal" (Some 11.) row.account_fact_noted_at;
    check bool "quota" true
      (match row.quota_rest with
       | Some { cause = Refused Payment_refused; _ } -> true
       | Some _ | None -> false))
    [ original; row_of sibling_id view ];
  let current = row ~now:13. () in
  check_standing "new read sees the answer" "verified" current.standing;
  check bool "nothing is left to block it" true
    (Option.is_none current.account_fact_noted_at && Option.is_none current.quota_rest
     && Option.is_none current.failed_attempt)

let test_unseen_runtime_is_unverified () =
  with_runtime @@ fun _ _ ->
  let row = row ~now:0. () in
  check_standing "unseen" "unverified" row.standing;
  check bool "no last answer" true (Option.is_none row.last_answered);
  check_standing "the account too" "unverified" (account_standing ())

let test_an_answer_verifies_and_is_kept () =
  with_runtime @@ fun runtime _ ->
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  Backpressure.note_candidate_success ~candidate ~started_at:10.;
  let answered = row ~now:0. () in
  check_standing "answered" "verified" answered.standing;
  (match answered.last_answered with
   | Some { started_at; at } ->
     check (option (float 0.)) "the attempt's start" (Some 10.) started_at;
     check bool "when it answered" true (at > 0.)
   | None -> fail "the answer was not kept");
  let before = compared ~now:0. in
  check_standing "the comparison carries the standing" "verified"
    (row_of runtime_id before).standing;
  Backpressure.note_candidate_success ~candidate ~started_at:20.;
  check bool "a second answer changes nothing a broadcast compares" true
    (before = compared ~now:0.);
  Backpressure.note_failed_attempt ~candidate ~failure:Backpressure.Network_transient
    ~recorded_by:(Backpressure.keeper_recorder ~keeper_name:"alpha");
  check bool "a failed attempt does" false (before = compared ~now:0.)

let test_a_failed_attempt_blocks () =
  with_runtime @@ fun runtime _ ->
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  Backpressure.note_candidate_success ~candidate ~started_at:0.;
  Backpressure.note_failed_attempt ~candidate ~failure:Backpressure.Network_transient
    ~recorded_by:(Backpressure.keeper_recorder ~keeper_name:"alpha");
  check_standing "connection failure" ~cause:"connection" "blocked" (row ~now:0. ()).standing;
  (* An answer whose start is unknown is kept, and leaves the mark. *)
  Runtime_candidate_standing.observe ~candidate:(Some candidate) ~quota_scope:None
    (Runtime_candidate_standing.Answered { started_at = None });
  let row = row ~now:0. () in
  check_standing "still blocked" ~cause:"connection" "blocked" row.standing;
  check bool "the unstarted answer is the last one" true
    (match row.last_answered with
     | Some { started_at = None; _ } -> true
     | Some { started_at = Some _; _ } | None -> false);
  check_standing "the account takes the blocked runtime" ~cause:"connection" "blocked"
    (account_standing ())

let test_a_stated_wait_defers_until_it_ends () =
  with_runtime @@ fun runtime _ ->
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  Backpressure.note_rate_limit ~candidate ~retry_after:(Some 60.);
  let noted_at, _ = noted_rate_limit candidate in
  let ends = noted_at +. 60. in
  check_standing "inside the wait" ~cause:"rate" ~until:ends ~until_by:"provider" "deferred"
    (row ~now:noted_at ()).standing;
  check_standing "after the wait" "unverified" (row ~now:ends ()).standing

(* The walk rests a path at least a second, but the cell drops a shorter
   stated wait at its end and the walk calls the runtime again then. *)
let test_a_wait_under_a_second_ends_with_the_providers_time () =
  with_runtime @@ fun runtime _ ->
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  Backpressure.note_rate_limit ~candidate ~retry_after:(Some 0.5);
  let noted_at, _ = noted_rate_limit candidate in
  let ends = noted_at +. 0.5 in
  check_standing "inside the wait" ~cause:"rate" ~until:ends ~until_by:"provider" "deferred"
    (row ~now:noted_at ()).standing;
  check_standing "at its end" "unverified" (row ~now:ends ()).standing

let test_a_later_floor_outlasts_the_provider_wait () =
  with_runtime @@ fun runtime _ ->
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  let floor = Keeper_turn_driver.rate_limit_rest_sec ~retry_after:None in
  let now = Unix.gettimeofday () in
  let hard = now +. floor /. 2. and release = now +. floor in
  Backpressure.note_rate_limit_at ~candidate ~noted_at:now ~retry_after:(Some (floor /. 2.));
  Backpressure.note_rate_limit_at ~candidate ~noted_at:now ~retry_after:None;
  let check_at now wake =
    check_standing "the local floor lasts longer" ~cause:"rate"
      ~until:release ~until_by:"masc" "deferred" (row ~now ()).standing;
    check (option (float 0.)) "the next end" (Some wake) (View.next_standing_change_at ~now)
  in
  check_at now hard;
  check_at hard release;
  check_standing "both elapsed" "unverified" (row ~now:release ()).standing

let test_a_wait_without_a_hint_defers_until_the_floor () =
  with_runtime @@ fun runtime _ ->
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  Backpressure.note_rate_limit ~candidate ~retry_after:None;
  let noted_at, _ = noted_rate_limit candidate in
  let ends = noted_at +. Keeper_turn_driver.rate_limit_rest_sec ~retry_after:None in
  check_standing "inside the floor" ~cause:"rate" ~until:ends ~until_by:"masc" "deferred"
    (row ~now:noted_at ()).standing;
  check (option (float 0.)) "the wake is the floor's end" (Some ends)
    (View.next_standing_change_at ~now:noted_at);
  check_standing "after the floor" "unverified" (row ~now:ends ()).standing

(* Times are read from the wall clock, as the account read takes them. *)
let test_an_undated_refusal_blocks_the_account () =
  with_runtime @@ fun _ scope ->
  let now = Unix.gettimeofday () in
  Runtime_quota_window.note_observed_exhausted_at ~now ~scope
    ~source:Runtime_quota_window.Payment_refused;
  let until =
    match Runtime_quota_window.rest ~scope ~now with
    | Some (Runtime_quota_window.Observed_until until) -> until
    | Some (Runtime_quota_window.Reset_stated _) | None -> fail "the observation should rest the scope"
  in
  check_standing "undated payment refusal" ~cause:"payment" ~until ~until_by:"masc"
    "blocked_account" (row ~now ()).standing;
  (* The account read takes the wall clock, which is before [until]. *)
  check_standing "the account" ~cause:"payment" ~until ~until_by:"masc" "blocked_account"
    (account_standing ());
  Runtime_quota_window.note_read_without_reset_at ~now ~scope;
  check_standing "a usage read finds it spent too" ~cause:"payment" ~until ~until_by:"masc"
    "blocked_account" (row ~now ()).standing;
  check_standing "after the cap" ~cause:"payment" "blocked_account" (row ~now:until ()).standing;
  Runtime_quota_window.note_succeeded_at ~scope ~answered_at:until;
  check_standing "after an answer" "unverified" (row ~now:until ()).standing

(* When an account last said what blocks it is evidence: a repeat moves what
   a read shows and nothing a broadcast compares. *)
let test_a_repeated_refusal_moves_only_its_date () =
  with_runtime @@ fun _ scope ->
  let now = Unix.gettimeofday () in
  let shown () = (row ~now:(now +. 3.) ()).account_fact_noted_at in
  let compared () = compared ~now:(now +. 3.) in
  let repeat label refuse =
    refuse (now +. 1.);
    let before = compared () in
    refuse (now +. 2.);
    check (option (float 0.)) (label ^ ": a read shows the later one") (Some (now +. 2.)) (shown ());
    check bool (label ^ ": the comparison stands still") true (before = compared ())
  in
  repeat "the smallest request" (fun at ->
    Runtime_credential_refusal.note_refused ~scope ~at
      Runtime_credential_refusal.Every_request_refused);
  (* The read's rest outlasts both refusals, so the rest does not move either. *)
  Runtime_quota_window.note_read_without_reset_at ~now ~scope;
  repeat "a payment refusal while a spent read rests the account" (fun at ->
    Runtime_quota_window.note_observed_exhausted_at ~now:at ~scope
      ~source:Runtime_quota_window.Payment_refused)

let test_a_dated_window_defers () =
  with_runtime @@ fun _ scope ->
  let now = Unix.gettimeofday () in
  let resets_at = now +. 500. in
  Runtime_quota_window.note_exhausted ~scope
    ~source:Runtime_quota_window.Provider_quota_refused ~resets_at;
  check_standing "inside the window" ~cause:"window" ~until:resets_at ~until_by:"provider"
    "deferred" (row ~now ()).standing

let test_a_credential_refusal_blocks_the_account () =
  with_runtime @@ fun _ scope ->
  Runtime_credential_refusal.note_refused ~scope ~at:5. Runtime_credential_refusal.Credential_rejected;
  check_standing "credential refused" ~cause:"credential" "blocked_account" (row ~now:10. ()).standing;
  Runtime_credential_refusal.note_answered ~scope;
  check_standing "answered since" "unverified" (row ~now:10. ()).standing

let test_the_account_takes_its_runtimes_in_order () =
  with_runtime @@ fun runtime _ ->
  let sibling = runtime_of sibling_id in
  let account_state () = state_name (account_standing ()).st_state in
  Backpressure.note_rate_limit ~candidate:sibling.Runtime_instance.candidate_backpressure
    ~retry_after:(Some 60.);
  check string "a deferred runtime and an unseen one" "deferred" (account_state ());
  Backpressure.note_failed_attempt ~candidate:runtime.Runtime_instance.candidate_backpressure
    ~failure:Backpressure.Provider_timeout
    ~recorded_by:(Backpressure.keeper_recorder ~keeper_name:"alpha");
  check string "blocked outranks deferred" "blocked" (account_state ());
  Backpressure.note_candidate_success ~candidate:sibling.Runtime_instance.candidate_backpressure
    ~started_at:(Unix.gettimeofday () +. 1.);
  check string "one verified runtime verifies the account" "verified" (account_state ())

(* A refusal without a reason may be the request's fault, so it blocks
   nothing; the smallest request refused the same way blocks the account
   with a refused request, not a credential or a payment it cannot name. *)
let test_only_a_refused_smallest_request_blocks_the_account () =
  with_runtime @@ fun _ scope ->
  let module Refusal = Runtime_credential_refusal in
  Refusal.note_refused ~scope ~at:5. Refusal.Refused_without_reason;
  check_standing "a refusal without a reason" "unverified" (row ~now:10. ()).standing;
  Refusal.note_refused ~scope ~at:6. Refusal.Every_request_refused;
  check_standing "the smallest request refused too" ~cause:"request" "blocked_account"
    (row ~now:10. ()).standing;
  check_standing "its account" ~cause:"request" "blocked_account" (account_standing ());
  Refusal.note_answered ~scope;
  check_standing "answered since" "unverified" (row ~now:10. ()).standing

let test_an_absent_key_blocks_the_runtime_and_its_account () =
  with_runtime @@ fun _ _ ->
  (match Sys.getenv_opt absent_key with
   | Some _ -> failf "%s must be unset for this case" absent_key
   | None -> ());
  check_standing "the runtime" ~cause:"key_missing" "blocked_account"
    (row ~id:keyed_id ~now:0. ()).standing;
  check_standing "its account" ~cause:"key_missing" "blocked_account"
    (account_standing ~id:keyed_id ())

let () =
  run "runtime_standing_projection"
    [ ( "standing"
      , [ test_case "a runtime nothing called is unverified" `Quick
            test_unseen_runtime_is_unverified
        ; test_case "a captured view stays consistent when a later answer clears the stores"
            `Quick test_captured_view_is_stable_across_an_answer
        ; test_case "an answer verifies and is kept" `Quick test_an_answer_verifies_and_is_kept
        ; test_case "a failed attempt blocks" `Quick test_a_failed_attempt_blocks
        ; test_case "a stated wait defers until it ends" `Quick
            test_a_stated_wait_defers_until_it_ends
        ; test_case "a wait under a second ends with the provider's time" `Quick
            test_a_wait_under_a_second_ends_with_the_providers_time
        ; test_case "a longer floor outlasts the provider's wait, and both ends are named" `Quick
            test_a_later_floor_outlasts_the_provider_wait
        ; test_case "a wait without a hint defers until the floor" `Quick
            test_a_wait_without_a_hint_defers_until_the_floor
        ; test_case "an undated refusal blocks the account" `Quick
            test_an_undated_refusal_blocks_the_account
        ; test_case "a repeated refusal moves only its date" `Quick
            test_a_repeated_refusal_moves_only_its_date
        ; test_case "a dated window defers" `Quick test_a_dated_window_defers
        ; test_case "a credential refusal blocks the account" `Quick
            test_a_credential_refusal_blocks_the_account
        ; test_case "the account takes its runtimes in order" `Quick
            test_the_account_takes_its_runtimes_in_order
        ; test_case "only a refused smallest request blocks the account" `Quick
            test_only_a_refused_smallest_request_blocks_the_account
        ; test_case "an absent key blocks the runtime and its account" `Quick
            test_an_absent_key_blocks_the_runtime_and_its_account
        ] )
    ]

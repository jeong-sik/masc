(* The standing the Quotas now tab draws, read back from
   GET /api/v1/runtime/resolved and GET /api/v1/runtime/accounts after the
   writes the dispatcher's callers make (RFC
   quotas-says-who-works-what-is-usable-and-when-limits-free, D4). The
   decision itself is proved in proofs/runtime_standing; this checks the
   stores reach it and the wire names. *)

open Alcotest
open Masc
module Backpressure = Runtime_candidate_backpressure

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

(* The server sends these documents as text; writing them out here fails on a
   value JSON cannot carry. *)
let as_sent json =
  ignore (Yojson.Safe.to_string json);
  json

let row ?(id = runtime_id) ~now () =
  let json =
    as_sent
      (Server_dashboard_runtime_resolved_json.build_at ~now
         ~generated_at_iso:"2026-12-09T00:00:00Z" ~config:(config ()))
  in
  Yojson.Safe.Util.(json |> member "runtimes" |> to_list)
  |> List.find (fun row -> Yojson.Safe.Util.(row |> member "id" |> to_string) = id)

let runtime_of id =
  match Runtime.get_runtime_by_id id with
  | Some runtime -> runtime
  | None -> failf "fixture runtime %s missing" id

let account_standing ?(id = runtime_id) () =
  let json =
    as_sent
      (Server_dashboard_runtime_resolved_json.build_accounts
         ~generated_at_iso:"2026-12-09T00:00:00Z")
  in
  let open Yojson.Safe.Util in
  json |> member "provider_usage_windows" |> to_list
  |> List.find (fun row ->
    row |> member "runtime_ids" |> to_list |> List.exists (fun listed -> to_string listed = id))
  |> member "standing"

let string_or_null json =
  match json with
  | `String value -> Some value
  | `Null -> None
  | other -> failf "expected a string or null, got %s" (Yojson.Safe.to_string other)

let check_standing label ?cause ?until ?until_by state json =
  let open Yojson.Safe.Util in
  let standing = member "standing" json in
  check string (label ^ ": state") state (standing |> member "state" |> to_string);
  check (option string) (label ^ ": cause") cause (string_or_null (member "cause" standing));
  check (option (float 0.)) (label ^ ": until") until (standing |> member "until" |> to_number_option);
  check (option string) (label ^ ": until_by") until_by (string_or_null (member "until_by" standing))

let noted_rate_limit candidate =
  match Backpressure.candidate_backpressure ~now:0. ~candidate with
  | Some { rate_limit = Some (Backpressure.Unknown_scope_rate_limit { noted_at; retry_after }); _ } ->
    noted_at, retry_after
  | Some { rate_limit = None; _ } | None -> fail "the rate limit was not kept"

let test_captured_view_is_stable_across_an_answer () =
  with_runtime @@ fun runtime scope ->
  let module Json = Server_dashboard_runtime_resolved_json in
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  let generated_at_iso = "2026-12-09T00:00:00Z" in
  Backpressure.note_rate_limit_at ~noted_at:10. ~candidate ~retry_after:(Some 5.);
  Backpressure.note_failed_attempt_at ~noted_at:11. ~candidate
    ~failure:Backpressure.Network_transient ~recorded_by:(Backpressure.keeper_recorder ~keeper_name:"beta");
  Runtime_credential_refusal.note_refused ~scope ~at:11. Runtime_credential_refusal.Credential_rejected;
  Runtime_quota_window.note_observed_exhausted_at ~scope ~now:11.
    ~source:Runtime_quota_window.Payment_refused;
  let view = Runtime_resolved_view.load ~now:12. ~config:(config ()) in
  Runtime_candidate_standing.observe_at ~now:13. ~candidate:(Some candidate)
    ~quota_scope:(Some scope) (Runtime_candidate_standing.Answered { started_at = Some 12. });
  let open Yojson.Safe.Util in
  let saved = Json.of_view ~generated_at_iso view |> as_sent in
  let original = member "default_runtime" saved in
  let listed id =
    saved |> member "runtimes" |> to_list
    |> List.find (fun row -> member "id" row = `String id)
  in
  check bool "default and listed row agree" true (Yojson.Safe.equal original (listed runtime_id));
  check (float 0.) "raw provider wait" 15. (member "rate_limit_resets_at" original |> to_number);
  check string "recording Keeper" "beta"
    (original |> member "failed_attempt" |> member "recorded_by" |> to_string);
  check bool "answer came later" true (member "last_success" original = `Null);
  List.iter (fun row ->
    check (float 0.) "scope refusal" 11. (member "account_fact_noted_at" row |> to_number);
    check string "quota" "payment_refused"
      (row |> member "quota_rest" |> member "cause" |> to_string))
    [ original; listed sibling_id ];
  let current = row ~now:13. () in
  check_standing "new read sees the answer" "verified" current;
  List.iter (fun field -> check bool field true (member field current = `Null))
    [ "account_fact_noted_at"; "quota_rest"; "rate_limit_resets_at"; "failed_attempt" ];
  check bool "no remaining rate limit" false (member "rate_limited" current |> to_bool);
  let comparison = Json.standing ~now:13. ~config:(config ()) in
  List.iter (fun key -> check bool key false (List.mem_assoc key (to_assoc comparison)))
    [ "provider_admission"; "exact_lanes" ]

let test_unseen_runtime_is_unverified () =
  with_runtime @@ fun _ _ ->
  let json = row ~now:0. () in
  check_standing "unseen" "unverified" json;
  check bool "no last success" true (Yojson.Safe.Util.member "last_success" json = `Null);
  check string "the account too" "unverified"
    Yojson.Safe.Util.(account_standing () |> member "state" |> to_string)

let test_an_answer_verifies_and_is_kept () =
  with_runtime @@ fun runtime _ ->
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  Backpressure.note_candidate_success ~candidate ~started_at:10.;
  let json = row ~now:0. () in
  check_standing "answered" "verified" json;
  let open Yojson.Safe.Util in
  let last = member "last_success" json in
  check (option (float 0.)) "the attempt's start" (Some 10.) (last |> member "started_at" |> to_number_option);
  check bool "when it answered" true (last |> member "at" |> to_number > 0.);
  let compared () = Server_dashboard_runtime_resolved_json.standing ~now:0. ~config:(config ()) in
  let before = compared () in
  check bool "the comparison leaves the answer's time out" true
    (before |> member "default_runtime" |> member "last_success" = `Null);
  check string "the comparison carries the standing" "verified"
    (before |> member "default_runtime" |> member "standing" |> member "state" |> to_string);
  Backpressure.note_candidate_success ~candidate ~started_at:20.;
  check bool "a second answer changes nothing a broadcast compares" true
    (Yojson.Safe.equal before (compared ()))

let test_a_failed_attempt_blocks () =
  with_runtime @@ fun runtime _ ->
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  Backpressure.note_candidate_success ~candidate ~started_at:0.;
  Backpressure.note_failed_attempt ~candidate ~failure:Backpressure.Network_transient
    ~recorded_by:(Backpressure.keeper_recorder ~keeper_name:"alpha");
  check_standing "connection failure" ~cause:"connection" "blocked" (row ~now:0. ());
  (* An answer whose start is unknown is kept, and leaves the mark. *)
  Runtime_candidate_standing.observe ~candidate:(Some candidate) ~quota_scope:None
    (Runtime_candidate_standing.Answered { started_at = None });
  let json = row ~now:0. () in
  check_standing "still blocked" ~cause:"connection" "blocked" json;
  check bool "the unstarted answer is the last success" true
    Yojson.Safe.Util.(json |> member "last_success" |> member "started_at" = `Null);
  check string "the account takes the blocked runtime" "blocked"
    Yojson.Safe.Util.(account_standing () |> member "state" |> to_string)

let test_a_stated_wait_defers_until_it_ends () =
  with_runtime @@ fun runtime _ ->
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  Backpressure.note_rate_limit ~candidate ~retry_after:(Some 60.);
  let noted_at, _ = noted_rate_limit candidate in
  let ends = noted_at +. 60. in
  check_standing "inside the wait" ~cause:"rate" ~until:ends ~until_by:"provider" "deferred"
    (row ~now:noted_at ());
  check_standing "after the wait" "unverified" (row ~now:ends ())

(* The walk rests a path at least a second, but the cell drops a shorter
   stated wait at its end and the walk calls the runtime again then. *)
let test_a_wait_under_a_second_ends_with_the_providers_time () =
  with_runtime @@ fun runtime _ ->
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  Backpressure.note_rate_limit ~candidate ~retry_after:(Some 0.5);
  let noted_at, _ = noted_rate_limit candidate in
  let ends = noted_at +. 0.5 in
  check_standing "inside the wait" ~cause:"rate" ~until:ends ~until_by:"provider" "deferred"
    (row ~now:noted_at ());
  check_standing "at its end" "unverified" (row ~now:ends ())

let test_a_later_floor_keeps_the_provider_expiry () =
  with_runtime @@ fun runtime _ ->
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  let floor = Keeper_turn_driver.rate_limit_rest_sec ~retry_after:None in
  let now = Unix.gettimeofday () in
  let hard = now +. floor /. 2. and release = now +. floor in
  Backpressure.note_rate_limit_at ~candidate ~noted_at:now ~retry_after:(Some (floor /. 2.));
  Backpressure.note_rate_limit_at ~candidate ~noted_at:now ~retry_after:None;
  let check_at now stated wake =
    let json = row ~now () in
    check_standing "the local floor lasts longer" ~cause:"rate"
      ~until:release ~until_by:"masc" "deferred" json;
    check (option (float 0.)) "raw provider expiry" stated
      Yojson.Safe.Util.(json |> member "rate_limit_resets_at" |> to_number_option);
    check (option (float 0.)) "next visible change" (Some wake)
      (Server_dashboard_runtime_resolved_json.next_standing_change_at ~now)
  in
  check_at now (Some hard) hard;
  check_at hard None release;
  check_standing "both elapsed" "unverified" (row ~now:release ())

let test_a_wait_without_a_hint_defers_until_the_floor () =
  with_runtime @@ fun runtime _ ->
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  Backpressure.note_rate_limit ~candidate ~retry_after:None;
  let noted_at, _ = noted_rate_limit candidate in
  let ends = noted_at +. Keeper_turn_driver.rate_limit_rest_sec ~retry_after:None in
  check_standing "inside the floor" ~cause:"rate" ~until:ends ~until_by:"masc" "deferred"
    (row ~now:noted_at ());
  check (option (float 0.)) "the wake is the floor's end" (Some ends)
    (Server_dashboard_runtime_resolved_json.next_standing_change_at ~now:noted_at);
  check_standing "after the floor" "unverified" (row ~now:ends ())

(* Times are read from the wall clock: other reads in the same document
   prune passed window entries at the wall clock. *)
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
    "blocked_account" (row ~now ());
  (* The account read takes the wall clock, which is before [until]. *)
  check_standing "the account" ~cause:"payment" ~until ~until_by:"masc" "blocked_account"
    (`Assoc [ "standing", account_standing () ]);
  Runtime_quota_window.note_read_without_reset_at ~now ~scope;
  check_standing "a usage read finds it spent too" ~cause:"payment" ~until ~until_by:"masc"
    "blocked_account" (row ~now ());
  check_standing "after the cap" ~cause:"payment" "blocked_account" (row ~now:until ());
  Runtime_quota_window.note_succeeded_at ~scope ~answered_at:until;
  check_standing "after an answer" "unverified" (row ~now:until ())

(* When an account last said what blocks it is evidence: a repeat moves what
   a read shows and nothing a broadcast compares. *)
let test_a_repeated_refusal_moves_only_its_date () =
  with_runtime @@ fun _ scope ->
  let now = Unix.gettimeofday () in
  let shown () =
    Yojson.Safe.Util.(row ~now:(now +. 3.) () |> member "account_fact_noted_at" |> to_number_option)
  in
  let compared () =
    Server_dashboard_runtime_resolved_json.standing ~now:(now +. 3.) ~config:(config ())
  in
  let repeat label refuse =
    refuse (now +. 1.);
    let before = compared () in
    refuse (now +. 2.);
    check (option (float 0.)) (label ^ ": a read shows the later one") (Some (now +. 2.)) (shown ());
    check bool (label ^ ": the comparison stands still") true
      (Yojson.Safe.equal before (compared ()))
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
    "deferred" (row ~now ())

let test_a_credential_refusal_blocks_the_account () =
  with_runtime @@ fun _ scope ->
  Runtime_credential_refusal.note_refused ~scope ~at:5. Runtime_credential_refusal.Credential_rejected;
  check_standing "credential refused" ~cause:"credential" "blocked_account" (row ~now:10. ());
  Runtime_credential_refusal.note_answered ~scope;
  check_standing "answered since" "unverified" (row ~now:10. ())

let test_the_account_takes_its_runtimes_in_order () =
  with_runtime @@ fun runtime _ ->
  let sibling = runtime_of sibling_id in
  let account_state () =
    Yojson.Safe.Util.(account_standing () |> member "state" |> to_string)
  in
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
  check_standing "a refusal without a reason" "unverified" (row ~now:10. ());
  Refusal.note_refused ~scope ~at:6. Refusal.Every_request_refused;
  check_standing "the smallest request refused too" ~cause:"request" "blocked_account"
    (row ~now:10. ());
  check_standing "its account" ~cause:"request" "blocked_account"
    (`Assoc [ "standing", account_standing () ]);
  Refusal.note_answered ~scope;
  check_standing "answered since" "unverified" (row ~now:10. ())

let test_an_absent_key_blocks_the_runtime_and_its_account () =
  with_runtime @@ fun _ _ ->
  (match Sys.getenv_opt absent_key with
   | Some _ -> failf "%s must be unset for this case" absent_key
   | None -> ());
  check_standing "the runtime" ~cause:"key_missing" "blocked_account"
    (row ~id:keyed_id ~now:0. ());
  check_standing "its account" ~cause:"key_missing" "blocked_account"
    (`Assoc [ "standing", account_standing ~id:keyed_id () ])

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
        ; test_case "a longer floor preserves the provider expiry and both wake times" `Quick
            test_a_later_floor_keeps_the_provider_expiry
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

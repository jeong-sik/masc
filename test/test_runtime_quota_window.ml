(* Pins Runtime_quota_window: account-scoped provider quota windows consumed
   as a lane-ordering preference. [now] is a parameter
   everywhere, so no time stubbing. *)

module Q = Runtime_quota_window

let reset () = Q.reset_for_testing ()

let provider_scope provider_id = Q.scope_of_credential ~provider_id None

(* scope mapping used by demote tests: "prov.model" ids, unknown for
   ids without a dot — mirrors candidates the driver cannot resolve. *)
let quota_scope_of candidate =
  match String.index_opt candidate '.' with
  | Some i -> Some (provider_scope (String.sub candidate 0 i))
  | None -> None

let test_expiry_preserves_the_stated_boundary () =
  List.iter (fun read ->
    List.iter (fun (noted, should_rest) ->
      reset ();
      let scope = provider_scope "shared" in
      let sibling = provider_scope "shared" in
      Q.note_read_spent_until ~scope ~resets_at:12.;
      if read then (
        Alcotest.(check bool) "expires at the reset" false (Q.is_exhausted ~scope ~now:12.);
        Alcotest.(check bool) "a backward read cannot reopen it" false
          (Q.is_exhausted ~scope ~now:11.));
      Q.note_observed_exhausted_at ~scope:sibling ~source:Q.Payment_refused ~now:noted;
      Alcotest.(check bool) "only refusals at the reset or later take effect"
        should_rest (Q.is_exhausted ~scope ~now:13.))
      [10., false; Float.pred 12., false; 12., true; Float.succ 12., true])
    [false; true];
  let scope = provider_scope "shared" in
  reset ();
  Q.note_observed_exhausted_at ~scope ~source:Q.Payment_refused ~now:10.;
  Alcotest.(check bool) "reset forgets the old boundary" true (Q.is_exhausted ~scope ~now:13.)
;;

let test_expired_usage_does_not_admit_a_delayed_refusal () =
  List.iter (fun read ->
    reset ();
    let scope = provider_scope "usage" in
    Q.note_read_without_reset ~scope;
    let until = match Q.rest ~scope ~now:0. with
      | Some (Q.Observed_until until) -> until
      | _ -> Alcotest.fail "expected a measured usage rest" in
    let noted = Float.pred until in
    if read then ignore (Q.answered_rest ~scope ~now:until);
    Q.note_observed_exhausted_at ~scope ~source:Q.Payment_refused ~now:noted;
    Alcotest.(check bool) "usage already accounted for the late refusal" false
      (Q.is_exhausted ~scope ~now:until);
    Q.note_observed_exhausted_at ~scope ~source:Q.Payment_refused ~now:until;
    Alcotest.(check bool) "a new refusal at the boundary starts a new rest" true
      (Q.is_exhausted ~scope ~now:until))
    [false; true]
;;

let test_retired_usage_obeys_answer_order () =
  List.iter (fun read ->
    List.iter (fun later ->
      reset ();
      let scope = provider_scope "late-usage" in
      Q.note_read_without_reset ~scope;
      let until = match Q.rest ~scope ~now:0. with
        | Some (Q.Observed_until until) -> until
        | _ -> Alcotest.fail "expected a usage answer" in
      if read then ignore (Q.spent ~scope ~now:until);
      let noted = Float.pred until in
      let answered_at = if later then Float.pred noted else 0. in
      Q.note_succeeded_at ~scope ~answered_at;
      Q.note_observed_exhausted_at ~scope ~source:Q.Payment_refused ~now:noted;
      Alcotest.(check bool) "only a newer success cleared the usage answer"
        later (Option.is_some (Q.observed_payment ~scope ~now:until)))
      [true; false])
    [true; false]
;;

let test_window_lifecycle () =
  reset ();
  let scope = provider_scope "claude_code" in
  Alcotest.(check (option (float 0.0)))
    "no window recorded"
    None
    (Q.active_until ~scope ~now:100.0);
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope ~resets_at:500.0;
  Alcotest.(check (option (float 0.0)))
    "active before reset"
    (Some 500.0)
    (Q.active_until ~scope ~now:499.9);
  Alcotest.(check (option (float 0.0)))
    "expired at reset"
    None
    (Q.active_until ~scope ~now:500.0);
  Alcotest.(check (option (float 0.0)))
    "expiry pruned the entry (no resurrection at an earlier now)"
    None
    (Q.active_until ~scope ~now:0.0)

let test_later_reset_extends_earlier_is_ignored () =
  reset ();
  let scope = provider_scope "codex_subscription" in
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope ~resets_at:500.0;
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope ~resets_at:900.0;
  Alcotest.(check (option (float 0.0)))
    "later reset extends"
    (Some 900.0)
    (Q.active_until ~scope ~now:100.0);
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope ~resets_at:600.0;
  Alcotest.(check (option (float 0.0)))
    "earlier reset cannot shorten"
    (Some 900.0)
    (Q.active_until ~scope ~now:100.0)

let test_delayed_observation_after_reset () =
  reset ();
  let scope = provider_scope "shared" in
  let sibling = provider_scope "shared" in
  let observe now =
    Q.note_observed_exhausted_at ~source:Q.Provider_quota_refused ~scope:sibling ~now
  in
  Q.note_read_spent_until ~scope ~resets_at:12.;
  Alcotest.(check bool) "the reset expires on read" false
    (Q.is_exhausted ~scope ~now:12.);
  observe 10.;
  Alcotest.(check bool) "the late refusal belongs to the expired window" false
    (Q.is_exhausted ~scope ~now:12.);
  observe 12.;
  Alcotest.(check bool) "a refusal at the reset starts a fresh observation" true
    (Q.is_exhausted ~scope ~now:12.)
;;

let candidates =
  [ "claude_code.sonnet"; "ollama.qwen"; "claude_code.opus"; "codex.spark" ]

(* An observation is a fact the provider gave no end time. Both metered
   providers this fleet reaches 429 without Retry-After (2026-09-06), so a
   table that only records stated windows stays empty while every lane
   re-dispatches into a spent account. *)
let test_an_observation_demotes_and_a_success_clears_it () =
  reset ();
  let scope = provider_scope "ollama_cloud" in
  let cap = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
  Alcotest.(check bool) "nothing recorded" false (Q.is_exhausted ~scope ~now:100.0);
  let before_the_note = Unix.gettimeofday () in
  Q.note_observed_exhausted ~source:Q.Provider_quota_refused ~scope;
  let after_the_note = Unix.gettimeofday () in
  Alcotest.(check bool) "an observation holds it back" true
    (Q.is_exhausted ~scope ~now:100.0);
  (* The provider claimed no time, so no reset answers when it ends. *)
  Alcotest.(check (option (float 0.0)))
    "an observation names no reset"
    None
    (Q.active_until ~scope ~now:100.0);
  (* MASC ends it at the fallback cap after it was noted
     (RFC-provider-path-rest §3.3, 2026-11-06). *)
  Alcotest.(check bool) "it rests until the cap after it was noted" true
    (match Q.rest ~scope ~now:100.0 with
     | Some (Q.Observed_until rests_until) ->
       Float.compare rests_until (before_the_note +. cap) >= 0
       && Float.compare rests_until (after_the_note +. cap) <= 0
     | Some (Q.Reset_stated _) | None -> false);
  Alcotest.(check bool) "after the cap it holds nothing back" false
    (Q.is_exhausted ~scope ~now:(after_the_note +. cap));
  Q.note_observed_exhausted ~source:Q.Provider_quota_refused ~scope;
  Q.note_succeeded ~scope;
  Alcotest.(check bool) "a call getting through clears it sooner" false
    (Q.is_exhausted ~scope ~now:100.0)
;;

(* The moment of an observation can be given, so a fixture that must sit on
   one side of a stated reset does not have to be dated against the wall
   clock. Same facts as [test_a_passed_window_gives_way_to_a_later_observation],
   read from an injected clock. *)
let test_an_injected_moment_dates_the_observation () =
  reset ();
  let scope = provider_scope "api_z_ai" in
  let observed_at = 1_000_000.0 in
  let cap = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope ~resets_at:(observed_at -. 10.0);
  Q.note_observed_exhausted_at ~source:Q.Provider_quota_refused ~now:observed_at ~scope;
  Alcotest.(check bool) "the observation rests the scope at the given moment" true
    (Q.is_exhausted ~scope ~now:observed_at);
  Alcotest.(check (option (float 0.0))) "and names no reset" None
    (Q.active_until ~scope ~now:observed_at);
  Alcotest.(check bool) "its rest ends at the given moment plus the cap" false
    (Q.is_exhausted ~scope ~now:(observed_at +. cap +. 1.0));
  (* A stated window still ahead of the given moment is not weakened. *)
  let ahead = observed_at +. 60.0 in
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope ~resets_at:ahead;
  Q.note_observed_exhausted_at ~source:Q.Provider_quota_refused ~now:observed_at ~scope;
  Alcotest.(check (option (float 0.0))) "a stated reset ahead of it still wins"
    (Some ahead)
    (Q.active_until ~scope ~now:observed_at)
;;

(* An observation compares a held reset with the wall clock, so a window it
   must keep ends after the wall clock: 2096-10-02. *)
let reset_after_the_wall_clock = 4_000_000_000.0

(* The provider's own answer outranks an observation in both directions, and a
   success inside a stated window does not make that window untrue. *)
let test_a_stated_window_outranks_an_observation () =
  reset ();
  let scope = provider_scope "api_z_ai" in
  let resets_at = reset_after_the_wall_clock in
  Q.note_observed_exhausted ~source:Q.Provider_quota_refused ~scope;
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope ~resets_at;
  Alcotest.(check (option (float 0.0)))
    "a stated reset replaces an observation"
    (Some resets_at)
    (Q.active_until ~scope ~now:100.0);
  Q.note_observed_exhausted ~source:Q.Provider_quota_refused ~scope;
  Alcotest.(check (option (float 0.0)))
    "an observation does not weaken a stated window"
    (Some resets_at)
    (Q.active_until ~scope ~now:100.0);
  Q.note_succeeded ~scope;
  Alcotest.(check (option (float 0.0)))
    "a success does not end a stated window"
    (Some resets_at)
    (Q.active_until ~scope ~now:100.0);
  Alcotest.(check bool) "and the stated window still expires on time" false
    (Q.is_exhausted ~scope ~now:(resets_at +. 0.1))
;;

(* A stated window that has passed but that no read has pruned yet names no
   rest. A refusal without a reset after it must still rest the scope: kept
   in its place, the passed window would be pruned on the next read and the
   refusal would leave nothing (a failed usage read then rests nothing). *)
let test_a_passed_window_gives_way_to_a_later_observation () =
  reset ();
  let scope = provider_scope "api_z_ai" in
  let now = Unix.gettimeofday () in
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope ~resets_at:(now -. 10.0);
  Q.note_observed_exhausted ~source:Q.Provider_quota_refused ~scope;
  Alcotest.(check bool) "the refusal rests the scope" true (Q.is_exhausted ~scope ~now);
  Alcotest.(check (option (float 0.0))) "and names no reset" None
    (Q.active_until ~scope ~now)
;;

(* Who named no reset decides whether a usage read can still add to the rest:
   a refusal leaves the question open, a read that found no reset answered
   it, and a later refusal does not reopen it. *)
let test_a_read_without_reset_answers_what_a_refusal_asks () =
  reset ();
  let scope = provider_scope "api_z_ai" in
  let answered () =
    match Q.answered_rest ~scope ~now:100.0 with
    | None -> "open"
    | Some Q.Stated_reset_ahead -> "stated reset ahead"
    | Some Q.Read_found_no_reset -> "read found no reset"
  in
  Q.note_observed_exhausted ~source:Q.Provider_quota_refused ~scope;
  Alcotest.(check string) "a refusal leaves the question open" "open" (answered ());
  Q.note_read_without_reset ~scope;
  Alcotest.(check string) "a read that found no reset answers it" "read found no reset"
    (answered ());
  Q.note_observed_exhausted ~source:Q.Provider_quota_refused ~scope;
  Alcotest.(check string) "a later refusal does not reopen it" "read found no reset"
    (answered ());
  Alcotest.(check bool) "the scope rests either way" true (Q.is_exhausted ~scope ~now:100.0);
  Q.note_succeeded ~scope;
  Alcotest.(check string) "a success clears the answer" "open" (answered ());
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope ~resets_at:500.0;
  Alcotest.(check string) "a stated reset still ahead is an answer" "stated reset ahead"
    (answered ());
  let read_scope = provider_scope "api_z_ai_read" in
  Q.note_read_without_reset ~scope:read_scope;
  Alcotest.(check bool) "a read's answer lasts only as long as its rest" true
    (Option.is_none
       (Q.answered_rest ~scope:read_scope
          ~now:
            (Unix.gettimeofday ()
             +. Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec ()
             +. 1.0)))
;;

(* The cap ends how long a scope is held back, not whether the account
   refused. Each case is read once every rest has ended, where a walk is back
   to its declared order and a view still has to say what the account left. *)
let test_what_an_account_left_unanswered_outlives_its_rest () =
  let scope = provider_scope "unanswered" in
  let cap = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
  let noted = 1_000. in
  let after_rest = noted +. cap +. 1. in
  let ended = after_rest +. cap +. 1. in
  let refuse at = Q.note_observed_exhausted_at ~scope ~source:Q.Payment_refused ~now:at in
  let refuse_quota at =
    Q.note_observed_exhausted_at ~scope ~source:Q.Provider_quota_refused ~now:at in
  let state_reset at = Q.note_exhausted ~scope ~source:Q.Provider_quota_refused ~resets_at:at in
  let read_spent at = Q.note_read_without_reset_at ~scope ~now:at in
  let read_room at = Q.note_read_room_left_at ~scope ~now:at in
  let answer at = Q.note_succeeded_at ~scope ~answered_at:at in
  let small_request at = Q.note_small_request_answered ~scope ~sent_at:at in
  let payment = "payment_refused" and usage = "usage_read" in
  List.iter
    (fun (label, steps, expected) ->
      reset ();
      steps ();
      let reading = Q.read ~scope ~now:ended in
      Alcotest.(check (list string)) label expected
        (List.map (fun (cause, (_ : float)) -> Q.cause_to_wire_name cause) reading.Q.unanswered);
      Alcotest.(check bool) (label ^ ": the rest is over") false
        (Option.is_some reading.Q.spent || Q.is_exhausted ~scope ~now:ended))
    [ "a refusal", (fun () -> refuse noted), [ payment ]
    ; "a spent usage read", (fun () -> read_spent noted), [ usage ]
    ; ( "a refusal under a spent read's rest"
      , (fun () -> read_spent noted; refuse (noted +. 1.))
      , [ payment; usage ] )
    ; ( "a refusal reported after the spent read that followed it"
      , (fun () -> read_spent (noted +. 1.); refuse noted)
      , [ payment; usage ] )
    ; ( "a refusal reported after a newer one"
      , (fun () -> refuse (noted +. 1.); refuse_quota noted)
      , [ payment ] )
    ; "an answer from before the refusal", (fun () -> refuse noted; answer (noted -. 1.)), [ payment ]
    ; "an answer", (fun () -> refuse noted; answer (noted +. 1.)), []
    ; ( "an answer from between a spent read and a refusal"
      , (fun () -> read_spent noted; refuse (noted +. 2.); answer (noted +. 1.))
      , [ payment ] )
    ; "a stated reset", (fun () -> refuse noted; state_reset (noted +. 1.)), []
    ; ( "a stated reset from before the spent read"
      , (fun () -> refuse noted; read_spent (noted +. 2.); state_reset (noted +. 1.))
      , [ usage ] )
    ; ( "a refusal inside a stated window"
      , (fun () -> state_reset (noted +. 2.); refuse (noted +. 1.))
      , [] )
    ; ( "a small request sent after the rest ended"
      , (fun () -> refuse noted; read_spent (noted +. 1.); small_request after_rest)
      , [] )
    ; ( "a refusal while the small request was on the wire"
      , (fun () -> refuse noted; refuse_quota (noted +. 2.); small_request (noted +. 1.))
      , [ "provider_quota_refused" ] )
    ; ( "a refusal reported after the small request that followed it"
      , (fun () -> small_request (noted +. 1.); refuse noted)
      , [] )
    ; "room after a spent read", (fun () -> read_spent noted; read_room (noted +. 1.)), []
    ; "room from before the spent read", (fun () -> read_spent noted; read_room (noted -. 1.)), [ usage ]
    ; "room after a refusal", (fun () -> refuse noted; read_room (noted +. 1.)), [ payment ]
    ; ( "room after a refusal a spent read explained"
      , (fun () -> refuse noted; read_spent (noted +. 1.); read_room (noted +. 2.))
      , [] )
    ; ( "a refusal reported after the room that followed it"
      , (fun () -> read_spent noted; read_room (noted +. 2.); refuse (noted +. 1.))
      , [] )
    ; ( "room found by the read a refusal prompted"
      , (fun () -> read_spent noted; refuse after_rest; read_room (after_rest +. 1.))
      , [ payment ] )
    ; ( "a refusal after room took a spent read back"
      , (fun () ->
          read_spent noted;
          read_room (noted +. 1.);
          Alcotest.(check bool) "room leaves the walk's rest alone" true
            (Q.is_exhausted ~scope ~now:(noted +. 1.));
          refuse (noted +. 2.))
      , [ payment ] )
    ]
;;

(* The safety line. Demotion is ordering, not admission: an observed scope is
   still attempted when it is all a lane has left, so a provider blip cannot
   take a lane out. *)
let test_an_observed_scope_is_demoted_not_excluded () =
  reset ();
  Q.note_observed_exhausted ~source:Q.Provider_quota_refused ~scope:(provider_scope "ollama_cloud");
  let candidates = [ "ollama_cloud.glm-5-3"; "deepseek.v4-flash" ] in
  Alcotest.(check (list string))
    "an observed candidate goes to the tail"
    [ "deepseek.v4-flash"; "ollama_cloud.glm-5-3" ]
    (Q.demote_order ~now:100.0 ~quota_scope_of candidates);
  Alcotest.(check (list string))
    "and is still there when it is all there is"
    [ "ollama_cloud.glm-5-3" ]
    (Q.demote_order ~now:100.0 ~quota_scope_of [ "ollama_cloud.glm-5-3" ])
;;

let test_demote_moves_exhausted_provider_to_tail () =
  reset ();
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope:(provider_scope "claude_code") ~resets_at:500.0;
  Alcotest.(check (list string))
    "exhausted provider's candidates keep order at the tail"
    [ "ollama.qwen"; "codex.spark"; "claude_code.sonnet"; "claude_code.opus" ]
    (Q.demote_order ~now:100.0 ~quota_scope_of candidates)

let test_demote_noop_paths () =
  reset ();
  Alcotest.(check (list string))
    "no windows: unchanged"
    candidates
    (Q.demote_order ~now:100.0 ~quota_scope_of candidates);
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope:(provider_scope "claude_code") ~resets_at:500.0;
  Alcotest.(check (list string))
    "window passed: unchanged"
    candidates
    (Q.demote_order ~now:501.0 ~quota_scope_of candidates);
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope:(provider_scope "unrelated_provider") ~resets_at:900.0;
  Alcotest.(check (list string))
    "window on a provider with no candidate: unchanged"
    candidates
    (Q.demote_order ~now:100.0 ~quota_scope_of candidates)

let test_unknown_provider_stays_in_place () =
  reset ();
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope:(provider_scope "claude_code") ~resets_at:500.0;
  Alcotest.(check (list string))
    "unresolvable id is not demoted"
    [ "no-dot-id"; "ollama.qwen"; "claude_code.sonnet" ]
    (Q.demote_order
       ~now:100.0
       ~quota_scope_of
       [ "no-dot-id"; "claude_code.sonnet"; "ollama.qwen" ]
     |> fun reordered ->
     (* stable partition keeps no-dot-id and ollama.qwen in declared order,
        claude_code.sonnet at the tail *)
     reordered)

let test_all_demoted_keeps_declared_order () =
  reset ();
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope:(provider_scope "claude_code") ~resets_at:500.0;
  Alcotest.(check (list string))
    "every candidate demoted: declared order preserved, still attemptable"
    [ "claude_code.sonnet"; "claude_code.opus" ]
    (Q.demote_order
       ~now:100.0
       ~quota_scope_of
       [ "claude_code.sonnet"; "claude_code.opus" ])

(* Quota is credential-account-owned: two provider rows sharing one
   credential share one scope, so exhausting either demotes both
   (PR #28202 review P2). *)
let test_shared_credential_scope_demotes_siblings () =
  reset ();
  let scope_of = function
    (* two rows, one account *)
    | "ollama_cloud.qwen" | "ollama_cloud_native.qwen" ->
      Some
        (Q.scope_of_credential
           ~provider_id:"ignored"
           (Some (Runtime_schema.Env "OLLAMA_CLOUD_API_KEY")))
    | "claude_code.sonnet" ->
      Some
        (Q.scope_of_credential
           ~provider_id:"ignored"
           (Some (Runtime_schema.Env "ANTHROPIC_KEY")))
    | _ -> None
  in
  Q.note_exhausted ~source:Q.Provider_quota_refused
    ~scope:
      (Q.scope_of_credential
         ~provider_id:"ollama_cloud"
         (Some (Runtime_schema.Env "OLLAMA_CLOUD_API_KEY")))
    ~resets_at:500.0;
  Alcotest.(check (list string))
    "both rows on the exhausted account move to the tail"
    [ "claude_code.sonnet"; "ollama_cloud.qwen"; "ollama_cloud_native.qwen" ]
    (Q.demote_order
       ~now:100.0
       ~quota_scope_of:scope_of
       [ "ollama_cloud.qwen"; "claude_code.sonnet"; "ollama_cloud_native.qwen" ])

let test_scope_kinds_do_not_collide () =
  reset ();
  let env_scope =
    Q.scope_of_credential
      ~provider_id:"ignored"
      (Some (Runtime_schema.Env "TOKEN"))
  in
  let provider_row_scope = provider_scope "env:TOKEN" in
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope:env_scope ~resets_at:500.0;
  Alcotest.(check (option (float 0.0)))
    "an env reference cannot collide with a provider row that resembles it"
    None
    (Q.active_until ~scope:provider_row_scope ~now:100.0)

(* Catalog rows state whether auth is required, not which account owns it.
   Two rows selecting the same declared credential share its quota scope. *)
let test_declared_credential_is_shared_scope () =
  let selected_scope provider_id =
    match Runtime_adapter.materialize_credentials ~provider_id
        ~credential:(Some (Runtime_schema.Env "ZAI_API_KEY")) with
    | Error detail -> Alcotest.fail detail
    | Ok selected -> Runtime_credential_selection.quota_scope selected.admission
  in
  let glm_scope = selected_scope "glm" in
  let image_scope = selected_scope "zai-image" in
  reset ();
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope:glm_scope ~resets_at:500.0;
  Alcotest.(check bool)
    "rows declaring the same credential env share a quota window"
    true
    (Option.is_some (Q.active_until ~scope:image_scope ~now:100.0))

(* The narrowest honest scope for an undeclared credential is the provider row
   itself ([scope_of_credential] answers [Provider_row provider_id] for [None]
   and for [Inline]), so two undeclared rows never share a window: the review
   P3 asks the window layer, not the adapter fallback, to pin that. *)
let test_undeclared_rows_have_separate_scopes () =
  let glm_scope = provider_scope "glm" in
  let image_scope = provider_scope "zai-image" in
  Alcotest.(check bool) "undeclared rows do not share a scope" false
    (Q.scope_equal glm_scope image_scope);
  reset ();
  Q.note_exhausted ~source:Q.Provider_quota_refused ~scope:glm_scope ~resets_at:500.0;
  Alcotest.(check bool) "exhausting glm does not demote zai-image" false
    (Q.is_exhausted ~scope:image_scope ~now:100.0);
  Alcotest.(check bool) "and glm's own window holds" true
    (Q.is_exhausted ~scope:glm_scope ~now:100.0)

let with_env_values bindings f =
  let previous =
    List.map (fun (key, _) -> key, Sys.getenv_opt key) bindings
  in
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun (key, value) ->
           Unix.putenv key (Option.value ~default:"" value))
        previous)
    (fun () ->
       List.iter (fun (key, value) -> Unix.putenv key value) bindings;
       f ())
;;

let test_selected_environment_alias_owns_scope () =
  with_env_values
    [ "OLLAMA_CLOUD_API_KEY", ""; "OLLAMA_API_KEY", "legacy-test-key" ]
    (fun () ->
       let selected_scope =
         match Runtime_adapter.materialize_credentials ~provider_id:"ollama_cloud"
             ~credential:(Some (Runtime_schema.Env "OLLAMA_CLOUD_API_KEY")) with
         | Error detail -> Alcotest.fail detail
         | Ok selected -> Runtime_credential_selection.quota_scope selected.admission
       in
       let legacy_scope =
         Q.scope_of_credential
           ~provider_id:"ollama_cloud"
           (Some (Runtime_schema.Env "OLLAMA_API_KEY"))
       in
       reset ();
       Q.note_exhausted ~source:Q.Provider_quota_refused ~scope:selected_scope ~resets_at:500.0;
       Alcotest.(check bool)
         "the environment alias that supplied the key shares the window"
         true
         (Option.is_some (Q.active_until ~scope:legacy_scope ~now:100.0)))

let test_official_client_without_home_has_no_shared_scope () =
  with_env_values
    [ "HOME", ""; "CLAUDE_CONFIG_DIR", ""; "CODEX_HOME", "" ]
    (fun () ->
       List.iter
         (fun (client, scope) ->
            match scope () with
            | exception Invalid_argument _ -> ()
            | _ -> Alcotest.fail (client ^ " created a quota scope without an account home"))
         [ "Claude Code", (fun () -> Q.scope_of_claude_code_home None)
         ; "Codex", (fun () -> Q.scope_of_codex_home None)
         ])

let test_explicit_claude_path_spelling_remains_login_identity () =
  let direct = "/tmp/masc-claude-account" in
  let alias = direct ^ "/." in
  (match Runtime_account_home.of_string alias with
   | Ok selected ->
     Alcotest.(check string) "configured home spelling is preserved" alias selected
   | Error reason -> Alcotest.fail reason);
  Alcotest.(check bool) "different Keychain path spellings stay distinct" false
    (Q.scope_equal (Q.scope_of_claude_code_home (Some direct))
       (Q.scope_of_claude_code_home (Some alias)))
;;

let test_public_scope_id_preserves_history_and_location () =
  let first = Q.scope_of_claude_code_home (Some "/fixture/first") in
  let same_location = Q.scope_of_claude_code_home (Some "/fixture/first") in
  let different_location = Q.scope_of_claude_code_home (Some "/fixture/second") in
  Alcotest.(check string) "existing history IDs stay byte-identical"
    (Digest.to_hex (Digest.string (Q.scope_to_string first))) (Q.scope_id first);
  Alcotest.(check string) "same credential location shares scope"
    (Q.scope_id first) (Q.scope_id same_location);
  Alcotest.(check bool) "different credential locations have distinct labels"
    false (String.equal (Q.scope_id first) (Q.scope_id different_location));
  let secret_before = Q.scope_of_credential ~provider_id:"inline" (Some (Runtime_schema.Inline "before")) in
  let secret_after = Q.scope_of_credential ~provider_id:"inline" (Some (Runtime_schema.Inline "after")) in
  Alcotest.(check string) "secret rotation at same fallback row is not a new account identity"
    (Q.scope_id secret_before) (Q.scope_id secret_after)


let () =
  Alcotest.run
    "runtime_quota_window"
    [ ( "window"
      , [ Alcotest.test_case "lifecycle" `Quick test_window_lifecycle
        ; Alcotest.test_case
            "pruning does not change the reset boundary"
            `Quick test_expiry_preserves_the_stated_boundary
        ; Alcotest.test_case
            "pruning does not unset a usage read"
            `Quick test_expired_usage_does_not_admit_a_delayed_refusal
        ; Alcotest.test_case
            "an answer can still clear expired usage evidence"
            `Quick test_retired_usage_obeys_answer_order
        ; Alcotest.test_case
            "later reset extends, earlier ignored"
            `Quick
            test_later_reset_extends_earlier_is_ignored
        ; Alcotest.test_case "a delayed observation after a reset" `Quick
            test_delayed_observation_after_reset
        ; Alcotest.test_case "what an account left unanswered outlives its rest" `Quick
            test_what_an_account_left_unanswered_outlives_its_rest
        ] )
    ; ( "demote"
      , [ Alcotest.test_case
            "exhausted provider to tail"
            `Quick
            test_demote_moves_exhausted_provider_to_tail
        ; Alcotest.test_case "no-op paths" `Quick test_demote_noop_paths
        ; Alcotest.test_case
            "unknown provider stays"
            `Quick
            test_unknown_provider_stays_in_place
        ; Alcotest.test_case
            "all demoted keeps order"
            `Quick
            test_all_demoted_keeps_declared_order
        ; Alcotest.test_case
            "shared credential demotes siblings"
            `Quick
            test_shared_credential_scope_demotes_siblings
        ; Alcotest.test_case
            "an observation demotes and a success clears it"
            `Quick
            test_an_observation_demotes_and_a_success_clears_it
        ; Alcotest.test_case
            "a stated window outranks an observation"
            `Quick
            test_a_stated_window_outranks_an_observation
        ; Alcotest.test_case
            "a passed window gives way to a later observation"
            `Quick
            test_a_passed_window_gives_way_to_a_later_observation
        ; Alcotest.test_case
            "an injected moment dates the observation"
            `Quick
            test_an_injected_moment_dates_the_observation
        ; Alcotest.test_case
            "a read without reset answers what a refusal asks"
            `Quick
            test_a_read_without_reset_answers_what_a_refusal_asks
        ; Alcotest.test_case
            "an observed scope is demoted, not excluded"
            `Quick
            test_an_observed_scope_is_demoted_not_excluded
        ] )
    ; ( "scope"
      , [ Alcotest.test_case "public scope IDs preserve history and credential location" `Quick
            test_public_scope_id_preserves_history_and_location
        ; Alcotest.test_case
            "scope kinds do not collide"
            `Quick
            test_scope_kinds_do_not_collide
        ; Alcotest.test_case
            "declared credential shares scope"
            `Quick
            test_declared_credential_is_shared_scope
        ; Alcotest.test_case
            "undeclared rows have separate scopes"
            `Quick
            test_undeclared_rows_have_separate_scopes
        ; Alcotest.test_case
            "selected environment alias owns scope"
            `Quick
            test_selected_environment_alias_owns_scope
        ; Alcotest.test_case
            "official client without home has no shared scope"
            `Quick
            test_official_client_without_home_has_no_shared_scope
        ; Alcotest.test_case
            "explicit Claude home path spelling remains account identity"
            `Quick
            test_explicit_claude_path_spelling_remains_login_identity
        ] )
    ]

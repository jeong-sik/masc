(* Pins Runtime_quota_window: account-scoped provider quota windows consumed
   as a lane-ordering preference. [now] is a parameter
   everywhere, so no time stubbing. *)

module Q = Runtime_quota_window

let reset () = Q.reset_for_testing ()

let provider_scope provider_id = Q.scope_of_credential ~provider_id None

let test_expiry_preserves_the_stated_boundary () =
  List.iter (fun read ->
    List.iter (fun (noted, should_rest) ->
      reset ();
      let scope = provider_scope "shared" in
      let sibling = provider_scope "shared" in
      Q.note_read_spent_until ~scope ~resets_at:12.;
      if read then (
        Alcotest.(check bool) "expires at the reset" false (Q.is_exhausted ~scope ~now:12.);
        Alcotest.(check bool) "asking about the reset does not end it before" true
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
    "and asking about the reset leaves the time before it"
    (Some 500.0)
    (Q.active_until ~scope ~now:499.9)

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

(* A provider can open a window before the reset it stated. Only what is newer
   than the last time the account was said to be spent ends the rest, and only
   what answers the same question: room in the usage windows says nothing of a
   payment. Each case reads the account right after its steps. *)
let test_what_ends_a_stated_window_early () =
  let scope = provider_scope "opens-early" in
  let noted = 1_000. and resets_at = 500_000. in
  let near = 5_000. and far = 600_000. in
  let after = noted +. 10. in
  let refused source ?(until = resets_at) at =
    Q.note_exhausted_at ~now:(noted +. at) ~scope ~source ~resets_at:until in
  let quota = refused Q.Provider_quota_refused and payment = refused Q.Payment_refused in
  let read_spent at = Q.note_read_spent_until_at ~now:(noted +. at) ~scope ~resets_at in
  let room asked = Q.note_read_room_left_at ~asked_at:(noted +. asked) ~scope in
  let answer sent =
    Q.note_answered_at ~started_at:(noted +. sent) ~answered_at:after ~scope in
  List.iter
    (fun (label, steps, rests_until) ->
      reset ();
      steps ();
      Alcotest.(check (option (float 0.))) label rests_until (Q.active_until ~scope ~now:after))
    [ "room after a spent read", (fun () -> read_spent 0.; room 6.), None
    ; "room after a refusal for the limit", (fun () -> quota 0.; room 6.), None
    ; "room from before the spent read", (fun () -> read_spent 0.; room (-1.)), Some resets_at
    ; "room after a payment refusal", (fun () -> payment 0.; room 6.), Some resets_at
    ; ( "room from before the account was refused once more"
      , (fun () -> quota 0.; quota 5.; room 4.)
      , Some resets_at )
    ; ( "room from before a refusal that stated a nearer reset"
      , (fun () -> quota 0.; quota ~until:near 5.; room 4.)
      , Some near )
    ; ( "an older refusal with a farther reset does not date the newer one back"
      , (fun () -> quota 5.; quota ~until:far 2.; room 4.)
      , Some resets_at )
    ; "a refusal from before the room that arrives late", (fun () -> quota 0.; room 6.; quota 3.), None
    ; ( "a spent read from before the room that arrives late"
      , (fun () -> read_spent 0.; room 6.; read_spent 3.)
      , None )
    ; "a refusal after the room", (fun () -> quota 0.; room 6.; quota 7.), Some resets_at
    ; ( "a payment refusal from before the room that arrives late"
      , (fun () -> quota 0.; room 6.; payment 3.)
      , Some resets_at )
    ; ( "room leaves a payment due sooner than the window reset"
      , (fun () -> read_spent 0.; payment ~until:near 3.; room 6.)
      , Some near )
    ; ( "room leaves a payment due later than the window reset"
      , (fun () -> payment ~until:far 0.; read_spent 3.; room 6.)
      , Some far )
    ; "an answer to a call sent later", (fun () -> quota 0.; answer 1.), None
    ; "an answer ends a payment refusal too", (fun () -> payment 0.; quota 2.; answer 3.), None
    ; "an answer to a call that was under way", (fun () -> quota 2.; answer 1.), Some resets_at
    ; ( "an answer without a start cannot clear a stated payment reset"
      , (fun () -> payment 0.; answer Float.infinity)
      , Some resets_at )
    ; ( "a later refusal survives an answer without a start"
      , (fun () ->
          Q.note_answered_at ~scope ~started_at:Float.infinity ~answered_at:noted;
          quota 5.)
      , Some resets_at )
    ; ( "a read without a request time cannot overrule a later refusal"
      , (fun () -> room Float.infinity; quota 5.)
      , Some resets_at )
    ; ( "a payment refusal from before the answered call that arrives late"
      , (fun () -> answer 5.; payment 3.)
      , None )
    ]
;;

let rec every_order = function
  | [] -> [ [] ]
  | events ->
    List.concat_map
      (fun ((name, _) as event) ->
         List.filter (fun (other, _) -> not (String.equal other name)) events
         |> every_order
         |> List.map (fun later -> event :: later))
      events
;;

(* Calls and usage reads overlap, so what they say can reach the store in any
   order. What happened decides the rest, not what was noted first. *)
let test_the_order_of_arrival_does_not_matter () =
  let scope = provider_scope "any-order" in
  let cap = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
  let far = 500_000. and near = 400_000. in
  let asked_at = 1_020. and answered_at = 1_022. in
  let stated ~resets_at now =
    ( Printf.sprintf "reset %.0f stated at %.0f" resets_at now
    , fun () ->
        Q.note_exhausted_at ~now ~scope ~source:Q.Provider_quota_refused ~resets_at ) in
  let refused source now =
    ( Printf.sprintf "refused without a reset at %.0f" now
    , fun () -> Q.note_observed_exhausted_at ~now ~scope ~source ) in
  let room = "room", fun () -> Q.note_read_room_left_at ~asked_at ~scope in
  let answer = "answer", fun () -> Q.note_answered_at ~started_at:asked_at ~answered_at ~scope in
  let check_orders title events expected =
    List.iter
      (fun events ->
         reset ();
         List.iter (fun (_, note) -> note ()) events;
         Alcotest.(check bool)
           (title ^ ": " ^ String.concat ", " (List.map fst events))
           true
           (Q.rest ~scope ~now:1_030. = expected))
      (every_order events)
  in
  let until at = Some (Q.Observed_until (at +. cap)) in
  List.iter
    (fun source ->
       let of_source at = [ stated ~resets_at:far 1_010.; refused source at ] in
       check_orders "refused before the read was sent" (room :: of_source 1_015.) (until 1_015.);
       check_orders "refused while the read was under way" (room :: of_source 1_025.)
         (until 1_025.);
       check_orders "refused before the answered call" (answer :: of_source 1_015.) None;
       check_orders "refused after the answered call" (answer :: of_source 1_025.) (until 1_025.))
    [ Q.Provider_quota_refused; Q.Payment_refused ];
  List.iter
    (fun evidence ->
       check_orders "a nearer reset stated after the evidence"
         [ stated ~resets_at:far 1_010.; evidence; stated ~resets_at:near 1_025. ]
         (Some (Q.Reset_stated near)))
    [ room; answer ]
;;

(* A window a read took back no longer explains what was refused under it. Once
   its own rest is over, a refusal for the quota says nothing more, but the
   account may still be out of credits. *)
let test_what_shows_after_an_early_opening () =
  let scope = provider_scope "opened" in
  let noted = 1_000. and resets_at = 500_000. in
  List.iter
    (fun (label, refusals, expected) ->
       reset ();
       Q.note_read_spent_until_at ~now:noted ~scope ~resets_at;
       List.iter
         (fun (source, now) -> Q.note_observed_exhausted_at ~now ~scope ~source)
         refusals;
       let opened = noted +. 86_400. in
       Alcotest.(check int) (label ^ ": the window explains it") 0
         (List.length (Q.read ~scope ~now:opened).Q.unanswered);
       Q.note_read_room_left_at ~asked_at:opened ~scope;
       let reading = Q.read ~scope ~now:opened in
       Alcotest.(check bool) (label ^ ": nothing rests the account") true
         (Option.is_none reading.Q.spent);
       Alcotest.(check bool) label true (reading.Q.unanswered = expected))
    [ "a refusal for the quota", [ Q.Provider_quota_refused, noted +. 1. ], []
    ; ( "a refusal for a payment"
      , [ Q.Payment_refused, noted +. 1. ]
      , [ Q.Refused Q.Payment_refused, noted +. 1. ] )
    ; ( "a refusal for the quota after one for a payment"
      , [ Q.Payment_refused, noted +. 1.; Q.Provider_quota_refused, noted +. 2. ]
      , [ Q.Refused Q.Payment_refused, noted +. 1. ] )
    ]
;;

(* A stated window that has passed names no rest. A refusal without a reset
   after it must still rest the scope: were the passed window kept in its
   place, the refusal would leave nothing (a failed usage read then rests
   nothing). *)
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
  let read_room at = Q.note_read_room_left_at ~scope ~asked_at:at in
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
    ; ( "an untimed usage read leaves the earlier spent reading unanswered"
      , (fun () -> read_spent noted; read_room Float.infinity)
      , [ usage ] )
    ; ( "an answer without a start still settles an undated refusal"
      , (fun () ->
          refuse noted;
          Q.note_answered_at ~scope ~started_at:Float.infinity ~answered_at:after_rest)
      , [] )
    ; ( "a refusal under a spent read's rest"
      , (fun () -> read_spent noted; refuse (noted +. 1.))
      , [ payment; usage ] )
    ; ( "a refusal reported after the spent read that followed it"
      , (fun () -> read_spent (noted +. 1.); refuse noted)
      , [ payment; usage ] )
    ; ( "a refusal for the quota after one for a payment"
      , (fun () -> refuse noted; refuse_quota (noted +. 1.))
      , [ payment; "provider_quota_refused" ] )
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
          refuse (noted +. 2.))
      , [ payment ] )
    ]
;;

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
    let selected =
      Runtime_adapter.materialize_credentials ~provider_id
        ~credential:(Some (Runtime_schema.Env "ZAI_API_KEY"))
    in
    Runtime_credential_selection.quota_scope selected.admission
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
         let selected =
           Runtime_adapter.materialize_credentials ~provider_id:"ollama_cloud"
             ~credential:(Some (Runtime_schema.Env "OLLAMA_CLOUD_API_KEY"))
         in
         Runtime_credential_selection.quota_scope selected.admission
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
            "a passed window still states its reset boundary"
            `Quick test_expiry_preserves_the_stated_boundary
        ; Alcotest.test_case
            "a passed window is still known as a usage read"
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
            "an observation demotes and a success clears it"
            `Quick
            test_an_observation_demotes_and_a_success_clears_it
        ; Alcotest.test_case
            "a stated window outranks an observation"
            `Quick
            test_a_stated_window_outranks_an_observation
        ; Alcotest.test_case "what ends a stated window early" `Quick
            test_what_ends_a_stated_window_early
        ; Alcotest.test_case "the order of arrival does not matter" `Quick
            test_the_order_of_arrival_does_not_matter
        ; Alcotest.test_case "what shows after an early opening" `Quick
            test_what_shows_after_an_early_opening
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

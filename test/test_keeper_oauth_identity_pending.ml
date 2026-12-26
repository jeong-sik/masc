open Test_keeper_oauth_identity_fixture

(* ── the exchanges waiting for a browser ─────────────────────────────── *)

(* The four writes of a login that one Keeper keeps for itself. *)
let publish_its_own table ~state ~write =
  match
    Keeper_oauth_pending.publish_login table ~state ~decide:(fun () ->
      Ok (Keeper_oauth_pending.Its_own_login write))
  with
  | Keeper_oauth_pending.Published (attachment, (_ : unit option)) ->
    Keeper_oauth_pending.Published attachment
  | Keeper_oauth_pending.Publication_superseded -> Keeper_oauth_pending.Publication_superseded
  | Keeper_oauth_pending.Publication_failed detail ->
    Keeper_oauth_pending.Publication_failed detail
;;

let in_flight_for ?(keeper="oauth-fixture") provider : Keeper_oauth_pending.in_flight =
  { pending = begin_for ~keeper provider
  ; discovered = discovered_atlassian ()
  ; client =
      Keeper_oauth_client_store.Registered
        { Keeper_oauth_client_store.Registered.client_id = "client-abc"
        ; client_secret = None
        ; secret_expires_at = None
        }
  ; token_auth_method = Keeper_oauth_provider.Public_client
  ; allow_missing_callback_iss = false
  ; others = []
  }

let admit_scope table provider =
  Keeper_oauth_pending.admit ~account:Keeper_oauth_account.default table ~keeper:"oauth-fixture"
    ~provider_id:provider.Keeper_oauth_provider.id

let admit_held table (held : Keeper_oauth_pending.in_flight) =
  Keeper_oauth_pending.admit ~account:Keeper_oauth_account.default table
    ~keeper:held.Keeper_oauth_pending.pending.Keeper_oauth_flow.keeper
    ~provider_id:held.Keeper_oauth_pending.pending.Keeper_oauth_flow.provider_id

(* One start with nothing admitted after it: the order rule cannot refuse it. *)
let remember_held table ~now ~ttl_sec held =
  match
    Keeper_oauth_pending.remember table (admit_held table held) ~now
      ~ttl_sec held
  with
  | Ok attempt_id -> attempt_id
  | Error Keeper_oauth_pending.Newer_start_admitted ->
      Alcotest.fail "a lone start was refused as stale"

(* Every change a status reader would see reaches the change observer, named
   by the table's workspace and the Keeper; reads, refused starts and replayed
   or unadmitted calls change nothing and report nothing. *)
let test_attempt_changes_reach_the_change_observer () =
  let provider = load_or_fail atlassian_toml in
  let provider_id = provider.Keeper_oauth_provider.id in
  let heard = ref [] in
  Keeper_oauth_pending.install_change_observer (fun ~base_path ~keeper ->
    heard := (base_path, keeper) :: !heard);
  Fun.protect
    ~finally:(fun () ->
      Keeper_oauth_pending.install_change_observer (fun ~base_path:_ ~keeper:_ -> ()))
    (fun () ->
      let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
      let reports () = List.length !heard in
      let held = in_flight_for provider in
      let state = held.Keeper_oauth_pending.pending.Keeper_oauth_flow.state in
      let stale = admit_held table held in
      let attempt_id = remember_held table ~now:0. ~ttl_sec:600. held in
      check Alcotest.int "holding an attempt reports it" 1 (reports ());
      (match
         Keeper_oauth_pending.remember table stale ~now:0. ~ttl_sec:600.
           (in_flight_for provider)
       with
       | Error Keeper_oauth_pending.Newer_start_admitted -> ()
       | Ok _ -> Alcotest.fail "an earlier admission replaced a later start");
      check Alcotest.int "a refused start reports nothing" 1 (reports ());
      ignore
        (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:1. ~attempt_id ~keeper:"oauth-fixture"
           ~provider_id);
      ignore (Keeper_oauth_pending.waiting table ~now:1.);
      check Alcotest.int "reading reports nothing" 1 (reports ());
      ignore (Keeper_oauth_pending.take table ~now:1. ~state);
      check Alcotest.int "admitting the callback reports it" 2 (reports ());
      ignore (Keeper_oauth_pending.take table ~now:2. ~state);
      check Alcotest.int "a replayed callback reports nothing" 2 (reports ());
      ignore
        (publish_its_own table ~state ~write:(function
           | Keeper_oauth_pending.Client -> Error "fixture storage failure"
           | Keeper_oauth_pending.Refresh_token | Keeper_oauth_pending.Access_token
           | Keeper_oauth_pending.Expiry -> Ok ()));
      check Alcotest.int "an interrupted publication reports it" 3 (reports ());
      check Alcotest.bool "the interrupted attempt admits no finish" true
        (Keeper_oauth_pending.finish table ~state (Error ())
         = Keeper_oauth_pending.Not_admitted);
      check Alcotest.int "a finish that records nothing reports nothing" 3 (reports ());
      let next = in_flight_for provider in
      let next_state = next.Keeper_oauth_pending.pending.Keeper_oauth_flow.state in
      ignore (remember_held table ~now:3. ~ttl_sec:600. next);
      ignore (Keeper_oauth_pending.take table ~now:4. ~state:next_state);
      check Alcotest.bool "the next attempt's outcome is recorded" true
        (Keeper_oauth_pending.finish table ~state:next_state
           (Ok (Keeper_oauth_pending.Tools_discovered 2))
         = Keeper_oauth_pending.Recorded);
      check Alcotest.int "holding, admitting and finishing each report" 6 (reports ());
      ignore
        (Keeper_oauth_pending.retire_scope ~account:Keeper_oauth_account.default table ~keeper:"oauth-fixture" ~provider_id
           ~local_delete:(fun () -> Ok ()));
      check Alcotest.int "retiring the scope reports it" 7 (reports ());
      check Alcotest.bool "every report names the workspace and the Keeper" true
        (List.for_all
           (fun (base_path, keeper) ->
             String.equal base_path "isolated-oauth-test"
             && String.equal keeper "oauth-fixture")
           !heard))

let test_a_state_is_redeemed_once () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let held = in_flight_for provider in
  ignore (remember_held table ~now:0.0 ~ttl_sec:600.0 held);
  let state = held.Keeper_oauth_pending.pending.Keeper_oauth_flow.state in
  (match Keeper_oauth_pending.take table ~now:1.0 ~state with
  | None -> Alcotest.fail "the exchange was not held"
  | Some found ->
      check str "the verifier came back"
        held.Keeper_oauth_pending.pending.Keeper_oauth_flow.verifier
        found.Keeper_oauth_pending.pending.Keeper_oauth_flow.verifier;
      (* The callback redeems at the endpoint the authorize call was built
         from, not one discovered again in between. *)
      check str "and so did the endpoint it must redeem at"
        (held.Keeper_oauth_pending.discovered.Keeper_oauth_discovery.token_url :> string)
        (found.Keeper_oauth_pending.discovered.Keeper_oauth_discovery.token_url :> string));
  (* A replayed callback finds nothing, which is what it should find. *)
  Alcotest.(check Alcotest.bool)
    "a second callback finds nothing" true
    (Keeper_oauth_pending.take table ~now:2.0 ~state = None)

let test_an_abandoned_login_expires () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let held = in_flight_for provider in
  ignore (remember_held table ~now:0.0 ~ttl_sec:600.0 held);
  let state = held.Keeper_oauth_pending.pending.Keeper_oauth_flow.state in
  Alcotest.(check int) "held while inside the window" 1
    (Keeper_oauth_pending.waiting table ~now:599.0);
  Alcotest.(check int) "gone once past it" 0
    (Keeper_oauth_pending.waiting table ~now:601.0);
  Alcotest.(check Alcotest.bool)
    "and a late callback finds nothing" true
    (Keeper_oauth_pending.take table ~now:601.0 ~state = None)

let test_logins_do_not_collide () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let one = in_flight_for provider and two = in_flight_for ~keeper:"other-keeper" provider in
  ignore (remember_held table ~now:0.0 ~ttl_sec:600.0 one);
  ignore (remember_held table ~now:0.0 ~ttl_sec:600.0 two);
  Alcotest.(check int) "both are held" 2
    (Keeper_oauth_pending.waiting table ~now:1.0);
  let verifier (f : Keeper_oauth_pending.in_flight) =
    f.Keeper_oauth_pending.pending.Keeper_oauth_flow.verifier
  in
  let state_of (f : Keeper_oauth_pending.in_flight) =
    f.Keeper_oauth_pending.pending.Keeper_oauth_flow.state
  in
  match
    ( Keeper_oauth_pending.take table ~now:1.0 ~state:(state_of one),
      Keeper_oauth_pending.take table ~now:1.0 ~state:(state_of two) )
  with
  | Some a, Some b ->
      check str "the first kept its own verifier" (verifier one) (verifier a);
      check str "the second kept its own" (verifier two) (verifier b)
  | _ -> Alcotest.fail "one of two concurrent logins was lost"

let test_admitted_exchange_status_outlives_deadline () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let held = in_flight_for provider in
  let attempt_id = remember_held table ~now:0. ~ttl_sec:600. held in
  let state = held.pending.Keeper_oauth_flow.state in
  check Alcotest.bool "completion id is not callback authority" true (attempt_id <> state);
  let status now = Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now ~attempt_id
    ~keeper:"oauth-fixture" ~provider_id:provider.Keeper_oauth_provider.id in
  let post ~url:_ ~headers:_ ~body:_ =
    check Alcotest.bool "admission survives deadline during actual exchange" true
      (status 601. = Some Keeper_oauth_pending.Callback_admitted);
    check Alcotest.bool "callback replay cannot redeem admitted exchange" true
      (Keeper_oauth_pending.take table ~now:601. ~state = None);
    Ok (200, {|{"access_token":"synthetic-token"}|}) in
  (match Keeper_oauth_session.finish ~post ~pending:table ~state ~code:"synthetic-code" ~now:599. () with
   | Error error -> Alcotest.fail (Keeper_oauth_session.finish_error_to_string error)
   | Ok _ -> ());
  check Alcotest.bool "exchange alone does not claim credential publication" true
    (status 602. = Some Keeper_oauth_pending.Callback_admitted);
  ignore (Keeper_oauth_pending.finish table ~state
    (Ok Keeper_oauth_pending.Credentials_published_discovery_failed));
  check Alcotest.bool "publication remains observable after consent deadline" true
    (status 603. = Some (Keeper_oauth_pending.Completed
      { completion = Credentials_published_discovery_failed; shared = None }));
  ignore (Keeper_oauth_pending.finish table ~state (Error ()));
  check Alcotest.bool "replay cannot replace terminal completion" true
    (status 604. = Some (Keeper_oauth_pending.Completed
      { completion = Credentials_published_discovery_failed; shared = None }));
  check Alcotest.bool "other Keeper cannot read handle" true
    (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:604. ~attempt_id ~keeper:"other" ~provider_id:provider.id = None)

let test_a_start_that_never_registers_still_refuses_an_earlier_one () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let earlier = admit_scope table provider in
  (* The later start consumed its admission and then died during discovery,
     so it never reaches this table. *)
  ignore (admit_scope table provider);
  let held = in_flight_for provider in
  check Alcotest.bool "an issued admission refuses an earlier start, not a registered one" true
    (Keeper_oauth_pending.remember table earlier ~now:0. ~ttl_sec:600. held
     = Error Keeper_oauth_pending.Newer_start_admitted);
  Alcotest.(check int) "nothing was remembered" 0 (Keeper_oauth_pending.waiting table ~now:1.)

let test_a_newer_start_supersedes_an_admitted_publication () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let first = in_flight_for provider and second = in_flight_for provider in
  let first_id = remember_held table ~now:0. ~ttl_sec:600. first in
  let state = first.pending.Keeper_oauth_flow.state in
  check Alcotest.bool "the first exchange was admitted for publication" true
    (Keeper_oauth_pending.take table ~now:1. ~state <> None);
  let () = match Keeper_oauth_pending.remember table (admit_scope table provider) ~now:2. ~ttl_sec:600. second with
    | Ok _ -> ()
    | Error Keeper_oauth_pending.Newer_start_admitted ->
        Alcotest.fail "the newer start was refused" in
  ignore (Keeper_oauth_pending.finish table ~state
    (Ok Keeper_oauth_pending.Credentials_published_discovery_failed));
  check Alcotest.bool "a superseded publication cannot complete over the newer attempt" true
    (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:3. ~attempt_id:first_id
       ~keeper:"oauth-fixture" ~provider_id:provider.Keeper_oauth_provider.id
     = Some Keeper_oauth_pending.Superseded)

let test_a_start_for_another_scope_does_not_refuse_an_earlier_one () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let earlier = admit_scope table provider in
  (* Another Keeper logging in to the same provider is unrelated to this
     Keeper's start, however its admission compares. *)
  ignore
    (Keeper_oauth_pending.admit ~account:Keeper_oauth_account.default table ~keeper:"another-keeper"
       ~provider_id:provider.Keeper_oauth_provider.id);
  (match
     Keeper_oauth_pending.remember table earlier ~now:0. ~ttl_sec:600.
       (in_flight_for provider)
   with
   | Ok _ -> ()
   | Error Keeper_oauth_pending.Newer_start_admitted ->
       Alcotest.fail "a start for another Keeper refused this Keeper's start");
  Alcotest.(check int) "the earlier start is held" 1
    (Keeper_oauth_pending.waiting table ~now:1.)

let test_a_superseded_publication_writes_nothing () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let first = in_flight_for provider and second = in_flight_for provider in
  let _first_id = remember_held table ~now:0. ~ttl_sec:600. first in
  let state = first.pending.Keeper_oauth_flow.state in
  check Alcotest.bool "the callback was admitted" true
    (Keeper_oauth_pending.take table ~now:1. ~state <> None);
  let writes = ref 0 in
  check Alcotest.bool "an admitted publication runs its writes" true
    (match publish_its_own table ~state
       ~write:(fun _ -> incr writes; Ok ()) with
     | Published _ -> true
     | Publication_superseded | Publication_failed _ -> false);
  let () = match Keeper_oauth_pending.remember table (admit_scope table provider)
                   ~now:2. ~ttl_sec:600. second with
    | Ok _ -> ()
    | Error Keeper_oauth_pending.Newer_start_admitted ->
        Alcotest.fail "the newer start was refused" in
  check Alcotest.bool "a superseded publication runs no write" true
    (publish_its_own table ~state ~write:(fun _ -> incr writes; Ok ())
     = Keeper_oauth_pending.Publication_superseded);
  Alcotest.(check int) "only the admitted publication wrote its four entries" 4 !writes

(* The login that is being finished is not a consent that its own change
   cancels. One that another Keeper has open is, once that Keeper came. *)
let test_a_shared_login_does_not_cancel_itself () =
  let base_path = Filename.temp_dir "masc-shared-consent-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let provider = load_or_fail atlassian_toml in
  let provider_id = provider.Keeper_oauth_provider.id in
  let table = Keeper_oauth_pending.create ~base_path () in
  let held = in_flight_for provider and other = in_flight_for ~keeper:"another" provider in
  let state = held.pending.Keeper_oauth_flow.state in
  let account = Keeper_oauth_account.default in
  let attempt = remember_held table ~now:0. ~ttl_sec:600. held in
  let other_attempt = remember_held table ~now:0. ~ttl_sec:600. other in
  ignore (Keeper_oauth_pending.take table ~now:1. ~state);
  let joining = [ "oauth-fixture"; "another" ] in
  let status keeper attempt_id =
    Keeper_oauth_pending.status table ~now:2. ~attempt_id ~keeper ~provider_id ~account
  in
  let publish write =
    Keeper_oauth_pending.publish_login table ~state ~decide:(fun () ->
      Ok
        (Keeper_oauth_pending.A_shared_login
           { taken_off = []; joining; write; shared_login = Replaced_if Result.is_ok }))
  in
  check Alcotest.bool "a login that was not written is not published" true
    (publish (fun () -> Error "disk full") = Keeper_oauth_pending.Publication_failed "disk full");
  check Alcotest.bool "and the other Keeper can still finish the login it has open" true
    (match status "another" other_attempt with
     | Some (Keeper_oauth_pending.Awaiting_consent _) -> true
     | Some _ | None -> false);
  let write_records () =
    List.fold_left
      (fun so_far keeper ->
        Result.bind so_far (fun () ->
          Keeper_shared_login.write_use ~base_path ~keeper ~provider_id ~account))
      (Ok ()) joining
    |> Result.map (fun () -> joining)
  in
  (match publish write_records with
   | Keeper_oauth_pending.Published (_, written) ->
     check Alcotest.(option (list string)) "what was written is returned" (Some joining) written
   | Keeper_oauth_pending.Publication_superseded | Keeper_oauth_pending.Publication_failed _ ->
     Alcotest.fail "the login cancelled itself");
  check Alcotest.bool "its outcome is recorded" true
    (Keeper_oauth_pending.finish table ~state (Ok (Keeper_oauth_pending.Tools_discovered 2))
     = Keeper_oauth_pending.Recorded);
  check Alcotest.bool "and read back" true
    (status "oauth-fixture" attempt
     = Some (Keeper_oauth_pending.Completed { completion = Tools_discovered 2; shared = None }));
  check Alcotest.bool "the other Keeper's open consent is cancelled" true
    (status "another" other_attempt = Some Keeper_oauth_pending.Superseded)

(* A call refused with an old token goes again only as the same login. *)
let test_renewed_since_follows_a_renewal_and_not_a_new_login () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let attempt = in_flight_for provider in
  let _id = remember_held table ~now:0. ~ttl_sec:600. attempt in
  let capture () =
    Keeper_oauth_pending.capture_attachment table ~keeper:"oauth-fixture"
      ~provider_id:provider.Keeper_oauth_provider.id ~account:Keeper_oauth_account.default in
  let renewed attachment = Option.is_some (Keeper_oauth_pending.renewed_since attachment) in
  let renew ~write = ignore (Keeper_oauth_pending.publish_renewal (capture ()) ~write) in
  let first = capture () in
  check Alcotest.bool "nothing was renewed" false (renewed first);
  renew ~write:(fun () -> Ok ());
  renew ~write:(fun () -> Ok ());
  check Alcotest.bool "two renewals are the same login" true (renewed first);
  let before_failure = capture () in
  renew ~write:(fun () -> Error "disk is full");
  check Alcotest.bool "a renewal that was not stored is none" false (renewed before_failure);
  let before_login = capture () in
  let state = attempt.pending.Keeper_oauth_flow.state in
  check Alcotest.bool "the callback was admitted" true
    (Keeper_oauth_pending.take table ~now:1. ~state <> None);
  check Alcotest.bool "the new login is published" true
    (match publish_its_own table ~state ~write:(fun _ -> Ok ()) with
     | Published _ -> true
     | Publication_superseded | Publication_failed _ -> false);
  check Alcotest.bool "a new login may be another user" false (renewed before_login);
  let before_detach = capture () in
  check Alcotest.bool "the connection was detached" true
    (Result.is_ok (Keeper_oauth_pending.retire_scope table ~keeper:"oauth-fixture"
       ~provider_id:provider.Keeper_oauth_provider.id ~account:Keeper_oauth_account.default
       ~local_delete:(fun () -> Ok ())));
  check Alcotest.bool "a detached connection is not picked up" false (renewed before_detach)

let test_incomplete_publication_preserves_progress () =
  let provider = load_or_fail atlassian_toml in
  List.iter (fun (interrupted, completed) ->
    let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
    let held = in_flight_for provider in
    let attempt_id = remember_held table ~now:0. ~ttl_sec:600. held in
    let state = held.pending.Keeper_oauth_flow.state in
    ignore (Keeper_oauth_pending.take table ~now:1. ~state);
    let writes = ref [] in
    let result = publish_its_own table ~state
      ~write:(fun stage -> writes := !writes @ [stage];
        if stage=interrupted then Error "fixture storage failure" else Ok ()) in
    check Alcotest.bool "failure returned" true
      (result=Keeper_oauth_pending.Publication_failed "fixture storage failure");
    check Alcotest.bool "later writes did not run" true (!writes=completed @ [interrupted]);
    let status () = Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:2. ~attempt_id
      ~keeper:"oauth-fixture" ~provider_id:provider.Keeper_oauth_provider.id in
    let before = status () in
    check Alcotest.bool "completed writes and interrupted write remain distinct" true
      (match before with
       | Some (Keeper_oauth_pending.Credential_publication_incomplete progress) ->
           progress.completed_writes=completed && progress.interrupted_write=interrupted
       | None | Some (Awaiting_consent _ | Callback_admitted | Completed _ | Failed _
         | Expired | Superseded) -> false);
    ignore (Keeper_oauth_pending.finish table ~state (Error ()));
    check Alcotest.bool "outer failure cannot erase publication progress" true (status ()=before);
    check Alcotest.bool "a replay cannot start writes again" true
      (publish_its_own table ~state
        ~write:(fun _ -> Alcotest.fail "a replay reached storage")
       = Keeper_oauth_pending.Publication_superseded))
    Keeper_oauth_pending.[Refresh_token, []; Client, [Refresh_token];
      Access_token, [Refresh_token; Client];
      Expiry, [Refresh_token; Client; Access_token]]

let test_publication_exception_preserves_progress_and_unlocks () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let held = in_flight_for provider in
  let attempt_id = remember_held table ~now:0. ~ttl_sec:600. held in
  let state = held.pending.Keeper_oauth_flow.state in
  ignore (Keeper_oauth_pending.take table ~now:1. ~state);
  let interrupted = ref false in
  (try ignore (publish_its_own table ~state
      ~write:(function
        | Refresh_token | Client -> Ok ()
        | Access_token -> raise Exit
        | Expiry -> Alcotest.fail "expiry ran after interrupted access write"))
   with Exit -> interrupted := true);
  check Alcotest.bool "the original exception escaped" true !interrupted;
  check Alcotest.bool "the mutex was released and progress survived" true
    (match Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:2. ~attempt_id
       ~keeper:"oauth-fixture" ~provider_id:provider.Keeper_oauth_provider.id with
     | Some (Credential_publication_incomplete progress) ->
         progress.completed_writes=[Refresh_token; Client]
         && progress.interrupted_write=Access_token
     | None | Some (Awaiting_consent _ | Callback_admitted | Completed _ | Failed _
       | Expired | Superseded) -> false)

let test_disconnect_retires_callback_and_slow_start_authority () =
  List.iter (fun admitted ->
    let provider = load_or_fail atlassian_toml in
    let table = Keeper_oauth_pending.create ~base_path:"isolated-detach-test" () in
    let held = in_flight_for provider in
    let attempt_id = remember_held table ~now:0. ~ttl_sec:600. held in
    let state = held.pending.Keeper_oauth_flow.state in
    let earlier_start = admit_scope table provider in
    if admitted then ignore (Keeper_oauth_pending.take table ~now:1. ~state);
    ignore (Keeper_oauth_pending.retire_scope ~account:Keeper_oauth_account.default table ~keeper:"oauth-fixture"
      ~provider_id:provider.id ~local_delete:(fun () -> Ok ()));
    check Alcotest.bool "detach retires both awaiting and admitted callbacks" true
      (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:2. ~attempt_id
         ~keeper:"oauth-fixture" ~provider_id:provider.id = Some Superseded);
    check Alcotest.bool "the verifier cannot be redeemed after detach" true
      (Keeper_oauth_pending.take table ~now:2. ~state = None);
    check Alcotest.bool "late callback cannot write credentials" true
      (publish_its_own table ~state
        ~write:(fun _ -> Alcotest.fail "retired callback wrote credentials")
       = Publication_superseded);
    check Alcotest.bool "late success is not an attached result" true
      (Keeper_oauth_pending.finish table ~state (Ok (Tools_discovered 1)) = Not_admitted);
    check Alcotest.bool "slow start cannot restore consent after detach" true
      (Keeper_oauth_pending.remember table earlier_start ~now:2. ~ttl_sec:600. held
       = Error Newer_start_admitted)) [false; true]

let test_retire_keeper_retires_all_scopes_entries_and_slow_starts () =
  let provider = load_or_fail atlassian_toml in
  let provider_id = provider.Keeper_oauth_provider.id in
  List.iter
    (fun admitted ->
      let heard = ref [] in
      Keeper_oauth_pending.install_change_observer (fun ~base_path ~keeper ->
        heard := (base_path, keeper) :: !heard);
      Fun.protect
        ~finally:(fun () ->
          Keeper_oauth_pending.install_change_observer (fun ~base_path:_ ~keeper:_ -> ()))
        (fun () ->
          let table =
            Keeper_oauth_pending.create ~base_path:"isolated-retire-keeper-test" ()
          in
          let held = in_flight_for ~keeper:"oauth-fixture" provider in
          let attempt_id = remember_held table ~now:0. ~ttl_sec:600. held in
          let state = held.pending.Keeper_oauth_flow.state in
          let earlier_start = admit_scope table provider in
          if admitted then ignore (Keeper_oauth_pending.take table ~now:1. ~state);
          let second_attachment =
            Keeper_oauth_pending.capture_attachment ~account:Keeper_oauth_account.default table
              ~keeper:"oauth-fixture" ~provider_id:"other-provider"
          in
          let other_held = in_flight_for ~keeper:"other-fixture" provider in
          let other_attempt_id = remember_held table ~now:0. ~ttl_sec:600. other_held in
          let other_attachment =
            Keeper_oauth_pending.capture_attachment ~account:Keeper_oauth_account.default table
              ~keeper:"other-fixture" ~provider_id
          in
          heard := [];
          check (Alcotest.result Alcotest.unit str) "retire_keeper succeeds"
            (Ok ())
            (Keeper_oauth_pending.retire_keeper table ~keeper:"oauth-fixture"
               ~local_delete:(fun () -> Ok ()));
          check (Alcotest.list (Alcotest.pair str str))
            "retire_keeper reports once for the retired Keeper"
            [ "isolated-retire-keeper-test", "oauth-fixture" ]
            !heard;
          check Alcotest.bool "retire_keeper supersedes awaiting and admitted callbacks" true
            (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:2. ~attempt_id
               ~keeper:"oauth-fixture" ~provider_id
             = Some Keeper_oauth_pending.Superseded);
          check Alcotest.bool "verifier cannot be redeemed after retire_keeper" true
            (Keeper_oauth_pending.take table ~now:2. ~state = None);
          check Alcotest.bool "late callback cannot write credentials after retire_keeper" true
            (publish_its_own table ~state
               ~write:(fun _ -> Alcotest.fail "retired callback wrote credentials")
             = Keeper_oauth_pending.Publication_superseded);
          check Alcotest.bool "late finish is not admitted after retire_keeper" true
            (Keeper_oauth_pending.finish table ~state
               (Ok (Keeper_oauth_pending.Tools_discovered 1))
             = Keeper_oauth_pending.Not_admitted);
          check Alcotest.bool "slow start admitted before purge cannot remember consent" true
            (Keeper_oauth_pending.remember table earlier_start ~now:2. ~ttl_sec:600. held
             = Error Keeper_oauth_pending.Newer_start_admitted);
          check Alcotest.bool "other provider scope of the retired Keeper is also retired" false
            (Keeper_oauth_pending.attachment_current second_attachment);
          check Alcotest.bool "another Keeper's awaiting login stays intact" true
            (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:2. ~attempt_id:other_attempt_id
               ~keeper:"other-fixture" ~provider_id
             = Some (Keeper_oauth_pending.Awaiting_consent 600.));
          check Alcotest.bool "another Keeper's attachment stays current" true
            (Keeper_oauth_pending.attachment_current other_attachment);
          heard := [];
          check (Alcotest.result Alcotest.unit str)
            "retire_keeper for a Keeper with no scopes or entries is a quiet no-op"
            (Ok ())
            (Keeper_oauth_pending.retire_keeper table ~keeper:"never-attached"
               ~local_delete:(fun () -> Ok ()));
          check (Alcotest.list (Alcotest.pair str str))
            "no-op retire_keeper fires no change observer notification"
            []
            !heard;
          let before_failed_delete =
            Keeper_oauth_pending.capture_attachment ~account:Keeper_oauth_account.default table
              ~keeper:"oauth-fixture" ~provider_id
          in
          check (Alcotest.result Alcotest.unit str)
            "retire_keeper surfaces local_delete error"
            (Error "delete refused")
            (Keeper_oauth_pending.retire_keeper table ~keeper:"oauth-fixture"
               ~local_delete:(fun () -> Error "delete refused"));
          check Alcotest.bool
            "failed local_delete still retires pre-purge attachment"
            false
            (Keeper_oauth_pending.attachment_current before_failed_delete)))
    [ false; true ]

let test_failed_new_catalog_request_still_retires_older_result () =
  let table = Keeper_oauth_pending.create ~base_path:"isolated-catalog-test" () in
  let attachment = Keeper_oauth_pending.capture_attachment ~account:Keeper_oauth_account.default table
    ~keeper:"oauth-fixture" ~provider_id:"fixture" in
  let begin_catalog () = match Keeper_oauth_pending.begin_catalog attachment with
    | Some publication -> publication
    | None -> Alcotest.fail "current attachment could not start discovery" in
  let older = begin_catalog () in
  let newer = begin_catalog () in
  check Alcotest.bool "latest request reports its storage error" true
    (Keeper_oauth_pending.publish_catalog newer ~write:(fun () -> Error "fixture refusal")
     = Publication_failed "fixture refusal");
  check Alcotest.bool "older discovery cannot replace it after the failure" true
    (Keeper_oauth_pending.publish_catalog older
      ~write:(fun () -> Alcotest.fail "old discovery overwrote the catalog")
     = Publication_superseded)

let test_failed_renewal_or_detach_invalidates_borrowed_results () =
  let table = Keeper_oauth_pending.create ~base_path:"isolated-renewal-test" () in
  let capture provider_id = Keeper_oauth_pending.capture_attachment ~account:Keeper_oauth_account.default table
    ~keeper:"oauth-fixture" ~provider_id in
  let old = capture "fixture" and unrelated = capture "other-provider" in
  let publication = match Keeper_oauth_pending.begin_catalog old with
    | Some publication -> publication
    | None -> Alcotest.fail "initial discovery was refused" in
  check Alcotest.bool "partial renewal error is returned" true
    (Keeper_oauth_pending.publish_renewal old ~write:(fun () -> Error "partial write")
     = Publication_failed "partial write");
  check Alcotest.bool "a partial credential write invalidates the old observation" false
    (Keeper_oauth_pending.attachment_current old);
  check Alcotest.bool "old discovery cannot publish against changed credentials" true
    (Keeper_oauth_pending.publish_catalog publication
      ~write:(fun () -> Alcotest.fail "old credential catalog was published")
     = Publication_superseded);
  let before_detach = capture "fixture" in
  check (Alcotest.result Alcotest.unit str) "delete error remains an error"
    (Error "delete refused")
    (Keeper_oauth_pending.retire_scope ~account:Keeper_oauth_account.default table ~keeper:"oauth-fixture" ~provider_id:"fixture"
       ~local_delete:(fun () -> Error "delete refused"));
  check Alcotest.bool "delete failure does not readmit earlier work" false
    (Keeper_oauth_pending.attachment_current before_detach);
  check Alcotest.bool "fresh explicit work has its own authority" true
    (Keeper_oauth_pending.attachment_current (capture "fixture"));
  check Alcotest.bool "another provider remains independent" true
    (Keeper_oauth_pending.attachment_current unrelated)

let test_an_earlier_start_cannot_retire_a_later_one () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let earlier = admit_scope table provider in
  let later = admit_scope table provider in
  let first = in_flight_for provider and second = in_flight_for provider in
  let status_of attempt_id = Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:2. ~attempt_id
    ~keeper:"oauth-fixture" ~provider_id:provider.Keeper_oauth_provider.id in
  (* The restart's discovery answered first, so its consent was handed out
     before the earlier start reached the table. *)
  let later_id =
    match Keeper_oauth_pending.remember table later ~now:0. ~ttl_sec:600. second with
    | Ok attempt_id -> attempt_id
    | Error Keeper_oauth_pending.Newer_start_admitted ->
        Alcotest.fail "the later start was refused"
  in
  check Alcotest.bool "the earlier start finishing last is refused" true
    (Keeper_oauth_pending.remember table earlier ~now:1. ~ttl_sec:600. first
     = Error Keeper_oauth_pending.Newer_start_admitted);
  check Alcotest.bool "the consent the operator holds is still waiting" true
    (status_of later_id = Some (Keeper_oauth_pending.Awaiting_consent 600.));
  Alcotest.(check int) "and it is the only one" 1
    (Keeper_oauth_pending.waiting table ~now:2.);
  check Alcotest.bool "the refused start left no callback to redeem" true
    (Keeper_oauth_pending.take table ~now:2.
       ~state:first.Keeper_oauth_pending.pending.Keeper_oauth_flow.state = None);
  (* Arrival order still lets a later start retire an earlier consent. *)
  let next = admit_scope table provider in
  (match Keeper_oauth_pending.remember table next ~now:3. ~ttl_sec:600.
           (in_flight_for provider) with
   | Ok _ -> ()
   | Error Keeper_oauth_pending.Newer_start_admitted ->
       Alcotest.fail "the newest start was refused");
  check Alcotest.bool "a later start supersedes the earlier consent" true
    (status_of later_id = Some Keeper_oauth_pending.Superseded)

let test_a_restart_during_discovery_keeps_the_restarts_consent () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let app = Some (operator_app "operators-own-app") in
  let restart = ref None in
  (* The operator restarts while the first start is still discovering, and
     the restart's discovery answers first. *)
  let slow_discover ~mcp_url =
    restart :=
      Some (start_login ~app ~discover:(stub_discover ())
              ~register:never_register provider table);
    stub_discover () ~mcp_url
  in
  (match
     start_login ~app ~discover:slow_discover ~register:never_register
       provider table
   with
   | Error Keeper_oauth_session.Superseded_by_newer_start -> ()
   | Error err ->
       Alcotest.failf "refused for another reason: %s"
         (Keeper_oauth_session.start_error_to_string err)
   | Ok _ -> Alcotest.fail "the earlier start replaced the restart's consent");
  match !restart with
  | None -> Alcotest.fail "the restart never ran"
  | Some (Error err) ->
      Alcotest.failf "the restart failed: %s"
        (Keeper_oauth_session.start_error_to_string err)
  | Some (Ok started) ->
      check Alcotest.bool "the restart's consent is the one waiting" true
        (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:1.
           ~attempt_id:started.Keeper_oauth_session.attempt_id
           ~keeper:"oauth-fixture" ~provider_id:provider.Keeper_oauth_provider.id
         = Some (Keeper_oauth_pending.Awaiting_consent 600.));
      Alcotest.(check int) "and nothing else waits" 1
        (Keeper_oauth_pending.waiting table ~now:1.)

let suites =
  [ ( "pending"
    , [ Alcotest.test_case "admitted exchange survives consent deadline" `Quick test_admitted_exchange_status_outlives_deadline
      ; Alcotest.test_case "a state is redeemed once" `Quick
            test_a_state_is_redeemed_once
      ; Alcotest.test_case "attempt changes reach the change observer" `Quick
            test_attempt_changes_reach_the_change_observer
      ; Alcotest.test_case "an abandoned login expires" `Quick
            test_an_abandoned_login_expires
      ; Alcotest.test_case "two logins do not collide" `Quick
            test_logins_do_not_collide
      ; Alcotest.test_case "a start that never registers still refuses an earlier one" `Quick
            test_a_start_that_never_registers_still_refuses_an_earlier_one
      ; Alcotest.test_case "a newer start supersedes an admitted publication" `Quick
            test_a_newer_start_supersedes_an_admitted_publication
      ; Alcotest.test_case "a start for another scope does not refuse an earlier one" `Quick
            test_a_start_for_another_scope_does_not_refuse_an_earlier_one
      ; Alcotest.test_case "a superseded publication writes nothing" `Quick
            test_a_superseded_publication_writes_nothing
      ; Alcotest.test_case "a shared login does not cancel itself" `Quick
            test_a_shared_login_does_not_cancel_itself
      ; Alcotest.test_case "a refused call goes again only as the same login" `Quick
            test_renewed_since_follows_a_renewal_and_not_a_new_login
      ; Alcotest.test_case "incomplete publication preserves step progress" `Quick
            test_incomplete_publication_preserves_progress
      ; Alcotest.test_case "publication exception preserves progress and unlocks" `Quick
            test_publication_exception_preserves_progress_and_unlocks
      ; Alcotest.test_case "disconnect retires callback and slow-start authority" `Quick
            test_disconnect_retires_callback_and_slow_start_authority
      ; Alcotest.test_case "retire_keeper retires all scopes, entries, and slow starts" `Quick
            test_retire_keeper_retires_all_scopes_entries_and_slow_starts
      ; Alcotest.test_case "failed new catalog request retires the older result" `Quick
            test_failed_new_catalog_request_still_retires_older_result
      ; Alcotest.test_case "failed renewal and detach invalidate borrowed results" `Quick
            test_failed_renewal_or_detach_invalidates_borrowed_results
      ; Alcotest.test_case "an earlier start cannot retire a later one" `Quick
            test_an_earlier_start_cannot_retire_a_later_one
      ; Alcotest.test_case "a restart during discovery keeps its consent" `Quick
            test_a_restart_during_discovery_keeps_the_restarts_consent
      ] )
  ]

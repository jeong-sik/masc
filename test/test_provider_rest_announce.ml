(* A provider rest record tells the workspace's roster readers
   which Keepers' shown rest moved, and only those. A record that changes a
   runtime's standing in the resolved document announces that standing, and a
   record that changes nothing announces nothing. *)

open Alcotest
open Masc

let runtime_toml =
  {|
[runtime]
default = "main"

[providers.p]
display-name = "P"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "p", model = "m1" }]

[runtime.services.p.models.m1]
max-context = 8192
tools-support = true
|}
;;

(* Long enough for the fiber to wake on an idle machine. *)
let signal_wait_s = 5.0

(* Long enough that a rest noted in the test does not end during it. *)
let rest_retry_after_s = 3600.0

(* How long the test listens to show that a record moved nothing. *)
let quiet_wait_s = 0.5

let test_every_writer_reports_a_record () =
  let calls = ref 0 in
  let account_home = Unix.realpath (Filename.temp_dir "provider-rest-announce-account-" "") in
  Runtime_candidate_backpressure.install_rest_observer (fun () -> incr calls);
  Fun.protect
    ~finally:(fun () ->
      Runtime_candidate_backpressure.install_rest_observer ignore;
      Runtime_quota_window.reset_for_testing ();
      Unix.rmdir account_home)
    (fun () ->
    let candidate =
      Runtime_candidate_backpressure.create_candidate
        ~binding:Runtime_candidate_backpressure.Official_client_binding
    in
    let noted_at = Unix.gettimeofday () in
    Runtime_candidate_backpressure.note_rate_limit_at ~noted_at ~candidate ~retry_after:(Some rest_retry_after_s);
    Runtime_candidate_backpressure.note_failed_attempt_at ~noted_at ~candidate
      ~failure:Runtime_candidate_backpressure.Server_error
      ~recorded_by:(Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"alpha");
    Runtime_candidate_backpressure.note_candidate_success ~started_at:(Float.succ noted_at) ~candidate;
    (* An answer with no known start moves no evidence, but it can verify a
       runtime nothing had answered on. *)
    Runtime_candidate_backpressure.note_unstarted_answer ~candidate;
    let scope = Runtime_quota_window.scope_of_claude_code_home (Some account_home) in
    Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope;
    Runtime_quota_window.note_read_without_reset ~scope;
    Runtime_quota_window.note_read_room_left_at ~asked_at:(Unix.gettimeofday ()) ~scope;
    Runtime_quota_window.note_succeeded ~scope;
    Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope ~resets_at:(Unix.gettimeofday () +. rest_retry_after_s);
    Runtime_credential_refusal.note_refused ~scope ~at:(Unix.gettimeofday ())
      Runtime_credential_refusal.Credential_rejected;
    Runtime_credential_refusal.note_answered ~scope;
    (* An answer with no refusal to remove changes nothing and reports nothing. *)
    Runtime_credential_refusal.note_answered ~scope;
    check int "each write reports once" 11 !calls)
;;

let with_broadcast ?(pooled = false) ~toml test =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  let base_path = Unix.realpath (Filename.temp_dir "provider-rest-announce-" "") in
  let original = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore original;
      Runtime_candidate_backpressure.install_rest_observer ignore;
      Runtime_config_commit.install_config_commit_observer (fun ~runtime_config_path:_ -> ());
      Keeper_registry.For_testing.clear ();
      Domain_pool_ref.clear_for_tests ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let path = Filename.concat base_path "runtime.toml" in
      Out_channel.with_open_bin path (fun oc -> output_string oc (toml base_path));
      (match Runtime.init_default ~config_path:path with
       | Ok () -> ()
       | Error error -> failf "runtime.toml did not load: %s" error);
      let config = Workspace.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      (match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "alpha" ]) with
       | Ok meta -> ignore (Keeper_registry.For_testing.register ~base_path "alpha" meta)
       | Error error -> failf "meta fixture: %s" error);
      let candidate =
        match Runtime.get_runtime_by_id (Runtime.get_default_runtime_id ()) with
        | Some (runtime : Runtime_instance.t) -> runtime.candidate_backpressure
        | None -> fail "the default runtime is not loaded"
      in
      let heard = Eio.Stream.create max_int in
      let standings = Eio.Stream.create max_int in
      let id = "provider-rest-announce" in
      let standing_name =
        Workspace_dataset_event.dataset_to_wire Workspace_dataset_event.Provider_standing
      in
      Sse.subscribe_external ~may_read:(fun _ -> true) ~id
        ~callback:(fun (event : Sse.external_event) ->
          match
            Json_util.assoc_string_opt "type" event.ext_payload,
            Json_util.assoc_string_opt "name" event.ext_payload,
            Json_util.assoc_string_opt "dataset" event.ext_payload
          with
          | Some kind, Some name, _ when String.equal kind Keeper_row_broadcast.row_changed_event ->
            Eio.Stream.add heard name
          | Some kind, _, Some dataset
            when String.equal kind Workspace_dataset_event.event_type
                 && String.equal dataset standing_name ->
            Eio.Stream.add standings ()
          | (Some _ | None), (Some _ | None), (Some _ | None) -> ())
        ();
      Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () ->
        Eio.Switch.run @@ fun sw ->
        if pooled then
          Domain_pool_ref.set
            (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
        let alerts = Eio.Stream.create max_int in
        Server_provider_rest_broadcast.install ~sw ~clock ~config
          ~tell_operator:(Eio.Stream.add alerts);
        let expect_alert label =
          match Eio.Time.with_timeout clock signal_wait_s (fun () -> Ok (Eio.Stream.take alerts)) with
          | Ok alert -> alert
          | Error `Timeout -> failf "%s: no alert" label
        in
        let expect_row label =
          match Eio.Time.with_timeout clock signal_wait_s (fun () -> Ok (Eio.Stream.take heard)) with
          | Ok name -> check string label "alpha" name
          | Error `Timeout -> failf "%s: no row signal" label
        in
        let expect_standing label =
          match Eio.Time.with_timeout clock signal_wait_s (fun () -> Ok (Eio.Stream.take standings)) with
          | Ok () -> ()
          | Error `Timeout -> failf "%s: no standing announced" label
        in
        test ~clock ~candidate ~heard ~standings ~expect_row ~expect_standing ~expect_alert))
;;

let test_moved_rests_announce_their_keepers () =
  with_broadcast ~toml:(fun _ -> runtime_toml) @@
  fun ~clock ~candidate ~heard ~standings ~expect_row ~expect_standing ~expect_alert:_ ->
  (* The first write comes immediately after installation. Waiting here
     would hide a race between that write and the baseline read. *)
  Runtime_candidate_backpressure.note_rate_limit ~candidate
    ~retry_after:(Some rest_retry_after_s);
  expect_row "a rate limit rests the Keeper's walk";
  expect_standing "a rate limit changes the runtime's standing";
  let noted_at = Unix.gettimeofday () in
  Runtime_candidate_backpressure.note_failed_attempt_at ~noted_at ~candidate
    ~failure:Runtime_candidate_backpressure.Server_error
    ~recorded_by:(Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"alpha");
  Runtime_candidate_backpressure.note_candidate_success ~started_at:(Float.succ noted_at) ~candidate;
  expect_row "a success ends the rest";
  Runtime_candidate_backpressure.note_failed_attempt ~candidate
    ~failure:Runtime_candidate_backpressure.Server_error
    ~recorded_by:(Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"alpha");
  (* A one-runtime walk keeps serving the same runtime after a failed
     attempt, so the shown rest does not move. *)
  (match Eio.Time.with_timeout clock quiet_wait_s (fun () -> Ok (Eio.Stream.take heard)) with
   | Ok name -> failf "a record that moves nothing announced %s" name
   | Error `Timeout -> ());
  (* Every standing announced so far is taken; a signal that changed no
     record leaves the standing as it was. *)
  let rec drain () =
    match Eio.Stream.take_nonblocking standings with
    | Some () -> drain ()
    | None -> ()
  in
  drain ();
  Runtime_candidate_backpressure.notify_rest_recorded ();
  (match Eio.Time.with_timeout clock quiet_wait_s (fun () -> Ok (Eio.Stream.take standings)) with
   | Ok () -> fail "a signal that changed no standing announced one"
   | Error `Timeout -> ())
;;

let read_on_the_pool () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with ~suffix:"Server_provider_rest_broadcast.install.read_next"
      (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
;;

(* What a wake reads is a pool job, and what moved is still announced: the
   Keeper's row and the runtime's standing. *)
let test_a_wake_reads_on_the_pool () =
  let before = read_on_the_pool () in
  with_broadcast ~pooled:true ~toml:(fun _ -> runtime_toml) @@
  fun ~clock:_ ~candidate ~heard:_ ~standings:_ ~expect_row ~expect_standing ~expect_alert:_ ->
  let installed = read_on_the_pool () in
  check bool "the baseline is read on the pool" true (installed > before);
  let noted_at = Unix.gettimeofday () in
  Runtime_candidate_backpressure.note_rate_limit_at ~noted_at ~candidate
    ~retry_after:(Some rest_retry_after_s);
  expect_row "a rate limit rests the Keeper's walk";
  expect_standing "a rate limit changes the runtime's standing";
  (* The rest outlives this runtime file, so the next case would start with it. *)
  Runtime_candidate_backpressure.note_candidate_success ~started_at:(Float.succ noted_at) ~candidate;
  expect_row "a success ends the rest";
  (* The read made at the install may still have been running when [installed]
     was taken, and may be the one that told the rest. The success is noted
     after that, so its row came from a later job. *)
  check bool "the wake is read on the pool" true (read_on_the_pool () > installed)
;;

(* A model the shipped file puts in the pool the report calls "3p". *)
let third_party_model = "claude-sonnet-5-5-high"

let test_model_wait_announcements () =
  let module U = Runtime_provider_usage_window in
  let runtime_id = "p." ^ third_party_model in
  let toml base_path =
    let file = Filename.concat base_path "account.json" in
    Out_channel.with_open_bin file (fun oc ->
      output_string oc (Masc_test_deps.antigravity_oauth_fixture "model-announcements"));
    Printf.sprintf
      {|[runtime]
default = "main"

[providers.p]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"
credentials = { type = "file", path = %S }

[runtime.orders.main]
steps = [{ service = "antigravity", model = %S }]

[runtime.services.antigravity.models.%s]
max-context = 8192
|} file third_party_model third_party_model
  in
  with_broadcast ~toml @@
  fun ~clock ~candidate:_ ~heard:_ ~standings:_ ~expect_row ~expect_standing ~expect_alert ->
  let scope = Option.get (Runtime.quota_scope_of_runtime_id runtime_id) in
  let now = Eio.Time.now clock in
  let report =
    let wire = Yojson.Safe.from_string
      {|{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[
         {"name":"primary","buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":0}]},
         {"name":"other","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":1}]}
       ]}}}|} in
    match U.decode_antigravity_usage wire with
    | Ok report -> report
    | Error error -> fail (U.decode_error_to_string error)
  in
  let spent after =
    let update (w : U.window) =
      { w with resets_at = Some (int_of_float (now +. after)) }
    in
    { report with windows = List.map update report.windows }
  in
  let expect label =
    check bool "the other pool still serves" false (Runtime_quota_window.is_exhausted ~scope ~now);
    expect_row label;
    expect_standing label
  in
  U.restore ~scope ~now [now -. 1., spent rest_retry_after_s];
  expect "the first restored reading holds this model";
  (match expect_alert "held" with
   | Server_runtime_alerts.Raised (No_callable_candidate { release_runtime_id; _ }) ->
     check string "held runtime" runtime_id release_runtime_id
   | _ -> fail "the model wait did not raise the assignment alert");
  U.record ~scope ~observed_at:now (spent (rest_retry_after_s /. 2.));
  expect "the next reading shortens its wait";
  U.record ~scope ~observed_at:(now +. 1.) { report with windows = [] };
  expect "a complete empty report removes the model hold";
  (match expect_alert "recovered" with
   | Server_runtime_alerts.Cleared (No_callable_candidate _) -> ()
   | _ -> fail "the assignment alert did not clear");
  U.restore ~scope ~now [now, spent rest_retry_after_s];
  check (option (float 0.)) "a stale restore cannot bring back a released model"
    None (Runtime_resolved_view.next_standing_change_at ~now)
;;

(* A quota observation without a reset stops showing the runtime exhausted
   at its fallback cap, and nothing is written then. The time the runtime
   view names for its next change must be that end, or the loop sleeps
   past it and the Usage view keeps the stale standing. *)
let test_an_observation_without_a_reset_names_its_end_as_the_next_change () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Unix.realpath (Filename.temp_dir "provider-rest-standing-" "") in
  let original = Runtime_config_commit.For_testing.snapshot () in
  Runtime_quota_window.reset_for_testing ();
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore original;
      Runtime_quota_window.reset_for_testing ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let path = Filename.concat base_path "runtime.toml" in
      Out_channel.with_open_bin path (fun oc -> output_string oc runtime_toml);
      (match Runtime.init_default ~config_path:path with
       | Ok () -> ()
       | Error error -> failf "runtime.toml did not load: %s" error);
      let runtime =
        match Runtime.get_runtime_by_id "p.m1" with
        | Some (runtime : Runtime_instance.t) -> runtime
        | None -> fail "the default runtime is not loaded"
      in
      (* A rate limit an earlier case left would name its own end first. *)
      Runtime_candidate_backpressure.For_testing.reset ~candidate:runtime.candidate_backpressure;
      let scope = Runtime_instance.quota_scope_of_runtime runtime in
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope;
      let now = Unix.gettimeofday () in
      match Runtime_quota_window.rest ~scope ~now with
      | Some (Runtime_quota_window.Observed_until ends_at) ->
        check (option (float 0.0)) "the next change is the observation's end" (Some ends_at)
          (Runtime_resolved_view.next_standing_change_at ~now)
      | Some (Runtime_quota_window.Reset_stated _) | None ->
        fail "an observation without a reset rests until its fallback cap")
;;

let () =
  run "provider_rest_announce"
    [ ( "records"
      , [ test_case "every writer reports a record" `Quick
            test_every_writer_reports_a_record ] )
    ; ( "rows"
      , [ test_case "moved rests announce their Keepers" `Quick
            test_moved_rests_announce_their_keepers
        ; test_case "a wake reads on the pool" `Quick test_a_wake_reads_on_the_pool
        ; test_case "model waits notify the roster, standing and alerts" `Quick
            test_model_wait_announcements ] )
    ; ( "standing"
      , [ test_case "an observation without a reset names its end as the next change" `Quick
            test_an_observation_without_a_reset_names_its_end_as_the_next_change ] )
    ]
;;

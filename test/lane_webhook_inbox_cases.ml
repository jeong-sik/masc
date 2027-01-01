(* The webhook inbox keeps the name of an arrival: the ID its sender gave, or
   the one its connection's event_key made. It makes no name up for the others.
   What named an arrival decides whether it can be a repeat, what its receipt
   says, and whether a stored row still reads as what was retained. *)
open Alcotest
open Masc
module S = Lane_webhook_ingress_store
module C = Lane_webhook_config
module D = Keeper_durable_store
module Panels = Keeper_fork_store

let ok = function Ok value -> value | Error detail -> fail detail
let stored = function Ok value -> value | Error error -> fail (S.error_to_string error)
let panel_ok = function Ok value -> value | Error error -> fail (Panels.describe error)
let fields json = Yojson.Safe.Util.to_assoc json

let with_inbox f =
  let base_path = Filename.temp_dir "webhook-inbox-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    Fs_compat.mkdir_p (Filename.concat base_path ".masc");
    f ~base_path (Workspace.default_config base_path))

let origin ?(protocol = C.Hmac_sha256_v1) () : S.origin =
  { run_id = "run"; installation_id = "installation"; binding_id = "receive";
    output_id = "received"; identity = C.Installation; protocol;
    principal_fingerprint = "principal"; authority_revision = "authority";
    configuration_revision = "configuration" }

let admit ?protocol ?(context = Lane_webhook_wire.Plain) ?(body = {|{"status":"ready"}|})
    ?(observed_at = 1_700_000_000.) ?(handoff = S.Offer) ?(repeat = S.Same_bytes) config source =
  S.admit ~config ~origin:(origin ?protocol ()) ~observed_at ~source ~repeat ~context ~handoff ~body

(* Every webhook so far has the rows it gets in the queues. *)
let hand_over config = ok (S.drain ~config ~accept:(fun _ -> Ok ()))

let nothing_unread () = Ok { S.events = []; keepers = [] }

let prune ?(days = 1) ?(unread = nothing_unread) config =
  stored (S.prune_settled ~config ~retention_days:days ~unread)

let stored_body config event_id =
  match S.owned_body ~config ~access:Lane_addon_sources.Operator_configuration ~event_id with
  | Ok found -> found
  | Error unread -> fail (S.body_unread_to_string unread)

let read config event_id =
  match stored_body config event_id with
  | Some found -> found
  | None -> fail ("no retained arrival " ^ event_id)

let receipt config event_id =
  let row, body = read config event_id in
  row, fields (S.evidence_json ~decode:Lane_webhook_wire.payload row body |> ok)

let preflight ~base_path =
  match D.reader D.Id.Webhook_inbox with
  | D.Preflight_only scan -> D.run scan ~base_path
  | D.Refuse_boot _ | D.Degrade_typed _ -> fail "the webhook inbox is read by the preflight only"

let sql path statement =
  let db = Sqlite3.db_open path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
    if not (Sqlite3.Rc.is_success (Sqlite3.exec db statement)) then fail (Sqlite3.errmsg db))

let query_column path statement =
  let db = Sqlite3.db_open ~mode:`NO_CREATE path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
    let rows = ref [] in
    let rc = Sqlite3.exec db ~cb:(fun row _ -> rows := row.(0) :: !rows) statement in
    if not (Sqlite3.Rc.is_success rc) then fail (Sqlite3.errmsg db);
    List.rev !rows)

let query_plan_details path statement =
  let db = Sqlite3.db_open ~mode:`NO_CREATE path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
    let rows = ref [] in
    let rc = Sqlite3.exec db ~cb:(fun row _ ->
      if Array.length row >= 4 then
        match row.(3) with
        | Some detail -> rows := detail :: !rows
        | None -> ()) ("EXPLAIN QUERY PLAN " ^ statement) in
    if not (Sqlite3.Rc.is_success rc) then fail (Sqlite3.errmsg db);
    List.rev !rows)

let query_int path statement =
  match query_column path statement with
  | [Some value] -> int_of_string value
  | _ -> fail ("expected single integer from " ^ statement)

let unnamed_arrivals_are_new_events () = with_inbox (fun ~base_path:_ config ->
  let first, a = stored (admit config (S.Sender Unnamed)) in
  let second, b = stored (admit config (S.Sender Unnamed)) in
  check bool "both are retained" true (a = S.Retained && b = S.Retained);
  check bool "each is its own event" true (first.event_id <> second.event_id);
  let row, json = receipt config first.event_id in
  check bool "the row keeps no delivery" true (row.S.source = S.Sender Unnamed);
  check bool "the receipt names no delivery ID" true (List.assoc_opt "delivery_id" json = Some `Null);
  check bool "the receipt is not a test signal" true (List.assoc_opt "test_signal" json = Some (`Bool false)))

(* A delivery the connection's condition refuses is still evidence, and a later
   retry of it does not start work the first arrival did not. *)
let kept_deliveries_are_retained_and_never_offered () = with_inbox (fun ~base_path:_ config ->
  let refused = S.Sender (Named "refused") in
  let kept, _ = stored (admit ~handoff:S.Keep config refused) in
  let wanted, _ = stored (admit config (S.Sender (Named "wanted"))) in
  let _, again = stored (admit config refused) in
  check bool "the retry is known" true (again = S.Already_retained { attempt = 2 });
  let offered = ref [] in
  S.drain ~config ~accept:(fun row -> offered := row.S.event_id :: !offered; Ok ()) |> ok;
  check (list string) "only the wanted delivery is offered" [wanted.event_id] !offered;
  let row, _ = read config kept.event_id in
  check string "the refused one keeps its receipt" kept.receipt row.S.receipt)

let named_deliveries_are_retried_once () = with_inbox (fun ~base_path:_ config ->
  let named = S.Sender (Named "sender-42") in
  let first, a = stored (admit config named) in
  let again, b = stored (admit config named) in
  check bool "a retry names the first event" true
    (a = S.Retained && b = S.Already_retained { attempt = 2 } && String.equal first.event_id again.event_id);
  check int "the retry is an attempt of that event" 2
    (List.length (S.recent_attempts ~config ~row:first ~limit:10 |> ok));
  check bool "different content under the same ID conflicts" true
    (match admit ~body:{|{"status":"changed"}|} config named with
     | Error S.Conflicting_delivery -> true
     | Ok _ | Error (S.Other_format _ | Storage_error _) -> false);
  let _, json = receipt config first.event_id in
  check bool "the receipt names the sender's ID" true
    (List.assoc_opt "delivery_id" json = Some (`String "sender-42"));
  (* #59800 review: a sender may choose an ID that looks like one masc once
     made up for an unnamed arrival. Sender IDs are compared only with
     sender IDs, so neither arrival can be taken for the other. *)
  let _, c = stored (admit config (S.Sender (Named ("arrival:" ^ Random_id.uuid_v7 ())))) in
  let _, d = stored (admit config (S.Sender Unnamed)) in
  check bool "a look-alike sender ID and an unnamed arrival are both new" true
    (c = S.Retained && d = S.Retained))

(* A name from [event_key] stands for the declared fields, so the sender's next
   try may carry another body. *)
let repeats_by_name_may_have_other_bytes () = with_inbox (fun ~base_path config ->
  let named = S.Sender (Named "event_key of one event") in
  let arrive config sent =
    stored (admit ~repeat:S.Same_name ~body:(Printf.sprintf {|{"sent":%d}|} sent) config named) in
  let first, a = arrive config 1 in
  (* As after a restart, only the file knows the name. *)
  let again, b = arrive (Workspace.default_config base_path) 2 in
  check bool "the second arrival is the first event" true
    (a = S.Retained && b = S.Already_retained { attempt = 2 } && String.equal first.event_id again.event_id);
  check int "it is an attempt of that event" 2
    (List.length (S.recent_attempts ~config ~row:first ~limit:10 |> ok));
  check string "the event keeps its first body" {|{"sent":1}|} (snd (read config first.event_id));
  let offered = ref [] in
  S.drain ~config ~accept:(fun row -> offered := row.S.event_id :: !offered; Ok ()) |> ok;
  check (list string) "and is offered once" [first.event_id] !offered;
  List.iter (fun (label, origin) ->
    check bool label true
      (match S.admit ~config ~origin ~observed_at:1_700_000_000. ~source:named ~repeat:S.Same_name
               ~context:Lane_webhook_wire.Plain ~handoff:S.Offer ~body:{|{"sent":3}|} with
       | Error S.Conflicting_delivery -> true
       | Ok _ | Error (S.Other_format _ | Storage_error _) -> false))
    [ "the name does not reach another output", { (origin ()) with S.output_id = "other" };
      "nor another owner", { (origin ()) with S.principal_fingerprint = "other" } ])

(* The previous inbox has been discarded as required, but Activity retains
   a link for installation / receive / sender-42. A retry in the new inbox
   must not attach the new receipt to that earlier event. *)
let retry_after_inbox_cut () = with_inbox (fun ~base_path:_ config ->
  let earlier = "webhook:bda597e49580c223f404e53ca64cecbe36eaabecf7085ca60e7cd7aacf961f73" in
  let named = S.Sender (Named "sender-42") in
  let first, a = stored (admit config named) in
  let retry, b = stored (admit config named) in
  check bool "retained and redelivered once in the current inbox" true
    (a = S.Retained && b = S.Already_retained { attempt = 2 } && first.event_id = retry.event_id);
  let previous = S.owned_body ~config ~access:Lane_addon_sources.Operator_configuration
      ~event_id:earlier |> Result.map_error S.body_unread_to_string |> ok in
  check bool "old activity cannot name a new receipt" true (Option.is_none previous))

let test_signals_keep_no_delivery () = with_inbox (fun ~base_path:_ config ->
  let first, _ = stored (admit config S.Test_signal) in
  let second, _ = stored (admit config S.Test_signal) in
  check bool "each test signal is its own event" true (first.event_id <> second.event_id);
  let row, json = receipt config first.event_id in
  check bool "the row is a test signal" true (row.S.source = S.Test_signal);
  check bool "the receipt marks the test signal" true (List.assoc_opt "test_signal" json = Some (`Bool true));
  check bool "and names no delivery ID" true (List.assoc_opt "delivery_id" json = Some `Null))

let cloud_events_name_their_delivery () = with_inbox (fun ~base_path:_ config ->
  let body = {|{"specversion":"1.0","id":"01","source":"/show","type":"door.opened","data":{"tickets":0}}|} in
  let context, _ =
    Lane_webhook_cloudevent.decode ~allow_binary:false
      ~headers:["Content-Type","application/cloudevents+json"] ~body |> ok in
  let admit_event source =
    admit ~protocol:C.Cloudevents_v1 ~context:(Lane_webhook_wire.Cloud_event context) ~body config source in
  let refused source = match admit_event source with
    | Error (S.Storage_error _) -> true
    | Ok _ | Error (S.Conflicting_delivery | Other_format _) -> false in
  check bool "a CloudEvent arrival is never unnamed" true (refused (S.Sender Unnamed));
  check bool "nor named by another ID" true (refused (S.Sender (Named "other")));
  let named, _ = stored (admit_event (S.Sender (Named (Lane_webhook_cloudevent.delivery_id context)))) in
  let signal, _ = stored (admit_event S.Test_signal) in
  check bool "a test signal is another event" true (named.event_id <> signal.event_id);
  let row, json = receipt config signal.event_id in
  check bool "a CloudEvent test signal reads back" true (row.S.source = S.Test_signal);
  check bool "with its data" true
    (match List.assoc_opt "payload" json with
     | Some payload -> Yojson.Safe.equal (Yojson.Safe.Util.member "data" payload) (`Assoc ["tickets", `Int 0])
     | None -> false))

(* The body alone does not say which GitHub event it is. The inbox keeps the
   name the sender gave, binds it to the row, and hands it on with the body. *)
let github_events_are_kept () = with_inbox (fun ~base_path:_ config ->
  let event name = match Lane_webhook_github_event.restore name with
    | Ok event -> Lane_webhook_wire.Github_event event
    | Error detail -> fail detail in
  let body = {|{"action":"opened","number":7}|} in
  let admit_github ?(context = event "pull_request") source =
    admit ~protocol:C.Github_v1 ~context ~body config source in
  let refused = function
    | Error (S.Storage_error _) -> true
    | Ok _ | Error (S.Conflicting_delivery | Other_format _) -> false in
  let row, _ = stored (admit_github (S.Sender (Named "gh-1"))) in
  let _, json = receipt config row.event_id in
  check (option string) "the receipt names the event" (Some "pull_request")
    (Option.map Yojson.Safe.Util.to_string (List.assoc_opt "github_event" json));
  let custom = "vendor.pull_request" in
  let other, _ = stored (admit_github ~context:(event custom) (S.Sender (Named "custom"))) in
  let _, json = receipt config other.event_id in
  check (option string) "an extension keeps its own name" (Some custom)
    (Option.map Yojson.Safe.Util.to_string (List.assoc_opt "github_event" json));
  check bool "two non-PR event names are not interchangeable" true
    (match admit_github ~context:(event "pull_request_review") (S.Sender (Named "custom")) with
     | Error S.Conflicting_delivery -> true
     | Ok _ | Error (S.Other_format _ | Storage_error _) -> false);
  check bool "a redelivery naming another event conflicts" true
    (match admit_github ~context:(event "issues") (S.Sender (Named "gh-1")) with
     | Error S.Conflicting_delivery -> true
     | Ok _ | Error (S.Other_format _ | Storage_error _) -> false);
  check bool "a GitHub arrival always names its event" true
    (refused (admit_github ~context:Lane_webhook_wire.Plain (S.Sender (Named "gh-2"))));
  check bool "a test signal names none" true
    (refused (admit_github S.Test_signal));
  let signal, _ = stored (admit_github ~context:Lane_webhook_wire.Plain S.Test_signal) in
  let _, json = receipt config signal.event_id in
  check bool "nor does its receipt" true (Option.is_none (List.assoc_opt "github_event" json));
  sql (S.database_path config)
    (Printf.sprintf "UPDATE observations SET github_event='push' WHERE event='%s'" row.event_id);
  check bool "a stored event cannot change" true
    (Result.is_error (S.owned_body ~config ~access:Lane_addon_sources.Operator_configuration
       ~event_id:row.event_id)))

let stored_source_is_bound () = with_inbox (fun ~base_path config ->
  let unnamed, _ = stored (admit config (S.Sender Unnamed)) in
  let named, _ = stored (admit config (S.Sender (Named "sender-7"))) in
  let path = S.database_path config in
  sql path (Printf.sprintf "UPDATE observations SET test_signal=1 WHERE event='%s'" unnamed.event_id);
  sql path (Printf.sprintf "UPDATE observations SET delivery=NULL WHERE event='%s'" named.event_id);
  List.iter (fun (what, event_id) ->
    match S.owned_body ~config ~access:Lane_addon_sources.Operator_configuration ~event_id with
    | Error unread ->
        check string what "stored webhook receipt does not match its original bytes and origin"
          (S.body_unread_to_string unread)
    | Ok _ -> fail (what ^ " was read"))
    ["an arrival changed into a test signal", unnamed.event_id;
     "a named arrival that lost its delivery", named.event_id];
  match preflight ~base_path with
  | Ok { D.rows = 2; refused = 2; _ } -> ()
  | Ok report -> failf "rows %d refused %d" report.D.rows report.D.refused
  | Error detail -> fail detail)

(* A build reads only the inbox format it writes. An inbox an earlier build
   wrote is refused as a whole, never read in part or converted. *)
let other_formats_are_refused () =
  List.iter (fun version -> with_inbox (fun ~base_path config ->
    let path = S.database_path config in
    sql path (Printf.sprintf
      "CREATE TABLE observations(sequence INTEGER PRIMARY KEY); PRAGMA user_version=%Ld;" version);
    Unix.chmod path 0o600;
    let bytes () = In_channel.with_open_bin path In_channel.input_all in
    let before = bytes () in
    check bool "an arrival is not retained in it" true
      (match admit config (S.Sender Unnamed) with
       | Error (S.Other_format found) -> Int64.equal found version
       | Ok _ | Error (S.Conflicting_delivery | Storage_error _) -> false);
    check bool "its receipts are not read" true
      (Result.is_error (S.owned_body ~config ~access:Lane_addon_sources.Operator_configuration
         ~event_id:("webhook:" ^ String.make 64 'a')));
    check bool "nothing in it is handed on" true (Result.is_error (S.drain ~config ~accept:(fun _ -> Ok ())));
    check bool "pruning refuses the earlier format" true
      (match S.prune_settled ~config ~retention_days:1 ~unread:nothing_unread with
       | Error (S.Other_format found) -> Int64.equal found version
       | Ok _ | Error (S.Conflicting_delivery | Storage_error _) -> false);
    check string "the file is left as it was" before (bytes ());
    match preflight ~base_path with
    | Ok { D.rows = 1; refused = 1; first_refusal = Some detail } ->
        check bool "the refusal names the file and its format" true
          (String.starts_with
             ~prefix:(Printf.sprintf "%s: the webhook inbox is in stored format %Ld" path version) detail)
    | Ok report -> failf "rows %d refused %d" report.D.rows report.D.refused
    | Error detail -> fail detail))
    [1L; 2L; 3L]

let preflight_reads_every_arrival () = with_inbox (fun ~base_path config ->
  let counts () = match preflight ~base_path with
    | Ok report -> report.D.rows, report.D.refused
    | Error detail -> fail detail in
  check (pair int int) "no inbox has no rows" (0, 0) (counts ());
  check bool "reading creates no inbox" false (Sys.file_exists (S.database_path config));
  List.iter (fun source -> ignore (stored (admit config source)))
    [S.Sender (Named "sender-1"); S.Sender Unnamed; S.Test_signal];
  check (pair int int) "every arrival is read" (3, 0) (counts ()))

let prune_settled_preserves_pending_and_vacuums () = with_inbox (fun ~base_path:_ config ->
  let path = S.database_path config in
  check int "missing inbox is a no-op" 0 (prune config);
  check bool "pruning creates no inbox" false (Sys.file_exists path);
  let now = Time_compat.now () in
  let old_at = now -. Masc_time_constants.days_to_seconds 2 in
  let old_retry_at = old_at +. 10. in
  let old_settled, _ = stored (admit ~observed_at:old_at config (S.Sender (Named "old-settled"))) in
  ignore (stored (admit ~observed_at:old_retry_at config (S.Sender (Named "old-settled"))));
  let old_pending, _ = stored (admit ~observed_at:old_at config (S.Sender (Named "old-pending"))) in
  ignore (stored (admit ~observed_at:old_retry_at config (S.Sender (Named "old-pending"))));
  let old_fresh_retry, _ = stored (admit ~observed_at:old_at config (S.Sender (Named "old-fresh-retry"))) in
  ignore (stored (admit ~observed_at:now config (S.Sender (Named "old-fresh-retry"))));
  let fresh_settled, _ = stored (admit ~observed_at:now config (S.Sender (Named "fresh-settled"))) in
  check (list (option string)) "new inbox uses incremental auto_vacuum (2)"
    [Some "2"] (query_column path "PRAGMA auto_vacuum");
  List.iter (fun (row : S.row) ->
    sql path (Printf.sprintf "UPDATE observations SET accepted=1 WHERE event='%s'" row.event_id))
    [old_settled; old_fresh_retry; fresh_settled];
  List.iter (fun (row : S.row) ->
    sql path (Printf.sprintf
      "INSERT INTO keeper_receivers(event,keeper,principal) VALUES('%s','k1','p1')" row.event_id))
    [old_settled; old_pending; old_fresh_retry; fresh_settled];
  check int "retention_days = 0 is a no-op" 0 (prune ~days:0 config);
  check int "negative retention_days is a no-op" 0 (prune ~days:(-1) config);
  check (list (option string)) "disabled retention leaves every observation"
    [Some "4"] (query_column path "SELECT count(*) FROM observations");
  check int "old settled observation and its receiver and redelivery are pruned" 3 (prune config);
  let expected_events =
    List.sort String.compare [old_pending.event_id; old_fresh_retry.event_id; fresh_settled.event_id]
    |> List.map Option.some
  in
  check (list (option string)) "pending, fresh-retry, and fresh observations survive"
    expected_events (query_column path "SELECT event FROM observations ORDER BY event");
  check (list (option string)) "surviving receivers stay intact"
    [Some "3"] (query_column path "SELECT count(*) FROM keeper_receivers");
  check (list (option string)) "surviving redeliveries stay intact"
    [Some "2"] (query_column path "SELECT count(*) FROM redeliveries");
  check (list (option string)) "old pending row remains unaccepted"
    [Some "0"]
    (query_column path
       (Printf.sprintf "SELECT accepted FROM observations WHERE event='%s'" old_pending.event_id));
  ignore (read config old_pending.event_id))

(* The daily pass keeps a webhook for the days saved in runtime.toml, and a day
   when none is saved. *)
let the_daily_pass_keeps_the_saved_days () = with_inbox (fun ~base_path:_ config ->
  let arrived days =
    let observed_at = Time_compat.now () -. Masc_time_constants.days_to_seconds days in
    let row, _ = stored (admit ~observed_at ~handoff:S.Keep config (S.Sender Unnamed)) in
    row.event_id in
  let four_days = arrived 4 in
  let two_days = arrived 2 in
  let today = arrived 0 in
  let pass saved =
    Masc_test_deps.with_file_owned_values saved (fun () ->
      Server_retention.prune_webhook_inbox config);
    List.filter (fun event_id ->
      Option.is_some (stored_body config event_id)) [four_days; two_days; today] in
  check (list string) "three days are saved" [two_days; today]
    (pass [File_setting.webhook_retention_days.store_name, "3"]);
  check (list string) "nothing is saved" [today] (pass []))

(* A Keeper can be away for longer than a webhook is kept. The daily pass
   leaves the webhooks that wait in a queue and the one an open radio panel
   reads, and removes them once the turn or the panel has ended. A queue that
   cannot be read does not say what waits in it, so everything given to that
   Keeper stays. An inbox from before [settled_observations_at] is searched in
   another way, for the same webhooks. *)
let the_daily_pass_waits_for_the_keepers ~settled_index () = with_inbox (fun ~base_path config ->
  let module Queue = Keeper_event_queue_persistence in
  let now = Time_compat.now () in
  let observed_at = now -. Masc_time_constants.days_to_seconds 2 in
  let grant keeper_name =
    let row, _ = stored (admit ~observed_at config (S.Sender Unnamed)) in
    let event = ok (S.envelope row) in
    ok (S.grant_keeper ~config ~keeper:keeper_name ~principal_at_selection:"principal" event);
    row, event in
  let give keeper_name =
    let row, event = grant keeper_name in
    let stimulus =
      Patchbay_keeper_delivery.keeper_event_stimulus ~now ~wake:Patchbay_first_class.Wake_carry
        ~operator_authority:true ~outcome:None event in
    (match ok (Queue.enqueue_stimulus_once_result ~already_delivered:(fun () -> Ok false)
                 ~base_path ~keeper_name stimulus) with
     | Queue.Enqueued -> ()
     | Already_present -> fail "a new webhook was in the queue before");
    row.event_id in
  let end_turn keeper_name =
    let selections = ok (Queue.pending_selections_result ~base_path ~keeper_name) in
    ok (Queue.ack_all_pending_result ~base_path ~keeper_name ~selections ()) in
  let panels =
    panel_ok (Panels.open_store ~directory:(Common.masc_dir_from_base_path ~base_path)) in
  let invite keeper =
    let row, _ = grant keeper in
    let invitation : Keeper_fork.input =
      { keeper; trace = "lifetime"; parent = "turn"; task = None; basis = None;
        persona = "persona"; route = "lane"; subject = "Talk on the show"; context = "context";
        source = Panel { installation = "studio"; output = "panel"; event = row.event_id;
                         channel_id = "main"; thread = "show"; ask = "ask"; revision = "context" } } in
    match panel_ok (Panels.submit panels ~now invitation) with
    | Panels.Created panel -> row.event_id, panel
    | Panels.Existing _ -> fail "a new webhook had a panel before" in
  let end_panel panel =
    let ended = panel_ok (Panels.change panels ~now panel Panels.Cancel) in
    match Panels.receipt ended with
    | Some receipt ->
        ignore (panel_ok (Panels.change panels ~now ended (Panels.Acknowledge receipt)) : Panels.row)
    | None -> fail "the ended panel has no receipt" in
  let waiting = give "away" and taken = give "present" and unknown = give "damaged" in
  let on_air, panel = invite "guest" in
  hand_over config;
  end_turn "present";
  if not settled_index then sql (S.database_path config) "DROP INDEX settled_observations_at";
  let queue_file = List.fold_left Filename.concat (Common.keepers_runtime_dir_of_base ~base_path)
      ["damaged"; Queue.snapshot_filename] in
  Out_channel.with_open_text queue_file (fun out -> output_string out "{not a queue");
  let pass () =
    Server_retention.prune_webhook_inbox config;
    List.filter (fun event_id -> Option.is_some (stored_body config event_id))
      [waiting; taken; unknown; on_air] in
  check (list string) "only the webhook whose turn has ended is removed" [waiting; unknown; on_air]
    (pass ());
  end_turn "away";
  end_panel panel;
  check (list string) "the next ones follow their turn and their panel" [unknown] (pass ()))

(* A webhook can be handed over while a prune reads the queues, after the queue
   that it goes to was read. *)
let a_late_handover_survives_the_prune () = with_inbox (fun ~base_path:_ config ->
  let observed_at = Time_compat.now () -. Masc_time_constants.days_to_seconds 2 in
  let arrive handoff =
    let row, _ = stored (admit ~observed_at ~handoff config (S.Sender Unnamed)) in
    row.event_id in
  let settled = arrive S.Keep in
  let late = arrive S.Offer in
  let kept event_id = Option.is_some (stored_body config event_id) in
  let removed = prune config ~unread:(fun () -> hand_over config; nothing_unread ()) in
  check int "the webhook before it is removed" 1 removed;
  check (pair bool bool) "the one handed over meanwhile stays" (false, true) (kept settled, kept late);
  check int "and goes with the next prune" 1 (prune config);
  check bool "when no Keeper has it left to read" false (kept late))

(* The first write cannot commit while a reader holds the file. A cancelled
   caller waits for its system thread to end, so an arrival that waited inside
   SQLite would leave only when SQLite gave up, five seconds later, and by then
   the first write would have failed as well. *)
let arrivals_wait_for_one_another_outside_sqlite () = with_inbox (fun ~base_path:_ config ->
  let path = S.database_path config in
  let named name = admit config (S.Sender (Named name)) in
  ignore (stored (named "before"));
  let reader = Sqlite3.db_open ~mode:`NO_CREATE path in
  let read_step statement =
    if not (Sqlite3.Rc.is_success (Sqlite3.exec reader statement)) then fail (Sqlite3.errmsg reader) in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close reader : bool)) (fun () ->
    Eio_main.run (fun env ->
      read_step "BEGIN; SELECT count(*) FROM observations";
      Eio.Switch.run (fun sw ->
        let first = Eio.Fiber.fork_promise ~sw (fun () -> named "first") in
        (* SQLite keeps this file from a transaction's first write to its end. *)
        while not (Sys.file_exists (path ^ "-journal") || Eio.Promise.is_resolved first) do
          Eio.Time.sleep env#clock 0.001
        done;
        let asked_at = Eio.Time.now env#clock in
        Eio.Fiber.first
          (fun () -> ignore (named "cancelled" : (S.row * S.acceptance, S.error) result))
          (fun () -> ());
        check bool "the cancelled arrival left before SQLite would give up" true
          (Eio.Time.now env#clock -. asked_at < 2.0);
        check bool "the first write still waits for the reader" false (Eio.Promise.is_resolved first);
        read_step "COMMIT";
        let _, acceptance = stored (Eio.Promise.await_exn first) in
        check bool "the first arrival is retained" true (acceptance = S.Retained))));
  ignore (stored (named "after"));
  check (list (option string)) "the cancelled arrival wrote nothing and left the line open"
    [Some "before"; Some "first"; Some "after"]
    (query_column path "SELECT delivery FROM observations ORDER BY sequence"))

(* The preflight reads the inbox beside a live server. SQLite refuses an
   arrival that has waited five seconds for a reader, so nothing may hold the
   file from one row to the next. *)
let arrivals_are_stored_while_the_inbox_is_read () = with_inbox (fun ~base_path config ->
  let arrive name = fst (stored (admit config (S.Sender (Named name)))) in
  ignore (arrive "first" : S.row);
  let last = arrive "last" in
  let readable = S.inspect ~base_path ~init:[] ~f:(fun seen verdict ->
    if List.is_empty seen then begin
      ignore (arrive "meanwhile" : S.row);
      sql (S.database_path config)
        (Printf.sprintf "UPDATE observations SET delivery=NULL WHERE event='%s'" last.event_id)
    end;
    Result.is_ok verdict :: seen) |> ok in
  check (list bool) "the rows behind the first are read as they are by then"
    [true; false; true] (List.rev readable))

(* Settled rows as an inbox in use holds them. A prune looks only at their age
   and state. *)
let fill ?(body_expr = "x'7b7d'") config ~count ~at =
  sql (S.database_path config) (Printf.sprintf
    {|WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<%d)
      INSERT INTO observations(event,run,installation,binding,output,authority,configuration,
        principal,protocol,body,body_digest,revision,receipt,at,test_signal,accepted)
      SELECT hex(randomblob(16)),'run','installation','receive','received','authority','configuration',
        'principal','masc_v1',%s,'digest',hex(randomblob(16)),hex(randomblob(16)),%.1f,0,1 FROM n|}
    count body_expr at)

let arrivals_are_stored_while_old_rows_are_pruned () = with_inbox (fun ~base_path:_ config ->
  let path = S.database_path config in
  let day = Masc_time_constants.days_to_seconds 1 in
  let now = Time_compat.now () in
  let arrive name = ignore (stored (admit ~observed_at:now config (S.Sender (Named name)))) in
  let rows condition =
    match query_column path ("SELECT count(*) FROM observations WHERE " ^ condition) with
    | [Some count] -> int_of_string count
    | _ -> fail "the inbox gave no count" in
  let old = Printf.sprintf "at<%.1f" (now -. day) in
  arrive "recent";
  hand_over config;
  fill config ~count:200 ~at:(now -. (2. *. day));
  (* More recent rows than one step looks at, and old ones behind them. *)
  fill config ~count:600 ~at:(now -. (day /. 2.));
  fill config ~count:1_000 ~at:(now -. (2. *. day));
  let reader = Sqlite3.db_open ~mode:`NO_CREATE path in
  let read_step statement =
    if not (Sqlite3.Rc.is_success (Sqlite3.exec reader statement)) then fail (Sqlite3.errmsg reader) in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close reader : bool)) (fun () ->
    read_step "BEGIN; SELECT count(*) FROM observations";
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      let prune = Eio.Fiber.fork_promise ~sw (fun () -> prune config) in
      (* Once this file is there, the first step is writing. It cannot commit
         before the reader is done, so the arrival comes in the middle of it. *)
      while not (Sys.file_exists (path ^ "-journal") || Eio.Promise.is_resolved prune) do
        Eio.Time.sleep env#clock 0.001
      done;
      let old_when_stored = Eio.Fiber.fork_promise ~sw (fun () -> arrive "meanwhile"; rows old) in
      read_step "COMMIT";
      (* Step 1 prunes 500 expired rows directly via settled_observations_at,
         leaving 700 of the 1,200 expired rows when the arrival commits. *)
      check int "the arrival waited for the first step only" 700
        (Eio.Promise.await_exn old_when_stored);
      let removed = Eio.Promise.await_exn prune in
      check (pair int int) "every old row is removed" (1_200, 0) (removed, rows old))));
  check int "and no other row is" 602 (rows "1"))

let settled_index_used_on_fresh_and_skipped_on_legacy_dbs () = with_inbox (fun ~base_path:_ config ->
  let path = S.database_path config in
  let day = Masc_time_constants.days_to_seconds 1 in
  let now = Time_compat.now () in
  ignore (stored (admit ~observed_at:now config (S.Sender (Named "fresh"))));
  hand_over config;
  let has_settled_index () =
    query_column path
      "SELECT name FROM sqlite_master WHERE type='index' AND name='settled_observations_at'"
  in
  check (list (option string)) "fresh inbox creates settled_observations_at"
    [Some "settled_observations_at"] (has_settled_index ());
  let plan = query_plan_details path
    (Printf.sprintf
       "SELECT sequence, event, at FROM observations \
        WHERE accepted=1 AND at < %.1f AND sequence<100 \
        ORDER BY at ASC, sequence ASC LIMIT 500"
       (now -. day)) in
  check bool "prune query uses settled_observations_at index" true
    (List.exists (fun line -> String_util.contains_substring line "settled_observations_at") plan);
  (* Simulate an existing large format-4 inbox without settled_observations_at.
     Live prune must fall back to bounded sequence chunks without taking a
     full-table DDL write lock, while still reclaiming freed pages. *)
  sql path "DROP INDEX settled_observations_at";
  check (list (option string)) "index removed for existing-db simulation" [] (has_settled_index ());
  let version_before = query_int path "PRAGMA user_version" in
  fill ~body_expr:"randomblob(32768)" config ~count:32 ~at:(now -. (2. *. day));
  let pages_before = query_int path "PRAGMA page_count" in
  check int "fallback prune removes expired rows" 32 (prune config);
  check (list (option string)) "live prune does not create settled_observations_at"
    [] (has_settled_index ());
  check int "user_version stays unchanged" version_before
    (query_int path "PRAGMA user_version");
  check int "fallback prune reclaims all freed pages" 0
    (query_int path "PRAGMA freelist_count");
  check bool "fallback prune reclaims more than 64 pages" true
    (pages_before - query_int path "PRAGMA page_count" > 64);
  check int "fresh row survives fallback prune" 1
    (query_int path "SELECT count(*) FROM observations");
  check int "second prune is a no-op" 0 (prune config))

(* Row [sequence = last] can have the earliest timestamp due to clock skew.
   Keeping [sequence = last] alive until the final step prevents SQLite from
   reusing a [sequence <= last] rowid for an arrival admitted mid-prune, even
   when that concurrent arrival is [Keep] with an expired timestamp. *)
let concurrent_expired_keep_arrival_survives_prune () = with_inbox (fun ~base_path:_ config ->
  let path = S.database_path config in
  let day = Masc_time_constants.days_to_seconds 1 in
  let now = Time_compat.now () in
  ignore (stored (admit ~observed_at:(now -. (2. *. day)) ~handoff:S.Keep
                    config (S.Sender (Named "first-old"))));
  fill config ~count:598 ~at:(now -. (2. *. day));
  (* Highest sequence at prune start (600), with the earliest [at] in the table. *)
  ignore (stored (admit ~observed_at:(now -. (3. *. day)) ~handoff:S.Keep
                    config (S.Sender (Named "oldest-at-tail"))));
  check int "tail row has sequence 600" 600 (query_int path "SELECT max(sequence) FROM observations");
  let reader = Sqlite3.db_open ~mode:`NO_CREATE path in
  let read_step statement =
    if not (Sqlite3.Rc.is_success (Sqlite3.exec reader statement)) then fail (Sqlite3.errmsg reader) in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close reader : bool)) (fun () ->
    read_step "BEGIN; SELECT count(*) FROM observations";
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      let prune = Eio.Fiber.fork_promise ~sw (fun () -> prune config) in
      while not (Sys.file_exists (path ^ "-journal") || Eio.Promise.is_resolved prune) do
        Eio.Time.sleep env#clock 0.001
      done;
      let arrival = Eio.Fiber.fork_promise ~sw (fun () ->
        let admitted =
          stored (admit ~observed_at:(now -. (2. *. day)) ~handoff:S.Keep
                    config (S.Sender (Named "meanwhile-expired-keep"))) in
        let rows_while_pruning = query_int path "SELECT count(*) FROM observations" in
        admitted, rows_while_pruning) in
      (* Let [arrival] park on [writers] before releasing the reader so it
         deterministically commits between step 1 and step 2. *)
      Eio.Fiber.yield ();
      read_step "COMMIT";
      let (meanwhile_row, acceptance), rows_while_pruning = Eio.Promise.await_exn arrival in
      check bool "concurrent arrival is retained" true (acceptance = S.Retained);
      check int "concurrent arrival ran between step 1 and step 2" 101 rows_while_pruning;
      let removed = Eio.Promise.await_exn prune in
      check int "only the 600 pre-existing rows are pruned" 600 removed;
      check int "the concurrent expired Keep arrival survives" 1
        (query_int path "SELECT count(*) FROM observations");
      check bool "concurrent arrival received sequence > 600" true
        (query_int path
           (Printf.sprintf "SELECT sequence FROM observations WHERE event='%s'" meanwhile_row.event_id)
         > 600);
      let stored_row, _ = read config meanwhile_row.event_id in
      check string "concurrent arrival receipt stays readable"
        meanwhile_row.receipt stored_row.S.receipt))))

let prune_settled_reclaims_more_than_64_freed_pages () = with_inbox (fun ~base_path:_ config ->
  let path = S.database_path config in
  let day = Masc_time_constants.days_to_seconds 1 in
  let now = Time_compat.now () in
  ignore (stored (admit ~observed_at:now ~handoff:S.Keep config (S.Sender (Named "keep-fresh"))));
  (* 32 rows x 32 KiB = 1 MiB (> 64 pages at both 4 KiB and 8 KiB page sizes). *)
  fill ~body_expr:"randomblob(32768)" config ~count:32 ~at:(now -. (2. *. day));
  let pages_before = query_int path "PRAGMA page_count" in
  let bytes_before = (Unix.stat path).Unix.st_size in
  check int "expired heavy rows are pruned" 32 (prune config);
  let freelist_after = query_int path "PRAGMA freelist_count" in
  let pages_after = query_int path "PRAGMA page_count" in
  let bytes_after = (Unix.stat path).Unix.st_size in
  check int "all freed pages are reclaimed in one prune" 0 freelist_after;
  check bool "more than 64 pages are reclaimed" true (pages_before - pages_after > 64);
  check bool "database file actually shrinks on disk" true (bytes_after < bytes_before);
  (* Leftover freelist pages are still reclaimed even when 0 rows expire. *)
  fill ~body_expr:"randomblob(32768)" config ~count:32 ~at:(now -. (day /. 2.));
  sql path (Printf.sprintf "DELETE FROM observations WHERE at < %.1f" (now -. 60.));
  check bool "manual delete left more than 64 freelist pages" true
    (query_int path "PRAGMA freelist_count" > 64);
  check int "no expired rows deleted" 0 (prune config);
  check int "leftover freelist pages are reclaimed on zero-delete prune" 0
    (query_int path "PRAGMA freelist_count");
  check int "fresh kept observation survives" 1
    (query_int path "SELECT count(*) FROM observations"))

let cases = [
  test_case "an unnamed arrival is a new event with no delivery ID" `Quick unnamed_arrivals_are_new_events;
  test_case "a sender's delivery ID is retained once" `Quick named_deliveries_are_retried_once;
  test_case "a repeat by the declared fields may have other bytes" `Quick
    repeats_by_name_may_have_other_bytes;
  test_case "a delivery its connection does not ask for is kept and never offered" `Quick
    kept_deliveries_are_retained_and_never_offered;
  test_case "an earlier inbox receipt stays retired" `Quick retry_after_inbox_cut;
  test_case "a test signal keeps no delivery ID" `Quick test_signals_keep_no_delivery;
  test_case "a CloudEvent names its delivery unless it is a test signal" `Quick cloud_events_name_their_delivery;
  test_case "a GitHub arrival keeps the event it names" `Quick github_events_are_kept;
  test_case "a stored row cannot change who named it" `Quick stored_source_is_bound;
  test_case "an inbox in another stored format is refused" `Quick other_formats_are_refused;
  test_case "the preflight reads every arrival" `Quick preflight_reads_every_arrival;
  test_case "arrivals wait for one another outside SQLite" `Quick
    arrivals_wait_for_one_another_outside_sqlite;
  test_case "an arrival is stored while the inbox is read" `Quick
    arrivals_are_stored_while_the_inbox_is_read;
  test_case "an arrival is stored while old rows are pruned" `Quick
    arrivals_are_stored_while_old_rows_are_pruned;
  test_case "pruning settled rows preserves pending work and enables incremental auto_vacuum" `Quick
    prune_settled_preserves_pending_and_vacuums;
  test_case "the daily pass keeps a webhook for the saved days" `Quick
    the_daily_pass_keeps_the_saved_days;
  test_case "the daily pass keeps a webhook that a Keeper has not read" `Quick
    (the_daily_pass_waits_for_the_keepers ~settled_index:true);
  test_case "the daily pass keeps it in an inbox without the settled index too" `Quick
    (the_daily_pass_waits_for_the_keepers ~settled_index:false);
  test_case "a webhook handed over during a prune is not removed by it" `Quick
    a_late_handover_survives_the_prune;
  test_case "settled_observations_at is used on fresh inboxes and avoided via chunk fallback on existing ones" `Quick
    settled_index_used_on_fresh_and_skipped_on_legacy_dbs;
  test_case "a concurrent expired Keep arrival survives an in-flight indexed prune" `Quick
    concurrent_expired_keep_arrival_survives_prune;
  test_case "pruning reclaims more than 64 freed pages and drains leftover freelist" `Quick
    prune_settled_reclaims_more_than_64_freed_pages;
]

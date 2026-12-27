(** The two readers of a Keeper's newest execution receipt,
    [Keeper_execution_receipt.latest_json] and [read_latest_receipt], take the
    receipt store's kept fact ([Dated_jsonl.newest_parsed_row]).

    This executable stands for the server: it says it is the one process that
    writes the stores before any test runs.

    What is pinned:

    1. Once read, the newest receipt comes from memory. Both readers answer
       with the day files gone, until the store is told of the removal.
    2. [Keeper_execution_receipt.append] moves the kept receipt.
    3. A last row that is not JSON is passed over by both readers.
    4. A store the strict read refuses: [read_latest_receipt] says it cannot
       be read, and [latest_json] reads it leniently, as it did before there
       was a fact.
    5. A [.jsonl] file whose name begins with a dot is not the store's. The
       lenient read took its rows; both readers now pass the file over.
    6. A kept receipt is answered without the fiber giving up its turn. *)

open Alcotest
open Masc
module Receipt = Keeper_execution_receipt

let keeper_name = "receipt-kept"

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "keeper_receipt_kept_" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () -> f (Workspace.default_config base_path))
;;

let receipt ~ended_at : Receipt.t =
  { Receipt.keeper_name
  ; trace_id = "trace-receipt-kept"
  ; turn_count = Some 7
  ; agent_core_turn_count = None
  ; current_task_id = None
  ; outcome = `Ok
  ; terminal_reason = Keeper_terminal_reason.Completed
  ; response_text_present = true
  ; completion_contract_result = Receipt.Completion_observation_unknown
  ; actionable_signal = None
  ; tool_surface = { Receipt.turn_lane = Keeper_agent_tool_surface.Lane_tool_optional }
  ; sandbox_kind = Keeper_types_profile_sandbox.Remote_ssh
  ; sandbox_root = None
  ; network_mode = Keeper_types_profile_sandbox.Network_none
  ; runtime_id = "runtime-1"
  ; runtime_selected_model = None
  ; runtime_attempt_count = 1
  ; runtime_lane_attempt_count = 1
  ; runtime_lane_evidence = None
  ; runtime_fallback_applied = false
  ; runtime_outcome = Receipt.Runtime_completed
  ; agent_core_internal_runtime_allowed = true
  ; degraded_retry_applied = None
  ; degraded_retry_deferred = None
  ; stop_reason = None
  ; error_kind = None
  ; error_message = None
  ; started_at = "2026-11-19T00:00:00Z"
  ; ended_at
  ; extra_system_context_digest = None
  ; extra_system_context_injected_size = None
  ; extra_system_context_computed_size = None
  }
;;

let first = "2026-11-19T00:00:01Z"
let second = "2026-11-19T00:00:02Z"
let store config = Keeper_types_support.keeper_execution_receipt_store config keeper_name

(* When the newest receipt ended, as each reader tells it. *)
let latest_json_ended_at config =
  Option.bind (Receipt.latest_json config keeper_name) (Json_util.assoc_string_opt "ended_at")
;;

let read_latest_ended_at config =
  match Receipt.read_latest_receipt config keeper_name with
  | Receipt.No_receipt -> Ok None
  | Receipt.Latest_receipt summary -> Ok (Some summary.Receipt.latest_ended_at)
  | Receipt.Latest_receipt_undecodable { field } -> Error ("undecodable field " ^ field)
  | Receipt.Receipt_store_unreadable error -> Error (Dated_jsonl.read_error_to_string error)
;;

let check_both_readers config label expected =
  check (option string) (label ^ " (latest_json)") expected (latest_json_ended_at config);
  check
    (result (option string) string)
    (label ^ " (read_latest_receipt)")
    (Ok expected)
    (read_latest_ended_at config)
;;

let remove_day_files config =
  let store = store config in
  Dated_jsonl.close store;
  let base_dir = Dated_jsonl.base_dir store in
  Array.iter
    (fun month ->
       let month_path = Filename.concat base_dir month in
       Array.iter
         (fun day -> Sys.remove (Filename.concat month_path day))
         (Sys.readdir month_path))
    (Sys.readdir base_dir)
;;

(* The second answers have to come from memory: the files they would read
   are gone. Once the store is told of a removal the readers read the files
   again and find no receipt. *)
let test_a_kept_receipt_is_read_without_the_files () =
  with_workspace (fun config ->
    Receipt.append config (receipt ~ended_at:first);
    check_both_readers config "the receipt" (Some first);
    remove_day_files config;
    check_both_readers config "again with the files gone" (Some first);
    Dated_jsonl.directories_removed ();
    check_both_readers config "once the removal is told" None)
;;

(* How many turns a fiber that is ready to run gets while [read] is called
   fifty times. Fibers of one domain take turns only where one of them
   waits, so a read that never waits gives the fiber beside it none. A read
   that asks the file system through Eio waits for a worker thread, and the
   fiber beside it runs. *)
let turns_of_a_fiber_beside read =
  Eio.Switch.run
  @@ fun sw ->
  let turns = ref 0 in
  let stop = ref false in
  Eio.Fiber.fork ~sw (fun () ->
    while not !stop do
      incr turns;
      Eio.Fiber.yield ()
    done);
  Eio.Fiber.yield ();
  let before = !turns in
  for _ = 1 to 50 do
    read ()
  done;
  let during = !turns - before in
  stop := true;
  during
;;

(* The server turns the Eio mutex guards on ([bin/main_eio.ml]), and then a
   store's handle is fetched under an [Eio.Mutex]. The reads below go the way
   the server's do. *)
let with_the_servers_guards f =
  Eio_guard.enable ();
  Fun.protect ~finally:Eio_guard.disable f
;;

(* Opening the store used to look whether the keepers directory was there,
   through Eio, on every read. *)
let test_a_kept_receipt_is_answered_without_waiting () =
  with_workspace (fun config ->
    with_the_servers_guards
    @@ fun () ->
    Receipt.append config (receipt ~ended_at:first);
    check_both_readers config "read and kept" (Some first);
    check
      int
      "the fiber beside got no turn"
      0
      (turns_of_a_fiber_beside (fun () -> check_both_readers config "held" (Some first))))
;;

(* The append of a receipt moves the kept one, with no read of the files in
   between. *)
let test_observation_stays_with_its_row () =
  with_workspace (fun config ->
    let empty = Receipt.observe_latest config keeper_name in
    Receipt.append config (receipt ~ended_at:first);
    let held = Receipt.observe_latest config keeper_name in
    Receipt.append config (receipt ~ended_at:second);
    (match empty.row, Receipt.diagnosis empty with
     | None, Receipt.No_receipt -> ()
     | _ -> fail "a later append filled an empty observation");
    match held.row, Receipt.diagnosis held with
    | Some row, Receipt.Latest_receipt summary ->
      check (option string) "source receipt" (Some first)
        (Json_util.assoc_string_opt "ended_at" row.json);
      check string "diagnosis" first summary.latest_ended_at;
      check bool "both projections share one lane decode" true
        (Lazy.force row.lane == summary.latest_runtime_lane)
    | _ -> fail "the first receipt was not captured")
;;

let test_an_appended_receipt_replaces_the_kept_one () =
  with_workspace (fun config ->
    Receipt.append config (receipt ~ended_at:first);
    check_both_readers config "the first receipt" (Some first);
    Receipt.append config (receipt ~ended_at:second);
    remove_day_files config;
    check_both_readers config "the appended receipt, with the files gone" (Some second))
;;

(* A row cut short after the newest receipt. Both readers pass it over and
   give the receipt before it, and that receipt is then kept. *)
let test_a_last_row_that_is_not_json_is_passed_over () =
  with_workspace (fun config ->
    Receipt.append config (receipt ~ended_at:first);
    let location =
      Keeper_types_support.keeper_store_location
        config
        keeper_name
        Dated_jsonl.Store.Keeper.Execution_receipts
    in
    Out_channel.with_open_gen
      [ Open_wronly; Open_append; Open_binary ]
      0o644
      (Dated_jsonl.Store.dated_path_now location).Dated_jsonl.Store.path
      (fun channel -> output_string channel "{\"outcome\": \n");
    check_both_readers config "the receipt before the cut row" (Some first);
    remove_day_files config;
    check_both_readers config "kept, with the files gone" (Some first))
;;

(* A name beside the months that the layout does not make. The strict read
   refuses the store, so nothing is kept: the two readers answer as they did
   before there was a fact, and read the store once the name is gone. *)
let test_a_store_the_strict_read_refuses () =
  with_workspace (fun config ->
    Receipt.append config (receipt ~ended_at:first);
    let foreign = Filename.concat (Dated_jsonl.base_dir (store config)) "notes.txt" in
    Out_channel.with_open_text foreign (fun channel -> output_string channel "not a month");
    (match Receipt.read_latest_receipt config keeper_name with
     | Receipt.Receipt_store_unreadable _ -> ()
     | Receipt.No_receipt | Receipt.Latest_receipt _ | Receipt.Latest_receipt_undecodable _ ->
       fail "read_latest_receipt read a store the strict read refuses");
    check
      (option string)
      "latest_json reads it leniently"
      (Some first)
      (latest_json_ended_at config);
    let captured = Receipt.observe_latest config keeper_name in
    Sys.remove foreign;
    (match captured.row, Receipt.diagnosis captured with
     | Some row, Receipt.Receipt_store_unreadable _ ->
       check (option string) "lenient evidence and strict refusal coexist"
         (Some first) (Json_util.assoc_string_opt "ended_at" row.json)
     | _ -> fail "a later repair erased the refusal or lost the source row");
    check_both_readers config "once the name is gone" (Some first))
;;

(* A later month holding one file, [._01.jsonl], with a receipt row in it. The
   store's layout makes no such name. *)
let test_a_dot_file_is_not_the_stores () =
  with_workspace (fun config ->
    Receipt.append config (receipt ~ended_at:first);
    let later_month = Filename.concat (Dated_jsonl.base_dir (store config)) "2099-01" in
    Unix.mkdir later_month 0o755;
    Out_channel.with_open_text (Filename.concat later_month "._01.jsonl") (fun channel ->
      output_string
        channel
        (Yojson.Safe.to_string (Receipt.to_json (receipt ~ended_at:second)) ^ "\n"));
    check_both_readers config "the store's own receipt" (Some first))
;;

let with_append_guard guard run =
  Dated_jsonl.set_append_guard guard;
  Fun.protect ~finally:(fun () -> Dated_jsonl.set_append_guard (fun append -> append ())) run
;;

let read_one path =
  match In_channel.with_open_text path In_channel.input_lines with
  | [row] -> Yojson.Safe.from_string row
  | rows -> failf "expected one row in %s, got %d" path (List.length rows)
;;

let test_midnight () =
  with_workspace @@ fun config ->
  let midnight = Float.floor (Unix.gettimeofday () /. 86400.) *. 86400. in
  let append_at ts ended_at =
    let paths = ref [] in
    ignore
      (Receipt.append_notifying_commit ~ts config (receipt ~ended_at)
         ~on_committed:(fun path -> paths := path :: !paths)
       : Receipt.operator_disposition);
    match !paths with
    | [path] -> path
    | _ -> fail "expected one commit"
  in
  let before = append_at (midnight -. 0.5) first in
  let after = append_at (midnight +. 0.5) second in
  check bool "distinct days" true (before <> after);
  List.iter (fun (path, ended_at) ->
    check (option string) "linked receipt" (Some ended_at)
      (Json_util.assoc_string_opt "ended_at" (read_one path)))
    [before, first; after, second]
;;

let append_with_gap config ~on_committed ~on_appended =
  let row = receipt ~ended_at:first in
  Keeper_agent_run_receipt_append.append_with_coverage_gap ~config ~receipt:row
    ~keeper_name ~trace_id:row.trace_id ~on_committed ~on_appended
;;

let test_guard_declines () =
  with_workspace @@ fun config ->
  let confirmed = ref false and notified = ref false in
  let outcome = with_append_guard (fun _ -> ()) (fun () ->
    append_with_gap config ~on_committed:(fun _ -> confirmed := true)
      ~on_appended:(fun () -> notified := true)) in
  check bool "decline reaches caller" true (Result.is_error outcome);
  check bool "no commit" false !confirmed;
  check bool "no receipt event" false !notified;
  check_both_readers config "no receipt" None
;;

let test_manifest_failure () =
  with_workspace @@ fun config ->
  let outcome = append_with_gap config ~on_committed:ignore
      ~on_appended:(fun () -> failwith "manifest I/O") in
  check bool "receipt still published with healthy disposition" true
    (outcome = Ok (Receipt.Disp_pass, Receipt.Reason_healthy));
  check_both_readers config "confirmed receipt" (Some first)
;;

let test_append_notifying_commit_evaluates_disposition_once () =
  with_workspace @@ fun config ->
  Log.set_level Log.Info;
  let unmapped_metric = Keeper_metrics.(to_string ReceiptUnmappedDisposition) in
  let failures_metric = Keeper_metrics.(to_string ExecutionReceiptFailures) in
  let failure_labels =
    [ "keeper", keeper_name
    ; "site", Keeper_execution_receipt_failure_site.(to_label Unmapped_disposition)
    ]
  in
  let unmapped_before = Otel_metric_store.metric_value_or_zero unmapped_metric () in
  let failures_before =
    Otel_metric_store.metric_value_or_zero failures_metric ~labels:failure_labels ()
  in
  let since_seq = (Log.Ring.bounds ()).total - 1 in
  let row =
    { (receipt ~ended_at:first) with
      outcome = `Ok
    ; terminal_reason = Keeper_terminal_reason.Completed
    ; runtime_outcome = Receipt.Runtime_not_observed
    }
  in
  let disposition =
    Receipt.append_notifying_commit config row ~on_committed:ignore
  in
  check bool "append_notifying_commit returns the unmapped disposition" true
    (disposition = (Receipt.Disp_unknown, Receipt.Reason_unmapped_runtime_state));
  let unmapped_after = Otel_metric_store.metric_value_or_zero unmapped_metric () in
  let failures_after =
    Otel_metric_store.metric_value_or_zero failures_metric ~labels:failure_labels ()
  in
  check (float 0.0) "ReceiptUnmappedDisposition incremented once"
    (unmapped_before +. 1.0) unmapped_after;
  check (float 0.0) "ExecutionReceiptFailures incremented once"
    (failures_before +. 1.0) failures_after;
  let unmapped_warns =
    Log.Ring.recent ~since_seq ~module_filter:"Keeper" ~order:`Oldest_first ()
    |> List.filter (fun (entry : Log.Ring.entry) ->
      entry.level = Log.Warn
      && String.starts_with ~prefix:"operator_disposition: unmapped" entry.message)
  in
  check int "operator_disposition unmapped warning logged once" 1 (List.length unmapped_warns)
;;

let interrupted_receipt_path config (receipt : Receipt.t) =
  let module M = Keeper_runtime_manifest in
  let manifest = read_one (M.path_for_trace config ~keeper_name ~trace_id:receipt.trace_id) in
  match M.decode_persisted_row manifest with
  | Ok (M.Active_row row) ->
    check bool "finish" true (row.event = M.Turn_finished);
    check string "interrupted" "cancelled" row.status;
    check (option string) "observed runtime" (Some receipt.runtime_id) row.runtime_id;
    (match row.links.receipt_path with
     | Some path -> path
     | None -> fail "missing commit link")
  | Ok (M.Unsupported_row _) | Error _ -> fail "invalid manifest"
;;

let test_interrupt_committed () =
  let module Finish = Keeper_turn_finish in
  with_workspace @@ fun config ->
  let selected = ref None and at_commit = ref None in
  let observation =
    Dated_jsonl.newest_selected ~name:"receipt_callback_order"
      ~select:(fun ~base_dir:_ -> function
        | Dated_jsonl.Parsed json ->
          let ended = Json_util.assoc_string_opt "ended_at" json in
          selected := ended;
          ended
        | Dated_jsonl.Malformed_json _ -> None) in
  let store = store config in
  Fs_compat.mkdir_p (Dated_jsonl.base_dir store);
  (match Dated_jsonl.read_fact store observation with
   | Fact_cell.Read_and_kept None -> ()
   | _ -> fail "expected a warmed empty selection");
  check_both_readers config "keep an empty store" None;
  let receipt = receipt ~ended_at:first in
  let trace_id = receipt.trace_id and keeper_turn_id = 7 in
  let cause = Keeper_registry_types.Operator_interrupt in
  let notified = ref false in
  (match Finish.with_run ~config ~keeper_name ~trace_id ~keeper_turn_id (fun state ->
     Finish.enter_driver state;
     with_append_guard (fun append -> append (); raise cause) (fun () ->
       append_with_gap config
         ~on_committed:(fun receipt_path ->
           at_commit := !selected;
           Finish.published state ~runtime_id:receipt.runtime_id ~receipt_path)
         ~on_appended:(fun () -> notified := true))) with
   | _ -> fail "operator interrupt swallowed"
   | exception exn -> check bool "same interrupt" true (exn == cause));
  check (option string) "selection at callback entry" (Some first) !at_commit;
  check bool "notification was cut" false !notified;
  let path = interrupted_receipt_path config receipt in
  check (option string) "persisted row" (Some first)
    (Json_util.assoc_string_opt "ended_at" (read_one path));
  remove_day_files config;
  check_both_readers config "warmed fact advanced before interruption" (Some first)
;;

let test_interrupted_backfill () =
  let module Finish = Keeper_turn_finish in
  with_workspace @@ fun config ->
  let midnight = Float.floor (Unix.gettimeofday () /. 86400.) *. 86400. in
  let newer_day trace_id ended_at =
    ignore
      (Receipt.append_notifying_commit ~ts:(midnight +. 0.5) config
         { (receipt ~ended_at) with trace_id } ~on_committed:ignore
       : Receipt.operator_disposition)
  in
  newer_day "middle" first;
  newer_day "latest" second;
  check_both_readers config "newer day retained" (Some second);
  (* File order wins even when the backfilled payload has a later clock. *)
  let ended_at = "2026-11-19T00:00:03Z" in
  let earlier = { (receipt ~ended_at) with trace_id = "earlier"; runtime_id = "original" } in
  let cause = Keeper_registry_types.Operator_interrupt in
  (match Finish.with_run ~config ~keeper_name ~trace_id:earlier.trace_id ~keeper_turn_id:7
     (fun state ->
       Finish.enter_driver state;
       ignore
         (Receipt.append_notifying_commit ~ts:(midnight -. 0.5) config earlier
            ~on_committed:(fun receipt_path ->
              Finish.published state ~runtime_id:earlier.runtime_id ~receipt_path)
          : Receipt.operator_disposition);
       Finish.attempt state ~runtime_id:"delayed";
       raise cause) with
   | _ -> fail "operator interrupt swallowed"
   | exception exn -> check bool "same interrupt" true (exn == cause));
  let path = interrupted_receipt_path config earlier in
  check (option string) "this run linked its own day" (Some ended_at)
    (Json_util.assoc_string_opt "ended_at" (read_one path));
  check_both_readers config "older append cannot replace the newer day" (Some second)
;;

let test_pre_dispatch cut () =
  let module M = Keeper_runtime_manifest in
  with_workspace @@ fun config ->
  let trace_id = "trace-pre-dispatch" and keeper_turn_id = 19 in
  let meta = match Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_name; "trace_id", `String trace_id]) with
    | Ok meta -> meta
    | Error error -> fail error in
  let reason = Keeper_terminal_reason.Supervisor_stop in
  let cause = Keeper_registry_types.Operator_interrupt in
  let guard append =
    if cut <> `Decline then append ();
    if cut = `Interrupt && Option.is_some (Receipt.latest_json config keeper_name)
    then raise cause
  in
  (match with_append_guard guard (fun () ->
       Keeper_turn_helpers.record_pre_dispatch_terminal_observation ~config ~meta
         ~runtime_id:"unused" ~outcome:`Cancelled ~terminal_reason:reason
         ~trajectory_outcome:(Trajectory.Gated (Keeper_terminal_reason.to_wire reason))
         ~keeper_turn_id ()) with
   | () -> check bool "interrupt propagated" false (cut = `Interrupt)
   | exception exn -> check bool "same interrupt" true (cut = `Interrupt && exn == cause));
  let rows = In_channel.with_open_text (M.path_for_trace config ~keeper_name ~trace_id)
      In_channel.input_lines
    |> List.map (fun line -> match M.decode_persisted_row (Yojson.Safe.from_string line) with
      | Ok (M.Active_row row) -> row
      | Ok (M.Unsupported_row _) | Error _ -> fail "invalid pre-dispatch manifest") in
  let events kind = List.filter (fun row -> row.M.event = kind) rows in
  check int "notified after lock" (if cut = `Normal then 1 else 0)
    (List.length (events M.Receipt_appended));
  let row = match events M.Turn_finished with
    | [row] -> row
    | xs -> failf "expected one finish, got %d" (List.length xs) in
  check (option int) "same turn" (Some keeper_turn_id) row.keeper_turn_id;
  if cut = `Interrupt then (
    check string "interrupted" "cancelled" row.status;
    check (option string) "operator cut"
      (Some (Keeper_terminal_reason.to_wire Keeper_terminal_reason.External_cancel))
      (Json_util.assoc_string_opt "terminal_reason_code" row.decision));
  if cut = `Decline then (
    check (option string) "no link" None row.links.receipt_path;
    check_both_readers config "declined" None)
  else (
    let path = match row.links.receipt_path with
      | Some path -> path | None -> fail "missing receipt" in
    let json = read_one path in
    check (option string) "original supervisor stop" (Some (Keeper_terminal_reason.to_wire reason))
      (Json_util.assoc_string_opt "terminal_reason_code" json);
    let runtime = Yojson.Safe.Util.member "runtime" json in
    check (option string) "undispatched" (Some (Receipt.runtime_outcome_to_string Receipt.Runtime_not_dispatched))
      (Json_util.assoc_string_opt "outcome" runtime);
    check (option int) "no provider attempts" (Some 0) (Json_util.get_int runtime "attempt_count");
    check (option int) "no candidate dispatched" (Some 0) (Json_util.get_int runtime "lane_attempt_count"))
;;

let test_outcome_tags () =
  let open Keeper_terminal_reason in
  List.iter
    (fun (outcome, tag, terminal_reason, runtime_outcome) ->
      with_workspace @@ fun config ->
      let row =
        { (receipt ~ended_at:first) with outcome; terminal_reason; runtime_outcome }
      in
      let json = Receipt.to_json row in
      check (option string) "persisted outcome tag" (Some tag)
        (Json_util.assoc_string_opt "outcome" json);
      Dated_jsonl.append (store config) json;
      match Receipt.read_latest_receipt config keeper_name with
      | Receipt.Latest_receipt latest ->
          check bool tag true (latest.latest_outcome = outcome)
      | Receipt.No_receipt | Receipt.Latest_receipt_undecodable _
      | Receipt.Receipt_store_unreadable _ -> fail ("unreadable " ^ tag))
    [ `Ok, "receipt_done", Completed, Receipt.Runtime_completed
    ; `Skipped, "receipt_skipped", Registry_phase_missing, Receipt.Runtime_not_dispatched
    ; `Cancelled, "receipt_cancelled", External_cancel, Receipt.Runtime_not_observed
    ; `Error, "receipt_failed", Failed (Agent_core.Error.Internal "run failed"),
      Receipt.Runtime_failed
    ];
  with_workspace @@ fun config ->
  Dated_jsonl.append (store config) (`Assoc [
    "outcome", `String "unknown";
    "terminal_reason_code", `String "success";
    "ended_at", `String first ]);
  match Receipt.read_latest_receipt config keeper_name with
  | Receipt.Latest_receipt_undecodable {field = "outcome"} -> ()
  | _ -> fail "unknown outcome must not be interpreted from the terminal reason"
;;

(* A failed turn that a person has to act on is told to everybody who is signed
   in, and what a provider answers can quote what one person wrote. The log
   still holds a broadcast that was written with that answer in it. *)
let test_a_broadcast_leaves_out_the_errors_words () =
  with_workspace @@ fun config ->
  let words = "meant for one person" in
  let sandbox_root = "/srv/sandboxes/receipt-kept" in
  ignore
    (Activity_graph.emit config ~kind:"keeper.operator_broadcast_required"
       ~payload:
         (`Assoc
           [ "sandbox", `Assoc [ "sandbox_root", `String sandbox_root ]
           ; "error_message", `String words
           ])
       ()
     : Activity_graph.event);
  let error = Agent_core.Error.Api (Agent_core.Retry.AuthError { message = words }) in
  let terminal_reason = Keeper_terminal_reason.Failed error in
  Receipt.append config
    { (receipt ~ended_at:first) with
      outcome = `Error
    ; terminal_reason
    ; runtime_outcome = Receipt.Runtime_failed
    ; error_message = Some (Agent_core.Error.to_string error)
    ; sandbox_root = Some sandbox_root
    };
  let events =
    match Public_activity_window.read config with
    | Ok window -> window.events
    | Error error -> fail (Dated_jsonl.read_error_to_string error)
  in
  check (list (option string)) "the new row says why the turn ended"
    [ Some (Keeper_terminal_reason.to_wire terminal_reason) ]
    (List.map
       (fun (event : Activity_graph.event) ->
          Yojson.Safe.Util.(event.payload |> member "terminal_reason_code" |> to_string_option))
       events);
  let shown =
    String.concat "\n"
      (List.map (fun event -> Yojson.Safe.to_string (Activity_graph.event_to_yojson event)) events)
  in
  check bool "but not in the error's words" false
    (Astring.String.is_infix ~affix:words shown);
  check bool "nor where the sandbox is" false
    (Astring.String.is_infix ~affix:sandbox_root shown)
;;

let () =
  Fact_cell.keep_in_this_process ();
  run
    "keeper_execution_receipt_kept"
    [ "publication",
        [ test_case "pre-dispatch interrupted" `Quick (test_pre_dispatch `Interrupt)
        ; test_case "pre-dispatch declined" `Quick (test_pre_dispatch `Decline)
        ; test_case "pre-dispatch published" `Quick (test_pre_dispatch `Normal)
        ; test_case "one link per day across midnight" `Quick test_midnight
        ; test_case "declined guard has no publication" `Quick test_guard_declines
        ; test_case "manifest failure preserves publication" `Quick test_manifest_failure
        ; test_case "append_notifying_commit evaluates disposition once" `Quick
            test_append_notifying_commit_evaluates_disposition_once
        ; test_case "commit survives interruption before notification" `Quick test_interrupt_committed
        ; test_case "an interrupted backfill links its own day" `Quick test_interrupted_backfill
        ; test_case "a broadcast leaves out the error's words" `Quick
            test_a_broadcast_leaves_out_the_errors_words
        ]
    ; ( "the newest receipt is the store's kept fact"
      , [ test_case "outcome tags survive storage and unknown tags fail" `Quick test_outcome_tags
        ; test_case
            "a kept receipt is read without the files"
            `Quick
            test_a_kept_receipt_is_read_without_the_files
        ; test_case "delayed diagnosis keeps the captured row" `Quick test_observation_stays_with_its_row
        ; test_case
            "an appended receipt replaces the kept one"
            `Quick
            test_an_appended_receipt_replaces_the_kept_one
        ; test_case
            "a last row that is not JSON is passed over"
            `Quick
            test_a_last_row_that_is_not_json_is_passed_over
        ; test_case
            "a store the strict read refuses"
            `Quick
            test_a_store_the_strict_read_refuses
        ; test_case "a dot file is not the store's" `Quick test_a_dot_file_is_not_the_stores
        ; test_case
            "a kept receipt is answered without waiting"
            `Quick
            test_a_kept_receipt_is_answered_without_waiting
        ] )
    ]
;;

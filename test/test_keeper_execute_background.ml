(** Receipts of a background Execute run.

    What the Keeper reads after it starts a command with [run_in_background]
    is the receipt, so these tests pin the fields a receipt carries and that
    the outbox accepts it. The worker that runs the command is not exercised
    here. *)

open Alcotest
open Masc

module Background = Keeper_execute_background.For_testing
module Outbox = Keeper_client_tool_outbox

let () = Mirage_crypto_rng_unix.use_default ()
let get = function Ok value -> value | Error detail -> fail detail
let keeper_name = "background-owner"

let member key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some value -> value
     | None -> failf "%s missing" key)
  | other -> failf "%s looked up on %s" key (Yojson.Safe.to_string other)
;;

let text = function
  | `String value -> value
  | other -> failf "expected a string, got %s" (Yojson.Safe.to_string other)
;;

let tool_execute_name = "tool_execute"

let arguments =
  `Assoc [ "command", `String "sleep 30; echo done"; "run_in_background", `Bool true ]
;;

let payload =
  `Assoc [ "ok", `Bool true; "status", `Assoc [ "kind", `String "exit"; "code", `Int 0 ] ]
;;

let test_started_result_names_the_request () =
  let json = Background.started_json ~request_id:"req-1" ~elapsed_ms:7 in
  check string "kind" "started" (text (member "kind" (member "status" json)));
  check string "request_id" "req-1" (text (member "request_id" json))
;;

let test_receipt_names_the_producer_and_the_request () =
  let receipt =
    Background.receipt_of_unfinished ~request_id:"req-1" ~arguments ~cause:"stopped"
  in
  check string "thread_id" "execute_background" receipt.Outbox.thread_id;
  check string "turn_id" "req-1" receipt.Outbox.turn_id;
  check string "call_id" "req-1" receipt.Outbox.call_id;
  check string "tool_name" "tool_execute" receipt.Outbox.tool_name;
  check bool "arguments are the call's own" true
    (receipt.Outbox.arguments = Outbox.Known arguments)
;;

let test_finished_run_carries_the_foreground_payload () =
  let receipt =
    Background.receipt_of_execution
      ~request_id:"req-1"
      ~arguments
      (Keeper_tool_execution.success_data payload)
  in
  let response = receipt.Outbox.response in
  check string "request_id" "req-1" (text (member "request_id" response));
  check string "outcome" "completed" (text (member "outcome" response));
  check bool "result is the payload" true (member "result" response = payload)
;;

let test_failed_run_says_failed () =
  let receipt =
    Background.receipt_of_execution
      ~request_id:"req-1"
      ~arguments
      (Keeper_tool_execution.failure
         ~class_:Tool_result.Runtime_failure
         "sandbox start failed")
  in
  let response = receipt.Outbox.response in
  check string "outcome" "failed" (text (member "outcome" response));
  check
    bool
    "result keeps the failure text"
    true
    (String_util.contains_substring
       (Yojson.Safe.to_string (member "result" response))
       "sandbox start failed")
;;

let test_unfinished_run_says_the_status_was_not_recorded () =
  let receipt =
    Background.receipt_of_unfinished
      ~request_id:"req-1"
      ~arguments
      ~cause:Background.restart_cause
  in
  let response = receipt.Outbox.response in
  let result = member "result" response in
  check string "outcome" "unfinished" (text (member "outcome" response));
  check bool "ok is false" true (member "ok" result = `Bool false);
  check string "message" Background.restart_cause (text (member "message" result))
;;

(* [Outbox.retain] refuses a receipt the codec rejects and one that reads back
   different from what was written; both would block the Keeper's requests if
   they were committed. *)
let test_outbox_keeps_the_receipt () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_dir "execute-background-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some keeper_name));
  let finished =
    Background.receipt_of_execution
      ~request_id:"req-1"
      ~arguments
      (Keeper_tool_execution.success_data payload)
  in
  let unfinished =
    Background.receipt_of_unfinished
      ~request_id:"req-2"
      ~arguments
      ~cause:Background.restart_cause
  in
  get (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path ~keeper_name finished);
  get (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path ~keeper_name unfinished);
  (* The same receipt again leaves one file: the name is the content digest. *)
  get (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path ~keeper_name unfinished);
  let snapshot = get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt) in
  check int "two receipts" 2 (List.length (Outbox.receipt_ids snapshot));
  let context = String.concat "\n" (Outbox.developer_context snapshot) in
  check bool "first request id is readable" true (String_util.contains_substring context "req-1");
  check bool "second request id is readable" true (String_util.contains_substring context "req-2");
  (* A start after a crash between the end of a run and the settle of its
     request finds the receipt, and writes no [unfinished] one beside it. *)
  check
    bool
    "a written request is held"
    true
    (get (Background.holds_receipt ~base_path ~keeper_name ~request_id:"req-1"));
  check
    bool
    "an unwritten request is not held"
    false
    (get (Background.holds_receipt ~base_path ~keeper_name ~request_id:"req-3"))
;;

(* The receipt names its arguments as [Known] or [Unknown], and the file reads
   back as what was written. An [Unknown] one is the receipt of a run whose
   request record held no command: the model reads that they are unknown, and
   no empty arguments stand in for them. *)
let outbox_directory ~base_path =
  get (Keeper_official_client_paths.outbox_dir ~base_path ~keeper_name)
;;

let stored_receipts ~base_path =
  let directory = outbox_directory ~base_path in
  List.map
    (fun name ->
       Yojson.Safe.from_string
         (In_channel.with_open_bin (Filename.concat directory name) In_channel.input_all))
    (List.filter
       (fun name -> Filename.check_suffix name ".json")
       (Array.to_list (Sys.readdir directory)))
;;

let test_receipt_names_known_and_unknown_arguments () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_dir "execute-background-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some keeper_name));
  let meta = get (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper_name ])) in
  ignore (get (Keeper_meta_store.replace_snapshot config meta));
  get
    (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt")
       ~base_path
       ~keeper_name
       (Background.receipt_of_unfinished
          ~request_id:"req-known"
          ~arguments
          ~cause:Background.restart_cause));
  get
    (Keeper_execute_background.retain_source_lost_receipt
       ~base_path
       ~keeper_name
       ~request_id:"req-unknown"
       ~request:None);
  let decoded =
    List.map
      (fun json ->
         ( text (member "call_id" json)
         , get (Keeper_client_tool_outbox_codec.arguments_of_json (member "arguments" json)) ))
      (stored_receipts ~base_path)
  in
  check bool "a recorded command reads back as known" true
    (List.assoc "req-known" decoded = Keeper_client_tool_outbox_codec.Known arguments);
  check bool "a missing command reads back as unknown" true
    (List.assoc "req-unknown" decoded = Keeper_client_tool_outbox_codec.Unknown);
  let snapshot = get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt) in
  let context = String.concat "\n" (Outbox.developer_context snapshot) in
  check bool "the model reads that the arguments are unknown" true
    (String_util.contains_substring context {|"arguments":{"unknown":true}|});
  check bool "the unknown receipt says the command is not held" true
    (String_util.contains_substring context "does not hold its command");
  check bool "no empty arguments stand in for them" false
    (String_util.contains_substring context {|"arguments":{}|})
;;

(* A receipt written before the arguments had a type has the bare value in
   [arguments]. It is refused, not read as [Known], so a build that finds one
   stops at the outbox and the receipt has to be removed. *)
let test_a_receipt_with_bare_arguments_is_refused () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_dir "execute-background-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some keeper_name));
  get
    (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt")
       ~base_path
       ~keeper_name
       (Background.receipt_of_unfinished
          ~request_id:"req-new"
          ~arguments
          ~cause:Background.restart_cause));
  check bool "the new format loads" true
    (Result.is_ok (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt));
  let old_receipt =
    `Assoc
      [ "thread_id", `String "execute_background"
      ; "turn_id", `String "req-old"
      ; "call_id", `String "req-old"
      ; "tool_name", `String "tool_execute"
      ; "arguments", arguments
      ; "response", `Assoc [ "outcome", `String "unfinished" ]
      ; "origin", (Keeper_continuation_channel.to_yojson (Keeper_continuation_channel.unrouted "test receipt"))
      ]
  in
  Out_channel.with_open_bin
    (Filename.concat (outbox_directory ~base_path) (Keeper_client_tool_outbox_codec.filename old_receipt))
    (fun channel -> Out_channel.output_string channel (Yojson.Safe.to_string old_receipt));
  (match Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt with
   | Ok _ -> fail "a receipt with bare arguments was read"
   | Error detail ->
     check bool "the refusal names the arguments" true
       (String_util.contains_substring detail "invalid tool outbox arguments"));
  List.iter
    (fun field ->
       check bool "only the two encodings decode" true
         (Result.is_error (Keeper_client_tool_outbox_codec.arguments_of_json field)))
    [ arguments
    ; `Null
    ; `Assoc [ "unknown", `Bool false ]
    ; `Assoc [ "known", arguments; "unknown", `Bool true ]
    ; `Assoc []
    ]
;;

(* The arrival line points at a receipt by the SHA-256 of its file. The model
   holds the request id of the run, so [receipt_summary] reads the id and the
   outcome back from the receipt a background run wrote. *)
(* A receipt carries the channel its call came from, and the outbox reads it
   back as the type it wrote. A Discord channel stays a Discord channel; a run
   started without one names why. A stored origin that is not a channel makes
   the receipt unreadable, as any malformed receipt is. *)
let discord_channel () =
  get
    (Keeper_continuation_channel.discord
       ~guild_id:(Some "guild-1")
       ~channel_id:"channel-1"
       ~parent_channel_id:None
       ~thread_id:None
       ~reply_to_message_id:"message-1"
       ~user_id:"user-1"
       ())
;;

let test_a_receipt_keeps_the_channel_it_came_from () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_dir "execute-background-origin-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some keeper_name));
  let channel = discord_channel () in
  let unrouted = Keeper_continuation_channel.unrouted "no channel in this test" in
  get
    (Outbox.retain
       ~base_path
       ~keeper_name
       ~origin:channel
       (Background.receipt_of_execution
          ~request_id:"req-discord"
          ~arguments
          (Keeper_tool_execution.success_data payload)));
  get
    (Outbox.retain
       ~base_path
       ~keeper_name
       ~origin:unrouted
       (Background.receipt_of_unfinished
          ~request_id:"req-none"
          ~arguments
          ~cause:Background.restart_cause));
  let snapshot = get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt) in
  let origin_of request_id =
    let receipt_id =
      List.find
        (fun receipt_id ->
           match Outbox.receipt_summary snapshot ~receipt_id with
           | Some summary -> String.equal summary.Outbox.Summary.call_id request_id
           | None -> false)
        (Outbox.receipt_ids snapshot)
    in
    get (Outbox.receipt_origin snapshot ~receipt_id)
  in
  check
    bool
    "the Discord receipt names its channel"
    true
    (Keeper_continuation_channel.same_route channel (origin_of "req-discord"));
  check
    string
    "the receipt without a channel stays unrouted"
    "unrouted"
    (Keeper_continuation_channel.kind_label (origin_of "req-none"));
  check
    bool
    "an unknown receipt id has no origin"
    true
    (Result.is_error (Outbox.receipt_origin snapshot ~receipt_id:"absent"));
  let broken =
    `Assoc
      [ "thread_id", `String "execute_background"
      ; "turn_id", `String "req-broken"
      ; "call_id", `String "req-broken"
      ; "tool_name", `String "tool_execute"
      ; "arguments", `Assoc [ "known", arguments ]
      ; "response", `Assoc [ "outcome", `String "unfinished" ]
      ; "origin", `Assoc [ "kind", `String "discord" ]
      ]
  in
  Out_channel.with_open_bin
    (Filename.concat
       (outbox_directory ~base_path)
       (Keeper_client_tool_outbox_codec.filename broken))
    (fun out -> Out_channel.output_string out (Yojson.Safe.to_string broken));
  match Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt with
  | Ok _ -> fail "a receipt whose origin is not a channel was read"
  | Error detail ->
    check
      bool
      "the refusal names the origin"
      true
      (String_util.contains_substring detail "invalid tool outbox origin")
;;

(* The request record keeps the origin, so a receipt written after a restart
   names the same channel. A record without one says it names none. *)
let entry_with request_context : Keeper_msg_async.entry =
  { request_id = "req-record"
  ; keeper_name
  ; base_path = "/nonexistent"
  ; submitted_by = keeper_name
  ; request_context = Some request_context
  ; status = Keeper_msg_async.Running
  ; submitted_at = 0.0
  ; completed_at = None
  }
;;

let running_trace = "trace-background"
let turn absolute_turn = Ids.Turn_ref.make ~trace_id:running_trace ~absolute_turn

let test_the_request_record_keeps_the_origin () =
  let channel = discord_channel () in
  let keeper_id = Keeper_id.Uid.generate () in
  let with_origin =
    entry_with
      (Background.request_context
         { keeper_id; arguments; origin = channel; made_in = Some (turn 3) })
  in
  (match Keeper_execute_background.request with_origin with
   | None -> fail "a background run record was not recognized"
   | Some { Keeper_execute_background.arguments = recorded; origin; keeper_id = saved; made_in } ->
     check bool "the original Keeper" true (Keeper_id.Uid.equal keeper_id saved);
     check bool "the turn that made the call" true
       (Option.equal Ids.Turn_ref.equal (Some (turn 3)) made_in);
     check bool "the arguments are the recorded ones" true (recorded = arguments);
     check
       bool
       "the origin is the recorded channel"
       true
       (Keeper_continuation_channel.same_route channel origin));
  let record fields =
    entry_with [ "execute_background", `Assoc (("arguments", arguments) :: fields) ]
    |> Keeper_execute_background.request
  in
  List.iter
    (fun fields -> check bool "no valid Keeper identity" true (Option.is_none (record fields)))
    [ []; [ "keeper_id", `Null ]; [ "keeper_id", `String "invalid" ] ];
  match record [ "keeper_id", Keeper_id.uid_to_yojson keeper_id ] with
  | None -> fail "a record without an origin was not recognized"
  | Some { Keeper_execute_background.origin; _ } ->
    check
      string
      "a record without an origin is unrouted"
      "unrouted"
      (Keeper_continuation_channel.kind_label origin);
    check
      bool
      "the unrouted origin says the record names none"
      true
      (String_util.contains_substring
         (Keeper_continuation_channel.describe origin)
         "names no origin")
;;

let test_late_result_belongs_to_the_original_keeper () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_dir "execute-background-recipient-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  let directory = Filename.concat (Keeper_fs.keeper_dir config) keeper_name in
  let metadata = Keeper_types_profile.keeper_meta_path config keeper_name in
  let original = Keeper_id.Uid.generate () in
  let save keeper_id =
    let meta = get (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper_name ])) in
    ignore (get (Keeper_meta_store.replace_snapshot config { meta with keeper_id = Some keeper_id }))
  in
  let request : Keeper_execute_background.request =
    { keeper_id = original; arguments; origin = discord_channel (); made_in = Some (turn 1) }
  in
  let finish request_id =
    Background.deliver ~base_path ~keeper_name ~request_id ~request
      (Keeper_tool_execution.success_data payload)
  in
  let recover request_id =
    let entry = entry_with (Background.request_context request) in
    Background.recover ~base_path { entry with request_id; base_path }
  in
  let held request_id = get (Background.holds_receipt ~base_path ~keeper_name ~request_id) in
  save original;
  get (finish "finished");
  recover "finished";
  recover "restarted";
  check bool "completed while stopped" true (held "finished");
  check bool "startup restores an unfinished run" true (held "restarted");
  check int "recovery preserves an existing receipt" 2 (List.length (stored_receipts ~base_path));
  Sys.remove metadata;
  Fs_compat.remove_tree directory;
  Keeper_fs.invalidate_dir directory;
  get (finish "after-delete");
  recover "restart-deleted";
  List.iter
    (fun request ->
       check bool "a lost run cannot revive a deleted Keeper" true
         (Result.is_error
            (Keeper_execute_background.retain_source_lost_receipt ~base_path ~keeper_name
               ~request_id:"lost-deleted" ~request)))
    [ Some request; None ];
  check bool "purged directory stays absent" false (Sys.file_exists directory);
  save (Keeper_id.Uid.generate ());
  Fs_compat.mkdir_p directory;
  get (finish "same-name");
  recover "restart-replaced";
  check bool "a replacement gets no old result" false (held "same-name");
  check bool "a replacement gets no old restart receipt" false (held "restart-replaced");
  Fs_compat.save_file metadata "{";
  check bool "damaged metadata is a delivery error" true (Result.is_error (finish "broken"));
  check bool "damaged metadata cannot receive the result" false (held "broken")
;;

(* The command was written by a turn of the conversation that the operator
   ended, and its result shows it to the next turn. *)
let test_a_result_after_a_clear_brings_its_writers_back () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_dir "execute-background-clear-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  let meta =
    get
      (Masc_test_deps.meta_of_json_fixture
         (`Assoc [ "name", `String keeper_name; "trace_id", `String running_trace ]))
  in
  let keeper_id = Keeper_id.Uid.generate () in
  ignore (get (Keeper_meta_store.replace_snapshot config { meta with keeper_id = Some keeper_id }));
  let place = Keeper_session_record.place ~base_path ~keeper_name in
  let trace_id = meta.runtime.trace_id in
  let guest = Outside_text_laws.Slack_account (Some "T", "U") in
  get (Keeper_session_record.enter_continuation place ~trace_id ~made_in:[] [ guest ]);
  Masc_test_deps.clear_session_record place ~next_turn:(turn 2) ~chat_end:0;
  let finish ~made_in request_id =
    get
      (Background.deliver ~base_path ~keeper_name ~request_id
         ~request:{ keeper_id; arguments; origin = discord_channel (); made_in }
         (Keeper_tool_execution.success_data payload))
  in
  let read_from_the_guest () =
    match Keeper_session_record.record place with
    | Outside_text_laws.Recorded writers -> List.mem guest writers
    | Outside_text_laws.Unrecorded -> fail "the record did not read"
  in
  finish ~made_in:(Some (turn 2)) "started-after-the-clear";
  check bool "a call of the running conversation names nobody new" false (read_from_the_guest ());
  finish ~made_in:(Some (turn 1)) "started-before-the-clear";
  check bool "a call from before the clear names its writers" true (read_from_the_guest ())
;;

let test_summary_names_the_request_and_the_outcome () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_dir "execute-background-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some keeper_name));
  let finished =
    Background.receipt_of_execution
      ~request_id:"req-1"
      ~arguments
      (Keeper_tool_execution.success_data payload)
  in
  let failed =
    Background.receipt_of_execution
      ~request_id:"req-2"
      ~arguments
      (Keeper_tool_execution.failure ~class_:Tool_result.Runtime_failure "sandbox start failed")
  in
  let unfinished =
    Background.receipt_of_unfinished
      ~request_id:"req-3"
      ~arguments
      ~cause:Background.restart_cause
  in
  List.iter
    (fun receipt -> get (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path ~keeper_name receipt))
    [ finished; failed; unfinished ];
  let snapshot = get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt) in
  let summaries =
    List.filter_map
      (fun receipt_id -> Outbox.receipt_summary snapshot ~receipt_id)
      (Outbox.receipt_ids snapshot)
  in
  check int "every receipt has a summary" 3 (List.length summaries);
  let outcome_of request_id =
    match
      List.find_opt (fun (summary : Outbox.Summary.t) -> String.equal summary.Outbox.Summary.call_id request_id) summaries
    with
    | Some summary -> summary
    | None -> failf "no summary for %s" request_id
  in
  check (option string) "finished" (Some "completed") (outcome_of "req-1").Outbox.Summary.outcome;
  check (option string) "failed" (Some "failed") (outcome_of "req-2").Outbox.Summary.outcome;
  check (option string) "unfinished" (Some "unfinished") (outcome_of "req-3").Outbox.Summary.outcome;
  check string "tool" tool_execute_name (outcome_of "req-1").Outbox.Summary.tool_name;
  check
    bool
    "an identity the outbox does not hold has no summary"
    true
    (Option.is_none (Outbox.receipt_summary snapshot ~receipt_id:"0000"));
  (* The reader answers from one load: a receipt written after the first lookup
     is not in it, and a lookup of an identity it does not hold is [None]. *)
  let unavailable = ref [] in
  let reader =
    Outbox.summary_reader ~base_path ~keeper_name ~viewer:Outbox.Unowned_only ~on_unavailable:(fun detail ->
      unavailable := detail :: !unavailable)
  in
  let first_id =
    match Outbox.receipt_ids snapshot with
    | id :: _ -> id
    | [] -> fail "three receipts were retained"
  in
  check bool "the reader finds a held receipt" true (Option.is_some (reader first_id));
  check bool "and none for another identity" true (Option.is_none (reader "0000"));
  check int "a readable outbox reports nothing" 0 (List.length !unavailable)
;;

(* An outbox that cannot be read is reported once and answers no summary, so a
   line keeps its bare description and the round goes on. *)
let test_summary_reader_reports_an_unreadable_outbox_once () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_dir "execute-background-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some keeper_name));
  let outbox = get (Keeper_official_client_paths.outbox_dir ~base_path ~keeper_name) in
  Fs_compat.mkdir_p (Filename.dirname outbox);
  Fs_compat.save_file outbox "a file where the directory belongs";
  let reported = ref [] in
  let reader =
    Outbox.summary_reader ~base_path ~keeper_name ~viewer:Outbox.Unowned_only ~on_unavailable:(fun detail ->
      reported := detail :: !reported)
  in
  check bool "no summary" true (Option.is_none (reader "abc"));
  check bool "still none on the second lookup" true (Option.is_none (reader "def"));
  check int "reported once" 1 (List.length !reported)
;;

let () =
  run
    "keeper_execute_background"
    [ ( "receipt"
      , [ test_case "started result names the request" `Quick test_started_result_names_the_request
        ; test_case
            "receipt names the producer and the request"
            `Quick
            test_receipt_names_the_producer_and_the_request
        ; test_case
            "finished run carries the foreground payload"
            `Quick
            test_finished_run_carries_the_foreground_payload
        ; test_case "failed run says failed" `Quick test_failed_run_says_failed
        ; test_case
            "unfinished run says the status was not recorded"
            `Quick
            test_unfinished_run_says_the_status_was_not_recorded
        ] )
    ; ( "outbox"
      , [ test_case "outbox keeps the receipt" `Quick test_outbox_keeps_the_receipt
        ; test_case "late results belong to the original Keeper" `Quick
            test_late_result_belongs_to_the_original_keeper
        ; test_case
            "a result after a clear brings its writers back"
            `Quick
            test_a_result_after_a_clear_brings_its_writers_back
        ; test_case
            "a receipt names known and unknown arguments"
            `Quick
            test_receipt_names_known_and_unknown_arguments
        ; test_case
            "a receipt with bare arguments is refused"
            `Quick
            test_a_receipt_with_bare_arguments_is_refused
        ; test_case
            "a receipt keeps the channel it came from"
            `Quick
            test_a_receipt_keeps_the_channel_it_came_from
        ; test_case
            "the request record keeps the origin"
            `Quick
            test_the_request_record_keeps_the_origin
        ; test_case
            "summary names the request and the outcome"
            `Quick
            test_summary_names_the_request_and_the_outcome
        ; test_case
            "summary reader reports an unreadable outbox once"
            `Quick
            test_summary_reader_reports_an_unreadable_outbox_once
        ] )
    ]
;;

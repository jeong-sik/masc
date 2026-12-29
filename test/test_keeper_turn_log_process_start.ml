(* The turn log's step of a process start, over persisted Keepers in a real
   workspace (RFC librarian-call-only-proposes §5.2). Histories are written by
   the checkpoint store's own save and the log is read back from its file. *)

open Alcotest
open Masc
module Log = Keeper_turn_log
module Codec = Keeper_turn_log_codec
module Recorder = Keeper_turn_log_recorder
module Writer = Keeper_turn_log_writer
module Start = Keeper_turn_log_process_start
module Store_start = Keeper_turn_log_store_start
module Objects = Agent_core.Checkpoint_objects

let rec remove_tree path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR ->
    Unix.chmod path 0o700;
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | Unix.S_REG | S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK -> Unix.unlink path
;;

let with_workspace f () =
  let root = Filename.temp_file "turn-log-process-start-" "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  (* The server's start refuses a workspace under a name that is not its real
     path, and the temporary directory can be a link. *)
  let root = Unix.realpath root in
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace.default_config root in
  ignore (Workspace.init config ~agent_name:None);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      remove_tree root)
    (fun () -> f config)
;;

(* A persisted Keeper with an empty session directory, as the turn path
   names its stores. *)
let persisted_keeper config name : Recorder.place =
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
    | Ok meta -> meta
    | Error detail -> failf "keeper meta fixture failed: %s" detail
  in
  (match Keeper_meta_store.replace_snapshot config meta with
   | Ok () -> ()
   | Error detail -> failf "keeper meta persistence failed: %s" detail);
  let session_id = Keeper_id.Trace_id.to_string meta.Keeper_meta_contract.runtime.trace_id in
  let session_dir = Filename.concat (Keeper_fs.session_base_dir config) session_id in
  Unix.mkdir session_dir 0o700;
  { keepers_dir = Workspace.keepers_runtime_dir config
  ; base_path = config.base_path
  ; keeper_name = name
  ; session_dir
  ; session_id
  }
;;

let message role text : Agent_core.Types.message =
  { origin = Llm_provider.Types.Conversation
  ; role
  ; content = [ Text text ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

let checkpoint (place : Recorder.place) ~turn_count messages : Agent_core.Checkpoint.t =
  { provider_binding = None
  ; version = Agent_core.Checkpoint.checkpoint_version
  ; session_id = place.session_id
  ; agent_name = place.keeper_name
  ; model = "test-model"
  ; system_prompt = None
  ; messages
  ; usage = Agent_core.Types.empty_usage
  ; turn_count
  ; created_at = 1000.0
  ; tools = []
  ; tool_choice = None
  ; disable_parallel_tool_use = false
  ; temperature = None
  ; top_p = None
  ; top_k = None
  ; min_p = None
  ; reasoning_effort = None
  ; enable_thinking = None
  ; preserve_thinking = None
  ; response_format = Agent_core.Types.Off
  ; cache_system_prompt = false
  ; context = Agent_core.Context.create_sync ()
  ; pending_input = None
  ; working_context = None
  }
;;

let save (place : Recorder.place) ~boundary ~turn_count messages =
  match
    Keeper_checkpoint_store.save_agent_core_classified ~session_dir:place.session_dir
      ~history_retained:0 ~boundary (checkpoint place ~turn_count messages)
  with
  | Ok (Keeper_checkpoint_store.Saved _) -> ()
  | Ok (Keeper_checkpoint_store.Stale_noop _) -> failf "save %d was read as stale" turn_count
  | Error detail -> failf "save %d: %s" turn_count detail
;;

let log_id =
  match Log.Log_id.of_string (String.make 32 'a') with
  | Some id -> id
  | None -> fail "the test log id is not 32 hexadecimal characters"
;;

let record place event = Recorder.record ~at:100.0 ~new_log_id:log_id place event

let must label = function
  | Ok (Recorder.Appended _) -> ()
  | Ok Recorder.Nothing_to_append -> failf "%s: nothing was appended" label
  | Error error -> failf "%s: %s" label (Recorder.not_recorded_to_string error)
;;

let admitted (place : Recorder.place) n =
  let answer =
    record place
      (Writer.Admit
         { turn_ref = Ids.Turn_ref.make ~trace_id:place.session_id ~absolute_turn:n
         ; runtime = "test-runtime"
         ; task = Log.No_task
         ; stimuli = []
         })
  in
  must (Printf.sprintf "admission of turn %d" n) answer;
  Recorder.admitted answer
;;

let finish place admitted ending =
  must "end of the turn" (record place (Writer.Finish { admitted; ending }))
;;

let log_path (place : Recorder.place) =
  Keeper_turn_log_store.path_for_keepers_dir ~keepers_dir:place.keepers_dir
    ~keeper_id:place.keeper_name
;;

let log_lines place =
  let path = log_path place in
  if Sys.file_exists path
  then
    List.filter_map
      (fun row ->
         if String.equal row ""
         then None
         else (
           match Codec.of_json (Yojson.Safe.from_string row) with
           | Ok line -> Some line
           | Error error -> fail (Keeper_memory_os_types.wire_error_to_string error)))
      (String.split_on_char '\n' (Fs_compat.load_file path))
  else []
;;

let slices_text slices =
  String.concat ","
    (List.map (fun (slice : Log.slice) -> Printf.sprintf "%d+%d" slice.skip slice.take) slices)
;;

let outcome_text : Log.outcome -> string = function
  | Completed -> "completed"
  | Errored -> "errored"
  | Cancelled -> "cancelled"
  | Save_failed -> "save failed"
  | Stale_save -> "stale save"
  | Close_missing -> "close missing"
  | Process_exited -> "process exited"
  | Rolled_over -> "rolled over"
;;

(* Messages are written as counts, and a run as skip+take of each bundle. *)
let line_text : Log.line -> string = function
  | Log_started { mark; _ } -> Printf.sprintf "started at %d" mark.closed_messages
  | Opened { turn_ref; baseline; _ } ->
    Printf.sprintf "opened %d at %d" (Ids.Turn_ref.absolute_turn turn_ref) baseline.closed_messages
  | Closed { outcome; after; unattributed; own; _ } ->
    Printf.sprintf "closed %s at %d, before [%s], own [%s]" (outcome_text outcome)
      after.closed_messages (slices_text unattributed) (slices_text own)
  | Reset { before; after; _ } ->
    Printf.sprintf "reset %d to %d" before.closed_messages after.closed_messages
;;

let log_text place = String.concat "\n" (List.map line_text (log_lines place))

let open_messages (place : Recorder.place) =
  match
    Keeper_turn_log_head.read ~session_dir:place.session_dir ~session_id:place.session_id
  with
  | Ok head -> head.open_messages
  | Error error -> fail (Keeper_checkpoint_store_session.checkpoint_load_error_to_string error)
;;

let closing_text : Start.closing -> string = function
  | No_open_turn -> "no open turn"
  | Left_open -> "left open"
  | Operation_unread detail -> "operation unread: " ^ detail
  | Closing Nothing_open -> "nothing open"
  | Closing (Closed_open { messages }) -> Printf.sprintf "closed %d" messages
  | Closing (Not_closed (Head_unread _)) -> "not closed: head unread"
  | Closing (Not_closed (Open_turn_unread _)) -> "not closed: open turn unread"
  | Closing (Not_closed (Save_not_installed _)) -> "not closed: save not installed"
;;

let line_result_text = function
  | Ok (Recorder.Appended { lines; _ }) -> String.concat " / " (List.map line_text lines)
  | Ok Recorder.Nothing_to_append -> "nothing to append"
  | Error error -> "not written: " ^ Recorder.not_recorded_to_string error
;;

let outcome_text_of : Start.outcome -> string = function
  | No_metadata -> "no metadata"
  | Metadata_unread detail -> "metadata unread: " ^ detail
  | Log_unread _ -> "log unread"
  | Raised detail -> "raised: " ^ detail
  | Stepped { closing; line } ->
    Printf.sprintf "%s; %s" (closing_text closing) (line_result_text line)
;;

let no_operation_was_cut_off (_ : string) = Ok false
let a_chat_operation_was_cut_off (_ : string) = Ok true

(* One process start over the workspace's one Keeper. *)
let start
      ?(failed = 0)
      ?(closed_open = 0)
      ?(operation_was_cut_off = no_operation_was_cut_off)
      label
      config
      expected
  =
  let report = Start.run ~operation_was_cut_off config in
  check int (label ^ ": examined") 1 report.examined;
  check (list string) label [ expected ] (List.map (fun (_, o) -> outcome_text_of o) report.outcomes);
  check int (label ^ ": failed") failed report.failed;
  check int (label ^ ": closed open") closed_open report.closed_open
;;

let turn_one = [ message User "a asks 1"; message Assistant "a answers 1" ]

(* Turn 1 from its admission to its end. *)
let run_turn_one place =
  let first = admitted place 1 in
  save place ~boundary:Objects.Turn_closes ~turn_count:1 turn_one;
  finish place first Writer.Completed
;;

let test_first_line =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "first-line" in
  start "the first start" config "no open turn; started at 0";
  start "the next start" config "no open turn; nothing to append";
  check string "the log has its one line" "started at 0" (log_text place)
;;

(* The turn saved on its way and the process went away before its end. The
   step closes what the turn left open, and the turn's end names it. *)
let test_a_turn_the_process_left_open =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "left-open" in
  run_turn_one place;
  let (_ : Writer.admitted) = admitted place 2 in
  save place ~boundary:Objects.Turn_continues ~turn_count:2 (turn_one @ [ message User "a asks 2" ]);
  check int "the turn's message is open" 1 (open_messages place);
  start ~closed_open:1 "the start after the kill" config
    "closed 1; closed process exited at 3, before [], own [0+1]";
  check int "no message is open" 0 (open_messages place);
  check string "the log"
    "started at 0\n\
     opened 1 at 0\n\
     closed completed at 2, before [], own [0+2]\n\
     opened 2 at 2\n\
     closed process exited at 3, before [], own [0+1]"
    (log_text place);
  start "the start after that" config "no open turn; nothing to append"
;;

(* The process went away before the turn saved anything. *)
let test_an_open_turn_that_saved_nothing =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "saved-nothing" in
  run_turn_one place;
  let (_ : Writer.admitted) = admitted place 2 in
  start "the start after the kill" config
    "nothing open; closed process exited at 2, before [], own []"
;;

(* A save that leaves a message open with no turn open in the log: a paused
   turn that will be continued. The step leaves it, and the turn admitted
   next closes it as its own. *)
let test_open_messages_with_no_open_turn_are_left =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "continued" in
  run_turn_one place;
  let waiting = turn_one @ [ message User "a asks 2" ] in
  save place ~boundary:Objects.Turn_continues ~turn_count:2 waiting;
  start "the start" config "no open turn; nothing to append"
    ~operation_was_cut_off:(fun (_ : string) -> fail "with no turn open there is nothing to ask");
  check int "the message is still open" 1 (open_messages place);
  let second = admitted place 2 in
  save place ~boundary:Objects.Turn_closes ~turn_count:2
    (waiting @ [ message Assistant "a answers 2" ]);
  finish place second Writer.Completed;
  check string "the continued turn names the message that was open at its admission"
    "opened 2 at 2\nclosed completed at 4, before [], own [0+2]"
    (String.concat "\n"
       (List.filteri (fun index (_ : string) -> index >= 3)
          (List.map line_text (log_lines place))))
;;

(* RFC turn-rolls-over-when-one-turn-overflows-the-window §3.2. A turn that
   rolled over ends with W1, the closing save that leaves its last round
   open, then W2, its rolled-over [Closed]. Whatever stops between them, the
   next process start or admission leaves the head and the log as the table
   says. *)
let rolled_turn =
  turn_one
  @ [ message User "a asks 2"
    ; message Assistant "a calls 1"
    ; message User "a reads 1"
    ; message Assistant "a calls 2"
    ; message User "a reads 2"
    ]
;;

let last_round_size = 2
let rolled_open_from = List.length rolled_turn - last_round_size

let rolled_save place =
  save place ~boundary:(Objects.Turn_closes_before { open_from = rolled_open_from }) ~turn_count:2
    rolled_turn
;;

(* Each [Closed] as its outcome and the closed messages it ends at. *)
let closed_lines place =
  List.filter_map
    (function
      | Log.Closed { outcome; after; _ } -> Some (outcome_text outcome, after.closed_messages)
      | Log.Log_started _ | Log.Opened _ | Log.Reset _ -> None)
    (log_lines place)
;;

let opened_baselines place =
  List.filter_map
    (function
      | Log.Opened { turn_ref; baseline; _ } ->
        Some (Ids.Turn_ref.absolute_turn turn_ref, baseline.closed_messages)
      | Log.Log_started _ | Log.Closed _ | Log.Reset _ -> None)
    (log_lines place)
;;

(* Killed after W2: the start leaves the head, the last round stays open and
   the log ends rolled over. The turn that continues opens on the round. *)
let test_a_rolled_over_turn_killed_after_its_closed =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "rolled-after-closed" in
  run_turn_one place;
  let second = admitted place 2 in
  rolled_save place;
  finish place second Writer.Rolled_over;
  start "the start after the rolled-over Closed" config "no open turn; nothing to append";
  check int "the last round stays open" last_round_size (open_messages place);
  check (list (pair string int)) "the log ends rolled over before the last round"
    [ "completed", 2; "rolled over", rolled_open_from ]
    (closed_lines place);
  let (_ : Writer.admitted) = admitted place 3 in
  check (list (pair int int)) "the continuing turn opens on the last round"
    [ 1, 0; 2, 2; 3, rolled_open_from ]
    (opened_baselines place)
;;

(* Killed after W1 and before W2: the start closes the last round and the
   turn ends process exited. The marker is lost and the round is the
   finished turn's. *)
let test_a_rolled_over_turn_killed_before_its_closed =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "rolled-before-closed" in
  run_turn_one place;
  let (_ : Writer.admitted) = admitted place 2 in
  rolled_save place;
  let report = Start.run ~operation_was_cut_off:no_operation_was_cut_off config in
  check int "the start closes what the Keeper left open" 1 report.closed_open;
  check int "nothing is open" 0 (open_messages place);
  check (list (pair string int)) "the turn ends process exited after every message"
    [ "completed", 2; "process exited", List.length rolled_turn ]
    (closed_lines place)
;;

(* The same kill in the turn of a chat operation: the operation goes on, so
   the round the model has not read stays open for the turn that does. *)
let test_a_chat_turn_killed_while_it_rolled_over =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "rolled-in-a-chat" in
  run_turn_one place;
  let (_ : Writer.admitted) = admitted place 2 in
  rolled_save place;
  start "the start after the kill" config ~operation_was_cut_off:a_chat_operation_was_cut_off
    (Printf.sprintf "left open; closed process exited at %d, before [], own [0+%d]"
       rolled_open_from
       (rolled_open_from - List.length turn_one));
  check int "the last round stays open" last_round_size (open_messages place);
  let (_ : Writer.admitted) = admitted place 3 in
  check (list (pair int int)) "the turn that goes on opens on the last round"
    [ 1, 0; 2, 2; 3, rolled_open_from ]
    (opened_baselines place)
;;

(* W2 not written while the process lives: the next admission closes the
   turn as missing and leaves the last round open to the turn it admits,
   whose closing save closes it. *)
let test_a_rolled_over_turn_whose_closed_was_not_written =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "rolled-closed-missing" in
  run_turn_one place;
  let (_ : Writer.admitted) = admitted place 2 in
  rolled_save place;
  let third = admitted place 3 in
  check int "the admission leaves the last round open" last_round_size (open_messages place);
  check (list (pair string int)) "the admission closes the turn as missing before the last round"
    [ "completed", 2; "close missing", rolled_open_from ]
    (closed_lines place);
  let continued = rolled_turn @ [ message Assistant "a answers 2" ] in
  save place ~boundary:Objects.Turn_closes ~turn_count:3 continued;
  finish place third Writer.Completed;
  check int "the admitted turn closes the last round" 0 (open_messages place);
  check (list (pair string int)) "and ends after every message"
    [ "completed", 2; "close missing", rolled_open_from; "completed", List.length continued ]
    (closed_lines place)
;;

let open_close_failures (place : Recorder.place) =
  Otel_metric_store.metric_value_or_zero
    Keeper_metrics.(to_string TurnLogOpenCloseFailures)
    ~labels:[ "keeper", place.keeper_name ]
    ()
;;

let line_failures (place : Recorder.place) =
  Otel_metric_store.metric_value_or_zero
    Keeper_metrics.(to_string TurnLogAppendFailures)
    ~labels:[ "keeper", place.keeper_name; "site", "process_start" ]
    ()
;;

(* The closing save cannot write its bundle. The start goes on: the turn's
   end is written with nothing of its own, the message stays open, and the
   turn admitted next closes it as its own. *)
let test_a_closing_save_that_fails =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "save-fails" in
  run_turn_one place;
  let (_ : Writer.admitted) = admitted place 2 in
  let waiting = turn_one @ [ message User "a asks 2" ] in
  save place ~boundary:Objects.Turn_continues ~turn_count:2 waiting;
  let objects = Filename.concat place.session_dir Keeper_checkpoint_object_store.dirname in
  let counted = open_close_failures place in
  Unix.chmod objects 0o500;
  Fun.protect
    ~finally:(fun () -> Unix.chmod objects 0o700)
    (fun () ->
       start ~failed:1 "the start after the kill" config
         "not closed: save not installed; closed process exited at 2, before [], own []");
  check (float 0.0) "the failure is counted" (counted +. 1.0) (open_close_failures place);
  check int "the message is still open" 1 (open_messages place);
  let third = admitted place 3 in
  save place ~boundary:Objects.Turn_closes ~turn_count:3
    (waiting @ [ message Assistant "a answers 3" ]);
  finish place third Writer.Completed;
  check string "the next turn names the message as its own"
    "opened 3 at 2\nclosed completed at 4, before [], own [0+2]"
    (String.concat "\n"
       (List.filteri (fun index (_ : string) -> index >= 5)
          (List.map line_text (log_lines place))))
;;

(* A log whose tail does not decode: whether a turn is open is not known, so
   the head is not touched and nothing is written. *)
let test_a_log_that_cannot_be_read =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "log-unread" in
  run_turn_one place;
  let (_ : Writer.admitted) = admitted place 2 in
  save place ~boundary:Objects.Turn_continues ~turn_count:2 (turn_one @ [ message User "a asks 2" ]);
  let path = log_path place in
  let before = Fs_compat.load_file path in
  Fs_compat.save_file path (before ^ "not a line\n");
  let counted = line_failures place in
  start ~failed:1 "the start" config "log unread";
  check int "the message is still open" 1 (open_messages place);
  check string "the log is as it was" (before ^ "not a line\n") (Fs_compat.load_file path);
  check (float 0.0) "and the failure is counted" (counted +. 1.0) (line_failures place)
;;

(* Each Keeper the step examines tells the startup watchdog that the boot is
   moving, so a long history is slow, not stuck. *)
let test_each_keeper_reports_startup_progress =
  with_workspace
  @@ fun config ->
  let (_ : Recorder.place) = persisted_keeper config "reports-progress" in
  Startup_progress.reset ();
  Unix.sleepf 0.5;
  let silent = Startup_progress.idle_seconds () in
  let report = Start.run ~operation_was_cut_off:no_operation_was_cut_off config in
  check int "the Keeper is examined" 1 report.examined;
  check bool "the examination ended the silence" true
    (Startup_progress.idle_seconds () < silent)
;;

(* A Keeper file this build does not read as metadata is skipped. *)
let test_a_keeper_with_no_metadata =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "no-metadata" in
  let path = Keeper_types_profile.keeper_meta_path config place.keeper_name in
  Fs_compat.save_file path "{}";
  start "the start" config "no metadata";
  check bool "no log is made for it" false (Sys.file_exists (log_path place))
;;

(* §8.6, §5.2: the store start's first step. A log with no complete line
   gets its first line, one a turn already started gets nothing, and a turn
   that is open stays open: a store start comes while turns run. *)
let test_a_store_start =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "store-start" in
  let first_step label =
    check (result unit string) label (Ok ()) (Store_start.run config place.keeper_name)
  in
  first_step "a Keeper with no log";
  check string "gets its first line" "started at 0" (log_text place);
  let (_ : Writer.admitted) = admitted place 1 in
  first_step "a Keeper whose turn is open";
  check string "keeps its turn open" "started at 0\nopened 1 at 0" (log_text place)
;;

(* A turn's first append that comes first starts the log itself: the store
   start after it writes nothing, so the log has one first line. *)
let test_a_turn_that_started_the_log =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "turn-first" in
  let (_ : Writer.admitted) = admitted place 1 in
  check (result unit string) "the store start" (Ok ()) (Store_start.run config place.keeper_name);
  check string "one first line" "started at 0\nopened 1 at 0" (log_text place)
;;

(* An append that an interrupted write left as a fragment is not a line: the
   first step writes the first line at offset 0 and the fragment goes. *)
let test_a_torn_first_line =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "torn" in
  Fs_compat.mkdir_p (Filename.dirname (log_path place));
  Fs_compat.save_file (log_path place) "{\"kind\":\"log_sta";
  check (result unit string) "the store start" (Ok ()) (Store_start.run config place.keeper_name);
  check string "the log is its first line" "started at 0" (log_text place)
;;

let test_a_store_start_with_no_metadata =
  with_workspace
  @@ fun config ->
  check bool "a Keeper whose metadata is not on disk gets no first line" true
    (Result.is_error (Store_start.run config "unknown"))
;;

let canonical_path (place : Recorder.place) =
  Keeper_checkpoint_store_history_files.agent_core_checkpoint_path ~session_dir:place.session_dir
    ~session_id:place.session_id
;;

let known (place : Recorder.place) =
  match Keeper_checkpoint_store_canonical.known_canonical ~canonical_path:(canonical_path place) with
  | Ok (Some known) -> known
  | Ok None -> fail "the Keeper has a canonical"
  | Error error -> fail (Keeper_checkpoint_store_session.checkpoint_load_error_to_string error)
;;

let left_open (place : Recorder.place) =
  run_turn_one place;
  let (_ : Writer.admitted) = admitted place 2 in
  save place ~boundary:Objects.Turn_continues ~turn_count:2 (turn_one @ [ message User "a asks 2" ])
;;

let place_left_open config name =
  let place = persisted_keeper config name in
  left_open place;
  place
;;

(* The server was killed twice in the middle of one chat operation. After each
   start what the operation had saved is still open, and the log's last unit
   ends before it: the turn that goes on reads all of it as its own. *)
let test_a_chat_operation_killed_twice =
  with_workspace
  @@ fun config ->
  let place = place_left_open config "chat-killed-twice" in
  let killed label =
    start label config ~operation_was_cut_off:a_chat_operation_was_cut_off
      "left open; closed process exited at 2, before [], own []"
  in
  killed "the start after the first kill";
  check int "the request is open" 1 (open_messages place);
  let (_ : Writer.admitted) = admitted place 3 in
  let called =
    turn_one
    @ [ message User "a asks 2"; message Assistant "a calls 1"; message User "a reads 1" ]
  in
  save place ~boundary:Objects.Turn_continues ~turn_count:3 called;
  killed "the start after the second kill";
  check int "the request, the call and its result are open" 3 (open_messages place);
  let last = admitted place 4 in
  save place ~boundary:Objects.Turn_closes ~turn_count:4
    (called @ [ message Assistant "a answers 2" ]);
  finish place last Writer.Completed;
  check int "the answer closes them" 0 (open_messages place);
  check string "the log"
    "started at 0\n\
     opened 1 at 0\n\
     closed completed at 2, before [], own [0+2]\n\
     opened 2 at 2\n\
     closed process exited at 2, before [], own []\n\
     opened 3 at 2\n\
     closed process exited at 2, before [], own []\n\
     opened 4 at 2\n\
     closed completed at 6, before [], own [0+4]"
    (log_text place)
;;

(* Whether the cut turn ran a chat operation is not known. A closed message
   does not open again, so the step closes nothing and counts a failure. The
   turn's end is written all the same. *)
let test_an_operation_that_cannot_be_read =
  with_workspace
  @@ fun config ->
  let place = place_left_open config "operation-unread" in
  let counted = open_close_failures place in
  start ~failed:1 "the start after the kill" config
    ~operation_was_cut_off:(fun (_ : string) -> Error "no owner")
    "operation unread: no owner; closed process exited at 2, before [], own []";
  check (float 0.0) "the failure is counted" (counted +. 1.0) (open_close_failures place);
  check int "the message is still open" 1 (open_messages place);
  start "the start after that" config "no open turn; nothing to append"
;;

let ok label = function
  | Ok value -> value
  | Error detail -> failf "%s: %s" label detail
;;

(* The Keeper's chat operation store, as a process that ended in the middle of
   an operation's run leaves it. *)
let store_a_running_operation (place : Recorder.place) =
  let stored label result =
    ok label (Result.map_error Keeper_chat_operation_store.error_to_string result)
  in
  let thread_id = "keeper:" ^ place.keeper_name in
  let source =
    Keeper_chat_operation_payload.source_to_json ~submitted_by:"operator" ~thread_id
      ~continuation_channel:
        (ok "the channel of the reply" (Keeper_continuation_channel.dashboard ~thread_id))
      ~surface:(Surface_ref.Dashboard { session_id = None })
      ~channel:"" ~channel_user_id:"" ~channel_user_name:"" ~channel_workspace_id:""
      ~conversation_id:None ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
      ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append
    |> ok "the source of the operation"
  in
  let path =
    Keeper_chat_operation_store.path_for_keeper ~keepers_runtime_dir:place.keepers_dir
      ~keeper_name:place.keeper_name
  in
  Fs_compat.mkdir_p (Filename.dirname path);
  let store = stored "the store" (Keeper_chat_operation_store.open_or_create ~path) in
  let operation_id =
    ok "the operation's id" (Keeper_chat_operation.Operation_id.of_string "cut-operation")
  in
  let (_ : Keeper_chat_operation_queue.admission) =
    Keeper_chat_operation_queue.submit store ~now:10.0 ~operation_id ~source
      ~input:(`Assoc [ "message", `String "a asks 2" ])
    |> stored "the operation is queued"
  in
  (match stored "the operation runs" (Keeper_chat_operation_queue.claim_next store ~now:11.0) with
   | Some _ -> ()
   | None -> fail "the queued operation was not claimed");
  stored "the store is closed" (Keeper_chat_operation_store.close store)
;;

(* The start a server makes, in its order: every Keeper's Owner opens its
   store, then the step asks the Owners. Both Keepers were cut with a message
   open. One was in the middle of a chat operation, which goes on: its message
   waits for the turn that does. The other's turn has ended with its process. *)
let test_a_server_start_leaves_only_the_chat_turn_open =
  with_workspace
  @@ fun config ->
  let in_a_chat = place_left_open config "cut-in-a-chat" in
  let on_its_own = place_left_open config "cut-on-its-own" in
  store_a_running_operation in_a_chat;
  let forget_the_start = Server_bootstrap_loops.For_testing.reset_keeper_persistence_lifecycle in
  forget_the_start ();
  Fun.protect ~finally:forget_the_start
  @@ fun () ->
  Eio.Switch.run
  @@ fun sw ->
  check int "each Keeper has its Owner" 2
    (Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config
     |> Result.map_error Keeper_owner_registry.install_error_to_string
     |> ok "the Owners are installed");
  let (_ : Server_bootstrap_loops.prepared_keeper_persistence) =
    Server_bootstrap_loops.prepare_keeper_persistence ~accept_store_quarantine:false ~config ()
    |> Result.map_error Server_bootstrap_loops.keeper_persistence_prepare_error_to_string
    |> ok "the server's start"
  in
  check int "the chat operation's message is open" 1 (open_messages in_a_chat);
  check (list (pair string int)) "its cut turn ends before the message"
    [ "completed", 2; "process exited", 2 ]
    (closed_lines in_a_chat);
  check int "the other Keeper has no message open" 0 (open_messages on_its_own);
  check (list (pair string int)) "its cut turn ends after the message"
    [ "completed", 2; "process exited", 3 ]
    (closed_lines on_its_own)
;;

(* The step reads the head and the open messages' objects, not the history
   closed before them. Turn 1's bundle is gone: a closing that loaded the
   history would stop on it, and this one closes the open message. The hole
   stays for the next whole load to report. *)
let test_closing_reads_only_the_open_turn =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "closed-history-unread" in
  left_open place;
  let turn_one_bundle =
    match (known place).known_head.history.turns with
    | [ turn ] -> turn.bundle
    | turns -> failf "the head names turn 1 alone, not %d turns" (List.length turns)
  in
  Sys.remove (Keeper_checkpoint_object_store.path ~session_dir:place.session_dir turn_one_bundle);
  start ~closed_open:1 "the start after the kill" config
    "closed 1; closed process exited at 3, before [], own [0+1]";
  check int "no message is open" 0 (open_messages place);
  check bool "a whole load still stops on the missing turn" true
    (Result.is_error
       (Keeper_checkpoint_store.load_agent_core_exact_snapshot ~session_dir:place.session_dir
          ~session_id:place.session_id))
;;

(* A head this process only parsed, as every head is after a restart, names
   objects nobody looked for. Closing looks for the open ones only, so the
   head it installs is still unchecked, and the next save looks for absent
   objects as it would have. *)
let test_closing_keeps_the_rest_unchecked =
  with_workspace
  @@ fun config ->
  let place = persisted_keeper config "unchecked-head" in
  left_open place;
  (* The same bytes under a new file: the summary this process took when it
     saved no longer describes the file, so the next read parses it. *)
  let path = canonical_path place in
  let copy = path ^ ".copy" in
  Out_channel.with_open_bin copy (fun channel -> output_string channel (Fs_compat.load_file path));
  Unix.chmod copy 0o600;
  Unix.rename copy path;
  check bool "the head was only parsed" true
    ((known place).known_objects = Keeper_checkpoint_store_summary.Objects_unchecked);
  start ~closed_open:1 "the start after the kill" config
    "closed 1; closed process exited at 3, before [], own [0+1]";
  check int "no message is open" 0 (open_messages place);
  check bool "the closed head is still unchecked" true
    ((known place).known_objects = Keeper_checkpoint_store_summary.Objects_unchecked)
;;

(* A head copied under another session's name, with the open message's
   object beside it. The canonical path is built from the session, so the
   head that names another session is refused as the source check refuses
   it, and neither head changes. *)
let test_closing_refuses_a_head_of_another_session =
  with_workspace
  @@ fun config ->
  let owner = place_left_open config "head-owner" in
  let other = persisted_keeper config "head-copier" in
  let owner_head = (known owner).known_head in
  Fs_compat.save_file (canonical_path other) (Fs_compat.load_file (canonical_path owner));
  Unix.chmod (canonical_path other) 0o600;
  List.iter
    (fun digest ->
       let target = Keeper_checkpoint_object_store.path ~session_dir:other.session_dir digest in
       let shard = Filename.dirname target in
       List.iter
         (fun dir -> if not (Sys.file_exists dir) then Unix.mkdir dir 0o700)
         [ Filename.dirname shard; shard ];
       Fs_compat.save_file target
         (Fs_compat.load_file (Keeper_checkpoint_object_store.path ~session_dir:owner.session_dir digest));
       Unix.chmod target 0o600)
    owner_head.history.open_messages;
  (match Keeper_turn_log_closing.close_open other with
   | Not_closed
       (Save_not_installed
          (Keeper_checkpoint_store.Source_unavailable (Keeper_checkpoint_store.Ref_session_mismatch _)))
     -> ()
   | Nothing_open | Closed_open _ | Not_closed _ ->
     fail "a head naming another session is refused as another session's");
  check int "the copied head is still open" 1
    (List.length (known other).known_head.history.open_messages);
  (match Keeper_turn_log_recorder.now other with
   | Error (Head_unread (Store_error _)) -> ()
   | Error _ | Ok _ -> fail "a copied head cannot supply a mark to the new session");
  check int "the owner's head is still open" 1 (open_messages owner)
;;

let () =
  run "keeper_turn_log_process_start"
    [ ( "process start"
      , [ test_case "a Keeper with no log gets its first line" `Quick test_first_line
        ; test_case "a turn the process left open" `Quick test_a_turn_the_process_left_open
        ; test_case "an open turn that saved nothing" `Quick
            test_an_open_turn_that_saved_nothing
        ; test_case "open messages with no open turn are left" `Quick
            test_open_messages_with_no_open_turn_are_left
        ; test_case "a rolled-over turn killed after its Closed" `Quick
            test_a_rolled_over_turn_killed_after_its_closed
        ; test_case "a rolled-over turn killed before its Closed" `Quick
            test_a_rolled_over_turn_killed_before_its_closed
        ; test_case "a chat turn killed while it rolled over" `Quick
            test_a_chat_turn_killed_while_it_rolled_over
        ; test_case "a rolled-over turn whose Closed was not written" `Quick
            test_a_rolled_over_turn_whose_closed_was_not_written
        ; test_case "a chat operation killed twice" `Quick test_a_chat_operation_killed_twice
        ; test_case "an operation that cannot be read" `Quick
            test_an_operation_that_cannot_be_read
        ; test_case "a server start leaves only the chat turn open" `Quick
            test_a_server_start_leaves_only_the_chat_turn_open
        ; test_case "a closing save that fails" `Quick test_a_closing_save_that_fails
        ; test_case "closing reads only the open turn" `Quick test_closing_reads_only_the_open_turn
        ; test_case "closing keeps the rest unchecked" `Quick test_closing_keeps_the_rest_unchecked
        ; test_case "closing refuses a head of another session" `Quick
            test_closing_refuses_a_head_of_another_session
        ; test_case "a log that cannot be read" `Quick test_a_log_that_cannot_be_read
        ; test_case "a Keeper with no metadata" `Quick test_a_keeper_with_no_metadata
        ; test_case "each Keeper reports startup progress" `Quick
            test_each_keeper_reports_startup_progress
        ] )
    ; ( "store start"
      , [ test_case "the first line, and an open turn left open" `Quick test_a_store_start
        ; test_case "a turn that started the log" `Quick test_a_turn_that_started_the_log
        ; test_case "a torn first line" `Quick test_a_torn_first_line
        ; test_case "a Keeper with no metadata" `Quick test_a_store_start_with_no_metadata
        ] )
    ]
;;

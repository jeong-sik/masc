(** Tests for {!Masc.Keeper_session_record}: the writers a session has read
    stay until a clear ends the conversation, a stored row from before the
    clear does not belong to the next one, and a record that does not begin
    at a start or does not decode reads as not recorded (RFC
    a-turn-that-read-others-text-asks-before-acting-outward §3.3). *)

open Alcotest

module Record = Masc.Keeper_session_record
module Writer = Masc.Outside_text_writer
module L = Outside_text_laws

let person =
  match Authz_types.User_id.of_string "usr_1" with
  | Ok person -> person
  | Error error -> failwith (Authz_id.error_to_string error)
;;

let every_identity : Writer.identity list =
  [ L.Slack_account (Some "T1", "U1")
  ; L.Slack_account (None, "U2")
  ; L.Discord_account "D1"
  ; L.Masc_person person
  ; L.Operator_console
  ; L.Bot_app "B1"
  ; L.Web_domain "example.com"
  ; L.Addon_output ("radio", "news")
  ; L.Workspace
  ; L.Unknown_writer
  ]
;;

let render identity = Yojson.Safe.to_string (Writer.identity_to_json identity)

let test_identity_round_trip () =
  List.iter
    (fun identity ->
       match Writer.identity_of_json (Writer.identity_to_json identity) with
       | Ok decoded -> check string (render identity) (render identity) (render decoded)
       | Error detail -> fail detail)
    every_identity
;;

let refused json =
  match Writer.identity_of_json (Yojson.Safe.from_string json) with
  | Ok identity -> fail ("decoded " ^ render identity)
  | Error (_ : string) -> ()
;;

let test_identity_refusals () =
  refused {|{"kind":"stranger"}|};
  refused {|{"kind":"slack_account","user":"U1"}|};
  refused {|{"kind":"web_domain"}|};
  refused {|"unknown"|}
;;

let with_session_in f =
  Eio_main.run
  @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let root = Filename.temp_dir "session-record-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree root)
    (fun () -> f env (Record.place ~base_path:root ~keeper_name:"imp"))
;;

let with_session f = with_session_in (fun _env place -> f place)

let with_workers env ~count f =
  Eio.Switch.run
  @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:count (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests f
;;

let recorded place =
  match Record.record place with
  | L.Recorded writers -> List.sort compare (List.map render writers)
  | L.Unrecorded -> fail "the record did not read"
;;

let ok = function
  | Ok value -> value
  | Error detail -> fail detail
;;

let write_raw place text =
  Fs_compat.mkdir_p (Filename.dirname (Record.path place));
  Out_channel.with_open_gen
    [ Open_append; Open_creat; Open_binary ]
    0o600
    (Record.path place)
    (fun channel -> Out_channel.output_string channel text)
;;

let start = Masc_test_deps.start_session_record
let enter place writers = ok (Record.enter place writers)
let slack = L.Slack_account (Some "T1", "U1")
let web = L.Web_domain "example.com"
let same = check (list string)
let rendered writers = List.sort compare (List.map render writers)

let trace_id = ok (Keeper_id.Trace_id.of_string "trace-imp")
let turn absolute_turn =
  Ids.Turn_ref.make ~trace_id:(Keeper_id.Trace_id.to_string trace_id) ~absolute_turn
;;

(* Turns 1 to 4 ran, and the chat file holds 100 bytes. *)
let try_clear ~everything_went place =
  Record.clear place ~next_turn:(turn 5) ~chat_end:100 ~everything_went:(fun () -> everything_went)
;;

let clear ~everything_went place =
  match try_clear ~everything_went place with
  | Ok kept -> kept
  | Error (Record.Does_not_read { path }) -> fail ("the record does not read: " ^ path)
  | Error (Record.Line_not_written detail) -> fail detail
;;

let conversation place = Record.conversation place ~trace_id

let unrecorded what place =
  match Record.record place with
  | L.Unrecorded -> ()
  | L.Recorded (_ : Writer.identity list) -> fail what
;;

let line_count place = List.length (ok (Record.read_lines place))

let test_kept_until_a_clear () =
  with_session
  @@ fun place ->
  unrecorded "a session without a record read as clean" place;
  start place;
  same "started, nothing read" [] (recorded place);
  enter place [ slack ];
  enter place [ web ];
  same "both writers" (rendered [ slack; web ]) (recorded place);
  same "the clear leaves nobody" [] (rendered (clear ~everything_went:true place));
  same "a new conversation" [] (recorded place);
  enter place [ L.Unknown_writer ];
  same "read after the clear" [ render L.Unknown_writer ] (recorded place)
;;

(* A message the clear keeps, or a result nobody has read, was written by
   people of the ended conversation. *)
let test_a_clear_that_leaves_text_keeps_its_writers () =
  with_session
  @@ fun place ->
  start place;
  enter place [ slack ];
  same "the writers it keeps" [ render slack ] (rendered (clear ~everything_went:false place));
  same "are on record" [ render slack ] (recorded place)
;;

(* A Keeper that talked before the record existed: nobody can name who wrote
   what a late result of that conversation holds. *)
let test_a_clear_without_a_record () =
  with_session
  @@ fun place ->
  same "nobody left" [] (rendered (clear ~everything_went:true place));
  check bool "the record starts midway and is cleared" true
    (match Record.read_lines place with
     | Ok
         [ (1, Ok Record.Started_midway)
         ; (2, Ok (Record.Cleared ({ next_turn = { trace; number = 5 }; chat_end = 100 }, [])))
         ] -> String.equal trace (Keeper_id.Trace_id.to_string trace_id)
     | Ok _ | Error _ -> false);
  ok
    (Record.enter_late place
       (Record.Result_of_call { made_in = Some (turn 4); trace_id })
       ~store:(fun () -> Ok ()));
  same "its late result brings them back" [ render L.Unknown_writer ] (recorded place)
;;

(* The first append never returned, so the record says nothing. A turn leaves
   such a file as it is, and a clear begins the record. *)
let test_a_clear_after_a_cut_first_line () =
  with_session
  @@ fun place ->
  write_raw place "{\"kind\":\"star";
  unrecorded "half a line read as a record" place;
  check bool "nothing was cleared, so every row is its own" true
    (Record.holds_row (ok (conversation place)) ~turn:None ~chat_at:None);
  same "nobody left" [] (rendered (clear ~everything_went:true place));
  check int "the record begins and is cleared" 2 (line_count place);
  same "and reads" [] (recorded place)
;;

let test_older_session_is_unrecorded () =
  with_session
  @@ fun place ->
  write_raw place "{\"kind\":\"entered\",\"writers\":[{\"kind\":\"unknown\"}]}\n";
  unrecorded "a record without its start read as complete" place
;;

let bad_line = "{\"kind\":\"entered\",\"writers\":[{\"kind\":\"stranger\"}]}\n"

let test_bad_line_is_unrecorded () =
  with_session
  @@ fun place ->
  start place;
  enter place [ slack ];
  write_raw place bad_line;
  unrecorded "a line that does not decode was skipped" place;
  check bool "a clear cannot mend it" true
    (match try_clear ~everything_went:true place with
     | Error (Record.Does_not_read { path }) -> String.equal path (Record.path place)
     | Error (Record.Line_not_written (_ : string)) | Ok (_ : Writer.identity list) -> false);
  check int "and adds no line" 3 (line_count place);
  check bool "nobody can say where the conversation starts" true
    (Result.is_error (conversation place))
;;

let test_torn_tail_is_no_line () =
  with_session
  @@ fun place ->
  start place;
  enter place [ slack ];
  write_raw place "{\"kind\":\"started\"}";
  same "the unfinished start is not a line" [ render slack ] (recorded place)
;;

let test_rows_of_the_running_conversation () =
  with_session
  @@ fun place ->
  let holds what expected ~turn ~chat_at =
    check bool what expected (Record.holds_row (ok (conversation place)) ~turn ~chat_at)
  in
  holds "never cleared" true ~turn:(Some (turn 1)) ~chat_at:(Some 0);
  start place;
  holds "recorded and never cleared" true ~turn:None ~chat_at:None;
  let (_ : Writer.identity list) = clear ~everything_went:true place in
  check int "the chat starts where the clear left it" 100
    (Record.chat_start (ok (conversation place)));
  holds "a turn before the clear" false ~turn:(Some (turn 4)) ~chat_at:None;
  holds "a turn after it" true ~turn:(Some (turn 5)) ~chat_at:None;
  holds "a chat row before the clear" false ~turn:None ~chat_at:(Some 99);
  holds "a chat row after it" true ~turn:None ~chat_at:(Some 100);
  holds "an old turn's row that was written late" false ~turn:(Some (turn 4))
    ~chat_at:(Some 120);
  holds "a row that names neither" false ~turn:None ~chat_at:None;
  (* The Keeper runs in another trace by now, which began after the clear. *)
  let later = "trace-later" in
  let in_later =
    ok (Record.conversation place ~trace_id:(ok (Keeper_id.Trace_id.of_string later)))
  in
  let holds what expected turn =
    check bool what expected (Record.holds_row in_later ~turn:(Some turn) ~chat_at:None)
  in
  holds "a turn of the later trace" true (Ids.Turn_ref.make ~trace_id:later ~absolute_turn:1);
  holds "a turn between the clear and that trace" true (turn 5);
  holds "a turn before the clear, as ever" false (turn 4)
;;

(* The arguments of a call come back with its result, and the model wrote
   them after it read the conversation the call was made in. *)
let test_late_results () =
  with_session
  @@ fun place ->
  let late kind = ok (Record.enter_late place kind ~store:(fun () -> Ok ())) in
  let result made_in = Record.Result_of_call { made_in; trace_id } in
  start place;
  enter place [ slack ];
  let (_ : Writer.identity list) = clear ~everything_went:true place in
  late (result (Some (turn 5)));
  same "a call of the running conversation adds nobody" [] (recorded place);
  late (result (Some (turn 4)));
  same "a call from before the clear brings its writers back" [ render slack ] (recorded place);
  let (_ : Writer.identity list) = clear ~everything_went:true place in
  let row ?(trace_id = Some trace_id) made_in = Record.Stored_row { made_in; trace_id } in
  late (row []);
  same "a row somebody else wrote names no writer" [ render L.Unknown_writer ] (recorded place);
  late (row [ Some (turn 5) ]);
  same "nor does one of the running conversation bring anybody back"
    [ render L.Unknown_writer ] (recorded place);
  late (row [ Some (turn 4) ]);
  same "one from before the clear does" (rendered [ slack; L.Unknown_writer ]) (recorded place);
  let (_ : Writer.identity list) = clear ~everything_went:true place in
  late (row ~trace_id:None [ Some (turn 5) ]);
  same "and so does any while the running trace is not known"
    (rendered [ slack; L.Unknown_writer ]) (recorded place);
  let (_ : Writer.identity list) = clear ~everything_went:true place in
  late (result None);
  same "a call nobody noted the turn of" (rendered [ slack; L.Unknown_writer ]) (recorded place);
  let (_ : Writer.identity list) = clear ~everything_went:true place in
  ok (Record.enter_turn place ~trace_id ~number:5 ~made_in:[ Some (turn 4) ] [ web ]);
  same "a turn that takes such a call up" (rendered [ slack; web; L.Unknown_writer ])
    (recorded place)
;;

let is_locked place =
  let lock_path = Filename.concat (Filename.dirname (Record.path place)) "session-record.lock" in
  match File_lock_eio.try_with_durable_lock_observed ~lock_path ignore with
  | File_lock_eio.Lock_held_elsewhere -> true
  | File_lock_eio.Lock_attempted
      (File_lock_eio.Lock_not_acquired _ | File_lock_eio.Body_completed _) -> false
;;

(* A clear begins the record of a Keeper that has none. Until the late result
   is stored it has to wait, or it takes the result for one that never was. *)
let test_a_late_result_without_a_record () =
  with_session
  @@ fun place ->
  let folder = Filename.dirname (Record.path place) in
  let store_late () =
    let locked = ref None in
    ok
      (Record.enter_late place
         (Record.Result_of_call { made_in = Some (turn 1); trace_id })
         ~store:(fun () ->
           locked := Some (is_locked place);
           Ok ()));
    !locked
  in
  check (option bool) "stored for a Keeper that is gone" (Some false) (store_late ());
  check bool "whose folder is not made again" false (Sys.file_exists folder);
  Fs_compat.mkdir_p folder;
  check (option bool) "stored under the lock of the Keeper that is there" (Some true)
    (store_late ());
  check bool "a late result starts no record" false (Sys.file_exists (Record.path place))
;;

let test_a_late_result_is_stored_after_its_writers () =
  with_session
  @@ fun place ->
  start place;
  enter place [ slack ];
  let (_ : Writer.identity list) = clear ~everything_went:true place in
  let late = Record.Result_of_call { made_in = Some (turn 1); trace_id } in
  let seen = ref [] in
  let store () =
    seen := recorded place;
    Error "the store refused"
  in
  check bool "the store's refusal goes back" true
    (Result.is_error (Record.enter_late place late ~store));
  same "the writers were on record first" [ render slack ] !seen;
  Sys.remove (Record.path place);
  Unix.mkdir (Record.path place) 0o700;
  let stored = ref false in
  let store () =
    stored := true;
    Ok ()
  in
  check bool "a record that takes no line refuses" true
    (Result.is_error (Record.enter_late place late ~store));
  check bool "nothing is stored without its writers" false !stored
;;

let test_enter_adds_what_is_missing () =
  with_session
  @@ fun place ->
  enter place [ slack ];
  check int "an unrecorded session gets no line" 0 (line_count place);
  start place;
  enter place [ slack; web; slack ];
  check
    (list string)
    "both writers"
    (List.sort compare [ render slack; render web ])
    (recorded place);
  check int "one line for the call" 2 (line_count place);
  enter place [ web ];
  enter place [];
  check int "writers on record add no line" 2 (line_count place);
  enter place [ web; L.Unknown_writer ];
  check int "a new writer adds a line" 3 (line_count place);
  check
    (list string)
    "the new writer is held"
    (List.sort compare [ render slack; render web; render L.Unknown_writer ])
    (recorded place)
;;

(* Two calls of one turn can enter from two workers. A call that read the
   record before the other's line was on it would write the writers again. *)
let test_enters_on_two_workers () =
  with_session_in
  @@ fun env place ->
  start place;
  with_workers env ~count:2 (fun () ->
    Eio.Fiber.all (List.init 8 (fun _ () -> enter place [ slack; web ])));
  check int "the first call's line holds for the rest" 2 (line_count place);
  same "both writers" (rendered [ slack; web ]) (recorded place)
;;

(* [store] holds the record's lock and needs the only worker, where a call is
   already waiting for that lock. *)
let test_a_store_gets_the_worker_a_call_waits_on () =
  with_session_in
  @@ fun env place ->
  start place;
  let locked, lock_taken = Eio.Promise.create () in
  let store () =
    Eio.Promise.resolve lock_taken ();
    Eio.Fiber.yield ();
    Domain_pool_ref.submit_io_or_inline ~name:"store" (fun () -> Ok ())
  in
  with_workers env ~count:1 (fun () ->
    Eio.Fiber.both
      (fun () ->
         ok
           (Record.enter_late place
              (Record.Result_of_call { made_in = Some (turn 4); trace_id })
              ~store))
      (fun () ->
         Eio.Promise.await locked;
         enter place [ slack ]));
  check bool "the call entered after the store" true
    (List.mem (render slack) (recorded place))
;;

let test_continuation_starts_midway () =
  with_session
  @@ fun place ->
  let continue_with writers =
    ok (Record.enter_continuation place ~trace_id ~made_in:[] writers)
  in
  continue_with [];
  check
    (list string)
    "nobody wrote down who wrote what was there"
    [ render L.Unknown_writer ]
    (recorded place);
  enter place [ slack ];
  continue_with [ L.Unknown_writer; slack ];
  check int "one start and one writer" 2 (line_count place);
  check
    (list string)
    "a writer who arrives joins the unknown ones"
    (List.sort compare [ render slack; render L.Unknown_writer ])
    (recorded place)
;;

(* A directory where the record file goes: every read of it fails. *)
let test_enter_refuses_an_unreadable_record () =
  with_session
  @@ fun place ->
  start place;
  Sys.remove (Record.path place);
  Unix.mkdir (Record.path place) 0o700;
  (match Record.enter place [ slack ] with
   | Error (_ : string) -> ()
   | Ok () -> fail "a record that could not be read let the text in");
  check bool "a clear may do better once it can be read" true
    (match try_clear ~everything_went:true place with
     | Error (Record.Line_not_written (_ : string)) -> true
     | Error (Record.Does_not_read _) | Ok (_ : Writer.identity list) -> false)
;;

let () =
  run
    "keeper_session_record"
    [ ( "identity"
      , [ test_case "every identity round-trips" `Quick test_identity_round_trip
        ; test_case "unknown kinds and missing fields refuse" `Quick test_identity_refusals
        ] )
    ; ( "record"
      , [ test_case "writers stay until a clear" `Quick test_kept_until_a_clear
        ; test_case "a clear that leaves text keeps its writers" `Quick
            test_a_clear_that_leaves_text_keeps_its_writers
        ; test_case "a clear without a record" `Quick test_a_clear_without_a_record
        ; test_case "a clear after a cut first line" `Quick
            test_a_clear_after_a_cut_first_line
        ; test_case "rows of the running conversation" `Quick
            test_rows_of_the_running_conversation
        ; test_case "a late result brings its writers" `Quick test_late_results
        ; test_case "a late result without a record" `Quick test_a_late_result_without_a_record
        ; test_case "a late result is stored after its writers" `Quick
            test_a_late_result_is_stored_after_its_writers
        ; test_case "a record without its start is unrecorded" `Quick
            test_older_session_is_unrecorded
        ; test_case "a bad line reads as unrecorded" `Quick test_bad_line_is_unrecorded
        ; test_case "an unfinished append is no line" `Quick test_torn_tail_is_no_line
        ; test_case "entering adds only the writers not held" `Quick
            test_enter_adds_what_is_missing
        ; test_case "calls on two workers write one line" `Quick test_enters_on_two_workers
        ; test_case "a store gets the worker a call waits on" `Quick
            test_a_store_gets_the_worker_a_call_waits_on
        ; test_case "a continuation without a record starts it midway" `Quick
            test_continuation_starts_midway
        ; test_case "entering refuses a record it cannot read" `Quick
            test_enter_refuses_an_unreadable_record
        ] )
    ]
;;

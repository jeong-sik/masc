(** Tests for {!Masc.Keeper_session_record}: the writers a session has read
    stay until its conversation starts empty again, and a record that does
    not begin at a start or does not decode reads as not recorded (RFC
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

(* The session lock is a sibling of the session directory, so both live in
   one temporary root. *)
let with_session f =
  Eio_main.run
  @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let root = Filename.temp_dir "session-record-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree root)
    (fun () -> f (Filename.concat root "trace"))
;;

let recorded session_dir =
  match Record.record ~session_dir with
  | L.Recorded writers -> List.sort compare (List.map render writers)
  | L.Unrecorded -> fail "the record did not read"
;;

let append session_dir line =
  match Record.append ~session_dir line with
  | Ok () -> ()
  | Error detail -> fail detail
;;

let slack = L.Slack_account (Some "T1", "U1")
let web = L.Web_domain "example.com"

let unrecorded what session_dir =
  match Record.record ~session_dir with
  | L.Unrecorded -> ()
  | L.Recorded (_ : Writer.identity list) -> fail what
;;

let test_kept_until_started () =
  with_session
  @@ fun session_dir ->
  unrecorded "a session without a record read as clean" session_dir;
  append session_dir Record.Started;
  check (list string) "started, nothing read" [] (recorded session_dir);
  append session_dir (Record.Entered [ slack ]);
  append session_dir (Record.Entered [ web ]);
  check
    (list string)
    "both writers"
    (List.sort compare [ render slack; render web ])
    (recorded session_dir);
  append session_dir Record.Started;
  check (list string) "a start ends them" [] (recorded session_dir);
  append session_dir (Record.Entered [ L.Unknown_writer ]);
  check (list string) "read after the start" [ render L.Unknown_writer ] (recorded session_dir)
;;

let test_older_session_is_unrecorded () =
  with_session
  @@ fun session_dir ->
  append session_dir (Record.Entered [ slack ]);
  unrecorded "a record without its start read as complete" session_dir
;;

let write_raw session_dir text =
  Out_channel.with_open_gen
    [ Open_append; Open_creat; Open_binary ]
    0o600
    (Record.path ~session_dir)
    (fun channel -> Out_channel.output_string channel text)
;;

let test_bad_line_is_unrecorded () =
  with_session
  @@ fun session_dir ->
  append session_dir Record.Started;
  append session_dir (Record.Entered [ slack ]);
  write_raw session_dir "{\"kind\":\"entered\",\"writers\":[{\"kind\":\"stranger\"}]}\n";
  unrecorded "a line that does not decode was skipped" session_dir;
  append session_dir Record.Started;
  check (list string) "an emptied conversation starts again" [] (recorded session_dir)
;;

let test_torn_tail_is_no_line () =
  with_session
  @@ fun session_dir ->
  append session_dir Record.Started;
  append session_dir (Record.Entered [ slack ]);
  write_raw session_dir "{\"kind\":\"started\"}";
  check (list string) "the unfinished start is not a line" [ render slack ] (recorded session_dir)
;;

let enter session_dir writers =
  match Record.enter ~session_dir writers with
  | Ok () -> ()
  | Error detail -> fail detail
;;

let line_count session_dir =
  match Record.read_lines ~session_dir with
  | Ok lines -> List.length lines
  | Error detail -> fail detail
;;

let test_enter_adds_what_is_missing () =
  with_session
  @@ fun session_dir ->
  enter session_dir [ slack ];
  check int "an unrecorded session gets no line" 0 (line_count session_dir);
  append session_dir Record.Started;
  enter session_dir [ slack; web; slack ];
  check
    (list string)
    "both writers"
    (List.sort compare [ render slack; render web ])
    (recorded session_dir);
  check int "one line for the call" 2 (line_count session_dir);
  enter session_dir [ web ];
  enter session_dir [];
  check int "writers on record add no line" 2 (line_count session_dir);
  enter session_dir [ web; L.Unknown_writer ];
  check int "a new writer adds a line" 3 (line_count session_dir);
  check
    (list string)
    "the new writer is held"
    (List.sort compare [ render slack; render web; render L.Unknown_writer ])
    (recorded session_dir)
;;

let test_continuation_starts_midway () =
  with_session
  @@ fun session_dir ->
  let continue_with writers =
    match Record.enter_continuation ~session_dir writers with
    | Ok () -> ()
    | Error detail -> fail detail
  in
  Unix.mkdir session_dir 0o700;
  write_raw session_dir "{\"kind\":\"started\"}";
  continue_with [];
  check
    (list string)
    "nobody wrote down who wrote what was there"
    [ render L.Unknown_writer ]
    (recorded session_dir);
  enter session_dir [ slack ];
  continue_with [ L.Unknown_writer; slack ];
  check int "one start and one writer" 2 (line_count session_dir);
  check
    (list string)
    "a writer who arrives joins the unknown ones"
    (List.sort compare [ render slack; render L.Unknown_writer ])
    (recorded session_dir)
;;

(* A directory where the record file goes: every read of it fails. *)
let test_enter_refuses_an_unreadable_record () =
  with_session
  @@ fun session_dir ->
  append session_dir Record.Started;
  Sys.remove (Record.path ~session_dir);
  Unix.mkdir (Record.path ~session_dir) 0o700;
  match Record.enter ~session_dir [ slack ] with
  | Error (_ : string) -> ()
  | Ok () -> fail "a record that could not be read let the text in"
;;

let () =
  run
    "keeper_session_record"
    [ ( "identity"
      , [ test_case "every identity round-trips" `Quick test_identity_round_trip
        ; test_case "unknown kinds and missing fields refuse" `Quick test_identity_refusals
        ] )
    ; ( "record"
      , [ test_case "writers stay until a start" `Quick test_kept_until_started
        ; test_case "a record without its start is unrecorded" `Quick
            test_older_session_is_unrecorded
        ; test_case "a bad line reads as unrecorded" `Quick test_bad_line_is_unrecorded
        ; test_case "an unfinished append is no line" `Quick test_torn_tail_is_no_line
        ; test_case "entering adds only the writers not held" `Quick
            test_enter_adds_what_is_missing
        ; test_case "a continuation without a record starts it midway" `Quick
            test_continuation_starts_midway
        ; test_case "entering refuses a record it cannot read" `Quick
            test_enter_refuses_an_unreadable_record
        ] )
    ]
;;

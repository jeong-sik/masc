(* since_seq replay. The journal re-folded from [Projection.initial]
   reproduces the live SSE bytes from the held seq on, that seq included;
   frame ids are positions (seq, index), so entries with no frame leave gaps;
   the stream request parser admits [since_seq] only absent or as an integer
   >= 0, the reconnect dedup keeps an event the journal lost, and the
   handler-side replay never raises into the server switch. *)

open Masc
module E = Keeper_chat_events
module L = Keeper_chat_event_log
module Blocks = Keeper_chat_blocks
module Projection = Server_keeper_chat_agui_projection
module Replay = Server_keeper_chat_replay
module Pump = Server_sse_pump
module Sse = Server_sse_response

(* Seq 3 is a connector-only block: journaled, never on the SSE wire. *)
let events : E.keeper_chat_event list =
  [ E.Run_started { run_id = "run-replay"; thread_id = "keeper:replay" }
  ; E.Text_message_start { message_id = "msg-replay"; role = E.Assistant }
  ; E.Text_delta {text="alpha "; response=Server_text}
  ; E.Status_block { kind = Blocks.Continuation_checkpoint }
  ; E.Text_delta {text="beta "; response=Server_text}
  ; E.Text_delta {text="gamma"; response=Server_text}
  ; E.Reply_details
      { terminal_stream_scope = None; reply = "alpha beta gamma"
      ; turn_outcome = Keeper_turn_outcome.Visible_reply
      ; turn_ref = Ids.Turn_ref.make ~trace_id:"trace-replay" ~absolute_turn:1
      }
  ; E.Text_message_end
  ; E.Run_finished { run_id = "run-replay" }
  ]

let timestamps =
  List.mapi (fun i _ -> 1_762_300_000.0 +. (float_of_int i *. 0.25)) events

let journaled : L.journaled_event list =
  List.mapi
    (fun seq (ts, event) -> { L.seq; ts; event })
    (List.combine timestamps events)

let frame (position, event) = Ag_ui.chat_event_to_sse ~position event

(* The first frame of the event at [seq]. The fixture's first text delta
   (seq 2) opens the message, so it has two frames, 2:0 and 2:1. *)
let at seq = Chat_frame_position.first ~seq

(* What the live adapter wrote: fold every event from [initial] with its own
   timestamp and tag each frame with its position. *)
let live_frames () =
  let _, rev =
    List.fold_left
      (fun (projection, acc) (entry : L.journaled_event) ->
         let projection, projected =
           Projection.project
             ~seq:entry.seq
             ~timestamp:entry.ts
             ~redact_text:Fun.id

             projection
             entry.event
         in
         ( projection
         , List.rev_append
             (List.map (fun (position, event) -> position, frame (position, event)) projected)
             acc ))
      (Projection.initial, [])
      journaled
  in
  List.rev rev

let replay resume =
  Replay.replay ~redact_text:Fun.id ~resume journaled

let from seq = Replay.From_seq seq

let seqs pairs = List.map (fun ((position : Chat_frame_position.t), _) -> position.seq) pairs
let ids pairs = List.map (fun (position, value) -> Chat_frame_position.to_sse_id position, value) pairs
let from_seq seq pairs =
  List.filter (fun ((position : Chat_frame_position.t), _) -> position.seq >= seq) pairs

let test_suffix_reproduces_live_bytes () =
  let replayed = replay (from 4) |> List.map (fun pair -> fst pair, frame pair) in
  let expected = live_frames () |> from_seq 4 in
  Alcotest.(check (list int)) "suffix seqs, the held seq included" [ 4; 5; 6; 7; 8 ] (seqs replayed);
  Alcotest.(check (list (pair string string)))
    "suffix frames are the live frames, byte for byte"
    (ids expected)
    (ids replayed)

(* A client holds the position of the last frame it read and resumes from
   its seq; the replay sends that seq's frames again and the client drops
   the ones at or before its position. Cut after every live frame: what the
   client keeps is exactly the live frames after the cut, none missing and
   none twice. *)
let test_resume_from_a_held_position_has_no_gap_or_overlap () =
  let live = live_frames () in
  List.iter
    (fun ((held : Chat_frame_position.t), _) ->
       let after_held pairs =
         List.filter (fun (position, _) -> Chat_frame_position.compare position held > 0) pairs
       in
       let kept = replay (from held.seq) |> List.map (fun pair -> fst pair, frame pair) |> after_held in
       Alcotest.(check (list (pair string string)))
         ("resumed after " ^ Chat_frame_position.to_sse_id held)
         (ids (after_held live))
         (ids kept))
    live

let test_whole_turn_replays_everything () =
  let replayed = replay Replay.Whole_turn in
  Alcotest.(check (list string))
    "every frame's position: the per-turn message start (1) and the status block (3) have no frame, the first text (2) opens the message"
    [ "0:0"; "2:0"; "2:1"; "4:0"; "5:0"; "6:0"; "7:0"; "8:0" ]
    (List.map (fun (position, _) -> Chat_frame_position.to_sse_id position) replayed);
  Alcotest.(check (list string))
    "whole-turn frames equal the live frames"
    (live_frames () |> List.map snd)
    (List.map frame replayed)

let test_cut_at_or_past_the_end () =
  Alcotest.(check (list int)) "at the last seq, only its frame" [ 8 ] (seqs (replay (from 8)));
  Alcotest.(check (list int)) "past the last seq, nothing" [] (seqs (replay (from 40)))

let test_frame_id_is_the_position () =
  List.iter
    (fun ((position : Chat_frame_position.t), event) ->
       let text = frame (position, event) in
       let prefix = Printf.sprintf "id: %d:%d\n" position.seq position.index in
       Alcotest.(check bool)
         (Printf.sprintf "frame %d starts with its id line" position.seq)
         true
         (String.length text >= String.length prefix
          && String.equal (String.sub text 0 (String.length prefix)) prefix))
    (replay Replay.Whole_turn)

(* The fold must start at [initial]: the delta at seq 4 carries the message
   and run identity established at seqs 0 and 1, before the cut. Folding the
   suffix alone from [initial] loses both, and the bytes show it. *)
let test_projection_state_before_the_cut_is_kept () =
  let from_cut_only =
    Replay.replay
      ~redact_text:Fun.id
      ~resume:Replay.Whole_turn
      (List.filter (fun (entry : L.journaled_event) -> entry.seq >= 4) journaled)
    |> List.map frame
  in
  let full_fold = replay (from 4) |> List.map frame in
  Alcotest.(check bool)
    "a suffix-only fold produces different bytes"
    false
    (List.equal String.equal from_cut_only full_fold);
  Alcotest.(check (list string))
    "the full fold equals the live suffix"
    (live_frames () |> from_seq 4 |> List.map snd)
    full_fold

(* A continuation turn whose [Run_started] missed the fail-open journal puts
   its tool events after the previous turn closed. Those frames are dropped
   (no open turn, no seq to name them), but the body, earlier turns and the
   terminal frame of the same operation must still replay; the fold must
   not take the whole replay with the one unprojectable event. *)
let test_a_tool_event_with_no_open_turn_drops_only_its_frame () =
  let orphan : E.keeper_chat_event list =
    [ E.Run_started { run_id = "run-orphan"; thread_id = "keeper:orphan" }
    ; E.Text_message_start { message_id = "msg-orphan"; role = E.Assistant }
    ; E.Text_delta { text = "before"; response = Server_text }
    ; E.Text_message_end
    ; E.Run_finished { run_id = "run-orphan" }
    ; E.Tool_call_start
        { occurrence = { stream_scope = 0; provider_message_id = None; block_index = 0 }
        ; tool_call_id = Some "orphan-call"
        ; tool_call_name = "Read"
        }
    ; E.Text_message_start { message_id = "msg-orphan-2"; role = E.Assistant }
    ; E.Text_delta { text = "after"; response = Server_text }
    ; E.Text_message_end
    ; E.Run_finished { run_id = "run-orphan" }
    ]
  in
  let orphan_journaled : L.journaled_event list =
    List.mapi
      (fun seq event ->
        { L.seq; ts = 1_762_300_000.0 +. (float_of_int seq *. 0.25); event })
      orphan
  in
  let replayed =
    Replay.replay ~redact_text:Fun.id ~resume:Replay.Whole_turn orphan_journaled
  in
  Alcotest.(check (list string))
    "every frame but those after the closed turn: the tool call (5) and the text (7, 8) have no turn to name them"
    [ "0:0"; "2:0"; "2:1"; "3:0"; "4:0"; "9:0" ]
    (List.map (fun (position, _) -> Chat_frame_position.to_sse_id position) replayed);
  Alcotest.(check bool)
    "the terminal frame survived"
    true
    (List.exists (fun ((position : Chat_frame_position.t), _) -> position.seq = 9) replayed)

(* A provider snapshot of a call's whole arguments text reaches a 1.0
   client, which only appends (RFC-agui-1-0-conformance Q5): the first one
   as the whole text, one that extends the text as the added part, the same
   text again as nothing, and one that rewrites it as
   masc.KEEPER_TOOL_CALL_ARGS_REPLACED. A replay from inside the call rebuilds
   what was sent, so it writes the same frames. *)
let test_argument_snapshots_append_or_replace () =
  let occurrence : E.tool_stream_occurrence =
    { stream_scope = 1; provider_message_id = None; block_index = 0 }
  in
  let snapshot text =
    E.Tool_call_args_snapshot { occurrence; tool_call_id = Some "call-1"; snapshot = text }
  in
  let journal : L.journaled_event list =
    List.mapi
      (fun seq event -> { L.seq; ts = 1_762_300_000.0 +. (float_of_int seq *. 0.25); event })
      [ E.Run_started { run_id = "run-args"; thread_id = "keeper:args" }
      ; E.Tool_call_start { occurrence; tool_call_id = Some "call-1"; tool_call_name = "Read" }
      ; snapshot {|{"a":|}
      ; snapshot {|{"a":1}|}
      ; snapshot {|{"a":1}|}
      ; snapshot {|{"b":2}|}
      ; E.Tool_call_args { occurrence; tool_call_id = Some "call-1"; delta = "" }
      ; E.Tool_call_end { occurrence; tool_call_id = Some "call-1" }
      ]
  in
  let described frames =
    List.map
      (fun (position, event) ->
         let open Yojson.Safe.Util in
         let json = Ag_ui.event_to_json event in
         let detail =
           match json |> member "type" |> to_string with
           | "TOOL_CALL_ARGS" -> "TOOL_CALL_ARGS " ^ (json |> member "delta" |> to_string)
           | "CUSTOM" ->
             (match json |> member "name" |> to_string with
              | "masc.KEEPER_TOOL_CALL_ARGS_REPLACED" as name ->
                name ^ " " ^ (json |> member "value" |> member "snapshot" |> to_string)
              | name -> name)
           | kind -> kind
         in
         Chat_frame_position.to_sse_id position, detail)
      frames
  in
  let whole = described (Replay.replay ~redact_text:Fun.id ~resume:Replay.Whole_turn journal) in
  Alcotest.(check (list (pair string string)))
    "the whole text, the added part, nothing, the replacement, then the empty delta as sent"
    [ "0:0", "masc.KEEPER_TURN_STARTED"
    ; "1:0", "TOOL_CALL_START"
    ; "2:0", {|TOOL_CALL_ARGS {"a":|}
    ; "3:0", "TOOL_CALL_ARGS 1}"
    ; "5:0", {|masc.KEEPER_TOOL_CALL_ARGS_REPLACED {"b":2}|}
    ; "6:0", "TOOL_CALL_ARGS "
    ; "7:0", "TOOL_CALL_END"
    ]
    whole;
  Alcotest.(check (list (pair string string)))
    "a replay from the extending snapshot rebuilds what was sent"
    (List.filter (fun (id, _) -> not (List.mem id [ "0:0"; "1:0"; "2:0" ])) whole)
    (described (Replay.replay ~redact_text:Fun.id ~resume:(from 3) journal))

let body ?since_seq () =
  let base =
    {|"request_id":"req-replay-fixture","name":"luna","message":"hello"|}
  in
  match since_seq with
  | None -> "{" ^ base ^ "}"
  | Some raw -> "{" ^ base ^ {|,"since_seq":|} ^ raw ^ "}"

let parse_ok body =
  match Server_routes_http_keeper_stream.For_testing.parse_request ~media_store:(Agent_core.History.Memory_store.create ()) body with
  | Ok payload -> payload
  | Error err -> Alcotest.fail ("expected parse to succeed: " ^ err)

let position_testable =
  let pp formatter position =
    Format.pp_print_string formatter (L.replay_position_to_string position)
  in
  Alcotest.testable pp ( = )

let resume_testable =
  let pp formatter resume = Format.pp_print_string formatter (Replay.resume_to_string resume) in
  Alcotest.testable pp ( = )

(* The wire: an absent [since_seq] is the whole turn, [n >= 0] is the seq of
   the last frame received. There is no sentinel integer for the whole turn. *)
let test_parser_reads_since_seq () =
  Alcotest.(check resume_testable)
    "absent asks for the whole turn"
    Replay.Whole_turn
    (parse_ok (body ())).since_seq;
  Alcotest.(check resume_testable)
    "a received seq"
    (Replay.From_seq 12)
    (parse_ok (body ~since_seq:"12" ())).since_seq;
  Alcotest.(check resume_testable)
    "0 resumes at seq 0"
    (Replay.From_seq 0)
    (parse_ok (body ~since_seq:"0" ())).since_seq

let test_parser_rejects_malformed_since_seq () =
  List.iter
    (fun raw ->
       match Server_routes_http_keeper_stream.For_testing.parse_request ~media_store:(Agent_core.History.Memory_store.create ()) (body ~since_seq:raw ()) with
       | Ok _ -> Alcotest.fail ("since_seq " ^ raw ^ " was accepted")
       | Error message ->
         Alcotest.(check bool)
           ("rejection names the field for " ^ raw)
           true
           (Astring.String.is_infix ~affix:"since_seq" message))
    [ "-1"; "-2"; {|"12"|}; "1.5"; "null" ]

(* The two spellings of a position are inverses: the request side omits the
   whole turn, the response side writes it as null. *)
let test_replay_position_round_trips_both_spellings () =
  List.iter
    (fun position ->
       Alcotest.(check (option position_testable))
         ("request spelling round-trips " ^ L.replay_position_to_string position)
         (Some position)
         (L.replay_position_of_wire (L.replay_position_to_wire position));
       Alcotest.(check (option position_testable))
         ("response spelling round-trips " ^ L.replay_position_to_string position)
         (Some position)
         (L.replay_position_of_yojson (L.replay_position_to_yojson position)))
    [ L.Whole_turn; L.After_seq 0; L.After_seq 12 ];
  Alcotest.(check (option position_testable))
    "a negative integer is no position on the request side"
    None
    (L.replay_position_of_wire (Some (-1)));
  Alcotest.(check (option position_testable))
    "a negative integer is no position on the response side"
    None
    (L.replay_position_of_yojson (`Int (-1)));
  Alcotest.(check (option position_testable))
    "a string is no position"
    None
    (L.replay_position_of_yojson (`String "12"));
  Alcotest.(check position_testable)
    "a seq past the position advances it"
    (L.After_seq 7)
    (L.replay_position_advance (L.After_seq 3) 7);
  Alcotest.(check position_testable)
    "a seq at or before the position leaves it"
    (L.After_seq 7)
    (L.replay_position_advance (L.After_seq 7) 7);
  Alcotest.(check position_testable)
    "any seq advances the whole turn"
    (L.After_seq 0)
    (L.replay_position_advance L.Whole_turn 0)

(* ---- handler side: typed reads, dedup, and the exception boundary ---- *)

let rec remove_tree path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then begin
      Sys.readdir path
      |> Array.iter (fun name -> remove_tree (Filename.concat path name));
      Unix.rmdir path
    end
    else Sys.remove path

let temp_base_path prefix =
  Filename.concat
    (Filename.get_temp_dir_name ())
    (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.bits ()))

let with_base prefix f =
  let base_dir = temp_base_path prefix in
  Fun.protect
    ~finally:(fun () -> try remove_tree base_dir with _ -> ())
    (fun () -> f base_dir)

let keeper_name = "replay-keeper"
let operation_id = "req-replay-op"

let write_journal ~base_dir entries =
  let journal = L.open_journal ~base_dir ~keeper_name ~operation_id () in
  L.append_batch journal entries;
  L.journal_path ~base_dir ~keeper_name ~operation_id

let test_read_result_names_missing_corrupt_and_unreadable () =
  with_base "keeper-chat-replay-read" (fun base_dir ->
    let path = L.journal_path ~base_dir ~keeper_name ~operation_id in
    (match L.read_journal_path_result path with
     | Error (L.Journal_unsupported_version version) -> Alcotest.fail (L.version_mismatch_to_string version)
     | Error L.Journal_missing -> ()
     | Error (L.Journal_unreadable d) -> Alcotest.fail ("missing read as unreadable: " ^ d)
     | Error (L.Journal_corrupt d) -> Alcotest.fail ("missing read as corrupt: " ^ d)
     | Ok _ -> Alcotest.fail "missing journal read as entries");
    let path = write_journal ~base_dir journaled in
    (match L.read_journal_path_result path with
     | Ok entries ->
       Alcotest.(check int) "every line decodes" (List.length journaled) (List.length entries)
     | Error _ -> Alcotest.fail "a written journal must read back");
    let oc = open_out_gen [ Open_append; Open_wronly ] 0o600 path in
    output_string oc "this line is not an envelope\n";
    close_out oc;
    (match L.read_journal_path_result path with
     | Error (L.Journal_corrupt _) -> ()
     | Error (L.Journal_unsupported_version version) -> Alcotest.fail (L.version_mismatch_to_string version)
     | Error L.Journal_missing -> Alcotest.fail "corrupt read as missing"
     | Error (L.Journal_unreadable d) -> Alcotest.fail ("corrupt read as unreadable: " ^ d)
     | Ok _ -> Alcotest.fail "a corrupt line decoded");
    (* root reads a 0o000 file, so the classification cannot be observed there. *)
    if Unix.geteuid () <> 0
    then begin
      Unix.chmod path 0o000;
      Fun.protect
        ~finally:(fun () -> Unix.chmod path 0o600)
        (fun () ->
           match L.read_journal_path_result path with
           | Error (L.Journal_unreadable _) -> ()
           | Error (L.Journal_unsupported_version version) -> Alcotest.fail (L.version_mismatch_to_string version)
           | Error L.Journal_missing -> Alcotest.fail "unreadable read as missing"
           | Error (L.Journal_corrupt d) -> Alcotest.fail ("unreadable read as corrupt: " ^ d)
           | Ok _ -> Alcotest.fail "an unreadable file yielded entries")
    end)

(* Seq 4's append failed (fail-open), 5's succeeded; the client reconnects
   with since_seq = 3. The replay wrote 5. The live sink still holds 4, and
   4 must go out: a highest-position mark would have dropped it. *)
let test_dedup_keeps_the_event_the_journal_lost () =
  let replayed = Hashtbl.create 4 in
  Hashtbl.replace replayed (at 5) ();
  let is_new = Server_routes_http_keeper_stream.For_testing.live_event_is_new ~replayed in
  Alcotest.(check bool) "seq 4 was never replayed, so it is new" true (is_new (Some (at 4)));
  Alcotest.(check bool) "5:0 was replayed, so it is a duplicate" false (is_new (Some (at 5)));
  Alcotest.(check bool) "5:1 is another frame of the same event" true
    (is_new (Some { Chat_frame_position.seq = 5; index = 1 }));
  Alcotest.(check bool) "seq 6 arrives live only" true (is_new (Some (at 6)));
  Alcotest.(check bool) "a positionless settle event always passes" true (is_new None)

(* The fixture's live events as the live sink hands them over: each projected
   frame with its position. *)
let live_events () =
  let _, rev =
    List.fold_left
      (fun (projection, acc) (entry : L.journaled_event) ->
         let projection, projected =
           Projection.project ~seq:entry.seq ~timestamp:entry.ts ~redact_text:Fun.id projection entry.event
         in
         ( projection, List.rev_append projected acc ))
      (Projection.initial, [])
      journaled
  in
  List.rev rev

(* The live frame kind the replay tests pick out of the fixture. *)
type live_kind = Live_delta

let live_kind (event : Ag_ui.event) =
  match (event :> Keeper_chat_wire.Keeper_chat_wire_t.frame) with
  | Text_message_content _ -> Some Live_delta
  | Run_started _ | Run_finished _ | Run_error _ | Text_message_start _ | Text_message_end _
  | Reasoning_start _ | Reasoning_message_start _ | Reasoning_message_content _
  | Reasoning_message_end _ | Reasoning_end _
  | Tool_call_start _ | Tool_call_args _ | Tool_call_end _ | Messages_snapshot _ | Custom _ ->
    None

let live_event_of_kind kind =
  match List.find_opt (fun (_, event) -> live_kind event = Some kind) (live_events ()) with
  | Some (_, event) -> event
  | None -> Alcotest.fail "the live fixture lacks the event kind"

(* The SSE frames in what one send carried, each with its blank-line
   terminator: the pump writes the frames already queued in one send. *)
let split_frames bytes =
  let length = String.length bytes in
  let rec go ~start ~pos acc =
    match String.index_from_opt bytes pos '\n' with
    | Some at when at + 1 < length && bytes.[at + 1] = '\n' ->
      go ~start:(at + 2) ~pos:(at + 2) (String.sub bytes start (at + 2 - start) :: acc)
    | Some at -> go ~start ~pos:(at + 1) acc
    | None -> List.rev acc
  in
  go ~start:0 ~pos:0 []

let ending_name = function
  | Pump.Client_gone -> "Client_gone"
  | Pump.Source_stopped -> "Source_stopped"
  | Pump.Stalled -> "Stalled"
  | Pump.Finished -> "Finished"

(* Runs the stream's own step through the real pump over [items] already
   queued. Returns every frame written, in order, and how the stream ended. *)
let serve_chat ~replayed items =
  Eio_main.run (fun _env ->
    let queue = Pump.Queue.create ~max_queued_events:64 in
    let written = ref [] in
    let send bytes = written := List.rev_append (split_frames bytes) !written; Sse.Written in
    List.iter (Pump.Queue.push queue) items;
    let ending =
      Pump.run ~source:(Pump.Queue.source queue)
        ~step:(Server_routes_http_keeper_stream.For_testing.keeper_chat_step ~replayed)
        ~closed:Eio.Fiber.await_cancel
        ~send
    in
    List.rev !written, ending_name ending)

let live_item (position, event) = Server_routes_http_keeper_stream.For_testing.Live (Some position, event)

let head = "event: head\n\n"

(* The run's end the settle hook or the record builds: it has no position. *)
let finished =
  Ag_ui.run_finished ~timestamp:1_762_300_009.0 ~thread_id:"keeper:replay"
    ~run_id:"run-replay" ~outcome:Run_succeeded ()

(* Longer than any queued event waits. A stream that should have ended and
   waits for more events fails the test instead. *)
let more_events_patience_s = 5.0

(* Runs the handler's code after an accepted submit with a [send] that
   records each frame. [after_send n] gives the live events the sink
   publishes right after the [n]th frame (the head is the first), and
   [closed_from n] makes the client leave at the [n]th frame. *)
let serve_accepted ?(queued = []) ?(after_send = fun _ -> []) ?closed_from
    ?(run_end = fun () -> None) ~replay () =
  Eio_main.run (fun env ->
    let queue = Pump.Queue.create ~max_queued_events:64 in
    List.iter (Pump.Queue.push queue) queued;
    let written = ref [] and sends = ref 0 in
    let send frame =
      incr sends;
      match closed_from with
      | Some n when !sends >= n -> Sse.Closed
      | Some _ | None ->
        written := List.rev_append (split_frames frame) !written;
        List.iter (Pump.Queue.push queue) (after_send !sends);
        Sse.Written
    in
    let ending =
      (* The stub response never closes; the stream ends through [send]. *)
      match
        Eio.Time.with_timeout (Eio.Stdenv.clock env) more_events_patience_s (fun () ->
          Ok
            (Server_routes_http_keeper_stream.For_testing.serve_accepted_chat ~send ~closed:Eio.Fiber.await_cancel ~queue
               ~head_frame:head
               ~replay:(fun () -> replay) ~run_end))
      with
      | Ok ending -> ending
      | Error `Timeout -> Alcotest.fail "the stream waited for more events"
    in
    List.rev !written, Option.map ending_name ending)

(* A reconnect replays the first three live seqs while the live sink keeps
   publishing: two events were queued before the replay began and the rest
   arrive after its first frame, the settle hook's run end last. Each
   replayed seq goes out once, from the replay, and the stream writes
   byte-for-byte what the live adapter wrote, then the run's end. The turn's
   own end is a CUSTOM and does not end the stream. *)
let test_live_events_queued_during_the_replay_follow_it () =
  let live = live_events () in
  let replay = List.filteri (fun i _ -> i < 3) live in
  let queued = List.map live_item (List.filteri (fun i _ -> i < 2) live) in
  let arriving =
    List.map live_item (List.filteri (fun i _ -> i >= 2) live)
    @ [ Server_routes_http_keeper_stream.For_testing.Live (None, finished) ]
  in
  let written, ending =
    serve_accepted ~queued ~after_send:(fun n -> if n = 2 then arriving else []) ~replay ()
  in
  Alcotest.(check (option string)) "the run's end ends the stream" (Some "Finished") ending;
  Alcotest.(check (list string))
    "the head, the replay, the live frames once each, then the run's end"
    ((head :: List.map snd (live_frames ())) @ [ Ag_ui.chat_event_to_sse finished ])
    written

let delta () = live_event_of_kind Live_delta

(* A run's end with no item left open. *)
let closing run_end = { Server_keeper_chat_operation_runner.item_ends = []; run_end }

let failure =
  Ag_ui.run_error ~message:"failed" ~code:"failed" ()

let sse_at seq event = Ag_ui.chat_event_to_sse ~position:(at seq) event

(* The run's end the record held at acceptance is asked after the replay and
   goes out behind the live event that arrived during the replay. *)
let test_the_run_end_follows_the_live_events_of_the_replay () =
  let delta = delta () in
  let asked_after_replay = ref false in
  let replayed = ref false in
  let written, ending =
    serve_accepted ~replay:[ at 0, delta ]
      ~run_end:(fun () -> asked_after_replay := !replayed; Some (closing failure))
      ~after_send:(fun n ->
        if n = 2 then (replayed := true; [ Server_routes_http_keeper_stream.For_testing.Live (Some (at 1), delta) ])
        else [])
      ()
  in
  Alcotest.(check bool) "asked once the replay was written" true !asked_after_replay;
  Alcotest.(check (option string)) "the run's end ends the stream" (Some "Finished") ending;
  Alcotest.(check (list string)) "head, replay, live, then the run's end without a position"
    [ head; sse_at 0 delta; sse_at 1 delta; Ag_ui.chat_event_to_sse failure ]
    written

(* A client gone during the replay ends the stream there: nothing more is
   written and the missed terminal is not looked up. *)
let test_a_client_gone_during_the_replay_ends_before_the_live_part () =
  let delta = delta () in
  let asked = ref false in
  let written, ending =
    serve_accepted ~replay:[ at 0, delta; at 1, delta ] ~closed_from:3
      ~run_end:(fun () -> asked := true; None)
      ~queued:[ Server_routes_http_keeper_stream.For_testing.Live (Some (at 2), delta) ] ()
  in
  Alcotest.(check (option string)) "no live part" None ending;
  Alcotest.(check bool) "the missed terminal was not looked up" false !asked;
  Alcotest.(check (list string)) "the head and the first replay frame"
    [ head; sse_at 0 delta ] written

(* How long the test waits for the submit while the retry frame has no
   answer. The submit takes no time, so reaching it means the submit waited
   for the frame. *)
let submit_patience_s = 2.0

(* A client that left before the head went out leaves the retry frame
   without an answer until the stall bound. The durable submit runs during
   that wait, and the answer comes back with the submit's result. *)
let test_the_submit_runs_while_the_retry_frame_waits () =
  Eio_main.run (fun env ->
    let clock = Eio.Stdenv.clock env in
    let answer, give_answer = Eio.Promise.create () in
    let submitted, mark_submitted = Eio.Promise.create () in
    let frames = ref [] in
    let send frame =
      frames := frame :: !frames;
      Eio.Promise.await answer
    in
    let (retry, accepted), submitted_during_the_wait =
      Eio.Fiber.pair
        (fun () ->
          Server_routes_http_keeper_stream.For_testing.send_retry_beside_submit ~send ~retry_frame:"retry: 1\n\n"
            (fun () ->
              Eio.Promise.resolve mark_submitted ();
              "accepted"))
        (fun () ->
          let during =
            match
              Eio.Time.with_timeout clock submit_patience_s (fun () ->
                Ok (Eio.Promise.await submitted))
            with
            | Ok () -> true
            | Error `Timeout -> false
          in
          Eio.Promise.resolve give_answer Sse.Stalled;
          during)
    in
    Alcotest.(check bool) "the submit ran while the frame waited" true submitted_during_the_wait;
    Alcotest.(check (list string)) "only the retry frame was sent" [ "retry: 1\n\n" ] !frames;
    Alcotest.(check bool) "the frame's answer comes back" true (retry = Sse.Stalled);
    Alcotest.(check string) "the submit's result comes back" "accepted" accepted)

let idle_name = function
  | Sse.Keepalive -> "Keepalive"
  | Sse.Quiet -> "Quiet"
  | Sse.Finish -> "Finish"

(* A quiet stream keeps a queued or running operation's stream alive, queues
   a settled one's end from the record for the sending fiber to write and
   close on, and waits when the record is unreadable. A client that left
   closes the response, which ends the keepalive before it asks. *)
let test_a_quiet_stream_follows_the_operation () =
  let module Op = Keeper_owner.Chat_operation in
  let operation state : Op.t =
    { operation_id = Op.Operation_id.of_string "op-idle" |> Result.get_ok
    ; batch_membership = None; admission_digest = Agent_core_sha256.digest_string "admission"
    ; execution_digest = Agent_core_sha256.digest_string "execution"
    ; sequence = 0L; source = `Null; input = None; state; created_at = 0.0 }
  in
  let idle state =
    with_base "keeper-chat-idle" (fun base_path ->
      let queued = ref [] in
      let answer =
        idle_name
          (Server_routes_http_keeper_stream.keeper_chat_idle
             ~operation:(fun () -> Option.map operation state)
             ~run_close:(Server_keeper_chat_operation_runner.operation_run_close ~base_path ~keeper_name:"idle")
             ~queue_run_end:(fun { Server_keeper_chat_operation_runner.item_ends; run_end } ->
               queued :=
                 List.rev_append (List.map Ag_ui.chat_event_to_sse (item_ends @ [ run_end ])) !queued))
      in
      answer, List.rev !queued)
  in
  let check name expected_answer expected_queued state =
    let answer, queued = idle state in
    Alcotest.(check string) (name ^ ": answer") expected_answer answer;
    Alcotest.(check (list string)) (name ^ ": queued") expected_queued queued
  in
  check "queued" "Keepalive" [] (Some Op.Queued);
  check "running" "Keepalive" [] (Some (Op.Running { started_at = 1.0 }));
  let succeeded = Op.Succeeded { completed_at = 2.0; outcome_ref = "receipt" } in
  check "settled" "Quiet"
    (Option.to_list
       (Option.map Ag_ui.chat_event_to_sse
          (Server_routes_http_keeper_stream.For_testing.operation_run_end ~keeper_name:"idle" (operation succeeded))))
    (Some succeeded);
  check "unreadable" "Quiet" [] None

(* Seq 4's append failed (fail-open) and the replay wrote 5. Live 5 is the
   replay's duplicate; 4, 6 and an event that never went through the bus go
   out. *)
let test_the_step_drops_only_what_the_replay_wrote () =
  let replayed = Hashtbl.create 4 in
  Hashtbl.replace replayed (at 5) ();
  let delta = live_event_of_kind Live_delta in
  let written, ending =
    serve_chat ~replayed
      Server_routes_http_keeper_stream.For_testing.
        [ Live (Some (at 4), delta); Live (Some (at 5), delta); Live (Some (at 6), delta)
        ; Live (None, delta); Run_end (closing finished) ]
  in
  Alcotest.(check string) "the run's end ends the stream" "Finished" ending;
  Alcotest.(check (list string))
    "replay duplicates drop; journal gaps and positionless events survive"
    [ sse_at 4 delta; sse_at 6 delta; Ag_ui.chat_event_to_sse delta
    ; Ag_ui.chat_event_to_sse finished ]
    written

(* The handler queues the record's end after the live events that arrived
   during its replay, and the live sink may push more after it. The stream
   writes the earlier live frames, then the end without a position, and
   nothing after it. The settle hook's end, which comes live, ends the
   stream the same way. *)
let test_a_run_end_ends_the_stream () =
  let replayed = Hashtbl.create 1 in
  let delta = live_event_of_kind Live_delta in
  let failure =
    Ag_ui.run_error ~message:"failed" ~code:"failed" ()
  in
  let open Server_routes_http_keeper_stream.For_testing in
  let written, ending =
    serve_chat ~replayed [ Live (Some (at 7), delta); Run_end (closing failure); Live (Some (at 8), delta) ]
  in
  Alcotest.(check string) "the queued end ends the stream" "Finished" ending;
  Alcotest.(check (list string)) "live first, then the end without a position"
    [ sse_at 7 delta; Ag_ui.chat_event_to_sse failure ] written;
  let written, ending =
    serve_chat ~replayed [ Live (None, finished); Live (Some (at 10), delta); Run_end (closing failure) ]
  in
  Alcotest.(check string) "a live end ends the stream" "Finished" ending;
  Alcotest.(check (list string)) "nothing after the first end"
    [ Ag_ui.chat_event_to_sse finished ] written

let test_handler_replay_matches_the_pure_fold () =
  with_base "keeper-chat-replay-handler" (fun base_dir ->
    ignore (write_journal ~base_dir journaled : string);
    let frames =
      Server_routes_http_keeper_stream.For_testing.journal_replay_frames
        ~base_path:base_dir
        ~keeper_name
        ~operation_id
        ~resume:(from 4)
      |> List.map frame
    in
    (* No secret is registered under this base, so the redaction the handler
       takes is the identity on this fixture and the bytes must match. *)
    Alcotest.(check (list string))
      "handler replay equals the pure fold"
      (replay (from 4) |> List.map frame)
      frames)

let pool_jobs name =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job -> String.ends_with ~suffix:name (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

(* A turn's journal can be megabytes, and it is read whole when the turn is
   resumed, when a failure is recorded after it, and when its frames are
   replayed. Each is one pool job that answers what the calling fiber did. *)
let test_whole_journal_reads_run_on_the_pool () =
  Eio_main.run (fun env ->
    with_base "keeper-chat-replay-pool" (fun base_dir ->
      ignore (write_journal ~base_dir journaled : string);
      let journal = L.open_journal ~base_dir ~keeper_name ~operation_id () in
      let next_sequence () =
        match L.next_sequence journal with
        | Ok seq -> seq
        | Error _ -> Alcotest.fail "the journal gives no next sequence"
      in
      let replayed () =
        Server_routes_http_keeper_stream.For_testing.journal_replay_frames
          ~base_path:base_dir ~keeper_name ~operation_id ~resume:Replay.Whole_turn
        |> List.map frame
      in
      let record_failure ~operation_id =
        let cut = L.open_journal ~base_dir ~keeper_name ~operation_id () in
        L.append_batch cut
          [ { L.seq = 4; ts = 1.0; event = E.Run_started { run_id = "r"; thread_id = "keeper:r" } } ];
        match L.record_terminal_error cut ~ts:2.0 ~message:"cut" with
        | Ok (L.Recorded_terminal_error { seq; _ }) -> seq
        | Ok (L.Existing_terminal_error _) -> Alcotest.fail "the cut journal has no terminal yet"
        | Error detail -> Alcotest.fail detail
      in
      let inline_sequence = next_sequence () in
      let inline_frames = replayed () in
      let inline_failure = record_failure ~operation_id:"cut-inline" in
      Eio.Switch.run (fun sw ->
        Domain_pool_ref.set
          (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
        Fun.protect ~finally:Domain_pool_ref.clear_for_tests (fun () ->
          let jobs name run =
            let before = pool_jobs name in
            let answer = run () in
            Alcotest.(check int) (name ^ " is one pool job") 1 (pool_jobs name - before);
            answer
          in
          Alcotest.(check int) "the next sequence is the same" inline_sequence
            (jobs "Keeper_chat_event_log.next_sequence" next_sequence);
          Alcotest.(check (list string)) "the replayed frames are the same" inline_frames
            (jobs "Server_keeper_chat_operation_runner.from_journal" replayed);
          Alcotest.(check int) "the failure takes the same sequence" inline_failure
            (jobs "Keeper_chat_event_log.record_terminal_error_from_journal" (fun () ->
               record_failure ~operation_id:"cut-pooled"))))))

let test_handler_replay_degrades_to_nothing () =
  with_base "keeper-chat-replay-degrade" (fun base_dir ->
    let replay_frames () =
      Server_routes_http_keeper_stream.For_testing.journal_replay_frames
        ~base_path:base_dir
        ~keeper_name
        ~operation_id
        ~resume:Replay.Whole_turn
    in
    Alcotest.(check int) "missing journal replays nothing" 0 (List.length (replay_frames ()));
    let path = write_journal ~base_dir journaled in
    (* An append cut before its newline is not a row: the complete rows
       replay, so a client resumes from the last seq it was handed. *)
    let oc = open_out_gen [ Open_append; Open_wronly ] 0o600 path in
    output_string oc "{\"v\":2,\"seq\":99,\"ts\":9.0,\"event\":{\"type\":\"text_de";
    close_out oc;
    Alcotest.(check (list string))
      "a torn tail replays the complete rows"
      (replay Replay.Whole_turn |> List.map frame)
      (replay_frames () |> List.map frame);
    let oc = open_out_gen [ Open_append; Open_wronly ] 0o600 path in
    output_string oc "lta\",\"delta\":\"x\"}}\n{\"v\":2,\"seq\":100}\n";
    close_out oc;
    Alcotest.(check int)
      "corrupt journal replays nothing rather than a prefix"
      0
      (List.length (replay_frames ())));
  (* An empty internal diagnostic is still an actual error fact. The public
     projection supplies its fixed safe message and keeps the terminal. *)
  with_base "keeper-chat-replay-refused" (fun base_dir ->
    ignore
      (write_journal
         ~base_dir
         [ { L.seq = 0; ts = 1.0; event = E.Run_started { run_id = "r"; thread_id = "keeper:r" } }
         ; { L.seq = 1; ts = 1.5; event = E.event_error "" }
         ]
        : string);
    match
      Server_routes_http_keeper_stream.For_testing.journal_replay_frames
        ~base_path:base_dir
        ~keeper_name
        ~operation_id
        ~resume:Replay.Whole_turn
    with
    | frames ->
      Alcotest.(check int) "a safe terminal remains replayable" 2 (List.length frames)
    | exception exn ->
      Alcotest.fail ("replay raised into the caller: " ^ Printexc.to_string exn))

let () =
  Alcotest.run
    "keeper_chat_replay"
    [ ( "replay"
      , [ Alcotest.test_case "suffix reproduces live bytes" `Quick
            test_suffix_reproduces_live_bytes
        ; Alcotest.test_case "the whole turn replays everything" `Quick
            test_whole_turn_replays_everything
        ; Alcotest.test_case "resume from a held position has no gap or overlap" `Quick
            test_resume_from_a_held_position_has_no_gap_or_overlap
        ; Alcotest.test_case "cut at the last seq or past the end" `Quick
            test_cut_at_or_past_the_end
        ; Alcotest.test_case "frame id is the position" `Quick
            test_frame_id_is_the_position
        ; Alcotest.test_case "projection state before the cut is kept" `Quick
            test_projection_state_before_the_cut_is_kept
        ; Alcotest.test_case "tool and text events with no open turn drop only their frames" `Quick
            test_a_tool_event_with_no_open_turn_drops_only_its_frame
        ; Alcotest.test_case "argument snapshots append or replace" `Quick
            test_argument_snapshots_append_or_replace
        ] )
    ; ( "request"
      , [ Alcotest.test_case "parser reads since_seq" `Quick
            test_parser_reads_since_seq
        ; Alcotest.test_case "parser rejects malformed since_seq" `Quick
            test_parser_rejects_malformed_since_seq
        ; Alcotest.test_case "a position round-trips both wire spellings" `Quick
            test_replay_position_round_trips_both_spellings
        ] )
    ; ( "handler"
      , [ Alcotest.test_case "read result names missing, corrupt and unreadable" `Quick
            test_read_result_names_missing_corrupt_and_unreadable
        ; Alcotest.test_case "dedup keeps the event the journal lost" `Quick
            test_dedup_keeps_the_event_the_journal_lost
        ; Alcotest.test_case "live events queued during the replay follow it" `Quick
            test_live_events_queued_during_the_replay_follow_it
        ; Alcotest.test_case "the run's end follows the live events of the replay" `Quick
            test_the_run_end_follows_the_live_events_of_the_replay
        ; Alcotest.test_case "a client gone during the replay ends before the live part" `Quick
            test_a_client_gone_during_the_replay_ends_before_the_live_part
        ; Alcotest.test_case "the submit runs while the retry frame waits" `Quick
            test_the_submit_runs_while_the_retry_frame_waits
        ; Alcotest.test_case "a quiet stream follows the client and the operation" `Quick
            test_a_quiet_stream_follows_the_operation
        ; Alcotest.test_case "the step drops only what the replay wrote" `Quick
            test_the_step_drops_only_what_the_replay_wrote
        ; Alcotest.test_case "a run's end ends the stream" `Quick
            test_a_run_end_ends_the_stream
        ; Alcotest.test_case "handler replay matches the pure fold" `Quick
            test_handler_replay_matches_the_pure_fold
        ; Alcotest.test_case "whole journal reads run on the pool" `Quick
            test_whole_journal_reads_run_on_the_pool
        ; Alcotest.test_case "handler replay degrades to nothing" `Quick
            test_handler_replay_degrades_to_nothing
        ] )
    ]

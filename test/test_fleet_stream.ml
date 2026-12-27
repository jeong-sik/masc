open Alcotest
module F = Masc.Fleet_stream
module Grade = Masc.Keeper_fleet_grade
module Route = Server_routes_http_routes_fleet_stream
module Wire_fleet_stream = Masc_tui_protocol.Wire_fleet_stream

(* Every count holds a value no other count holds, so a field read into another
   one would not give back an equal reading. *)
let fleet running_count : F.fleet =
  { status = Grade.Fleet_degraded
  ; operator_action_required = true
  ; bootable_count = 11
  ; running_count
  ; executable_count = 13
  ; failing_count = 14
  ; recovering_count = 15
  ; paused_count = 16
  }
;;

let wire_fleet running_count : Wire_fleet_stream.fleet_stream_reading =
  { status = "degraded"
  ; operator_action_required = true
  ; bootable_count = 11
  ; running_count
  ; executable_count = 13
  ; failing_count = 14
  ; recovering_count = 15
  ; paused_count = 16
  ; proactive_interval_sec = None
  }
;;

let event_t =
  testable
    (fun fmt event ->
       Format.pp_print_string fmt (Yojson.Safe.to_string (F.encode ~revision:1 event)))
    ( = )
;;

(* The events a connection is told when its scans end this way, one per second
   from the first. *)
let told outcomes =
  List.mapi (fun index outcome -> float_of_int (index + 1), outcome) outcomes
  |> List.fold_left
       (fun (told, events) (at, outcome) ->
          match F.tell told ~at outcome with
          | None -> told, events
          | Some (told, event) -> told, event :: events)
       (F.nothing_told, [])
  |> fun (_, events) -> List.rev events
;;

let test_a_connection_is_told_what_differs () =
  check (list event_t) "an equal reading and a second failure say nothing"
    [ F.Snapshot { measured_at = 1.0; fleet = fleet 1 }
    ; F.Changed { measured_at = 3.0; fleet = fleet 2 }
    ; F.Degraded { since = 4.0; reason = F.Scan_failed }
    ; F.Changed { measured_at = 6.0; fleet = fleet 2 }
    ]
    (told
       [ Ok (fleet 1); Ok (fleet 1); Ok (fleet 2)
       ; Error F.Scan_failed; Error F.Scan_timed_out; Ok (fleet 2) ])
;;

let test_a_first_scan_that_fails_is_told_once () =
  check (list event_t) "the outage, then the first reading"
    [ F.Unavailable_snapshot { since = 1.0; reason = F.Scan_timed_out }
    ; F.Changed { measured_at = 3.0; fleet = fleet 1 }
    ]
    (told [ Error F.Scan_timed_out; Error F.Scan_failed; Ok (fleet 1) ])
;;

let read_by_the_terminal ~revision event =
  match
    F.encode ~revision event
    |> Yojson.Safe.to_string
    |> Yojson.Safe.from_string
    |> Wire_fleet_stream.decode_fleet_stream_event
  with
  | Ok event -> event
  | Error detail -> failf "the terminal refused a frame: %s" detail
;;

(* The terminal decodes these frames with its own types, so nothing but this
   test holds the two sides to one shape. *)
let test_the_terminal_reads_every_event () =
  let reads label expected event =
    check bool label true (expected = read_by_the_terminal ~revision:7 event)
  in
  reads "a snapshot"
    (Wire_fleet_stream.Fleet_snapshot
       { schema = F.schema_version
       ; revision = 7
       ; measured_at_unix = 10.5
       ; reading = wire_fleet 12
       ; degraded = None
       })
    (F.Snapshot { measured_at = 10.5; fleet = fleet 12 });
  reads "a change"
    (Wire_fleet_stream.Fleet_changed { revision = 7; measured_at_unix = 10.5; reading = wire_fleet 12 })
    (F.Changed { measured_at = 10.5; fleet = fleet 12 });
  reads "a first scan that failed"
    (Wire_fleet_stream.Fleet_unavailable_snapshot
       { schema = F.schema_version
       ; revision = 7
       ; degradation = { since_unix = 10.5; reason = "scan_failed" }
       })
    (F.Unavailable_snapshot { since = 10.5; reason = F.Scan_failed });
  reads "an outage"
    (Wire_fleet_stream.Fleet_degraded
       { revision = 7; degradation = { since_unix = 10.5; reason = "scan_timed_out" } })
    (F.Degraded { since = 10.5; reason = F.Scan_timed_out });
  check string "both sides name one address" Wire_fleet_stream.fleet_stream_path F.stream_path
;;

(* What a frame says to the terminal, without the time the scan finished. *)
type said =
  | Counts of int
  | Outage of string

let said_t =
  testable
    (fun fmt -> function
       | Counts running -> Format.fprintf fmt "%d running" running
       | Outage reason -> Format.fprintf fmt "outage: %s" reason)
    ( = )
;;

let said bytes =
  match Sse_wire.feed (Sse_wire.create_decoder ()) bytes with
  | [ (frame : Sse_wire.frame) ] ->
    (match Wire_fleet_stream.decode_fleet_stream_event (Yojson.Safe.from_string frame.data) with
     | Error detail -> failf "the terminal refused a frame: %s" detail
     | Ok (Wire_fleet_stream.Fleet_snapshot { reading; _ } | Wire_fleet_stream.Fleet_changed { reading; _ }) ->
       frame.id, Counts reading.running_count
     | Ok
         ( Wire_fleet_stream.Fleet_unavailable_snapshot { degradation; _ }
         | Wire_fleet_stream.Fleet_degraded { degradation; _ } ) -> frame.id, Outage degradation.reason)
  | frames -> failf "expected one frame, got %d" (List.length frames)
;;

(* Far longer than any retry of the reader. *)
let quiet_s = 3600.0

(* The clock moves only when every fiber waits, so a frame the reader does not
   owe is a deadlock here and not a slow test. *)
let test_the_fleet_is_scanned_when_it_opens_and_when_it_changes () =
  Eio_mock.Backend.run_full (fun env ->
    let clock = env#clock in
    let changes = Change_signal.create () in
    let frames = Eio.Stream.create 8 in
    let scans = ref 0 in
    let scan = ref (fun () -> fleet 1) in
    let next label expected =
      check (pair (option string) said_t) label expected (said (Eio.Stream.take frames))
    in
    Eio.Switch.run (fun sw ->
      Route.follow ~sw
        ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
        ~changes
        ~scan:(fun () -> incr scans; !scan ())
        ~send:(Eio.Stream.add frames);
      next "the first scan is the first frame" (Some "1", Counts 1);
      Eio.Time.sleep clock quiet_s;
      check int "a quiet fleet is not scanned again" 1 !scans;
      Change_signal.announce changes;
      Eio.Time.sleep clock quiet_s;
      check int "a change is scanned" 2 !scans;
      check int "an equal reading sends nothing" 0 (Eio.Stream.length frames);
      scan := (fun () -> fleet 2);
      Change_signal.announce changes;
      next "a different reading is sent" (Some "2", Counts 2);
      scan := (fun () -> failwith "the scan broke");
      Change_signal.announce changes;
      next "a scan that raises is told" (Some "3", Outage "scan_failed");
      scan := (fun () -> fleet 2);
      next "the retry ends the outage without another change" (Some "4", Counts 2)))
;;

let () =
  run "fleet_stream"
    [ ( "told"
      , [ test_case "a connection is told what differs" `Quick
            test_a_connection_is_told_what_differs
        ; test_case "a first scan that fails is told once" `Quick
            test_a_first_scan_that_fails_is_told_once
        ] )
    ; ( "wire"
      , [ test_case "the terminal reads every event" `Quick
            test_the_terminal_reads_every_event
        ] )
    ; ( "follow"
      , [ test_case "the fleet is scanned when it opens and when it changes" `Quick
            test_the_fleet_is_scanned_when_it_opens_and_when_it_changes
        ] )
    ]
;;

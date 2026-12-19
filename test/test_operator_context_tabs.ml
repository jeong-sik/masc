(* Stage 1 of
   docs/rfc/RFC-a-keeper-reads-the-operator-situation-from-dashboard-devices.md:
   the open dashboard tabs, each tab's report numbers, and the device's
   connection and viewing worked out from its open tabs. *)

open Operator_context_ids
module Signal = Operator_context_signal
module Tabs = Operator_context_tabs

let some_or_fail label = function
  | Some value -> value
  | None -> Alcotest.failf "%s was refused" label
;;

let device = some_or_fail "device id" (Device_id.of_string "0b6f1c2e-6c1e-4c39-9a4d-1f0e5d7a9b31")
let phone = some_or_fail "device id" (Device_id.of_string "5e2d8c41-0a7b-4f6e-8d21-3c9b7a1e4f50")
let tab_one = some_or_fail "tab id" (Tab_id.of_string "a1b2c3d4-e5f6-4789-8abc-def012345678")
let tab_two = some_or_fail "tab id" (Tab_id.of_string "f0e1d2c3-b4a5-4687-9cba-0fedcba98765")
let seq number = some_or_fail "seq" (Report_seq.of_int number)
let started = 1000.0

let admitted label = function
  | Tabs.Admitted table -> table
  | Tabs.Behind -> Alcotest.failf "%s: behind" label
  | Tabs.Tab_closed -> Alcotest.failf "%s: tab closed" label
;;

let admission_text = function
  | Tabs.Admitted (_ : Tabs.t) -> "admitted"
  | Tabs.Behind -> "behind"
  | Tabs.Tab_closed -> "tab closed"
;;

let connection_text = function
  | Tabs.Open { since } -> Printf.sprintf "open since %.0f" since
  | Tabs.Closed { since } -> Printf.sprintf "closed since %.0f" since
  | Tabs.Not_seen_since_start { server_started_at } ->
    Printf.sprintf "not seen since %.0f" server_started_at
;;

let viewing_text = function
  | Signal.Off -> "off"
  | Signal.Waiting -> "waiting"
  | Signal.Reported { value = Signal.Visible; changed_at; reported_at } ->
    Printf.sprintf "visible changed %.0f reported %.0f" changed_at reported_at
  | Signal.Reported { value = Signal.Hidden; changed_at; reported_at } ->
    Printf.sprintf "hidden changed %.0f reported %.0f" changed_at reported_at
;;

let check_connection label expected table device =
  Alcotest.(check string) label expected (connection_text (Tabs.connection table device))
;;

let check_viewing label expected table =
  Alcotest.(check string) label expected (viewing_text (Tabs.viewing table device ~viewing_on:true))
;;

let one_tab_open () =
  Tabs.attach (Tabs.empty ~server_started_at:started) device tab_one (Stream_token.fresh ()) ~now:1010.0
;;

let test_a_lower_number_is_dropped () =
  let table = admitted "first" (Tabs.admit (one_tab_open ()) device tab_one Signal.Battery (seq 5)) in
  Alcotest.(check string) "the same number" "behind"
    (admission_text (Tabs.admit table device tab_one Signal.Battery (seq 5)));
  Alcotest.(check string) "a lower number" "behind"
    (admission_text (Tabs.admit table device tab_one Signal.Battery (seq 4)));
  Alcotest.(check string) "another signal keeps its own count" "admitted"
    (admission_text (Tabs.admit table device tab_one Signal.Network (seq 1)));
  Alcotest.(check string) "a higher number" "admitted"
    (admission_text (Tabs.admit table device tab_one Signal.Battery (seq 6)))
;;

let test_a_closed_tab_is_refused () =
  let token = Stream_token.fresh () in
  let table = Tabs.attach (Tabs.empty ~server_started_at:started) device tab_one token ~now:1010.0 in
  let closed = Tabs.detach table device tab_one token ~now:1020.0 in
  Alcotest.(check string) "after its only connection ends" "tab closed"
    (admission_text (Tabs.admit closed device tab_one Signal.Place (seq 1)));
  Alcotest.(check string) "a tab that never opened" "tab closed"
    (admission_text (Tabs.admit table device tab_two Signal.Place (seq 1)));
  Alcotest.(check string) "the same tab id under another device" "tab closed"
    (admission_text (Tabs.admit table phone tab_one Signal.Place (seq 1)))
;;

let test_a_reconnected_tab_outlives_the_old_close () =
  let old_token = Stream_token.fresh () in
  let new_token = Stream_token.fresh () in
  let table =
    Tabs.attach (Tabs.empty ~server_started_at:started) device tab_one old_token ~now:1010.0
  in
  let table = admitted "before" (Tabs.admit table device tab_one Signal.Place (seq 3)) in
  let table = Tabs.attach table device tab_one new_token ~now:1040.0 in
  (* HTTP/1.1 sees the old connection's close only at the next keepalive. *)
  let table = Tabs.detach table device tab_one old_token ~now:1050.0 in
  Alcotest.(check int) "the tab is still open" 1 (Tabs.open_tabs table device);
  check_connection "the device is open since the first connection" "open since 1010" table device;
  Alcotest.(check string) "and keeps its numbers" "behind"
    (admission_text (Tabs.admit table device tab_one Signal.Place (seq 3)));
  let table = Tabs.detach table device tab_one new_token ~now:1060.0 in
  check_connection "closed with the last connection" "closed since 1060" table device
;;

let test_two_windows_and_two_tabs () =
  let token_one = Stream_token.fresh () in
  let token_two = Stream_token.fresh () in
  let table = Tabs.attach (Tabs.empty ~server_started_at:started) device tab_one token_one ~now:1010.0 in
  let table = Tabs.attach table device tab_two token_two ~now:1011.0 in
  check_viewing "before any report" "waiting" table;
  let table = admitted "one visible" (Tabs.report_viewing table device tab_one (seq 1) Signal.Visible ~now:1020.0) in
  let table = admitted "two visible" (Tabs.report_viewing table device tab_two (seq 1) Signal.Visible ~now:1021.0) in
  let table = admitted "one hides" (Tabs.report_viewing table device tab_one (seq 2) Signal.Hidden ~now:1030.0) in
  check_viewing "one of two visible windows hides" "visible changed 1020 reported 1030" table;
  let table = Tabs.detach table device tab_two token_two ~now:1040.0 in
  check_connection "one of two tabs closes" "open since 1010" table device;
  check_viewing "the visible one closed" "hidden changed 1040 reported 1040" table;
  let table = Tabs.detach table device tab_one token_one ~now:1050.0 in
  check_connection "the last tab closes" "closed since 1050" table device;
  check_viewing "hidden with no tab open" "hidden changed 1040 reported 1050" table;
  Alcotest.(check string) "an old report from a tab whose numbers went with it" "tab closed"
    (admission_text (Tabs.report_viewing table device tab_one (seq 1) Signal.Visible ~now:1060.0))
;;

let test_viewing_off_and_restarted () =
  let table = one_tab_open () in
  let table = admitted "visible" (Tabs.report_viewing table device tab_one (seq 1) Signal.Visible ~now:1020.0) in
  Alcotest.(check string) "off when the signal is off" "off"
    (viewing_text (Tabs.viewing table device ~viewing_on:false));
  let table = Tabs.restart_viewing table device in
  check_viewing "turned on again waits for a new report" "waiting" table;
  let table = admitted "hidden" (Tabs.report_viewing table device tab_one (seq 2) Signal.Hidden ~now:1030.0) in
  check_viewing "the new report counts from now" "hidden changed 1030 reported 1030" table
;;

let test_not_seen_since_start () =
  let table = one_tab_open () in
  check_connection "a device with no tab since the server started" "not seen since 1000" table phone;
  check_connection "a forgotten device" "not seen since 1000" (Tabs.forget table device) device;
  Alcotest.(check int) "its tabs are gone" 0 (Tabs.open_tabs (Tabs.forget table device) device)
;;

let test_late_and_unknown_closes () =
  let token = Stream_token.fresh () in
  let table = Tabs.attach (Tabs.empty ~server_started_at:started) device tab_one token ~now:1010.0 in
  let unchanged = Tabs.detach table device tab_one (Stream_token.fresh ()) ~now:1020.0 in
  Alcotest.(check int) "a close for a token that is not there" 1 (Tabs.open_tabs unchanged device);
  check_connection "keeps the device open" "open since 1010" unchanged device;
  let forgotten = Tabs.forget table device in
  let late = Tabs.detach forgotten device tab_one token ~now:1030.0 in
  check_connection "a close after the device was forgotten" "not seen since 1000" late device;
  Alcotest.(check string) "and its tab takes no report" "tab closed"
    (admission_text (Tabs.admit late device tab_one Signal.Place (seq 1)))
;;

let test_viewing_numbers_and_waiting () =
  let token_one = Stream_token.fresh () in
  let token_two = Stream_token.fresh () in
  let table = Tabs.attach (Tabs.empty ~server_started_at:started) device tab_one token_one ~now:1010.0 in
  let table = Tabs.attach table device tab_two token_two ~now:1011.0 in
  let closed_one = Tabs.detach table device tab_one token_one ~now:1015.0 in
  check_viewing "a close with no report yet still waits" "waiting" closed_one;
  let table = admitted "one visible" (Tabs.report_viewing table device tab_one (seq 4) Signal.Visible ~now:1020.0) in
  Alcotest.(check string) "the same viewing number again" "behind"
    (admission_text (Tabs.report_viewing table device tab_one (seq 4) Signal.Hidden ~now:1021.0));
  let table = admitted "two hidden" (Tabs.report_viewing table device tab_two (seq 1) Signal.Hidden ~now:1022.5) in
  let table = Tabs.restart_viewing table device in
  check_viewing "restarted with two tabs open waits" "waiting" table;
  Alcotest.(check int) "and both stay open" 2 (Tabs.open_tabs table device);
  let table = admitted "two visible" (Tabs.report_viewing table device tab_two (seq 2) Signal.Visible ~now:1030.5) in
  Alcotest.(check string) "a fraction of a second is kept" "visible 1030.5"
    (match Tabs.viewing table device ~viewing_on:true with
     | Signal.Reported { value = Signal.Visible; changed_at; reported_at = (_ : float) } ->
       Printf.sprintf "visible %.1f" changed_at
     | other -> viewing_text other)
;;

let test_a_report_applied_late_keeps_the_later_time () =
  let reading_text = function
    | Signal.Reported { value = (_ : int); changed_at; reported_at } ->
      Printf.sprintf "changed %.1f reported %.1f" changed_at reported_at
    | Signal.Waiting -> "waiting"
    | Signal.Off -> "off"
  in
  let first = Signal.record ~equal:Int.equal Signal.Waiting 7 ~now:20.0 in
  let late = Signal.record ~equal:Int.equal first 7 ~now:19.9 in
  Alcotest.(check string) "the same value from earlier keeps the later time" "changed 20.0 reported 20.0"
    (reading_text late);
  let changed = Signal.record ~equal:Int.equal late 8 ~now:19.8 in
  Alcotest.(check string) "a new value takes its own time" "changed 19.8 reported 19.8" (reading_text changed);
  Alcotest.(check string) "off stays off" "off" (reading_text (Signal.record ~equal:Int.equal Signal.Off 7 ~now:30.0));
  let table = admitted "visible" (Tabs.report_viewing (one_tab_open ()) device tab_one (seq 1) Signal.Visible ~now:1030.0) in
  let table = admitted "visible again" (Tabs.report_viewing table device tab_one (seq 2) Signal.Visible ~now:1020.0) in
  check_viewing "viewing keeps the later time too" "visible changed 1030 reported 1030" table
;;

let test_values_out_of_range_are_refused () =
  let accepted = function
    | Some (_ : _) -> "accepted"
    | None -> "refused"
  in
  Alcotest.(check string) "UTC+14:00" "accepted" (accepted (Signal.Utc_offset.of_minutes 840));
  Alcotest.(check string) "past UTC+14:00" "refused" (accepted (Signal.Utc_offset.of_minutes 841));
  Alcotest.(check string) "past UTC-12:00" "refused" (accepted (Signal.Utc_offset.of_minutes (-721)));
  Alcotest.(check string) "a full battery" "accepted" (accepted (Signal.Battery_level.of_float 1.0));
  Alcotest.(check string) "past full" "refused" (accepted (Signal.Battery_level.of_float 1.01));
  Alcotest.(check string) "a battery level that is not a number" "refused"
    (accepted (Signal.Battery_level.of_float Float.nan));
  Alcotest.(check string) "a zone name" "accepted" (accepted (Signal.Time_zone_name.of_string "Asia/Seoul"));
  Alcotest.(check string) "a zone name with a space" "refused"
    (accepted (Signal.Time_zone_name.of_string "Asia/ Seoul"));
  Alcotest.(check string) "an empty zone name" "refused" (accepted (Signal.Time_zone_name.of_string ""));
  Alcotest.(check string) "an uppercase tab id" "refused"
    (accepted (Tab_id.of_string "A1B2C3D4-E5F6-4789-8ABC-DEF012345678"));
  Alcotest.(check string) "a tab id without dashes" "refused"
    (accepted (Tab_id.of_string "a1b2c3d4e5f647898abcdef0123456780000"));
  Alcotest.(check string) "a generated device id reads back" "accepted"
    (accepted (Device_id.of_string (Device_id.to_string (Device_id.generate ()))));
  Alcotest.(check string) "report number 0" "refused" (accepted (Report_seq.of_int 0));
  Alcotest.(check string) "UTC-12:00" "accepted" (accepted (Signal.Utc_offset.of_minutes (-720)));
  Alcotest.(check string) "an empty battery" "accepted" (accepted (Signal.Battery_level.of_float 0.0));
  Alcotest.(check string) "a battery below empty" "refused" (accepted (Signal.Battery_level.of_float (-0.01)));
  Alcotest.(check string) "every effectiveType of the spec" "slow-2g 2g 3g 4g"
    (String.concat " "
       (List.map
          (fun text -> Signal.effective_type_to_string (some_or_fail text (Signal.effective_type_of_string text)))
          [ "slow-2g"; "2g"; "3g"; "4g" ]));
  Alcotest.(check string) "an effectiveType the spec does not have" "refused"
    (accepted (Signal.effective_type_of_string "5g"));
  Alcotest.(check string) "a user state the spec does not have" "refused"
    (accepted (Signal.user_state_of_string "away"));
  Alcotest.(check string) "a screen state in capitals" "refused"
    (accepted (Signal.screen_state_of_string "LOCKED"))
;;

let () =
  Alcotest.run "operator_context_tabs"
    [ ( "open tabs"
      , [ Alcotest.test_case "a lower number is dropped" `Quick test_a_lower_number_is_dropped
        ; Alcotest.test_case "a closed tab is refused" `Quick test_a_closed_tab_is_refused
        ; Alcotest.test_case "a reconnected tab outlives the old close" `Quick
            test_a_reconnected_tab_outlives_the_old_close
        ; Alcotest.test_case "two windows and two tabs" `Quick test_two_windows_and_two_tabs
        ; Alcotest.test_case "viewing off and restarted" `Quick test_viewing_off_and_restarted
        ; Alcotest.test_case "not seen since start" `Quick test_not_seen_since_start
        ; Alcotest.test_case "late and unknown closes" `Quick test_late_and_unknown_closes
        ; Alcotest.test_case "viewing numbers and waiting" `Quick test_viewing_numbers_and_waiting
        ; Alcotest.test_case "a report applied late keeps the later time" `Quick
            test_a_report_applied_late_keeps_the_later_time
        ] )
    ; ( "values"
      , [ Alcotest.test_case "out of range and unknown spellings are refused" `Quick
            test_values_out_of_range_are_refused
        ] )
    ]
;;

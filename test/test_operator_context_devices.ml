(* Stage 1 of
   docs/rfc/RFC-a-keeper-reads-the-operator-situation-from-dashboard-devices.md:
   the registered devices and their last values in operator_context.json.
   Every coordinate here is made up. *)

module Devices = Operator_context_devices
module Signal = Operator_context_signal
module Fit = Operator_context_place_fit

let some_or_fail label = function
  | Some value -> value
  | None -> Alcotest.failf "%s was refused" label
;;

let ok_or_fail = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Devices.error_to_string error)
;;

let operator = some_or_fail "account" (Devices.Account_id.of_string "operator")
let second_admin = some_or_fail "account" (Devices.Account_id.of_string "second-admin")
let label text = some_or_fail "label" (Devices.Device_label.of_string text)

let registered = function
  | Devices.Registered device -> device
  | Devices.Label_taken -> Alcotest.fail "the label was taken"
;;

let switched = function
  | Devices.Switched device -> device
  | Devices.Device_forgotten -> Alcotest.fail "the device was forgotten"
;;

let recorded_text = function
  | Devices.Recorded (_ : Devices.device) -> "recorded"
  | Devices.Signal_off -> "signal off"
  | Devices.Report_device_forgotten -> "device forgotten"
;;

let recorded = function
  | Devices.Recorded device -> device
  | other -> Alcotest.failf "not recorded: %s" (recorded_text other)
;;

let rec remove_tree path =
  if Sys.is_directory path
  then (
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Sys.rmdir path)
  else Sys.remove path
;;

let with_store run =
  let dir = Filename.temp_dir "masc-operator-devices" "" in
  Fun.protect
    ~finally:(fun () ->
      (* Fun.protect would hide the test's own failure behind this one. *)
      try remove_tree dir with
      | Sys_error detail -> prerr_endline ("test_operator_context_devices: temp dir left: " ^ detail))
    (fun () -> run (Filename.concat dir Devices.file_name))
;;

let read_file path = In_channel.with_open_bin path In_channel.input_all

let contains text fragment =
  let text_length = String.length text in
  let fragment_length = String.length fragment in
  let rec from index =
    index + fragment_length <= text_length
    && (String.equal (String.sub text index fragment_length) fragment || from (index + 1))
  in
  from 0
;;
let owner_only = 0o600
let permission_bits = 0o777

let office =
  match Operator_context_places.make ~name:"office" ~latitude:10.0 ~longitude:20.0 ~radius_m:200.0 with
  | Ok place -> place
  | Error (_ : Operator_context_places.invalid) -> Alcotest.fail "made-up place was refused"
;;

let judged ~accuracy_m =
  match Fit.position ~latitude:10.001234 ~longitude:20.005678 ~accuracy_m with
  | Ok position -> Fit.judge [ office ] position
  | Error (_ : Fit.position_error) -> Alcotest.fail "made-up position was refused"
;;

let reading_times = function
  | Signal.Reported { changed_at; reported_at; value = (_ : _) } -> Printf.sprintf "%.0f/%.0f" changed_at reported_at
  | Signal.Waiting -> "waiting"
  | Signal.Off -> "off"
;;

let test_register_and_labels () =
  with_store (fun path ->
    Alcotest.(check int) "no file is no devices" 0 (List.length (ok_or_fail (Devices.list ~path)));
    Alcotest.(check bool) "reading made no file" false (Sys.file_exists path);
    let laptop = registered (ok_or_fail (Devices.register ~path ~account:operator (label "  laptop "))) in
    Alcotest.(check string) "the label is trimmed" "laptop" (Devices.Device_label.to_string laptop.label);
    Alcotest.(check string) "every signal starts off" "off/off/off/false/off/off"
      (String.concat "/"
         [ reading_times laptop.place
         ; reading_times laptop.time_zone
         ; reading_times laptop.presence
         ; Bool.to_string laptop.viewing_on
         ; reading_times laptop.battery
         ; reading_times laptop.network
         ]);
    Alcotest.(check int) "the file is the owner's alone" owner_only
      ((Unix.stat path).Unix.st_perm land permission_bits);
    (match ok_or_fail (Devices.register ~path ~account:operator (label "laptop")) with
     | Devices.Label_taken -> ()
     | Devices.Registered (_ : Devices.device) -> Alcotest.fail "a second laptop for the same account");
    ignore (registered (ok_or_fail (Devices.register ~path ~account:second_admin (label "laptop"))));
    Alcotest.(check int) "two devices" 2 (List.length (ok_or_fail (Devices.list ~path)));
    Alcotest.(check bool) "a blank label is not a label" true (Option.is_none (Devices.Device_label.of_string "  ")))
;;

let test_on_report_off () =
  with_store (fun path ->
    let laptop = registered (ok_or_fail (Devices.register ~path ~account:operator (label "laptop"))) in
    let report value ~now = ok_or_fail (Devices.record ~path ~account:operator laptop.id value ~now) in
    let level number = some_or_fail "level" (Signal.Battery_level.of_float number) in
    Alcotest.(check string) "a report for a signal that is off" "signal off"
      (recorded_text (report (Devices.Battery { charging = true; level = level 0.5 }) ~now:10.0));
    let on = switched (ok_or_fail (Devices.start_signal ~path ~account:operator laptop.id Signal.Battery)) in
    Alcotest.(check string) "turned on waits" "waiting" (reading_times on.battery);
    let first = recorded (report (Devices.Battery { charging = true; level = level 0.5 }) ~now:20.0) in
    Alcotest.(check string) "the first value" "20/20" (reading_times first.battery);
    let same = recorded (report (Devices.Battery { charging = true; level = level 0.5 }) ~now:30.0) in
    Alcotest.(check string) "the same value again moves only reported_at" "20/30" (reading_times same.battery);
    let again = switched (ok_or_fail (Devices.start_signal ~path ~account:operator laptop.id Signal.Battery)) in
    Alcotest.(check string) "turning on a signal that is on keeps its value" "20/30" (reading_times again.battery);
    let off = switched (ok_or_fail (Devices.stop_signal ~path ~account:operator laptop.id Signal.Battery)) in
    Alcotest.(check string) "turned off" "off" (reading_times off.battery);
    let stored = List.hd (ok_or_fail (Devices.list ~path)) in
    Alcotest.(check string) "the value is gone from the file" "off" (reading_times stored.battery);
    Alcotest.(check string) "a report after it is off" "signal off"
      (recorded_text (report (Devices.Battery { charging = false; level = level 0.4 }) ~now:40.0)))
;;

let test_another_account_is_a_forgotten_device () =
  with_store (fun path ->
    let laptop = registered (ok_or_fail (Devices.register ~path ~account:operator (label "laptop"))) in
    (match ok_or_fail (Devices.start_signal ~path ~account:second_admin laptop.id Signal.Place) with
     | Devices.Device_forgotten -> ()
     | Devices.Switched (_ : Devices.device) -> Alcotest.fail "another account turned a signal on");
    Alcotest.(check string) "another account's report" "device forgotten"
      (recorded_text
         (ok_or_fail
            (Devices.record ~path ~account:second_admin laptop.id (Devices.Position (judged ~accuracy_m:10.0))
               ~now:10.0))))
;;

let test_forget_removes_everything () =
  with_store (fun path ->
    let laptop = registered (ok_or_fail (Devices.register ~path ~account:operator (label "laptop"))) in
    ignore (switched (ok_or_fail (Devices.start_signal ~path ~account:operator laptop.id Signal.Place)));
    ignore
      (recorded
         (ok_or_fail
            (Devices.record ~path ~account:operator laptop.id (Devices.Position (judged ~accuracy_m:10.0)) ~now:10.0)));
    (match ok_or_fail (Devices.forget ~path laptop.id) with
     | Devices.Forgotten -> ()
     | Devices.Not_there -> Alcotest.fail "the device was not there");
    Alcotest.(check int) "no devices" 0 (List.length (ok_or_fail (Devices.list ~path)));
    (match ok_or_fail (Devices.forget ~path laptop.id) with
     | Devices.Not_there -> ()
     | Devices.Forgotten -> Alcotest.fail "forgotten twice");
    Alcotest.(check string) "a report from the forgotten device" "device forgotten"
      (recorded_text
         (ok_or_fail
            (Devices.record ~path ~account:operator laptop.id (Devices.Position (judged ~accuracy_m:10.0)) ~now:20.0))))
;;

let test_the_file_holds_no_coordinates () =
  with_store (fun path ->
    let laptop = registered (ok_or_fail (Devices.register ~path ~account:operator (label "laptop"))) in
    ignore (switched (ok_or_fail (Devices.start_signal ~path ~account:operator laptop.id Signal.Place)));
    ignore
      (recorded
         (ok_or_fail
            (Devices.record ~path ~account:operator laptop.id (Devices.Position (judged ~accuracy_m:10.0)) ~now:10.0)));
    let finer =
      recorded
        (ok_or_fail
           (Devices.record ~path ~account:operator laptop.id (Devices.Position (judged ~accuracy_m:5.0)) ~now:20.0))
    in
    Alcotest.(check string) "a new accuracy alone keeps changed_at" "10/20" (reading_times finer.place);
    let text = read_file path in
    List.iter
      (fun fragment ->
        Alcotest.(check bool) (Printf.sprintf "the file has no %S" fragment) false
          (contains text fragment))
      [ "latitude"; "longitude"; "10.001234"; "20.005678" ])
;;

let test_every_value_reads_back () =
  with_store (fun path ->
    let laptop = registered (ok_or_fail (Devices.register ~path ~account:operator (label "laptop"))) in
    List.iter
      (fun signal -> ignore (switched (ok_or_fail (Devices.start_signal ~path ~account:operator laptop.id signal))))
      Signal.[ Place; Time_zone; Presence; Viewing; Battery; Network ];
    let report value = ignore (recorded (ok_or_fail (Devices.record ~path ~account:operator laptop.id value ~now:30.0))) in
    report (Devices.Position (judged ~accuracy_m:10.0));
    report
      (Devices.Time_zone
         { name = some_or_fail "zone" (Signal.Time_zone_name.of_string "Asia/Seoul")
         ; utc_offset = some_or_fail "offset" (Signal.Utc_offset.of_minutes 540)
         });
    report (Devices.Presence { user = Signal.Idle; screen = Signal.Locked });
    report (Devices.Battery { charging = false; level = some_or_fail "level" (Signal.Battery_level.of_float 0.25) });
    report (Devices.Network { effective_type = Signal.Slow_2g; save_data = true });
    let last = List.hd (ok_or_fail (Devices.list ~path)) in
    let written = read_file path in
    (* Read again and write again: the same text means every value came back. *)
    ignore (switched (ok_or_fail (Devices.start_signal ~path ~account:operator last.id Signal.Viewing)));
    Alcotest.(check string) "the file reads back as itself" written (read_file path);
    Alcotest.(check bool) "viewing stays on" true last.viewing_on)
;;

let test_a_file_that_does_not_read_is_kept () =
  with_store (fun path ->
    let by_hand = "{\"devices\": [{\"id\": \"not-a-uuid\"}]}\n" in
    Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc ] owner_only path (fun channel ->
      Out_channel.output_string channel by_hand);
    (match Devices.list ~path with
     | Error (Devices.Malformed { detail; path = (_ : string) }) ->
       Alcotest.(check bool) "the detail does not quote the file" false (contains detail "not-a-uuid")
     | Error error -> Alcotest.fail (Devices.error_to_string error)
     | Ok (_ : Devices.device list) -> Alcotest.fail "a malformed file was read");
    (match Devices.register ~path ~account:operator (label "laptop") with
     | Error (Devices.Malformed _) -> ()
     | Error error -> Alcotest.fail (Devices.error_to_string error)
     | Ok (_ : Devices.registered) -> Alcotest.fail "a device was added to a malformed file");
    Alcotest.(check string) "the file is as it was" by_hand (read_file path))
;;

let () =
  Alcotest.run "operator_context_devices"
    [ ( "devices"
      , [ Alcotest.test_case "register and labels" `Quick test_register_and_labels
        ; Alcotest.test_case "on, report, off" `Quick test_on_report_off
        ; Alcotest.test_case "another account is a forgotten device" `Quick
            test_another_account_is_a_forgotten_device
        ; Alcotest.test_case "forget removes everything" `Quick test_forget_removes_everything
        ; Alcotest.test_case "the file holds no coordinates" `Quick test_the_file_holds_no_coordinates
        ; Alcotest.test_case "every value reads back" `Quick test_every_value_reads_back
        ; Alcotest.test_case "a file that does not read is kept" `Quick test_a_file_that_does_not_read_is_kept
        ] )
    ]
;;

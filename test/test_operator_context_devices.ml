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

let admit_all (_ : Signal.signal) = Ok ()
let at time () = time

let recorded_text = function
  | Devices.Recorded (_ : Devices.device) -> "recorded"
  | Devices.Signal_off -> "signal off"
  | Devices.Report_device_forgotten -> "device forgotten"
  | Devices.Not_admitted (_ : string) -> "not admitted"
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
    (fun () -> run (Filename.concat dir "operator_context.json"))
;;

let read_file path = In_channel.with_open_bin path In_channel.input_all

let find text fragment =
  let text_length = String.length text in
  let fragment_length = String.length fragment in
  let rec from index =
    if index + fragment_length > text_length
    then None
    else if String.equal (String.sub text index fragment_length) fragment
    then Some index
    else from (index + 1)
  in
  from 0
;;

let contains text fragment = Option.is_some (find text fragment)


let owner_only = 0o600

(* Long enough for a second report that does not wait to finish. *)
let turn_wait_s = 0.2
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
    Alcotest.(check bool) "a blank label is not a label" true (Option.is_none (Devices.Device_label.of_string "  "));
    List.iter
      (fun (what, text) ->
        Alcotest.(check bool) (what ^ " is not a label") true
          (Option.is_none (Devices.Device_label.of_string text)))
      [ "a label with a line break", "lap\ntop"
      ; "a label with a tab", "lap\ttop"
      ; "a label that is not UTF-8", "lap\xfftop"
      ; "a label over 128 bytes", String.make 129 'a'
      ];
    Alcotest.(check bool) "a 128-byte label is a label" true
      (Option.is_some (Devices.Device_label.of_string (String.make 128 'a'))))
;;

let test_on_report_off () =
  with_store (fun path ->
    let laptop = registered (ok_or_fail (Devices.register ~path ~account:operator (label "laptop"))) in
    let report value ~now = ok_or_fail (Devices.record ~admit:admit_all ~path ~account:operator laptop.id value ~now) in
    let level number = some_or_fail "level" (Signal.Battery_level.of_float number) in
    Alcotest.(check string) "a report for a signal that is off" "signal off"
      (recorded_text (report (Devices.Battery { charging = true; level = level 0.5 }) ~now:(at 10.0)));
    let on = switched (ok_or_fail (Devices.start_signal ~path ~account:operator laptop.id Signal.Battery)) in
    Alcotest.(check string) "turned on waits" "waiting" (reading_times on.battery);
    let first = recorded (report (Devices.Battery { charging = true; level = level 0.5 }) ~now:(at 20.0)) in
    Alcotest.(check string) "the first value" "20/20" (reading_times first.battery);
    let same = recorded (report (Devices.Battery { charging = true; level = level 0.5 }) ~now:(at 30.0)) in
    Alcotest.(check string) "the same value again moves only reported_at" "20/30" (reading_times same.battery);
    let again = switched (ok_or_fail (Devices.start_signal ~path ~account:operator laptop.id Signal.Battery)) in
    Alcotest.(check string) "turning on a signal that is on keeps its value" "20/30" (reading_times again.battery);
    let off = switched (ok_or_fail (Devices.stop_signal ~path ~account:operator laptop.id Signal.Battery)) in
    Alcotest.(check string) "turned off" "off" (reading_times off.battery);
    let stored = List.hd (ok_or_fail (Devices.list ~path)) in
    Alcotest.(check string) "the value is gone from the file" "off" (reading_times stored.battery);
    Alcotest.(check string) "a report after it is off" "signal off"
      (recorded_text (report (Devices.Battery { charging = false; level = level 0.4 }) ~now:(at 40.0))))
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
            (Devices.record ~admit:admit_all ~path ~account:second_admin laptop.id (Devices.Position (judged ~accuracy_m:10.0))
               ~now:(at 10.0)))))
;;

let test_forget_removes_everything () =
  with_store (fun path ->
    let laptop = registered (ok_or_fail (Devices.register ~path ~account:operator (label "laptop"))) in
    ignore (switched (ok_or_fail (Devices.start_signal ~path ~account:operator laptop.id Signal.Place)));
    ignore
      (recorded
         (ok_or_fail
            (Devices.record ~admit:admit_all ~path ~account:operator laptop.id (Devices.Position (judged ~accuracy_m:10.0)) ~now:(at 10.0))));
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
            (Devices.record ~admit:admit_all ~path ~account:operator laptop.id (Devices.Position (judged ~accuracy_m:10.0)) ~now:(at 20.0)))))
;;

let test_the_file_holds_no_coordinates () =
  with_store (fun path ->
    let laptop = registered (ok_or_fail (Devices.register ~path ~account:operator (label "laptop"))) in
    ignore (switched (ok_or_fail (Devices.start_signal ~path ~account:operator laptop.id Signal.Place)));
    ignore
      (recorded
         (ok_or_fail
            (Devices.record ~admit:admit_all ~path ~account:operator laptop.id (Devices.Position (judged ~accuracy_m:10.0)) ~now:(at 10.0))));
    let finer =
      recorded
        (ok_or_fail
           (Devices.record ~admit:admit_all ~path ~account:operator laptop.id (Devices.Position (judged ~accuracy_m:5.0)) ~now:(at 20.0)))
    in
    Alcotest.(check string) "a new accuracy alone keeps changed_at" "10/20" (reading_times finer.place);
    let stored_accuracy () =
      match (List.hd (ok_or_fail (Devices.list ~path))).place with
      | Signal.Reported { value; _ } -> value.Fit.accuracy_m
      | Signal.Waiting | Signal.Off -> Alcotest.fail "the place has no reading"
    in
    Alcotest.(check (float 0.0)) "the later report's accuracy is kept" 5.0 (stored_accuracy ());
    ignore
      (recorded
         (ok_or_fail
            (Devices.record ~admit:admit_all ~path ~account:operator laptop.id
               (Devices.Position (judged ~accuracy_m:10.0)) ~now:(at 15.0))));
    (* 10 m judges the same fits as 5 m: an earlier report of the same place. *)
    Alcotest.(check (float 0.0)) "an earlier report's accuracy is dropped" 5.0 (stored_accuracy ());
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
    let report value = ignore (recorded (ok_or_fail (Devices.record ~admit:admit_all ~path ~account:operator laptop.id value ~now:(at 30.0)))) in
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

let test_admit_runs_only_before_a_write () =
  with_store (fun path ->
    let laptop = registered (ok_or_fail (Devices.register ~path ~account:operator (label "laptop"))) in
    let asked = ref [] in
    let refuse signal =
      asked := signal :: !asked;
      Error "behind"
    in
    let network = Devices.Network { effective_type = Signal.Four_g; save_data = false } in
    Alcotest.(check string) "a signal that is off spends no number" "signal off"
      (recorded_text (ok_or_fail (Devices.record ~admit:refuse ~path ~account:operator laptop.id network ~now:(at 10.0))));
    Alcotest.(check string) "another account's device spends no number" "device forgotten"
      (recorded_text
         (ok_or_fail (Devices.record ~admit:refuse ~path ~account:second_admin laptop.id network ~now:(at 10.0))));
    Alcotest.(check int) "admit was not asked" 0 (List.length !asked);
    ignore (switched (ok_or_fail (Devices.start_signal ~path ~account:operator laptop.id Signal.Network)));
    let before = read_file path in
    Alcotest.(check string) "a refused number" "not admitted"
      (recorded_text (ok_or_fail (Devices.record ~admit:refuse ~path ~account:operator laptop.id network ~now:(at 20.0))));
    Alcotest.(check bool) "admit was asked once, for the report's own signal" true
      (match !asked with
       | [ signal ] -> Signal.compare_signal signal Signal.Network = 0
       | [] | (_ : Signal.signal) :: (_ : Signal.signal) :: (_ : Signal.signal list) -> false);
    Alcotest.(check string) "and nothing was written" before (read_file path))
;;

let test_admit_holds_the_file_turn () =
  with_store (fun path ->
    let laptop = registered (ok_or_fail (Devices.register ~path ~account:operator (label "laptop"))) in
    ignore (switched (ok_or_fail (Devices.start_signal ~path ~account:operator laptop.id Signal.Network)));
    let network = Devices.Network { effective_type = Signal.Four_g; save_data = false } in
    let entered = Semaphore.Binary.make false in
    let release = Semaphore.Binary.make false in
    let second_done = Atomic.make false in
    let first =
      Thread.create
        (fun () ->
          ignore
            (Devices.record ~path ~account:operator laptop.id network ~now:(at 10.0) ~admit:(fun (_ : Signal.signal) ->
               Semaphore.Binary.release entered;
               Semaphore.Binary.acquire release;
               Ok ())))
        ()
    in
    Semaphore.Binary.acquire entered;
    let second =
      Thread.create
        (fun () ->
          ignore (Devices.record ~admit:admit_all ~path ~account:operator laptop.id network ~now:(at 11.0));
          Atomic.set second_done true)
        ()
    in
    Thread.delay turn_wait_s;
    Alcotest.(check bool) "a second report waits while the first is in admit" false (Atomic.get second_done);
    Semaphore.Binary.release release;
    Thread.join first;
    Thread.join second;
    Alcotest.(check bool) "and goes after it" true (Atomic.get second_done))
;;

let refused_on_read label ~because text =
  with_store (fun path ->
    Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc ] owner_only path (fun channel ->
      Out_channel.output_string channel text);
    match Devices.list ~path with
    | Error (Devices.Malformed { detail; path = (_ : string) }) ->
      Alcotest.(check bool) (Printf.sprintf "%s: %s" label detail) true (contains detail because)
    | Error error -> Alcotest.failf "%s: %s" label (Devices.error_to_string error)
    | Ok (_ : Devices.device list) -> Alcotest.failf "%s was read" label)
;;

let test_files_this_server_did_not_write_are_refused () =
  with_store (fun path ->
    let laptop = registered (ok_or_fail (Devices.register ~path ~account:operator (label "laptop"))) in
    List.iter
      (fun signal -> ignore (switched (ok_or_fail (Devices.start_signal ~path ~account:operator laptop.id signal))))
      Signal.[ Place; Network ];
    let report value ~now =
      ignore (recorded (ok_or_fail (Devices.record ~admit:admit_all ~path ~account:operator laptop.id value ~now)))
    in
    report (Devices.Network { effective_type = Signal.Three_g; save_data = false }) ~now:(at 10.5);
    report (Devices.Position (judged ~accuracy_m:7.25)) ~now:(at 10.5);
    let written = read_file path in
    Alcotest.(check int) "the file as written reads" 1 (List.length (ok_or_fail (Devices.list ~path)));
    let changed from into =
      let at = some_or_fail from (find written from) in
      String.sub written 0 at ^ into
      ^ String.sub written (at + String.length from) (String.length written - at - String.length from)
    in
    refused_on_read "an effective type the spec does not have" ~because:"unknown effective type"
      (changed "\"3g\"" "\"5g\"");
    refused_on_read "an integer time" ~because:"not a finite float" (changed "10.5" "10");
    refused_on_read "a label with spaces around it" ~because:"not trimmed" (changed "\"laptop\"" "\" laptop \"");
    refused_on_read "changed after reported" ~because:"changed after reported"
      (changed "\"changed_at\":10.5" "\"changed_at\":11.5");
    refused_on_read "a negative accuracy" ~because:"out of shape" (changed "7.25" "-7.25");
    refused_on_read "an empty place name" ~because:"out of shape" (changed "\"office\"" "\"\"");
    let device = String.sub written (String.index written '[' + 1) (String.rindex written ']' - String.index written '[' - 1) in
    let id = Operator_context_ids.Device_id.to_string laptop.id in
    let other_id = Operator_context_ids.Device_id.to_string (Operator_context_ids.Device_id.generate ()) in
    let with_label text = 
      let at = some_or_fail "label" (find device "\"laptop\"") in
      String.sub device 0 at ^ text ^ String.sub device (at + 8) (String.length device - at - 8)
    in
    let with_id text =
      let at = some_or_fail "id" (find device id) in
      String.sub device 0 at ^ text ^ String.sub device (at + String.length id) (String.length device - at - String.length id)
    in
    refused_on_read "one device id twice" ~because:"a device id twice"
      (Printf.sprintf "{\"devices\":[%s,%s]}" device (with_label "\"tablet\""));
    refused_on_read "one label twice for an account" ~because:"a label twice"
      (Printf.sprintf "{\"devices\":[%s,%s]}" device (with_id other_id)))
;;

let test_a_late_report_of_the_same_value_keeps_the_file_readable () =
  with_store (fun path ->
    let laptop = registered (ok_or_fail (Devices.register ~path ~account:operator (label "laptop"))) in
    ignore (switched (ok_or_fail (Devices.start_signal ~path ~account:operator laptop.id Signal.Presence)));
    let presence = Devices.Presence { user = Signal.Active; screen = Signal.Unlocked } in
    let report ~now = ignore (recorded (ok_or_fail (Devices.record ~admit:admit_all ~path ~account:operator laptop.id presence ~now))) in
    report ~now:(at 20.0);
    (* Another tab's report, or a clock that stepped back. *)
    report ~now:(at 10.0);
    let stored = List.hd (ok_or_fail (Devices.list ~path)) in
    Alcotest.(check string) "the later time stays" "20/20" (reading_times stored.presence))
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
        ; Alcotest.test_case "admit runs only before a write" `Quick test_admit_runs_only_before_a_write
        ; Alcotest.test_case "admit holds the file turn" `Quick test_admit_holds_the_file_turn
        ; Alcotest.test_case "a late report of the same value keeps the file readable" `Quick
            test_a_late_report_of_the_same_value_keeps_the_file_readable
        ; Alcotest.test_case "files this server did not write are refused" `Quick
            test_files_this_server_did_not_write_are_refused
        ; Alcotest.test_case "a file that does not read is kept" `Quick test_a_file_that_does_not_read_is_kept
        ] )
    ]
;;

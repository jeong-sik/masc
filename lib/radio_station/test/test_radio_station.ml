(* What the comparison with addons/radio/models.py cannot show, and the clock
   changes by hand. The comparison is addons/tests/test_radio_station_in_ocaml.py. *)

module Config = Radio_station.Config
module Schedule = Radio_station.Schedule

let station text = match Config.of_toml text with
  | Ok station -> station
  | Error reason -> Alcotest.fail reason

let refused text = match Config.of_toml text with
  | Ok _ -> Alcotest.fail "the station was taken"
  | Error reason -> reason

let only (station : Config.t) = match station.channels with
  | [ channel ] -> channel
  | [] | _ :: _ -> Alcotest.fail "one channel expected"

let title (on : Schedule.on_air) =
  Option.map (fun (show : Config.programme Radio_schedule_laws.show) -> show.sh_about.title) on.show

let night = {|
station = { timezone = "America/New_York", default_host = "rin" }
shows = [ { start_hour = 0, end_hour = 1, title = "Midnight" },
          { start_hour = 1, end_hour = 2, title = "One" },
          { start_hour = 2, end_hour = 3, title = "Two" } ]
|}

(* 2026-11-01 06:00:00Z: New York goes from 02:00 back to 01:00. *)
let test_a_repeated_hour_is_one_long_programme () =
  let station = station night in
  let on at = Schedule.at station.zone (only station) at in
  let second_one = 1_793_512_800 in
  List.iter (fun at ->
    let now = on at in
    Alcotest.(check (option string)) "on the air" (Some "One") (title now);
    Alcotest.(check (pair int int)) "two hours" (second_one - 3600, second_one + 3600) (now.starts, now.ends))
    [ second_one - 1; second_one; second_one + 3599 ];
  Alcotest.(check (option string)) "02:00" (Some "Two") (title (on (second_one + 3600)))

(* 2010-11-07 02:31:00Z: St John's goes from 00:01 back to 23:01. *)
let test_a_programme_that_ended_does_not_come_back () =
  let station = station {|
station = { timezone = "America/St_Johns" }
shows = [ { start_hour = 0, end_hour = 1, title = "Midnight" }, { start_hour = 23, end_hour = 24, title = "Late" } ]
|} in
  let back = 1_289_097_060 in
  let on at = title (Schedule.at station.zone (only station) at) in
  Alcotest.(check (option string)) "23:59" (Some "Late") (on (back - 61));
  Alcotest.(check (option string)) "00:00" (Some "Midnight") (on (back - 60));
  Alcotest.(check (option string)) "23:01 again" (Some "Midnight") (on back)

(* 2026-03-08 07:00:00Z: New York goes from 02:00 to 03:00. *)
let test_a_skipped_programme_moves_to_the_next_day () =
  let station = station night in
  let jump = 1_772_953_200 in
  let two = List.find_opt (fun (found : Schedule.occurrence) -> String.equal found.programme.sh_about.title "Two")
      (Schedule.today station.zone (only station) (jump - 1)) in
  Alcotest.(check (option int)) "02:00 of the next day" (Some (jump + (23 * 3600)))
    (Option.map (fun (found : Schedule.occurrence) -> found.first) two)

let test_one_host_on_two_channels_is_refused () =
  let reason = refused {|
[[channels]]
id = "a"
name = "A"
default_host = "rin"
[[channels]]
id = "b"
name = "B"
shows = [ { start_hour = 22, end_hour = 24, title = "Late", host = "rin" } ]
|} in
  Alcotest.(check string) "who and when" "rin presents two channels at 22:00" reason

let test_a_file_others_can_write_is_refused () =
  let folder = Filename.temp_dir "radio-station" "" in
  let path = Filename.concat (Unix.realpath folder) "station.toml" in
  Out_channel.with_open_bin path (fun out -> output_string out night);
  Fun.protect ~finally:(fun () -> Unix.unlink path; Unix.rmdir folder) (fun () ->
    Unix.chmod path 0o600;
    Alcotest.(check bool) "of the owner alone" true (Result.is_ok (Config.load path));
    Unix.chmod path 0o666;
    Alcotest.(check bool) "of everyone" true (Result.is_error (Config.load path)))

(* A listener must not get at a file of the station by writing its id. *)
let test_a_link_names_no_file () =
  let named text = Option.map (fun (place : Radio_station.Track.place) -> Radio_station.Track.to_string place.id)
      (Radio_station.Track.of_link text) in
  let sha256 = String.make 64 'a' in
  let check = Alcotest.(check (option string)) in
  check "a vault file" None (named ("vault:" ^ sha256));
  check "a local file" None (named ("local:" ^ sha256));
  check "a video" (Some "dQw4w9WgXcQ") (named "https://youtu.be/dQw4w9WgXcQ");
  check "another site" None (named "https://example.org/watch?v=dQw4w9WgXcQ")

let () =
  Alcotest.run "radio station"
    [ "schedule",
      [ Alcotest.test_case "a repeated hour" `Quick test_a_repeated_hour_is_one_long_programme;
        Alcotest.test_case "clocks back over midnight" `Quick test_a_programme_that_ended_does_not_come_back;
        Alcotest.test_case "a skipped programme" `Quick test_a_skipped_programme_moves_to_the_next_day ];
      "settings",
      [ Alcotest.test_case "a host on two channels" `Quick test_one_host_on_two_channels_is_refused;
        Alcotest.test_case "a file others can write" `Quick test_a_file_others_can_write_is_refused ];
      "songs", [ Alcotest.test_case "a link names no file" `Quick test_a_link_names_no_file ] ]

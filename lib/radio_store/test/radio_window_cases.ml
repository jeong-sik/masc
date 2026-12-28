module Copy = Radio_store.Copy
module Instant = Radio_store.Instant
module Laws = Radio_retakes_laws
module Retakes = Radio_store.Retakes
module Trial = Radio_retake_cases
module Window = Radio_store.Recording_window

open Radio_desk_fixture

let capacity why expected result =
  let name : Laws.capacity -> string = function
    | Fits -> "fits"
    | Wait_for_room -> "wait"
    | Too_long -> "too long" in
  Alcotest.(check string) why (name expected) (name (ok result))

(* 49 frames give 1.28 seconds, a fraction of a station clock unit
   beyond the last whole unit. Exercise the measurement used by the reader. *)
let measured () =
  let header = "\xff\xfb\x90\x00" and bytes = 144 * 128_000 / 44_100 in
  let frame = header ^ String.make (bytes - String.length header) '\000' in
  ok (Radio_sounds.Mp3.seconds ~live:false (String.concat "" (List.init 49 (Fun.const frame))))

let early_clock () =
  let seconds = measured () in
  let check start = Window.check ~now:120. ~start ~until:(Some 123.) ~tick:0.1
      ~seconds:(Some seconds) Window.Conversation in
  capacity "a measured take fits on the studio clock" Fits (check 121.);
  capacity "wait for the backlog to pass" Wait_for_room (check 122.)

let limits () =
  let check start seconds =
    Window.check ~now:start ~start ~until:None ~tick:1. ~seconds (Window.Finish (Some 121.)) in
  capacity "a short voice still gets one second" Fits (check 120. (Some 0.25));
  capacity "the minimum cannot overrun the slot" Too_long (check 120.5 (Some 0.25));
  capacity "unmeasured voices can only wait" Wait_for_room (check 120.5 None);
  Alcotest.(check bool) "a negative duration cannot become the minimum" true
    (Result.is_error (check 120. (Some (-0.25))));
  let near_end = Float.pred (float_of_int max_int /. float_of_int Instant.scale) in
  Alcotest.(check bool) "a valid start can overflow at the end" true
    (Result.is_ok (Instant.exact "start" near_end) && Result.is_error (check near_end (Some 2.)))

let final_unit () =
  let seconds = measured () and last = 1_798_400_002. in
  let length = ok (Instant.duration "recording" seconds) in
  let entry spare = Instant.instant (Instant.parts last - length + spare) in
  let check now start =
    Window.check ~now ~start ~until:(Some last) ~tick:1. ~seconds:(Some seconds)
      (Window.Finish None) in
  capacity "last usable unit" Fits (check (entry 0) (entry 0));
  capacity "one unit short even now" Too_long (check (entry 1) (entry 1));
  capacity "only the queue makes it late" Wait_for_room (check (entry 0) (entry 1))

let song () =
  let recording : Copy.recording = {
    track = ok (Radio_station.Track.of_string "apple:1220001003");
    title = "Example"; artist = "Example"; seconds = 30 } in
  let check ?offer requested limit =
    let song : Copy.song = { recording; listen_for = None; station_music = None; note = None; offer } in
    Window.check ~now:100. ~start:105. ~until:(Some limit) ~tick:1. ~seconds:(Some 2.)
      (Window.Introduction { song; requested }) in
  capacity "a request ends on the boundary" Fits (check true 137.);
  capacity "leave a listener their whole song" Wait_for_room (check true 136.);
  capacity "a station introduction may finish by itself" Fits (check false 136.);
  let offered deadline = check ~offer:{ proposals = [{ edition = "morning"; curator = "desk" }]; deadline }
      false 160. in
  capacity "the offer covers the transition and the song" Fits (offered 138);
  capacity "the transition uses one more second" Wait_for_room (offered 137);
  let displaced with_reply =
    ok (Window.displaces ~until:(Some 137.) ~without:136. ~with_reply) in
  Alcotest.(check bool) "the question leaves enough room" false (displaced 137.);
  Alcotest.(check bool) "the question crowds out the request" true (displaced 138.)

let changed_during_read db =
  let station, invitation = Trial.start db in
  let approve at = ignore (accepted (Trial.decide station invitation at)) in
  approve 110.;
  let clock = ref 111. and reads = ref 0 in
  let retry_seconds () =
    incr reads;
    clock := 112.;
    approve !clock;
    Trial.retry_seconds () in
  let run copy result =
    ok (Retakes.run station ~now:(fun () -> !clock) ~retry_seconds copy (fun _ -> Ok result)) in
  Alcotest.(check bool) "no recording published" false
    (run (Trial.only station !clock) (Retakes.Retry "before reapproval"));
  Alcotest.(check int) "one settings read" 1 !reads;
  let fresh = Trial.only station !clock in
  Trial.refusal "do not carry the old failure" station fresh None;
  Alcotest.(check bool) "a new recording can finish" true (run fresh Retakes.Settled);
  Alcotest.(check int) "success reads no retry setting" 1 !reads

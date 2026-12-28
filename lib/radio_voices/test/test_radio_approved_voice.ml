module Config = Radio_station.Config
module Reading = Radio_voices.Reading
module Voice = Radio_sounds.Voice

let ok = function Ok v -> v | Error why -> Alcotest.fail why

(* An empty MPEG 1 Layer III frame, 128 kbit/s at 44.1 kHz. *)
let frame =
  let header = "\xff\xfb\x90\x00" and bytes = 144 * 128_000 / 44_100 in
  header ^ String.make (bytes - String.length header) '\000'

let line = frame ^ frame

let station () = ok (Config.of_toml {|
[station]
timezone = "UTC"
[participants]
hosts = ["rin"]
[[channels]]
id = "main"
name = "Main"
shows = [{ start_hour = 0, end_hour = 1, title = "First", host = "rin" }]
|})

type service = {
  calls : int ref;
  number : string ref;
  answer : (unit -> (string, string) result) ref;
}

let recording act () =
  Eio_main.run (fun env ->
      ok (Radio_voices.Master.in_a_folder (fun folder ->
          let supplied = Filename.concat folder "fixture" in
          Out_channel.with_open_gen [ Open_creat; Open_excl; Open_wronly ] 0o600 supplied
            (fun out -> output_string out "offline");
          let service = {
            calls = ref 0; number = ref "firstVoiceId"; answer = ref (fun () -> Ok line)
          } in
          let connect ~url:_ talk =
            incr service.calls;
            Result.bind (!(service.answer) ()) (fun bytes ->
                let final = Yojson.Safe.to_string
                    (`Assoc [ "audio", `String (Base64.encode_string bytes); "is_final", `Bool true ]) in
                let hear () = Some final in
                talk { Radio_voices.Dialogue.send = ignore; hear }) in
          let studio = Reading.create env {
            folder; numbers = (fun () -> Ok [ "rin", !(service.number) ]);
            eleven = { address = ""; model = ""; key_file = Some supplied; connect; dialogue_address = "" };
            masc = None; preset = None; say = None; ffmpeg = None } in
          let settings = station () in
          let prepare () = ok (Reading.prepare studio settings ~role:Dialogue ~live:(Some C_turbo)
              ~speaker:"rin" ~words:"Here" ~about:"news" ~timing:Normal) in
          let capture prepared =
            ok (Reading.capture prepared ~current:(fun () -> Ok (Some settings))) in
          act ~folder service settings prepare capture;
          Ok ())))

let taken = function
  | Reading.Captured take, [] -> take
  | Reading.Captured _, _ -> Alcotest.fail "the first voice failed"
  | Reading.No_voice, errors ->
    Alcotest.fail (String.concat " / " (List.map (fun (e : Reading.failure) -> e.why) errors))
  | Reading.Abandoned, _ -> Alcotest.fail "the line was withdrawn"

let damaged ~folder service settings prepare capture =
  let prepared = prepare () in
  let first = taken (capture prepared) in
  let file, duration = Reading.sound first in
  Alcotest.(check (float 1e-8)) "two frames" (2. *. 1152. /. 44100.) duration;
  ok (Voice.save ~folder file "truncated");
  Alcotest.(check bool) "different file" false (ok (Reading.valid first settings));
  service.answer := (fun () -> Error "the service stopped");
  let unavailable () = match capture prepared with
    | Reading.No_voice, errors -> errors
    | Reading.Captured _, _ | Reading.Abandoned, _ -> Alcotest.fail "no usable voice" in
  let errors = unavailable () in
  let resting (error : Reading.failure) = error.by = Some R_turbo && Option.is_some error.rest in
  Alcotest.(check bool) "service asked for a rest" true (List.exists resting errors);
  Alcotest.(check int) "one recording and one failed attempt" 2 !(service.calls);
  ignore (unavailable () : Reading.failure list);
  Alcotest.(check int) "a damaged copy does not bypass the rest" 2 !(service.calls);
  ok (Voice.save ~folder file line);
  let cached = taken (capture prepared) in
  Alcotest.(check bool) "a usable copy needs no service" true (ok (Reading.valid cached settings));
  Alcotest.(check int) "no call during the rest" 2 !(service.calls)

let changed ~folder service settings prepare capture =
  let prepared = prepare () in
  service.answer := (fun () -> service.number := "secondVoiceId"; Ok line);
  (match capture prepared with
   | Reading.Abandoned, [] -> ()
   | Reading.Abandoned, _ | Reading.Captured _, _ | Reading.No_voice, _ ->
     Alcotest.fail "the voice number changed during the call");
  let copies () = Array.to_list (Sys.readdir folder) |> List.filter (fun name -> Filename.check_suffix name ".mp3") in
  Alcotest.(check (list string)) "discarded before installation" [] (copies ());
  let current = taken (capture (prepare ())) in
  Alcotest.(check bool) "current take" true (ok (Reading.valid current settings));
  service.number := "firstVoiceId";
  Alcotest.(check bool) "reassigned before queueing" false (ok (Reading.valid current settings));
  service.answer := (fun () -> Ok line);
  let original = taken (capture prepared) in
  Alcotest.(check bool) "two different files" true (fst (Reading.sound original) <> fst (Reading.sound current));
  Alcotest.(check int) "no old voice reused" 3 !(service.calls)

let withdrawn ~folder service settings prepare _capture =
  let prepared = prepare () in
  let approved = ref true in
  service.answer := (fun () -> approved := false; Ok line);
  let current () = Ok (if !approved then Some settings else None) in
  (match ok (Reading.capture prepared ~current) with
   | Reading.Abandoned, [] -> ()
   | Reading.Abandoned, _ | Reading.Captured _, _ | Reading.No_voice, _ ->
     Alcotest.fail "the withdrawn line must be discarded");
  Alcotest.(check int) "withdrawn during synthesis" 1 !(service.calls);
  let recordings =
    Sys.readdir folder |> Array.to_list |> List.filter (fun name -> Filename.check_suffix name ".mp3")
  in
  Alcotest.(check (list string)) "no recording installed" [] recordings

let () =
  let case name run = Alcotest.test_case name `Quick (recording run) in
  Alcotest.run "approved voice" [
    "recording", [ case "changing a shared voice during and after a recording" changed;
                   case "a damaged file cannot wake a resting service" damaged;
                   case "withdrawal during synthesis leaves no recording" withdrawn ] ]

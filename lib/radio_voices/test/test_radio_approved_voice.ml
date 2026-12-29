open Radio_voice_fixture

module Config = Radio_station.Config
module Voice = Radio_sounds.Voice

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

let recording act () =
  with_studio (fun ~folder service studio ->
      let settings = station () in
      let prepare () = ok (Reading.prepare studio settings ~role:Dialogue ~live:(Some C_turbo)
          ~speaker:"rin" ~words:"Here" ~about:"news" ~timing:Normal) in
      let capture prepared =
        ok (Reading.capture prepared ~current:(fun () -> Ok (Some settings))) in
      act ~folder service settings prepare capture)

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

let late_failure ~restore () =
  with_studio (fun ~folder:_ service studio ->
    let settings = station () in
    let capture words =
      let prepared = ok (Reading.prepare studio settings ~role:Dialogue ~live:(Some C_turbo)
          ~speaker:"rin" ~words ~about:"news" ~timing:Normal) in
      ok (Reading.capture prepared ~current:(fun () -> Ok (Some settings))) in
    (* Finish a new recording while the previous request is still on the wire. *)
    service.answer := (fun () ->
      service.replace_key "replacement";
      service.answer := (fun () -> Ok line);
      ignore (taken (capture "After rotation"));
      if restore then (
        service.replace_key initial_key;
        ignore (taken (capture "After restoring the first key")));
      Error "the old socket closed");
    let _, failures = capture "Before rotation" in
    let old = List.find (fun (failure : Reading.failure) -> failure.by = Some R_turbo) failures in
    Alcotest.(check (option int)) "no rest from the old socket" None old.rest;
    let open Yojson.Safe.Util in
    let report = Reading.health studio in
    let turbo = report |> member "engines" |> to_list
        |> List.find (fun entry -> member "engine" entry = `String "turbo") in
    Alcotest.(check string) "new key accepted" "accepted" (report |> member "elevenlabs_key" |> to_string);
    Alcotest.(check bool) "success remains the last result" true
      (member "last_success_at" turbo <> `Null && member "failure" turbo = `Null);
    ignore (taken (capture "A third line"));
    Alcotest.(check int) "the new key can still record" (if restore then 4 else 3) !(service.calls))

let () =
  let case name run = Alcotest.test_case name `Quick (recording run) in
  Alcotest.run "approved voice" [
    "recording", [ Alcotest.test_case "old credential fails after the new one records" `Quick (late_failure ~restore:false);
                   Alcotest.test_case "failures cannot cross a return to the original key" `Quick (late_failure ~restore:true);
                   case "changing a shared voice during and after a recording" changed;
                   case "a damaged file cannot wake a resting service" damaged;
                   case "withdrawal during synthesis leaves no recording" withdrawn ] ]

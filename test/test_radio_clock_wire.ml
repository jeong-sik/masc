(* The line masc-radio-decide reads and the line it answers
   (lib/radio_clock_wire). *)

module L = Radio_clock_laws
module W = Radio_clock_wire

let quiet =
  [ ("regime", `String "live"); ("occurrence", `Null); ("slot", `String "hosted");
    ("head", `String "none"); ("turn", `Bool false); ("panel", `String "none");
    ("air", `String "nothing"); ("left", `Int 300); ("opening", `Null);
    ("song", `Int 200); ("news", `Null); ("report", `Null); ("part", `Null);
    ("ambience", `Bool true); ("listener", `Bool false) ]

let set changes =
  List.map (fun (k, v) -> match List.assoc_opt k changes with Some v' -> (k, v') | None -> (k, v)) quiet

let line ?(served = 4) world =
  Yojson.Safe.to_string (`Assoc [ ("served", `Int served); ("world", `Assoc world) ])

let check_answer name expected got = Alcotest.(check string) name expected got

let action a = Yojson.Safe.to_string (`Assoc [ ("action", `String a) ])

let notice slot paid = `Assoc [ ("slot", `Int slot); ("paid", `Bool paid) ]

(* The announced names are the names the reader takes, and every action the
   model can pick has one. *)
let names_are_the_names_read () =
  let names =
    match Yojson.Safe.from_string W.names_line with
    | `Assoc [ ("names", `Assoc names) ] -> names
    | _ -> Alcotest.fail "names line has another shape"
  in
  let listed key =
    match List.assoc_opt key names with
    | Some (`List xs) -> List.map (function `String s -> s | _ -> Alcotest.fail key) xs
    | _ -> Alcotest.fail ("names has no " ^ key)
  in
  Alcotest.(check (list string)) "world fields" (List.map fst quiet) (listed "world");
  List.iter
    (fun key ->
      List.iter
        (fun value ->
          match W.request_of_line (line (set [ (key, `String value) ])) with
          | Ok _ -> ()
          | Error reason -> Alcotest.failf "%s %s: %s" key value reason)
        (listed key))
    [ "regime"; "slot"; "head"; "panel"; "air" ];
  let every_action =
    L.[ A_continue; A_stop; A_silence; A_ambience; A_opening; A_timed; A_queue;
        A_panel; A_report; A_song; A_news; A_read ]
  in
  Alcotest.(check (list string)) "actions" (List.map W.action_name every_action) (listed "action")

let decisions () =
  check_answer "a song that fits" (action "song") (W.answer (line quiet));
  check_answer "a notice that is due" (action "timed")
    (W.answer (line (set [ ("occurrence", notice 5 false) ])));
  check_answer "a notice of an occurrence that aired" (action "song")
    (W.answer (line ~served:5 (set [ ("occurrence", notice 5 false) ])));
  check_answer "a song longer than the seconds left" (action "ambience")
    (W.answer (line (set [ ("song", `Int 301) ])));
  check_answer "nothing fits over ambience" (action "continue")
    (W.answer (line (set [ ("air", `String "ambience"); ("song", `Null) ])));
  check_answer "a song on air when the channel is off" (action "stop")
    (W.answer (line (set [ ("air", `String "song"); ("regime", `String "off") ])))

let error reason = Yojson.Safe.to_string (`Assoc [ ("error", `String reason) ])

let refusals () =
  let without key = `Assoc (List.remove_assoc key quiet) in
  let refuses name reason request = check_answer name (error reason) (W.answer request) in
  refuses "an unknown world key" "world has an unknown key extra"
    (line (quiet @ [ ("extra", `Int 1) ]));
  refuses "a missing world key" "no listener"
    (Yojson.Safe.to_string (`Assoc [ ("served", `Int 4); ("world", without "listener") ]));
  refuses "a repeated key" "request repeats a key"
    (Yojson.Safe.to_string
       (`Assoc [ ("served", `Int 4); ("served", `Int 4); ("world", `Assoc quiet) ]));
  refuses "negative seconds" "left is negative" (line (set [ ("left", `Int (-1)) ]));
  refuses "seconds past an int" "left is too large"
    (line (set [ ("left", `Intlit "1180591620717411303424") ]));
  refuses "a fraction" "song is not a whole number" (line (set [ ("song", `Float 1.5) ]));
  refuses "an unknown value" "air has no value radio" (line (set [ ("air", `String "radio") ]));
  refuses "an unknown occurrence key" "occurrence has an unknown key at"
    (line (set [ ("occurrence", `Assoc [ ("slot", `Int 5); ("paid", `Bool false); ("at", `Int 0) ]) ]));
  Alcotest.(check bool) "not JSON" true
    (match Yojson.Safe.from_string (W.answer "not json") with
     | `Assoc [ ("error", `String _) ] -> true
     | _ -> false)

let () =
  Alcotest.run "radio_clock_wire"
    [ ( "wire",
        [ Alcotest.test_case "names are the names read" `Quick names_are_the_names_read;
          Alcotest.test_case "decisions" `Quick decisions;
          Alcotest.test_case "refusals" `Quick refusals ] ) ]

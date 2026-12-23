(* masc.trpg_table reads the scene that a model wrote. A choice is there twice
   only when every stake of the two is the same, and a scene that the rules
   cannot play is refused with a reason. *)

module T = Trpg_table
module Json = Yojson.Safe

let message = Addon_records.Errors.message
let ok what = function Ok value -> value | Error error -> Alcotest.failf "%s: %s" what (message error)

let get key value = match value with
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> Alcotest.failf "no object holds %s" key

(* The table of the first campaign of the fixture, once it is open. *)
let opened folder =
  let first = In_channel.with_open_bin "fixtures/trpg_table/campaigns.jsonl" (fun channel ->
      Option.get (In_channel.input_line channel)) in
  let line = match get "steps" (Json.from_string first) with
    | `List (step :: _) -> get "line" step
    | _ -> Alcotest.fail "a campaign has steps" in
  Out_channel.with_open_bin (Filename.concat folder "log.jsonl") (fun channel ->
      Out_channel.output_string channel (match line with `String line -> line ^ "\n" | _ -> Alcotest.fail "a line"));
  match ok "the log" (T.Log.read (T.Log.create ~state:folder [])) with
  | [ line ] -> ok "the table" (T.State.advance None line)
  | [] | _ :: _ :: _ -> Alcotest.fail "one line reads as one"

let with_table run () =
  let folder = Filename.temp_dir "trpg-asks" "" in
  Fun.protect ~finally:(fun () -> Sys.remove (Filename.concat folder "log.jsonl"); Sys.rmdir folder)
    (fun () -> run (opened folder))

let choice changes : Json.t =
  let kept = [ "text", `String "Force the door."; "ability", `String "str"; "dc", `Int 12; "gain", `Int 1;
               "hp_delta", `Int (-2); "danger", `Int 1; "item", `String "a key" ] in
  `Assoc (List.map (fun (key, value) -> key, Option.value (List.assoc_opt key changes) ~default:value) kept)

let other = choice [ "text", `String "Call out."; "ability", `String "cha" ]

let written table choices =
  T.Narrate.written table (`Assoc [ "narration", `String "The lamp is out."; "situation", `String "The door is shut.";
                                    "options", `List choices ])

let taken what table choices = match written table choices with
  | Ok (T.Narrate.Scene { choices = read; _ }) ->
    Alcotest.(check int) what (List.length choices) (List.length read)
  | Ok (T.Narrate.Epilogue _) -> Alcotest.failf "%s: the campaign goes on" what
  | Error why -> Alcotest.failf "%s: %s" what why

let refused what table choices = match written table choices with
  | Ok _ -> Alcotest.failf "%s: taken" what
  | Error _ -> ()

let alike table =
  refused "the same stakes in other words" table [ choice []; choice [ "text", `String "Kick the door." ]; other ];
  List.iter (fun (key, value) -> taken ("another " ^ key) table [ choice []; choice [ key, value ]; other ])
    [ "ability", `String "dex"; "dc", `Int 13; "gain", `Int 2; "hp_delta", `Int (-3); "danger", `Int 2;
      "item", `String "a rope" ]

let unplayable table =
  refused "one ability only" table [ choice []; choice [ "dc", `Int 13 ] ];
  refused "an ability that nobody has" table [ choice [ "ability", `String "luck" ]; other ];
  refused "a failure that heals" table [ choice [ "hp_delta", `Int 1 ]; other ];
  refused "no choice" table [];
  match T.Narrate.written table (`Assoc [ "narration", `String "It is over."; "epilogue", `String "They went home." ]) with
  | Ok _ -> Alcotest.fail "an epilogue of a campaign that goes on"
  | Error _ -> ()

let () = Alcotest.run "trpg_table_asks" [
    "a narrated scene", [
      Alcotest.test_case "a choice that is there twice" `Quick (with_table alike);
      Alcotest.test_case "a scene that cannot be played" `Quick (with_table unplayable);
    ];
  ]

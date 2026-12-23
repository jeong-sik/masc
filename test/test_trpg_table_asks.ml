(* masc.trpg_table asks for a scene and reads what the model wrote. A choice is
   there twice only when every stake of the two is the same, and a scene that
   the rules cannot play is refused with a reason. A request that does not fit
   leaves out its oldest rounds, and an answer of the operator names each
   question once. *)

module T = Trpg_table
module Json = Yojson.Safe

let message = Addon_records.Errors.message
let ok what = function Ok value -> value | Error error -> Alcotest.failf "%s: %s" what (message error)

let get key value = match value with
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> Alcotest.failf "no object holds %s" key

let items = function `List items -> items | _ -> Alcotest.fail "not an array"
let text = function `String text -> text | _ -> Alcotest.fail "not a text"

(* The table that the first lines of a campaign of the fixture leave. *)
let table_of ~campaign ~lines folder =
  let cases = In_channel.with_open_bin "fixtures/trpg_table/campaigns.jsonl" In_channel.input_lines in
  let steps = items (get "steps" (Json.from_string (List.nth cases campaign))) in
  Out_channel.with_open_bin (Filename.concat folder "log.jsonl") (fun channel ->
      List.iteri (fun at step ->
          if at < lines then Out_channel.output_string channel (text (get "line" step) ^ "\n")) steps);
  let read = ok "the log" (T.Log.read (T.Log.create ~state:folder [])) in
  Alcotest.(check int) "the lines are there" lines (List.length read);
  Option.get (List.fold_left (fun table line -> Some (ok "the table" (T.State.advance table line))) None read)

let with_table ?(campaign = 0) ?(lines = 1) run () =
  let folder = Filename.temp_dir "trpg-asks" "" in
  Fun.protect ~finally:(fun () -> Sys.remove (Filename.concat folder "log.jsonl"); Sys.rmdir folder)
    (fun () -> run (table_of ~campaign ~lines folder))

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

(* A space that only Unicode calls one goes from the ends as any other. *)
let spaces table =
  match T.Narrate.written table (`Assoc [ "narration", `String "\u{3000}The lamp is\u{3000}out.\u{a0}\n";
                                          "situation", `String "The door is shut."; "options", `List [ choice []; other ] ]) with
  | Ok (T.Narrate.Scene { narration; _ }) -> Alcotest.(check string) "the narration" "The lamp is\u{3000}out." narration
  | Ok (T.Narrate.Epilogue _) -> Alcotest.fail "the campaign goes on"
  | Error why -> Alcotest.fail why

(* -- The request. -- *)

let prompt text = T.Prompt.read text T.Narrate.tokens
let every_token = String.concat " " (List.map (fun name -> "{{" ^ name ^ "}}") T.Narrate.tokens)

(* The rounds before the last one that a request tells of. *)
let rounds_told body = match items (get "messages" body) with
  | [ message ] ->
    List.map (fun round -> match get "round" round with `Int round -> round | _ -> Alcotest.fail "a round")
      (items (get "history" (Json.from_string (text (get "text" message)))))
  | _ -> Alcotest.fail "one message"

(* The fifth scene is asked for: rounds 1 to 3 are history. *)
let oldest_rounds_go table =
  let prompt = ok "the prompt" (prompt every_token) in
  let told most =
    match T.Narrate.request prompt ~fits:(fun body -> List.length (rounds_told body) <= most) table with
    | Some body -> rounds_told body
    | None -> Alcotest.fail "a scene is asked for" in
  let rounds = Alcotest.(check (list int)) in
  rounds "all fit" [ 1; 2; 3 ] (told 3);
  rounds "two fit" [ 2; 3 ] (told 2);
  rounds "none fits" [] (told 0)

let prompts () =
  let refused what text = match prompt text with
    | Ok _ -> Alcotest.failf "%s: taken" what
    | Error (`Log_error _) -> () in
  ignore (ok "every token" (prompt every_token));
  refused "a token is missing" "{{rules}}";
  refused "a token that stands for nothing" (every_token ^ " {{luck}}");
  refused "a token without its end" (every_token ^ " {{rules");
  refused "a token without its start" (every_token ^ " rules}}")

(* -- The operator's answer. -- *)

let answer names : Json.t =
  `Assoc [ "status", `String "answered"; "answered_at", `Float 1.0; "responder", `Assoc [];
           "answers", `List (List.map (fun name ->
               `Assoc [ "question_id", `String name; "response", `Assoc [ "kind", `String "skipped" ] ]) names) ]

let each_question_once () =
  let read names = T.Answer.asked ~questions:[ "intent"; "option" ] (answer names) in
  (match read [ "option"; "intent" ] with
   | Ok (T.Answer.Came { T.Answer.responses = [ T.Answer.Skipped; T.Answer.Skipped ]; _ }) -> ()
   | Ok (T.Answer.Came _ | T.Answer.Did_not_come _) -> Alcotest.fail "both questions are answered"
   | Error (`Invalid_result why) -> Alcotest.fail why);
  List.iter (fun (what, names) -> match read names with
      | Ok _ -> Alcotest.failf "%s: taken" what
      | Error (`Invalid_result _) -> ())
    [ "one is missing", [ "intent" ]; "one comes twice", [ "intent"; "option"; "option" ];
      "one that nobody asked", [ "intent"; "option"; "why" ]; "another in its place", [ "intent"; "why" ] ]

let () = Alcotest.run "trpg_table_asks" [
    "a request", [
      Alcotest.test_case "the oldest rounds are left out" `Quick (with_table ~campaign:10 ~lines:12 oldest_rounds_go);
      Alcotest.test_case "a prompt names each token" `Quick prompts;
    ];
    "an answer", [ Alcotest.test_case "each question is answered once" `Quick each_question_once ];
    "a narrated scene", [
      Alcotest.test_case "a choice that is there twice" `Quick (with_table alike);
      Alcotest.test_case "a scene that cannot be played" `Quick (with_table unplayable);
      Alcotest.test_case "white space at the ends" `Quick (with_table spaces);
    ];
  ]

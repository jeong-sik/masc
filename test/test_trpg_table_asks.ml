(* masc.trpg_table asks for a scene, for what each seat does and for the next
   story, and reads what comes back. A choice is there twice only when every
   stake of the two is the same, and a scene that the rules cannot play is
   refused with a reason. A request that does not fit leaves out its oldest
   part, and an answer of the operator names each question once. *)

module T = Trpg_table
module Json = Yojson.Safe
module Campaigns = Trpg_campaigns_laws

let message = Addon_records.Errors.message
let ok what = function Ok value -> value | Error error -> Alcotest.failf "%s: %s" what (message error)

let get key value = match value with
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> Alcotest.failf "no object holds %s" key

let items = function `List items -> items | _ -> Alcotest.fail "not an array"
let text = function `String text -> text | _ -> Alcotest.fail "not a text"
let number = function `Int number -> number | _ -> Alcotest.fail "not a number"

(* -- Tables, as their logs leave them. -- *)

let ruleset = (ok "the package" T.Package.here).rulesets.default

let sitter ?(operator = false) seat : T.Event.character =
  { seat; name = String.capitalize_ascii seat; operator; hp = 10; items = [];
    abilities = List.map (fun (one : T.Ruleset.ability) -> one.id, 10) ruleset.abilities }

let opened campaign_id : T.Event.t =
  Campaign_opened {
    campaign_id; premise = "A lighthouse went dark."; goal = "Light it again."; follows = Campaigns.Next;
    language = "en"; seed = 7; ruleset; theme = "classic"; at = 1.0;
    party = [ sitter "kiri"; sitter ~operator:true "op"; sitter "bram" ] }

let asks_for round : T.Event.t =
  Narration_requested { request_id = Printf.sprintf "narration-%d" round; round; at = 1.0 }

let offered text ability : T.Event.choice =
  { text; ability; difficulty = 12; gain = 1; hp_delta = -2; danger = 1; item = None }

let told round : T.Event.t =
  Scene_narrated { round; narration = "The lamp is out."; situation = "The door is shut."; at = 1.0;
                   choices = [ offered "Force the door." "str"; offered "Call out." "cha"; offered "Wait." "wis" ] }

let closed round : T.Event.t = Round_closed { round; at = 1.0 }

let table_of ?(campaign = "c-1") lines =
  List.fold_left (fun table line -> ok "the table" (T.State.advance (Some table) line))
    (ok "the first line" (T.State.advance None [ opened campaign; asks_for 1 ])) lines

(* The rounds before this one are over, and its scene is asked for. *)
let asked_for round =
  table_of (List.concat_map (fun past -> [ [ told past ]; [ closed past; asks_for (past + 1) ] ])
              (List.init (round - 1) (fun past -> past + 1)))

let ended campaign = table_of ~campaign [ [ told 1 ]; [ T.Event.Ended { ending = Campaigns.StoppedByOperator; at = 2.0 } ] ]

let with_first_scene run () = run (asked_for 1)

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

(* What a request tells, as whoever is asked reads it. *)
let payload body = match items (get "messages" body) with
  | [ message ] -> Json.from_string (text (get "text" message))
  | _ -> Alcotest.fail "one message"

let numbers key name body = List.map (fun one -> number (get name one)) (items (get key (payload body)))
let some what = function Some body -> body | None -> Alcotest.failf "%s is asked for" what
let lists = Alcotest.(check (list int))

(* The fifth scene is asked for: round 4 is told on its own, and rounds 1 to 3
   are history. *)
let oldest_rounds_go () =
  let prompt = ok "the prompt" (prompt every_token) in
  let table = asked_for 5 in
  let rounds = numbers "history" "round" in
  let told most =
    rounds (some "a scene" (T.Narrate.request prompt ~fits:(fun body -> List.length (rounds body) <= most) table)) in
  lists "all fit" [ 1; 2; 3 ] (told 3);
  lists "two fit" [ 2; 3 ] (told 2);
  lists "none fits" [] (told 0)

(* The operator sits between the two that are asked, and has no number. *)
let each_seat_is_asked () =
  let table = ok "the scene" (T.State.advance (Some (asked_for 2)) [ told 2 ]) in
  let requests = T.Seats.requests ~system:"Choose." ~fits:(fun _ -> true) table in
  let seen body =
    let told = payload body in
    let seat = text (get "seat" (get "you" told)) in
    Alcotest.(check (option string)) "the answer goes to who was asked" (Some seat)
      (T.Seats.seat_of table (text (get "request_id" body)));
    Alcotest.(check bool) "the others are told, and not the one that is asked" false
      (List.exists (fun other -> String.equal seat (text (get "seat" other))) (items (get "others" told)));
    Alcotest.(check int) "it can take what the scene offers" (List.length (items (get "options" (get "scene" told))))
      (number (get "maximum" (get "choice" (get "properties" (get "schema" body)))));
    lists "it is told what went before" [ 1 ] (numbers "history" "round" body);
    text (get "output" body), seat in
  Alcotest.(check (list (pair string string))) "who is asked by which output" [ "seat_1", "kiri"; "seat_2", "bram" ]
    (List.map seen requests);
  Alcotest.(check (option string)) "a request that nobody made" None (T.Seats.seat_of table "seat-c-1-1-1")

(* -- The next campaign. -- *)

let next_asked ~fits =
  let tallies = List.map (fun number -> T.Tally.of_table number (ended (Printf.sprintf "c-%d" number))) [ 3; 2; 1 ] in
  some "the next campaign" (T.Next.request ~system:"Write." ~fits ~tallies (ended "c-3"))

let the_campaign_that_ended_is_told () =
  let campaigns = numbers "campaigns" "number" in
  let told most = campaigns (next_asked ~fits:(fun body -> List.length (campaigns body) <= most)) in
  lists "all fit" [ 1; 2; 3 ] (told 3);
  lists "two fit" [ 2; 3 ] (told 2);
  lists "the last one stays" [ 3 ] (told 0)

(* What a request offers is taken, and nothing past it. *)
let by_the_offered_numbers () =
  let offered = List.hd (items (get "rulesets" (payload (next_asked ~fits:(fun _ -> true))))) in
  let story difficulty : Json.t =
    `Assoc [ "premise", `String "A ship ran aground."; "goal", `String "Bring its crew ashore.";
             "ruleset", get "name" offered; "difficulty", difficulty ] in
  let widest = get "difficulty" offered in
  (match T.Next.written (story widest) with
   | Ok written ->
     let same difficulty = Json.to_string (Json.sort difficulty) in
     Alcotest.(check string) "played by these numbers" (same widest)
       (same (T.Ruleset.difficulty_to_json (T.Ruleset.widest written.ruleset)))
   | Error why -> Alcotest.fail why);
  let longer = match widest with
    | `Assoc fields ->
      `Assoc (List.map (function
          | "tracks", tracks ->
            "tracks", T.Exact.within [] [ "goal", `Int (number (get "goal" tracks) + 1) ] tracks
          | field -> field) fields)
    | _ -> Alcotest.fail "a difficulty is an object" in
  match T.Next.written (story longer) with
  | Ok _ -> Alcotest.fail "a longer track than the ruleset has"
  | Error _ -> ()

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
      Alcotest.test_case "the oldest rounds are left out" `Quick oldest_rounds_go;
      Alcotest.test_case "a prompt names each token" `Quick prompts;
      Alcotest.test_case "each seat by its number" `Quick each_seat_is_asked;
      Alcotest.test_case "the last campaigns are told" `Quick the_campaign_that_ended_is_told;
      Alcotest.test_case "the next campaign by the offered numbers" `Quick by_the_offered_numbers;
    ];
    "an answer", [ Alcotest.test_case "each question is answered once" `Quick each_question_once ];
    "a narrated scene", [
      Alcotest.test_case "a choice that is there twice" `Quick (with_first_scene alike);
      Alcotest.test_case "a scene that cannot be played" `Quick (with_first_scene unplayable);
      Alcotest.test_case "white space at the ends" `Quick (with_first_scene spaces);
    ];
  ]

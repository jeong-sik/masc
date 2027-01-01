(* masc.trpg_table plays campaign after campaign by the answers that the host
   brings: what is asked next, that the dice come from the campaign alone, that
   a seat's answer always ends its turn, and that an answer that cannot be kept
   leaves something in the log all the same. *)

module T = Trpg_table
module Json = Yojson.Safe
module Campaigns = Trpg_campaigns_laws

let message = function
  | `Refused why | `Unfit why | `Invalid_result why -> why
  | (`Log_error _ | `Io_error _) as error -> Addon_records.Errors.message error

let ok what = function Ok value -> value | Error error -> Alcotest.failf "%s: %s" what (message error)
let read what = function Ok value -> value | Error (`Log_error why) -> Alcotest.failf "%s: %s" what why

let get key value = match value with
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> Alcotest.failf "no object holds %s" key

let text = function `String text -> text | _ -> Alcotest.fail "not a text"
let items = function `List items -> items | _ -> Alcotest.fail "not an array"

let host =
  let file name = In_channel.with_open_bin (Filename.concat "../addons/trpg-table/prompts" name) In_channel.input_all in
  let prompt name tokens = read name (T.Prompt.read (file name) tokens) in
  { T.Write.narrate = prompt "narrate.md" T.Narrate.tokens; draw = T.Draw.filled (prompt "draw.md" T.Draw.tokens);
    declare = file "declare.md"; next = file "next.md"; fits = (fun _ -> true) }

let with_folder run =
  let folder = Filename.temp_dir "trpg-play" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree folder) (fun () -> run folder)

let everything_fits _ ~receipt:_ ~seconds:_ = None
let table ?(too_long = everything_fits) folder = T.Flow.create folder host too_long
let log_path folder = Filename.concat folder "trpg-table/campaigns/1/log.jsonl"
let log folder = In_channel.with_open_bin (log_path folder) In_channel.input_all

let appends folder text =
  Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 (log_path folder) (fun channel ->
      Out_channel.output_string channel text)

let shown flow = ok "the table" (T.Flow.shown flow)

let last flow = match (shown flow).current.table with
  | Some table -> table
  | None -> Alcotest.fail "a campaign was opened"

(* -- What is played. -- *)

let write flow what ready = ok what (T.Flow.write flow (ok what ready))

let refused what = function
  | Error (`Refused _) -> ()
  | Error ((`Unfit _ | `Invalid_result _ | `Log_error _ | `Io_error _) as error) ->
    Alcotest.failf "%s: %s" what (message error)
  | Ok (_ : T.Flow.ready) -> Alcotest.failf "%s: written" what

let unfit what = function
  | Error (`Unfit _) -> ()
  | Error ((`Refused _ | `Invalid_result _ | `Log_error _ | `Io_error _) as error) ->
    Alcotest.failf "%s: %s" what (message error)
  | Ok (_ : T.Flow.ready) -> Alcotest.failf "%s: written" what

(* Scores that no check of difficulty 5 can miss. *)
let strong = Some (List.map (fun id -> id, 18) [ "str"; "dex"; "con"; "int"; "wis"; "cha" ])
let sitter ?(operator = false) seat = { T.Play.seat; name = String.capitalize_ascii seat; operator; abilities = strong }

let opening ?(pictures = false) ?(follows = Campaigns.Stop) ?(party = [ sitter "kiri" ]) flow =
  T.Flow.opens flow {
    asked_as = "first"; premise = "A lighthouse went dark."; goal = "Light it again."; ruleset = "basic"; follows;
    language = "en"; theme = "classic"; party; pictures } ~seed:7 ~at:1.0

let opens ?pictures ?follows ?party flow = write flow "the open" (opening ?pictures ?follows ?party flow)

let choice ?(difficulty = 12) ?(gain = 1) ability said : Json.t =
  `Assoc [ "text", `String said; "ability", `String ability; "dc", `Int difficulty; "gain", `Int gain;
           "hp_delta", `Int (-2); "danger", `Int 1 ]

let answered output : Json.t = `Assoc [ "status", `String "answered"; "output", `Assoc output ]

let scene choices =
  answered [ "narration", `String "The lamp is out."; "situation", `String "The door is shut."; "options", `List choices ]

let playable = scene [ choice "str" "Force the door."; choice "cha" "Call out." ]
let same_twice = scene [ choice "str" "Force the door."; choice "str" "Kick the door."; choice "cha" "Call out." ]

(* A model answered, and the host could not read it; or no model answered. *)
let unreadable : Json.t = `Assoc [ "status", `String "invalid_output"; "detail", `String "the answer is not JSON" ]
let unanswered : Json.t = `Assoc [ "status", `String "not_allowed" ]

let takes number = answered [ "choice", `Int number; "how", `String "With the shoulder." ]

let listed flow = ok "the listing" (T.Flow.listing flow)
let id request = text (get "request_id" request)

(* What the host is asked for, in its order: an output, or the operator. *)
let output request = match get "output" request with
  | `String output -> output
  | _ -> text (get "kind" request)

let told request = match items (get "messages" request) with
  | [ message ] -> Json.from_string (text (get "text" message))
  | _ -> Alcotest.fail "one message"

let asks what expected flow = Alcotest.(check (list string)) what expected (List.map output (listed flow))

let asked flow name = match List.find_opt (fun request -> String.equal (output request) name) (listed flow) with
  | Some request -> request
  | None -> Alcotest.failf "%s is not asked for" name

let delivers flow request_id result ~at = ok "the delivery" (T.Flow.deliver flow ~request_id result ~at)
let brings flow name result ~at =
  Alcotest.(check bool) (name ^ " is taken") true (delivers flow (id (asked flow name)) result ~at)

let a_round folder =
  let flow = table folder in
  opens ~party:[ sitter "kiri"; sitter "bram" ] flow;
  asks "a scene is asked for" [ "narrate" ] flow;
  let narration = id (asked flow "narrate") in
  brings flow "narrate" playable ~at:2.0;
  asks "then every seat at once" [ "seat_1"; "seat_2" ] flow;
  let second = id (asked flow "seat_2") in
  brings flow "seat_2" (takes 2) ~at:3.0;
  asks "in any order" [ "seat_1" ] flow;
  Alcotest.(check bool) "an answer that comes twice" false (delivers flow second (takes 1) ~at:3.5);
  brings flow "seat_1" (takes 1) ~at:4.0;
  asks "the last answer closes the round" [ "narrate" ] flow;
  Alcotest.(check bool) "by another name" false (String.equal narration (id (asked flow "narrate")));
  log folder

let the_same_dice () =
  let once = with_folder a_round in
  Alcotest.(check string) "the same answers write the same log" once (with_folder a_round)

(* The host takes no other question under a name that it knows. *)
let a_question_that_stays folder =
  let flow = table folder in
  opens ~party:[ sitter "kiri"; sitter "bram" ] flow;
  brings flow "narrate" playable ~at:2.0;
  let before = Json.to_string (asked flow "seat_1") in
  let same what = Alcotest.(check string) what before (Json.to_string (asked flow "seat_1")) in
  brings flow "seat_2" (takes 2) ~at:3.0;
  same "after another seat declared";
  write flow "the operator sits down" (T.Flow.sits flow (sitter ~operator:true "op") ~at:4.0);
  same "after the operator sat down"

(* Whatever comes back, the seat has had its turn and the campaign goes on. *)
let a_seat_that_cannot_be_read () =
  List.iter (fun (what, result) ->
      with_folder (fun folder ->
          let flow = table folder in
          opens flow;
          brings flow "narrate" playable ~at:2.0;
          brings flow "seat_1" result ~at:3.0;
          asks (what ^ ": the campaign goes on") [ "narrate" ] flow;
          match (last flow).declarations with
          | [ { act = T.State.Held_back; intent; _ } ] ->
            Alcotest.(check bool) (what ^ ": why is told") true (String.length intent > 0)
          | [] | [ { act = T.State.Rolled _; _ } ] | _ :: _ :: _ -> Alcotest.failf "%s: the seat holds back" what))
    [ "no answer", `Assoc [ "status", `String "invalid_output"; "detail", `String "choice is missing" ];
      "a choice that is not there", takes 3; "nothing chosen", answered [ "how", `String "Slowly." ];
      "an answer of another shape", answered [ "narration", `String "The door gives way." ] ]

let closed_by_hand folder =
  let flow = table folder in
  opens ~party:[ sitter "kiri"; sitter "bram" ] flow;
  brings flow "narrate" playable ~at:2.0;
  let late = id (asked flow "seat_2") in
  brings flow "seat_1" (takes 1) ~at:3.0;
  let closes () = T.Flow.closes flow ~round:1 ~at:4.0 () in
  write flow "the close" (closes ());
  refused "closed twice" (closes ());
  asks "the next scene does not wait" [ "narrate" ] flow;
  Alcotest.(check bool) "an answer that is late" false (delivers flow late (takes 1) ~at:5.0)

let who_sits () =
  let party count = List.init count (fun at -> sitter (Printf.sprintf "seat%d" at)) in
  with_folder (fun folder ->
      let flow = table folder in
      refused "nobody" (opening ~party:[] flow);
      refused "more than are asked" (opening ~party:(party (T.State.most_seats + 1)) flow);
      let seats = List.init T.State.most_seats (fun at -> Printf.sprintf "seat_%d" (at + 1)) in
      opens ~party:(sitter ~operator:true "op" :: party T.State.most_seats) flow;
      brings flow "narrate" playable ~at:2.0;
      asks "each by its number, the operator last" (seats @ [ "ask" ]) flow)

(* A line that does not follow from those before it is no record of this table. *)
let a_line_out_of_place folder =
  let flow = table folder in
  opens flow;
  let before = String.length (log folder) in
  brings flow "narrate" playable ~at:2.0;
  let whole = log folder in
  appends folder (String.sub whole before (String.length whole - before));
  match T.Flow.shown (table folder) with
  | Error (`Log_error _) -> ()
  | Error (`Io_error why) -> Alcotest.fail why
  | Ok _ -> Alcotest.fail "the same scene is told twice"

(* -- An answer that is not kept as it came. -- *)

let asks_the_operator flow result folder =
  brings flow "narrate" result ~at:2.0;
  let question = id (asked flow "ask") in
  let written = log folder in
  let again = table folder in
  asks "after a restart too" [ "ask" ] again;
  let retry : Json.t =
    `Assoc [ "status", `String "answered"; "answered_at", `Float 3.0;
             "responder", `Assoc [ "kind", `String "operator" ];
             "answers", `List [ `Assoc [ "question_id", `String (question ^ "-choice");
                                         "response", `Assoc [ "kind", `String "chose"; "choice_ids", `List [ `String "retry" ] ] ] ] ] in
  brings again "ask" retry ~at:3.0;
  Alcotest.(check bool) "nothing that was written goes" true (String.starts_with ~prefix:written (log folder));
  asks "a scene is asked for again" [ "narrate" ] again

(* One answer out of shape does not stop a campaign that nobody watches. *)
let asked_once_more result folder =
  let flow = table folder in
  opens flow;
  let first = asked flow "narrate" in
  brings flow "narrate" result ~at:1.5;
  asks "the cable is asked again, and no operator" [ "narrate" ] (table folder);
  let again = asked flow "narrate" in
  Alcotest.(check bool) "by another name" false (String.equal (id first) (id again));
  Alcotest.(check string) "told why its answer was refused" (Option.get (last flow).stall).reason
    (text (get "refused" (told again)));
  asks_the_operator flow result folder;
  let flow = table folder in
  brings flow "narrate" result ~at:4.0;
  asks "who is asked about every later one" [ "ask" ] flow

let once_more_in_each_scene folder =
  let flow = table folder in
  opens flow;
  brings flow "narrate" unreadable ~at:1.5;
  brings flow "narrate" playable ~at:2.0;
  brings flow "seat_1" (takes 1) ~at:3.0;
  brings flow "narrate" same_twice ~at:4.0;
  asks "the next scene is asked for once more too" [ "narrate" ] flow;
  Alcotest.(check int) "and the round before it is counted once" 1 (List.length (last flow).results)

let nobody_told folder =
  let flow = table folder in
  opens flow;
  asks_the_operator flow unanswered folder

let without_room folder =
  let too_long _ ~receipt ~seconds:_ =
    let is_scene : T.Event.t -> bool = function Scene_narrated _ -> true | _ -> false in
    if List.exists is_scene receipt then Some "the table's rows" else None in
  let flow = table ~too_long folder in
  opens flow;
  asks_the_operator flow playable folder

let undrawn (shown : T.Flow.shown) =
  Option.bind shown.current.table (fun (table : T.State.t) -> table.undrawn)

(* A scene is not kept when its picture could not be refused afterwards: the
   host would bring the same answer for that picture for ever. *)
let without_room_for_a_refusal folder =
  let too_long shown ~receipt:_ ~seconds:_ = if Option.is_some (undrawn shown) then Some "the table's rows" else None in
  let flow = table ~too_long folder in
  opens ~pictures:true flow;
  asks_the_operator flow playable folder

(* The host may say more of a failure than a reply can show. *)
let a_long_failure folder =
  let too_long shown ~receipt:_ ~seconds:_ = match undrawn shown with
    | Some refused when String.length refused.reason > 100 -> Some "the table's rows"
    | Some _ | None -> None in
  let flow = table ~too_long folder in
  opens ~pictures:true flow;
  brings flow "narrate" playable ~at:2.0;
  let failed : Json.t = `Assoc [ "status", `String "failed"; "detail", `String (String.make 200 'x') ] in
  brings flow "draw" failed ~at:3.0;
  asks "the picture is not asked for again, and the campaign goes on" [ "seat_1" ] flow

(* Nobody could be asked about it, and the campaign would wait for ever. *)
let a_decision_about_nothing folder =
  let flow = table folder in
  opens flow;
  match T.State.advance (Some (last flow))
          [ T.Event.Decision_asked { ask_id = "decision"; request_id = "narration"; at = 2.0 } ] with
  | Error (`Log_error _) -> ()
  | Ok _ -> Alcotest.fail "a decision is asked about a scene that nobody refused"

(* -- Two campaigns, by a worker that starts again before every answer. -- *)

let picture = answered [ "shapes", `List [
    `Assoc [ "kind", `String "rect"; "x", `Int 1; "y", `Int 1; "w", `Int 9; "h", `Int 9; "fill", `String "#102030" ] ] ]

let epilogue = answered [ "narration", `String "It burns."; "epilogue", `String "They went home." ]

(* Two checks that cannot be missed meet the goal. *)
let story ?(goal_track = 2) () =
  answered [ "premise", `String "A ship ran aground below the light."; "goal", `String "Bring its crew ashore.";
             "ruleset", `String "basic";
             "difficulty", Json.from_string (Printf.sprintf
                 {|{"tracks": {"goal": %d, "danger": 4, "idle": 1}, "dc": {"low": 5, "high": 5},
                    "scene_hp": {"low": -9, "high": 0},
                    "option": {"gain": {"low": 1, "high": 1}, "danger": {"low": 1, "high": 1}}}|} goal_track) ]

(* In words what to do, and the first choice. *)
let operator request ~at : Json.t =
  let answer question response : Json.t =
    `Assoc [ "question_id", get "question_id" question; "response", `Assoc response ] in
  match items (get "questions" request) with
  | [ intent; choice ] ->
    `Assoc [ "status", `String "answered"; "answered_at", `Float at; "responder", `Assoc [ "surface", `String "tui" ];
             "answers", `List [
               answer intent [ "kind", `String "wrote"; "text", `String "With the shoulder." ];
               answer choice [ "kind", `String "chose"; "choice_ids", `List [ `String "1" ] ] ] ]
  | asked -> Alcotest.failf "%d questions" (List.length asked)

let an_answer (table : T.State.t) request ~at = match output request with
  | "draw" -> picture
  | "narrate" when Option.is_some table.turns.decided -> epilogue
  | "narrate" ->
    let gain = table.opened.ruleset.numbers.option_gain.high in
    scene [ choice ~difficulty:5 ~gain "str" "Force the door."; choice ~difficulty:5 ~gain "cha" "Call out." ]
  | "next" -> story ()
  | "ask" -> operator request ~at
  | _ -> takes 1

let rec played folder ~until at =
  let flow = table folder in
  match (shown flow).current.state, listed flow with
  | state, _ when state = until -> flow
  | _, _ when at > 60.0 -> Alcotest.fail "the campaigns do not go on"
  | _, [] -> Alcotest.fail "nothing is asked and the campaigns are not over"
  | _, request :: _ ->
    Alcotest.(check bool) (output request ^ " is taken") true
      (delivers flow (id request) (an_answer (last flow) request ~at) ~at);
    played folder ~until (at +. 1.0)

let by_answers_alone folder =
  opens ~pictures:true ~follows:Campaigns.Next
    ~party:[ sitter "kiri"; sitter ~operator:true "op"; sitter "bram" ] (table folder);
  (* What a write that was cut short leaves. *)
  appends folder {|{"events":[{"kind":|};
  let first = last (played folder ~until:(Campaigns.Over (1, Campaigns.GoalMet)) 3.0) in
  let flow = played folder ~until:(Campaigns.Over (2, Campaigns.GoalMet)) 30.0 in
  let second = last flow in
  let seats (table : T.State.t) = List.map (fun (one : T.Event.character) -> one.seat, one.operator) table.opened.party in
  Alcotest.(check (list (pair string bool))) "the same people sit down again" (seats first) (seats second);
  Alcotest.(check int) "by the numbers of the answer" 2 second.opened.ruleset.numbers.goal_track;
  Alcotest.(check string) "with its story" "Bring its crew ashore." second.opened.goal;
  Alcotest.(check bool) "and with dice of its own" false (Int.equal first.opened.seed second.opened.seed);
  let kinds = String.split_on_char '\n' (log folder) |> List.filter (fun line -> line <> "")
              |> List.concat_map (fun line ->
                  List.map (fun event -> text (get "kind" event)) (items (get "events" (Json.from_string line)))) in
  let times kind = kind, List.length (List.filter (String.equal kind) kinds) in
  (* A goal of 10, and a gain of 2 each round. *)
  Alcotest.(check (list (pair string int))) "what the first log holds"
    [ "scene_narrated", 5; "operator_answered", 5; "declared", 15; "round_closed", 5; "epilogue", 1; "ended", 1;
      "picture_drawn", 6 ]
    (List.map times [ "scene_narrated"; "operator_answered"; "declared"; "round_closed"; "epilogue"; "ended";
                      "picture_drawn" ]);
  asks "the last picture comes first" [ "draw" ] flow;
  brings flow "draw" picture ~at:70.0;
  asks "then the third campaign is asked for" [ "next" ] flow;
  write flow "the operator stops it there" (T.Flow.follows flow Campaigns.Stop ~at:71.0);
  asks "nothing is asked any more" [] flow

(* The rounds, up to the one that decides the campaign. *)
let rec decided folder at =
  let flow = table folder in
  match (last flow).turns.decided, listed flow with
  | Some _, _ -> flow, at
  | None, _ when at > 60.0 -> Alcotest.fail "the campaign is not decided"
  | None, [] -> Alcotest.fail "nothing is asked and the campaign is not decided"
  | None, request :: _ ->
    Alcotest.(check bool) (output request ^ " is taken") true
      (delivers flow (id request) (an_answer (last flow) request ~at) ~at);
    decided folder (at +. 1.0)

let an_epilogue_out_of_shape folder =
  opens (table folder);
  let flow, at = decided folder 2.0 in
  let first = asked flow "narrate" in
  brings flow "narrate" unreadable ~at;
  let again = asked (table folder) "narrate" in
  Alcotest.(check bool) "asked for once more, by another name" false (String.equal (id first) (id again));
  Alcotest.(check string) "told why its answer was refused" (Option.get (last flow).stall).reason
    (text (get "refused" (told again)));
  brings flow "narrate" playable ~at:(at +. 1.0);
  asks "a scene in its place is the operator's to decide about" [ "ask" ] (table folder)

(* -- The story of the next campaign. -- *)

(* A campaign that is over, and another is to follow. *)
let over ?too_long folder =
  let flow = table ?too_long folder in
  opens ~follows:Campaigns.Next flow;
  write flow "the end" (T.Flow.stops flow ~at:2.0);
  flow

let a_story_that_opens_nothing folder =
  let flow = over folder in
  let another what request =
    let why = match (last flow).next.untold with
      | Some untold -> untold.reason
      | None -> Alcotest.fail "the log says why" in
    let again = asked (table folder) "next" in
    Alcotest.(check bool) (what ^ ": another request") false (String.equal (id request) (id again));
    Alcotest.(check string) (what ^ ": that tells why") why (text (get "refused" (told again)));
    again in
  let first = asked flow "next" in
  brings flow "next" (story ~goal_track:99 ()) ~at:3.0;
  let second = another "once more by itself" first in
  brings flow "next" unreadable ~at:4.0;
  asks "then it waits for the operator" [] (table folder);
  write flow "the operator says what follows" (T.Flow.follows flow Campaigns.Next ~at:5.0);
  let (_ : Json.t) = another "for the operator" second in
  brings flow "next" (story ()) ~at:6.0;
  asks "the next campaign begins" [ "narrate" ] flow

let nobody_told_what_follows folder =
  let flow = over folder in
  brings flow "next" unanswered ~at:3.0;
  asks "it waits for the operator at once" [] (table folder)

let is_over number flow = match (shown flow).current.state with
  | Campaigns.Over (last, _) -> Alcotest.(check int) "the campaign that is over" number last
  | Campaigns.Playing _ | Campaigns.Empty -> Alcotest.fail "the campaign is over"

(* The answer would open a campaign that no reply could show. *)
let a_story_without_room folder =
  let too_long (shown : T.Flow.shown) ~receipt:_ ~seconds:_ = match shown.current.state with
    | Campaigns.Playing 2 -> Some "the table's rows"
    | Campaigns.Playing _ | Campaigns.Over _ | Campaigns.Empty -> None in
  let flow = over ~too_long folder in
  brings flow "next" (story ()) ~at:3.0;
  asks "the host does not bring it for ever" [] flow;
  is_over 1 flow

(* The refusal of an answer has to fit too, before anything asks for one. *)
let no_room_for_no_story folder =
  let too_long (shown : T.Flow.shown) ~receipt:_ ~seconds:_ =
    match Option.bind shown.current.table (fun (table : T.State.t) -> table.next.untold) with
    | Some _ -> Some "the table's rows"
    | None -> None in
  let flow = table ~too_long folder in
  unfit "a campaign that another is to follow" (opening ~follows:Campaigns.Next flow);
  opens flow;
  unfit "and what follows one" (T.Flow.follows flow Campaigns.Next ~at:2.0)

(* -- What a campaign can be played by. -- *)

(* The package's ruleset with these abilities alone. *)
let with_abilities names =
  let package = read "the package" T.Package.here in
  let named ability = List.exists (String.equal (text (get "id" ability))) names in
  match T.Ruleset.to_json package.rulesets.default with
  | `Assoc fields ->
    T.Ruleset.of_json "cut" (`Assoc (List.map (function
        | "abilities", abilities -> "abilities", `List (List.filter named (items abilities))
        | field -> field) fields))
  | _ -> Alcotest.fail "a ruleset is an object"

let two_abilities () =
  let (_ : T.Ruleset.t) = read "two abilities" (with_abilities [ "str"; "con" ]) in
  match with_abilities [ "con" ] with
  | Error (`Log_error _) -> ()
  | Ok _ -> Alcotest.fail "no scene can be told with one ability"

let () =
  let case name test = Alcotest.test_case name `Quick (fun () -> with_folder test) in
  Alcotest.run "trpg_table_play" [
    "campaigns", [
      case "one after another, by answers alone" by_answers_alone;
      case "a story that opens nothing" a_story_that_opens_nothing;
      case "a story that nobody told" nobody_told_what_follows;
      case "a story that no reply could show" a_story_without_room;
      case "a story that could not be refused" no_room_for_no_story ];
    "a round", [
      Alcotest.test_case "and the same round again" `Quick the_same_dice;
      case "a question that stays as it was asked" a_question_that_stays;
      Alcotest.test_case "a seat's answer that cannot be read" `Quick a_seat_that_cannot_be_read;
      case "closed by hand" closed_by_hand;
      case "a scene that the log holds twice" a_line_out_of_place;
      Alcotest.test_case "who sits down" `Quick who_sits ];
    "rulesets", [ Alcotest.test_case "one that no scene could be told in" `Quick two_abilities ];
    "answers", [
      case "a scene that offers a choice twice" (asked_once_more same_twice);
      case "a scene that the host could not read" (asked_once_more unreadable);
      case "one answer out of shape in each scene" once_more_in_each_scene;
      case "an epilogue out of shape" an_epilogue_out_of_shape;
      case "a scene that nobody told" nobody_told;
      case "a scene that no reply could show" without_room;
      case "a picture that could not be refused" without_room_for_a_refusal;
      case "a picture that failed in many words" a_long_failure;
      case "a decision about nothing" a_decision_about_nothing ];
  ]

(* masc.trpg_table plays a campaign: what the host is asked next, what a call
   that comes twice does, that the dice come from the campaign alone, that an
   answer that cannot be kept leaves something in the log all the same, and
   how a campaign goes from a proposal to its end. *)

module T = Trpg_table
module Json = Yojson.Safe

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
  let prompt name tokens =
    let path = Filename.concat "../addons/trpg-table/prompts" name in
    read name (T.Prompt.read (In_channel.with_open_bin path In_channel.input_all) tokens) in
  { T.Write.narrate = prompt "narrate.md" T.Narrate.tokens; draw = T.Draw.filled (prompt "draw.md" T.Draw.tokens);
    fits = (fun _ -> true) }

let rec remove path =
  if Sys.is_directory path then begin
    Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
    Sys.rmdir path
  end else Sys.remove path

let with_folder run =
  let folder = Filename.temp_dir "trpg-play" "" in
  Fun.protect ~finally:(fun () -> remove folder) (fun () -> run folder)

let everything_fits _ ~receipt:_ ~seconds:_ = None
let table ?(too_long = everything_fits) folder = T.Flow.create folder host too_long
let log folder = In_channel.with_open_bin (Filename.concat folder "trpg-table/campaigns/1/log.jsonl") In_channel.input_all

(* -- What is played. -- *)

let write flow what ready = ok what (T.Flow.write flow (ok what ready))

let refused what = function
  | Error (`Refused _) -> ()
  | Error ((`Unfit _ | `Invalid_result _ | `Log_error _ | `Io_error _) as error) ->
    Alcotest.failf "%s: %s" what (message error)
  | Ok (_ : T.Flow.ready) -> Alcotest.failf "%s: written" what

let opens ?(pictures = false) flow =
  write flow "the open" (T.Flow.opens flow {
      asked_as = "first"; words = Said { premise = "A lighthouse went dark."; goal = "Light it again."; ruleset = "basic" };
      follows = Trpg_campaigns_laws.Stop; language = "en"; theme = "classic"; party = []; pictures } ~seed:7 ~at:1.0)

let choice ?(difficulty = 12) ability said : Json.t =
  `Assoc [ "text", `String said; "ability", `String ability; "dc", `Int difficulty; "gain", `Int 1; "hp_delta", `Int (-2);
           "danger", `Int 1 ]

let scene choices : Json.t =
  `Assoc [ "status", `String "answered";
           "output", `Assoc [ "narration", `String "The lamp is out."; "situation", `String "The door is shut.";
                              "options", `List choices ] ]

let playable = scene [ choice "str" "Force the door."; choice "cha" "Call out." ]

(* The one request that the host is asked: its kind and its id. *)
let asked flow = match ok "the listing" (T.Flow.listing flow) with
  | [ one ] -> text (get "kind" one), text (get "request_id" one)
  | listed -> Alcotest.failf "%d requests are listed" (List.length listed)

let kind = Alcotest.(check string)
let delivers flow request_id result ~at = ok "the delivery" (T.Flow.deliver flow ~request_id result ~at)

let a_round folder =
  let flow = table folder in
  opens flow;
  let what, narration = asked flow in
  kind "a scene is asked for" "exact_output" what;
  Alcotest.(check bool) "the scene is taken" true (delivers flow narration playable ~at:2.0);
  let declares () = T.Flow.declares flow ~seat:"kiri" ~round:1 ~choice:1 ~intent:"With the shoulder." ~at:3.0 () in
  write flow "the declaration" (declares ());
  refused "declared twice" (declares ());
  Alcotest.(check bool) "an answer that nobody waits for" false (delivers flow narration playable ~at:4.0);
  let closes () = T.Flow.closes flow ~round:1 ~at:5.0 () in
  write flow "the close" (closes ());
  refused "closed twice" (closes ());
  let what, next = asked flow in
  kind "the next scene is asked for" "exact_output" what;
  Alcotest.(check bool) "by another name" false (String.equal narration next);
  log folder

let the_same_dice () =
  let once = with_folder a_round in
  Alcotest.(check string) "the same calls write the same log" once (with_folder a_round)

(* -- An answer that is not kept as it came. -- *)

let asks_the_operator flow narration result folder =
  Alcotest.(check bool) "the answer is taken" true (delivers flow narration result ~at:2.0);
  let what, question = asked flow in
  kind "the operator is asked" "ask" what;
  let written = log folder in
  let again = table folder in
  let what, _ = asked again in
  kind "after a restart too" "ask" what;
  let retry : Json.t =
    `Assoc [ "status", `String "answered"; "answered_at", `Float 3.0;
             "responder", `Assoc [ "kind", `String "operator" ];
             "answers", `List [ `Assoc [ "question_id", `String (question ^ "-choice");
                                         "response", `Assoc [ "kind", `String "chose"; "choice_ids", `List [ `String "retry" ] ] ] ] ] in
  Alcotest.(check bool) "the operator answers" true (delivers again question retry ~at:3.0);
  Alcotest.(check bool) "nothing that was written goes" true (String.starts_with ~prefix:written (log folder));
  kind "a scene is asked for again" "exact_output" (fst (asked again))

let twice folder =
  let flow = table folder in
  opens flow;
  asks_the_operator flow (snd (asked flow)) (scene [ choice "str" "Force the door."; choice "str" "Kick the door."; choice "cha" "Call out." ]) folder

let without_room folder =
  let too_long _ ~receipt ~seconds:_ =
    let is_scene : T.Event.t -> bool = function Scene_narrated _ -> true | _ -> false in
    if List.exists is_scene receipt then Some "the table's rows" else None in
  let flow = table ~too_long folder in
  opens flow;
  asks_the_operator flow (snd (asked flow)) playable folder

let undrawn (shown : T.Flow.shown) =
  Option.bind shown.current.table (fun (table : T.State.t) -> table.undrawn)

(* A scene is not kept when its picture could not be refused afterwards: the
   host would bring the same answer for that picture for ever. *)
let without_room_for_a_refusal folder =
  let too_long shown ~receipt:_ ~seconds:_ = if Option.is_some (undrawn shown) then Some "the table's rows" else None in
  let flow = table ~too_long folder in
  opens ~pictures:true flow;
  asks_the_operator flow (snd (asked flow)) playable folder

(* The host may say more of a failure than a reply can show. *)
let a_long_failure folder =
  let too_long shown ~receipt:_ ~seconds:_ = match undrawn shown with
    | Some refused when String.length refused.reason > 100 -> Some "the table's rows"
    | Some _ | None -> None in
  let flow = table ~too_long folder in
  opens ~pictures:true flow;
  Alcotest.(check bool) "the scene is taken" true (delivers flow (snd (asked flow)) playable ~at:2.0);
  let failed : Json.t = `Assoc [ "status", `String "failed"; "detail", `String (String.make 200 'x') ] in
  Alcotest.(check bool) "the failure is taken" true (delivers flow (snd (asked flow)) failed ~at:3.0);
  Alcotest.(check int) "the picture is not asked for again" 0 (List.length (ok "the listing" (T.Flow.listing flow)));
  match (ok "the table" (T.Flow.shown flow)).current.state with
  | Trpg_campaigns_laws.Playing _ -> ()
  | Trpg_campaigns_laws.Over _ | Trpg_campaigns_laws.Empty -> Alcotest.fail "the campaign goes on"

(* Nobody could be asked about it, and the campaign would wait for ever. *)
let a_decision_about_nothing folder =
  let flow = table folder in
  opens flow;
  let shown = ok "the table" (T.Flow.shown flow) in
  match T.State.advance shown.current.table
          [ T.Event.Decision_asked { ask_id = "decision"; request_id = "narration"; at = 2.0 } ] with
  | Error (`Log_error _) -> ()
  | Ok _ -> Alcotest.fail "a decision is asked about a scene that nobody refused"

(* -- A whole campaign, by a worker that starts again before every answer. -- *)

(* Two checks that a score of 18 cannot miss meet the goal. *)
let easy = read "the difficulty" (T.Ruleset.difficulty_of_json (Json.from_string
    {|{"tracks": {"goal": 2, "danger": 4, "idle": 1}, "dc": {"low": 5, "high": 5}, "scene_hp": {"low": -9, "high": 0},
       "option": {"gain": {"low": 1, "high": 1}, "danger": {"low": 1, "high": 1}}}|}) "difficulty")

let answered output : Json.t = `Assoc [ "status", `String "answered"; "output", `Assoc output ]

let picture = answered [ "shapes", `List [
    `Assoc [ "kind", `String "rect"; "x", `Int 1; "y", `Int 1; "w", `Int 9; "h", `Int 9; "fill", `String "#102030" ] ] ]

let epilogue = answered [ "narration", `String "It burns."; "epilogue", `String "They went home." ]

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

let decided (shown : T.Flow.shown) = match shown.current.table with
  | Some table -> Option.is_some table.turns.decided
  | None -> false

let rec played_on folder at =
  let flow = table folder in
  match ok "the listing" (T.Flow.listing flow) with
  | _ :: _ when at > 30.0 -> Alcotest.fail "the campaign does not end"
  | [] -> flow
  | request :: _ ->
    let result = match text (get "kind" request), get "output" request with
      | "exact_output", `String "draw" -> picture
      | "exact_output", _ when decided (ok "the table" (T.Flow.shown flow)) -> epilogue
      | "exact_output", _ -> scene [ choice ~difficulty:5 "str" "Force the door."; choice ~difficulty:5 "cha" "Call out." ]
      | _, _ -> operator request ~at in
    Alcotest.(check bool) "the answer is taken" true
      (delivers flow (text (get "request_id" request)) result ~at);
    played_on folder (at +. 1.0)

let from_a_proposal_to_the_end folder =
  let flow = table folder in
  let ready, name = ok "the proposal" (T.Flow.proposes flow ~by:"designer" ~premise:"A lighthouse went dark."
      ~goal:"Light it again." ~ruleset:"basic" ~difficulty:easy ~reason:"A short one." ~at:1.0) in
  write flow "the proposal" (Ok ready);
  let sitter = { T.Play.seat = "op"; name = "Kiri"; operator = true;
                 abilities = List.map (fun id -> id, 18) [ "str"; "dex"; "con"; "int"; "wis"; "cha" ] } in
  write flow "the open" (T.Flow.opens flow {
      asked_as = "first"; words = From name; follows = Trpg_campaigns_laws.Design; language = "en"; theme = "classic";
      party = [ sitter ]; pictures = true } ~seed:7 ~at:2.0);
  (* What a write that was cut short leaves. *)
  Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600
    (Filename.concat folder "trpg-table/campaigns/1/log.jsonl") (fun channel ->
        Out_channel.output_string channel {|{"events":[{"kind":|});
  let shown = ok "the table" (T.Flow.shown (played_on folder 3.0)) in
  (match shown.current.state with
   | Trpg_campaigns_laws.Over (1, Trpg_campaigns_laws.GoalMet) -> ()
   | Trpg_campaigns_laws.Over _ | Trpg_campaigns_laws.Playing _ | Trpg_campaigns_laws.Empty ->
     Alcotest.fail "the goal is met and the campaign over");
  Alcotest.(check bool) "the next one waits for a proposal" true (T.Flow.designs_next shown);
  let kinds = String.split_on_char '\n' (log folder) |> List.filter (fun line -> line <> "")
              |> List.concat_map (fun line ->
                  List.map (fun event -> text (get "kind" event)) (items (get "events" (Json.from_string line)))) in
  let times kind = kind, List.length (List.filter (String.equal kind) kinds) in
  Alcotest.(check (list (pair string int))) "what the log holds"
    [ "design_applied", 1; "scene_narrated", 2; "operator_answered", 2; "declared", 2; "round_closed", 2;
      "epilogue", 1; "ended", 1; "picture_drawn", 3 ]
    (List.map times [ "design_applied"; "scene_narrated"; "operator_answered"; "declared"; "round_closed"; "epilogue";
                      "ended"; "picture_drawn" ])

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

let () = Alcotest.run "trpg_table_play" [
    "a campaign", [
      Alcotest.test_case "from a proposal to its end" `Quick (fun () -> with_folder from_a_proposal_to_the_end) ];
    "play", [ Alcotest.test_case "a round, and the same round again" `Quick the_same_dice ];
    "rulesets", [ Alcotest.test_case "one that no scene could be told in" `Quick two_abilities ];
    "answers", [
      Alcotest.test_case "a scene that offers a choice twice" `Quick (fun () -> with_folder twice);
      Alcotest.test_case "a scene that no reply could show" `Quick (fun () -> with_folder without_room);
      Alcotest.test_case "a picture that could not be refused" `Quick (fun () -> with_folder without_room_for_a_refusal);
      Alcotest.test_case "a picture that failed in many words" `Quick (fun () -> with_folder a_long_failure);
      Alcotest.test_case "a decision about nothing" `Quick (fun () -> with_folder a_decision_about_nothing);
    ];
  ]

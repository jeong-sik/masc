module State = Trpg_state
module Event = Trpg_event
module Turns = Trpg_turn_laws
module Answers = Trpg_answer_laws
module Write = Trpg_write

open Result.Syntax

type events = Event.t list

let digest parts = Digestif.SHA256.(to_hex (digest_string (String.concat "\n" parts)))
let reason_of result = Result.map_error (fun (`Log_error why) -> why) result

(* -- Opening. -- *)

type sitter = { seat : string; name : string; operator : bool; abilities : (string * int) list option }

type call = {
  asked_as : string;
  premise : string;
  goal : string;
  ruleset : Trpg_ruleset.t;
  follows : Trpg_ending.next;
  language : string;
  theme : string;
  party : sitter list;
  pictures : bool;
}

let sits_down ruleset ~seed (sitter : sitter) =
  let abilities = match sitter.abilities with
    | Some abilities -> abilities
    | None -> Trpg_dice.dealt ruleset ~seed sitter.seat in
  State.character ruleset ~seat:sitter.seat ~name:(Addon_records.Json.stripped sitter.name) ~operator:sitter.operator
    abilities

let opens host ~number ~seed (call : call) ~at =
  let number = string_of_int number in
  let* party = Masc_result_list.map (sits_down call.ruleset ~seed) call.party in
  let party = List.map (fun (one : State.character) ->
      { Event.seat = one.seat; name = one.name; operator = one.operator; abilities = one.scores.named; hp = one.hp;
        items = one.items }) party in
  let opened = {
    Event.campaign_id = "c-" ^ String.sub (digest [ number; call.asked_as ]) 0 16;
    premise = Addon_records.Json.stripped call.premise; goal = Addon_records.Json.stripped call.goal; follows = call.follows;
    language = call.language; seed;
    ruleset = call.ruleset; theme = call.theme; party; at } in
  let* _ = State.opening opened in
  let first = Event.Campaign_opened opened :: (if call.pictures then [ Event.Pictures_chosen ] else []) in
  let* table = reason_of (State.advance None first) in
  let* asks = Write.events host table ~at ~otherwise:Answers.The_request_does_not_fit [] [ Turns.Asks_next ] in
  Ok (first @ asks)

(* -- Playing. -- *)

let round_read (table : State.t) round = Option.value round ~default:table.turns.round
let says text = not (Addon_records.Json.is_blank text)

let choice_of (table : State.t) place =
  match Option.map (fun (scene : Event.scene) -> List.filteri (fun at _ -> Int.equal at (place - 1)) scene.choices)
          (State.scene table) with
  | Some [ choice ] -> Ok choice
  | Some ([] | _ :: _ :: _) | None -> Error (State.refusal table Turns.No_such_choice)

(* What the seat does this round. It rolls for a choice of the scene that is
   played, and without one it holds back. *)
let acts (table : State.t) seat ~choice ~intent ~at =
  let* taken = match choice, State.member table seat with
    | None, (Some _ | None) -> Ok Event.Held_back
    | Some _, None -> Error (State.refusal table Turns.Not_at_the_table)
    | Some choice, Some member ->
      let* chosen = choice_of table choice in
      let* roll = Trpg_dice.rolled table member chosen in
      Ok (Event.Chose { choice; roll }) in
  Ok [ Event.Declared { in_round = table.turns.round; seat; intent = Addon_records.Json.stripped intent; taken; at } ]

let closes host (table : State.t) ?round ~at () =
  Write.answer host table ~at [] (Turns.closing String.equal table.turns (round_read table round))

let sits host (table : State.t) (sitter : sitter) ~at =
  let special = [
    Turns.Sits_down, (fun table ->
        let opened = table.State.opened in
        let* member = sits_down opened.ruleset ~seed:opened.seed { sitter with operator = true } in
        Ok [ Event.Seat_joined { from_round = table.turns.round; seat = member.seat; name = member.name;
                                 abilities = member.scores.named; at } ]) ] in
  Write.answer host table ~at special
    (Turns.sitting String.equal table.turns sitter.seat (says sitter.seat && says sitter.name))

let follows (table : State.t) next ~at =
  match table.ended with
  | Some ending when Trpg_campaigns_laws.broken ending ->
    Error (Printf.sprintf "the campaign ended as %s, and none follows it by itself: open the next one"
             (Trpg_ending.said ending))
  | Some _ | None ->
    if table.follows = next && not table.next.waits then
      Error (Printf.sprintf "%s already follows the campaign" (Trpg_ending.next_name next))
    else Ok [ Event.Follows_set { follows = next; at } ]

let stops host (table : State.t) ~at =
  Write.answer host table ~at ~otherwise:Answers.The_operator_stops [] (Turns.ending table.turns)

(* -- What the host brings. -- *)

type answer = { what : Answers.answered; came : events; instead : string -> events option }
type error = [ `Invalid_result of string | `Not_now of string ]

let not_now result = Result.map_error (fun why -> `Not_now why) result
let did_not_come ~status ~words = "the host answered " ^ Trpg_answer.said ~status ~words

let refuses_story host (table : State.t) ~at ~again reason =
  match State.pending table with
  | None -> Error (State.refusal table Turns.Nothing_is_asked)
  | Some pending ->
    let special = [ Turns.Refuses_the_telling, (fun _ ->
        Ok [ Event.Narration_refused { request_id = pending.request_id; round = pending.round; reason; at } ]) ] in
    Write.answer host table ~at special (Turns.telling_failed table.turns again)

let tells host (table : State.t) (written : Trpg_narrate.written) ~at =
  let told line event = [ line, (fun table -> Write.with_picture host table ~at (event (table.State.turns.round + 1))) ] in
  let special = match written with
    | Trpg_narrate.Scene { narration; situation; choices } ->
      told Turns.Tells_the_scene (fun round -> Event.Scene_narrated { round; narration; situation; choices; at })
    | Trpg_narrate.Epilogue { narration; epilogue } ->
      told Turns.Tells_the_end (fun of_round -> Event.Epilogue { of_round; narration; epilogue; at }) in
  Write.answer host table ~at special (Turns.telling_told table.turns)

(* The model reads why its answer was refused, so the first answer to a scene
   that cannot be read is asked for once more. The operator decides about the
   next one, and about a story that no model answered or no reply can hold. *)
let story host (table : State.t) result ~at =
  let refuses ~unfit = refuses_story host table ~at ~again:(unfit && Int.equal table.refusals 0) in
  let* came = not_now (match result with
    | Trpg_answer.Did_not_come { status; words; unfit } -> refuses ~unfit (did_not_come ~status ~words)
    | Trpg_answer.Came output ->
      (match Trpg_narrate.written table output with
       | Ok written -> tells host table written ~at
       | Error reason -> refuses ~unfit:true reason)) in
  Ok { what = Answers.A_story; came; instead = (fun why -> Result.to_option (refuses ~unfit:false why)) }

let status_only ~status ~words : Event.responder =
  ("status", `String status) :: if String.equal words "" then [] else [ "words", `String words ]

let decision host (table : State.t) result ~at =
  let* asked = Option.to_result (State.decision table) ~none:(`Not_now (State.refusal table Turns.Nothing_is_asked)) in
  let ask_id = asked.State.ask_id in
  let* answers, event =
    match result with
    | Trpg_answer.Did_not_come { status; words; unfit = _ } ->
      Ok (Answers.Never_came,
          Event.Decision_answered { ask_id; retry = false; responder = status_only ~status ~words; at })
    | Trpg_answer.Came { Trpg_answer.responses; responder; at } ->
      let answered retry = Event.Decision_answered { ask_id; retry; responder; at } in
      (match responses with
       | [ Trpg_answer.Chose [ choice ] ] when String.equal choice Trpg_ask.retry -> Ok (Answers.Goes_on, answered true)
       | [ Trpg_answer.Chose [ choice ] ] when String.equal choice Trpg_ask.stop -> Ok (Answers.Stops, answered false)
       | [ Trpg_answer.Skipped ] -> Ok (Answers.Stops, answered false)
       | [ Trpg_answer.Wrote words ] ->
         Ok (Answers.Goes_on, Event.Decision_written { ask_id; words; responder; at })
       | [] | [ Trpg_answer.Chose _ ] | _ :: _ :: _ ->
         Error (`Invalid_result (Printf.sprintf "the decision is answered with %s or %s" Trpg_ask.retry Trpg_ask.stop))) in
  let again = match answers with Answers.Goes_on -> true | Answers.Stops | Answers.Never_came -> false in
  let what = Answers.A_decision answers in
  let* came = not_now (Write.answer host table ~at ~otherwise:(Answers.ends_as what)
                         [ Turns.Answers_the_decision, (fun _ -> Ok [ event ]) ] (Turns.deciding table.turns again)) in
  Ok { what; came; instead = (fun _ -> None) }

let skipped = "holds back and does nothing this round"
let unkeepable = "unkeepable"

type operator_does = { intent : string; choice : int option; responder : Event.responder; answered_at : float }

let holds_back ~status ~words ~at =
  { intent = Printf.sprintf "%s (%s)" skipped (Trpg_answer.said ~status ~words); choice = None;
    responder = [ "status", `String status ]; answered_at = at }

(* The number of a choice, as the question lists it. *)
let picked (table : State.t) = function
  | Trpg_answer.Chose [ id ] ->
    List.find_opt (fun place -> String.equal id (string_of_int place)) (List.init table.turns.choices succ)
  | Trpg_answer.Chose ([] | _ :: _ :: _) | Trpg_answer.Wrote _ | Trpg_answer.Skipped -> None

let operator_does (table : State.t) (answered : Trpg_answer.answered) =
  let does intent choice = { intent; choice; responder = answered.responder; answered_at = answered.at } in
  match answered.responses with
  | [ words; choice ] ->
    let said = match words with
      | Trpg_answer.Wrote said when says said -> Some said
      | Trpg_answer.Wrote _ | Trpg_answer.Chose _ | Trpg_answer.Skipped -> None in
    Ok (match Turns.operator_takes table.turns (Option.is_some said) (picked table choice), said with
      | Turns.Takes_choice choice, Some said -> does said (Some choice)
      | Turns.Takes_choice _, None | Turns.Holds_back (false, false), (Some _ | None) -> does skipped None
      | Turns.Holds_back (true, _), (Some _ | None) ->
        does (skipped ^ ": the answer named no choice of the scene") None
      | Turns.Holds_back (false, true), (Some _ | None) ->
        does (skipped ^ ": the answer named a choice but not what to do") None)
  | [] | [ _ ] | _ :: _ :: _ :: _ -> Error (`Invalid_result "the operator's seat answers two questions")

let declares_for_the_operator host (table : State.t) does ~at =
  match State.question table, Turns.operator_declaring String.equal table.turns with
  | Some asked, Some (seat, lines) ->
    let special = [
      Turns.Answers_the_question, (fun _ ->
          Ok [ Event.Operator_answered { ask_id = asked.ask_id; skipped = Option.is_none does.choice;
                                         responder = does.responder; at = does.answered_at } ]);
      Turns.Declares, (fun table ->
          acts table seat ~choice:does.choice ~intent:does.intent ~at:does.answered_at) ] in
    Write.events host table ~at ~otherwise:Answers.An_answer_does_not_fit special lines
  | None, (Some _ | None) | Some _, None -> Error (State.refusal table Turns.Nothing_is_asked)

let declaration host table result ~at =
  let* does = match result with
    | Trpg_answer.Did_not_come { status; words; unfit = _ } -> Ok (holds_back ~status ~words ~at)
    | Trpg_answer.Came answered -> operator_does table answered in
  let* came = not_now (declares_for_the_operator host table does ~at) in
  let instead why =
    Result.to_option (declares_for_the_operator host table (holds_back ~status:unkeepable ~words:why ~at) ~at) in
  Ok { what = Answers.A_declaration; came; instead }

let seat host (table : State.t) who result ~at =
  let declares (choice, intent) =
    match Turns.declaring String.equal table.turns who with
    | None -> Error (State.refusal table Turns.Nothing_is_asked)
    | Some lines ->
      Write.events host table ~at ~otherwise:Answers.An_answer_does_not_fit
        [ Turns.Declares, (fun table -> acts table who ~choice ~intent ~at) ] lines in
  let nothing why = None, skipped ^ ": " ^ why in
  let does = match result with
    | Trpg_answer.Did_not_come { status; words; unfit = _ } -> nothing (did_not_come ~status ~words)
    | Trpg_answer.Came output ->
      (match Trpg_seats.written output with
       | Error why -> nothing why
       | Ok { choice; how } ->
         match Turns.chosen table.turns (Some choice) with
         | Some choice -> Some choice, how
         | None -> nothing (State.refusal table Turns.No_such_choice)) in
  let* came = not_now (declares does) in
  Ok { what = Answers.A_declaration; came; instead = (fun why -> Result.to_option (declares (nothing (unkeepable ^ ": " ^ why)))) }

(* -- The next campaign. -- *)

let no_next request_id reason ~at = [ Event.Next_refused { request_id; reason; at } ]
let unkept_story request_id ~at = no_next request_id "the answer for the next campaign could not be kept" ~at

(* The same people sit down again, with every hit point and nothing in their
   bags. Scores that the rules do not take are dealt anew. *)
let again ruleset (member : State.character) =
  let named = member.scores.named in
  { seat = member.seat; name = member.name; operator = member.operator;
    abilities = if Result.is_ok (Trpg_ruleset.scores ruleset named) then Some named else None }

let next host ~number (table : State.t) request_id result ~at =
  let opened = table.opened in
  let follows output =
    let* written = Trpg_next.written output in
    opens host ~number ~seed:(Trpg_dice.next_seed ~seed:opened.seed request_id) ~at {
      asked_as = request_id; premise = written.premise; goal = written.goal; ruleset = written.ruleset;
      follows = table.follows; language = opened.language; theme = opened.theme;
      party = List.map (again written.ruleset) table.party; pictures = table.draws } in
  let made = match result with
    | Trpg_answer.Did_not_come { status; words; unfit } -> Error (unfit, did_not_come ~status ~words)
    | Trpg_answer.Came output -> Result.map_error (fun why -> true, why) (follows output) in
  (* As with a scene: the first answer that opens nothing is asked for once
     more, by saying again what follows. Then the table waits. *)
  let came = match made with
    | Ok events -> events
    | Error (unfit, why) ->
      let again = unfit && Option.is_none table.next.untold in
      no_next request_id why ~at @ if again then [ Event.Follows_set { follows = table.follows; at } ] else [] in
  { what = Answers.A_next_story; came; instead = (fun _ -> Some (unkept_story request_id ~at)) }

(* -- The pictures. -- *)

let picture_named (asked : State.drawing Trpg_scene_laws.asked) =
  { Event.request_id = asked.by_name.request_id; of_round = asked.of_round }

let no_picture asked reason ~at = [ Event.Picture_refused { picture = picture_named asked; reason; at } ]

let unkept_picture asked ~at = no_picture asked "the answer for this picture could not be kept" ~at

let picture asked result ~at =
  let came = match result with
    | Trpg_answer.Did_not_come { status; words; unfit = _ } -> no_picture asked (did_not_come ~status ~words) ~at
    | Trpg_answer.Came output ->
      (match Trpg_picture.of_json output "the picture" with
       | Ok shapes -> [ Event.Picture_drawn { picture = picture_named asked; shapes; at } ]
       | Error (`Log_error why) -> no_picture asked why ~at) in
  { what = Answers.A_picture; came; instead = (fun _ -> Some (unkept_picture asked ~at)) }

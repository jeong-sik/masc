module Answers = Trpg_answer_laws
module Rules = Trpg_campaigns_laws
module Campaigns = Trpg_campaigns
module State = Trpg_state
module Event = Trpg_event
module Tally = Trpg_tally
module Play = Trpg_play

open Result.Syntax

type shown = { current : Campaigns.current; tallies : Tally.t list }

let table_of shown = shown.current.Campaigns.table

type too_long = shown -> receipt:Event.t list -> seconds:float option -> string option

type t = { campaigns : Campaigns.t; host : Trpg_write.host; too_long : too_long }

let create state host too_long = { campaigns = Campaigns.create state; host; too_long }

type error = [
  | `Refused of string
  | `Unfit of string
  | `Invalid_result of string
  | Addon_records.Log.error
]

let not_now : Rules.state -> string = function
  | Empty -> "no campaign is open at this table"
  | Playing number -> Printf.sprintf "campaign %d is being played: one campaign at a time" number
  | Over (number, ending) -> Printf.sprintf "campaign %d ended as %s" number (Trpg_ending.said ending)

let taken result = Result.map_error (function
    | `Not_now state -> `Refused (not_now state)
    | (`Log_error _ | `Io_error _) as error -> error) result

let words result = Result.map_error (fun why -> `Refused why) result

let rec first count = function
  | one :: rest when count > 0 -> one :: first (count - 1) rest
  | [] | _ :: _ -> []

let read flow =
  let* current = Campaigns.current flow.campaigns in
  let* every = Campaigns.tallies flow.campaigns current in
  Ok ({ current; tallies = first Tally.shown every }, every)

type screened = { now : shown; every : Tally.t list; lines : Trpg_log.line list }

let screened flow =
  let* now, every = read flow in
  Ok { now; every; lines = Campaigns.lines flow.campaigns now.current }

let ended_lines flow number = Campaigns.ended_lines flow.campaigns number
let shown flow = Result.map fst (read flow)

let export flow campaign =
  let* current = Campaigns.current flow.campaigns in
  let last = Rules.number current.state in
  match campaign with
  | None -> Ok (if last = 0 then None else Some (Campaigns.log_path flow.campaigns last))
  | Some number when 1 <= number && number <= last -> Ok (Some (Campaigns.log_path flow.campaigns number))
  | Some number -> Error (`Refused (Printf.sprintf "no campaign %d was opened at this table" number))

(* -- Whether a write fits. -- *)

type ready = { events : Event.t list; after : shown }

let after shown events =
  let* current = Campaigns.after shown.current events in
  let number = Rules.number current.state in
  let earlier = List.filter (fun (tally : Tally.t) -> tally.number < number) shown.tallies in
  let now = Option.to_list (Option.map (Tally.of_table number) current.table) in
  Ok { current; tallies = first Tally.shown (now @ earlier) }

let requests flow shown picture =
  let { Trpg_write.narrate; draw = _; declare; next; fits } = flow.host in
  let listed (table : State.t) =
    Answers.listed table.turns.ended (Trpg_narrate.request narrate ~fits table) picture
      (Trpg_seats.requests ~system:declare ~fits table) (Trpg_ask.decision table) (Trpg_ask.declaration table)
      (Trpg_next.request ~system:next ~fits ~tallies:shown.tallies table) in
  Option.fold ~none:(Option.to_list picture) ~some:listed (table_of shown)

let oldest_picture (table : State.t) = List.nth_opt table.pictures.waited_for 0
let own_picture flow table = Option.bind (oldest_picture table) (Trpg_draw.request flow.host.draw table)
let would_not_fit reply = reply ^ " would exceed max_reply_bytes"

let left shown events =
  Result.map_error (function `Not_now state -> not_now state | `Log_error why -> why) (after shown events)

(* The time whose text is the longest: a sign, 17 digits, the point and an
   exponent of three digits. *)
let widest_time = -.Float.min_float

(* The refusal that room is left for: of the oldest picture that is waited for,
   and once there is none, of the story of the next campaign. *)
let refusal (table : State.t) = match oldest_picture table, State.next_request table with
  | Some asked, (Some _ | None) -> Some (Play.unkept_picture asked ~at:widest_time)
  | None, Some request_id -> Some (Play.unkept_story request_id ~at:widest_time)
  | None, None -> None

(* Why the table that is left cannot be shown. Whatever the host brings for a
   picture or for the next campaign, the table without it has to fit too: its
   refusal can then be kept. *)
let rec misfit flow shown ~receipt ~seconds =
  match flow.too_long shown ~receipt ~seconds with
  | Some reply -> Some (would_not_fit reply)
  | None ->
    let table = table_of shown in
    let asks = requests flow shown (Option.bind table (own_picture flow)) in
    if not (List.for_all flow.host.fits asks) then Some (would_not_fit "a host request")
    else match Option.bind table refusal with
      | None -> None
      | Some refused ->
        match left shown refused with
        | Ok without -> misfit flow without ~receipt ~seconds
        | Error why -> Some why

let measure flow shown events =
  match left shown events, Trpg_log.unreadable events with
  | Error why, (Some _ | None) | Ok _, Some why -> Answers.Too_long why
  | Ok after, None ->
    (match misfit flow after ~receipt:events ~seconds:None with
     | Some why -> Answers.Too_long why
     | None -> Answers.Fits after)

let ended_as how = match how with
  | Answers.As_decided how -> Trpg_ending.of_decision how
  | Answers.By_escape how -> Trpg_write.escape how

let end_misfit flow shown how =
  let receipt = [ Event.Ended { ending = ended_as how; at = widest_time } ] in
  match left shown receipt with
  | Error why -> Some why
  | Ok after ->
    Option.map (fun why -> why ^ " once the campaign ends") (misfit flow after ~receipt ~seconds:(Some widest_time))

let decided shown = Option.bind (table_of shown) (fun (table : State.t) -> table.turns.decided)
let ended shown = Option.fold ~none:true ~some:(fun (table : State.t) -> table.turns.ended) (table_of shown)

let ready_to flow shown events =
  match Answers.takes decided ended (measure flow) (end_misfit flow) shown events with
  | Answers.Fits after -> Ok { events; after }
  | Answers.Too_long why -> Error (`Unfit why)

let write ?writes flow ready = taken (Campaigns.write ?writes flow.campaigns ready.events)

(* -- Calls. -- *)

let taking request shown = match Rules.step shown.current.state request, table_of shown with
  | Some _, Some table -> Ok table
  | None, (Some _ | None) | Some _, None -> Error (`Refused (not_now shown.current.state))

let made request flow make =
  let* shown = shown flow in
  let* table = taking request shown in
  let* events = words (make table) in
  ready_to flow shown events

let closes flow ?round ~at () = made Rules.Play flow (fun table -> Play.closes flow.host table ?round ~at ())
let sits flow sitter ~at = made Rules.Play flow (fun table -> Play.sits flow.host table sitter ~at)
let follows flow next ~at = made Rules.Follow flow (fun table -> Play.follows table next ~at)
let stops flow ~at = made Rules.Play flow (fun table -> Play.stops flow.host table ~at)

type opening = {
  asked_as : string;
  premise : string;
  goal : string;
  ruleset : string;
  follows : Trpg_ending.next;
  language : string;
  theme : string;
  party : Play.sitter list;
  pictures : bool;
}

let opens flow (call : opening) ~seed ~at =
  let* shown = shown flow in
  let* () = match Rules.step shown.current.state Rules.Open with
    | Some _ -> Ok ()
    | None -> Error (`Refused (not_now shown.current.state)) in
  let* package = Trpg_package.here in
  let* ruleset = words (Trpg_package.ruleset package call.ruleset) in
  let* events = words (Play.opens flow.host ~number:(Campaigns.opens shown.current) ~seed {
      Play.asked_as = call.asked_as; premise = call.premise; goal = call.goal; ruleset; follows = call.follows;
      language = call.language; theme = call.theme; party = call.party; pictures = call.pictures } ~at) in
  ready_to flow shown events

(* -- The host. -- *)

let open_picture flow = taken (Campaigns.open_picture flow.campaigns)

let listing flow =
  let* shown = shown flow in
  let* waiting = open_picture flow in
  (* The host acts on what it is asked, so what asks has to be on disk. *)
  let* () = Campaigns.confirm flow.campaigns shown.current in
  Ok (requests flow shown
        (Option.bind waiting (fun (one : Campaigns.waiting) -> Trpg_draw.request flow.host.draw one.table one.asked)))

let id_of request = match request with
  | `Assoc fields -> List.assoc_opt "request_id" fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None

let names request request_id = match id_of request with
  | Some (`String id) -> String.equal id request_id
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) | None -> false

let kept flow shown (answer : Play.answer) ~at =
  let end_now how = [ Event.Ended { ending = ended_as how; at } ] in
  match Answers.keep decided ended (measure flow) (end_misfit flow) end_now shown answer.what answer.came
          answer.instead with
  | Answers.Written (events, _) -> taken (Campaigns.write flow.campaigns events)
  | Answers.Not_written why -> Error (`Unfit why)

let drawn flow (waiting : Campaigns.waiting) result ~at =
  let answer = Play.picture waiting.asked result ~at in
  let* shown = shown flow in
  if Int.equal waiting.campaign (Rules.number shown.current.state) then kept flow shown answer ~at
  else
    (* The replies do not show the pictures of an earlier campaign. *)
    let events = match Trpg_log.unreadable answer.came with
      | None -> answer.came
      | Some why -> Play.no_picture waiting.asked why ~at in
    taken (Campaigns.write_picture flow.campaigns waiting.campaign events)

let not_refused result = Result.map_error (function
    | `Not_now why -> `Refused why
    | `Invalid_result _ as error -> error) result

(* What a request of the listing asks for, by its id. *)
type asks =
  | The_picture of Campaigns.waiting
  | The_story
  | The_decision
  | What_the_operator_does
  | What_a_seat_does of string
  | The_next_campaign

let asks_for (table : State.t option) waiting request_id =
  let is id = String.equal id request_id in
  let asked read what = Option.bind table (fun table -> if Option.fold ~none:false ~some:is (read table) then Some what else None) in
  List.find_map Fun.id [
    (match waiting with
     | Some (waiting : Campaigns.waiting) when is waiting.asked.by_name.request_id -> Some (The_picture waiting)
     | Some _ | None -> None);
    asked (fun table -> Option.map (fun (story : State.pending) -> story.request_id) (State.pending table)) The_story;
    asked (fun table -> Option.map (fun (one : State.asked) -> one.ask_id) (State.decision table)) The_decision;
    asked (fun table -> Option.map (fun (one : State.question) -> one.ask_id) (State.question table)) What_the_operator_does;
    Option.map (fun seat -> What_a_seat_does seat) (Option.bind table (fun table -> Trpg_seats.seat_of table request_id));
    asked State.next_request The_next_campaign ]

let deliver flow ~request_id result ~at =
  let* listed = listing flow in
  let* waiting = open_picture flow in
  let* shown = shown flow in
  let answers request make =
    let* table = taking request shown in
    let* answer = make table in
    let* () = kept flow shown answer ~at in
    Ok true in
  let output () = Trpg_answer.output result in
  let asked questions = Trpg_answer.asked ~questions:(questions request_id) result in
  match List.exists (fun request -> names request request_id) listed, asks_for (table_of shown) waiting request_id with
  | false, (Some _ | None) | true, None -> Ok false
  | true, Some asks ->
    match asks with
    | The_picture waiting ->
      let* output = output () in
      let* () = drawn flow waiting output ~at in
      Ok true
    | The_story ->
      answers Rules.Play (fun table ->
          let* output = output () in
          not_refused (Play.story flow.host table output ~at))
    | The_decision ->
      answers Rules.Play (fun table ->
          let* answered = asked Trpg_ask.decision_questions in
          not_refused (Play.decision flow.host table answered ~at))
    | What_the_operator_does ->
      answers Rules.Play (fun table ->
          let* answered = asked Trpg_ask.declaration_questions in
          not_refused (Play.declaration flow.host table answered ~at))
    | What_a_seat_does seat ->
      answers Rules.Play (fun table ->
          let* output = output () in
          not_refused (Play.seat flow.host table seat output ~at))
    | The_next_campaign ->
      answers Rules.Follow (fun table ->
          let* output = output () in
          Ok (Play.next flow.host ~number:(Campaigns.opens shown.current) table request_id output ~at))

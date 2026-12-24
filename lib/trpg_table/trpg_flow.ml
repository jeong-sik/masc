module Answers = Trpg_answer_laws
module Rules = Trpg_campaigns_laws
module Campaigns = Trpg_campaigns
module Design = Trpg_design
module State = Trpg_state
module Event = Trpg_event
module Tally = Trpg_tally
module Play = Trpg_play

let ( let* ) = Result.bind

type shown = { current : Campaigns.current; tallies : Tally.t list; designs : (Design.t, string) result }

let table_of shown = shown.current.Campaigns.table

let opens_next shown = match table_of shown with
  | Some table -> Rules.state_opens_next table.follows shown.current.state
  | None -> false

let designs_next shown = match table_of shown, shown.current.state with
  | Some table, Rules.Over (_, ending) -> Rules.designs_next table.follows ending
  | Some _, (Rules.Empty | Rules.Playing _) | None, (Rules.Empty | Rules.Playing _ | Rules.Over _) -> false

type too_long = shown -> receipt:Event.t list -> seconds:float option -> string option

type t = { campaigns : Campaigns.t; designs : Design.Log.t; host : Trpg_write.host; too_long : too_long }

let create state host too_long =
  { campaigns = Campaigns.create state; designs = Design.Log.create state; host; too_long }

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
  let designs = Result.map_error Addon_records.Errors.message (Design.Log.read flow.designs) in
  Ok ({ current; tallies = first Tally.shown every; designs }, every)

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

type line = Plays | Designs of Design.line
type ready = { events : Event.t list; after : shown; writes : line }

let after shown events =
  let* current = Campaigns.after shown.current events in
  let number = Rules.number current.state in
  let earlier = List.filter (fun (tally : Tally.t) -> tally.number < number) shown.tallies in
  let now = Option.to_list (Option.map (Tally.of_table number) current.table) in
  Ok { shown with current; tallies = first Tally.shown (now @ earlier) }

let requests flow table picture =
  let listed (table : State.t) =
    let story = Trpg_narrate.request flow.host.narrate ~fits:flow.host.fits table in
    Answers.listed table.turns.ended story picture (Trpg_ask.decision table) (Trpg_ask.declaration table) in
  Option.fold ~none:(Option.to_list picture) ~some:listed table

let oldest_picture (table : State.t) = List.nth_opt table.pictures.waited_for 0
let own_picture flow table = Option.bind (oldest_picture table) (Trpg_draw.request flow.host.draw table)
let would_not_fit reply = reply ^ " would exceed max_reply_bytes"

let left shown events =
  Result.map_error (function `Not_now state -> not_now state | `Log_error why -> why) (after shown events)

(* The time whose text is the longest: a sign, 17 digits, the point and an
   exponent of three digits. *)
let widest_time = -.Float.min_float

(* Why the table that is left cannot be shown. While a picture is waited for,
   the table without it has to fit too: whatever the host brings for it, its
   refusal can then be kept. *)
let rec misfit flow shown ~receipt ~seconds =
  match flow.too_long shown ~receipt ~seconds with
  | Some reply -> Some (would_not_fit reply)
  | None ->
    let table = table_of shown in
    let asks = requests flow table (Option.bind table (own_picture flow)) in
    if not (List.for_all flow.host.fits asks) then Some (would_not_fit "a host request")
    else match Option.bind table oldest_picture with
      | None -> None
      | Some asked ->
        match left shown (Play.unkept_picture asked ~at:widest_time) with
        | Ok without -> misfit flow without ~receipt ~seconds
        | Error why -> Some why

let measure flow shown (events, writes) =
  let next = match writes with
    | Plays -> left shown events
    | Designs line ->
      Result.map (fun designs -> { shown with designs = Ok designs })
        (Result.bind shown.designs (fun designs ->
             Result.map_error (fun (`Log_error why) -> why) (Design.step designs line))) in
  let unreadable = match writes with Plays -> Trpg_log.unreadable events | Designs _ -> None in
  match next, unreadable with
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

let ready_to flow shown events writes =
  match Answers.takes decided ended (measure flow) (end_misfit flow) shown (events, writes) with
  | Answers.Fits after -> Ok { events; after; writes }
  | Answers.Too_long why -> Error (`Unfit why)

let write ?writes flow ready =
  match ready.writes with
  | Plays -> taken (Campaigns.write ?writes flow.campaigns ready.events)
  | Designs line ->
    (* Its number is that of the campaign after the last one, so the last
       campaign has to be on disk first. *)
    let* () = Campaigns.confirm ?writes flow.campaigns ready.after.current in
    Design.Log.append ?writes flow.designs line

(* -- Calls. -- *)

let playing shown = match Rules.step shown.current.state Rules.Play, table_of shown with
  | Some _, Some table -> Ok table
  | None, (Some _ | None) | Some _, None -> Error (`Refused (not_now shown.current.state))

let plays flow make =
  let* shown = shown flow in
  let* table = playing shown in
  let* events = words (make table) in
  ready_to flow shown events Plays

let declares flow ~seat ?round ~choice ~intent ~at () =
  plays flow (fun table -> Play.declares flow.host table ~seat ?round ~choice ~intent ~at ())

let closes flow ?round ~at () = plays flow (fun table -> Play.closes flow.host table ?round ~at ())
let sits flow sitter ~at = plays flow (fun table -> Play.sits flow.host table sitter ~at)
let follows flow next ~at = plays flow (fun table -> Play.follows table next ~at)
let stops flow ~at = plays flow (fun table -> Play.stops flow.host table ~at)

type opening = {
  asked_as : string;
  words : words;
  follows : Trpg_ending.next;
  language : string;
  theme : string;
  party : Play.sitter list;
  pictures : bool;
}

and words =
  | Said of { premise : string; goal : string; ruleset : string }
  | From of Design.name

let opens flow (call : opening) ~seed ~at =
  let* shown = shown flow in
  let* () = match Rules.step shown.current.state Rules.Open with
    | Some _ -> Ok ()
    | None -> Error (`Refused (not_now shown.current.state)) in
  let number = Campaigns.opens shown.current in
  let* package = Trpg_package.here in
  let* premise, goal, ruleset, design = match call.words with
    | Said { premise; goal; ruleset } ->
      (match Trpg_ruleset.find package.rulesets ruleset with
       | Some ruleset -> Ok (premise, goal, ruleset, None)
       | None ->
         let known = List.map (fun (one : Trpg_ruleset.t) -> one.called) package.rulesets.all in
         Error (`Refused (Printf.sprintf "the ruleset is one of %s, not %s" (String.concat ", " known) ruleset)))
    | From name ->
      let* designs = Result.map_error (fun why -> `Refused why) shown.designs in
      let* proposed, ruleset = words (Design.opens_from designs ~opening:number name) in
      (* The campaign names the proposal, which has to be on disk first. *)
      let* () = Design.Log.confirm flow.designs in
      Ok (proposed.premise, proposed.goal, ruleset, Some name) in
  let* events = words (Play.opens flow.host ~number ~seed {
      Play.asked_as = call.asked_as; premise; goal; ruleset; design; follows = call.follows; language = call.language;
      theme = call.theme; party = call.party; pictures = call.pictures } ~at) in
  ready_to flow shown events Plays

let designing flow make =
  let* shown = shown flow in
  let* designs = Result.map_error (fun why -> `Log_error why) shown.designs in
  let* line = words (make designs (Campaigns.opens shown.current)) in
  ready_to flow shown [] (Designs line)

let proposes flow ~by ~premise ~goal ~ruleset ~difficulty ~reason ~at =
  let* ready = designing flow (fun designs opening ->
      Result.map (fun proposed -> Design.Proposed proposed)
        (Design.propose designs ~opening ~by ~at ~premise ~goal ~ruleset ~difficulty ~reason)) in
  match ready.writes with
  | Designs (Design.Proposed proposed) -> Ok (ready, proposed.proposal)
  | Designs (Design.Noted _) | Plays -> Error (`Log_error "a proposal was written as something else")

let notes flow ~by ~on note ~at =
  designing flow (fun designs opening ->
      Result.map (fun noted -> Design.Noted noted) (Design.note designs ~opening ~by ~at ~on note))

(* -- The host. -- *)

let open_picture flow = taken (Campaigns.open_picture flow.campaigns)

let listing flow =
  let* current = Campaigns.current flow.campaigns in
  let* waiting = open_picture flow in
  (* The host acts on what it is asked, so what asks has to be on disk. *)
  let* () = Campaigns.confirm flow.campaigns current in
  Ok (requests flow current.table
        (Option.bind waiting (fun (one : Campaigns.waiting) -> Trpg_draw.request flow.host.draw one.table one.asked)))

let id_of request = match request with
  | `Assoc fields -> List.assoc_opt "request_id" fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None

let names request request_id = match id_of request with
  | Some (`String id) -> String.equal id request_id
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) | None -> false

let kept flow shown (answer : Play.answer) ~at =
  let written events = events, Plays in
  let end_now how = written [ Event.Ended { ending = ended_as how; at } ] in
  match Answers.keep decided ended (measure flow) (end_misfit flow) end_now shown answer.what (written answer.came)
          (fun why -> Option.map written (answer.instead why)) with
  | Answers.Written ((events, _), _) -> taken (Campaigns.write flow.campaigns events)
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

let deliver flow ~request_id result ~at =
  let* listed = listing flow in
  if not (List.exists (fun request -> names request request_id) listed) then Ok false
  else
    let* waiting = open_picture flow in
    match waiting with
    | Some waiting when String.equal waiting.asked.by_name.request_id request_id ->
      let* output = Trpg_answer.output result in
      let* () = drawn flow waiting output ~at in
      Ok true
    | Some _ | None ->
      let* shown = shown flow in
      let* table = playing shown in
      let is id = String.equal id request_id in
      let asked questions = Trpg_answer.asked ~questions:(questions request_id) result in
      let* answer = match State.pending table, State.decision table with
        | Some pending, (Some _ | None) when is pending.request_id ->
          let* output = Trpg_answer.output result in
          not_refused (Play.story flow.host table output ~at)
        | (Some _ | None), Some decision when is decision.ask_id ->
          let* answered = asked Trpg_ask.decision_questions in
          not_refused (Play.decision flow.host table answered ~at)
        | (Some _ | None), (Some _ | None) ->
          let* answered = asked Trpg_ask.declaration_questions in
          not_refused (Play.declaration flow.host table answered ~at) in
      let* () = kept flow shown answer ~at in
      Ok true

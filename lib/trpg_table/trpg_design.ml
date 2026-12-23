open Trpg_json
module Scenes = Trpg_scene_laws
module Ruleset = Trpg_ruleset

let ( let* ) = Result.bind

type name = Scenes.proposal

type proposed = {
  proposal : name;
  by : string;
  at : float;
  premise : string;
  goal : string;
  ruleset : string;
  difficulty : Ruleset.difficulty;
  reason : string;
}

type noted = { on : name; by : string; at : float; note : string }
type line = Proposed of proposed | Noted of noted

let line_to_json : line -> Yojson.Safe.t = function
  | Proposed { proposal; by; at; premise; goal; ruleset; difficulty; reason } ->
    `Assoc [ "kind", `String "design_proposed"; "campaign", `Int proposal.for_campaign; "order", `Int proposal.place;
             "by", `String by; "at", `Float at; "premise", `String premise; "goal", `String goal;
             "ruleset", `String ruleset; "difficulty", Ruleset.difficulty_to_json difficulty; "reason", `String reason ]
  | Noted { on; by; at; note } ->
    `Assoc [ "kind", `String "design_noted"; "proposal", `String (Trpg_event.proposal_text on); "by", `String by;
             "at", `Float at; "note", `String note ]

type kind = A_proposal | A_note

let line_of_json value =
  let* fields = obj value "design" in
  let kind = Option.value (List.assoc_opt "kind" fields) ~default:`Null in
  let* kind = named [ "design_proposed", A_proposal; "design_noted", A_note ] kind "kind" in
  match kind with
  | A_proposal ->
    let* get = exact value [ "kind"; "campaign"; "order"; "by"; "at"; "premise"; "goal"; "ruleset"; "difficulty";
                             "reason" ] "design_proposed" in
    let* for_campaign = counted (get "campaign") "campaign" in
    let* place = counted (get "order") "order" in
    let* by = text (get "by") "by" in
    let* at = real (get "at") "at" in
    let* premise = text (get "premise") "premise" in
    let* goal = text (get "goal") "goal" in
    let* ruleset = text (get "ruleset") "ruleset" in
    let* difficulty = Ruleset.difficulty_of_json (get "difficulty") "difficulty" in
    let* reason = text (get "reason") "reason" in
    Ok (Proposed { proposal = { for_campaign; place }; by; at; premise; goal; ruleset; difficulty; reason })
  | A_note ->
    let* get = exact value [ "kind"; "proposal"; "by"; "at"; "note" ] "design_noted" in
    let* on = Trpg_event_reader.proposal (get "proposal") "proposal" in
    let* by = text (get "by") "by" in
    let* at = real (get "at") "at" in
    let* note = text (get "note") "note" in
    Ok (Noted { on; by; at; note })

type t = { named : name list; proposals : proposed list; notes : noted list }

let none = { named = []; proposals = []; notes = [] }
let text_of = Trpg_event.proposal_text

let step designs line =
  let move, name = match line with
    | Proposed { proposal; _ } -> Scenes.Proposes proposal, proposal
    | Noted { on; _ } -> Scenes.Notes_on on, on in
  match Scenes.design_read designs.named move, line with
  | Some named, Proposed proposed -> Ok { designs with named; proposals = designs.proposals @ [ proposed ] }
  | Some named, Noted noted -> Ok { designs with named; notes = designs.notes @ [ noted ] }
  | None, Proposed _ ->
    refuse "proposal %s does not follow the proposals for campaign %d" (text_of name) name.for_campaign
  | None, Noted _ -> refuse "a note names proposal %s, which is not the latest for its campaign" (text_of name)

let proposals_for designs campaign =
  List.filter (fun one -> Int.equal one.proposal.for_campaign campaign) designs.proposals

let notes_for designs campaign = List.filter (fun one -> Int.equal one.on.for_campaign campaign) designs.notes

let refusal ~opening name = function
  | Scenes.Never_proposed -> Printf.sprintf "proposal %s is not in the design log" (text_of name)
  | Scenes.For_another_campaign ->
    Printf.sprintf "proposal %s is for campaign %d, and campaign %d opens next" (text_of name) name.for_campaign opening
  | Scenes.Followed_by later ->
    Printf.sprintf "proposal %s followed %s; a note goes to the latest proposal" (text_of later) (text_of name)
  | Scenes.Note_says_nothing -> "note must not be blank"
  | Scenes.Ruleset_is_gone ->
    Printf.sprintf "proposal %s narrows a ruleset that the package no longer holds" (text_of name)
  | Scenes.Outside_the_ruleset ->
    Printf.sprintf "proposal %s reaches past the ruleset that it narrows" (text_of name)

let package () = match Trpg_package.here with Ok package -> Ok package | Error (`Log_error why) -> Error why

let base ruleset =
  let* package = package () in
  Ok (Trpg_ruleset.find package.rulesets ruleset, package)

let blank = Addon_records.Json.is_blank

let said label ~one_line text =
  let text = Addon_records.Json.stripped text in
  if blank text then Error (label ^ " must not be blank")
  else if one_line && not (Trpg_state.on_one_line text) then Error (label ^ " is one line of text")
  else Ok text

let propose designs ~opening ~by ~at ~premise ~goal ~ruleset ~difficulty ~reason =
  let* premise = said "premise" ~one_line:false premise in
  let* goal = said "goal" ~one_line:true goal in
  let* reason = said "reason" ~one_line:true reason in
  let* found, package = base ruleset in
  match found with
  | None ->
    Error (Printf.sprintf "ruleset is one of %s, not %s"
             (String.concat ", " (List.map (fun (one : Ruleset.t) -> one.called) package.rulesets.all)) ruleset)
  | Some base ->
    let* _ = Ruleset.narrow base difficulty in
    Ok { proposal = Scenes.next_proposal designs.named opening; by; at; premise; goal; ruleset; difficulty; reason }

let note designs ~opening ~by ~at ~on text =
  let note = Addon_records.Json.stripped text in
  match Scenes.note_flaw designs.named opening on (not (blank note)) with
  | Some flaw -> Error (refusal ~opening on flaw)
  | None -> Ok { on; by; at; note }

let opens_from designs ~opening name =
  let found = List.find_opt (fun one -> Scenes.same_proposal one.proposal name) designs.proposals in
  let* base, narrowed = match found with
    | None -> Ok (None, None)
    | Some proposed ->
      let* base, _ = base proposed.ruleset in
      Ok (base, Option.map (fun base -> Ruleset.narrow base proposed.difficulty) base) in
  let within = match narrowed with Some (Ok _) -> true | Some (Error _) | None -> false in
  match Scenes.opens_from designs.named opening name (Option.is_some base) within, found, narrowed with
  | Some flaw, _, _ -> Error (refusal ~opening name flaw)
  | None, Some proposed, Some (Ok ruleset) -> Ok (proposed, ruleset)
  | None, (Some _ | None), (Some (Ok _ | Error _) | None) -> Error (refusal ~opening name Scenes.Never_proposed)

module Log = struct
  type designs = t

  module Lines = Addon_records.Log.Make (struct
    type t = line

    let name = function Proposed _ -> "design_proposed" | Noted _ -> "design_noted"
    let to_json = line_to_json
    let of_json = line_of_json
    let equal one other = Yojson.Safe.equal (to_json one) (to_json other)
  end)

  (* The lines that were read last, and what they come to. *)
  type t = { lines : Lines.t; mutable known : line list * designs }

  let create state = { lines = Lines.create_in ~state [ Trpg_log.table_folder; "designs" ]; known = [], none }

  let read log =
    let* lines = Lines.read log.lines in
    let before, designs = log.known in
    if lines == before then Ok designs
    else
      let* designs = List.fold_left (fun designs line -> let* designs = designs in step designs line) (Ok none) lines in
      log.known <- lines, designs;
      Ok designs

  let confirm ?writes log = Lines.confirm ?writes log.lines

  let append ?writes log line =
    let* designs = read log in
    let* _ = step designs line in
    Lines.append ?writes log.lines [ line ]
end

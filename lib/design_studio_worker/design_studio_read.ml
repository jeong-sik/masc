module Account = Design_studio_account
module Address = Design_studio_address
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Kit = Design_studio_kit
module Pins = Design_studio_pins
module Places = Design_studio_places
module Read_draft = Design_studio_read_draft
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds
module Said = Design_studio_said
module Tools = Design_studio_tools
module Welcome = Design_studio_welcome

open Result.Syntax

let wrong why = Error (Reply.Wrong why)
let only lines = Ok (Reply.lines lines)

(* -- Lists. The newest stand first, so that whoever reads on may meet something
   twice and misses nothing. -- *)

let at_once = 20

let listed items ~from ~line ~call =
  let here = List.take at_once (List.drop from items) in
  let next = from + List.length here in
  let more = List.length items - next in
  let+ lines = Masc_result_list.map line here in
  List.map Reply.clipped lines @ (if more > 0 then [ Printf.sprintf "%d older ones: %s" more (call next) ] else [])

(* -- A design. -- *)

let to_the_brief name from = Tools.to_read name ~what:Tools.Brief ~from
let to_the_answers name from = Tools.to_read name ~what:Tools.Answers ~from
let to_the_pins name from = Tools.to_read name ~what:Tools.Pins ~from

let nobody_was_asked name = Printf.sprintf "Nobody was asked about %s yet." name

let asked_of_people name = function
  | [] -> Reply.Lines [ nobody_was_asked name ]
  | rounds ->
    Long { title = Some "What people were asked:"; text = Said.rounds rounds; from = 0; call = to_the_answers name }

let of_design (kit : Kit.t) (design : Designs.t) ~from =
  let* drafts, rounds, pins, readers = Kit.records kit (fun db ->
      let* drafts = Drafts.of_design db design.name in
      let* rounds = Rounds.of_design db design.name in
      let* pins = Pins.of_design db design.name in
      let+ readers = Designs.readers db design.name in
      drafts, rounds, pins, readers) in
  let pins = Places.of_all kit design pins in
  let line (draft : Drafts.t) =
    let note = if String.equal draft.note "" then [] else [ Address.quoted draft.note ] in
    let about = Kit.address draft :: Account.origin draft @ note in
    Ok (Printf.sprintf "  %s: %s" (String.concat ", " about) (Account.state kit design draft)) in
  let+ lines = listed drafts ~from ~line ~call:(fun next -> Tools.to_read design.name ~from:next) in
  let title = Printf.sprintf "%s, a design of %s, in %s, at %s%s" design.name design.owner design.lang
      (String.concat ", " design.frames)
      (match readers with [] -> "" | _ :: _ -> ", open to " ^ Reply.some readers) in
  { Reply.parts = [
        Reply.Lines [ title ];
        Long { title = Some "What was asked for:"; text = design.brief; from = 0; call = to_the_brief design.name };
        asked_of_people design.name rounds ]
        @ Said.left_there "the pictures" pins ~call:(to_the_pins design.name)
        @ [ Reply.Lines ("Its drafts:" :: lines) ];
    pictures = [] }

let pins kit (design : Designs.t) ~from =
  let* pins = Kit.records kit (fun db -> Pins.of_design db design.name) in
  match pins with
  | [] -> only [ Printf.sprintf "Nobody left words at a place of a picture of %s." design.name ]
  | _ :: _ ->
    let title = Printf.sprintf "What people said at places of the pictures of %s, %s" design.name Said.where_words_lie in
    Reply.one_text title (Said.pins (Places.of_all kit design pins)) ~from ~call:(to_the_pins design.name)

(* The operator lets Keepers in to the drafts. What people were asked, and what
   they said, is open to everybody, as it is at the host. *)
let answers kit (design : Designs.t) ~from =
  let* rounds = Kit.records kit (fun db -> Rounds.of_design db design.name) in
  match rounds with
  | [] -> only [ nobody_was_asked design.name ]
  | _ :: _ ->
    Reply.one_text ("What people were asked about " ^ design.name) (Said.rounds rounds) ~from
      ~call:(to_the_answers design.name)

(* So is each choice, in whichever design. *)
let choices kit ~from =
  let* chosen = Kit.records kit (Rounds.newest_taken ~most:max_int) in
  match chosen with
  | [] -> only [ "Nobody has chosen a draft yet." ]
  | _ :: _ ->
    Reply.one_text "What people chose" (Said.choices chosen) ~from
      ~call:(fun from -> Tools.to_read_on ~what:Tools.Answers ~from ())

let from_outside kit (design : Designs.t) =
  let+ answer = answers kit design ~from:0 in
  let door = Printf.sprintf "%s is a design of %s. You were not let in to its drafts." design.name design.owner in
  { answer with Reply.parts = Reply.Lines [ door ] :: answer.parts }

let answer kit ~guide ~keeper { Tools.subject; what; from } = match subject, what with
  | None, None -> Welcome.answer kit ~guide ~keeper ~from
  | None, Some Answers -> choices kit ~from
  | None, Some ((Brief | Pins | Page | Foundation_text | Parts | Report | Outline) as what) ->
    wrong (Printf.sprintf "Say of which draft you want the %s, such as slow-bread/4." (Tools.what_text what))
  | Some (Address.Design name), None ->
    let* design, may_enter = Kit.known kit ~keeper name in
    if may_enter then of_design kit design ~from else from_outside kit design
  | Some (Design name), Some Brief ->
    let* design = Kit.entered kit ~keeper name in
    Reply.one_text ("What was asked for in " ^ name) design.brief ~from ~call:(to_the_brief name)
  | Some (Design name), Some Answers ->
    let* design, (_ : bool) = Kit.known kit ~keeper name in
    answers kit design ~from
  | Some (Design name), Some Pins ->
    let* design = Kit.entered kit ~keeper name in
    pins kit design ~from
  | Some (Design name), Some ((Page | Foundation_text | Parts | Report | Outline) as what) ->
    wrong (Printf.sprintf "Say of which draft you want the %s. %s lists them." (Tools.what_text what) (Tools.to_read name))
  | Some (Draft (design, which)), None ->
    let* design, draft = Kit.draft kit ~keeper { design; which } in
    if from = 0 then Read_draft.whole kit ~keeper design draft
    else wrong "from goes on in one text. Name the text with what."
  | Some (Draft (design, which)), Some what ->
    let* seen = Kit.seen kit ~keeper { design; which } in
    Read_draft.text kit seen what ~from
  | Some (Element (design, which, mark)), None ->
    let* seen = Kit.seen kit ~keeper { design; which } in
    Read_draft.element kit seen mark ~from
  | Some (Element _), Some _ -> wrong "An element has one text. Leave what out."

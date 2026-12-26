module Account = Design_studio_account
module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Foundation = Design_studio_foundation
module Judge = Design_studio_judge
module Kit = Design_studio_kit
module Pins = Design_studio_pins
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply
module Report = Design_studio_report
module Rounds = Design_studio_rounds
module Said = Design_studio_said
module Tools = Design_studio_tools
module Words = Design_studio_words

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

let welcome (kit : Kit.t) ~guide ~keeper ~from =
  let* designs = Kit.records kit (Designs.open_to ~keeper) in
  let line (design : Designs.t) =
    let+ newest = Kit.records kit (fun db -> Drafts.newest_of db design.name) in
    let newest = match newest with
      | Some n -> "newest " ^ Address.draft design.name n
      | None -> "no draft yet" in
    Printf.sprintf "  %s, %s: %s" design.name newest (Address.quoted design.brief) in
  let+ lines = listed designs ~from ~line ~call:(fun next -> Tools.to_read_on ~from:next) in
  let yours = match designs with
    | [] -> [ "You have no design yet. design_draw begins one." ]
    | _ :: _ -> "The designs that you may enter:" :: lines in
  Reply.lines ((if from = 0 then [ guide ] else []) @ yours)

(* -- One text. -- *)

let one_text title text ~from ~call =
  let long = { Reply.title = None; text; from; call } in
  match Reply.start_of long with
  | Error why -> wrong (Printf.sprintf "%s: %s." title why)
  | Ok from ->
    let title = if from = 0 then title ^ ":" else Printf.sprintf "%s, from byte %d:" title from in
    Ok { Reply.parts = [ Reply.Long { long with title = Some title; from } ]; pictures = [] }

(* -- A design. -- *)

let state_of (kit : Kit.t) (design : Designs.t) draft =
  match Drawings.state kit.drawings { draft; brief = design.brief } with
  | Drawings.Being_drawn -> "being drawn"
  | Never_drawn -> "not drawn yet"
  | Not_drawn trouble -> "not drawn: " ^ fst (Account.not_drawn (Kit.address draft) trouble)
  | Drawn drawn ->
    let own = List.filter (fun (judged : Judge.judged) -> not judged.bound.house) (Judge.promises drawn) in
    let kept = List.filter (fun (judged : Judge.judged) -> judged.verdict = Judge.Kept) own in
    Printf.sprintf "%d of %d promises kept, %d to fix" (List.length kept) (List.length own) (Judge.faults drawn)

let origin (draft : Drafts.t) =
  let parent = Option.map (fun n -> "from " ^ Address.draft draft.design n) draft.parent in
  let took = List.map (fun (facet, address) ->
      Printf.sprintf "%s of %s" (Foundation.facet_text facet) address) draft.took in
  let wears = Option.map (fun address -> "foundation of " ^ address) draft.wears in
  ("by " ^ draft.who) :: Option.to_list parent @ took @ Option.to_list wears

let noted (draft : Drafts.t) say = if String.equal draft.note "" then [] else [ say draft.note ]

let to_the_brief name from = Tools.to_read name ~what:Tools.Brief ~from
let to_the_answers name from = Tools.to_read name ~what:Tools.Answers ~from
let to_the_pins name from = Tools.to_read name ~what:Tools.Pins ~from

let nobody_was_asked name = Printf.sprintf "Nobody was asked about %s yet." name

let asked_of_people name = function
  | [] -> Reply.Lines [ nobody_was_asked name ]
  | rounds ->
    Long { title = Some "What people were asked:"; text = Said.rounds rounds; from = 0; call = to_the_answers name }

let where_words_lie = "in px from the left and the top of the page"

let left_there whose pins ~call = match pins with
  | [] -> []
  | _ :: _ ->
    let title = Printf.sprintf "What people said at places of %s, %s:" whose where_words_lie in
    [ Reply.Long { title = Some title; text = Said.pins pins; from = 0; call } ]

let of_design (kit : Kit.t) (design : Designs.t) ~from =
  let* drafts, rounds, pins, readers = Kit.records kit (fun db ->
      let* drafts = Drafts.of_design db design.name in
      let* rounds = Rounds.of_design db design.name in
      let* pins = Pins.of_design db design.name in
      let+ readers = Designs.readers db design.name in
      drafts, rounds, pins, readers) in
  let line draft =
    let about = Kit.address draft :: origin draft @ noted draft Address.quoted in
    Ok (Printf.sprintf "  %s: %s" (String.concat ", " about) (state_of kit design draft)) in
  let+ lines = listed drafts ~from ~line ~call:(fun next -> Tools.to_read design.name ~from:next) in
  let title = Printf.sprintf "%s, a design of %s, in %s, at %s%s" design.name design.owner design.lang
      (String.concat ", " design.frames)
      (match readers with [] -> "" | _ :: _ -> ", open to " ^ Reply.some readers) in
  { Reply.parts = [
        Reply.Lines [ title ];
        Long { title = Some "What was asked for:"; text = design.brief; from = 0; call = to_the_brief design.name };
        asked_of_people design.name rounds ]
        @ left_there "the pictures" pins ~call:(to_the_pins design.name)
        @ [ Reply.Lines ("Its drafts:" :: lines) ];
    pictures = [] }

let pins kit (design : Designs.t) ~from =
  let* pins = Kit.records kit (fun db -> Pins.of_design db design.name) in
  match pins with
  | [] -> only [ Printf.sprintf "Nobody left words at a place of a picture of %s." design.name ]
  | _ :: _ ->
    one_text (Printf.sprintf "What people said at places of the pictures of %s, %s" design.name where_words_lie)
      (Said.pins pins) ~from ~call:(to_the_pins design.name)

(* The operator lets Keepers in to the drafts. What people were asked, and what
   they said, is open to everybody, as it is at the host. *)
let answers kit (design : Designs.t) ~from =
  let* rounds = Kit.records kit (fun db -> Rounds.of_design db design.name) in
  match rounds with
  | [] -> only [ nobody_was_asked design.name ]
  | _ :: _ ->
    one_text ("What people were asked about " ^ design.name) (Said.rounds rounds) ~from ~call:(to_the_answers design.name)

let from_outside kit (design : Designs.t) =
  let+ answer = answers kit design ~from:0 in
  let door = Printf.sprintf "%s is a design of %s. You were not let in to its drafts." design.name design.owner in
  { answer with Reply.parts = Reply.Lines [ door ] :: answer.parts }

(* -- A draft. -- *)

let kept (kit : Kit.t) name what =
  Result.map_error (fun why -> Reply.Down (Printf.sprintf "%s %s." what why)) (Bytes.get kit.kept name)

let markup_of kit parts =
  let+ texts = Masc_result_list.map (fun ({ part; markup } : Words.part) ->
      let+ text = kept kit markup ("The part " ^ part) in
      Printf.sprintf "%s\n%s" part text) parts in
  String.concat "\n\n" texts

let outline_of (kit : Kit.t) (drawn : Protocol.drawn) =
  let+ texts = Masc_result_list.map (fun (shown : Protocol.shown) ->
      let+ text = Result.map_error (fun why ->
          Reply.Down (Printf.sprintf "The outline at %s %s." shown.frame why)) (Drawings.file kit.drawings shown.outline) in
      Printf.sprintf "%s\n%s" shown.frame text) drawn.shown in
  String.concat "\n\n" texts

let not_drawn address trouble =
  let why, more = Account.not_drawn address trouble in
  only ((match trouble with
      | Drawings.Goes_on -> Printf.sprintf "%s is kept, and %s." address why
      | Records _ | Flawed _ | Unanswered _ -> Printf.sprintf "%s is not drawn: %s." address why) :: more)

let no_foundation = "It has no foundation: the page decides everything in its own styles."
let no_parts = "It has no parts."

let one_text_of kit design (draft : Drafts.t) what ~from =
  let address = Kit.address draft in
  let* words = Kit.words kit draft in
  let show title text =
    one_text (title ^ " of " ^ address) text ~from ~call:(fun from -> Tools.to_read address ~what ~from) in
  let drawn read =
    let account = Account.of_draft kit design draft ~fetch:false in
    match Account.drawn account with
    | Ok drawn -> read account drawn
    | Error trouble -> not_drawn address trouble in
  match what with
  | Tools.Page -> Result.bind (kept kit words.sheet "The page") (show "The page")
  | Foundation_text ->
    (match words.foundation with
     | Some foundation -> show "The foundation" (Foundation.text foundation)
     | None -> only [ no_foundation ])
  | Parts ->
    (match words.parts with
     | [] -> only [ no_parts ]
     | parts -> Result.bind (markup_of kit parts) (show "The parts"))
  | Report -> drawn (fun account (_ : Protocol.drawn) -> show "The report" (Account.whole account))
  | Outline -> drawn (fun _ drawn -> Result.bind (outline_of kit drawn) (show "The outline"))
  | Brief -> wrong ("A brief belongs to a design: " ^ to_the_brief design.Designs.name 0)
  | Answers -> wrong ("People are asked about a design: " ^ to_the_answers design.Designs.name 0)
  | Pins -> wrong ("The pins are read with the design: " ^ to_the_pins design.Designs.name 0)

(* What is there already. The texts are cut where the answer ends, and each says
   how to read on. *)
let of_draft (kit : Kit.t) (design : Designs.t) (draft : Drafts.t) =
  let address = Kit.address draft in
  let long title what text =
    Reply.Long { title = Some title; text; from = 0; call = (fun from -> Tools.to_read address ~what ~from) } in
  let* words = Kit.words kit draft in
  let* wearing, pins = Kit.records kit (fun db ->
      let* wearing = Drafts.wearing db address in
      let+ pins = Pins.of_design db design.name in
      wearing, List.filter (fun (pin : Pins.t) -> pin.place.draft = draft.n) pins) in
  let* page = kept kit words.sheet "The page" in
  let+ parts = markup_of kit words.parts in
  let report = match Drawings.state kit.drawings { draft; brief = design.brief } with
    | Drawn drawn ->
      let everything = Tools.to_read address ~what:Tools.Report in
      Reply.Long { title = Some (Printf.sprintf "What was measured, all of it with %s:" everything);
                   text = String.concat "\n" (Report.of_drawing Report.Short drawn); from = 0; call = Fun.const everything }
    | Being_drawn -> Lines [ "It is being drawn." ]
    | Never_drawn -> Lines [ "It is not drawn yet: " ^ Tools.to_look [ address ] ]
    | Not_drawn trouble ->
      let why, more = Account.not_drawn address trouble in
      Lines (("It is not drawn: " ^ why ^ ".") :: more) in
  let named title = function
    | [] -> []
    | names -> [ Printf.sprintf "%s: %s" title (Reply.some names) ] in
  let about =
    Printf.sprintf "%s, in %s, at %s" (String.concat ", " (address :: origin draft)) words.lang
      (String.concat ", " draft.frames)
    :: noted draft (fun note -> "Its note: " ^ Address.one_line note)
    @ named "Drafts that wear its foundation" (List.map Kit.address wearing)
    @ named "Its pictures" (List.map (fun (picture : Words.picture) -> picture.called) words.pictures) in
  { Reply.parts = (Reply.Lines about :: left_there "its pictures" pins ~call:(Fun.const (to_the_pins design.name 0))) @ [
        report;
        (match words.foundation with
         | Some foundation -> long "The foundation:" Tools.Foundation_text (Foundation.text foundation)
         | None -> Lines [ no_foundation ]);
        long "The page:" Tools.Page page;
        (match words.parts with
         | [] -> Lines [ no_parts ]
         | _ :: _ -> long "The parts:" Tools.Parts parts) ];
    pictures = [] }

(* -- An element. -- *)

(* Its line in the outline of each frame, when there is a drawing. One of
   several that look alike has no line of its own. *)
let lies (kit : Kit.t) (design : Designs.t) draft mark =
  let begins line = match String.split_on_char ' ' (String.trim line) with
    | first :: _ -> String.equal first mark
    | [] -> false in
  let at (shown : Protocol.shown) = match Drawings.file kit.drawings shown.outline with
    | Error (_ : string) -> []
    | Ok outline ->
      List.map (fun line -> Printf.sprintf "at %s: %s" shown.frame (Reply.clipped (String.trim line)))
        (List.filter begins (String.split_on_char '\n' outline)) in
  match Drawings.state kit.drawings { draft; brief = design.brief } with
  | Drawings.Drawn drawn -> List.concat_map at drawn.shown
  | Being_drawn | Not_drawn _ | Never_drawn -> []

let of_element kit design (draft : Drafts.t) mark ~from =
  let address = Address.element draft.design draft.n mark in
  let* words = Kit.words kit draft in
  let* markup, part = Kit.ask kit (Protocol.element ~sheet:words.sheet ~parts:words.parts mark) in
  let place = match part with Some part -> "the part " ^ part | None -> "the page" in
  let+ answer = one_text (Printf.sprintf "%s, in %s" address place) markup ~from
      ~call:(fun from -> Tools.to_read address ~from) in
  { answer with Reply.parts = Reply.Lines (lies kit design draft mark) :: answer.parts }

let answer kit ~guide ~keeper { Tools.subject; what; from } = match subject, what with
  | None, None -> welcome kit ~guide ~keeper ~from
  | None, Some what ->
    wrong (Printf.sprintf "Say of which draft you want the %s, such as slow-bread/4." (Tools.what_text what))
  | Some (Address.Design name), None ->
    let* design, may_enter = Kit.known kit ~keeper name in
    if may_enter then of_design kit design ~from else from_outside kit design
  | Some (Design name), Some Brief ->
    let* design = Kit.entered kit ~keeper name in
    one_text ("What was asked for in " ^ name) design.brief ~from ~call:(to_the_brief name)
  | Some (Design name), Some Answers ->
    let* design, (_ : bool) = Kit.known kit ~keeper name in
    answers kit design ~from
  | Some (Design name), Some Pins ->
    let* design = Kit.entered kit ~keeper name in
    pins kit design ~from
  | Some (Design name), Some ((Page | Foundation_text | Parts | Report | Outline) as what) ->
    wrong (Printf.sprintf "Say of which draft you want the %s. %s lists them." (Tools.what_text what) (Tools.to_read name))
  | Some (Draft (design, which)), what ->
    let* design, draft = Kit.draft kit ~keeper { design; which } in
    (match what with
     | Some what -> one_text_of kit design draft what ~from
     | None when from = 0 -> of_draft kit design draft
     | None -> wrong "from goes on in one text. Name the text with what.")
  | Some (Element (design, which, mark)), None ->
    let* design, draft = Kit.draft kit ~keeper { design; which } in
    of_element kit design draft mark ~from
  | Some (Element _), Some _ -> wrong "An element has one text. Leave what out."

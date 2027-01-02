module Account = Design_studio_account
module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Found = Design_studio_found
module Foundation = Design_studio_foundation
module Imports = Design_studio_imports
module Kit = Design_studio_kit
module Links = Design_studio_links
module Loss = Design_studio_loss
module Pins = Design_studio_pins
module Places = Design_studio_places
module Protocol = Design_studio_protocol
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Report = Design_studio_report
module Said = Design_studio_said
module Tools = Design_studio_tools
module Words = Design_studio_words

open Result.Syntax

let wrong why = Error (Reply.Wrong why)
let only lines = Ok (Reply.lines lines)

let kept (kit : Kit.t) name what =
  Result.map_error (fun why -> Reply.only_the_operator (Printf.sprintf "%s %s." what why)) (Bytes.get kit.kept name)

let markup_of kit =
  Masc_result_list.map (fun ({ part; markup } : Words.part) ->
      let+ text = kept kit markup ("The part " ^ part) in
      part, text)

let outline_of (kit : Kit.t) (drawn : Protocol.drawn) =
  Masc_result_list.map (fun (shown : Protocol.shown) ->
      let+ text = Result.map_error (fun why ->
          Reply.Down (Printf.sprintf "The outline at %s %s. Send the same call again." shown.frame why))
          (Drawings.file kit.drawings shown.outline) in
      shown.frame, text) drawn.shown

(* Several texts are read as one, each under its name. *)
let apart = "\n\n"
let under_its_name (name, text) = name ^ "\n" ^ text
let together texts = String.concat apart (List.map under_its_name texts)

let rec name_at at = function
  | [] -> None
  | ((name, _) as text) :: after ->
    let size = String.length (under_its_name text ^ apart) in
    if at < size then Some name else name_at (at - size) after

let not_drawn address trouble =
  let why, more = Account.not_drawn address trouble in
  only ((match trouble with
      | Drawings.Goes_on -> Printf.sprintf "%s is kept, and %s." address why
      | Records _ | Flawed _ | Unanswered _ -> Printf.sprintf "%s is not drawn: %s." address why) :: more)

let no_page address (words : Words.t) =
  let how = Printf.sprintf " One that is sent with \"foundation\":\"%s\" wears its foundation." address in
  "The page: none yet." ^ if Option.is_some words.foundation then how else ""

let no_foundation = "It has no foundation: the page decides everything in its own styles."
let no_parts = "It has no parts."

let losses lost = String.concat "\n" (Loss.whole lost)

let text kit ~keeper ({ design; draft; address } as seen : Kit.seen) ?find what ~from =
  let* words = Kit.words kit draft in
  let call from = Tools.to_read address ~what ?find ~from in
  let titled ?(under = Fun.const None) title text = match find with
    | None -> Reply.one_text title text ~from ~call
    | Some find -> Ok (Found.answer title text ~find ~from ~under ~call) in
  let show ?under title = titled ?under (title ^ " of " ^ address) in
  let show_all title ~under texts =
    show title (together texts) ~under:(fun at -> Option.map under (name_at at texts)) in
  let drawn read =
    let account = Account.of_draft kit seen ~fetch:false in
    match Account.drawn account with
    | Ok drawn -> read account drawn
    | Error trouble -> not_drawn address trouble in
  match what with
  | Tools.Flows ->
    let* entries = Kit.records kit (Design_studio_flows.for_keeper ~keeper ~design:draft.design ~draft:draft.n) in
    (match entries with
     | None -> Error (Kit.not_let_in design)
     | Some "" -> only [ "No flows on " ^ address ^ "." ]
     | Some text -> show "Flow revisions, one JSON object per line" text)
  | Tools.Page ->
    let* page = Kit.page kit words in
    (match page with
     | Some page -> show "The page" page
     | None -> only [ no_page address words ])
  | Foundation_text ->
    (match words.foundation with
     | Some foundation -> show "The foundation" (Foundation.text foundation)
     | None -> only [ no_foundation ])
  | Parts ->
    (match words.parts with
     | [] -> only [ no_parts ]
     | parts -> Result.bind (markup_of kit parts) (show_all "The parts" ~under:(fun part -> "in " ^ part)))
  | Report -> drawn (fun account (_ : Protocol.drawn) -> show "The report" (Account.whole account))
  | Outline ->
    drawn (fun _ drawn ->
        Result.bind (outline_of kit drawn) (show_all "The outline" ~under:(fun frame -> "at " ^ frame)))
  | Losses ->
    let* import = Kit.records kit (fun db -> Imports.of_draft db ~design:draft.design draft.n) in
    (match import with
     | None -> only [ address ^ " was not read off anything else." ]
     | Some { source; lost = []; _ } ->
       only [ Printf.sprintf "%s was read off %s, and all of it came along." address (Imports.called source) ]
     | Some { source; lost; _ } ->
       titled (Printf.sprintf "What did not come along when %s was read off %s" address (Imports.called source))
         (losses lost))
  | Brief -> wrong ("A brief belongs to a design: " ^ Tools.to_read design.name ~what)
  | Answers -> wrong ("People are asked about a design: " ^ Tools.to_read design.name ~what)
  | Pins -> wrong ("The pins are read with the design: " ^ Tools.to_read design.name ~what)
  | Releases -> wrong ("The releases are read with the design: " ^ Tools.to_read design.name ~what)

(* What is there already. The texts are cut where the answer ends, and each says
   how to read on. *)
let whole (kit : Kit.t) ~keeper (design : Designs.t) (draft : Drafts.t) =
  let address = Kit.address draft in
  let long title what text =
    Reply.Long { title = Some title; text; from = 0; call = (fun from -> Tools.to_read address ~what ~from) } in
  let* words = Kit.words kit draft in
  let* went_out, pins, import, implementation, linked = Kit.records kit (fun db ->
      let* import = Imports.of_draft db ~design:design.name draft.n in
      let* releases = Releases.of_design db design.name in
      let* links = Links.of_design db design.name in
      let* linked = Links.linked_marks db ~design:design.name ~draft:draft.n in
      let of_it (release : Releases.t) = if release.draft = draft.n then Some (Releases.address release) else None in
      let+ pins = Pins.of_design db design.name in
      List.filter_map of_it releases, List.filter (fun (pin : Pins.t) -> pin.place.draft = draft.n) pins,
      import, List.assoc_opt draft.n links, linked) in
  let pins = Places.of_all kit design pins in
  let* wearing = Kit.wearing kit ~keeper (address :: went_out) in
  let* page = Kit.page kit words in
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
    Printf.sprintf "%s, in %s, at %s" (String.concat ", " (address :: Account.origin draft)) words.lang
      (String.concat ", " draft.frames)
    :: (if String.equal draft.note "" then [] else [ "Its note: " ^ Address.one_line draft.note ])
    @ (match import with
        | None -> []
        | Some { source; _ } -> [ Printf.sprintf "It was read off %s." (Imports.called source) ])
    @ Option.to_list (Option.map (fun link -> "Implementation link supplied by the operator: " ^ Links.text link)
                        implementation)
    @ named "Read these elements for their links to product code, and keep those out of the page and of a release"
      (List.map (Address.element address) linked)
    @ [ "Read saved interactions and step comments with " ^ Tools.to_read address ~what:Tools.Flows ]
    @ named "It went out as" went_out
    @ named "Drafts that wear its foundation" (List.map Kit.address wearing)
    @ named "Its pictures" (List.map (fun (picture : Words.picture) -> picture.called) words.pictures)
    @ named "Its fonts" (List.map (fun (font : Words.font) -> font.family) words.fonts) in
  let to_the_pins = Tools.to_read design.name ~what:Tools.Pins in
  Reply.only ((Reply.Lines about :: Said.left_there "its pictures" pins ~call:(Fun.const to_the_pins)) @ [
      report;
      (match words.foundation with
       | Some foundation -> long "The foundation:" Tools.Foundation_text (Foundation.text foundation)
       | None -> Lines [ no_foundation ]);
      (match page with
       | Some page -> long "The page:" Tools.Page page
       | None -> Lines [ no_page address words ]);
      (match words.parts with
       | [] -> Lines [ no_parts ]
       | _ :: _ -> long "The parts:" Tools.Parts (together parts));
      (match import with
       | None | Some { lost = []; _ } -> Lines []
       | Some { lost; _ } -> long "What did not come along:" Tools.Losses (losses lost)) ])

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

(* The engine reads the text of a part where a page asks for the part. This page
   does nothing else, so the part stands at e1. The text cannot be the page
   itself: a row of a table is an element of a part, and of no page. *)
let page_with part = Printf.sprintf "<%s></%s>" part part
let on_that_page mark = "e1/" ^ mark

let markup_at (kit : Kit.t) address (words : Words.t) = function
  | Address.On_the_page mark -> Kit.ask kit (Protocol.element ~sheet:words.sheet ~parts:words.parts mark)
  | In_a_part (name, mark) ->
    match List.filter (fun (one : Words.part) -> String.equal one.part name) words.parts with
    | _ :: _ as parts ->
      let* sheet = Kit.down (Bytes.put kit.kept (page_with name)) in
      Kit.ask kit (Protocol.element ~sheet ~parts (on_that_page mark))
    | [] ->
      let there = match words.parts with
        | [] -> no_parts
        | parts -> Printf.sprintf "It has %s." (Reply.some (List.map (fun (one : Words.part) -> one.part) parts)) in
      wrong (Printf.sprintf "%s has no part named %s. %s" address name there)

(* A release uses the same underlying draft but is readable by every Keeper.
   Product links are operator notes for the private, numbered draft only. *)
let product_links kit (draft : Drafts.t) which element =
  match which, element with
  | Address.Version _, (Address.On_the_page _ | In_a_part _)
  | Number _, In_a_part _ -> Ok []
  | Number _, On_the_page mark ->
    let+ { Links.links; revision = _ } = Kit.records kit (Links.of_element ~design:draft.design ~draft:draft.n ~mark) in
    let location title = Option.map (fun link -> title ^ Links.text link) in
    List.filter_map Fun.id [ location "View code supplied by the operator: " links.view;
                             location "Behavior code supplied by the operator: " links.behavior ]

let element kit ({ design; draft; address } : Kit.seen) ~which element ~from =
  let mark = Address.mark element in
  let* words = Kit.words kit draft in
  let* markup, part = markup_at kit address words element in
  let* links = product_links kit draft which element in
  let address = Address.element address mark in
  let place = match part with Some part -> "the part " ^ part | None -> "the page" in
  let+ answer = Reply.one_text (Printf.sprintf "%s, in %s" address place) markup ~from
      ~call:(fun from -> Tools.to_read address ~from) in
  { answer with Reply.parts = Reply.Lines (links @ lies kit design draft mark) :: answer.parts }

module Account = Design_studio_account
module Address = Design_studio_address
module Drawings = Design_studio_drawings
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply
module Tools = Design_studio_tools

open Result.Syntax

let wrong why = Error (Reply.Wrong why)

(* A draft, a page or an element of it, at a frame. The frame names the page. *)
type shot = { seen : Kit.seen; place : Address.place option; frame : string }

(* An address has the mark of an element in it, and no selector. *)
let called { seen = { address; _ }; place; frame } =
  let what = match place with
    | Some (Address.Marked mark) -> Address.element address mark
    | Some (Found _) | None -> address in
  Printf.sprintf "%s at %s" what frame

(* A page is drawn at the sizes that name it. A size without a name is for every
   page that no size names. *)
let frame_of_page kit page written =
  let* frames = Kit.ask kit (Protocol.frames written) in
  let of_it size = page ^ " " ^ size in
  let named by = List.filter (fun ({ called; size } : Protocol.frame) -> String.equal called (by size)) frames in
  match named of_it @ named Fun.id with
  | { size; called = _ } :: _ -> Ok (of_it size)
  | [] ->
    wrong (Printf.sprintf "No picture at %s is of the page %s. Give a frame, such as %s." (String.concat ", " written)
             page (of_it "390"))

(* The mark of an element names its page. What a selector finds can be on any. *)
let page_of = function
  | Some (Address.Marked mark) -> Address.page_of_mark mark
  | Some (Found _) | None -> None

let shot kit ~keeper ~frame ~at address =
  let of_draft at ~page place =
    let* seen = Kit.seen kit ~keeper at in
    let+ frame = match page, frame, seen.draft.frames with
      | Some page, Some frame, _ -> frame_of_page kit page [ frame ]
      | Some page, None, (_ :: _ as frames) -> frame_of_page kit page frames
      | None, Some frame, known -> Kit.frame kit ~known frame
      | None, None, first :: _ -> Ok first
      | (Some _ | None), None, [] -> Error (Reply.only_the_operator (seen.address ^ " has no frame.")) in
    { seen; place; frame } in
  match address, at with
  | Address.Draft (design, which), place -> of_draft { design; which } ~page:(page_of place) place
  | Page (design, which, page), place -> of_draft { design; which } ~page:(Some page) place
  | Element (design, which, element), None ->
    let* mark = Result.map_error (fun why -> Reply.Wrong (why ^ ".")) (Address.on_the_page element) in
    of_draft { design; which } ~page:(Address.page_of_mark mark) (Some (Address.Marked mark))
  | Element (_, _, element), Some _ ->
    wrong (Printf.sprintf "at goes with a draft or a page of it, and this address names %s." (Address.mark element))
  | Design name, _ -> wrong (Printf.sprintf "Say which draft of %s to look at. %s lists them." name (Tools.to_read name))

(* What was drawn, and the same at a size that a model reads. *)
type taken = { picture : Protocol.picture; glance : string }

let asked (kit : Kit.t) question = match Kit.ask_for_long kit kit.looks question with
  | None -> Error Drawings.Goes_on
  | Some answer -> Result.map_error (fun trouble -> Drawings.Unanswered trouble) answer

(* The first line names what is seen, and the others go on from there. *)
let drawn_anew (kit : Kit.t) { seen; place; frame } ~scale how =
  let* to_draw = Drawings.to_draw kit.drawings seen.draft in
  let+ picture = asked kit (Protocol.look to_draw ~frame ~at:(Option.map Address.place_text place) ~scale how) in
  let says = match picture.says with
    | [] -> []
    | first :: more -> (seen.address ^ ": " ^ first) :: more in
  { picture = { picture with says }; glance = picture.bytes }

let of_its_drawing shot (drawn : Protocol.drawn) (shown : Protocol.shown) =
  let address = shot.seen.address in
  let lacks = Account.lacks drawn ~called:address ~told:(Tools.to_read address ~what:Tools.Report) in
  let size = Printf.sprintf "%s, %dx%dpx" (called shot) shown.width shown.height in
  { picture = { bytes = shown.picture; across = shown.width; down = shown.height; says = size :: lacks };
    glance = shown.glance }

(* A whole draft is drawn when somebody looks at it. One page of it is in that
   drawing, and as long as there is none the page is drawn alone. *)
let in_its_drawing (kit : Kit.t) ({ seen = { design; draft; address = _ }; frame; place = _ } as shot) =
  let asked = { Drawings.draft; brief = design.brief } in
  let+ drawn =
    if List.mem frame draft.frames then
      let+ made = Drawings.make kit.drawings asked ~fetch:false ~until:kit.until in
      Some made.drawn
    else match Drawings.state kit.drawings asked with
      | Drawings.Drawn drawn -> Ok (Some drawn)
      | Being_drawn | Not_drawn _ | Never_drawn -> Ok None in
  Option.bind drawn (fun (drawn : Protocol.drawn) ->
      let is_here (shown : Protocol.shown) = String.equal shown.frame frame in
      Option.map (of_its_drawing shot drawn) (List.find_opt is_here drawn.shown))

let take kit shot ~scale how =
  let* there = match shot.place, scale, how with
    | None, 1, Protocol.At_rest -> in_its_drawing kit shot
    | (None | Some _), _, (At_rest | Changed _ | At_moments _ | In_cases _) -> Ok None in
  match there with
  | Some taken -> Ok taken
  | None -> drawn_anew kit shot ~scale how

(* A line for each of them, since several can be missing. *)
let missed called trouble ~says_how =
  let is_not_drawn way =
    let why, (_ : string list) = Account.not_drawn called trouble in
    String.concat " " (Reply.clipped (Printf.sprintf "%s is not drawn: %s." called why) :: way) in
  match trouble with
  | Drawings.Goes_on -> called ^ " is still being drawn. The same call shows it later."
  | Flawed _ -> is_not_drawn says_how
  | Records _ -> is_not_drawn [ Reply.for_the_operator ]
  | Unanswered trouble ->
    (match Kit.remedy trouble with
     (* The page is drawn, and nothing on it can be seen in this way. *)
     | Another_text no when no.why = Protocol.No_place ->
       Reply.clipped (Printf.sprintf "%s: %s." called (String.concat "; " no.say))
     | Another_text _ -> is_not_drawn []
     | Another_try -> is_not_drawn [ "The same call tries again." ]
     | The_operator -> is_not_drawn [ Reply.for_the_operator ])

let answer (kit : Kit.t) ~keeper { Tools.subjects; frame; at; scale; how } =
  let* shots = Masc_result_list.map (shot kit ~keeper ~frame ~at) subjects in
  let taken, lost = List.partition_map (fun shot ->
      let says_how = [ Tools.to_read shot.seen.address ~what:Tools.Report ^ " says how to mend that." ] in
      match take kit shot ~scale how with
      | Ok taken -> Either.Left (called shot, taken)
      | Error trouble -> Right (missed (called shot) trouble ~says_how)) shots in
  let says = List.concat_map (fun (_, { picture; _ }) -> picture.says) taken @ lost in
  let show name =
    let+ webp = Result.map_error (fun why ->
        Reply.Down (Printf.sprintf "The picture %s. Send the same call again." why))
        (Drawings.file kit.drawings name) in
    { Reply.parts = [ Reply.Lines says ];
      pictures = [ { webp; instead = "The picture is too large for an answer. Look at an element, or at fewer drafts." } ];
      files = [] } in
  match taken with
  | [] -> Ok (Reply.lines says)
  | [ _, { glance; picture = _ } ] -> show glance
  | _ :: _ :: _ ->
    let cells = List.map (fun (called, { picture; _ }) -> called, picture) taken in
    (match asked kit (Protocol.beside cells) with
     | Ok picture -> show picture.bytes
     | Error trouble -> Ok (Reply.lines (missed "The picture of all of them" trouble ~says_how:[] :: lost)))

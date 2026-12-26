module Account = Design_studio_account
module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Jobs = Design_studio_jobs
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply
module Tools = Design_studio_tools

open Result.Syntax

let wrong why = Error (Reply.Wrong why)

(* A draft, or an element of it, at a frame. *)
type shot = { design : Designs.t; draft : Drafts.t; mark : string option; frame : string }

let called { draft; mark; frame; _ } =
  let address = match mark with
    | None -> Kit.address draft
    | Some mark -> Address.element draft.design draft.n mark in
  Printf.sprintf "%s at %s" address frame

let shot kit ~keeper ~frame ~at address =
  let of_draft at mark =
    let* design, draft = Kit.draft kit ~keeper at in
    let+ frame = match frame, draft.frames with
      | Some frame, known -> Kit.frame kit ~known frame
      | None, first :: _ -> Ok first
      | None, [] -> Error (Reply.Down (Kit.address draft ^ " has no frame.")) in
    { design; draft; mark; frame } in
  match address, at with
  | Address.Draft (design, which), mark -> of_draft { design; which } mark
  | Element (design, which, mark), None -> of_draft { design; which } (Some mark)
  | Element (_, _, mark), Some _ -> wrong (Printf.sprintf "at goes with a whole draft, and this address names %s." mark)
  | Design name, _ -> wrong (Printf.sprintf "Say which draft of %s to look at. %s lists them." name (Tools.to_read name))

(* What was drawn, and the same at a size that a model reads, with what there is
   to say of that. *)
type taken = { picture : Protocol.picture; glance : string; about_it : string list }

let asked (kit : Kit.t) question =
  let name = Bytes.name (Protocol.text question) in
  match Jobs.ask kit.looks name ~until:kit.until (fun () -> Result.map fst (Engine.drawn_by kit.engine question)) with
  | None -> Error Drawings.Goes_on
  | Some answer ->
    if not (Engine.is_final answer) then Jobs.forget kit.looks name;
    Result.map_error (fun trouble -> Drawings.Unanswered trouble) answer

let drawn_anew (kit : Kit.t) { draft; mark; frame; _ } ~scale =
  let* to_draw = Drawings.to_draw kit.drawings draft in
  let+ picture = asked kit (Protocol.look to_draw ~frame ~at:mark ~scale) in
  let says = List.map (fun line -> Kit.address draft ^ ": " ^ line) picture.says in
  { picture = { picture with says }; glance = picture.bytes; about_it = [] }

let of_its_drawing shot (drawn : Protocol.drawn) (shown : Protocol.shown) =
  let address = Kit.address shot.draft in
  let lacks = Account.lacks drawn ~called:address ~told:(Tools.to_read address ~what:Tools.Report) in
  let size = Printf.sprintf "%s, %dx%dpx" (called shot) shown.width shown.height in
  { picture = { bytes = shown.picture; across = shown.width; down = shown.height; says = size :: lacks };
    glance = shown.glance; about_it = [ Account.columns ] }

let take (kit : Kit.t) shot ~scale =
  let is_here (shown : Protocol.shown) = String.equal shown.frame shot.frame in
  match shot.mark, scale with
  | None, 1 when List.mem shot.frame shot.draft.frames ->
    let* made = Drawings.make kit.drawings { draft = shot.draft; brief = shot.design.brief } ~fetch:false
        ~until:kit.until in
    (match List.find_opt is_here made.drawn.shown with
     | Some shown -> Ok (of_its_drawing shot made.drawn shown)
     | None -> drawn_anew kit shot ~scale)
  | (None | Some _), _ -> drawn_anew kit shot ~scale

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
    is_not_drawn (match Kit.remedy trouble with
        | Another_text _ -> []
        | Another_try -> [ "The same call tries again." ]
        | The_operator -> [ Reply.for_the_operator ])

let answer (kit : Kit.t) ~keeper { Tools.subjects; frame; at; scale } =
  let* shots = Masc_result_list.map (shot kit ~keeper ~frame ~at) subjects in
  let taken, lost = List.partition_map (fun shot ->
      let says_how = [ Tools.to_read (Kit.address shot.draft) ~what:Tools.Report ^ " says how to mend that." ] in
      match take kit shot ~scale with
      | Ok taken -> Either.Left (called shot, taken)
      | Error trouble -> Right (missed (called shot) trouble ~says_how)) shots in
  let says = List.concat_map (fun (_, { picture; _ }) -> picture.says) taken @ lost in
  let show ?(more = []) name =
    let+ webp = Result.map_error (fun why -> Reply.Down (Printf.sprintf "The picture %s." why))
        (Drawings.file kit.drawings name) in
    { Reply.parts = [ Reply.Lines (says @ more) ];
      pictures = [ { webp; instead = "The picture is too large for an answer. Look at an element, or at fewer drafts." } ] } in
  match taken with
  | [] -> Ok (Reply.lines says)
  | [ _, { glance; about_it; picture = _ } ] -> show glance ~more:about_it
  | _ :: _ :: _ ->
    let cells = List.map (fun (called, { picture; _ }) -> called, picture) taken in
    (match asked kit (Protocol.beside cells) with
     | Ok picture -> show picture.bytes
     | Error trouble -> Ok (Reply.lines (missed "The picture of all of them" trouble ~says_how:[] :: lost)))

module Account = Design_studio_account
module Address = Design_studio_address
module Drawings = Design_studio_drawings
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply
module Tools = Design_studio_tools

open Result.Syntax

let wrong why = Error (Reply.Wrong why)

(* A draft, or an element of it, at a frame. *)
type shot = { seen : Kit.seen; mark : string option; frame : string }

let called { seen = { address; _ }; mark; frame } =
  Printf.sprintf "%s at %s" (Option.fold mark ~none:address ~some:(Address.element address)) frame

let shot kit ~keeper ~frame ~at address =
  let of_draft at mark =
    let* seen = Kit.seen kit ~keeper at in
    let+ frame = match frame, seen.draft.frames with
      | Some frame, known -> Kit.frame kit ~known frame
      | None, first :: _ -> Ok first
      | None, [] -> Error (Reply.only_the_operator (seen.address ^ " has no frame.")) in
    { seen; mark; frame } in
  match address, at with
  | Address.Draft (design, which), mark -> of_draft { design; which } mark
  | Element (design, which, element), None ->
    let* mark = Result.map_error (fun why -> Reply.Wrong (why ^ ".")) (Address.on_the_page element) in
    of_draft { design; which } (Some mark)
  | Element (_, _, element), Some _ ->
    wrong (Printf.sprintf "at goes with a whole draft, and this address names %s." (Address.mark element))
  | Design name, _ -> wrong (Printf.sprintf "Say which draft of %s to look at. %s lists them." name (Tools.to_read name))

(* What was drawn, and the same at a size that a model reads. *)
type taken = { picture : Protocol.picture; glance : string }

let asked (kit : Kit.t) question = match Kit.ask_for_long kit kit.looks question with
  | None -> Error Drawings.Goes_on
  | Some answer -> Result.map_error (fun trouble -> Drawings.Unanswered trouble) answer

(* The first line names what is seen, and the others go on from there. *)
let drawn_anew (kit : Kit.t) { seen; mark; frame } ~scale how =
  let* to_draw = Drawings.to_draw kit.drawings seen.draft in
  let+ picture = asked kit (Protocol.look to_draw ~frame ~at:mark ~scale how) in
  let says = match picture.says with
    | [] -> []
    | first :: more -> (seen.address ^ ": " ^ first) :: more in
  { picture = { picture with says }; glance = picture.bytes }

let of_its_drawing (kit : Kit.t) ({ seen = { design; draft; address }; frame; mark = _ } as shot) =
  let is_here (shown : Protocol.shown) = String.equal shown.frame frame in
  let* { Drawings.drawn; maker = _ } =
    Drawings.make kit.drawings { draft; brief = design.brief } ~fetch:false ~until:kit.until in
  let+ shown = Option.to_result (List.find_opt is_here drawn.shown)
      ~none:(Drawings.Records ("its drawing has no picture at " ^ frame)) in
  let lacks = Account.lacks drawn ~called:address ~told:(Tools.to_read address ~what:Tools.Report) in
  let size = Printf.sprintf "%s, %dx%dpx" (called shot) shown.width shown.height in
  { picture = { bytes = shown.picture; across = shown.width; down = shown.height; says = size :: lacks };
    glance = shown.glance }

let take kit ~scale how shot = match shot.mark, scale, how with
  | None, 1, Protocol.At_rest when List.mem shot.frame shot.seen.draft.frames -> of_its_drawing kit shot
  | (None | Some _), _, (At_rest | Changed _ | At_moments _ | In_cases _) -> drawn_anew kit shot ~scale how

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

let twice = "Each draft is there twice: as much of it as a screen shows, small, and the same blurred until only its \
             masses are left."

(* From far only the drawing that is kept is seen. *)
let from_far ({ seen = { draft; address; design = _ }; frame; mark = _ } as shot) =
  if List.mem frame draft.frames then Ok shot
  else wrong (Printf.sprintf "frame has %s, and %s is drawn at %s." frame address (String.concat ", " draft.frames))

let answer (kit : Kit.t) ~keeper { Tools.subjects; frame; view } =
  let shots ~at = Masc_result_list.map (shot kit ~keeper ~frame ~at) subjects in
  let* shots, take, title = match view with
    | Tools.Near { at; scale; how } -> Result.map (fun shots -> shots, take kit ~scale how, []) (shots ~at)
    | From_far ->
      let+ shots = Result.bind (shots ~at:None) (Masc_result_list.map from_far) in
      shots, of_its_drawing kit, [ twice ] in
  let taken, lost = List.partition_map (fun shot ->
      let says_how = [ Tools.to_read shot.seen.address ~what:Tools.Report ^ " says how to mend that." ] in
      match take shot with
      | Ok taken -> Either.Left (shot, taken)
      | Error trouble -> Right (missed (called shot) trouble ~says_how)) shots in
  let says = List.concat_map (fun (_, { picture; _ }) -> picture.says) taken @ lost in
  let show name =
    let+ webp = Result.map_error (fun why ->
        Reply.Down (Printf.sprintf "The picture %s. Send the same call again." why))
        (Drawings.file kit.drawings name) in
    { Reply.parts = [ Reply.Lines (title @ says) ];
      pictures = [ { webp; instead = "The picture is too large for an answer. Look at an element, or at fewer drafts." } ];
      files = [] } in
  let in_one name question = match asked kit question with
    | Ok picture -> show picture.bytes
    | Error trouble -> Ok (Reply.lines (missed name trouble ~says_how:[] :: lost)) in
  match view, taken with
  | (Near _ | From_far), [] -> Ok (Reply.lines says)
  | Near _, [ _, { glance; picture = _ } ] -> show glance
  | Near _, _ :: _ :: _ ->
    let cells = List.map (fun (shot, { picture; _ }) -> called shot, picture) taken in
    in_one "The picture of all of them" (Protocol.beside cells)
  | From_far, _ :: _ ->
    let cells = List.map (fun (shot, { picture; _ }) -> called shot, shot.frame, picture) taken in
    in_one "The look from far" (Protocol.from_far cells)

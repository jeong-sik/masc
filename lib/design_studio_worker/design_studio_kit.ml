module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Foundation = Design_studio_foundation
module Jobs = Design_studio_jobs
module Names = Design_studio_names
module Pins = Design_studio_pins
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply
module Store = Design_studio_store
module Tools = Design_studio_tools
module Words = Design_studio_words

open Result.Syntax

type t = {
  store : Store.t;
  names : Names.t;
  kept : Bytes.t;
  engine : Engine.t;
  drawings : Drawings.t;
  looks : (Protocol.picture, Engine.trouble) result Jobs.t;
  places : Pins.there option Jobs.t;
  folder : string option;
  now : unit -> float;
  chance : int -> int;
  until : unit Eio.Promise.t Lazy.t;
}

(* The host lets in one call at a time, so everybody else waits as long. *)
let seconds_for_a_call = 10.

let create ~sw ~state ~folder ~browser ~start ~now ~chance ~sleep =
  let inside = Filename.concat state in
  let store = Store.create ~state and kept = Bytes.create (inside "kept") and drawn = Bytes.create (inside "drawn") in
  let hello = Protocol.hello ~kept:(Bytes.folder kept) ~drawn:(Bytes.folder drawn) ~fonts:(inside "fonts") ~browser in
  let engine = Engine.create ~sw ~sleep ~start ~hello and names = Names.create (inside "names") in
  let drawings = Drawings.create ~sw store ~kept ~drawn engine ~now in
  let looks = Jobs.create ~sw ~is_final:Engine.is_final and places = Jobs.create ~sw ~is_final:(Fun.const false) in
  fun () ->
    { store; names; kept; engine; drawings; looks; places; folder; now; chance;
      until = Engine.after engine seconds_for_a_call }

(* What the disk says names folders of this machine. That is for the log. *)
let down result = Result.map_error (fun why ->
    prerr_endline ("Design Studio could not use its records: " ^ why);
    Reply.Down "Design Studio cannot use its records now. Send the same call again. If that says the same, tell the \
                operator: the log says why.") result
let records kit act = down (Store.read kit.store act)

(* -- Who comes in. -- *)

let not_let_in (design : Designs.t) =
  Reply.Wrong (Printf.sprintf "%s is a design of %s, and you were not let in. A design of your own needs another name."
                 design.name design.owner)

let known kit ~keeper name =
  let* door = records kit (fun db -> Designs.door db ~keeper name) in
  match door with
  | Designs.Open design -> Ok (design, true)
  | Closed design -> Ok (design, false)
  | Nothing_there ->
    let* open_ = records kit (Designs.open_to ~keeper) in
    Error (Reply.Wrong (Printf.sprintf "There is no design %s. %s." name
        (match open_ with
         | [] -> "You have none yet; design_draw begins one"
         | _ :: _ -> "You may enter " ^ Reply.some (List.map (fun (design : Designs.t) -> design.name) open_))))

let entered kit ~keeper name =
  let* design, may_enter = known kit ~keeper name in
  if may_enter then Ok design else Error (not_let_in design)

(* -- What an address stands for. -- *)

let address (draft : Drafts.t) = Address.draft draft.design draft.n

let draft kit ~keeper { Tools.design; which } =
  let* design = entered kit ~keeper design in
  match which with
  | Address.Version version ->
    Error (Reply.Wrong (Printf.sprintf "There is no release %s." (Address.release design.name version)))
  | Number n ->
    let* found = records kit (fun db -> Drafts.find db ~design:design.name n) in
    (match found with
     | Some draft -> Ok (design, draft)
     | None ->
       let* newest = records kit (fun db -> Drafts.newest_of db design.name) in
       Error (Reply.Wrong (Printf.sprintf "There is no %s. %s." (Address.draft design.name n)
           (match newest with
            | Some newest -> "The newest draft is " ^ Address.draft design.name newest
            | None -> "The design has no draft yet"))))

let words kit (draft : Drafts.t) =
  Result.map_error (fun why -> Reply.Down (Printf.sprintf "%s cannot be read: %s." (address draft) why))
    (Words.get kit.kept draft.words)

let worn kit ~keeper at =
  let* _, draft = draft kit ~keeper at in
  let* words = words kit draft in
  match words.foundation with
  | Some foundation -> Ok (address draft, foundation)
  | None -> Error (Reply.Wrong (Printf.sprintf "%s has no foundation." (address draft)))

(* This list names no design that the Keeper may not enter. What people were
   asked, and what they chose, is told to everybody. *)
let wearing kit ~keeper address =
  records kit (fun db ->
      let* all = Drafts.wearing db address in
      let+ designs = Designs.open_to db ~keeper in
      List.filter (fun (draft : Drafts.t) ->
          List.exists (fun (design : Designs.t) -> String.equal design.name draft.design) designs) all)

(* -- The engine. -- *)

type remedy =
  | Another_text of Protocol.no
  | Another_try
  | The_operator

let remedy = function
  | Engine.Refused no ->
    (match no.why with
     | Protocol.Unreadable | Not_applied | Unsettled | No_place | Too_heavy -> Another_text no
     | Browser_ended | Bytes_differ -> Another_try
     (* The worker asks in a way that this engine does not know. *)
     | Bad_question | No_browser | Fault -> The_operator)
  | Starting | Not_yet | Took_too_long _ | Broke_off _ | Maker_changed -> Another_try
  | Not_here _ | Another_build _ -> The_operator

let ask kit question =
  Result.map_error (fun trouble ->
      let down more =
        Reply.Down (Printf.sprintf "%s. %s" (String.capitalize_ascii (Engine.words_of trouble)) more) in
      match remedy trouble with
      | Another_text no -> Reply.Wrong (String.concat "\n" (List.map String.capitalize_ascii no.say))
      | Another_try -> down "Send the same call again."
      | The_operator -> down Reply.for_the_operator)
    (Engine.ask kit.engine ~until:kit.until question)

let frames kit ~known given =
  if List.for_all (fun frame -> List.mem frame known) given then Ok given
  else ask kit (Protocol.frames given)

let frame kit ~known given =
  let* named = frames kit ~known [ given ] in
  match named with
  | [ frame ] -> Ok frame
  | [] | _ :: _ :: _ -> Error (Reply.Down "The engine of Design Studio named more or fewer frames than one.")

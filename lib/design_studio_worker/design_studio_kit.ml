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
  patience : unit -> unit Eio.Promise.t Lazy.t;
  moment : unit -> unit Eio.Promise.t Lazy.t;
}

let seconds_for_drawings = 20.
let seconds_for_a_person = 5.

let create ~sw ~state ~folder ~browser ~start ~now ~chance ~sleep =
  let inside = Filename.concat state in
  let store = Store.create ~state and kept = Bytes.create (inside "kept") and drawn = Bytes.create (inside "drawn") in
  let hello = Protocol.hello ~kept:(Bytes.folder kept) ~drawn:(Bytes.folder drawn) ~fonts:(inside "fonts") ~browser in
  let engine = Engine.create ~sw ~sleep ~start ~hello in
  let after seconds () = lazy (
    let over, tell = Eio.Promise.create () in
    Eio.Fiber.fork_daemon ~sw (fun () -> sleep seconds; Eio.Promise.resolve tell (); `Stop_daemon);
    over) in
  { store; names = Names.create (inside "names"); kept; engine;
    drawings = Drawings.create ~sw store ~kept ~drawn engine ~now;
    looks = Jobs.create ~sw ~is_final:Engine.is_final; places = Jobs.create ~sw ~is_final:(Fun.const false);
    folder; now; chance; patience = after seconds_for_drawings; moment = after seconds_for_a_person }

let down result = Result.map_error (fun why -> Reply.Down ("Design Studio cannot use its records: " ^ why)) result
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

(* -- The engine. -- *)

(* Whether the question was wrong, and not the engine. *)
let is_about_the_text = function
  | Protocol.Unreadable | Not_applied | Unsettled | No_place -> true
  | Bad_question | No_browser | Browser_ended | Too_heavy | Bytes_differ | Fault -> false

let ask kit question =
  Result.map_error (function
      | Engine.Refused no when is_about_the_text no.why -> Reply.Wrong (String.concat "\n" no.say)
      | (Not_here _ | Refused _ | Not_yet _ | Took_too_long _ | Broke_off _ | Another_build _) as trouble ->
        Down (Printf.sprintf "The engine of Design Studio gave no answer: %s." (Engine.words_of trouble)))
    (Engine.ask kit.engine question)

let frames kit ~known given =
  if List.for_all (fun frame -> List.mem frame known) given then Ok given
  else ask kit (Protocol.frames given)

let frame kit ~known given =
  let* named = frames kit ~known [ given ] in
  match named with
  | [ frame ] -> Ok frame
  | [] | _ :: _ :: _ -> Error (Reply.Down "The engine of Design Studio named more or fewer frames than one.")

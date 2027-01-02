module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Foundation = Design_studio_foundation
module Jobs = Design_studio_jobs
module Lift = Design_studio_lift
module Names = Design_studio_names
module Pins = Design_studio_pins
module Protocol = Design_studio_protocol
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds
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
  tars : (string, Engine.trouble) result Jobs.t;
  lifts : (Lift.t, Engine.trouble) result Jobs.t;
  colours : (string list, Engine.trouble) result Jobs.t;
  places : Pins.there option Jobs.t;
  folder : string option;
  now : unit -> float;
  chance : int -> int;
  until : unit Eio.Promise.t Lazy.t;
}

(* A call that waits holds up nobody else. A Keeper that hears less than all has
   to call again, and each of its calls is a turn of its model, so it gets time
   for all but the slowest drawings. The board gives up after thirty seconds, the
   way there and back included, and hears of a drawing that goes on. *)
let seconds_for_a_keeper = 30.
let seconds_for_a_person = 10.

let create ~sw ~state ~folder ~browser ~start ~now ~chance ~sleep =
  let inside = Filename.concat state in
  let store = Store.create ~state and kept = Bytes.create (inside "kept") and drawn = Bytes.create (inside "drawn") in
  let hello = Protocol.hello ~kept:(Bytes.folder kept) ~drawn:(Bytes.folder drawn) ~fonts:(inside "fonts") ~browser in
  let engine = Engine.create ~sw ~sleep ~start ~hello and names = Names.create (inside "names") in
  let drawings = Drawings.create ~sw store ~kept ~drawn engine ~now in
  let looks = Jobs.create ~sw ~is_final:Engine.is_final in
  (* A tar stays where the engine laid it, so whoever asks for the same one again has it at once. *)
  let tars = Jobs.create ~sw ~is_final:(fun answer -> Result.is_ok answer || Engine.is_final answer) in
  let lifts = Jobs.create ~sw ~is_final:Engine.is_final and colours = Jobs.create ~sw ~is_final:Engine.is_final in
  let places = Jobs.create ~sw ~is_final:(Fun.const false) in
  fun () ->
    { store; names; kept; engine; drawings; looks; tars; lifts; colours; places; folder; now; chance;
      until = Engine.after engine seconds_for_a_keeper }

let for_a_person kit = { kit with until = Engine.after kit.engine seconds_for_a_person }

(* What the disk says names folders of this machine. That is for the log. *)
let down result = Result.map_error (fun why ->
    prerr_endline ("Design Studio could not use its records: " ^ why);
    Reply.Down "Design Studio cannot use its records now. Send the same call again. If that says the same, tell the \
                operator: the log says why.") result
let records kit act = down (Store.read kit.store act)

(* -- Who comes in. -- *)

let not_let_in (design : Designs.t) =
  Reply.Wrong (Printf.sprintf "%s is a design of %s, and you were not let in: %s does that with %s. A design of your own \
                               needs another name." design.name design.owner design.owner Tools.invite_name)

let known_in db ~keeper name =
  let* door = Designs.door db ~keeper name in
  match door with
  | Designs.Open design -> Ok (Ok (design, true))
  | Closed design -> Ok (Ok (design, false))
  | Nothing_there ->
    let+ open_ = Designs.open_to db ~keeper in
    Error (Reply.Wrong (Printf.sprintf "There is no design %s. %s." name
        (match open_ with
         | [] -> "You have none yet; design_draw begins one"
         | _ :: _ -> "You may enter " ^ Reply.some (List.map (fun (design : Designs.t) -> design.name) open_))))

let entered_in db ~keeper name =
  let+ known = known_in db ~keeper name in
  Result.bind known (fun (design, may_enter) -> if may_enter then Ok design else Error (not_let_in design))

let known kit ~keeper name = Result.join (records kit (fun db -> known_in db ~keeper name))
let entered kit ~keeper name = Result.join (records kit (fun db -> entered_in db ~keeper name))

(* -- What an address stands for. -- *)

type seen = { design : Designs.t; draft : Drafts.t; address : string }

let address (draft : Drafts.t) = Address.draft draft.design draft.n

let release kit (design : Designs.t) version =
  let* releases = records kit (fun db -> Releases.of_design db design.name) in
  match List.find_opt (fun (release : Releases.t) -> release.version = version) releases with
  | Some release -> Ok release
  | None ->
    Error (Reply.Wrong (Printf.sprintf "There is no %s. %s." (Address.release design.name version)
        (match releases with
         | newest :: _ -> "The newest release is " ^ Releases.address newest
         | [] -> "Nothing of the design went out yet")))

let number_of kit design = function
  | Address.Number n -> Ok n
  | Version version -> Result.map (fun (release : Releases.t) -> release.draft) (release kit design version)

let made_of kit (design : Designs.t) which =
  let* n = number_of kit design which in
  let* found = records kit (fun db -> Drafts.find db ~design:design.name n) in
  match found with
  | Some draft -> Ok draft
  | None ->
    let* newest = records kit (fun db -> Drafts.newest_of db design.name) in
    Error (Reply.Wrong (Printf.sprintf "There is no %s. %s." (Address.draft design.name n)
        (match newest with
         | Some newest -> "The newest draft is " ^ Address.draft design.name newest
         | None -> "The design has no draft yet")))

let draft kit ~keeper { Tools.design; which } =
  let* design = entered kit ~keeper design in
  Result.map (fun draft -> design, draft) (made_of kit design which)

let to_give_out kit ~keeper { Tools.design; which } =
  let* design, may_enter = known kit ~keeper design in
  let* () =
    if may_enter then Ok ()
    else
      let* n = number_of kit design which in
      let* choice = records kit (fun db -> Rounds.choice db ~design:design.name n) in
      match choice with
      | Some _ -> Ok ()
      | None ->
        Error (Reply.Wrong (Printf.sprintf "Nobody chose %s. %s is a design of %s, and you were not let in, so you can \
                                            give out only what a person chose: %s says what that is."
                              (Address.draft design.name n) design.name design.owner
                              (Tools.to_read design.name ~what:Tools.Answers))) in
  Result.map (fun draft -> design, draft) (made_of kit design which)

let seen kit ~keeper { Tools.design; which } =
  let* design, may_enter = known kit ~keeper design in
  let* address = match which with
    | Address.Version version -> Ok (Address.release design.name version)
    | Number n -> if may_enter then Ok (Address.draft design.name n) else Error (not_let_in design) in
  Result.map (fun draft -> { design; draft; address }) (made_of kit design which)

let words kit (draft : Drafts.t) =
  Result.map_error (fun why -> Reply.only_the_operator (Printf.sprintf "%s cannot be read: %s." (address draft) why))
    (Words.get kit.kept draft.words)

(* The engine, too, takes a blank page for none. *)
let page kit (words : Words.t) =
  let+ text = Result.map_error (fun why -> Reply.only_the_operator (Printf.sprintf "The page %s." why))
      (Bytes.get kit.kept words.sheet) in
  if String.equal (String.trim text) "" then None else Some text

let worn kit ~keeper at =
  let* { draft; address; design = _ } = seen kit ~keeper at in
  let* words = words kit draft in
  match words.foundation with
  | Some foundation -> Ok (address, foundation)
  | None -> Error (Reply.Wrong (Printf.sprintf "%s has no foundation." address))

(* This list names no design that the Keeper may not enter. What people were
   asked, and what they chose, is told to everybody. *)
let wearing kit ~keeper addresses =
  records kit (fun db ->
      let* all = Masc_result_list.map (Drafts.wearing db) addresses in
      let+ designs = Designs.open_to db ~keeper in
      List.filter (fun (draft : Drafts.t) ->
          List.exists (fun (design : Designs.t) -> String.equal design.name draft.design) designs) (List.concat all))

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

let refusal trouble =
  let down more =
    Reply.Down (Printf.sprintf "%s. %s" (String.capitalize_ascii (Engine.words_of trouble)) more) in
  match remedy trouble with
  | Another_text no -> Reply.Wrong (String.concat "\n" (List.map String.capitalize_ascii no.say))
  | Another_try -> down "Send the same call again."
  | The_operator -> down Reply.for_the_operator

let ask kit question = Result.map_error refusal (Engine.ask kit.engine ~until:kit.until question)

let name_of question = Bytes.name (Protocol.text question)

let ask_for_long kit jobs question =
  let name = name_of question in
  let answer = Jobs.ask jobs name ~until:kit.until (fun () -> Engine.answered kit.engine question) in
  Option.iter (fun answer -> if not (Jobs.is_final jobs answer) then Jobs.forget jobs name) answer;
  answer

let forget jobs question = Jobs.forget jobs (name_of question)

let frames kit ~known given =
  if List.for_all (fun frame -> List.mem frame known) given then Ok given
  else ask kit (Protocol.frames given)

let frame kit ~known given =
  let* named = frames kit ~known [ given ] in
  match named with
  | [ frame ] -> Ok frame
  | [] | _ :: _ :: _ ->
    Error (Reply.only_the_operator "The engine of Design Studio named more or fewer frames than one.")

module Account = Design_studio_account
module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Foundation = Design_studio_foundation
module Kit = Design_studio_kit
module Pins = Design_studio_pins
module Places = Design_studio_places
module Protocol = Design_studio_protocol
module Question = Design_studio_question
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds
module Said = Design_studio_said
module Tools = Design_studio_tools
module Words = Design_studio_words

open Result.Syntax

(* -- What the Keeper hears. -- *)

let picture (kit : Kit.t) design (n, shots) =
  let address = Address.draft design n in
  match shots with
  | [] -> Either.Right (address ^ " has no picture.")
  | (shot : Rounds.shot) :: _ ->
    let called = Printf.sprintf "%s at %s" address shot.frame in
    (match Bytes.get kit.kept shot.glance with
     | Ok webp ->
       let again = Tools.to_look ~frame:shot.frame [ address ] in
       Either.Left (called, { Reply.webp; instead = Printf.sprintf "The picture of %s finds no room here: %s" called again })
     | Error why -> Either.Right (Printf.sprintf "The picture of %s %s." called why))

let told (kit : Kit.t) ~keeper ?(left = []) (round : Rounds.t) ~is_put ~remarks =
  let pictures, unseen = List.partition_map (picture kit round.design) round.shown in
  let lie = match round.lot with
    | [] | [ _ ] -> []
    | _ :: _ :: _ -> [ Printf.sprintf "They lie there in an order drawn by lot: %s." (Said.as_they_lie round) ] in
  let answer =
    if String.equal round.who keeper then
      "The answer comes to you as that person's message. There is nothing to wait for, and no need to ask again."
    else
      Printf.sprintf "The answer goes to %s, who asked first. You can read it then: %s" round.who
        (Tools.to_read round.design ~what:Tools.Answers) in
  let lines = (Printf.sprintf "Round %d of %s %s." round.round round.design is_put :: lie) @ (answer :: remarks) in
  { Reply.parts = Lines (lines @ Reply.pictured (List.map fst pictures) @ unseen) :: left;
    pictures = List.map snd pictures; files = [] }

(* The host may have an answer that has not come here yet. *)
let may_have_an_answer = "If somebody has just answered it, that answer counts."

(* What people leave on the pictures of a question goes to its Keeper with their answer. When a Keeper ends the
   question first, no message brings it. A board that had not read the question yet sent it as a message all the
   same, and only the Keeper can know that. *)
let left_on (kit : Kit.t) (design : Designs.t) pins ({ round; lot; at; _ } : Rounds.t) =
  let since_then (pin : Pins.t) = match pin.by with
    | A_person -> List.mem pin.place.draft lot && pin.at >= at
    | A_keeper _ -> false in
  match Places.of_all kit design (List.filter since_then pins) with
  | [] -> []
  | _ :: _ as left ->
    Reply.Lines [ "People left words on its pictures meanwhile, and no answer brings them any more. One that came to \
                   you as a message is the same word." ]
    :: Said.left_there (Printf.sprintf "the pictures of round %d" round) left
      ~call:(fun (_ : int) -> Tools.to_read design.name ~what:Tools.Pins)

let all_left (kit : Kit.t) (design : Designs.t) = Kit.records kit (fun db -> Pins.of_design db design.name)

(* -- Asking. -- *)

let drawing (kit : Kit.t) (design : Designs.t) (draft : Drafts.t) =
  let made = Drawings.make kit.drawings { draft; brief = design.brief } ~fetch:true ~until:kit.until in
  Result.map_error (Account.undone (Kit.address draft) ~so:"Nobody was asked")
    (Result.map (fun (made : Drawings.made) -> draft, made.drawn) made)

(* Drawings can be thrown away. What a person saw stays. *)
let keep_pictures (kit : Kit.t) (drawn : Protocol.drawn) =
  let keep name =
    let* bytes = Result.map_error (fun why -> "a picture " ^ why) (Drawings.file kit.drawings name) in
    Bytes.put kit.kept bytes in
  Kit.down (Masc_result_list.map (fun (shown : Protocol.shown) ->
      let* (_ : string) = keep shown.picture in
      let+ (_ : string) = keep shown.glance in
      Rounds.shot shown) drawn.shown)

(* Each order is as likely as any other. *)
let by_lot chance numbers =
  List.fold_left (fun lot n ->
      let before = chance (List.length lot + 1) in
      List.take before lot @ (n :: List.drop before lot)) [] numbers

let lacks (draft, drawn) =
  let address = Kit.address draft in
  Account.lacks drawn ~called:address ~told:(Tools.to_read address ~what:Tools.Report)

(* Nobody told the Keeper, since no answer came. *)
let asked_in_vain (kit : Kit.t) (design : Designs.t) =
  let+ rounds = Kit.records kit (fun db -> Rounds.of_design db design.name) in
  match rounds with
  | { round; state = Ended (Reached_nobody why); _ } :: _ ->
    [ Printf.sprintf "Round %d %s" round (Said.reached_nobody why) ]
  | { state = Open | Taken_back _ | Ended (Answered _ | Withdrawn _); _ } :: _ | [] -> []

let put (kit : Kit.t) ~keeper (design : Designs.t) numbers question ~decides ~because =
  let* drafts = Masc_result_list.map (fun n ->
      Result.map snd (Kit.draft kit ~keeper { design = design.name; which = Address.Number n })) numbers in
  (* All of them are begun before anybody is turned away. *)
  let* drawings = Masc_result_list.map Fun.id (List.map (drawing kit design) drafts) in
  let* foundations = Masc_result_list.map (fun draft ->
      Result.map (fun (words : Words.t) -> words.foundation) (Kit.words kit draft)) drafts in
  let* shown = Masc_result_list.map (fun ((draft : Drafts.t), drawn) ->
      Result.map (fun shots -> draft.n, shots) (keep_pictures kit drawn)) drawings in
  let* in_vain = asked_in_vain kit design in
  let* pins = all_left kit design in
  let+ put = Kit.down (Rounds.put kit.store ~now:(kit.now ()) ~request:(Question.request design)
      { design = design.name; question; decides; because; lot = by_lot kit.chance numbers;
        differ = Foundation.differ foundations; shown; who = keeper }) in
  let is_put, round, instead, left = match put with
    | Rounds.Already round -> "is before a person already", round, [], []
    | Asked { round; instead_of = None } -> "is put before a person", round, [], []
    | Asked { round; instead_of = Some before } ->
      "is put before a person", round,
      [ Printf.sprintf "Round %d, which %s asked, is taken back: a design has one open question. %s" before.round
          before.who may_have_an_answer ],
      left_on kit design pins before in
  told kit ~keeper round ~is_put ~remarks:(in_vain @ instead @ List.concat_map lacks drawings) ~left

let ask (kit : Kit.t) ~keeper name numbers question ~decides ~because =
  let* design = Kit.entered kit ~keeper name in
  let* open_ = Kit.records kit (fun db -> Rounds.open_of db design.name) in
  match open_ with
  | Some round when Rounds.asks_the_same round ~question ~decides ~because ~drafts:numbers ->
    Ok (told kit ~keeper round ~is_put:"is before a person already" ~remarks:[])
  | Some _ | None -> put kit ~keeper design numbers question ~decides ~because

(* -- Taking a question back. -- *)

let take_back (kit : Kit.t) ~keeper name round because =
  let wrong why = Error (Reply.Wrong why) in
  let* design = Kit.entered kit ~keeper name in
  let* pins = all_left kit design in
  let* before = Kit.down
      (Rounds.take_back kit.store ~design:design.name ~round ~why:because ~who:keeper ~now:(kit.now ())) in
  let called = Printf.sprintf "Round %d of %s" round design.name in
  match before with
  | Some ({ state = Open; _ } as open_) ->
    Ok (Reply.only (Lines [ Printf.sprintf "%s is taken back. %s" called may_have_an_answer ]
                    :: left_on kit design pins open_))
  | Some { state = Taken_back _ | Ended (Withdrawn _); _ } -> Ok (Reply.lines [ called ^ " was taken back already." ])
  | Some { state = Ended (Reached_nobody why); _ } ->
    Ok (Reply.lines [ Printf.sprintf "%s %s" called (Said.reached_nobody why) ])
  | Some ({ state = Ended (Answered _); _ } as answered) ->
    wrong (Printf.sprintf "%s has its answer already.\n%s" called (Said.round answered))
  | None ->
    let* newest = Kit.records kit (fun db -> Rounds.newest_of db design.name) in
    wrong (match newest with
        | Some newest -> Printf.sprintf "There is no round %d of %s. The newest is %d." round design.name newest
        | None -> Printf.sprintf "Nobody was asked about %s yet." design.name)

let answer kit ~keeper = function
  | Tools.Ask { design; drafts; question; decides; because } ->
    ask kit ~keeper design drafts question ~decides ~because
  | Take_back { design; round; because } -> take_back kit ~keeper design round because

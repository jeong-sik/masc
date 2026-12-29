module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Jobs = Design_studio_jobs
module Kit = Design_studio_kit
module Pins = Design_studio_pins
module Protocol = Design_studio_protocol
module Store = Design_studio_store

let render (shown : Protocol.shown) =
  Design_studio_bytes.name (shown.picture ^ shown.facts)

let picture (kit : Kit.t) (design : Designs.t) draft frame =
  Drawings.frame kit.drawings { draft; brief = design.brief } frame

(* The host lets in one call at a time, so everybody else waits as long. *)
let seconds_of_a_call = 1.
let soon (kit : Kit.t) = Engine.after kit.engine seconds_of_a_call

(* The engine may be starting. *)
let seconds_for_a_place = 120.

let ask (kit : Kit.t) ({ place = { x; y; _ }; picked; _ } as pin : Pins.t) (shown : Protocol.shown) ~until =
  let name = string_of_int pin.id in
  let act () =
    let until = Engine.after kit.engine seconds_for_a_place in
    let said = match picked with
      | None -> Engine.ask kit.engine ~until (Protocol.place ~facts:shown.facts ~x ~y)
      | Some mark ->
        Result.map (fun (named : Protocol.named) -> picked, named.say)
          (Engine.ask kit.engine ~until (Protocol.named ~facts:shown.facts mark)) in
    match said with
    | Error trouble ->
      prerr_endline ("Design Studio could not ask what lies under a pin: " ^ Engine.words_of trouble);
      None
    | Ok (mark, words) ->
      let there = { Pins.mark; words } in
      (match Pins.lies_on kit.store pin there with
       | Ok () -> Jobs.forget kit.places name
       (* The store tells its own trouble. *)
       | Error (_ : string) -> ());
      Some there in
  Option.join (Jobs.ask kit.places name ~until act)

let known (kit : Kit.t) (design : Designs.t) ~until ({ place = { draft; frame; _ }; there; _ } as pin : Pins.t) =
  match there, pin.picture with
  | Some _, _ | None, None -> pin
  | None, Some original ->
    (match Store.read kit.store (fun db -> Drafts.find db ~design:design.name draft) with
     | Ok (Some draft) ->
       (match picture kit design draft frame with
        | Some shown when String.equal original shown.picture -> { pin with there = ask kit pin shown ~until }
        | Some _ | None -> pin)
     (* The store tells its own trouble. *)
     | Ok None | Error (_ : string) -> pin)

let of_one kit design pin = known kit design pin ~until:(soon kit)
let of_all kit design pins = List.map (known kit design ~until:(soon kit)) pins

module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Kit = Design_studio_kit
module Laws = Design_records_laws
module Store = Design_studio_store

open Result.Syntax

type state =
  | Drawn
  | Drawing
  | Not_drawn

type t = { draft : Drafts.t; state : state }

let state_text = function
  | Drawn -> "drawn"
  | Drawing -> "drawing"
  | Not_drawn -> "not_drawn"

let who = "operator"

let keep (kit : Kit.t) (design : Designs.t) ~call fresh =
  let call = { Drafts.who; hash = Bytes.name (Yojson.Safe.to_string (Yojson.Safe.sort (`Assoc call))) } in
  let* numbered = Store.write kit.store (fun db ->
      Drafts.keep db kit.names ~design:design.name ~now:(kit.now ()) call fresh) in
  let n = match numbered with Laws.Next n | Already n -> n in
  let* found = Store.read kit.store (fun db -> Drafts.find db ~design:design.name n) in
  let+ draft = Option.to_result found ~none:(Printf.sprintf "%s/%d was kept and is missing" design.name n) in
  let state = match Drawings.make kit.drawings { draft; brief = design.brief } ~fetch:true ~until:kit.until with
    | Ok _ -> Drawn
    | Error Drawings.Goes_on -> Drawing
    | Error (Records _ | Flawed _ | Unanswered _) -> Not_drawn in
  { draft; state }

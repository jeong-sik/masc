module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Judge = Design_studio_judge
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Store = Design_studio_store

open Result.Syntax

type trouble =
  | Unread
  | Gone
  | Other_frames
  | Unanswered of Engine.trouble

let edit (kit : Kit.t) (draft : Drafts.t) ~parent =
  let records = Store.read kit.store (fun db ->
      let* before = Drafts.find db ~design:draft.design parent in
      let+ change = Drafts.change db ~design:draft.design draft.n in
      before, change) in
  match records with
  (* The store tells its own trouble. *)
  | Error (_ : string) -> Error Unread
  | Ok (Some before, Some change) -> Ok (before, change)
  | Ok ((None, (Some _ | None)) | (Some _, None)) -> Error Gone

(* The drawings of both at the same frames. *)
let facts_of_both (before : Protocol.drawn) (after : Protocol.drawn) =
  List.filter_map (fun (shown : Protocol.shown) ->
      Option.map (fun (first : Protocol.shown) -> first.facts, shown.facts)
        (List.find_opt (fun (first : Protocol.shown) -> String.equal first.frame shown.frame) before.shown)) after.shown

let told (kit : Kit.t) (change : Drafts.change) ~(before : Drawings.made) ~(after : Drawings.made) =
  match List.split (facts_of_both before.drawn after.drawn) with
  | [], _ -> Error Other_frames
  | first, second ->
    let+ difference = Result.map_error (fun trouble -> Unanswered trouble)
        (Engine.ask ~drawn_by:after.maker kit.engine ~until:kit.until
           (Protocol.differ ~before:first ~after:second ~marks:change.marks)) in
    Judge.since ~before:before.drawn ~after:after.drawn ~edited:change.edited difference

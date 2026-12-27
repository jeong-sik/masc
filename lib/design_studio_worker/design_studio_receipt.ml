module Account = Design_studio_account
module Address = Design_studio_address
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Imports = Design_studio_imports
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply
module Store = Design_studio_store
module Tools = Design_studio_tools

(* The draft is kept. Nothing below may say that it is not. *)

let pictures (kit : Kit.t) address (drawn : Protocol.drawn) see =
  List.partition_map (fun (shown : Protocol.shown) ->
      match Drawings.file kit.drawings shown.glance with
      | Ok webp ->
        let instead = Printf.sprintf "The picture at %s finds no room here: %s" shown.frame
            (Tools.to_look ~frame:shown.frame [ address ]) in
        Either.Left (shown.frame, { Reply.webp; instead })
      | Error why -> Right (Printf.sprintf "The picture at %s %s." shown.frame why))
    (List.filter (fun (shown : Protocol.shown) -> List.mem shown.frame see) drawn.shown)

(* There can be no such page, or too many to draw all of them. *)
let not_there address (drawn : Protocol.drawn) see =
  let is_there frame = List.exists (fun (shown : Protocol.shown) -> String.equal shown.frame frame) drawn.shown in
  List.map (fun frame ->
      Printf.sprintf "There is no picture at %s. %s draws it, or says why not." frame
        (Tools.to_look ~frame [ address ]))
    (List.filter (fun frame -> not (is_there frame)) see)

let also_from (kit : Kit.t) (draft : Drafts.t) = match draft.parent with
  | None -> "", []
  | Some parent ->
    let address = Address.draft draft.design in
    let others = match Store.read kit.store (fun db -> Drafts.also_from db ~design:draft.design ~parent draft.n) with
      | Ok others -> others
      (* The store tells its own trouble, and the draft is kept. *)
      | Error (_ : string) -> [] in
    ", from " ^ address parent,
    (match others with
     | [] -> []
     | _ :: _ -> [ Printf.sprintf "Also from %s: %s." (address parent) (Reply.some (List.map address others)) ])

(* What was made elsewhere, in the words of the engine, and where all of it is. *)
let import (kit : Kit.t) (draft : Drafts.t) =
  match Store.read kit.store (fun db -> Imports.of_draft db ~design:draft.design draft.n) with
  | Ok None -> None
  (* The store tells its own trouble, and the draft is kept. *)
  | Error (_ : string) -> None
  | Ok (Some { source; told; lost; bytes = _ }) ->
    let read what = Tools.to_read (Kit.address draft) ~what in
    let whole = read Tools.Foundation_text in
    let losses = match lost with
      | [] -> []
      | _ :: _ -> [ "All that did not come along: " ^ read Losses ] in
    Some (
      ", read off " ^ Imports.called source,
      [ Reply.Long { title = None; text = String.concat "\n" told; from = 0; call = Fun.const whole };
        Lines (("The whole foundation: " ^ whole) :: losses) ])

let answer (kit : Kit.t) design (draft : Drafts.t) ~is_kept ~see ~remarks =
  let address = Kit.address draft in
  let account = Account.of_draft kit { design; draft; address } ~fetch:true in
  let from, others, told = match import kit draft with
    | Some (from, told) -> from, [], told
    | None -> let from, others = also_from kit draft in from, others, [] in
  let first = Printf.sprintf "%s %s%s" address is_kept from in
  let first, pictures, unseen = match Account.drawn account with
    | Ok drawn ->
      let pictures, unseen = pictures kit address drawn see in
      first ^ ", and drawn.", pictures, unseen @ not_there address drawn see
    | Error Goes_on ->
      Printf.sprintf "%s. %s." first (String.capitalize_ascii (fst (Account.not_drawn address Goes_on))), [], []
    | Error ((Records _ | Flawed _ | Unanswered _) as trouble) ->
      Printf.sprintf "%s, not drawn: %s." first (fst (Account.not_drawn address trouble)), [], [] in
  let lines = (first :: Reply.pictured (List.map fst pictures)) @ others @ remarks @ unseen in
  { Reply.parts = (Reply.Lines lines :: told) @ Account.short account; pictures = List.map snd pictures; files = [] }

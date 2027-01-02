module Account = Design_studio_account
module Address = Design_studio_address
module Designs = Design_studio_designs
module Drawings = Design_studio_drawings
module Kit = Design_studio_kit
module Pins = Design_studio_pins
module Projects = Design_studio_projects
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply
module Store = Design_studio_store
module Tools = Design_studio_tools

open Result.Syntax

let wrong why = Error (Reply.Wrong why)

let invite (kit : Kit.t) ~keeper ~design:name guest =
  let* design = Kit.entered kit ~keeper name in
  if not (String.equal design.owner keeper) then
    wrong (Printf.sprintf "%s is a design of %s: that Keeper lets others in, or the operator does." name design.owner)
  else
    let* became = Kit.down (Store.write kit.store (fun db -> Designs.invite db design guest ~now:(kit.now ()))) in
    match became with
    | Designs.Comes_in_now ->
      Ok (Reply.lines [
          Printf.sprintf "%s comes into %s now. Nobody told it so: ask it with masc_keeper_delegate, and give it the \
                          address of the draft and what to look for." guest name;
          Printf.sprintf "What it leaves on the pictures is here: %s" (Tools.to_read name ~what:Tools.Pins) ])
    | Came_in_before -> Ok (Reply.lines [ Printf.sprintf "%s comes into %s already." guest name ])
    | Taken_out ->
      wrong (Printf.sprintf "The operator took %s out of %s, so only the operator lets it in again." guest name)

let put_into (kit : Kit.t) ~keeper ~project designs =
  let now = kit.now () in
  let* put = Kit.down (Store.write kit.store (fun db ->
      let* doors = Masc_result_list.map (Kit.entered_in db ~keeper) designs in
      match Masc_result_list.iter Fun.id doors with
      | Error why -> Ok (Error why)
      | Ok () ->
        let+ () = Masc_result_list.iter (fun design ->
            Projects.put db ~design ~by:(Some keeper) ~now project) designs in
        Ok ())) in
  let+ () = put in
  Reply.lines (match project with
      | None -> [ Printf.sprintf "In no project now: %s." (Reply.some designs) ]
      | Some project ->
        [ Printf.sprintf "In the project %s now: %s." project (Reply.some designs);
          "All that is in it: " ^ Tools.to_read_project project ])

let at_frame address (drawn : Protocol.drawn) frame =
  let is_it (shown : Protocol.shown) = Option.fold ~none:true ~some:(String.equal shown.frame) frame in
  match List.find_opt is_it drawn.shown with
  | Some shown -> Ok shown
  | None ->
    let frames = List.map (fun (shown : Protocol.shown) -> shown.frame) drawn.shown in
    wrong (Printf.sprintf "%s is drawn at %s. Name one of these as frame." address (String.concat ", " frames))

(* A pin goes into the middle of its element. A part of that can lie beside the page, and no pin does. *)
let middle from size ~page = max 0 (min (page - 1) (int_of_float (from +. (size /. 2.))))

let leave (kit : Kit.t) ~keeper ({ draft = at; mark; frame; say } : Tools.remark) =
  let* design, draft = Kit.draft kit ~keeper at in
  let address = Kit.address draft in
  let* made = Result.map_error (Account.undone address ~so:"Nothing was left there")
      (Drawings.make kit.drawings { draft; brief = design.brief } ~fetch:true ~until:kit.until) in
  let* shown = at_frame address made.drawn frame in
  let* named = Kit.ask kit (Protocol.named ~facts:shown.facts mark) in
  let place = { Pins.draft = draft.n; frame = shown.frame; x = middle named.x named.width ~page:shown.width;
                y = middle named.y named.height ~page:shown.height } in
  let* pin = Kit.down (Pins.put kit.store ~design:design.name ~by:(A_keeper keeper) ~picture:(Some shown.picture)
                         ~picked:(Some mark) place say ~now:(kit.now ())) in
  let+ () = Kit.down (Pins.lies_on kit.store pin { mark = Some mark; words = named.say }) in
  Reply.lines [
    Printf.sprintf "Your words lie on %s, %s, at %s." (Address.element address mark) (Address.one_line named.say)
      shown.frame;
    Printf.sprintf "Whoever comes into the design reads them: %s" (Tools.to_read design.name ~what:Tools.Pins) ]

module Address = Design_studio_address
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Engine = Design_studio_engine
module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds
module Said = Design_studio_said
module Tools = Design_studio_tools
module Went_out = Design_studio_went_out

open Result.Syntax

let older count call = if count > 0 then [ Printf.sprintf "%d older ones: %s" count call ] else []

(* -- What people chose. -- *)

let most_chosen = 5

(* They begin the text of all choices, so a byte of the one is the same byte of
   the other. *)
let chosen (kit : Kit.t) =
  let+ all = Kit.records kit (Rounds.newest_taken ~most:max_int) in
  match List.take most_chosen all with
  | [] -> []
  | newest ->
    let text = Said.choices newest and call from = Tools.to_read_on ~what:Tools.Answers ~from () in
    [ Reply.Long { title = Some "What people chose, open to everybody:"; text; from = 0; call };
      Lines (older (List.length all - List.length newest) (call (String.length text + 1))) ]

(* -- The designs of the Keeper. -- *)

let most_designs = 20

let line db (design : Designs.t) =
  let+ newest = Drafts.newest_of db design.name in
  let newest = match newest with
    | Some n -> "newest " ^ Address.draft design.name n
    | None -> "no draft yet" in
  Reply.clipped (Printf.sprintf "  %s, %s: %s" design.name newest (Address.quoted design.brief))

let lines_before at text =
  String.fold_left (fun lines letter -> if Char.equal letter '\n' then lines + 1 else lines) 0 (String.sub text 0 at)

let entered (kit : Kit.t) ~keeper ~from =
  let+ lines, more = Kit.records kit (fun db ->
      let* designs = Designs.open_to db ~keeper in
      let further = List.drop from designs in
      let here = List.take most_designs further in
      let+ lines = Masc_result_list.map (line db) here in
      lines, List.length further - List.length here) in
  match lines with
  | [] when from > 0 -> [ Reply.Lines [ "You may enter no other designs." ] ]
  | [] -> [ Reply.Lines [ "You have no design yet. design_draw begins one." ] ]
  | _ :: _ ->
    let text = String.concat "\n" lines in
    (* The list goes on by the number of designs, wherever an answer ends. *)
    let call at = Tools.to_read_on ~from:(from + lines_before at text) () in
    [ Reply.Long { title = Some "The designs that you may enter:"; text; from = 0; call };
      Lines (older more (Tools.to_read_on ~from:(from + List.length lines) ())) ]

let answer (kit : Kit.t) ~guide ~keeper ~from =
  let* entered = entered kit ~keeper ~from in
  if from > 0 then Ok (Reply.only entered)
  else begin
    (* Whoever reads how to write a page is about to draw one. *)
    Engine.wake kit.engine;
    let* chosen = chosen kit in
    let+ went_out = Went_out.newest kit in
    Reply.only (chosen @ (Reply.Lines (went_out @ [ guide ]) :: entered))
  end

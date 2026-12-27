module Account = Design_studio_account
module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Carried = Design_studio_carried
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds
module Tools = Design_studio_tools
module Went_out = Design_studio_went_out

open Result.Syntax

let nothing = "Nothing went out"

let refused trouble =
  let said why = Printf.sprintf "%s. %s" nothing why in
  match Kit.refusal trouble with
  | Reply.Wrong why -> Reply.Wrong (said why)
  | Down why -> Down (said why)

(* -- What the engine gets. -- *)

(* The same draft, choice and print give the same bytes, so nothing here is
   about this call. *)
let story (draft : Drafts.t) chosen = [
  Printf.sprintf "Made of %s." (String.concat ", " (Kit.address draft :: Account.origin draft));
  (match chosen with
   | None -> "Nobody has chosen it."
   | Some { Rounds.round; who; at } ->
     Printf.sprintf "%s chose it in round %d, at %s." (Option.value who ~default:"Somebody") round
       (Time_codec.rfc3339_of_unix at)) ]

(* A release stays as it is, and the same draft is the same release. One that
   lacks a font would lack it for ever. *)
let drawing (kit : Kit.t) (design : Designs.t) draft =
  let address = Kit.address draft in
  let undone result = Result.map_error (Account.undone address ~so:nothing) result in
  let* { drawn; maker = _ } =
    undone (Drawings.make kit.drawings { draft; brief = design.brief } ~fetch:true ~until:kit.until) in
  if drawn.whole then
    let+ to_draw = undone (Drawings.to_draw kit.drawings draft) in
    to_draw, drawn
  else
    Error (Reply.Down (Printf.sprintf "%s: %s was drawn without something that it needs, such as a font, and its files \
                                       would lack that for ever. The same call fetches it again. Whoever may enter the \
                                       design reads what it is with %s."
                         nothing address (Tools.to_read address ~what:Tools.Report)))

(* The tar is read before anything is kept. Whoever asks again has it packed and
   written again, with the same bytes. That helps when the file is gone, and not
   when this program cannot read what is in it. *)
let packed (kit : Kit.t) (design : Designs.t) draft (plan : Releases.plan) =
  let* to_draw, drawn = drawing kit design draft in
  let question = Protocol.carry to_draw drawn ~name:design.name ~version:(Address.version plan.version)
      ~story:(story draft plan.chosen) ~print:plan.print in
  let* tar = match Kit.ask_for_long kit kit.tars question with
    | None -> Error (Reply.Down (nothing ^ " yet: its files are still being packed. Send the same call again."))
    | Some answer -> Result.map_error refused answer in
  let unread why = Printf.sprintf "%s: what the engine packed cannot be read: %s." nothing why in
  let* tar = Result.map_error (fun why ->
      Reply.Down (Printf.sprintf "%s Send the same call again. If that says the same, tell the operator."
                    (unread ("the tar " ^ why))))
      (Drawings.file kit.drawings tar) in
  let+ carried = Result.map_error (fun why -> Reply.only_the_operator (unread why))
      (Carried.read ~design:design.name tar) in
  tar, carried

(* -- What the Keeper hears. -- *)

let is_out (release : Releases.t) (plan : Releases.plan) =
  let address = Releases.address release in
  match plan.since with
  | None -> [ Printf.sprintf "%s is out, the first release of %s." address release.design ]
  | Some (last, { gone; promised; added; changed }) ->
    let told what = function
      | [] -> []
      | names -> [ Printf.sprintf "  %s: %s" what (Reply.some names) ] in
    Printf.sprintf "%s is out, a %s release after %s:" address (Releases.kind_text plan.kind) (Releases.address last)
    :: told "gone" gone @ told "promised now" promised @ told "new" added @ told "otherwise" changed

let give (kit : Kit.t) ~keeper design draft note (plan : Releases.plan) =
  let* (tar, (_ : Carried.t)) as files = packed kit design draft plan in
  let* kept = Kit.down (
      let* name = Bytes.put kit.kept tar in
      Releases.keep kit.store kit.names kit.kept draft plan ~tar:name ~bytes:(String.length tar) ~note ~who:keeper
        ~now:(kit.now ())) in
  match kept with
  | Some release -> Ok (Went_out.handed_over release files (is_out release plan))
  | None ->
    Error (Reply.Down (nothing ^ ": somebody released or chose something at the same moment. Send the same call again."))

let answer (kit : Kit.t) ~keeper ({ draft; print; note } : Tools.release) =
  let* design, draft = Kit.to_give_out kit ~keeper draft in
  let* next = Kit.records kit (fun db -> Releases.next db kit.names kit.kept draft ~print) in
  match next with
  | Releases.Goes_out plan -> give kit ~keeper design draft note plan
  | There_already release ->
    let+ files = Went_out.carried kit release in
    Went_out.handed_over release files
      [ Printf.sprintf "%s is out already, and nothing in %s is otherwise." (Releases.address release)
          (Kit.address draft) ]

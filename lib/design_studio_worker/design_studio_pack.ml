module Account = Design_studio_account
module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Carried = Design_studio_carried
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Kit = Design_studio_kit
module Pieces = Design_studio_pieces
module Protocol = Design_studio_protocol
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds
module Tools = Design_studio_tools
module Went_out = Design_studio_went_out

open Result.Syntax

let nothing = "Nothing went out"

(* -- What it would go out as. -- *)

let pieces (kit : Kit.t) (draft : Drafts.t) chosen ~or_else =
  let* words = Kit.words kit draft in
  let+ pages =
    match Engine.ask kit.engine ~until:kit.until (Protocol.page_files ~sheet:words.sheet ~parts:words.parts) with
    | Ok files -> Ok files
    | Error trouble -> or_else trouble in
  Pieces.of_a_draft words ~pages ~frames:draft.frames ~round:(Releases.round_of chosen)

(* What went out before pages had names can hold what is none, and it went out
   as one file. *)
let of_the_last trouble = match Kit.remedy trouble with
  | Kit.Another_text (_ : Protocol.no) -> Ok [ "page.html" ]
  | Another_try | The_operator -> Error (Kit.refusal trouble)

(* The records wait for no engine, so it is asked after they were read. Whether
   something came in between is seen when the release is kept. *)
let next (kit : Kit.t) (draft : Drafts.t) =
  let undone trouble = Error (Account.undone (Kit.address draft) ~so:nothing (Drawings.Unanswered trouble)) in
  let* (standing : Releases.standing) = Kit.records kit (fun db -> Releases.standing db kit.names draft) in
  match standing.out_as with
  | Some release -> Ok (Releases.There_already release)
  | None ->
    let* now = pieces kit draft standing.chosen ~or_else:undone in
    let* was = match standing.last with
      | None -> Ok None
      | Some (last, draft) ->
        Result.map (fun pieces -> Some (last, pieces)) (pieces kit draft last.chosen ~or_else:of_the_last) in
    Kit.down (Releases.next standing ~was ~now)

(* -- What the engine gets. -- *)

(* The same draft and the same choice give the same bytes, so nothing here is
   about this call. The files go anywhere, so no account is in them. *)
let story (draft : Drafts.t) chosen = [
  Printf.sprintf "Made of %s." (String.concat ", " (Kit.address draft :: Account.origin draft));
  (match chosen with
   | None -> "Nobody has chosen it."
   | Some { Rounds.round; at; who = _ } ->
     Printf.sprintf "Somebody chose it in round %d, at %s." round (Time_codec.rfc3339_of_unix at)) ]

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
      ~story:(story draft plan.standing.chosen) in
  let* tar = match Kit.ask_for_long kit kit.tars question with
    | None -> Error (Reply.Down (nothing ^ " yet: its files are still being packed. Send the same call again."))
    | Some answer -> Result.map_error Kit.refusal answer in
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
      Releases.keep kit.store kit.names draft plan ~tar:name ~bytes:(String.length tar) ~note ~who:keeper
        ~now:(kit.now ())) in
  match kept with
  | Some release -> Ok (Went_out.handed_over release files (is_out release plan))
  | None ->
    Error (Reply.Down (nothing ^ ": somebody released or chose something at the same moment. Send the same call again."))

let answer (kit : Kit.t) ~keeper ({ draft; note } : Tools.release) =
  let* design, draft = Kit.to_give_out kit ~keeper draft in
  let* next = next kit draft in
  match next with
  | Releases.Goes_out plan -> give kit ~keeper design draft note plan
  | There_already release ->
    let+ files = Went_out.carried kit release in
    Went_out.handed_over release files
      [ Printf.sprintf "%s is out already, and nothing in %s is otherwise." (Releases.address release)
          (Kit.address draft) ]

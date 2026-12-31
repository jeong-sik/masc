module Account = Design_studio_account
module Address = Design_studio_address
module Board = Design_studio_board
module Bytes = Design_studio_bytes
module Carried = Design_studio_carried
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds
module Tools = Design_studio_tools
module Went_out = Design_studio_went_out

open Result.Syntax

type trouble =
  | Not_drawn of Drawings.trouble
  | Not_whole
  | Being_packed
  | Not_packed of Engine.trouble
  | Gone of string
  | Unreadable of string

type t = { tar : string; bytes : string; carried : Carried.t }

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
  let undrawn result = Result.map_error (fun why -> Not_drawn why) result in
  let* { drawn; maker = _ } =
    undrawn (Drawings.make kit.drawings { draft; brief = design.brief } ~fetch:true ~until:kit.until) in
  if drawn.whole then
    let+ to_draw = undrawn (Drawings.to_draw kit.drawings draft) in
    to_draw, drawn
  else Error Not_whole

(* The tar is read before anything is kept. One that is gone or cannot be read is
   forgotten, so whoever asks again has it packed and written again, with the same
   bytes. That helps when the file is gone, and not when this program cannot read
   what is in it. *)
let packed (kit : Kit.t) (design : Designs.t) draft ~version ~chosen =
  let* to_draw, drawn = drawing kit design draft in
  let question = Protocol.carry to_draw drawn ~name:design.name ~version:(Option.map Address.version version)
      ~story:(story draft chosen) in
  let* tar = match Kit.ask_for_long kit kit.tars question with
    | None -> Error Being_packed
    | Some answer -> Result.map_error (fun why -> Not_packed why) answer in
  let read =
    let* bytes = Result.map_error (fun why -> Gone why) (Drawings.file kit.drawings tar) in
    let+ carried = Result.map_error (fun why -> Unreadable why) (Carried.read ~design:design.name bytes) in
    { tar; bytes; carried } in
  if Result.is_error read then Kit.forget kit.tars question;
  read

(* -- What the Keeper hears. -- *)

let nothing = "Nothing went out"

let refusal address trouble =
  let unread why = Printf.sprintf "%s: what the engine packed cannot be read: %s." nothing why in
  match trouble with
  | Not_drawn why -> Account.undone address ~so:nothing why
  | Not_whole ->
    Reply.Down (Printf.sprintf "%s: %s was drawn without something that it needs, such as a font, and its files \
                                would lack that for ever. The same call fetches it again. Whoever may enter the \
                                design reads what it is with %s."
                  nothing address (Tools.to_read address ~what:Tools.Report))
  | Being_packed -> Down (nothing ^ " yet: its files are still being packed. Send the same call again.")
  | Not_packed why -> Kit.refusal why
  | Gone why ->
    Down (Printf.sprintf "%s Send the same call again. If that says the same, tell the operator."
            (unread ("the tar " ^ why)))
  | Unreadable why -> Reply.only_the_operator (unread why)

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
  let* { tar = _; bytes; carried } =
    Result.map_error (refusal (Kit.address draft))
      (packed kit design draft ~version:(Some plan.version) ~chosen:plan.chosen) in
  let* kept = Kit.down (
      let* name = Bytes.put kit.kept bytes in
      Releases.keep kit.store kit.names kit.kept draft plan ~tar:name ~bytes:(String.length bytes) ~note ~who:keeper
        ~now:(kit.now ())) in
  match kept with
  | Some release -> Ok (Went_out.handed_over release (bytes, carried) (is_out release plan))
  | None ->
    Error (Reply.Down (nothing ^ ": somebody released or chose something at the same moment. Send the same call again."))

let answer (kit : Kit.t) ~keeper ({ draft; note } : Tools.release) =
  let* design, draft = Kit.to_give_out kit ~keeper draft in
  let* next = Kit.records kit (fun db -> Releases.next db kit.names kit.kept draft) in
  match next with
  | Releases.Goes_out plan -> give kit ~keeper design draft note plan
  | There_already release ->
    let+ files = Went_out.carried kit release in
    Went_out.handed_over release files
      [ Printf.sprintf "%s is out already, and nothing in %s is otherwise." (Releases.address release)
          (Kit.address draft) ]

(* -- What a person hears. -- *)

let goes_on = function
  | Not_drawn (Drawings.Goes_on | Unanswered (Engine.Starting | Not_yet))
  | Being_packed
  | Not_packed (Engine.Starting | Not_yet) -> true
  | Not_drawn (Drawings.Records _ | Flawed _
              | Unanswered (Engine.Not_here _ | Refused _ | Took_too_long _ | Broke_off _ | Maker_changed
                           | Another_build _))
  | Not_whole
  | Not_packed (Engine.Not_here _ | Refused _ | Took_too_long _ | Broke_off _ | Maker_changed | Another_build _)
  | Gone _
  | Unreadable _ -> false

let message trouble =
  let noted why say =
    prerr_endline ("Design Studio could not give the files of a draft: " ^ why);
    say in
  match trouble with
  | Not_drawn (Drawings.Records why) -> noted why "저장된 글을 읽지 못했습니다."
  | Not_drawn (Flawed _ | Unanswered _ | Goes_on as why) -> "시안을 그리지 못했습니다. " ^ Board.why_not why
  | Not_whole -> "글꼴처럼 시안에 필요한 것을 받지 못했습니다. 다시 시도해 주세요."
  | Being_packed -> "아직 묶고 있습니다."
  | Not_packed why ->
    (match Kit.remedy why with
     | Another_try -> "파일을 묶지 못했습니다. 다시 시도해 주세요."
     (* To try again changes nothing. *)
     | Another_text _ | The_operator -> "파일을 묶지 못했습니다. " ^ Board.of_the_engine why)
  | Gone why -> noted ("the tar " ^ why) "묶은 파일을 읽지 못했습니다. 다시 시도해 주세요."
  | Unreadable why -> noted why "묶은 파일을 읽지 못했습니다. 까닭은 서버 기록에 있습니다."

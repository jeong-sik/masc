module Address = Design_studio_address
module Board = Design_studio_board
module By_a_person = Design_studio_by_a_person
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Exports = Design_studio_exports
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Store = Design_studio_store
module Words = Design_studio_words

open Result.Syntax

type change =
  | Give of { frame : string; given : Yojson.Safe.t; mark : string; every : bool; only : Protocol.widths option }
  | Move of { mark : string; where : Protocol.where; beside : string }

type asked = { design : string; draft : int; changes : change list }

let fields = Argument_shape.(
    let mark = checked Address.mark_of_text text in
    let widths = closed (
        that (function
            | { Protocol.from = None; below = None } -> Error "must say from or below which width"
            | widths -> Ok widths)
          (let+ from = may "from" count and+ below = may "below" count in { Protocol.from; below })) in
    let change = by_kind [
        "give", (let+ mark = need "mark" mark and+ frame = need "frame" text and+ given = need "given" (by_name anything)
                 and+ every = need "every" flag and+ only = may "only" widths in
                 Give { frame; given = `Assoc given; mark; every; only });
        "move", (let+ mark = need "mark" mark and+ where = need "where" Exports.where and+ beside = need "of" mark in
                 Move { mark; where; beside }) ] in
    let+ design = need "design" Exports.of_a_design and+ draft = need "draft" (whole ~least:1 ~most:largest)
    and+ changes = need "changes" (many change) in
    { design; draft; changes })

type trouble =
  | No_draft
  | No_frame
  | Cannot_be_drawn
  | Not_applied
  | Nothing_new
  | No_answer of Engine.trouble
  | Records

let message = function
  | No_draft -> "그런 시안이 없습니다."
  | No_frame -> "이 크기로 그린 화면이 없습니다."
  | Cannot_be_drawn -> "이 시안을 그리지 못해 고칠 수 없습니다."
  | Not_applied -> "이 요소에는 그 값을 넣을 수 없습니다. 다른 값으로 바꿔 주세요."
  | Nothing_new -> "바뀐 내용이 없습니다."
  | No_answer (Starting | Not_yet) -> "아직 그리고 있습니다. 잠시 뒤에 다시 시도해 주세요."
  | No_answer (Refused _ | Not_here _ | Took_too_long _ | Broke_off _ | Maker_changed | Another_build _ as trouble) ->
    (match Kit.remedy trouble with
     (* To try again changes nothing. *)
     | The_operator -> "고친 모습을 그리지 못했습니다. " ^ Board.of_the_engine trouble
     | Another_try | Another_text _ -> "지금은 고친 모습을 그리지 못합니다. 잠시 뒤에 다시 시도해 주세요.")
  | Records -> "저장된 기록을 읽거나 쓰지 못했습니다."

(* -- What goes wrong. The person reads a sentence, and the log has the rest. -- *)

let noted why trouble =
  prerr_endline ("Design Studio could not change a draft by hand: " ^ why);
  trouble

let records result = Result.map_error (fun why -> noted why Records) result

let engine_trouble trouble =
  noted (Engine.words_of trouble)
    (match Kit.remedy trouble with
     | Another_text _ -> Not_applied
     | Another_try | The_operator -> No_answer trouble)

let answered result = Result.map_error engine_trouble result

let drawing_trouble = function
  | Drawings.Records why -> noted why Records
  | Flawed _ -> Cannot_be_drawn
  | Unanswered trouble -> engine_trouble trouble
  | Goes_on -> No_answer Not_yet

(* -- What is asked, with the drawing that it speaks of. -- *)

type held = { design : Designs.t; draft : Drafts.t; made : Drawings.made; edits : Protocol.edit list }

let at_frame (made : Drawings.made) frame =
  Option.to_result ~none:No_frame
    (List.find_opt (fun (shown : Protocol.shown) -> String.equal shown.frame frame) made.drawn.shown)

let edit_of made = function
  | Move { mark; where; beside } -> Ok (Protocol.Move { mark; where; beside })
  | Give { frame; given; mark; every; only } ->
    let+ shown = at_frame made frame in
    Protocol.Give { given; mark; facts = shown.facts; every; only }

let held (kit : Kit.t) ({ design; draft; changes } : asked) =
  let* found = records (Store.read kit.store (fun db ->
      let* found = Designs.find db design in
      match found with
      | None -> Ok None
      | Some design ->
        let+ draft = Drafts.find db ~design:design.name draft in
        Option.map (fun draft -> design, draft) draft)) in
  let* design, draft = Option.to_result found ~none:No_draft in
  let* engine = answered (Engine.name kit.engine ~until:kit.until) in
  let* made = Result.map_error drawing_trouble
      (Drawings.by_engine kit.drawings { draft; brief = design.brief } ~engine ~until:kit.until) in
  let+ edits = Masc_result_list.map (edit_of made) changes in
  { design; draft; made; edits }

let preview (kit : Kit.t) asked ~frame =
  let* { draft; made; edits; design = _ } = held kit asked in
  let* shown = at_frame made frame in
  let* drawing = Result.map_error drawing_trouble (Drawings.to_draw kit.drawings draft) in
  answered (Engine.ask ~drawn_by:made.maker kit.engine ~until:kit.until
              (Protocol.tried drawing ~frame ~facts:shown.facts edits))

let apply (kit : Kit.t) asked ~note =
  let* { design; draft = parent; made; edits } = held kit asked in
  let* words = records (Words.get kit.kept parent.words) in
  let* edited = answered (Engine.ask ~drawn_by:made.maker kit.engine ~until:kit.until
                            (Protocol.edit ~sheet:words.sheet ~parts:words.parts ~decided:None edits)) in
  let put text = records (Bytes.put kit.kept text) in
  let* sheet = put edited.sheet in
  let* parts = Masc_result_list.map (fun (part, markup) ->
      let+ markup = put markup in { Words.part; markup }) edited.parts in
  let now = { words with sheet; parts } in
  if now = words then Error Nothing_new
  else
    let* name = records (Words.put kit.kept now) in
    let call = [ "tool", `String "hand_apply"; "draft", `Int parent.n; "words", `String name; "note", `String note ] in
    let change = { Drafts.marks = Some edited.marks; edited = edited.touched; stayed = [] } in
    records (By_a_person.keep kit design ~call {
        came_from = Some (parent.n, change); took = []; wears = parent.wears; words = name; frames = parent.frames;
        note; read_off = None })

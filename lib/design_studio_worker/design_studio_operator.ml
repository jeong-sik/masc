module Board = Design_studio_board
module Address = Design_studio_address
module By_a_person = Design_studio_by_a_person
module Bytes = Design_studio_bytes
module Carried = Design_studio_carried
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Exports = Design_studio_exports
module Flows = Design_studio_flows
module Foundation = Design_studio_foundation
module Hand = Design_studio_hand
module Kit = Design_studio_kit
module Links = Design_studio_links
module Mix = Design_studio_mix
module Pack = Design_studio_pack
module Pins = Design_studio_pins
module Places = Design_studio_places
module Ports = Design_studio_ports
module Projects = Design_studio_projects
module Protocol = Design_studio_protocol
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds
module S = Mcp_protocol.Mcp_types
module Store = Design_studio_store
module Words = Design_studio_words

open Result.Syntax

(* -- What can be asked. -- *)

type comparison_side = { draft : int; render : string }

(* A picture or the archive of a release or of a draft, by the name of its bytes.
   [most] is for one file out of an archive. *)
type wanted = { sha : string; from : int; most : int option }

type reading =
  | Flows of { design : string; draft : int; before : int option }
  | Flow of { design : string; draft : int; name : string; revision : int }
  | Front of { from : int }
  | Project of { project : string }
  | Design of { design : string; from : int }
  | Release_files of { design : string; tar : string }
  | Code of { design : string; draft : int }
  | Pictures of wanted list
  | Page of { design : string; draft : int; from : int }
  | Elements of { design : string; draft : int; frame : string; picture : string }
  | Sources of { design : string; draft : int; mark : string }
  | Compare of { design : string; frame : string; before : comparison_side; after : comparison_side }
  | Foundation of Mix.parent_pin
  | Mix_preview of Mix.mix_request
  | Hand_preview of { asked : Hand.asked; frame : string }
  | Check_case of { design : string; frame : string; side : comparison_side; case : Protocol.change * string option }

type act =
  | Save_flow of Flows.save
  | Pin of { design : string; place : Pins.place; picture : string option; picked : string option; say : string }
  | Unpin of { design : string; id : int }
  | Implementation of { design : string; draft : int; previous : Links.t option; url : Links.t option }
  | Set_sources of { design : string; draft : int; frame : string; picture : string; mark : string;
                     revision : int; next : Links.sources }
  | Reader of { design : string; keeper : string; enabled : bool }
  | Let_in of { project : string; keeper : string }
  | Arrange of { project : string; was : string option; into : string list; out : string list }
  | Mix_apply of Mix.mix_request
  | Hand_apply of { asked : Hand.asked; note : string }

type asked =
  | Read of reading
  | Do of act

let kinds = Argument_shape.(
    let reads fields = let+ reading = fields in Read reading in
    let does fields = let+ act = fields in Do act in
    let from key = let+ from = may key count in Option.value from ~default:0 in
    let design = need "design" Exports.of_a_design and from_one = whole ~least:1 ~most:largest in
    let a_mark = checked Address.mark_of_text text in
    let mark = need "mark" a_mark in
    let place = let+ draft = need "draft" from_one and+ frame = need "frame" text and+ x = need "x" count
      and+ y = need "y" count in
      { Pins.draft; frame; x; y } in
    let side = closed (let+ draft = need "draft" from_one and+ render = need "render" Words.sha in { draft; render }) in
    let amend_entry = closed (let+ name = need "name" text and+ value = need "value" text in name, value) in
    let mix_fields =
      that
        (fun (design, base_draft, base_render, donor_design, donor_draft, donor_render, facets, amend, note) ->
           let facets = Option.value facets ~default:[] in
           let amend = Option.value amend ~default:[] in
           let base = { Mix.design; draft = base_draft; render = base_render } in
           match donor_design, donor_draft, donor_render with
           | None, None, None ->
             if facets <> [] then Error "facets require donor_draft and donor_render"
             else Ok { Mix.base; donor = None; facets; amend; note }
           | (Some _ | None) as donor_design, Some donor_draft, Some donor_render ->
             let donor =
               { Mix.design = Option.value donor_design ~default:design; draft = donor_draft; render = donor_render }
             in
             Ok { Mix.base; donor = Some donor; facets; amend; note }
           | Some _, None, None
           | (Some _ | None), Some _, None
           | (Some _ | None), None, Some _ ->
             Error "donor_draft and donor_render must be sent together")
        (let+ design = design
         and+ base_draft = need "base_draft" from_one
         and+ base_render = need "base_render" text
         and+ donor_design = may "donor_design" Exports.of_a_design
         and+ donor_draft = may "donor_draft" from_one
         and+ donor_render = may "donor_render" text
         and+ facets = may "facets" (many Foundation.facet)
         and+ amend = may "amend" (many amend_entry)
         and+ note = Exports.note in
         design, base_draft, base_render, donor_design, donor_draft, donor_render, facets, amend, note) in [
      "board", reads (let+ from = from "offset" in Front { from });
      "project", reads (let+ project = need "project" Projects.name in Project { project });
      "design", reads (let+ design = design and+ from = from "offset" in Design { design; from });
      "flows", reads (let+ design = design and+ draft = need "draft" from_one
                      and+ before = may "before" from_one in Flows { design; draft; before });
      "flow", reads (let+ design = design and+ draft = need "draft" from_one
                    and+ name = need "name" Flows.name and+ revision = need "revision" from_one in
                    Flow { design; draft; name; revision });
      "save_flow", does (let+ change = Flows.fields in Save_flow change);
      "release_files", reads (let+ design = design and+ tar = need "tar" Words.sha in Release_files { design; tar });
      "code", reads (let+ design = design and+ draft = need "draft" from_one in Code { design; draft });
      "pictures", reads (
          let wanted = closed (
              let+ sha = need "sha" Words.sha and+ from = from "from" and+ most = may "most" from_one in
              { sha; from; most }) in
          let+ asked = need "of" (many ~least:1 wanted) in Pictures asked);
      "page", reads (let+ design = design and+ draft = need "draft" from_one and+ from = from "from" in
                     Page { design; draft; from });
      "elements", reads (let+ design = design and+ draft = need "draft" from_one and+ frame = need "frame" text
                         and+ picture = need "picture" Words.sha in Elements { design; draft; frame; picture });
      "element_sources", reads (let+ design = design and+ draft = need "draft" from_one and+ mark = mark in
                                Sources { design; draft; mark });
      "compare", reads (let+ design = design and+ frame = need "frame" text
                        and+ before = need "before" side and+ after = need "after" side in
                        Compare { design; frame; before; after });
      "foundation", reads (let+ design = design and+ draft = need "draft" from_one and+ render = need "render" text in
                           Foundation { Mix.design; draft; render });
      "mix_preview", reads (let+ req = mix_fields in Mix_preview req);
      "hand_preview", reads (let+ asked = Hand.fields and+ frame = need "frame" text in Hand_preview { asked; frame });
      "check_case", reads (let+ design = design and+ frame = need "frame" text
                           and+ side = need "side" side and+ case = need "case" Exports.case in
                           Check_case { design; frame; side; case });
      "pin", does (let+ design = design and+ place = place and+ picture = may "picture" Words.sha
                   and+ picked = may "picked" a_mark and+ say = need "say" text in
                   Pin { design; place; picture; picked; say });
      "unpin", does (let+ design = design and+ id = need "id" from_one in Unpin { design; id });
      "implementation", does (let+ design = design and+ draft = need "draft" from_one
                              and+ previous = may "previous" Links.url and+ url = need "url" Links.url in
                              Implementation { design; draft; previous; url = Some url });
      "unlink_implementation", does (let+ design = design and+ draft = need "draft" from_one
                                     and+ previous = need "previous" Links.url in
                                     Implementation { design; draft; previous = Some previous; url = None });
      "set_element_sources", does (
          let+ design = design and+ draft = need "draft" from_one and+ frame = need "frame" text
          and+ picture = need "picture" Words.sha and+ mark = mark
          and+ revision = need "revision" count and+ next = need "next" Links.sources in
          Set_sources { design; draft; frame; picture; mark; revision; next });
      "reader", does (let+ design = design and+ keeper = need "keeper" Exports.a_keeper and+ enabled = need "enabled" flag in
                      Reader { design; keeper; enabled });
      "let_in", does (let+ project = need "project" Projects.name and+ keeper = need "keeper" Exports.a_keeper in
                      Let_in { project; keeper });
      "arrange", does (
          let designs = many Exports.of_a_design in
          let+ project = need "project" Projects.name and+ was = may "was" Projects.name
          and+ into = need "into" designs and+ out = need "out" designs in
          Arrange { project; was; into; out });
      "mix_apply", does (let+ req = mix_fields in Mix_apply req);
      "hand_apply", does (let+ asked = Hand.fields and+ note = Exports.note in Hand_apply { asked; note }) ])

let action = Argument_shape.(closed (need "action" (by_kind kinds)))

let tool =
  Ports.tool Lane_addon_call_context.operator_tool
    "Read designs and measured elements, put designs into projects, change a draft by hand, manage implementation and \
     element links, leave notes or let a Keeper in."
    (Argument_shape.schema action)

(* -- What is answered. A person reads the refusals. -- *)

type code =
  | Invalid
  | Missing
  | Unavailable

let code_text = function
  | Invalid -> "invalid"
  | Missing -> "missing"
  | Unavailable -> "unavailable"

type refusal = { code : code; message : string }

let refused code message = Error { code; message }

(* What this machine says of its trouble goes to stderr. The store does that itself. *)
let unavailable message = Result.map_error (fun (_ : string) -> { code = Unavailable; message })
let was_read reading = unavailable "저장된 기록을 읽지 못했습니다." reading
let was_written writing = unavailable "저장하지 못했습니다." writing

let found (kit : Kit.t) find ~none =
  let* found = was_read (Store.read kit.store find) in
  Option.to_result found ~none:{ code = Missing; message = none }

let design_called kit name = found kit (fun db -> Designs.find db name) ~none:"그런 디자인이 없습니다."

(* -- Pictures, the page that they show, and the files for whoever builds with a design. -- *)

(* Four letters of base64 are three bytes. *)
let longest_piece = 1024 * 1024
let bytes_of_a_piece = longest_piece / 4 * 3

(* A dozen pictures of the usual size. Whoever calls meanwhile waits for the
   answer that is being made. *)
let bytes_together = bytes_of_a_piece / 3 * 2

type piece = { sha : string; media : string; bytes : string; from : int; whole : int }

let shown sha ~none kept =
  Result.map_error (fun why ->
      prerr_endline (Printf.sprintf "Design Studio cannot show %s: it %s" sha why);
      { code = Missing; message = none }) kept

let piece sha media bytes ~from ~whole : (piece, refusal) result =
  if from >= whole then refused Invalid "파일은 그 앞에서 끝납니다." else Ok { sha; media; bytes; from; whole }

let piece_json { sha; media; bytes; from; whole } : Yojson.Safe.t =
  let next = from + String.length bytes in
  `Assoc ([ "sha", `String sha; "type", `String media; "bytes", `Int whole; "from", `Int from;
            "base64", `String (Base64.encode_string bytes) ]
          @ if next < whole then [ "next", `Int next ] else [])

let piece_of sha media bytes ~from =
  let whole = String.length bytes in
  let from = Int.min from whole in
  piece sha media (String.sub bytes from (Int.min bytes_of_a_piece (whole - from))) ~from ~whole

let picture (kit : Kit.t) sha ~from =
  let* bytes = match Drawings.file kit.drawings sha with
    | Ok bytes -> Ok bytes
    (* What a person was shown is kept, also when the drawings are thrown away. *)
    | Error (_ : string) ->
      shown sha ~none:"그 그림을 읽지 못했습니다. Keeper가 시안을 다시 보면 다시 그립니다." (Bytes.get kit.kept sha) in
  match Image_format.of_bytes bytes with
  | None -> refused Invalid "그림이 아닙니다."
  | Some format -> piece_of sha (Image_format.wire_mime format) bytes ~from

(* Only the two requests that answer this read the entire archive. File names
   never become paths on the host. The board checks the selected bytes against
   this index. *)
let listed tar bytes ({ files; begins; story = _; lost = _ } : Carried.t) : Yojson.Safe.t =
  let describe ({ path; offset; contents } : Carried.file) =
    `Assoc [ "path", `String path; "from", `Int offset; "bytes", `Int (String.length contents);
             "sha", `String (Bytes.name contents); "text", `Bool (Carried.is_text contents) ] in
  `Assoc ([ "tar", `String tar; "bytes", `Int (String.length bytes); "files", `List (List.map describe files) ]
          @ Option.to_list (Option.map (fun begins -> "begin", begins) begins))

let release_files (kit : Kit.t) ~design ~tar =
  let* went_out = was_read (Store.read kit.store (fun db -> Releases.has_tar ~design db tar)) in
  if not went_out then refused Missing "이 디자인에서 내보낸 파일 묶음이 아닙니다."
  else
    let* bytes = shown tar ~none:"내보낸 파일을 읽지 못했습니다." (Bytes.get kit.kept tar) in
    let+ carried = shown tar ~none:"발행한 파일 목록을 읽지 못했습니다." (Carried.read ~design bytes) in
    listed tar bytes carried

(* This only reads: nobody else is to hear that a person takes the code of a
   draft, so it goes out as no release. While it is packed there is none yet, and
   the board asks again. *)
let code (kit : Kit.t) name n : (Yojson.Safe.t, refusal) result =
  let* design = design_called kit name in
  let* draft = found kit (fun db -> Drafts.find db ~design:name n) ~none:"그런 시안이 없습니다." in
  let* chosen = was_read (Store.read kit.store (fun db -> Rounds.choice db ~design:name n)) in
  let answer code = Ok (`Assoc [ "code", code ]) in
  match Pack.packed kit design draft ~version:None ~chosen with
  | Ok { tar; bytes; carried } -> answer (listed tar bytes carried)
  | Error why when Pack.goes_on why -> answer `Null
  | Error why -> refused Unavailable (Pack.message why)

(* The files of a release are kept. Those of a draft can be packed again, so they
   lie among the drawings. *)
let archive (kit : Kit.t) sha =
  let+ went_out = was_read (Store.read kit.store (fun db -> Releases.has_tar db sha)) in
  if went_out then Some (Bytes.part kit.kept sha)
  else match Drawings.part kit.drawings sha ~from:0 ~most:Carried.block with
    | Ok (start, (_ : int)) when Carried.is_one start -> Some (Drawings.part kit.drawings sha)
    | Ok _ | Error (_ : string) -> None

(* The last piece of a single file ends before the padding in the archive. *)
let tar sha part ~from ~most =
  let most = Int.min bytes_of_a_piece (Option.value most ~default:bytes_of_a_piece) in
  let* bytes, whole = shown sha ~none:"내보낸 파일을 읽지 못했습니다." (part ~from ~most) in
  piece sha Carried.media bytes ~from ~whole

let file (kit : Kit.t) sha ~from ~most =
  let* archive = archive kit sha in
  match archive, most with
  | Some part, _ -> tar sha part ~from ~most
  | None, None -> picture kit sha ~from
  (* Only a tar is read by ranges. That of a draft can be thrown away while
     somebody still has its list of files open. *)
  | None, Some _ -> refused Missing "코드 묶음이 지워졌습니다. 「코드 받기」를 닫고 다시 열어 주세요."

(* In the order asked, as many as have room together. The first always has, so
   whoever asks again for the others comes to an end. One that cannot be read
   does not hold back those beside it. *)
let files kit asked : Yojson.Safe.t =
  let rec take taken : wanted list -> Yojson.Safe.t list = function
    | [] -> []
    | { sha; from; most } :: rest ->
      match file kit sha ~from ~most with
      | Error { code = _; message } -> `Assoc [ "sha", `String sha; "say", `String message ] :: take taken rest
      | Ok { bytes; _ } when taken > 0 && taken + String.length bytes > bytes_together -> []
      | Ok piece -> piece_json piece :: take (taken + String.length piece.bytes) rest in
  `Assoc [ "pictures", `List (take 0 asked) ]

(* Asked for by the draft: whoever has only the name of some bytes gets a picture. *)
let page (kit : Kit.t) name n ~from =
  let* design = design_called kit name in
  let* draft = found kit (fun db -> Drafts.find db ~design:name n) ~none:"그런 시안이 없습니다." in
  match Drawings.latest kit.drawings { draft; brief = design.brief } with
  | None -> refused Missing "지금은 이 시안의 페이지가 없습니다."
  | Some { drawn = { page; _ }; maker = _ } ->
    let* bytes = shown page ~none:"그 페이지를 읽지 못했습니다." (Drawings.file kit.drawings page) in
    piece_of page "text/html" bytes ~from

(* A vote can keep a picture long after its measurements are gone. Never
   project the measurements of a newer drawing onto that picture. *)
let elements (kit : Kit.t) name ~draft ~frame picture =
  let* design = design_called kit name in
  let* draft = found kit (fun db -> Drafts.find db ~design:name draft) ~none:"그런 시안이 없습니다." in
  match Places.picture kit design draft frame with
  | None -> refused Missing "이 화면의 측정값이 없습니다."
  | Some shown when not (String.equal shown.picture picture) ->
    refused Missing "지금 보는 그림과 측정한 그림이 다릅니다."
  | Some shown ->
    (match Engine.ask kit.engine ~until:kit.until (Protocol.measured ~facts:shown.facts) with
     | Ok measured -> Ok measured
     | Error trouble ->
       prerr_endline ("Design Studio could not read what was measured in a drawing: " ^ Engine.words_of trouble);
       refused Unavailable "요소 속성을 읽지 못했습니다.")

let selected_drawing (kit : Kit.t) (design : Designs.t) frame side =
    let* draft = found kit (fun db -> Drafts.find db ~design:design.name side.draft) ~none:"그런 시안이 없습니다." in
    let shot (made : Drawings.made) =
      List.find_opt (fun (shown : Protocol.shown) ->
          String.equal shown.frame frame && String.equal (Places.render shown) side.render) made.drawn.shown in
    match Drawings.latest kit.drawings { draft; brief = design.brief } with
    | Some made ->
      (match shot made with
       | Some shown -> Ok (draft, made, shown)
       | None -> refused Missing "화면이 바뀌었습니다. 시안을 다시 읽어 주세요.")
    | None -> refused Missing "이 화면의 측정값이 없습니다."

let compare_drawings (kit : Kit.t) name frame before after =
  let* design = design_called kit name in
  let* before, old, first = selected_drawing kit design frame before in
  let* after, recent, second = selected_drawing kit design frame after in
  if old.maker <> recent.maker then refused Invalid "같은 엔진과 브라우저에서 그린 화면끼리 비교할 수 있습니다."
  else
    let* change =
      if after.parent = Some before.n then was_read (Store.read kit.store (fun db -> Drafts.change db ~design:name after.n))
      else Ok None in
    let marks = Option.bind change (fun (change : Drafts.change) -> change.marks) in
    let texts lines = `List (List.map (fun line -> `String line) lines) in
    match Engine.ask ~drawn_by:recent.maker kit.engine ~until:kit.until
            (Protocol.differ ~before:[ first.facts ] ~after:[ second.facts ] ~marks) with
    | Error trouble ->
      prerr_endline ("Design Studio could not compare the drawings: " ^ Engine.words_of trouble);
      refused Unavailable "두 화면의 차이를 읽지 못했습니다."
    | Ok difference ->
      let groups = match change with
        | None ->
          [ "changes", texts (List.map (fun (line : Protocol.changed) -> line.line) difference.changed);
            "same", texts difference.same ]
        | Some change ->
          let report = Design_studio_judge.since ~before:old.drawn ~after:recent.drawn ~edited:change.edited difference in
          [ "asked", texts report.asked; "followed", texts report.followed;
            "unasked", texts report.unasked; "same", texts report.same ] in
      Ok (`Assoc groups)

let check_case (kit : Kit.t) name frame side (change, at) =
  let* design = design_called kit name in
  let* draft, made, _ = selected_drawing kit design frame side in
  let answer kind lines fields =
    Ok (`Assoc ([ "kind", `String kind; "lines", `List (List.map (fun line -> `String line) lines) ] @ fields)) in
  match Drawings.to_draw kit.drawings draft with
  | Error _ -> answer "failed" [ "검사할 시안을 읽지 못했습니다." ] []
  | Ok drawing ->
    let result = Engine.ask ~drawn_by:made.maker kit.engine ~until:kit.until
        (Protocol.look drawing ~frame ~at ~scale:1 (Protocol.Changed change)) in
    match result with
    | Ok picture -> answer "measured" picture.says [ "picture", `String picture.bytes ]
    | Error trouble ->
      (match Kit.remedy trouble with
       | Another_text no when no.why = Protocol.No_place -> answer "missing" no.say []
       | Another_text _ | Another_try | The_operator ->
         prerr_endline ("Design Studio could not check a case: " ^ Engine.words_of trouble);
         answer "failed" [ "이 검사를 완료하지 못했습니다." ] [])

(* -- Words at a place of a picture. -- *)

(* A round keeps the picture a person saw, even when the draft was drawn again. *)
let on_a_vote (kit : Kit.t) name ({ draft; frame; x; y } : Pins.place) picture =
  let+ rounds = was_read (Store.read kit.store (fun db -> Rounds.of_design db name)) in
  let matches (shot : Rounds.shot) =
    String.equal shot.frame frame && String.equal shot.picture picture && x < shot.width && y < shot.height in
  List.exists (fun (round : Rounds.t) ->
      Option.fold ~none:false ~some:(List.exists matches) (List.assoc_opt draft round.shown)) rounds

let pin (kit : Kit.t) name ({ draft; frame; x; y } as place : Pins.place) picture picked say =
  let* () =
    if String_util.utf8_length say <= Pins.longest then Ok ()
    else refused Invalid (Printf.sprintf "말이 너무 깁니다. 한 번에 %d자까지 남길 수 있습니다." Pins.longest) in
  let* design = design_called kit name in
  let* draft = found kit (fun db -> Drafts.find db ~design:name draft) ~none:"그런 시안이 없습니다." in
  let* is_on_it = match Places.picture kit design draft frame, picture with
    | Some shown, Some sha when not (String.equal shown.picture sha) -> on_a_vote kit name place sha
    | Some shown, _ -> Ok (x < shown.width && y < shown.height)
    (* A missing drawing must not prevent a note. It supplies no measurements. *)
    | None, _ -> Ok (List.mem frame draft.frames) in
  if not is_on_it then refused Missing "그런 자리가 없습니다."
  else
    let+ pin = was_written (Pins.put kit.store ~design:name ~by:A_person ~picture ~picked place say ~now:(kit.now ())) in
    Board.pin (Places.of_one kit design pin)

let unpin (kit : Kit.t) name id : (Yojson.Safe.t, refusal) result =
  let* was_there = was_written (Pins.take_away kit.store ~design:name id ~now:(kit.now ())) in
  if was_there then Ok (`Assoc []) else refused Missing "그런 말이 없습니다."

let link_result encode result =
  let* saved = was_written result in
  match saved with
  | Links.Saved value -> Ok (encode value)
  | Links.No_draft -> refused Missing "그런 시안이 없습니다."
  | Links.Changed -> refused Invalid "구현 링크가 바뀌었습니다. 최신 주소를 확인한 뒤 다시 편집해 주세요."

let set_sources (kit : Kit.t) ~design ~draft ~frame ~picture ~mark ~revision next =
  let* marks, _ = elements kit design ~draft ~frame picture in
  if List.mem mark marks then
    link_result Links.sources_json
      (Links.replace_sources kit.store ~design ~draft ~mark ~revision next ~now:(kit.now ()))
  else refused Invalid "이 그림에서 그 요소를 찾을 수 없습니다."

(* -- Who comes in. -- *)

let keepers names = `List (List.map (fun keeper -> `String keeper) names)

let reader (kit : Kit.t) name keeper enabled : (Yojson.Safe.t, refusal) result =
  let* design = design_called kit name in
  if String.equal keeper design.owner then refused Invalid "이 디자인을 만든 Keeper는 늘 들어올 수 있습니다."
  else
    let+ readers = was_written (Store.write kit.store (fun db ->
        let* () = Designs.let_in db ~design:name ~keeper ~now:(kit.now ()) enabled in
        Designs.readers db name)) in
    `Assoc [ "readers", keepers readers ]

(* -- Projects. -- *)

let no_project_any_more = refused Missing "그 프로젝트는 이제 없습니다. 디자인이 모두 다른 곳으로 옮겨졌습니다."

(* A screen that goes on from a project needs what is in all of its designs, so
   a Keeper that is to draw it comes into every one that is there by now. *)
let let_in (kit : Kit.t) ~project keeper : (Yojson.Safe.t, refusal) result =
  Result.join (was_written (Store.write kit.store (fun db ->
      let* designs = Projects.designs db project in
      match designs with
      | [] -> Ok no_project_any_more
      | _ :: _ ->
        let* () = Designs.let_in_to_all db designs keeper ~now:(kit.now ()) in
        let+ inside = Designs.enter_all db designs in
        Ok (`Assoc [ "keepers", keepers inside ]))))

(* All that a person changes of a project in one go: its name, which designs
   come into it and which leave it. Under another name it is another project, so
   every design goes along that is in it by now. Keepers move designs, too, while
   the person decides: one that went somewhere else meanwhile stays there. *)
let arrange (kit : Kit.t) ~project ~was ~into ~out : (Yojson.Safe.t, refusal) result =
  let* () =
    if List.exists (fun design -> List.mem design out) into
    then refused Invalid "한 디자인을 프로젝트에 넣으면서 뺄 수는 없습니다."
    else Ok () in
  let* (_ : Designs.t list) = Masc_result_list.map (design_called kit) (into @ out) in
  let before = Option.value was ~default:project in
  Result.join (was_written (Store.write kit.store (fun db ->
      let* placed = Projects.placed db in
      let in_it = List.filter_map (fun (design, there) ->
          if String.equal there before then Some design else None) placed in
      if Option.is_some was && List.is_empty in_it then
        Ok no_project_any_more
      else
        let leave, stay = List.partition (fun design -> List.mem design out) in_it in
        let belong project = Masc_result_list.iter (fun design ->
            Projects.put db ~design ~by:None ~now:(kit.now ()) project) in
        let* () = belong (Some project) (stay @ into) in
        let+ () = belong None leave in
        Ok (`Assoc []))))

(* -- Mixing foundations. -- *)

let mix_code = function
  | Mix.Missing_design _ | Missing_draft _ | Parent_not_drawn _ | Render_mismatch _ | No_foundation _ -> Missing
  | Missing_donor_for_facets | Unknown_token _ | Invalid_amend _ | Flawed_foundation _ | No_changes -> Invalid
  | Storage _ -> Unavailable

let mix_result to_json = function
  | Ok value -> Ok (to_json value)
  | Error err -> Error { code = mix_code err; message = Mix.error_message err }

(* -- Changes by hand. -- *)

let hand_code = function
  | Hand.No_draft | No_frame -> Missing
  | Not_applied | Nothing_new -> Invalid
  | Cannot_be_drawn | No_answer _ | Records -> Unavailable

let by_hand result = Result.map_error (fun why -> { code = hand_code why; message = Hand.message why }) result

let kept_json { By_a_person.draft = { n; parent; _ }; state } : Yojson.Safe.t =
  `Assoc [ "draft", `Int n; "from", Option.fold ~none:`Null ~some:(fun n -> `Int n) parent;
           "state", `String (By_a_person.state_text state) ]

(* -- One call. -- *)

let reply does status result =
  let does = Lane_addon_call_context.operator_effect does in
  Reply.observed (Ok (`Assoc [ "status", `String status; "result", result; does ]))

let fits_read ~max_reply_bytes result =
  Lane_worker_reply.bytes (reply Lane_addon_call_context.Reads_only "confirmed" result) <= max_reply_bytes

let save_flow (kit : Kit.t) ~keeper ~max_reply_bytes change =
  Flows.save kit.store ~drawings:kit.drawings ~keeper ~now:(kit.now ())
    ~fits:(fits_read ~max_reply_bytes) change

let read kit ~max_reply_bytes = function
  | Flows { design; draft; before } ->
    was_read (Store.read kit.Kit.store (Flows.index ~design ~draft ~before ~at_once:Board.at_once
                                          ~fits:(fits_read ~max_reply_bytes)))
  | Flow { design; draft; name; revision } ->
    found kit (fun db -> Flows.revision db ~design ~draft ~name revision) ~none:"그 동작의 해당 판이 없습니다."
  | Front { from } -> was_read (Board.front kit ~from)
  | Project { project } -> was_read (Board.project kit project)
  | Design { design; from } ->
    let* design = design_called kit design in
    (* Whoever opens a design points at its elements next, and after a rest the first press waited for the engine. *)
    Engine.wake kit.engine;
    was_read (Board.design kit design ~from)
  | Release_files { design; tar } -> release_files kit ~design ~tar
  | Code { design; draft } -> code kit design draft
  | Pictures asked -> Ok (files kit asked)
  | Page { design; draft; from } -> Result.map piece_json (page kit design draft ~from)
  | Elements { design; draft; frame; picture } -> Result.map snd (elements kit design ~draft ~frame picture)
  | Sources { design; draft; mark } ->
    let+ links = was_read (Store.read kit.store (Links.of_element ~design ~draft ~mark)) in
    Links.sources_json links
  | Compare { design; frame; before; after } -> compare_drawings kit design frame before after
  | Foundation pin -> mix_result Mix.foundation_view_to_json (Mix.read_foundation kit pin)
  | Mix_preview req -> mix_result Mix.preview_to_json (Mix.preview_mix kit req)
  | Hand_preview { asked; frame } -> by_hand (Hand.preview kit asked ~frame)
  | Check_case { design; frame; side; case } -> check_case kit design frame side case

let act kit ~max_reply_bytes = function
  | Save_flow change ->
    let* outcome = was_written (save_flow kit ~keeper:None ~max_reply_bytes change) in
    (match outcome with
     | Flows.Saved revision -> Ok (`Assoc [ "revision", `Int revision ])
     | Changed current -> refused Invalid (Printf.sprintf "이미 %d판이 있습니다. 최신판을 열거나 다른 이름으로 저장하세요." current)
     | No_frame n -> refused Missing (Printf.sprintf "시안 %d에 이 크기로 완성된 화면이 없습니다. 시안을 그린 뒤 다시 저장하세요." n)
     | Too_large -> refused Invalid "한 번에 읽을 수 있는 크기를 넘었습니다. 동작을 나눠 저장하세요."
     | Denied -> refused Invalid "이 디자인의 동작을 저장할 수 없습니다.")
  | Pin { design; place; picture; picked; say } -> pin kit design place picture picked say
  | Unpin { design; id } -> unpin kit design id
  | Implementation { design; draft; previous; url } ->
    link_result (fun () -> `Assoc []) (Links.replace kit.store ~design ~draft ~previous url ~now:(kit.now ()))
  | Set_sources { design; draft; frame; picture; mark; revision; next } ->
    set_sources kit ~design ~draft ~frame ~picture ~mark ~revision next
  | Reader { design; keeper; enabled } -> reader kit design keeper enabled
  | Let_in { project; keeper } -> let_in kit ~project keeper
  | Arrange { project; was; into; out } -> arrange kit ~project ~was ~into ~out
  | Mix_apply req -> mix_result Mix.applied_to_json (Mix.apply_mix kit req)
  | Hand_apply { asked; note } -> Result.map kept_json (by_hand (Hand.apply kit asked ~note))

(* A refusal has changed nothing. *)
let not_done { code; message } =
  reply Lane_addon_call_context.Reads_only "failed_before_effect"
    (`Assoc [ "code", `String (code_text code); "message", `String message ])

let done_ does = function
  | Ok result -> reply does "confirmed" result
  | Error refusal -> not_done refusal

let answer ?id ~max_reply_bytes kit arguments =
  match Argument_shape.read action "arguments" arguments with
  | Error why ->
    prerr_endline ("Design Studio cannot read what the board asks: " ^ why);
    not_done { code = Invalid; message = "부탁을 읽지 못했습니다." }
  | Ok (Do asked) -> done_ Lane_addon_call_context.May_change (act kit ~max_reply_bytes asked)
  | Ok (Read asked) ->
    let answer = done_ Lane_addon_call_context.Reads_only (read kit ~max_reply_bytes asked) in
    if Lane_worker_reply.bytes ?id answer <= max_reply_bytes then answer
    else not_done { code = Unavailable; message = "답이 너무 길어서 보내지 못합니다." }

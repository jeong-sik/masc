module Board = Design_studio_board
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Jobs = Design_studio_jobs
module Kit = Design_studio_kit
module Pins = Design_studio_pins
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply
module S = Mcp_protocol.Mcp_types
module Store = Design_studio_store
module Tools = Design_studio_tools
module Words = Design_studio_words

open Result.Syntax

(* -- What can be asked. -- *)

type reading =
  | Front of { from : int }
  | Design of { design : string; from : int }
  | Picture of { sha : string; from : int }

type act =
  | Pin of { design : string; place : Pins.place; say : string }
  | Unpin of { design : string; id : int }
  | Reader of { design : string; keeper : string; enabled : bool }

type asked =
  | Read of reading
  | Do of act

let kinds = Argument_shape.(
    let reads fields = let+ reading = fields in Read reading in
    let does fields = let+ act = fields in Do act in
    let from key = let+ from = may key count in Option.value from ~default:0 in
    let design = need "design" Tools.of_a_design and from_one = whole ~least:1 ~most:largest in
    let a_keeper = checked (fun name ->
        if blank_at_an_end name then Error "must be the name of a Keeper, without blanks around it" else Ok name) text in
    let place = let+ draft = need "draft" from_one and+ frame = need "frame" text and+ x = need "x" count
      and+ y = need "y" count in
      { Pins.draft; frame; x; y } in [
      "board", reads (let+ from = from "offset" in Front { from });
      "design", reads (let+ design = design and+ from = from "offset" in Design { design; from });
      "picture", reads (let+ sha = need "sha" Words.sha and+ from = from "from" in Picture { sha; from });
      "pin", does (let+ design = design and+ place = place and+ say = need "say" text in
                   Pin { design; place; say });
      "unpin", does (let+ design = design and+ id = need "id" from_one in Unpin { design; id });
      "reader", does (let+ design = design and+ keeper = need "keeper" a_keeper and+ enabled = need "enabled" flag in
                      Reader { design; keeper; enabled }) ])

let action = Argument_shape.(closed (need "action" (by_kind kinds)))

let tool =
  Tools.tool Lane_addon_call_context.operator_tool
    "Read the designs and what people said, leave words at a place of a picture, or let a Keeper in."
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

(* -- Pictures. -- *)

(* Four letters of base64 are three bytes. *)
let longest_piece = 1024 * 1024
let bytes_of_a_piece = longest_piece / 4 * 3

let bytes_of (kit : Kit.t) sha = match Drawings.file kit.drawings sha with
  | Ok bytes -> Ok bytes
  (* What a person was shown is kept, also when the drawings are thrown away. *)
  | Error (_ : string) ->
    Result.map_error (fun why ->
        prerr_endline (Printf.sprintf "Design Studio cannot show the picture %s: it %s" sha why);
        { code = Missing; message = "그 그림을 읽지 못했습니다. Keeper가 시안을 다시 보면 다시 그립니다." })
      (Bytes.get kit.kept sha)

let picture kit sha ~from : (Yojson.Safe.t, refusal) result =
  let* bytes = bytes_of kit sha in
  let whole = String.length bytes in
  match Image_format.of_bytes bytes with
  | None -> refused Invalid "그림이 아닙니다."
  | Some _ when from >= whole -> refused Invalid "그림은 그 앞에서 끝납니다."
  | Some format ->
    let next = Int.min whole (from + bytes_of_a_piece) in
    Ok (`Assoc ([ "sha", `String sha; "type", `String (Image_format.wire_mime format); "bytes", `Int whole;
                  "from", `Int from; "base64", `String (Base64.encode_string (String.sub bytes from (next - from))) ]
                @ if next < whole then [ "next", `Int next ] else []))

(* -- Words at a place of a picture. -- *)

(* The host lets in one call at a time, so every Keeper waits as long. *)
let seconds_a_person_waits = 1.

(* The engine may be starting. *)
let seconds_for_a_place = 120.

(* The words are on the disk already. What lies there is written down beside
   them when the engine has said it, also when the call has ended. *)
let what_lies_there (kit : Kit.t) ({ place = { x; y; _ }; _ } as pin : Pins.t) (shown : Protocol.shown) =
  let name = string_of_int pin.id in
  let until = Engine.after kit.engine seconds_for_a_place in
  let ask () = match Engine.ask kit.engine ~until (Protocol.place ~facts:shown.facts ~x ~y) with
    | Error trouble ->
      prerr_endline ("Design Studio could not ask what lies under a pin: " ^ Engine.words_of trouble);
      None
    | Ok (mark, words) ->
      let there = { Pins.mark; words } in
      (match Pins.lies_on kit.store pin there with
       | Ok () -> Jobs.forget kit.places name
       (* The store tells its own trouble. *)
       | Error (_ : string) -> ());
      Some there in
  Option.join (Jobs.ask kit.places name ~until:(Engine.after kit.engine seconds_a_person_waits) ask)

let picture_at (kit : Kit.t) (design : Designs.t) draft frame =
  match Drawings.state kit.drawings { draft; brief = design.brief } with
  | Drawings.Drawn drawn -> List.find_opt (fun (shown : Protocol.shown) -> String.equal shown.frame frame) drawn.shown
  | Being_drawn | Not_drawn _ | Never_drawn -> None

let pin (kit : Kit.t) name ({ draft; frame; x; y } as place : Pins.place) say =
  let* design = design_called kit name in
  let* draft = found kit (fun db -> Drafts.find db ~design:name draft) ~none:"그런 시안이 없습니다." in
  let picture = picture_at kit design draft frame in
  let is_on_it = match picture with
    | Some { width; height; _ } -> x < width && y < height
    (* What a person was shown stays before them, also when the drawing is gone. *)
    | None -> List.mem frame draft.frames in
  if not is_on_it then refused Missing "그런 자리가 없습니다."
  else
    let+ pin = was_written (Pins.put kit.store ~design:name place say ~now:(kit.now ())) in
    let there = match pin.there, picture with
      | Some there, _ -> Some there
      | None, Some shown -> what_lies_there kit pin shown
      | None, None -> None in
    Board.pin { pin with there }

let unpin (kit : Kit.t) name id : (Yojson.Safe.t, refusal) result =
  let* was_there = was_written (Pins.take_away kit.store ~design:name id ~now:(kit.now ())) in
  if was_there then Ok (`Assoc []) else refused Missing "그런 말이 없습니다."

(* -- Who comes in. -- *)

let reader (kit : Kit.t) name keeper enabled : (Yojson.Safe.t, refusal) result =
  let* design = design_called kit name in
  if String.equal keeper design.owner then refused Invalid "이 디자인을 만든 Keeper는 늘 들어올 수 있습니다."
  else
    let+ readers = was_written (Store.write kit.store (fun db ->
        let* () = Designs.let_in db ~design:name ~keeper ~now:(kit.now ()) enabled in
        Designs.readers db name)) in
    `Assoc [ "readers", `List (List.map (fun keeper -> `String keeper) readers) ]

(* -- One call. -- *)

let read kit = function
  | Front { from } -> was_read (Board.front kit ~from)
  | Design { design; from } ->
    let* design = design_called kit design in
    was_read (Board.design kit design ~from)
  | Picture { sha; from } -> picture kit sha ~from

let act kit = function
  | Pin { design; place; say } -> pin kit design place say
  | Unpin { design; id } -> unpin kit design id
  | Reader { design; keeper; enabled } -> reader kit design keeper enabled

let reply does status result =
  let does = Lane_addon_call_context.operator_effect does in
  Reply.observed (Ok (`Assoc [ "status", `String status; "result", result; does ]))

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
  | Ok (Do asked) -> done_ Lane_addon_call_context.May_change (act kit asked)
  | Ok (Read asked) ->
    let answer = done_ Lane_addon_call_context.Reads_only (read kit asked) in
    if Lane_worker_reply.bytes ?id answer <= max_reply_bytes then answer
    else not_done { code = Unavailable; message = "답이 너무 길어서 보내지 못합니다." }

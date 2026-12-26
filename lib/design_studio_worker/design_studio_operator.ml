module Board = Design_studio_board
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drawings = Design_studio_drawings
module Kit = Design_studio_kit
module Reply = Design_studio_reply
module S = Mcp_protocol.Mcp_types
module Store = Design_studio_store
module Tools = Design_studio_tools
module Words = Design_studio_words

open Result.Syntax

(* -- What can be asked. -- *)

type asked =
  | Front of { from : int }
  | Design of { design : string; from : int }
  | Picture of { sha : string; from : int }

let kinds = Argument_shape.(
    let from key = let+ from = may key count in Option.value from ~default:0 in [
      "board", (let+ from = from "offset" in Front { from });
      "design", (let+ design = need "design" Tools.of_a_design and+ from = from "offset" in Design { design; from });
      "picture", (let+ sha = need "sha" Words.sha and+ from = from "from" in Picture { sha; from }) ])

let action = Argument_shape.(closed (need "action" (by_kind kinds)))

let tool =
  Tools.tool Lane_addon_call_context.operator_tool "Read the designs, what people were asked, and pictures."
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
let of_the_records reading =
  Result.map_error (fun (_ : string) -> { code = Unavailable; message = "저장된 기록을 읽지 못했습니다." }) reading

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

let did (kit : Kit.t) = function
  | Front { from } -> of_the_records (Board.front kit ~from)
  | Design { design; from } ->
    let* found = of_the_records (Store.read kit.store (fun db -> Designs.find db design)) in
    (match found with
     | Some design -> of_the_records (Board.design kit design ~from)
     | None -> refused Missing "그런 디자인이 없습니다.")
  | Picture { sha; from } -> picture kit sha ~from

(* No lane shows anything else after one of these calls. *)
let only_reads = Lane_addon_call_context.(operator_effect Reads_only)
let reply status result = Reply.observed (Ok (`Assoc [ "status", `String status; "result", result; only_reads ]))

let not_done { code; message } =
  reply "failed_before_effect" (`Assoc [ "code", `String (code_text code); "message", `String message ])

let answer ?id ~max_reply_bytes kit arguments =
  let result = match Argument_shape.read action "arguments" arguments with
    | Error why ->
      prerr_endline ("Design Studio cannot read what the board asks: " ^ why);
      refused Invalid "부탁을 읽지 못했습니다."
    | Ok asked -> did kit asked in
  match Result.map (reply "confirmed") result with
  | Error refusal -> not_done refusal
  | Ok answer when Lane_worker_reply.bytes ?id answer <= max_reply_bytes -> answer
  | Ok (_ : S.tool_result) -> not_done { code = Unavailable; message = "답이 너무 길어서 보내지 못합니다." }

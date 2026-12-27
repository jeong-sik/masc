module Projection = Operator_quiz.Projection
module Row = Operator_quiz.Row
module Call = Lane_addon_call_context
module Wire = Lane_worker_reply
open Result.Syntax

type slice = { start : int; size : int }
type part =
  | Session of string
  | Answer of { ask : string; session : string }
  | Common

type t = {
  revision : string;
  history : string;
  index : (part * slice) list;
  mutable focus : (string * string) option;
}

(* Index only the answer and review rows needed to open one round. Keep one
   copy of the serialized data, independent of the number of open clients. *)
let archive rows =
  let buffer = Buffer.create 4096 in
  let index = ref [] in
  Buffer.add_char buffer '[';
  List.iter (fun (row : Row.t) ->
    if Buffer.length buffer > 1 then Buffer.add_char buffer ',';
    let start = Buffer.length buffer in
    Yojson.Safe.to_buffer buffer (Row.to_json row);
    let remember part =
      index := (part, { start; size = Buffer.length buffer - start }) :: !index in
    match row.lane with
    | Sessions -> remember (Session row.subject_id)
    | Questions ->
        (match List.assoc_opt "ask_id" row.fields, List.assoc_opt "session_id" row.fields with
         | Some (`String ask), Some (`String session) -> remember (Answer { ask; session })
         | _ -> invalid_arg "a revealed quiz question has no round identity")
    | Review | Measures -> remember Common
    | Scorecard | Items | Topics -> ()) rows;
  Buffer.add_char buffer ']';
  let history = Buffer.contents buffer in
  let revision = Digestif.SHA256.(to_hex (digest_string history)) in
  { revision; history; index = List.rev !index; focus = None }

let round t ask =
  match t.focus with
  | Some (id, data) when String.equal ask id -> data
  | None | Some _ ->
      let session = List.find_map (function
        | Answer answer, _ when String.equal answer.ask ask -> Some answer.session
        | (Session _ | Answer _ | Common), _ -> None) t.index in
      let selected = function
        | Session id -> Option.equal String.equal (Some id) session
        | Answer answer -> String.equal answer.ask ask
        | Common -> true in
      let buffer = Buffer.create 4096 in
      Buffer.add_char buffer '[';
      List.iter (fun (part, slice) ->
        if selected part then begin
          if Buffer.length buffer > 1 then Buffer.add_char buffer ',';
          Buffer.add_substring buffer t.history slice.start slice.size
        end) t.index;
      Buffer.add_char buffer ']';
      let data = Buffer.contents buffer in
      t.focus <- Some (ask, data);
      data

type backup = { at : float; artifact : Projection.export; sha256 : string }

let summary rows revision =
  let latest, scores, totals = List.fold_left (fun (latest, scores, totals) (row : Row.t) ->
    match row.lane with
    | Measures ->
        let fields = ("study_pages", `Assoc ["revision", `String revision]) :: row.fields in
        latest, scores, [Row.make ~evidence:row.evidence row.lane row.subject_id row.title row.observed_at fields]
    | Scorecard -> latest, row :: scores, totals
    | Sessions ->
        let opened = List.assoc_opt "opened_at" row.fields in
        (match latest, opened with
         | Some (previous, _), Some (`Float at) when previous > at -> latest, scores, totals
         | _, Some (`Float at) -> Some (at, row), scores, totals
         | _, _ -> invalid_arg "a quiz session has no opening time")
    | Questions | Review | Topics | Items -> latest, scores, totals)
    (None, [], []) rows in
  let session = Option.to_list (Option.map snd latest) in
  [session @ List.rev_append scores totals; session @ totals; totals]

let publish ?backup ~instance_id ~max_reply_bytes ~fits (output : Projection.output) =
  let packet rows =
    let projection = { output with rows } in
    let json, stored = match backup with
      | None -> let json = Projection.output_to_json projection in json, json
      | Some { at; artifact; sha256 } ->
          let attach source =
            Projection.with_backup ~now:at source projection |> Projection.output_to_json in
          attach (Projection.Packet artifact), attach (Projection.Stored sha256) in
    let encoded_bytes = String.length (Yojson.Safe.to_string stored) in
    let bytes = Wire.observation_bytes ~instance_id ~seq:max_int ~encoded_bytes
      ~related_ids:(fun _ -> []) rows in
    match bytes with
    | Ok n when n <= Int64.of_int max_reply_bytes && fits json -> Some json
    | Ok _ | Error _ -> None in
  match packet output.rows with
  | Some complete -> Some (complete, None)
  | None ->
      let pages = archive output.rows in
      let brief = List.find_map packet (summary output.rows pages.revision) in
      Option.map (fun json -> json, Some pages) brief

type query = { expected : string; ask : string option; offset : int }

let query json =
  let open Json_decode_fields in
  let* fields = object_fields ~context:"study page" ~required:["kind"; "revision"; "offset"]
    ~optional:["ask_id"] json in
  let* kind = required_string_field json "kind" in
  let* revision = required_string_field json "revision" in
  let* offset = required_nonnegative_int_field json "offset" in
  let* ask = match List.assoc_opt "ask_id" fields with
    | None -> Ok None
    | Some (`String id) when not (Addon_records.Json.is_blank id) -> Ok (Some id)
    | Some _ -> Error "invalid question id" in
  match kind with
  | "study_page" -> Ok { expected = revision; ask; offset }
  | _ -> Error "unknown private quiz request"

let reply kind fields =
  let structured = `Assoc (Call.operator_effect Reads_only :: ("kind", `String kind) :: fields) in
  Wire.text ~structured ~is_error:false kind

let unavailable = reply "study_unavailable" []
let changed = reply "study_changed" []

let read ?id ~max_reply_bytes pages arguments =
  match query arguments, pages with
  | Error _, _ | Ok _, None -> unavailable
  | Ok request, Some (pages : t) when not (String.equal request.expected pages.revision) -> changed
  | Ok { expected = revision; offset; ask }, Some pages ->
      let data = match ask with None -> pages.history | Some ask -> round pages ask in
      let bytes = String.length data in
      let chunk data_base64 = reply "study_page"
        ([ "revision", `String revision; "offset", `Int offset; "bytes", `Int bytes;
           "data_base64", `String data_base64 ]
         @ match ask with None -> [] | Some ask -> [ "ask_id", `String ask ]) in
      (* Base64 expands every three bytes to four JSON-safe ASCII bytes. *)
      let room = max_reply_bytes - Wire.bytes ?id (chunk "") in
      if offset >= bytes || room < 4 then unavailable
      else
        let count = min (bytes - offset) (room / 4 * 3) in
        chunk (Base64.encode_string (String.sub data offset count))

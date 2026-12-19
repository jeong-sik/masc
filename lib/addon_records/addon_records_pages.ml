module Blobs = Addon_records_blobs
module Grant = Addon_records_grant
module Read = Addon_records_read
module Read_result = Addon_records_read_result
module Request = Addon_records_request

type key = string * Grant.t option

type t = {
  blobs : Blobs.t;
  kept : (key, Request.t * Read_result.t) Hashtbl.t;
  wholes : (key, Read_result.answer) Hashtbl.t;
  sources : (string, string option) Hashtbl.t;
}

type error =
  [ Addon_records_errors.log_error | Addon_records_errors.invalid_result | Addon_records_errors.io_error ]

let ( let* ) = Result.bind

let create blobs = { blobs; kept = Hashtbl.create 64; wholes = Hashtbl.create 8; sources = Hashtbl.create 64 }

let all parse items =
  let rec go read = function
    | [] -> Ok (List.rev read)
    | item :: rest -> let* value = parse item in go (value :: read) rest in
  go [] items

let grant_of grants source = List.find_opt (fun (grant : Grant.t) -> Some grant.source_id = source) grants

(* The fields of a kept read's body. *)
let kept blobs digest =
  let* body = Blobs.read blobs digest in
  match body with
  | `Assoc fields -> Ok fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (`Log_error ("the kept read " ^ digest ^ " is not an object"))

let field digest fields key =
  match List.assoc_opt key fields with
  | Some value -> Ok value
  | None -> Error (`Log_error ("the kept read " ^ digest ^ " has no " ^ key))

let kept_result blobs digest =
  let* fields = kept blobs digest in
  field digest fields "result"

let kept_request blobs digest =
  let* fields = kept blobs digest in
  let* request = field digest fields "request" in
  Request.of_json request

(* A kept body parsed again. It parsed when it was delivered, so one that
   does not now is not this package's history. *)
let parsed pages digest grants =
  let* fields = kept pages.blobs digest in
  let* request = field digest fields "request" in
  let* request = Request.of_json request in
  let* result = field digest fields "result" in
  match Read_result.parse request result grants with
  | Ok (parsed, material) -> Ok (request, parsed, material)
  | Error (`Invalid_result problem) -> Error (`Log_error ("the kept read " ^ digest ^ " does not parse: " ^ problem))

let summary pages digest grants =
  let cached = match Hashtbl.find_opt pages.sources digest with
    | Some source -> Hashtbl.find_opt pages.kept (digest, grant_of grants source)
    | None -> None in
  match cached with
  | Some kept -> Ok kept
  | None ->
    let* request, result, _ = parsed pages digest grants in
    let source = Request.source_id request in
    Hashtbl.replace pages.sources digest source;
    Hashtbl.replace pages.kept (digest, grant_of grants source) (request, result);
    Ok (request, result)

(* What a read whose pieces have all come comes to. The pieces are read again
   from disk once and dropped; the result is kept under the digest of the
   whole. *)
let assembled pages request (retained : Read_result.retained) pieces grants =
  let key = (retained.sha256, grant_of grants (Request.source_id request)) in
  match Hashtbl.find_opt pages.wholes key with
  | Some answer -> Ok answer
  | None ->
    let* results = all (kept_result pages.blobs) pieces in
    let* answer, _ = Read_result.whole request retained results grants in
    Hashtbl.replace pages.wholes key answer;
    Ok answer

(* Whether summaries ~kinds makes this read, from its request alone. *)
let wanted_by pages kinds wanted digest =
  let* peeked = Blobs.peek_request pages.blobs digest in
  let* request = match peeked with
    | Some request -> Request.of_json request
    | None -> kept_request pages.blobs digest in
  match request with
  | Request.Read_result { original_request_id; _ } -> Ok (Hashtbl.mem wanted original_request_id)
  | Request.Read_records _ | Request.Read_file _ ->
    if List.mem (Request.kind request) kinds then (Hashtbl.replace wanted (Request.request_id request) (); Ok true)
    else Ok false

(* A read as summaries first finds it: whole, or the marker of a result too
   large for the frame, whose pieces come later in the session. *)
type started = Answered of Read_result.answer | Marked of Read_result.retained

let summaries ?kinds pages digests grants =
  let pieces = Hashtbl.create 8 and wanted = Hashtbl.create 8 in
  let rec scan started = function
    | [] -> Ok (List.rev started)
    | digest :: rest ->
      let* take = match kinds with None -> Ok true | Some kinds -> wanted_by pages kinds wanted digest in
      if not take then scan started rest
      else begin
        let* request, result = summary pages digest grants in
        match result, request with
        | Read_result.Piece piece, Request.Read_result { original_request_id; _ } ->
          (match Hashtbl.find_opt pieces original_request_id with
           | Some taken -> Hashtbl.replace pieces original_request_id ((digest, piece) :: taken); scan started rest
           | None -> Error (`Log_error ("a piece of " ^ original_request_id ^ ", which was not read in pieces")))
        | Read_result.Piece _, (Request.Read_records _ | Request.Read_file _) ->
          Error (`Log_error ("the kept read " ^ digest ^ " is a piece of no read_result request"))
        | Read_result.Retained retained, (Request.Read_records _ | Request.Read_file _ | Request.Read_result _) ->
          Hashtbl.replace pieces (Request.request_id request) [];
          scan ((digest, request, Marked retained) :: started) rest
        | Read_result.Answer answer, (Request.Read_records _ | Request.Read_file _ | Request.Read_result _) ->
          scan ((digest, request, Answered answer) :: started) rest
      end in
  let* started = scan [] digests in
  all (fun (digest, request, started) ->
    match started with
    | Answered answer -> Ok { Read.request; delivery = Read.Whole { answer; digest } }
    | Marked retained ->
      let taken = List.rev (Option.value (Hashtbl.find_opt pieces (Request.request_id request)) ~default:[]) in
      let* result = match List.rev taken with
        | (_, last) :: _ when last.Read_result.eof ->
          Result.map Option.some (assembled pages request retained (List.map fst taken) grants)
        | _ :: _ | [] -> Ok None in
      Ok { Read.request; delivery = Read.In_pieces { retained; marker = digest; pieces = taken; result } }) started

let material pages (read : Read.t) grants =
  match read.delivery with
  | Read.Whole { answer = Read_result.Refused _; _ }
  | Read.In_pieces { result = None | Some (Read_result.Refused _); _ } -> Ok []
  | Read.Whole { answer = Read_result.Page _ | Read_result.File _; digest } ->
    let* _, _, material = parsed pages digest grants in
    Ok material
  | Read.In_pieces { retained; pieces; result = Some (Read_result.Page _ | Read_result.File _); _ } ->
    let* results = all (kept_result pages.blobs) (List.map fst pieces) in
    let* _, material = Read_result.whole read.request retained results grants in
    Ok material

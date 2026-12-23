module Blobs = Addon_records_blobs
module Grant = Addon_records_grant
module Read = Addon_records_read
module Read_result = Addon_records_read_result
module Request = Addon_records_request

type key = string * Grant.t option

type t = {
  blobs : Blobs.t;
  kept : (key, string * Read_result.t) Hashtbl.t;
  wholes : (key * string list, Read_result.answer) Hashtbl.t;
  routes : (string, Request.t) Hashtbl.t;
}

type error =
  [ Addon_records_errors.log_error | Addon_records_errors.invalid_result | Addon_records_errors.io_error ]

let ( let* ) = Result.bind

let create blobs = { blobs; kept = Hashtbl.create 64; wholes = Hashtbl.create 8; routes = Hashtbl.create 64 }

let grant_of grants source = List.find_opt (fun (grant : Grant.t) -> Some grant.source_id = source) grants

(* The fields of a kept read's body. *)
let fields_of digest encoded =
  let* body = Blobs.decode encoded in
  let* () = Blobs.verify encoded body in
  match body with
  | `Assoc fields -> Ok fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (`Log_error ("the kept read " ^ digest ^ " is not an object"))

let kept blobs digest =
  let* encoded = Blobs.load blobs digest in
  fields_of digest encoded

let field digest fields key =
  match List.assoc_opt key fields with
  | Some value -> Ok value
  | None -> Error (`Log_error ("the kept read " ^ digest ^ " has no " ^ key))

let kept_result blobs digest =
  let* fields = kept blobs digest in
  field digest fields "result"

let entry digest encoded =
  let* fields = fields_of digest encoded in
  let* raw = field digest fields "request" in
  let* request = Request.of_json raw in
  let* result = field digest fields "result" in
  Ok (request, result)

let parse digest grants (request, result) =
  match Read_result.parse request result grants with
  | Ok (parsed, material) -> Ok (request, parsed, material)
  | Error (`Invalid_result problem) -> Error (`Log_error ("the kept read " ^ digest ^ " does not parse: " ^ problem))

let parsed pages digest grants =
  let* encoded = Blobs.load pages.blobs digest in
  let* body = entry digest encoded in
  parse digest grants body

(* What a read whose pieces have all come comes to. The pieces are read again
   from disk once and dropped; the result belongs to this marker and the
   exact ordered list of verified pieces. *)
let assembled pages marker request (retained : Read_result.retained) pieces grants =
  let key = (marker, grant_of grants (Request.source_id request)), pieces in
  match Hashtbl.find_opt pages.wholes key with
  | Some answer -> Ok answer
  | None ->
    let* results = Masc_result_list.map (kept_result pages.blobs) pieces in
    let* answer, _ = Read_result.whole request retained results grants in
    Hashtbl.replace pages.wholes key answer;
    Ok answer

let wanted_by kinds wanted request =
  match request with
  | Request.Read_result { original_request_id; _ } -> Hashtbl.mem wanted original_request_id
  | Request.Read_records _ | Request.Read_file _ ->
    if List.mem (Request.kind request) kinds then (Hashtbl.replace wanted (Request.request_id request) (); true)
    else false

(* A bare digest can be filtered by its leading request. A log reference
   also carries an ID. Validate the whole entry before accepting the route
   on a cold read, even when a replacement header claims it is a file.
   Keep the request and its typed summary, never the record payload. *)
let selected pages grants kinds wanted (expected, digest) =
  let source = lazy (
    let* encoded = Blobs.load pages.blobs digest in
    Ok (encoded, Blobs.fingerprint encoded)) in
  let checked = lazy (
    let* encoded, _ = Lazy.force source in
    let* request, result = entry digest encoded in
    Hashtbl.replace pages.routes digest request;
    Ok (request, result)) in
  let checked_request () = Result.map fst (Lazy.force checked) in
  let* request = match Hashtbl.find_opt pages.routes digest, expected, kinds with
    | Some request, _, _ -> Ok request
    | None, None, Some _ ->
      let* peeked = Blobs.peek_request pages.blobs digest in
      (match peeked with Some raw -> Request.of_json raw | None -> checked_request ())
    | None, Some _, _ | None, None, None -> checked_request () in
  let* () = match expected with
    | Some id when not (String.equal id (Request.request_id request)) ->
      Error (`Log_error ("the kept read " ^ digest ^ " does not match request " ^ id))
    | Some _ | None -> Ok () in
  match kinds with
  | Some only when not (wanted_by only wanted request) -> Ok None
  | Some _ | None ->
    let key = digest, grant_of grants (Request.source_id request) in
    let cached = Hashtbl.find_opt pages.kept key in
    (* The active session reuses its verified read facts. Material is
       fetched separately and checked again when it is actually needed.
       Choosing a cursor for another session also checks the live bytes. *)
    match cached, kinds with
    | Some (_, result), None -> Ok (Some (request, result))
    | _ ->
      let* _, fingerprint = Lazy.force source in
      match cached with
      | Some (prior, result) when String.equal prior fingerprint -> Ok (Some (request, result))
      | Some _ | None ->
        let* body = Lazy.force checked in
        let* request, result, _ = parse digest grants body in
        Hashtbl.replace pages.kept key (fingerprint, result);
        Ok (Some (request, result))

(* A read as summaries first finds it: whole, or the marker of a result too
   large for the frame, whose pieces come later in the session. *)
type started = Answered of Read_result.answer | Marked of Read_result.retained

let collect reference ?kinds pages digests grants =
  let pieces = Hashtbl.create 8 and wanted = Hashtbl.create 8 in
  let rec scan started = function
    | [] -> Ok (List.rev started)
    | item :: rest ->
      let expected, digest = reference item in
      let* entry = selected pages grants kinds wanted (expected, digest) in
      match entry with
      | None -> scan started rest
      | Some (request, result) -> begin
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
  Masc_result_list.map (fun (digest, request, started) ->
    match started with
    | Answered answer -> Ok { Read.request; delivery = Read.Whole { answer; digest } }
    | Marked retained ->
      let taken = List.rev (Option.value (Hashtbl.find_opt pieces (Request.request_id request)) ~default:[]) in
      let* result = match List.rev taken with
        | (_, last) :: _ when last.Read_result.eof ->
          Result.map Option.some (assembled pages digest request retained (List.map fst taken) grants)
        | _ :: _ | [] -> Ok None in
      Ok { Read.request; delivery = Read.In_pieces { retained; marker = digest; pieces = taken; result } }) started

let summaries ?kinds pages digests grants =
  collect (fun digest -> None, digest) ?kinds pages digests grants

let recorded ?kinds pages references grants =
  collect (fun (id, digest) -> Some id, digest) ?kinds pages references grants

let material pages (read : Read.t) grants =
  match read.delivery with
  | Read.Whole { answer = Read_result.Refused _; _ }
  | Read.In_pieces { result = None | Some (Read_result.Refused _); _ } -> Ok []
  | Read.Whole { answer = Read_result.Page _ | Read_result.File _; digest } ->
    let* _, _, material = parsed pages digest grants in
    Ok material
  | Read.In_pieces { retained; marker; pieces; result = Some (Read_result.Page _ | Read_result.File _) } ->
    let* _ = kept pages.blobs marker in
    let* results = Masc_result_list.map (kept_result pages.blobs) (List.map fst pieces) in
    let* _, material = Read_result.whole read.request retained results grants in
    Ok material

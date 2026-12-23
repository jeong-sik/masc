module Grant = Addon_records_grant
module Request = Addon_records_request
module Read_result = Addon_records_read_result
module Laws = Record_reading_laws

type delivery =
  | Whole of { answer : Read_result.answer; digest : string }
  | In_pieces of {
      retained : Read_result.retained;
      marker : string;
      pieces : (string * Read_result.piece) list;
      result : Read_result.answer option;
    }

type t = { request : Request.t; delivery : delivery }

let answer read = match read.delivery with Whole { answer; _ } -> Some answer | In_pieces { result; _ } -> result

let ( let* ) = Result.bind
let cursor_reads = [ Request.Kind.Read_records ]

let rec last = function [] -> None | [ only ] -> Some only | _ :: rest -> last rest

(* The next piece of a read, all but the id of the request that will ask for it. *)
type rest = { original_request_id : string; retained : Read_result.retained; offset : int }

(* A read as the proved rules see it. A place is the cursor a page begins
   after, or none; a file is a commit with a path. *)
let seen read =
  let asked = match read.request with
    | Request.Read_records { source_id; position; _ } -> Laws.A_page_of (source_id, Request.after position)
    | Request.Read_file { source_id; commit; path; _ } -> Laws.A_file_of (source_id, (commit, path))
    | Request.Read_result _ -> Laws.A_piece in
  let whole = function
    | Read_result.Page { next_cursor; complete; commits; _ } ->
      let files = List.concat_map (fun (commit, paths) -> List.map (fun path -> commit, path) paths) commits in
      Laws.A_whole_page (next_cursor, complete, files)
    | Read_result.File _ -> Laws.A_whole_file
    | Read_result.Refused _ -> Laws.A_refusal in
  let came = match read.delivery with
    | Whole { answer; _ } | In_pieces { result = Some answer; _ } -> whole answer
    | In_pieces { retained; pieces; result = None; _ } ->
      let offset = match last pieces with Some (_, piece) -> piece.Read_result.next_offset | None -> 0 in
      Laws.Only_pieces { original_request_id = Request.request_id read.request; retained; offset } in
  asked, came

let same_place = Option.equal String.equal
let same_file (commit, path) (other_commit, other_path) = String.equal commit other_commit && String.equal path other_path

let last_cursor (grant : Grant.t) earlier =
  let rec back refused = function
    | [] -> Ok None
    | (moves, make) :: older ->
      let* reads = make () in
      (match Laws.look_back String.equal same_place grant.source_id refused moves (List.map seen reads) with
       | Laws.Start_after cursor -> Ok cursor
       | Laws.Look_further refused -> back refused older) in
  back [] (List.rev earlier)

let next_read ~request_id grants reads ~start =
  let source_id (grant : Grant.t) = grant.source_id in
  match Laws.next_read String.equal same_file source_id grants (List.map seen reads) with
  | None -> Ok None
  | Some (Laws.The_rest { original_request_id; retained; offset }) ->
    Ok (Some (Request.Read_result { request_id; original_request_id; source_id = retained.source_id;
                                    sha256 = retained.sha256; offset }))
  | Some (Laws.The_first_page grant) ->
    let* position = start grant in
    Ok (Some (Request.Read_records { request_id; source_id = grant.source_id; position }))
  | Some (Laws.The_page_after (grant, cursor)) ->
    Ok (Some (Request.Read_records { request_id; source_id = grant.source_id; position = Request.After cursor }))
  | Some (Laws.The_file (grant, (commit, path))) ->
    Ok (Some (Request.Read_file { request_id; source_id = grant.source_id; commit; path }))

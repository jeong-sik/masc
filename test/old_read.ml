[@@@warning "-a"]
module Grant = Addon_records.Grant
module Request = Addon_records.Request
module Read_result = Addon_records.Read_result

type delivery = Addon_records.Read.delivery =
  | Whole of { answer : Read_result.answer; digest : string }
  | In_pieces of {
      retained : Read_result.retained;
      marker : string;
      pieces : (string * Read_result.piece) list;
      result : Read_result.answer option;
    }

type t = Addon_records.Read.t = { request : Request.t; delivery : delivery }

let answer read = match read.delivery with Whole { answer; _ } -> Some answer | In_pieces { result; _ } -> result

let ( let* ) = Result.bind
let cursor_reads = [ Request.Kind.Read_records ]

let rec last = function [] -> None | [ only ] -> Some only | _ :: rest -> last rest

(* The pages read of a grant, in the order read. *)
let pages (grant : Grant.t) reads =
  List.filter_map (fun read ->
    match read.request, answer read with
    | Request.Read_records { source_id; _ }, Some (Read_result.Page page) when String.equal source_id grant.source_id ->
      Some page
    | (Request.Read_records _ | Request.Read_file _ | Request.Read_result _),
      (Some (Read_result.Page _ | Read_result.File _ | Read_result.Refused _) | None) -> None) reads

let refusals reads =
  List.filter_map (fun read ->
    match read.request, answer read with
    | Request.Read_records { source_id; position; _ }, Some (Read_result.Refused _) ->
      Some (source_id, Request.after position)
    | (Request.Read_records _ | Request.Read_file _ | Request.Read_result _),
      (Some (Read_result.Page _ | Read_result.File _ | Read_result.Refused _) | None) -> None) reads

let last_cursor (grant : Grant.t) earlier =
  let rec back refused = function
    | [] -> Ok None
    | (moves, make) :: older ->
      let* reads = make () in
      let answer =
        if not moves then None
        else
          match last (pages grant reads) with
          | Some (page : Read_result.page) when not (List.mem (grant.source_id, page.next_cursor) refused) ->
            Some page.next_cursor
          | Some _ | None -> None in
      (match answer with
       | Some cursor -> Ok cursor
       | None -> back (refusals reads @ refused) older) in
  back [] (List.rev earlier)

(* The next piece of the first read still in pieces. *)
let pending ~request_id reads =
  List.find_map (fun read ->
    match read.delivery with
    | In_pieces { retained; pieces; result = None; _ } ->
      let offset = match last pieces with Some (_, piece) -> piece.Read_result.next_offset | None -> 0 in
      Some (Request.Read_result { request_id; original_request_id = Request.request_id read.request;
                                  source_id = retained.source_id; sha256 = retained.sha256; offset })
    | In_pieces { result = Some _; _ } | Whole _ -> None) reads

let unread_file ~request_id (grant : Grant.t) reads pages =
  let read_already commit path =
    List.exists (fun read ->
      match read.request with
      | Request.Read_file { source_id; commit = read_commit; path = read_path; _ } ->
        String.equal source_id grant.source_id && String.equal read_commit commit && String.equal read_path path
      | Request.Read_records _ | Request.Read_result _ -> false) reads in
  List.find_map (fun (page : Read_result.page) ->
    List.find_map (fun (commit, paths) ->
      List.find_map (fun path ->
        if read_already commit path then None
        else Some (Request.Read_file { request_id; source_id = grant.source_id; commit; path })) paths)
      page.commits) pages

let next_read ~request_id grants reads ~start =
  match pending ~request_id reads with
  | Some request -> Ok (Some request)
  | None ->
    (* Every read still in pieces was asked for above, so each page read
       is answered: a refusal ends the session before it lists again. *)
    let rec over = function
      | [] -> Ok None
      | (grant : Grant.t) :: rest ->
        let read = pages grant reads in
        (match last read with
         | None ->
           let* position = start grant in
           Ok (Some (Request.Read_records { request_id; source_id = grant.source_id; position }))
         | Some page when not page.complete ->
           Ok (Some (Request.Read_records { request_id; source_id = grant.source_id;
                                            position = Request.After page.next_cursor }))
         | Some _ ->
           (match grant.kind with
            | Grant.Repository _ ->
              (match unread_file ~request_id grant reads read with
               | Some request -> Ok (Some request)
               | None -> over rest)
            | Grant.Board | Grant.Wiki | Grant.Github_pulls -> over rest)) in
    over grants

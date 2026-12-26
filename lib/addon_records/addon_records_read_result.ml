open Addon_records_host_fields
module Grant = Addon_records_grant
module Json = Addon_records_json
module Material = Addon_records_material
module Pin = Addon_records_pin
module Request = Addon_records_request

type page = { sha256 : string; next_cursor : string option; complete : bool; commits : (string * string list) list }
type answer = Page of page | File of { sha256 : string } | Refused of { reason : string }
type retained = { source_id : string option; sha256 : string; size : int }
type piece = { offset : int; next_offset : int; eof : bool }
type t = Answer of answer | Retained of retained | Piece of piece

open Result.Syntax
let refuse text = Error (`Invalid_result text)

(* -- The records a result holds. *)

(* The pin of a record the host named, as the log will read it back. A
   record this package could not cite later is refused now, while it is
   still a result the host keeps. *)
let cite kind text =
  match Pin.parse kind text with
  | Ok pin -> Ok pin
  | Error (`Log_error problem) -> refuse ("the host named a record this package cannot cite: " ^ problem)

let rec comment_entries entry prefix comments = function
  | [] -> Ok comments
  | raw :: rest ->
    let label = "a review comment" in
    let* comment = obj raw label in
    let* id = integer comment "id" label in
    let* author = nullable_string comment "author" label in
    let* created_at = string comment "created_at" label in
    let* body = string comment "body" label in
    let* said = entry Pin.Kind.Pr_comment (prefix ^ "/c" ^ string_of_int id) author (Material.Text created_at) "" body in
    comment_entries entry prefix (said :: comments) rest

(* A pull request gives itself, each review that says something, and each
   review comment. *)
let pull_request entry record =
  let label = "a pull request" in
  let* number = integer record "number" label in
  let prefix = string_of_int number in
  let* merge_commit = string record "merge_commit" label in
  let* author = nullable_string record "author" label in
  let* merged_at = string record "merged_at" label in
  let* title = string record "title" label in
  let* body = string record "body" label in
  let* itself = entry Pin.Kind.Pr (prefix ^ "@" ^ merge_commit) author (Material.Text merged_at) title body in
  let* reviews = array record "reviews" label in
  let time = function Some text -> Material.Text text | None -> Material.Absent in
  let rec go said comments = function
    | [] -> Ok (itself :: List.rev_append said (List.rev comments))
    | item :: rest ->
      let* review = obj item "a review" in
      let* review_id = integer review "id" "a review" in
      let* author = nullable_string review "author" "a review" in
      let* submitted_at = nullable_string review "submitted_at" "a review" in
      let* body = string review "body" "a review" in
      let* said =
        if Json.is_blank body then Ok said
        else
          let* review = entry Pin.Kind.Pr_comment (prefix ^ "/r" ^ string_of_int review_id) author
              (time submitted_at) "" body in
          Ok (review :: said) in
      let* raw = array review "comments" "a review" in
      let* comments = comment_entries entry prefix comments raw in
      go said comments rest in
  go [] [] reviews

let records_of (grant : Grant.t) source_id sha256 value =
  let* record = obj value "a record" in
  let entry kind text author at title body =
    let* pin = cite kind text in
    Ok { Material.pin; source_id; sha256; author; at; title; text = body } in
  let read_snapshot kind =
    let label = "a " ^ Pin.Kind.to_string kind in
    let* id = string record "id" label in
    let* author = nullable_string record "author" label in
    let* at = string record "updated_at" label in
    let* title = string record "title" label in
    let* body = string record "body" label in
    let* digest = Json.digest value
      |> Result.map_error (fun problem -> `Invalid_result (Json.describe problem)) in
    let* snapshot = entry kind (id ^ "@" ^ digest) author (Material.Text at) title body in
    Ok [ snapshot ] in
  match grant.kind, get record "kind" with
  | Grant.Board, `String "post" ->
    let label = "a post" in
    let* id = string record "id" label in
    let* author = string record "author" label in
    let* at = number record "created_at" label in
    let* title = string record "title" label in
    let* body = string record "body" label in
    let* post = entry Pin.Kind.Board_post id (Some author) at title body in
    Ok [ post ]
  | Grant.Board, `String "comment" ->
    let label = "a comment" in
    let* post_id = string record "post_id" label in
    let* id = string record "id" label in
    let* author = string record "author" label in
    let* at = number record "created_at" label in
    let* body = string record "body" label in
    let* comment = entry Pin.Kind.Board_comment (post_id ^ "/" ^ id) (Some author) at "" body in
    Ok [ comment ]
  | Grant.Repository _, `String "commit" ->
    let label = "a commit" in
    let* sha = string record "sha" label in
    let* author = string record "author" label in
    let* at = integer record "committed_at" label in
    let* subject = string record "subject" label in
    let* body = string record "body" label in
    let* commit = entry Pin.Kind.Commit sha (Some author) (Material.Int at) subject body in
    Ok [ commit ]
  | Grant.Wiki, `String "page" ->
    let label = "a wiki page" in
    let* name = string record "name" label in
    let* revision = integer record "revision" label in
    let* author = string record "author" label in
    let* title = string record "title" label in
    let* body = string record "body" label in
    let* page = entry Pin.Kind.Wiki_page (name ^ "@" ^ string_of_int revision) (Some author) (Material.Int 0) title body in
    Ok [ page ]
  | Grant.Artifacts, `String "artifact" ->
    let label = "a published artifact" in
    let* id = string record "id" label in
    let* revision = integer record "revision" label in
    let* author = string record "author" label in
    let* created = string record "created_at" label in
    let* title = string record "title" label in
    let* body = string record "body" label in
    let* report = entry Pin.Kind.Artifact (id ^ "@" ^ string_of_int revision)
        (Some author) (Material.Text created) title body in
    Ok [ report ]
  | Grant.Tasks, `String "task" -> read_snapshot Pin.Kind.Task
  | Grant.Goals, `String "goal" -> read_snapshot Pin.Kind.Goal
  | Grant.World_memory, `String "world_fact" -> read_snapshot Pin.Kind.World_fact
  | Grant.Github_pulls, `String "pull_request" -> pull_request entry record
  | (Grant.Board | Grant.Repository _ | Grant.Wiki | Grant.Github_pulls | Grant.Artifacts | Grant.Tasks | Grant.Goals | Grant.World_memory),
    ((`String _ | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) as other) ->
    refuse ("a " ^ Grant.kind_name grant.kind ^ " page holds a record of kind " ^ Json.repr other)

(* A commit's id with the changed paths the grant covers. *)
let changed grant value =
  let* record = obj value "a record" in
  let* sha = string record "sha" "a commit" in
  let* paths = strings record "paths" "a commit" in
  Ok (sha, List.filter (Grant.covers (Grant.paths grant)) paths)

let page fields (grant : Grant.t) =
  let label = "a page" in
  let* source_id = string fields "source_id" label in
  let* () = if String.equal grant.source_id source_id then Ok ()
    else refuse "the page names a different source than its request" in
  let* sha256 = string fields "sha256" label in
  let* held = array fields "records" label in
  let* material = Masc_result_list.map (records_of grant source_id sha256) held in
  let* commits = match grant.kind with
    | Grant.Repository _ -> Masc_result_list.map (changed grant) held
    | Grant.Board | Grant.Wiki | Grant.Github_pulls | Grant.Artifacts | Grant.Tasks | Grant.Goals | Grant.World_memory -> Ok [] in
  let* next_cursor = nullable_string fields "next_cursor" label in
  let* complete = flag fields "complete" label in
  Ok (Answer (Page { sha256; next_cursor; complete; commits }), List.concat material)

let file fields (grant : Grant.t) ~commit:asked_commit ~path:asked_path =
  let label = "a file" in
  let* source_id = string fields "source_id" label in
  let* sha256 = string fields "sha256" label in
  let* commit = string fields "commit" label in
  let* path = string fields "path" label in
  let* () =
    if String.equal grant.source_id source_id && String.equal commit asked_commit
       && String.equal path asked_path && Grant.covers (Grant.paths grant) path then Ok ()
    else refuse "the file does not match its request and grant" in
  let* content = string fields "content" label in
  match get fields "encoding" with
  | `String "utf-8" ->
    let* pin = cite Pin.Kind.Repo_file (commit ^ ":" ^ path) in
    Ok (Answer (File { sha256 }),
        [ { Material.pin; source_id; sha256; author = Some ""; at = Material.Int 0; title = ""; text = content } ])
  | `String "base64" -> Ok (Answer (File { sha256 }), [])
  | `String other -> refuse ("a file is encoded as " ^ Json.repr_string other)
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> refuse (label ^ " has no string encoding")

let retained fields =
  let label = "a result too large for the frame" in
  let* source_id = nullable_string fields "source_id" label in
  let* sha256 = string fields "retained_sha256" label in
  let* size = integer fields "bytes" label in
  Ok { source_id; sha256; size }

(* A piece and the bytes it carries. *)
let piece fields =
  let label = "a result piece" in
  let* encoding = string fields "encoding" label in
  let* () = if String.equal encoding "base64" then Ok () else refuse "a result piece is not base64" in
  let* content = string fields "content" label in
  let* data = match base64_decode content with
    | Some data -> Ok data
    | None -> refuse "a result piece is not base64: it is not strict base64 text" in
  let* offset = integer fields "offset" label in
  let* next_offset = integer fields "next_offset" label in
  let* () = if next_offset = offset + String.length data then Ok ()
    else refuse "a result piece does not end at its next_offset" in
  let* eof = flag fields "eof" label in
  Ok ({ offset; next_offset; eof }, data)

let parse request result grants =
  let source = Request.source_id request in
  match Json.writable result, List.find_opt (fun (grant : Grant.t) -> Some grant.source_id = source) grants with
  | Error problem, (Some _ | None) -> refuse ("a result the log cannot keep: " ^ Json.describe problem)
  | Ok (), None ->
    refuse ("a read of " ^ Option.value source ~default:"None" ^ ", which the session does not grant")
  | Ok (), Some grant ->
    let* fields = obj result "a read result" in
    let status = get fields "status" in
    (match request, status with
     | Request.Read_records _, `String "records" -> page fields grant
     | Request.Read_file { commit; path; _ }, `String "file" -> file fields grant ~commit ~path
     | (Request.Read_records _ | Request.Read_file _), `String "result_exceeds_frame" ->
       let* retained = retained fields in
       Ok (Retained retained, [])
     | Request.Read_result _, `String "result_chunk" ->
       let* piece, _ = piece fields in
       Ok (Piece piece, [])
     | (Request.Read_records _ | Request.Read_file _ | Request.Read_result _), `String "not_allowed" ->
       let* reason = string fields "reason" "a refusal" in
       Ok (Answer (Refused { reason }), [])
     | (Request.Read_records _ | Request.Read_file _ | Request.Read_result _),
       ((`String _ | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) as status) ->
       refuse (Request.Kind.to_string (Request.kind request) ^ " cannot end as " ^ Json.str status))

let whole request (retained : retained) pieces grants =
  let buffer = Buffer.create 4096 in
  let rec join = function
    | [] -> Ok ()
    | value :: rest ->
      let* fields = obj value "a result piece" in
      let* piece, part = piece fields in
      if piece.offset <> Buffer.length buffer then refuse "result pieces do not follow each other"
      else (Buffer.add_string buffer part; join rest) in
  let* () = join pieces in
  let data = Buffer.contents buffer in
  let* () =
    if String.length data = retained.size
       && String.equal Digestif.SHA256.(digest_string data |> to_hex) retained.sha256
    then Ok ()
    else refuse "the result put together does not match its digest" in
  let* original = match Json.of_string data with
    | Ok value -> Ok value
    | Error problem -> refuse ("the result put together is not JSON: " ^ problem) in
  let* result, material = parse request original grants in
  match result with
  | Answer answer -> Ok (answer, material)
  | Retained _ | Piece _ -> refuse "the result put together is not an answer to its read"

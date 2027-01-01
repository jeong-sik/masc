module Memory = Keeper_memory_os_types
module Digest = Agent_core.Checkpoint_objects
module Key = struct
  type t = Digest.digest
  let compare (a : t) (b : t) = String.compare (a :> string) (b :> string)
end

module Keys = Set.Make (Key)

(* Lists in storage have a canonical order. The same evidence must compare
   equal after a SQLite round trip, regardless of the order of the premises. *)
type digests = Digest.digest list

type 'a evidence =
  { posts : 'a
  ; turns : 'a
  ; conversations : 'a
  ; attachments : 'a
  ; urls : 'a
  }

type t = Posts_only of digests | Linked of digests evidence

let map f { posts; turns; conversations; attachments; urls } =
  { posts = f posts; turns = f turns; conversations = f conversations
  ; attachments = f attachments; urls = f urls }
;;

let empty =
  { posts = Keys.empty; turns = Keys.empty; conversations = Keys.empty
  ; attachments = Keys.empty; urls = Keys.empty }
;;

(* Check the *actual* parent and the comment under the same Board locks.
   A syntactically valid reference to a different public post is insufficient.
   No content, private ID or distinction between rejection and absence escapes. *)
let confirmed_thread store (ref_ : Memory.board_ref) =
  let post_id = Board_types.Post_id.to_string ref_.post_id in
  let post =
    match ref_.comment_id with
    | None -> Board.read_post_for_evidence store ~post_id |> Result.map (fun post -> post, [])
    | Some id ->
      Board.read_comment_and_post store ~comment_id:(Board_types.Comment_id.to_string id)
      |> Result.map (fun ((comment : Board.comment), post) -> post, comment.attachment_ids)
  in
  match post with
  | Ok (post, added) when post.visibility = Board.Public
                          && String.equal (Board.Post_id.to_string post.id) post_id ->
    Some (post, added)
  | Ok _ | Error _ -> None
;;

let include_post roots ((post : Board.post), added) =
  let open Option.Syntax in
  let add keys id = Keys.add (Digest.digest_of_bytes id) keys in
  let* media = Board_tool_attachment.for_evidence post.meta_json in
  let* sources = Board_tool_format.source_urls_for_evidence post.meta_json in
  let rec files keys = function
    | [] -> Some keys
    | id :: rest ->
      let* sha = Attachment_store.parse_id id |> Result.to_option in
      files (add keys (Attachment_store.id_of_sha256 sha)) rest
  in
  let* files_on_post = files roots.attachments post.attachment_ids in
  let* files_on_thread = files files_on_post added in
  let attachments, urls =
    List.fold_left (fun (attachments, urls) -> function
      | Board_tool_attachment.Artifact { reference; _ } ->
        add attachments (Attachment_store.id_of_sha256 reference.sha256), urls
      | Url { url; _ } -> attachments, add urls url)
      (files_on_thread, List.fold_left add roots.urls sources) media
  in
  let turns = match post.origin with
    | Some { turn_ref = Some turn; _ } -> add roots.turns (Ids.Turn_ref.to_string turn)
    | Some { turn_ref = None; _ } | None -> roots.turns
  in
  let conversations = match Option.map String.trim post.thread_id with
    | Some "" | None -> roots.conversations
    | Some id -> add roots.conversations id
  in
  Some { posts = add roots.posts (Board.Post_id.to_string post.id)
       ; turns; conversations; attachments; urls }
;;

let trace ~find source_ids =
  let board = Board_dispatch.started () in
  let marks = Hashtbl.create 16 in
  let rec visit roots = function
    | [] -> if Keys.is_empty roots.posts then None else Some (Linked (map Keys.elements roots))
    | `Leave id :: rest ->
      Hashtbl.replace marks id `Done;
      visit roots rest
    | `Enter id :: rest ->
      match Hashtbl.find_opt marks id with
      | Some `Visiting -> None
      | Some `Done -> visit roots rest
      | None ->
        match find id with
        | None -> None
        | Some (fact : Memory.fact) ->
          match fact.basis with
          | Observed (Transcript | Personal _) -> None
          | Observed (Board source) ->
            let confirmed = Option.bind board (fun store -> confirmed_thread store source) in
            (match Option.bind confirmed (include_post roots) with
             | None -> None
             | Some roots ->
               Hashtbl.add marks id `Done;
               visit roots rest)
          | Derived [] -> None
          | Derived paths ->
            Hashtbl.add marks id `Visiting;
            let next =
              List.fold_left (fun pending (path : Memory.derivation) ->
                List.fold_left (fun todo premise -> `Enter premise :: todo)
                  pending path.premise_ids) (`Leave id :: rest) paths
            in
            visit roots next
  in
  visit empty (List.rev_map (fun id -> `Enter id) source_ids)
;;

(* Lists were sorted and deduplicated at the write/read boundaries.
   Compare each namespace directly, without allocating a set per pair. *)
let rec separate a b =
  match a, b with
  | [], _ | _, [] -> true
  | x :: xs, y :: ys ->
    let order = Key.compare x y in
    if order = 0 then false
    else if order < 0 then separate xs b
    else separate a ys
;;

let disjoint a b =
  match a, b with
  | Linked a, Linked b ->
    separate a.posts b.posts && separate a.turns b.turns
    && separate a.conversations b.conversations && separate a.attachments b.attachments
    && separate a.urls b.urls
  | Posts_only _, _ | Linked _, Posts_only _ -> false
;;

let union a b = List.sort_uniq Stdlib.compare (a @ b)

let posts_field = "posts"
let turns_field = "turns"
let conversations_field = "conversations"
let attachments_field = "attachments"
let urls_field = "urls"

let encode roots = `List (List.map (fun (root : Digest.digest) -> `String (root :> string)) roots)

let to_json = function
  | Posts_only roots -> encode roots
  | Linked { posts; turns; conversations; attachments; urls } ->
    `Assoc [ posts_field, encode posts; turns_field, encode turns
           ; conversations_field, encode conversations; attachments_field, encode attachments
           ; urls_field, encode urls ]
;;

let decode roots =
  let open Result.Syntax in
  let invalid = Error "expected distinct Board thread digests in order" in
  let rec parse reversed = function
    | [] -> Ok (List.rev reversed)
    | `String value :: rest ->
      let* digest = Digest.digest_of_hex value in
      (match reversed with
       | prev :: _ when Key.compare prev digest >= 0 -> invalid
       | _ :: _ | [] -> parse (digest :: reversed) rest)
    | (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `Assoc _) :: _ -> invalid
  in
  parse [] roots
;;

let of_json json =
  let open Result.Syntax in
  let invalid = Error "a Board origin needs at least one public post" in
  match json with
  | `List (_ :: _ as roots) -> Result.map (fun roots -> Posts_only roots) (decode roots)
  | `Assoc _ ->
    let required = [posts_field; turns_field; conversations_field; attachments_field; urls_field] in
    let* _ = Json_decode_fields.object_fields ~context:"Board origins" ~required ~optional:[] json in
    let read key = Result.bind (Json_decode_fields.required_list_field json key) decode in
    let* posts = read posts_field in
    let* turns = read turns_field in
    let* conversations = read conversations_field in
    let* attachments = read attachments_field in
    let* urls = read urls_field in
    if posts = [] then invalid
    else Ok (Linked { posts; turns; conversations; attachments; urls })
  | `List [] | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> invalid
;;

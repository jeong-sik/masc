module Memory = Keeper_memory_os_types
module Digest = Agent_core.Checkpoint_objects
module Threads = Set.Make (struct
    type t = Digest.digest
    let compare (a : t) (b : t) = String.compare (a :> string) (b :> string)
  end)

(* Lists in storage have a canonical order. The same evidence must compare
   equal after a SQLite round trip, regardless of the order of the premises. *)
type t = Digest.digest list

(* Check the *actual* parent and the comment under the same Board locks.
   A syntactically valid reference to a different public post is insufficient.
   No content, private ID or distinction between rejection and absence escapes. *)
let confirmed_thread store (ref_ : Memory.board_ref) =
  let post_id = Board_types.Post_id.to_string ref_.post_id in
  let post =
    match ref_.comment_id with
    | None -> Board.read_post_for_evidence store ~post_id
    | Some id ->
      Board.read_comment_and_post store ~comment_id:(Board_types.Comment_id.to_string id)
      |> Result.map snd
  in
  match post with
  | Ok post when post.visibility = Board.Public
                 && String.equal (Board.Post_id.to_string post.id) post_id ->
    Some (Digest.digest_of_bytes post_id)
  | Ok _ | Error _ -> None
;;

let trace ~find source_ids =
  let board = Board_dispatch.started () in
  let marks = Hashtbl.create 16 in
  let rec visit roots = function
    | [] -> if Threads.is_empty roots then None else Some (Threads.elements roots)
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
            (match Option.bind board (fun store -> confirmed_thread store source) with
             | None -> None
             | Some root ->
               Hashtbl.add marks id `Done;
               visit (Threads.add root roots) rest)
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
  visit Threads.empty (List.rev_map (fun id -> `Enter id) source_ids)
;;

let disjoint a b = Threads.disjoint (Threads.of_list a) (Threads.of_list b)
let union a b = List.sort_uniq Stdlib.compare (a @ b)

let to_json roots = `List (List.map (fun (root : Digest.digest) -> `String (root :> string)) roots)

let of_json json =
  let open Result.Syntax in
  let invalid = Error "expected distinct Board thread digests in order" in
  let rec parse reversed = function
    | [] -> Ok (List.rev reversed)
    | `String value :: rest ->
      let* digest = Digest.digest_of_hex value in
      (match reversed with
       | prev :: _ when Stdlib.compare prev digest >= 0 -> invalid
       | _ :: _ | [] -> parse (digest :: reversed) rest)
    | (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `Assoc _) :: _ -> invalid
  in
  match json with
  | `List (_ :: _ as roots) -> parse [] roots
  | `List [] | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ | `Assoc _ -> invalid
;;

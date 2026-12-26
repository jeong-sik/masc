module Kind = struct
  type t = Board_post | Board_comment | Repo_file | Commit | Wiki_page | Pr | Pr_comment | Artifact | Task | Goal | World_fact

  let all = [ Board_post; Board_comment; Repo_file; Commit; Wiki_page; Pr; Pr_comment; Artifact; Task; Goal; World_fact ]

  let to_string = function
    | Board_post -> "board_post"
    | Board_comment -> "board_comment"
    | Repo_file -> "repo_file"
    | Commit -> "commit"
    | Wiki_page -> "wiki_page"
    | Pr -> "pr"
    | Pr_comment -> "pr_comment"
    | Artifact -> "artifact"
    | Task -> "task"
    | Goal -> "goal"
    | World_fact -> "world_fact"

  let of_string text = List.find_opt (fun kind -> String.equal (to_string kind) text) all
end

type t =
  | Board_post of { post_id : string }
  | Board_comment of { post_id : string; comment_id : string }
  | Repo_file of { commit : string; path : string }
  | Commit of { commit : string }
  | Wiki_page of { name : string; revision : int }
  | Artifact of { id : string; revision : int }
  | Task of { id : string; digest : string }
  | Goal of { id : string; digest : string }
  | World_fact of { id : string; digest : string }
  | Pr of { number : int; merge_commit : string }
  | Pr_review of { number : int; review_id : int }
  | Pr_comment of { number : int; comment_id : int }

let kind = function
  | Board_post _ -> Kind.Board_post
  | Board_comment _ -> Kind.Board_comment
  | Repo_file _ -> Kind.Repo_file
  | Commit _ -> Kind.Commit
  | Wiki_page _ -> Kind.Wiki_page
  | Artifact _ -> Kind.Artifact
  | Task _ -> Kind.Task
  | Goal _ -> Kind.Goal
  | World_fact _ -> Kind.World_fact
  | Pr _ -> Kind.Pr
  | Pr_review _ | Pr_comment _ -> Kind.Pr_comment

let to_text = function
  | Board_post { post_id } -> post_id
  | Board_comment { post_id; comment_id } -> post_id ^ "/" ^ comment_id
  | Repo_file { commit; path } -> commit ^ ":" ^ path
  | Commit { commit } -> commit
  | Wiki_page { name; revision } -> name ^ "@" ^ string_of_int revision
  | Artifact { id; revision } -> id ^ "@" ^ string_of_int revision
  | Task { id; digest } | Goal { id; digest } | World_fact { id; digest } -> id ^ "@" ^ digest
  | Pr { number; merge_commit } -> string_of_int number ^ "@" ^ merge_commit
  | Pr_review { number; review_id } -> string_of_int number ^ "/r" ^ string_of_int review_id
  | Pr_comment { number; comment_id } -> string_of_int number ^ "/c" ^ string_of_int comment_id

let hex = function '0' .. '9' | 'a' .. 'f' -> true | _ -> false
let digit = function '0' .. '9' -> true | _ -> false

(* A Board id: the prefix, then lowercase hex. *)
let hex_id text prefix =
  let start = String.length prefix in
  String.starts_with ~prefix text && String.length text > start
  && String.for_all hex (String.sub text start (String.length text - start))

(* A full commit id, SHA-1 or SHA-256, as the host accepts it. *)
let object_id text = (String.length text = 40 || String.length text = 64) && String.for_all hex text

let positive text =
  if text <> "" && text.[0] <> '0' && String.for_all digit text then int_of_string_opt text else None

(* A wiki page name as the wiki writes it: lowercase a-z, digits and -, with
   no - at either end. *)
let page_name text =
  let last = String.length text - 1 in
  last >= 0
  && String.for_all (function 'a' .. 'z' | '0' .. '9' | '-' -> true | _ -> false) text
  && text.[0] <> '-' && text.[last] <> '-'

(* Python's str.partition and str.rpartition, without the separator. *)
let partition text separator =
  match String.index_opt text separator with
  | Some at -> (String.sub text 0 at, String.sub text (at + 1) (String.length text - at - 1))
  | None -> (text, "")

let rpartition text separator =
  match String.rindex_opt text separator with
  | Some at -> (String.sub text 0 at, String.sub text (at + 1) (String.length text - at - 1))
  | None -> ("", text)

let snapshot_pin make text =
  let id, digest = rpartition text '@' in
  if id <> "" && String.equal (String.trim id) id && String_util.is_lowercase_sha256_hex digest
  then Some (make id digest)
  else None

let shape kind text =
  match kind with
  | Kind.Board_post -> if hex_id text "p-" then Some (Board_post { post_id = text }) else None
  | Kind.Board_comment ->
    let post_id, comment_id = partition text '/' in
    if hex_id post_id "p-" && hex_id comment_id "c-" then Some (Board_comment { post_id; comment_id }) else None
  | Kind.Repo_file ->
    let commit, path = partition text ':' in
    if object_id commit && path <> "" && not (String.starts_with ~prefix:"/" path)
       && not (List.mem ".." (String.split_on_char '/' path))
    then Some (Repo_file { commit; path })
    else None
  | Kind.Commit -> if object_id text then Some (Commit { commit = text }) else None
  | Kind.Wiki_page ->
    let name, revision = rpartition text '@' in
    (match positive revision with
     | Some revision when page_name name -> Some (Wiki_page { name; revision })
     | Some _ | None -> None)
  | Kind.Artifact ->
    let id, revision = rpartition text '@' in
    (match positive revision with
     | Some revision when Shared_types.Published_artifact_id.valid id -> Some (Artifact { id; revision })
     | Some _ | None -> None)
  | Kind.Task -> snapshot_pin (fun id digest -> Task { id; digest }) text
  | Kind.Goal -> snapshot_pin (fun id digest -> Goal { id; digest }) text
  | Kind.World_fact -> snapshot_pin (fun id digest -> World_fact { id; digest }) text
  | Kind.Pr ->
    let number, merge_commit = partition text '@' in
    (match positive number with
     | Some number when object_id merge_commit -> Some (Pr { number; merge_commit })
     | Some _ | None -> None)
  | Kind.Pr_comment ->
    let number, rest = partition text '/' in
    let tail = if rest = "" then "" else String.sub rest 1 (String.length rest - 1) in
    (match positive number, positive tail, String.starts_with ~prefix:"r" rest, String.starts_with ~prefix:"c" rest with
     | Some number, Some review_id, true, false -> Some (Pr_review { number; review_id })
     | Some number, Some comment_id, false, true -> Some (Pr_comment { number; comment_id })
     | (Some _ | None), (Some _ | None), (true | false), (true | false) -> None)

let parse kind text =
  match shape kind text with
  | Some pin -> Ok pin
  | None -> Error (`Log_error (Addon_records_json.repr_string text ^ " is not a " ^ Kind.to_string kind ^ " pin"))

let parse_named kind text =
  match Kind.of_string kind with
  | Some kind -> parse kind text
  | None -> Error (`Log_error ("source.kind " ^ kind ^ " is not a kind this package cites"))

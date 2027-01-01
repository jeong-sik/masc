let args = [ "blame"; "--porcelain"; "--no-textconv"; "--encoding=UTF-8" ]
let index_args = [ "ls-files"; "--cached"; "-z" ]

module Commits = Map.Make (String)

type origin =
  | Uncommitted
  | Commit of { hash : string; author : string; timestamp_ms : int }

type span = { first : int; last : int; origin : origin }

let fields = function
  | Uncommitted -> [ "kind", `String "uncommitted" ]
  | Commit { hash; author; timestamp_ms } ->
    [ "kind", `String "commit"; "hash", `String hash; "author", `String author
    ; "timestamp_ms", `Int timestamp_ms ]

let to_json file_path { first; last; origin } =
  `Assoc
    ([ "file_path", `String file_path; "line_start", `Int first; "line_end", `Int last ]
     @ fields origin)

let positive s =
  match int_of_string_opt s with
  | Some n when n > 0 && Int.to_string n = s -> Some n
  | Some _ | None -> None

let object_name s =
  (String.length s = 40 || String.length s = 64)
  && Server_git_log.valid_commit_hash s

(* Git emits a counted header for the first line of a group and a short
   header for each following line. The TAB begins the actual file text,
   including an empty line. A header without its text is incomplete. *)
let header line =
  let open Option.Syntax in
  match String.split_on_char ' ' line with
  | [ hash; source; target; count ] when object_name hash ->
    let* source = positive source in
    let* target = positive target in
    let* count = positive count in
    if source > max_int - count || target > max_int - count then None
    else Some (hash, source, target, count)
  | _ -> None

let content line = String.starts_with ~prefix:"\t" line

let rec continuation hash source target left lines =
  if left = 0 then Some lines
  else
    match lines with
    | head :: text :: rest when content text ->
      (match String.split_on_char ' ' head with
       | [ id; original; current ]
         when id = hash && positive original = Some source && positive current = Some target ->
         continuation hash (source + 1) (target + 1) (left - 1) rest
       | _ -> None)
    | _ -> None

let origin hash author timestamp_ms =
  if String.for_all (Char.equal '0') hash then Uncommitted
  else Commit { hash; author; timestamp_ms }

(* A commit can recur after a different commit. Its metadata is emitted
   on first use and belongs to its object name, never to the previous row. *)
let details known hash lines =
  let open Option.Syntax in
  let rec read author at = function
    | [] -> None
    | line :: rest when content line ->
      let prior = Commits.find_opt hash known in
      (match author, at with
       | None, None -> let+ value = prior in known, value, rest
       | Some name, Some time ->
         let value = origin hash name time in
         if Option.for_all (( = ) value) prior then
           Some (Commits.add hash value known, value, rest)
         else None
       | Some _, None | None, Some _ -> None)
    | line :: rest ->
      let key, value =
        match String.index_opt line ' ' with
        | None -> line, ""
        | Some n -> String.sub line 0 n, String.sub line (n + 1) (String.length line - n - 1)
      in
      (match key with
       | "author" ->
         if Option.is_some author || String.trim value = "" || not (String.is_valid_utf_8 value)
         then None else read (Some value) at rest
       | "author-time" ->
         let* time = Server_git_log.authored_ms value in
         if Option.is_some at then None else read author (Some time) rest
       | _ when key = "" || (key.[0] < 'a' || key.[0] > 'z') || object_name key -> None
       | _ -> read author at rest)
  in
  read None None lines

let response ~file_path lines =
  let rec read next known spans = function
    | [] -> Ok (`List (List.rev_map (to_json file_path) spans))
    | line :: rest ->
      let group =
        let open Option.Syntax in
        let* hash, source, target, count = header line in
        if target <> next then None
        else
          let* known, origin, rest = details known hash rest in
          let+ more = continuation hash (source + 1) (target + 1) (count - 1) rest in
          let last = target + count - 1 in
          let spans =
            match spans with
            | previous :: other when previous.origin = origin -> { previous with last } :: other
            | _ -> { first = target; last; origin } :: spans
          in
          last + 1, known, spans, more
      in
      match group with
      | Some (next, known, spans, more) -> read next known spans more
      | None -> Error (Printf.sprintf "Unreadable Git blame at line %d" next)
  in
  read 1 Commits.empty [] lines

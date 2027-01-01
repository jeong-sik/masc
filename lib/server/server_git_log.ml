(* Keep abbreviations usable as the commit of a file comparison. *)
let valid_commit_hash s =
  let n = String.length s in
  n >= 4 && n <= 64
  && String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) s

(* An author as well as a subject may contain tabs. NUL separates fields
   within a row. Git's %s keeps the subject on one line. *)
let args ~limit =
  [ "log"; Printf.sprintf "-n%d" limit; "--no-show-signature"; "--encoding=UTF-8"
  ; "--pretty=format:%h%x00%at%x00%an%x00%s"
  ]

let authored_ms at =
  let open Option.Syntax in
  let* seconds = int_of_string_opt at in
  (* %at writes decimal seconds. Refuse other OCaml integer spellings
     and times that cannot be displayed or converted without wrapping. *)
  if Int.to_string seconds <> at || seconds < min_int / 1000 || seconds > max_int / 1000 then None
  else
    let+ _ = Ptime.of_float_s (Float.of_int seconds) in
    seconds * 1000

let commit line =
  match String.split_on_char '\000' line with
  | [ hash; at; author; subject ]
    when valid_commit_hash hash && String.is_valid_utf_8 author && String.is_valid_utf_8 subject ->
    let open Option.Syntax in
    let+ timestamp_ms = authored_ms at in
    `Assoc
      [ "hash", `String hash
      ; "timestamp_ms", `Int timestamp_ms
      ; "author", `String author
      ; "subject", `String subject
      ]
  | _ -> None

let response lines =
  let rec read index commits = function
    | [] -> Ok (`Assoc [ "ok", `Bool true; "commits", `List (List.rev commits) ])
    | line :: rest ->
      match commit line with
      | Some item -> read (index + 1) (item :: commits) rest
      | None -> Error (Printf.sprintf "Unreadable Git history at row %d" index)
  in
  read 1 [] lines

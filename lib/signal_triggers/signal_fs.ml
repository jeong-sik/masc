(* One name's pattern, as fnmatch._translate makes it: a star for any run
   of characters, else a test of one character. *)
type token = Star | One of (Uchar.t -> bool)
type part = Recursive | Exact of string | Pattern of token array
type glob = part list

type glob_error = Empty | Holds_nul | Not_utf8 | Absolute | Parent_traversal | No_part | Names_directories

let separator = '/'
let other_separator = '\\'
let nul = '\000'
let recursive = "**"
let current = "."
let parent = ".."
let negation = '!'
let range = '-'
let class_open = '['
let class_close = ']'
let star = '*'
let question = '?'

let uchars text =
  let rec go index acc =
    if index >= String.length text then Some (Array.of_list (List.rev acc))
    else
      let decode = String.get_utf_8_uchar text index in
      if Uchar.utf_decode_is_valid decode then go (index + Uchar.utf_decode_length decode) (Uchar.utf_decode_uchar decode :: acc)
      else None in
  go 0 []

let is_char c u = Uchar.equal u (Uchar.of_char c)
let code = Uchar.to_int

let first chunk = if Array.length chunk > 0 then Some chunk.(0) else None
let last chunk = if Array.length chunk > 0 then Some chunk.(Array.length chunk - 1) else None

(* A range from the end of one chunk to the start of the next is empty
   when the end is past the start: both characters go, and the chunks
   join. Right to left, as fnmatch._translate does it. *)
let without_empty_ranges chunks =
  match List.rev chunks with
  | [] -> []
  | final :: earlier ->
    List.fold_left
      (fun kept before ->
        match kept, last before with
        | after :: rest, Some stop -> (
          match first after with
          | Some start when code stop > code start ->
            Array.append (Array.sub before 0 (Array.length before - 1)) (Array.sub after 1 (Array.length after - 1)) :: rest
          | Some _ | None -> before :: kept)
        | [], _ | _, None -> before :: kept)
      [ final ] earlier

(* The chunks of a set's text: split at a hyphen, the next search
   starting two characters past it, as fnmatch._translate splits. *)
let chunks_of stuff =
  let length = Array.length stuff in
  if not (Array.exists (is_char range) stuff) then [ stuff ]
  else begin
    let find from = let rec go k = if k >= length then None else if is_char range stuff.(k) then Some k else go (k + 1) in go from in
    let rec split start from acc =
      match find from with None -> (start, List.rev acc) | Some k -> split (k + 1) (k + 3) (Array.sub stuff start (k - start) :: acc) in
    let start, chunks = split 0 (if is_char negation stuff.(0) then 2 else 1) [] in
    let tail = Array.sub stuff start (length - start) in
    let chunks =
      if Array.length tail > 0 then chunks @ [ tail ]
      else
        (* A hyphen last: the last chunk ends with it. *)
        match List.rev chunks with
        | final :: earlier -> List.rev (Array.append final [| Uchar.of_char range |] :: earlier)
        | [] -> [ [| Uchar.of_char range |] ] in
    without_empty_ranges chunks
  end

(* What the regex class fnmatch._translate writes for a set's text
   matches. Each chunk's characters are literal, but its first is the end
   of a range from the chunk before and its last the start of a range to
   the chunk after. A leading [!] negates. *)
let character_class stuff =
  match chunks_of stuff with
  | [ only ] when Array.length only = 0 -> fun _ -> false
  | [ only ] when Array.length only = 1 && is_char negation only.(0) -> fun _ -> true
  | chunks ->
    let negated = match chunks with first_chunk :: _ -> Option.fold ~none:false ~some:(is_char negation) (first first_chunk) | [] -> false in
    let count = List.length chunks in
    let singles =
      List.concat
        (List.mapi
           (fun k chunk ->
             let low = if k = 0 && negated then 1 else if k = 0 then 0 else 1 in
             let high = if k < count - 1 then Array.length chunk - 1 else Array.length chunk in
             if high > low then Array.to_list (Array.sub chunk low (high - low)) else [])
           chunks) in
    let ranges =
      List.filter_map Fun.id
        (List.mapi (fun k chunk -> if k = 0 then None else Option.bind (last (List.nth chunks (k - 1))) (fun low -> Option.map (fun high -> (low, high)) (first chunk))) chunks) in
    fun u ->
      let inside = List.exists (Uchar.equal u) singles || List.exists (fun (low, high) -> code low <= code u && code u <= code high) ranges in
      inside <> negated

(* fnmatch._translate of one part. *)
let tokens pattern =
  let length = Array.length pattern in
  let rec go i acc =
    if i >= length then Array.of_list (List.rev acc)
    else
      let c = pattern.(i) in
      if is_char star c then
        let rec skip j = if j < length && is_char star pattern.(j) then skip (j + 1) else j in
        go (skip (i + 1)) (Star :: acc)
      else if is_char question c then go (i + 1) (One (fun _ -> true) :: acc)
      else if is_char class_open c then begin
        let j = i + 1 in
        let j = if j < length && is_char negation pattern.(j) then j + 1 else j in
        let j = if j < length && is_char class_close pattern.(j) then j + 1 else j in
        let rec close j = if j < length && not (is_char class_close pattern.(j)) then close (j + 1) else j in
        let j = close j in
        if j >= length then go (i + 1) (One (Uchar.equal c) :: acc)
        else go (j + 1) (One (character_class (Array.sub pattern (i + 1) (j - i - 1))) :: acc)
      end
      else go (i + 1) (One (Uchar.equal c) :: acc) in
  go 0 []

(* A full match, backtracking to the last star. *)
let matches tokens name =
  let n = Array.length tokens and m = Array.length name in
  let rec go t c star =
    if c = m then
      let rec rest t = t = n || (match tokens.(t) with Star -> rest (t + 1) | One _ -> false) in
      rest t
    else if t < n then
      match tokens.(t) with
      | Star -> go (t + 1) c (Some (t, c))
      | One test when test name.(c) -> go (t + 1) (c + 1) star
      | One _ -> retry star
    else retry star
  and retry = function Some (t, c) -> go (t + 1) (c + 1) (Some (t, c + 1)) | None -> false in
  go 0 0 None

let is_magic c = Char.equal c star || Char.equal c question || Char.equal c class_open

let parse text =
  let parts = List.filter (fun part -> String.length part > 0 && not (String.equal part current)) (String.split_on_char separator text) in
  List.fold_right
    (fun part parts ->
      Result.bind parts (fun parts ->
          match uchars part with
          | None -> Error Not_utf8
          | Some _ when String.equal part recursive -> Ok (Recursive :: parts)
          | Some chars when String.exists is_magic part -> Ok (Pattern (tokens chars) :: parts)
          | Some _ -> Ok (Exact part :: parts)))
    parts (Ok [])

let glob text =
  let split = List.concat_map (String.split_on_char other_separator) (String.split_on_char separator text) in
  if String.length text = 0 then Error Empty
  else if String.contains text nul then Error Holds_nul
  else if Char.equal text.[0] separator || Char.equal text.[0] other_separator then Error Absolute
  else if List.exists (String.equal parent) split then Error Parent_traversal
  else
    match parse text with
    | Error _ as error -> error
    | Ok [] -> Error No_part
    | Ok _ when Char.equal text.[String.length text - 1] separator -> Error Names_directories
    | Ok parts -> Ok parts

type file = { size : int; modified : float }
type entry = Directory | File of file | Other

type tree = {
  lstat : string list -> entry option;
  read_dir : string list -> (string * entry) list option;
}

module Paths = Map.Make (String)

type snapshot = file Paths.t

let key path = String.concat (String.make 1 separator) path
let add path entry snapshot = match entry with File file -> Paths.add (key path) file snapshot | Directory | Other -> snapshot

(* A directory's entries whose names are UTF-8, with the names' characters. *)
let names tree path =
  match tree.read_dir path with
  | None -> []
  | Some entries -> List.filter_map (fun (name, entry) -> Option.map (fun chars -> (name, chars, entry)) (uchars name)) entries

(* The directory at [path] and every directory under it, depth first. *)
let directories tree path =
  let rec go found = function
    | [] -> found
    | path :: stack ->
      let below = List.filter_map (fun (name, _, entry) -> match entry with Directory -> Some (path @ [ name ]) | File _ | Other -> None) (names tree path) in
      go (path :: found) (List.rev_append below stack) in
  go [] [ path ]

let rec without_recursive = function Recursive :: rest -> without_recursive rest | (Exact _ | Pattern _) :: _ as rest -> rest | [] -> []

let rec select tree parts path snapshot =
  match parts with
  | [] -> snapshot
  | Recursive :: rest -> (
    let under = directories tree path in
    match without_recursive rest with
    | [] ->
      List.fold_left
        (fun snapshot directory -> List.fold_left (fun snapshot (name, _, entry) -> add (directory @ [ name ]) entry snapshot) snapshot (names tree directory))
        snapshot under
    | rest -> List.fold_left (fun snapshot directory -> select tree rest directory snapshot) snapshot under)
  | Exact name :: rest -> (
    let path = path @ [ name ] in
    match rest, tree.lstat path with
    | [], Some entry -> add path entry snapshot
    | _ :: _, Some Directory -> select tree rest path snapshot
    | [], None | _ :: _, (Some (File _ | Other) | None) -> snapshot)
  | Pattern tokens :: rest ->
    List.fold_left
      (fun snapshot (name, chars, entry) ->
        match matches tokens chars, rest, entry with
        | false, _, _ -> snapshot
        | true, [], entry -> add (path @ [ name ]) entry snapshot
        | true, _ :: _, Directory -> select tree rest (path @ [ name ]) snapshot
        | true, _ :: _, (File _ | Other) -> snapshot)
      snapshot (names tree path)

let scan tree glob = select tree glob [] Paths.empty
let files snapshot = List.map (fun (path, file) -> (path, file.size)) (Paths.bindings snapshot)

type change = Created of { path : string; size : int } | Modified of { path : string; size : int } | Deleted of { path : string }

let diff ~previous current =
  let present =
    Paths.fold
      (fun path file changes ->
        match Paths.find_opt path previous with
        | None -> Created { path; size = file.size } :: changes
        | Some before when before.size <> file.size || not (Float.equal before.modified file.modified) ->
          Modified { path; size = file.size } :: changes
        | Some _ -> changes)
      current [] in
  let gone = Paths.fold (fun path _ changes -> if Paths.mem path current then changes else Deleted { path } :: changes) previous [] in
  List.rev_append present (List.rev gone)

let signal ~directory change =
  let event, path, size =
    match change with
    | Created { path; size } -> ("created", path, [ ("size", `Int size) ])
    | Modified { path; size } -> ("modified", path, [ ("size", `Int size) ])
    | Deleted { path } -> ("deleted", path, []) in
  (Signal_kind.Fs_watch, [ ("directory", `String directory); ("event", `String event); ("path", `String path) ] @ size)

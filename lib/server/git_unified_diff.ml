type patch = string list

type error =
  | Not_one_file
  | Malformed of string

(* [--raw] prints [:<modes, object names and kind>] TAB [path] for each changed
   file. A path read literally names itself or what lies below it, so the
   entries as deep as [path] are that file. The spellings are not compared:
   git quotes an unusual name (its slashes stay as they are), and on macOS it
   answers a decomposed name composed. *)
let patch_of_file ~path lines =
  let depth path =
    List.length (List.filter (fun part -> part <> "") (String.split_on_char '/' path))
  in
  let is_listed line = String.starts_with ~prefix:":" line in
  let is_the_file line =
    match String.split_on_char '\t' line with
    | [ _change; name ] -> Int.equal (depth name) (depth path)
    | _ -> false
  in
  match List.take_while is_listed lines, List.drop_while is_listed lines with
  | [], [] -> Ok None
  | [], _ :: _ -> Error (Malformed "git printed a patch without the list of its files")
  | (_ :: _ as listed), patch ->
      if List.for_all is_the_file listed then Ok (Some patch) else Error Not_one_file

type hunk = {
  old_start : int;
  old_count : int;
  new_start : int;
  new_count : int;
  section : string option;
}

type row =
  | Hunk of hunk
  | Context of { old_line : int; new_line : int; text : string }
  | Added of { new_line : int; text : string }
  | Deleted of { old_line : int; text : string }

type no_hunk_change =
  | File_added
  | File_deleted
  | Mode_changed of { old_mode : string; new_mode : string }
  | Binary_changed

let hunk_open = "@@ "
let hunk_close = " @@"

(* A line number or count is plain decimal digits. [int_of_string_opt] alone
   would also take "-1", "+1", "0x1" and "1_0", and a negative count would
   keep a hunk open past its end. *)
let parse_natural s =
  if String.equal s "" || not (String.for_all (fun c -> c >= '0' && c <= '9') s) then None
  else int_of_string_opt s

(* "-12,4" or "+12" (a missing count means one line). *)
let parse_range ~sign token =
  let n = String.length token in
  if n < 2 || token.[0] <> sign then None
  else
    match String.split_on_char ',' (String.sub token 1 (n - 1)) with
    | [ start ] -> Option.map (fun start -> (start, 1)) (parse_natural start)
    | [ start; count ] -> (
        match (parse_natural start, parse_natural count) with
        | Some start, Some count -> Some (start, count)
        | _ -> None)
    | _ -> None

let find_sub s ~sub ~from =
  let n = String.length s and m = String.length sub in
  let rec matches_at i k =
    k >= m || (Char.equal s.[i + k] sub.[k] && matches_at i (k + 1))
  in
  let rec scan i =
    if i + m > n then None
    else if matches_at i 0 then Some i
    else scan (i + 1)
  in
  scan from

(* "@@ -a,b +c,d @@ section" *)
let parse_hunk_header line =
  let open_len = String.length hunk_open in
  match find_sub line ~sub:hunk_close ~from:open_len with
  | None -> None
  | Some close_at -> (
      let ranges = String.sub line open_len (close_at - open_len) in
      let after = close_at + String.length hunk_close in
      let line_len = String.length line in
      (* git separates optional section context from the closing marker with one space. *)
      let section_result =
        if after >= line_len then Ok None
        else if not (Char.equal line.[after] ' ') then Error ()
        else
          match String.sub line (after + 1) (line_len - after - 1) with
          | "" -> Ok None
          | text -> Ok (Some text)
      in
      match section_result, String.split_on_char ' ' ranges with
      | Ok section, [ old_range; new_range ] -> (
          match (parse_range ~sign:'-' old_range, parse_range ~sign:'+' new_range) with
          | Some (old_start, old_count), Some (new_start, new_count) ->
              Some { old_start; old_count; new_start; new_count; section }
          | _ -> None)
      | (Error () | Ok _), _ -> None)

type state =
  | Between_hunks
  | In_hunk of { old_line : int; new_line : int; old_left : int; new_left : int }

let body_text line = String.sub line 1 (String.length line - 1)

let parse lines =
  let rec go state acc = function
    | [] -> (
        match state with
        | Between_hunks | In_hunk { old_left = 0; new_left = 0; _ } -> Ok (List.rev acc)
        | In_hunk { old_left; new_left; _ } ->
            Error
              (Printf.sprintf "git diff ended with %d old and %d new hunk lines unread"
                 old_left new_left))
    | line :: rest -> (
        match state with
        | In_hunk { old_left = 0; new_left = 0; _ } -> go Between_hunks acc (line :: rest)
        | Between_hunks ->
            if String.starts_with ~prefix:hunk_open line then
              match parse_hunk_header line with
              | None -> Error "malformed hunk header"
              | Some h ->
                  go
                    (In_hunk
                       { old_line = h.old_start; new_line = h.new_start;
                         old_left = h.old_count; new_left = h.new_count })
                    (Hunk h :: acc) rest
            else
              (* File headers: diff --git, index, mode, ---, +++, Binary. *)
              go Between_hunks acc rest
        | In_hunk { old_line; new_line; old_left; new_left } -> (
            (* An empty string has no marker; reading [line.[0]] would raise. *)
            let marker = if String.equal line "" then None else Some line.[0] in
            match marker with
            | Some ' ' when old_left > 0 && new_left > 0 ->
                go
                  (In_hunk
                     { old_line = old_line + 1; new_line = new_line + 1;
                       old_left = old_left - 1; new_left = new_left - 1 })
                  (Context { old_line; new_line; text = body_text line } :: acc)
                  rest
            | Some '-' when old_left > 0 ->
                go
                  (In_hunk
                     { old_line = old_line + 1; new_line; old_left = old_left - 1; new_left })
                  (Deleted { old_line; text = body_text line } :: acc)
                  rest
            | Some '+' when new_left > 0 ->
                go
                  (In_hunk
                     { old_line; new_line = new_line + 1; old_left; new_left = new_left - 1 })
                  (Added { new_line; text = body_text line } :: acc)
                  rest
            (* "\ No newline at end of file" belongs to the line before it. *)
            | Some '\\' -> go state acc rest
            | Some _ | None ->
                (* The message never quotes the line: it is file content. *)
                Error
                  (Printf.sprintf
                     "diff line without a matching marker with %d old and %d new lines left"
                     old_left new_left)))
  in
  go Between_hunks [] lines

let classify_no_hunk_change lines =
  let mode prefix =
    List.find_map
      (fun line ->
        if String.starts_with ~prefix line
           && String.length line = String.length prefix + 6
        then
          let mode = String.sub line (String.length prefix) 6 in
          if String.for_all (fun c -> c >= '0' && c <= '7') mode then Some mode else None
        else None)
      lines
  in
  match List.filter (String.starts_with ~prefix:"diff --git ") lines with
  | [ _ ] ->
      if List.exists
           (fun line ->
             (String.starts_with ~prefix:"Binary files " line
              && String.ends_with ~suffix:" differ" line)
             || String.equal line "GIT binary patch")
           lines
      then Some Binary_changed
      else if Option.is_some (mode "new file mode ") then Some File_added
      else if Option.is_some (mode "deleted file mode ") then Some File_deleted
      else (
        match mode "old mode ", mode "new mode " with
        | Some old_mode, Some new_mode -> Some (Mode_changed { old_mode; new_mode })
        | _ -> None)
  | _ -> None

let no_hunk_change_to_json change =
  let kind, fields =
    match change with
    | File_added -> "file_added", []
    | File_deleted -> "file_deleted", []
    | Mode_changed { old_mode; new_mode } ->
        "mode_changed", [ ("old_mode", `String old_mode); ("new_mode", `String new_mode) ]
    | Binary_changed -> "binary", []
  in
  `Assoc (("kind", `String kind) :: fields)

let row_to_json = function
  | Hunk { old_start; old_count; new_start; new_count; section } ->
      `Assoc
        ([ ("kind", `String "hunk"); ("oldStart", `Int old_start);
           ("oldCount", `Int old_count); ("newStart", `Int new_start);
           ("newCount", `Int new_count) ]
        @ match section with Some s -> [ ("section", `String s) ] | None -> [])
  | Context { old_line; new_line; text } ->
      `Assoc
        [ ("kind", `String "context"); ("oldLine", `Int old_line);
          ("newLine", `Int new_line); ("text", `String text) ]
  | Added { new_line; text } ->
      `Assoc
        [ ("kind", `String "add"); ("oldLine", `Null);
          ("newLine", `Int new_line); ("text", `String text) ]
  | Deleted { old_line; text } ->
      `Assoc
        [ ("kind", `String "delete"); ("oldLine", `Int old_line);
          ("newLine", `Null); ("text", `String text) ]

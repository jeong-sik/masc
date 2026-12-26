open Result.Syntax

type directive =
  | Title
  | Subtitle
  | Artist
  | Other_text
  | Capo
  | Track
  | Staff
  | Instrument
  | Key_signature
  | Clef
  | Section
  | Tempo
  | Time_signature
  | Tuning
  | Repeat_open
  | Repeat_close
  | Alternate_endings

type t =
  | Directive of { kind : directive; name : string }
  | Unknown_directive of string
  | Quoted of string
  | Effect of string
  | Chord of { members : string; length : Alphatex_rhythm.length option }
  | Bar
  | Word of string

let directive_of_name name =
  match String.lowercase_ascii name with
  | "title" -> Some Title
  | "subtitle" -> Some Subtitle
  | "artist" -> Some Artist
  | "album" | "words" | "music" | "copyright" | "tab" | "instructions" | "notices" ->
      Some Other_text
  | "capo" -> Some Capo
  | "track" -> Some Track
  | "staff" -> Some Staff
  | "instrument" -> Some Instrument
  | "ks" | "key" -> Some Key_signature
  | "clef" -> Some Clef
  | "section" -> Some Section
  | "tempo" -> Some Tempo
  | "ts" -> Some Time_signature
  | "tuning" -> Some Tuning
  | "ro" -> Some Repeat_open
  | "rc" -> Some Repeat_close
  | "ae" -> Some Alternate_endings
  | _ -> None

let between source start stop = String.sub source start (stop - start)

(* Each reader below takes the text and the index after the character that
   opened the token, and gives the token and the index after it. *)

let block_comment_stop source start =
  let limit = String.length source in
  let rec find index =
    if index + 1 >= limit then Error (Alphatex_failure.Unclosed Comment)
    else if source.[index] = '*' && source.[index + 1] = '/' then Ok (index + 2)
    else find (index + 1)
  in
  find start

let directive source start =
  let stop = Alphatex_text.(stop_of is_letter) source start in
  if stop = start then Error Alphatex_failure.Backslash_without_name
  else
    let name = between source start stop in
    let token =
      match directive_of_name name with
      | Some kind -> Directive { kind; name }
      | None -> Unknown_directive name
    in
    Ok (token, stop)

(* A backslash keeps the character after it, so an escaped quote does not end
   the string. *)
let quoted_string source start =
  let limit = String.length source in
  let text = Buffer.create 32 in
  let rec collect index =
    if index >= limit then Error (Alphatex_failure.Unclosed Quoted_string)
    else
      match source.[index] with
      | '"' -> Ok (Quoted (Buffer.contents text), index + 1)
      | '\\' when index + 1 < limit ->
          Buffer.add_char text source.[index + 1];
          collect (index + 2)
      | char ->
          Buffer.add_char text char;
          collect (index + 1)
  in
  collect start

let effect_group source start =
  match String.index_from_opt source start '}' with
  | Some close -> Ok (Effect (between source start close), close + 1)
  | None -> Error (Alphatex_failure.Unclosed Effect_group)

(* A member's effect group may hold brackets of its own ([{b (0 4)}]), so the
   chord closes at the first [)] outside braces. *)
let chord_close source start =
  let limit = String.length source in
  let rec find index braces =
    if index >= limit then Error (Alphatex_failure.Unclosed Chord)
    else
      match source.[index] with
      | ')' when braces = 0 -> Ok index
      | '{' -> find (index + 1) (braces + 1)
      | '}' when braces > 0 -> find (index + 1) (braces - 1)
      | _ -> find (index + 1) braces
  in
  find start 0

let bracketed_chord source start =
  let* close = chord_close source start in
  let members = between source start close in
  let dot = close + 1 in
  if dot >= String.length source || source.[dot] <> '.' then
    Ok (Chord { members; length = None }, dot)
  else
    let stop = Alphatex_text.(stop_of is_digit) source (dot + 1) in
    if stop = dot + 1 then Error Alphatex_failure.Chord_dot_without_duration
    else
      match Alphatex_rhythm.length_of_digits (between source (dot + 1) stop) with
      | Some length -> Ok (Chord { members; length = Some length }, stop)
      | None -> Error (Alphatex_failure.Duration_outside_subset (between source dot stop))

let ends_word = function
  | '(' | ')' | '{' | '}' | '"' | '|' | '\\' -> true
  | char -> Alphatex_text.is_space char

let read source =
  let limit = String.length source in
  let is_at index char = index < limit && source.[index] = char in
  let rec scan tokens index =
    if index >= limit then Ok (List.rev tokens)
    else
      let next = index + 1 in
      let take read =
        let* token, stop = read source next in
        scan (token :: tokens) stop
      in
      match source.[index] with
      | char when Alphatex_text.is_space char -> scan tokens next
      | '/' when is_at next '/' ->
          scan tokens (Alphatex_text.stop_of (fun char -> char <> '\n') source next)
      | '/' when is_at next '*' ->
          let* stop = block_comment_stop source (next + 1) in
          scan tokens stop
      | '\\' -> take directive
      | '"' -> take quoted_string
      | '{' -> take effect_group
      | '(' -> take bracketed_chord
      | '|' -> scan (Bar :: tokens) next
      | (')' | '}') as char -> Error (Alphatex_failure.Closes_nothing char)
      | _ ->
          let stop = Alphatex_text.stop_of (fun char -> not (ends_word char)) source index in
          scan (Word (between source index stop) :: tokens) stop
  in
  scan [] 0

let word = function
  | Word text :: rest -> Some (text, rest)
  | [] | (Directive _ | Unknown_directive _ | Quoted _ | Effect _ | Chord _ | Bar) :: _ ->
      None

let quoted = function
  | Quoted text :: rest -> Some (text, rest)
  | [] | (Directive _ | Unknown_directive _ | Effect _ | Chord _ | Bar | Word _) :: _ ->
      None

let group = function
  | Effect text :: rest -> Some (text, rest)
  | [] | (Directive _ | Unknown_directive _ | Quoted _ | Chord _ | Bar | Word _) :: _ ->
      None

let chord = function
  | Chord { members; length } :: rest -> Some ((members, length), rest)
  | [] | (Directive _ | Unknown_directive _ | Quoted _ | Effect _ | Bar | Word _) :: _ ->
      None

let skip_quoted tokens =
  match quoted tokens with
  | Some (_, rest) -> rest
  | None -> tokens

let take_words read tokens =
  let rec take taken tokens =
    let read_head (text, rest) = Option.map (fun value -> (value, rest)) (read text) in
    match Option.bind (word tokens) read_head with
    | Some (value, rest) -> take (value :: taken) rest
    | None -> (List.rev taken, tokens)
  in
  take [] tokens

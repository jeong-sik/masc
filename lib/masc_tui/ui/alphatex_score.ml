open Result.Syntax
module Token = Alphatex_token

type t = {
  tuning : string list;
  measures : Alphatex_bars.measure list;
  title : string option;
  subtitle : string option;
  tempo : int option;
  time_signature : (int * int) option;
}

(* What has been read so far. The latest [\title], [\subtitle], [\tempo] and
   [\ts] win. *)
type state = {
  said_tuning : string list option;
  has_track : bool;
  has_staff : bool;
  has_instrument : bool;
  said_title : string option;
  said_subtitle : string option;
  said_tempo : int option;
  said_meter : (int * int) option;
  bars : Alphatex_bars.t;
}

let nothing_read =
  { said_tuning = None
  ; has_track = false
  ; has_staff = false
  ; has_instrument = false
  ; said_title = None
  ; said_subtitle = None
  ; said_tempo = None
  ; said_meter = None
  ; bars = Alphatex_bars.empty
  }

let default_tuning = [ "e"; "B"; "G"; "D"; "A"; "E" ]

(* More lines than any fretted instrument has; past it the input is not a
   tuning, and each line is a row in every measure a reader draws. *)
let max_strings = 12

let tuning state = Option.value state.said_tuning ~default:default_tuning
let strings state = List.length (tuning state)

(* {1 Directives}

   Each reads its arguments from the tokens after its name, and gives the
   state and the tokens that are left. *)

let argument ~directive argument = function
  | Some taken -> Ok taken
  | None -> Error (Alphatex_failure.Missing_argument { directive; argument })

let quoted ~directive tokens =
  argument ~directive Alphatex_failure.Quoted_text (Token.quoted tokens)

let digits ~directive expected tokens =
  let* word, rest = argument ~directive expected (Token.word tokens) in
  if Alphatex_text.is_number word then Ok (word, rest)
  else Error (Alphatex_failure.Missing_argument { directive; argument = expected })

let set_bars state change = { state with bars = change state.bars }

let read_key_signature state ~directive tokens =
  let* name, rest =
    argument ~directive Alphatex_failure.Key_signature_name (Token.word tokens)
  in
  match Alphatex_notation.key_of_name name with
  | None -> Error (Alphatex_failure.Invalid_key_signature name)
  | Some key ->
      let set bars = Alphatex_bars.set bars (fun setting -> { setting with key }) in
      Ok (set_bars state set, rest)

let read_clef state ~directive tokens =
  let* name, rest = argument ~directive Alphatex_failure.Clef_name (Token.word tokens) in
  match Alphatex_notation.clef_of_name name with
  | None -> Error (Alphatex_failure.Invalid_clef name)
  | Some clef ->
      let set bars = Alphatex_bars.set bars (fun setting -> { setting with clef }) in
      Ok (set_bars state set, rest)

(* A number no int holds is read, and the header omits it the way it omits one
   that was not said. *)
let read_tempo state ~directive tokens =
  (* [\tempo 120], [\tempo 120 "Allegro"] and [\tempo "Moderato" 96]. *)
  let+ tempo, rest =
    digits ~directive Alphatex_failure.Number (Token.skip_quoted tokens)
  in
  ( { (set_bars state Alphatex_bars.note_change) with said_tempo = int_of_string_opt tempo }
  , Token.skip_quoted rest )

let read_time_signature state ~directive tokens =
  let* top, rest = digits ~directive Alphatex_failure.Two_numbers tokens in
  let+ bottom, rest = digits ~directive Alphatex_failure.Two_numbers rest in
  let top = int_of_string_opt top and bottom = int_of_string_opt bottom in
  let said_meter =
    match top, bottom with
    | Some top, Some bottom -> Some (top, bottom)
    | Some _, None | None, (Some _ | None) -> None
  in
  let set bars =
    Alphatex_bars.set bars (fun setting -> { setting with meter = (top, bottom) })
  in
  ({ (set_bars state set) with said_meter }, rest)

(* The two-string form says a section marker before its name. Neither label
   starts another timeline. *)
let read_section state ~directive tokens =
  let+ _, rest = quoted ~directive tokens in
  (set_bars state Alphatex_bars.note_change, Token.skip_quoted rest)

let name_at_head tokens =
  match Token.quoted tokens with
  | Some _ as quoted -> quoted
  | None -> Token.word tokens

let instrument name =
  if Alphatex_notation.is_fretted_instrument name then Ok ()
  else Error (Alphatex_failure.Unsupported_instrument name)

(* A MIDI instrument does not move an explicit fret, but its own strings may
   differ, so a beat under one needs a [\tuning]. *)
let read_instrument state ~directive tokens =
  if Alphatex_bars.started state.bars then Error Alphatex_failure.Instrument_after_music
  else
    let* name, rest =
      argument ~directive Alphatex_failure.Instrument_name (name_at_head tokens)
    in
    let+ () = instrument name in
    ({ state with has_instrument = true }, rest)

(* Whether the properties of a track name its instrument. *)
let track_properties text =
  let* tokens = Token.read text in
  if List.is_empty tokens then Ok false
  else
    let name =
      match Token.word tokens with
      | Some ("instrument", rest) -> name_at_head rest
      | Some _ | None -> None
    in
    match name with
    | Some (name, []) ->
        let+ () = instrument name in
        true
    | Some (_, _ :: _) | None -> Error (Alphatex_failure.Unsupported_track_properties text)

(* The names label the one part, and are not music. *)
let read_track state tokens =
  if state.has_track || state.has_staff || Alphatex_bars.started state.bars then
    Error Alphatex_failure.Additional_track
  else
    let tokens = Token.skip_quoted (Token.skip_quoted tokens) in
    let+ has_instrument, rest =
      match Token.group tokens with
      | None -> Ok (false, tokens)
      | Some (text, rest) ->
          let+ has_instrument = track_properties text in
          (has_instrument, rest)
    in
    ( { state with
        has_track = true
      ; has_instrument = state.has_instrument || has_instrument
      }
    , rest )

let staff_properties text =
  let* tokens = Token.read text in
  match Token.take_words Option.some tokens with
  | ([] | [ "tabs" ] | [ "score"; "tabs" ] | [ "tabs"; "score" ]), [] -> Ok ()
  | _, _ -> Error (Alphatex_failure.Unsupported_staff_properties text)

let read_staff state tokens =
  if state.has_staff || Alphatex_bars.started state.bars then
    Error Alphatex_failure.Additional_staff
  else
    let+ rest =
      match Token.group tokens with
      | None -> Ok tokens
      | Some (text, rest) ->
          let+ () = staff_properties text in
          rest
    in
    ({ state with has_staff = true }, rest)

(* The names end at the first token that is not one, which is where the music
   resumes. *)
let line_names tokens = Token.take_words Alphatex_notation.line_name tokens

let tuning_lines tokens =
  match Token.chord tokens with
  | None -> Ok (line_names tokens)
  | Some ((members, Some _), _) -> Error (Alphatex_failure.Invalid_tuning_group members)
  | Some ((members, None), rest) -> (
      let* grouped = Token.read members in
      match line_names grouped with
      | names, [] -> Ok (names, rest)
      | _, _ :: _ -> Error (Alphatex_failure.Invalid_tuning_group members))

(* The tuning names every line of the score, so it comes before the first
   measure. *)
let read_tuning state ~directive tokens =
  if Option.is_some state.said_tuning then Error Alphatex_failure.Second_tuning
  else if Alphatex_bars.started state.bars then Error Alphatex_failure.Tuning_after_music
  else
    let* names, rest = tuning_lines tokens in
    match List.length names with
    | 0 ->
        Error (Alphatex_failure.Missing_argument { directive; argument = Note_names })
    | strings when strings > max_strings ->
        Error (Alphatex_failure.Too_many_strings strings)
    | _ -> Ok ({ state with said_tuning = Some names }, rest)

(* A repeat count is drawn, so unlike a tempo one that no int holds is
   refused. *)
let read_repeat_close state ~directive tokens =
  let* count, rest = digits ~directive Alphatex_failure.Number tokens in
  match int_of_string_opt count with
  | Some plays when plays >= 1 ->
      Ok (set_bars state (Alphatex_bars.close_repeat ~plays), rest)
  | Some _ | None -> Error (Alphatex_failure.Repeat_count_out_of_range count)

(* alphaTab numbers the passes 1 to 31. *)
let ending digits =
  match int_of_string_opt digits with
  | Some ending when Alphatex_text.is_number digits && ending >= 1 && ending <= 31 ->
      Ok ending
  | Some _ | None -> Error (Alphatex_failure.Alternate_ending_out_of_range digits)

(* The numbers end at the first token that is not one, which is where the
   music resumes. *)
let bare_endings tokens =
  let rec collect found tokens =
    match Token.word tokens with
    | Some (digits, rest) when Alphatex_text.is_number digits ->
        let* ending = ending digits in
        collect (ending :: found) rest
    | Some _ | None -> Ok (List.rev found, tokens)
  in
  collect [] tokens

(* [\ae (1 2 3)] is alphaTab's own form, and [\ae 1 2 3] is read too. *)
let endings tokens =
  match Token.chord tokens with
  | Some ((members, None), rest) ->
      let grouped = List.map ending (Alphatex_text.words members) in
      if List.is_empty grouped || List.exists Result.is_error grouped then
        Error (Alphatex_failure.Alternate_ending_out_of_range members)
      else
        let+ bare, rest = bare_endings rest in
        (List.filter_map Result.to_option grouped @ bare, rest)
  | Some ((_, Some _), _) | None -> bare_endings tokens

let read_alternate_endings state ~directive tokens =
  let* endings, rest = endings tokens in
  match endings with
  | [] -> Error (Alphatex_failure.Missing_argument { directive; argument = Numbers })
  | _ :: _ ->
      let add bars = Alphatex_bars.add_endings bars endings in
      Ok (set_bars state add, rest)

let read_directive state ~name:directive kind tokens =
  let state = set_bars state Alphatex_bars.before_directive in
  match (kind : Token.directive) with
  | Title ->
      let+ title, rest = quoted ~directive tokens in
      ({ state with said_title = Some title }, rest)
  | Subtitle ->
      let+ subtitle, rest = quoted ~directive tokens in
      ({ state with said_subtitle = Some subtitle }, rest)
  | Artist | Other_text ->
      let+ _, rest = quoted ~directive tokens in
      (state, rest)
  | Capo ->
      let+ _, rest = digits ~directive Alphatex_failure.Number tokens in
      (state, rest)
  | Section -> read_section state ~directive tokens
  | Key_signature -> read_key_signature state ~directive tokens
  | Clef -> read_clef state ~directive tokens
  | Track -> read_track state tokens
  | Staff -> read_staff state tokens
  | Instrument -> read_instrument state ~directive tokens
  | Tempo -> read_tempo state ~directive tokens
  | Time_signature -> read_time_signature state ~directive tokens
  | Tuning -> read_tuning state ~directive tokens
  | Repeat_open -> Ok (set_bars state Alphatex_bars.open_repeat, tokens)
  | Repeat_close -> read_repeat_close state ~directive tokens
  | Alternate_endings -> read_alternate_endings state ~directive tokens

(* {1 Beats}

   A token outside the subset fails the score. Skipped, it would take its beat
   with it, and every note after it would sit on the wrong count. *)

let add_beat state ?length notes =
  if state.has_instrument && Option.is_none state.said_tuning then
    Error Alphatex_failure.Instrument_without_tuning
  else Ok { state with bars = Alphatex_bars.add state.bars ?length notes }

(* The length [written] gives after its first [from] characters. *)
let length_after ~from written =
  let digits = String.sub written from (String.length written - from) in
  Option.to_result
    (Alphatex_rhythm.length_of_digits digits)
    ~none:(Alphatex_failure.Duration_outside_subset written)

let read_note state word =
  let* note, length =
    Alphatex_note.of_word ~strings:(strings state)
      ~held:(Alphatex_bars.held state.bars) word
  in
  add_beat state ?length [ note ]

let read_word state word =
  match word.[0] with
  | ':' ->
      let+ length = length_after ~from:1 word in
      set_bars state (fun bars -> Alphatex_bars.set_length bars length)
  | ('r' | 'R') when String.length word = 1 -> add_beat state []
  | ('r' | 'R') when word.[1] = '.' ->
      let written = String.sub word 1 (String.length word - 1) in
      let* length = length_after ~from:1 written in
      add_beat state ~length []
  (* A duration written after a beat's effects ([19.2{v f}.4]) is a word of
     its own. *)
  | '.' when String.length word > 1 -> (
      let* length = length_after ~from:1 word in
      match Alphatex_bars.set_latest_length state.bars length with
      | Some bars -> Ok { state with bars }
      | None -> Error (Alphatex_failure.Not_a_note word))
  | _ -> read_note state word

let read_chord state ?length members =
  let* notes =
    Alphatex_note.of_chord ~strings:(strings state)
      ~held:(Alphatex_bars.held state.bars) members
  in
  add_beat state ?length notes

let read_effect state text =
  let+ bars =
    match Alphatex_rhythm.markup text with
    | Technique -> Alphatex_bars.mark_latest state.bars
    | Rhythm reshape -> Alphatex_bars.reshape_latest state.bars ~markup:text reshape
    | Unsupported -> Error (Alphatex_failure.Unsupported_rhythm text)
  in
  { state with bars }

let finish state =
  match Alphatex_bars.measures state.bars with
  | [] -> Error Alphatex_failure.No_music
  | _ :: _ as measures ->
      Ok
        { tuning = tuning state
        ; measures
        ; title = state.said_title
        ; subtitle = state.said_subtitle
        ; tempo = state.said_tempo
        ; time_signature = state.said_meter
        }

let rec read_tokens state = function
  | [] -> finish state
  | Token.Directive { kind; name } :: rest ->
      let* state, rest = read_directive state ~name kind rest in
      read_tokens state rest
  | Token.Unknown_directive name :: _ -> Error (Alphatex_failure.Unknown_directive name)
  | Token.Quoted _ :: _ -> Error Alphatex_failure.Quoted_without_metadata
  | Token.Effect text :: rest ->
      let* state = read_effect state text in
      read_tokens state rest
  | Token.Chord { members; length } :: rest ->
      let* state = read_chord state ?length members in
      read_tokens state rest
  | Token.Bar :: rest -> read_tokens (set_bars state Alphatex_bars.close) rest
  (* A lone [.] separates the directives from the music and is no beat. *)
  | Token.Word "." :: rest when not (Alphatex_bars.started state.bars) ->
      read_tokens state rest
  | Token.Word word :: rest ->
      let* state = read_word state word in
      read_tokens state rest

let read source =
  let* tokens = Token.read source in
  read_tokens nothing_read tokens

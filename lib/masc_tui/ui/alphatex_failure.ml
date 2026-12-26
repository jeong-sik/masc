type unclosed =
  | Comment
  | Quoted_string
  | Effect_group
  | Chord

type argument =
  | Quoted_text
  | Key_signature_name
  | Clef_name
  | Instrument_name
  | Number
  | Two_numbers
  | Note_names
  | Numbers

type t =
  | Unclosed of unclosed
  | Closes_nothing of char
  | Backslash_without_name
  | Unknown_directive of string
  | Missing_argument of { directive : string; argument : argument }
  | Second_tuning
  | Tuning_after_music
  | Invalid_tuning_group of string
  | Additional_track
  | Additional_staff
  | Unsupported_track_properties of string
  | Unsupported_staff_properties of string
  | Unsupported_instrument of string
  | Instrument_without_tuning
  | Instrument_after_music
  | Invalid_key_signature of string
  | Invalid_clef of string
  | Quoted_without_metadata
  | Duration_outside_subset of string
  | Chord_dot_without_duration
  | Empty_chord
  | Not_a_note of string
  | Fret_out_of_range of string
  | Chord_string_twice of int
  | Tie_without_note of int
  | Tie_to_dead_note of int
  | Effect_without_note
  | Unsupported_rhythm of string
  | No_music
  | Too_many_strings of int
  | String_past_tuning of { string : int; strings : int }
  | Repeat_count_out_of_range of string
  | Alternate_ending_out_of_range of string

(* A failure quotes the text that caused it, and that text is as long as its
   author made it. A reader shows its start. *)
let quoted_limit = 24

let quoted text =
  let shown =
    if String.length text <= quoted_limit then text
    else String_util.utf8_prefix ~max_bytes:quoted_limit text ^ "\xe2\x80\xa6"
  in
  (* The text is the author's, and the sentence is printed. The terminal
     sanitizer every other TUI row uses escapes C0, DEL, C1 (raw and UTF-8),
     malformed UTF-8 and invisible code points such as bidi controls. It runs
     after the cut, so the limit counts the author's characters, not the
     escapes. *)
  Masc_tui_term.Grapheme.sanitize_controls shown

let argument_text = function
  | Quoted_text -> "a quoted string"
  | Key_signature_name -> "a key signature"
  | Clef_name -> "a clef name"
  | Instrument_name -> "a guitar or bass program or name"
  | Number -> "a number"
  | Two_numbers -> "two numbers"
  | Note_names -> "note names"
  | Numbers -> "numbers"

let to_text = function
  | Unclosed Comment -> "an unclosed comment"
  | Unclosed Quoted_string -> "an unclosed quoted string"
  | Unclosed Effect_group -> "an unclosed effect group"
  | Unclosed Chord -> "an unclosed chord"
  | Closes_nothing char -> Printf.sprintf "a '%c' that closes nothing" char
  | Backslash_without_name -> "a '\\' with no directive name"
  | Unknown_directive name ->
      Printf.sprintf "the \\%s directive is not in the subset" (quoted name)
  | Missing_argument { directive; argument } ->
      Printf.sprintf "\\%s expects %s" (quoted directive) (argument_text argument)
  | Second_tuning -> "a second \\tuning directive"
  | Tuning_after_music -> "a \\tuning after the first note"
  | Invalid_tuning_group text ->
      Printf.sprintf "\\tuning expects only note names in (%s)" (quoted text)
  | Additional_track -> "only one initial \\track can be drawn"
  | Additional_staff -> "only one initial \\staff can be drawn"
  | Unsupported_track_properties text ->
      Printf.sprintf "track properties {%s} are outside the subset" (quoted text)
  | Unsupported_staff_properties text ->
      Printf.sprintf "staff properties {%s} do not select supported tablature" (quoted text)
  | Unsupported_instrument name ->
      Printf.sprintf "instrument \"%s\" is not a supported guitar or bass" (quoted name)
  | Instrument_without_tuning -> "an instrument requires explicit \\tuning before the music"
  | Instrument_after_music -> "an \\instrument after the first note cannot be drawn"
  | Invalid_key_signature name ->
      Printf.sprintf "\"%s\" is not a key signature" (quoted name)
  | Invalid_clef name ->
      Printf.sprintf "\"%s\" is not a clef" (quoted name)
  | Quoted_without_metadata -> "a quoted string with no metadata directive before it"
  | Duration_outside_subset what ->
      Printf.sprintf "a duration \"%s\" outside :1 :2 :4 :8 :16" (quoted what)
  | Chord_dot_without_duration -> "a '.' after a chord with no duration"
  | Empty_chord -> "an empty chord"
  | Not_a_note word ->
      Printf.sprintf "\"%s\" is not a note (fret.string)" (quoted word)
  | Fret_out_of_range fret ->
      Printf.sprintf "fret %s is not a fret this draws" (quoted fret)
  | Chord_string_twice string ->
      Printf.sprintf "a chord with two notes on string %d" string
  | Tie_without_note string ->
      Printf.sprintf "a tie on string %d with no note on that string in its bar or the three before"
        string
  | Tie_to_dead_note string -> Printf.sprintf "a tie on string %d holds a dead note" string
  | Effect_without_note -> "an effect with no note before it"
  | Unsupported_rhythm markup ->
      Printf.sprintf "{%s} changes a beat's length, which this does not draw"
        (quoted markup)
  | No_music -> "no notes or rests"
  | Too_many_strings strings -> Printf.sprintf "a tuning of %d strings" strings
  | String_past_tuning { string; strings } ->
      Printf.sprintf "string %d on a %d-string tuning" string strings
  | Repeat_count_out_of_range count ->
      Printf.sprintf "a repeat count of \"%s\" is not 1 or more" (quoted count)
  | Alternate_ending_out_of_range ending ->
      Printf.sprintf "an alternate ending of \"%s\" is not 1 to 31" (quoted ending)

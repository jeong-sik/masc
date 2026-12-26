type mode =
  | Major
  | Minor

type key = {
  fifths : int;
  mode : mode;
}

(* The finite vocabulary of AlphaTex1EnumMappings.keySignature. *)
let key_of_name name =
  let key fifths mode = Some { fifths; mode } in
  match String.lowercase_ascii name with
  | "cb" | "cbmajor" -> key (-7) Major
  | "gb" | "gbmajor" -> key (-6) Major
  | "db" | "dbmajor" -> key (-5) Major
  | "ab" | "abmajor" -> key (-4) Major
  | "eb" | "ebmajor" -> key (-3) Major
  | "bb" | "bbmajor" -> key (-2) Major
  | "f" | "fmajor" -> key (-1) Major
  | "c" | "cmajor" -> key 0 Major
  | "g" | "gmajor" -> key 1 Major
  | "d" | "dmajor" -> key 2 Major
  | "a" | "amajor" -> key 3 Major
  | "e" | "emajor" -> key 4 Major
  | "b" | "bmajor" -> key 5 Major
  | "f#" | "f#major" -> key 6 Major
  | "c#" | "c#major" -> key 7 Major
  | "abminor" | "abm" -> key (-7) Minor
  | "ebminor" | "ebm" -> key (-6) Minor
  | "bbminor" | "bbm" -> key (-5) Minor
  | "fminor" | "fm" -> key (-4) Minor
  | "cminor" | "cm" -> key (-3) Minor
  | "gminor" | "gm" -> key (-2) Minor
  | "dminor" | "dm" -> key (-1) Minor
  | "aminor" | "am" -> key 0 Minor
  | "eminor" | "em" -> key 1 Minor
  | "bminor" | "bm" -> key 2 Minor
  | "f#minor" | "f#m" -> key 3 Minor
  | "c#minor" | "c#m" -> key 4 Minor
  | "g#minor" | "g#m" -> key 5 Minor
  | "d#minor" | "d#m" -> key 6 Minor
  | "a#minor" | "a#m" -> key 7 Minor
  | _ -> None

type clef =
  | Neutral
  | C3
  | C4
  | F4
  | G2

let clef_of_name name =
  match String.lowercase_ascii name with
  | "neutral" | "n" -> Some Neutral
  | "c3" | "alto" | "c" -> Some C3
  | "c4" | "tenor" -> Some C4
  | "f4" | "bass" | "f" -> Some F4
  | "g2" | "treble" | "g" -> Some G2
  | _ -> None

type setting = {
  meter : int option * int option;
  key : key;
  clef : clef;
}

let initial_setting =
  { meter = (Some 4, Some 4); key = { fifths = 0; mode = Major }; clef = G2 }

let letters_and_digits name =
  String.lowercase_ascii name
  |> String.to_seq
  |> Seq.filter (fun char -> Alphatex_text.(is_letter char || is_digit char))
  |> String.of_seq

let is_fretted_program digits =
  match int_of_string_opt digits with
  | Some program -> program >= 24 && program <= 39
  | None -> false

let is_fretted_instrument name =
  match letters_and_digits name with
  | "guitar" | "acousticguitar" | "nylonguitar" | "steelguitar"
  | "classicalguitar" | "electricguitar" | "cleanguitar" | "jazzguitar"
  | "overdriveguitar" | "bass" | "electricbass"
  | "acousticguitarnylon" | "acousticguitarsteel" | "electricguitarjazz"
  | "electricguitarclean" | "electricguitarmuted" | "overdrivenguitar"
  | "distortionguitar" | "guitarharmonics" | "acousticbass"
  | "electricbassfinger" | "electricbasspick" | "fretlessbass"
  | "slapbass1" | "slapbass2" | "synthbass1" | "synthbass2" ->
      true
  | _ -> Alphatex_text.is_number name && is_fretted_program name

let line_name word =
  let after start = String.sub word start (String.length word - start) in
  let named length =
    if Alphatex_text.is_number (after length) then Some (String.sub word 0 length) else None
  in
  if String.length word < 2 then None
  else
    match word.[0], word.[1] with
    | ('a' .. 'g' | 'A' .. 'G'), ('#' | 'b') -> named 2
    | ('a' .. 'g' | 'A' .. 'G'), _ -> named 1
    | _, _ -> None

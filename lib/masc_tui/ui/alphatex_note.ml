open Result.Syntax

type attack =
  | Struck
  | Muted
  | Tied

type t = {
  fret : string;
  on_string : int;
  marked : bool;
  attack : attack;
}

(* What stands where the fret goes. A tie has no fret of its own until the
   note it holds is found. *)
type written_fret =
  | Fret of string
  | Dead
  | Tie

type written = {
  written_fret : written_fret;
  written_string : int;
  length : Alphatex_rhythm.length option;
}

let max_fret_digits = 2

let read_fret ~word = function
  | "x" -> Ok Dead
  | "-" -> Ok Tie
  | digits when not (Alphatex_text.is_number digits) -> Error (Alphatex_failure.Not_a_note word)
  | digits when String.length digits > max_fret_digits ->
      Error (Alphatex_failure.Fret_out_of_range digits)
  | digits -> Ok (Fret digits)

let read_string ~word digits =
  match int_of_string_opt digits with
  | Some on_string when Alphatex_text.is_number digits -> Ok on_string
  | Some _ | None -> Error (Alphatex_failure.Not_a_note word)

let read_length ~word digits =
  if not (Alphatex_text.is_number digits) then Error (Alphatex_failure.Not_a_note word)
  else
    match Alphatex_rhythm.length_of_digits digits with
    | Some length -> Ok (Some length)
    | None -> Error (Alphatex_failure.Duration_outside_subset ("." ^ digits))

let read word =
  match String.split_on_char '.' word with
  | [] | [ _ ] -> Error (Alphatex_failure.Not_a_note word)
  | fret :: on_string :: rest ->
      let* written_fret = read_fret ~word fret in
      let* written_string = read_string ~word on_string in
      let+ length =
        match rest with
        | [] -> Ok None
        | [ digits ] -> read_length ~word digits
        | _ :: _ :: _ -> Error (Alphatex_failure.Not_a_note word)
      in
      { written_fret; written_string; length }

let on_tuning ~strings { written_string = string; _ } =
  if string >= 1 && string <= strings then Ok string
  else Error (Alphatex_failure.String_past_tuning { string; strings })

(* The text a dead note draws where its fret goes, as alphaTex writes it. *)
let dead_fret = "x"

let sound ~held ~marked ~on_string written =
  match written.written_fret with
  | Fret fret -> Ok { fret; on_string; marked; attack = Struck }
  | Dead -> Ok { fret = dead_fret; on_string; marked; attack = Muted }
  | Tie -> (
      match held on_string with
      | None -> Error (Alphatex_failure.Tie_without_note on_string)
      | Some { attack = Muted; _ } -> Error (Alphatex_failure.Tie_to_dead_note on_string)
      | Some { fret; attack = Struck | Tied; _ } ->
          Ok { fret; on_string; marked; attack = Tied })

let of_word ~strings ~held word =
  let* written = read word in
  let* on_string = on_tuning ~strings written in
  let+ note = sound ~held ~marked:false ~on_string written in
  (note, written.length)

(* The words of a chord, and whether an effect group follows each. The group
   may stand against its word or after a space. *)
let members text =
  let limit = String.length text in
  let rec collect found index =
    if index >= limit then Ok (List.rev found)
    else if Alphatex_text.is_space text.[index] then collect found (index + 1)
    else if text.[index] = '{' then
      match String.index_from_opt text index '}', found with
      | None, _ -> Error (Alphatex_failure.Unclosed Effect_group)
      | Some _, [] -> Error Alphatex_failure.Effect_without_note
      | Some close, (word, _) :: earlier -> (
          let markup = String.sub text (index + 1) (close - index - 1) in
          match Alphatex_rhythm.markup markup with
          | Technique -> collect ((word, true) :: earlier) (close + 1)
          | Rhythm _ | Unsupported ->
              Error
                (Alphatex_failure.Unsupported_rhythm
                   (String.concat " " (Alphatex_text.words markup))))
    else
      let in_word char = not (Alphatex_text.is_space char || char = '{') in
      let stop = Alphatex_text.stop_of in_word text index in
      collect ((String.sub text index (stop - index), false) :: found) stop
  in
  collect [] 0

let of_chord ~strings ~held text =
  let rec read_members notes = function
    | [] -> Ok (List.rev notes)
    | (word, marked) :: rest ->
        let* written = read word in
        let* () =
          match written.length with
          | None -> Ok ()
          | Some _ -> Error (Alphatex_failure.Not_a_note word)
        in
        let* on_string = on_tuning ~strings written in
        if List.exists (fun note -> Int.equal note.on_string on_string) notes then
          Error (Alphatex_failure.Chord_string_twice on_string)
        else
          let* note = sound ~held ~marked ~on_string written in
          read_members (note :: notes) rest
  in
  let* members = members text in
  match members with
  | [] -> Error Alphatex_failure.Empty_chord
  | _ :: _ -> read_members [] members

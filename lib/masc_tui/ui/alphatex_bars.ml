open Result.Syntax

type beat = {
  start : int;
  span : int;
  duration : Alphatex_rhythm.duration;
  marked : bool;
  notes : Alphatex_note.t list;
}

type measure = {
  ticks : int;
  beats : beat list;
  repeat_start : bool;
  repeat_end : int option;
  endings : int list;
}

(* A beat before its place is known, which takes the whole measure. *)
type sounding = {
  duration : Alphatex_rhythm.duration;
  marked : bool;
  notes : Alphatex_note.t list;
}

(* [soundings] is newest first, so the beat an effect belongs to is at hand.
   [changed] is what keeps an empty bar at the end of a score. *)
type bar = {
  soundings : sounding list;
  repeat_start : bool;
  repeat_end : int option;
  endings : int list;
  changed : bool;
}

type t = {
  closed : bar list;  (* newest first *)
  open_bar : bar;
  length : Alphatex_rhythm.length;
  setting : Alphatex_notation.setting;
  setting_before : Alphatex_notation.setting;  (* of the newest closed bar *)
}

let empty_bar =
  { soundings = []; repeat_start = false; repeat_end = None; endings = []; changed = false }

let empty =
  { closed = []
  ; open_bar = empty_bar
  ; length = Alphatex_rhythm.Quarter
  ; setting = Alphatex_notation.initial_setting
  ; setting_before = Alphatex_notation.initial_setting
  }

let started bars =
  not (List.is_empty bars.open_bar.soundings && List.is_empty bars.closed)

let close bars =
  let changed = bars.open_bar.changed || bars.setting <> bars.setting_before in
  { bars with
    closed = { bars.open_bar with changed } :: bars.closed
  ; open_bar = empty_bar
  ; setting_before = bars.setting
  }

let before_directive bars =
  if List.is_empty bars.open_bar.soundings then bars else close bars

let add bars ?length notes =
  let length = Option.value length ~default:bars.length in
  let sounding = { duration = Plain length; marked = false; notes } in
  let open_bar =
    { bars.open_bar with soundings = sounding :: bars.open_bar.soundings }
  in
  { bars with open_bar; length }

let set_length bars length = { bars with length }

let set_latest_length bars length =
  match bars.open_bar.soundings with
  | [] -> None
  | latest :: earlier ->
      let latest = { latest with duration = Alphatex_rhythm.Plain length } in
      Some
        { bars with
          open_bar = { bars.open_bar with soundings = latest :: earlier }
        ; length
        }

(* A bar line may stand between a beat and its effect. *)
let change_latest bars change =
  match bars.open_bar.soundings, bars.closed with
  | latest :: earlier, _ ->
      let+ latest = change latest in
      { bars with open_bar = { bars.open_bar with soundings = latest :: earlier } }
  | [], ({ soundings = latest :: earlier; _ } as bar) :: closed ->
      let+ latest = change latest in
      { bars with closed = { bar with soundings = latest :: earlier } :: closed }
  | [], ({ soundings = []; _ } :: _ | []) -> Error Alphatex_failure.Effect_without_note

let written_length : Alphatex_rhythm.duration -> Alphatex_rhythm.length option = function
  | Plain length | Dotted length | Double_dotted length | Triplet length -> Some length
  | Grace -> None

let reshape_latest bars ~markup reshape =
  change_latest bars (fun sounding ->
      match written_length sounding.duration with
      | Some length -> Ok { sounding with duration = reshape length; marked = true }
      | None -> Error (Alphatex_failure.Unsupported_rhythm markup))

let mark_latest bars =
  change_latest bars (fun sounding ->
      let marked (note : Alphatex_note.t) = { note with marked = true } in
      Ok { sounding with notes = List.map marked sounding.notes })

(* Note.findTieOrigin, _maxOffsetForSameLineSearch. *)
let tie_bars_back = 3

let held bars on_string =
  List.to_seq bars.closed |> Seq.take tie_bars_back |> Seq.cons bars.open_bar
  |> Seq.concat_map (fun bar -> List.to_seq bar.soundings)
  |> Seq.find_map (fun sounding ->
         List.find_opt
           (fun (note : Alphatex_note.t) -> Int.equal note.on_string on_string)
           sounding.notes)

let change_open bars change =
  { bars with open_bar = { (change bars.open_bar) with changed = true } }

let open_repeat bars = change_open bars (fun bar -> { bar with repeat_start = true })

let close_repeat bars ~plays =
  change_open bars (fun bar -> { bar with repeat_end = Some plays })

let add_endings bars endings =
  change_open bars (fun bar -> { bar with endings = bar.endings @ endings })

let note_change bars = change_open bars Fun.id
let set bars change = { bars with setting = change bars.setting }

(* Each beat starts where the one before it ended. *)
let measure (bar : bar) =
  let place (sounding : sounding) (beats, start) =
    let span = Alphatex_rhythm.ticks sounding.duration in
    let beat =
      { start
      ; span
      ; duration = sounding.duration
      ; marked = sounding.marked
      ; notes = sounding.notes
      }
    in
    (beat :: beats, start + span)
  in
  let beats, ticks = List.fold_right place bar.soundings ([], 0) in
  { ticks
  ; beats = List.rev beats
  ; repeat_start = bar.repeat_start
  ; repeat_end = bar.repeat_end
  ; endings = List.sort_uniq Int.compare bar.endings
  }

(* ModelUtils.trimEmptyBarsAtEnd. *)
let rec without_empty_end = function
  | { soundings = []; changed = false; _ } :: earlier -> without_empty_end earlier
  | bars -> bars

let measures bars =
  let bars = (close bars).closed in
  if List.for_all (fun bar -> List.is_empty bar.soundings) bars then []
  else List.rev_map measure (without_empty_end bars)

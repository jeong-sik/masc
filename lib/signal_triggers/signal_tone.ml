type key = One | Two | Three | A | Four | Five | Six | B | Seven | Eight | Nine | C | Star | Zero | Hash | D

let rows = [| 697.0; 770.0; 852.0; 941.0 |]
let columns = [| 1209.0; 1336.0; 1477.0; 1633.0 |]

(* DTMF_MAP: a row of the pad per row tone, a column per column tone. *)
let pad = [| [| One; Two; Three; A |]; [| Four; Five; Six; B |]; [| Seven; Eight; Nine; C |]; [| Star; Zero; Hash; D |] |]

let key_to_string = function
  | One -> "1"
  | Two -> "2"
  | Three -> "3"
  | A -> "A"
  | Four -> "4"
  | Five -> "5"
  | Six -> "6"
  | B -> "B"
  | Seven -> "7"
  | Eight -> "8"
  | Nine -> "9"
  | C -> "C"
  | Star -> "*"
  | Zero -> "0"
  | Hash -> "#"
  | D -> "D"

(* str.upper() makes A to D only of a to d. *)
let key_of_string = function
  | "1" -> Some One
  | "2" -> Some Two
  | "3" -> Some Three
  | "A" | "a" -> Some A
  | "4" -> Some Four
  | "5" -> Some Five
  | "6" -> Some Six
  | "B" | "b" -> Some B
  | "7" -> Some Seven
  | "8" -> Some Eight
  | "9" -> Some Nine
  | "C" | "c" -> Some C
  | "*" -> Some Star
  | "0" -> Some Zero
  | "#" -> Some Hash
  | "D" | "d" -> Some D
  | _ -> None

let position = function
  | One -> (0, 0)
  | Two -> (0, 1)
  | Three -> (0, 2)
  | A -> (0, 3)
  | Four -> (1, 0)
  | Five -> (1, 1)
  | Six -> (1, 2)
  | B -> (1, 3)
  | Seven -> (2, 0)
  | Eight -> (2, 1)
  | Nine -> (2, 2)
  | C -> (2, 3)
  | Star -> (3, 0)
  | Zero -> (3, 1)
  | Hash -> (3, 2)
  | D -> (3, 3)

let frequencies key =
  let row, column = position key in
  (rows.(row), columns.(column))

(* Each product rounded on its own: ocamlopt on arm64 turns [a +. b *. c]
   into one fused multiply-add, which rounds once where Python rounded
   twice. *)
let product a b = Sys.opaque_identity (a *. b)
let pcm_scale = 32768.0
let bytes_per_sample = 2

let samples pcm =
  Array.init (String.length pcm / bytes_per_sample) (fun index ->
    Float.of_int (String.get_int16_le pcm (bytes_per_sample * index)) /. pcm_scale)

(* Python's max(a, b): [a] unless [b] is strictly greater. *)
let py_max a b = if b > a then b else a

(* Strictly between 0 and half the rate: a frequency the samples can hold.
   False for NaN. *)
let heard ~sample_rate hz = hz > 0.0 && hz < Float.of_int sample_rate /. 2.0

let goertzel_power samples ~sample_rate target =
  let count = Array.length samples and rate = Float.of_int sample_rate in
  if count < 2 || sample_rate <= 0 || not (heard ~sample_rate target) then 0.0
  else begin
    let coefficient = 2.0 *. cos (2.0 *. Float.pi *. target /. rate) in
    let rec go index previous before =
      if index = count then (previous, before)
      else go (index + 1) (samples.(index) +. product coefficient previous -. before) previous in
    let previous, before = go 0 0.0 0.0 in
    let power = product before before +. product previous previous -. product (coefficient *. previous) before in
    py_max 0.0 power /. (Float.of_int count *. Float.of_int count)
  end

(* sum(s * s for s in samples) / len(samples). CPython's sum starts from
   the int 0, takes the first float as it is, then adds the rest with
   Neumaier's compensation and adds the compensation at the end when it is
   finite and not zero. *)
let mean_square samples =
  let count = Array.length samples in
  if count = 0 then 0.0
  else begin
    let rec go index total compensation =
      if index = count then
        if compensation <> 0.0 && Float.is_finite compensation then total +. compensation else total
      else begin
        let square = product samples.(index) samples.(index) in
        let sum = total +. square in
        let lost = if Float.abs total >= Float.abs square then total -. sum +. square else square -. sum +. total in
        go (index + 1) sum (compensation +. lost)
      end in
    go 1 (product samples.(0) samples.(0)) (-0.0) /. Float.of_int count
  end

let silence_db = -120.0
let silence_energy = 1e-12
let decibels_per_decade = 10.0
let level_of energy = if energy <= silence_energy then silence_db else decibels_per_decade *. log10 energy
let rms_dbfs samples = if Array.length samples = 0 then silence_db else level_of (mean_square samples)

type detector = { rate : int; target : float option; dtmf : bool; peak : float option; frame_bytes : int }

type detector_error =
  | Bad_sample_rate of int
  | Rate_below_a_frame of int
  | Nothing_to_detect
  | Unheard_dtmf of int
  | Unheard_target of float
  | Unreachable_peak of float

let full_scale_db = 0.0
let frame_seconds = 0.1
let min_frame_bytes = 4

(* int(sample_rate * 0.1) * 2, as the watcher read a frame. *)
let frame_bytes_at sample_rate = bytes_per_sample * Float.to_int (Float.of_int sample_rate *. frame_seconds)
let dtmf_heard sample_rate = Array.for_all (heard ~sample_rate) rows && Array.for_all (heard ~sample_rate) columns

let detector ?target_hz ?(dtmf = false) ?peak_db sample_rate =
  let frame_bytes = frame_bytes_at sample_rate in
  match (target_hz, peak_db) with
  | _, _ when sample_rate <= 0 -> Error (Bad_sample_rate sample_rate)
  | _, _ when frame_bytes < min_frame_bytes -> Error (Rate_below_a_frame sample_rate)
  | None, None when not dtmf -> Error Nothing_to_detect
  | _, _ when dtmf && not (dtmf_heard sample_rate) -> Error (Unheard_dtmf sample_rate)
  | Some hz, _ when not (heard ~sample_rate hz) -> Error (Unheard_target hz)
  | _, Some db when Float.is_nan db || db > full_scale_db -> Error (Unreachable_peak db)
  | (Some _ | None), (Some _ | None) -> Ok { rate = sample_rate; target = target_hz; dtmf; peak = peak_db; frame_bytes }

let sample_rate detector = detector.rate

type hit =
  | Dtmf of { rms_db : float; energy_ratio : float; key : key }
  | Frequency of { rms_db : float; target_hz : float; energy_ratio : float }
  | Peak of { rms_db : float }

let min_rms_db = -35.0
let min_energy_ratio = 0.25
let dominance = 3.0

(* A pure tone's power over the squared sample count is a quarter of its
   squared amplitude, and its mean square a half: twice the one over the
   other is 1. *)
let tone_share = 2.0

(* max(scores, key=...): the first of the strongest. *)
let strongest powers =
  snd (Array.fold_left (fun (index, best) power -> (index + 1, if power > powers.(best) then index else best)) (0, 0) powers)

(* sorted(powers, reverse=True)[1] *)
let second powers =
  let sorted = Array.copy powers in
  Array.sort (fun a b -> Float.compare b a) sorted;
  sorted.(1)

let dtmf_hit samples ~rate ~energy ~level =
  let row_powers = Array.map (goertzel_power samples ~sample_rate:rate) rows in
  let column_powers = Array.map (goertzel_power samples ~sample_rate:rate) columns in
  let row = strongest row_powers and column = strongest column_powers in
  let row_power = row_powers.(row) and column_power = column_powers.(column) in
  let ratio = tone_share *. (row_power +. column_power) /. energy in
  if
    row_power > 0.0 && column_power > 0.0 && ratio >= min_energy_ratio
    && row_power > second row_powers *. dominance
    && column_power > second column_powers *. dominance
  then Some (Dtmf { rms_db = level; energy_ratio = ratio; key = pad.(row).(column) })
  else None

let target_hit samples ~rate ~energy ~level target_hz =
  let ratio = tone_share *. goertzel_power samples ~sample_rate:rate target_hz /. energy in
  if ratio >= min_energy_ratio then Some (Frequency { rms_db = level; target_hz; energy_ratio = ratio }) else None

(* Python also asked for two samples and a mean square above 1e-12 before
   it looked for tones. Neither changes a hit: at -35 dBFS the mean square
   is far above 1e-12, and one sample has no Goertzel power. *)
let analyze detector pcm =
  let samples = samples pcm in
  if Array.length samples = 0 then None
  else begin
    let energy = mean_square samples in
    let level = level_of energy and rate = detector.rate in
    let tone =
      if level < min_rms_db then None
      else
        match if detector.dtmf then dtmf_hit samples ~rate ~energy ~level else None with
        | Some _ as hit -> hit
        | None -> Option.bind detector.target (target_hit samples ~rate ~energy ~level) in
    match (tone, detector.peak) with
    | Some _, (Some _ | None) -> tone
    | None, Some peak when level >= peak -> Some (Peak { rms_db = level })
    | None, (Some _ | None) -> None
  end

(* round(x, n): the decimal text correctly rounded, read back, as
   CPython's double_round does with dtoa. *)
let round_to places value = float_of_string (Printf.sprintf "%.*f" places value)

let hit_fields hit =
  let rms rms_db = ("rms_db", `Float (round_to 2 rms_db)) and ratio value = ("energy_ratio", `Float (round_to 4 value)) in
  match hit with
  | Dtmf { rms_db; energy_ratio; key } ->
    [ ("mode", `String "dtmf"); rms rms_db; ratio energy_ratio; ("dtmf_digit", `String (key_to_string key)) ]
  | Frequency { rms_db; target_hz; energy_ratio } ->
    [ ("mode", `String "frequency"); rms rms_db; ("frequency_hz", `Float (round_to 2 target_hz)); ratio energy_ratio ]
  | Peak { rms_db } -> [ ("mode", `String "peak"); rms rms_db ]

let signal hit = (Signal_kind.Audio_freq, hit_fields hit)
let frame_bytes detector = detector.frame_bytes

type cooldown = float

let cooldown = 0.0
let cooldown_seconds = 1.5
let admit last ~now = if now -. last >= cooldown_seconds then (now, true) else (last, false)

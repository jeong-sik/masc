module Laws = Signal_tone_laws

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

(* Fewer give no power: Python returned 0. *)
let min_goertzel_samples = 2

let goertzel_power samples ~sample_rate target =
  let count = Array.length samples and rate = Float.of_int sample_rate in
  if count < min_goertzel_samples || sample_rate <= 0 || not (heard ~sample_rate target) then 0.0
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

type hit =
  | Dtmf of { rms_db : float; energy_ratio : float; key : key }
  | Frequency of { rms_db : float; target_hz : float; energy_ratio : float }
  | Peak of { rms_db : float }

(* The rule works on whole numbers. Powers and mean squares are at most 1:
   on this scale the products of the rule fit in an int. *)
let units energy = Float.to_int (energy *. 0x1p56)

(* The least energy of a level. *)
let units_of_level db =
  if db <= silence_db then 0 else units (Float.pow 10.0 (db /. decibels_per_decade))

let min_rms_db = -35.0

(* How many times as strong as the others of its group a key's tone is. *)
let dominance = 3

(* A pure tone's power over the squared sample count is a quarter of its
   squared amplitude, and its mean square a half: twice the one over the
   other is 1. *)
let tone_share = 2.0

(* The least share, a quarter, turned round: the energy is at most 8 times the
   tones' power. *)
let power_share = 8

let analyze detector pcm =
  let samples = samples pcm in
  if Array.length samples = 0 then None
  else begin
    let energy = mean_square samples in
    let power = goertzel_power samples ~sample_rate:detector.rate in
    let powers group = if detector.dtmf then Array.map power group else [||] in
    let row_powers = powers rows and column_powers = powers columns in
    let target = Option.map (fun hz -> (hz, power hz)) detector.target in
    let group powers = Array.to_list (Array.map units powers) in
    let rms_db = level_of energy and ratio power = tone_share *. power /. energy in
    match
      ( Laws.hear dominance power_share (units_of_level min_rms_db) (group row_powers) (group column_powers)
          (Option.map (fun (_, power) -> units power) target)
          (Option.map units_of_level detector.peak) (units energy),
        target )
    with
    | Some (Laws.Key (row, column)), (Some _ | None) ->
      Some (Dtmf { rms_db; energy_ratio = ratio (row_powers.(row) +. column_powers.(column)); key = pad.(row).(column) })
    | Some Laws.Wanted, Some (target_hz, power) -> Some (Frequency { rms_db; target_hz; energy_ratio = ratio power })
    | Some Laws.Loud, (Some _ | None) -> Some (Peak { rms_db })
    (* The rule hears the target only when there is one. *)
    | Some Laws.Wanted, None | None, (Some _ | None) -> None
  end

(* round(x, n): the decimal text correctly rounded, read back, as
   CPython's double_round does with dtoa. *)
let round_to places value = float_of_string (Printf.sprintf "%.*f" places value)

(* The places FrequencyHit.to_payload kept. *)
let rms_places = 2
let hz_places = 2
let ratio_places = 4

let hit_fields hit =
  let rms rms_db = ("rms_db", `Float (round_to rms_places rms_db))
  and ratio value = ("energy_ratio", `Float (round_to ratio_places value)) in
  match hit with
  | Dtmf { rms_db; energy_ratio; key } ->
    [ ("mode", `String "dtmf"); rms rms_db; ratio energy_ratio; ("dtmf_digit", `String (key_to_string key)) ]
  | Frequency { rms_db; target_hz; energy_ratio } ->
    [ ("mode", `String "frequency"); rms rms_db; ("frequency_hz", `Float (round_to hz_places target_hz)); ratio energy_ratio ]
  | Peak { rms_db } -> [ ("mode", `String "peak"); rms rms_db ]

let signal hit = (Signal_kind.Audio_freq, hit_fields hit)
let frame_bytes detector = detector.frame_bytes

type told = int option

let none_told = None
let rest_ns = 1_500_000_000
let tell last ~now = Laws.tell rest_ns last now

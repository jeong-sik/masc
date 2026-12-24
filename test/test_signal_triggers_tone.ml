(* The tone detector of lib/signal_triggers against what the Python
   signal-triggers bridge computed and emitted (tone.json). Frames are
   rebuilt from the generator's recipes. Raw powers and levels come from
   cos and log10 of the C library: they are compared bit for bit when this
   machine's cos and log10 give Python's values on the fixture's inputs,
   and to within 1e-9 otherwise. Hits are compared exactly; a hit the
   generator found to move with the last bits of cos or log10 ("stable":
   false) is compared only on a machine whose libm matches. *)

module S = Signal_triggers

let fixture = lazy (Yojson.Safe.from_file "fixtures/signal_triggers/tone.json")

let field name = function
  | `Assoc fields -> (
    match List.assoc_opt name fields with Some value -> value | None -> Alcotest.failf "no %s" name)
  | _ -> Alcotest.failf "%s of a non-object" name

let optional name = function
  | `Assoc fields -> Option.value (List.assoc_opt name fields) ~default:`Null
  | _ -> `Null

let text = function `String value -> value | _ -> Alcotest.fail "a string"
let text_opt = function `Null -> None | value -> Some (text value)
let int = function `Int value -> value | _ -> Alcotest.fail "an int"
let bool = function `Bool value -> value | _ -> Alcotest.fail "a bool"
let items = function `List values -> values | _ -> Alcotest.fail "a list"
let number = function `Float value -> value | `Int value -> Float.of_int value | _ -> Alcotest.fail "a number"
let dumps value = match S.Json.to_string value with Ok text -> text | Error _ -> Alcotest.fail "unwritable"

(* A float the generator wrote as its hex text, or nan, inf, -inf. *)
let float_of = function
  | `String "nan" -> Float.nan
  | `String "inf" -> Float.infinity
  | `String "-inf" -> Float.neg_infinity
  | `String hex -> Float.of_string hex
  | value -> number value

let hex value =
  String.init (String.length value / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub value (2 * i) 2)))

let to_hex bytes =
  String.concat "" (List.init (String.length bytes) (fun i -> Printf.sprintf "%02x" (Char.code bytes.[i])))

let sha256 bytes = Digestif.SHA256.(to_hex (digest_string bytes))

(* DTMF_MAP of detectors.py for the synthesizer: the pad row by row, a row
   tone per row and a column tone per column. The detector reads the same
   pad; the analyze rows check its keys. *)
let pad = S.Tone.[ One; Two; Three; A; Four; Five; Six; B; Seven; Eight; Nine; C; Star; Zero; Hash; D ]
let row_hz = [| 697.0; 770.0; 852.0; 941.0 |]
let column_hz = [| 1209.0; 1336.0; 1477.0; 1633.0 |]
let pad_width = Array.length column_hz

(* digit.upper() looked up in DTMF_MAP: str.upper() makes A to D only of
   a to d. *)
let key_of_string name =
  List.find_opt (fun key -> String.equal (S.Tone.key_to_string key) (String.uppercase_ascii name)) pad

let frequencies key =
  match List.find_index (fun other -> String.equal (S.Tone.key_to_string other) (S.Tone.key_to_string key)) pad with
  | Some index -> (row_hz.(index / pad_width), column_hz.(index mod pad_width))
  | None -> Alcotest.fail "a key of the pad"

let key_exn name = match key_of_string name with Some key -> key | None -> Alcotest.failf "key %S" name

(* round(x) of CPython for the synthesizers: half to even. *)
let round_half_even x =
  let rounded = Float.round x in
  if Float.abs (x -. rounded) = 0.5 then 2.0 *. Float.round (x /. 2.0) else rounded

let full_scale = 32767.0

(* synthesize_dtmf_pcm16 of detectors.py, the test tone of the Python
   tests: no bridge path called it. [int(sample_rate * duration)] samples
   of the key's two tones, each of [amplitude] full scale, rounded half to
   even and clamped. [None] where Python raised: the count not finite or
   below 0, or a sample not finite. *)
let synthesize_dtmf ~sample_rate ~duration ~amplitude key =
  let count = Float.of_int sample_rate *. duration in
  if not (Float.is_finite count && count > -1.0) then None
  else begin
    let count = Float.to_int count and low, high = frequencies key and rate = Float.of_int sample_rate in
    let out = Bytes.create (2 * count) in
    let rec go index =
      if index = count then Some (Bytes.to_string out)
      else begin
        let at = Float.of_int index in
        let tone frequency = sin (2.0 *. Float.pi *. frequency *. at /. rate) in
        let scaled = amplitude *. (tone low +. tone high) *. full_scale in
        if not (Float.is_finite scaled) then None
        else begin
          Bytes.set_int16_le out (2 * index) (Float.to_int (Float.max (-32768.0) (Float.min full_scale (round_half_even scaled))));
          go (index + 1)
        end
      end in
    go 0
  end

let pcm_of_samples samples =
  let out = Bytes.create (2 * List.length samples) in
  List.iteri (fun i sample -> Bytes.set_int16_le out (2 * i) sample) samples;
  Bytes.to_string out

let clamp sample = max (-32768) (min 32767 sample)

(* synthesize_pcm16_sine, a test helper of the Python tests. *)
let sine ~hz ~rate ~duration ~amplitude =
  let count = Float.to_int (Float.of_int rate *. duration) in
  pcm_of_samples
    (List.init count (fun i ->
       let v = amplitude *. sin (2.0 *. Float.pi *. hz *. Float.of_int i /. Float.of_int rate) in
       clamp (Float.to_int (round_half_even (v *. 32767.0)))))

let noise ~seed ~count ~scale =
  let mask31 = (1 lsl 31) - 1 in
  let state = ref (seed land mask31) in
  pcm_of_samples
    (List.init count (fun _ ->
       state := ((!state * 1103515245) + 12345) land mask31;
       clamp (((((!state lsr 15) land 0xFFFF) - 32768) * scale) asr 8)))

let rec build recipe =
  match items recipe with
  | `String "dtmf" :: [ key; rate; duration; amplitude ] ->
    Option.get (synthesize_dtmf ~sample_rate:(int rate) ~duration:(number duration) ~amplitude:(number amplitude) (key_exn (text key)))
  | `String "sine" :: [ hz; rate; duration; amplitude ] ->
    sine ~hz:(number hz) ~rate:(int rate) ~duration:(number duration) ~amplitude:(number amplitude)
  | `String "noise" :: [ seed; count; scale ] -> noise ~seed:(int seed) ~count:(int count) ~scale:(int scale)
  | `String "silence" :: [ count ] -> String.make (2 * int count) '\x00'
  | `String "fill" :: [ sample; count ] -> String.concat "" (List.init (int count) (fun _ -> hex (text sample)))
  | `String "mix" :: parts ->
    let parts = List.map build parts in
    let count = List.fold_left (fun count part -> min count (String.length part / 2)) max_int parts in
    pcm_of_samples (List.init count (fun i -> clamp (List.fold_left (fun sum part -> sum + String.get_int16_le part (2 * i)) 0 parts)))
  | `String "cut" :: [ inner; bytes ] -> String.sub (build inner) 0 (int bytes)
  | `String "hex" :: [ raw ] -> hex (text raw)
  | _ -> Alcotest.fail "a frame recipe"

let frame name = build (field name (field "frames" (Lazy.force fixture)))

let coefficient target rate = 2.0 *. cos (2.0 *. Float.pi *. target /. Float.of_int rate)
let level_of mean = 10.0 *. log10 mean

let same_bits a b = Int64.equal (Int64.bits_of_float a) (Int64.bits_of_float b)

(* Whether this machine's cos and log10 give Python's values on every input
   of the fixture: the dsp rows and every coefficient a detector computes. *)
let libm_matches =
  lazy
    (List.for_all (fun entry ->
       match items entry with
       | [ rate; target; `String coefficient_hex ] ->
         same_bits (coefficient (float_of target) (int rate)) (float_of (`String coefficient_hex))
       | _ -> Alcotest.fail "a coefficient")
       (items (field "coefficients" (Lazy.force fixture)))
     && List.for_all (fun v ->
       let rate = int (field "rate" v) in
       let level_ok =
         match optional "rms_dbfs" v with
         | `Null -> true
         | rms ->
           let mean = float_of (field "mean_square" v) in
           mean <= 1e-12 || same_bits (level_of mean) (float_of rms) in
       level_ok
       && List.for_all (fun power ->
            match items power with
            | [ target; _; `String coefficient_hex ] ->
              same_bits (coefficient (float_of target) rate) (float_of (`String coefficient_hex))
            | _ -> true)
            (items (field "powers" v)))
       (items (field "dsp" (Lazy.force fixture))))

let check_float ~exact what want got =
  if exact then Alcotest.(check string) what (Printf.sprintf "%h" want) (Printf.sprintf "%h" got)
  else if not (Float.equal want got || Float.abs (want -. got) <= 1e-9 *. Float.abs want) then
    Alcotest.failf "%s: %h, want %h within 1e-9" what got want

let test_keys () =
  List.iter (fun v ->
    let input = text (field "text" v) in
    let key = key_of_string input in
    Alcotest.(check (option string)) (Printf.sprintf "%S" input) (text_opt (field "key" v)) (Option.map S.Tone.key_to_string key);
    let want = match field "frequencies" v with `Null -> None | pair -> Some (List.map number (items pair)) in
    Alcotest.(check (option (list (float 0.0)))) (Printf.sprintf "%S Hz" input) want
      (Option.map (fun key -> let row, column = frequencies key in [ row; column ]) key))
    (items (field "keys" (Lazy.force fixture)))

let test_synth () =
  List.iter (fun v ->
    let name = text (field "key" v) and rate = int (field "rate" v) in
    let duration = float_of (field "duration" v) and amplitude = float_of (field "amplitude" v) in
    let what = Printf.sprintf "%S %d %h %h" name rate duration amplitude in
    let got = Option.bind (key_of_string name) (synthesize_dtmf ~sample_rate:rate ~duration ~amplitude) in
    match optional "sha256" v with
    | `String digest ->
      let pcm = match got with Some pcm -> pcm | None -> Alcotest.failf "%s: refused" what in
      Alcotest.(check (triple int string string)) what
        (int (field "length" v), text (field "head" v), digest)
        (String.length pcm, to_hex (String.sub pcm 0 (min 32 (String.length pcm))), sha256 pcm)
    | _ -> Alcotest.(check (option string)) what None (Option.map to_hex got))
    (items (field "synth" (Lazy.force fixture)))

let test_dsp () =
  let exact = Lazy.force libm_matches in
  List.iter (fun v ->
    let name = text (field "frame" v) and rate = int (field "rate" v) in
    let samples = S.Tone.samples (frame name) in
    Alcotest.(check int) (name ^ " count") (int (field "count" v)) (Array.length samples);
    (match optional "rms_dbfs" v with
     | `Null -> ()
     | rms ->
       check_float ~exact:true (name ^ " mean square") (float_of (field "mean_square" v)) (S.Tone.mean_square samples);
       check_float ~exact (name ^ " rms") (float_of rms) (S.Tone.rms_dbfs samples));
    List.iter (fun power ->
      match items power with
      | [ target; want; _ ] ->
        check_float ~exact (Printf.sprintf "%s %d Hz %s" name rate (Yojson.Safe.to_string target)) (float_of want)
          (S.Tone.goertzel_power samples ~sample_rate:rate (float_of target))
      | _ -> Alcotest.fail "a power")
      (items (field "powers" v)))
    (items (field "dsp" (Lazy.force fixture)))

(* CPython's compensated sum on floats no frame holds. *)
let test_sums () =
  List.iter (fun v ->
    let samples = Array.of_list (List.map float_of (items (field "samples" v))) in
    let what = String.concat " " (Array.to_list (Array.map (Printf.sprintf "%h") samples)) in
    check_float ~exact:true what (float_of (field "mean_square" v)) (S.Tone.mean_square samples))
    (items (field "sums" (Lazy.force fixture)));
  check_float ~exact:true "no samples" 0.0 (S.Tone.mean_square [||])

let detector_of config =
  let target_hz = Option.map float_of (match optional "target_hz" config with `Null -> None | v -> Some v) in
  let peak_db = Option.map float_of (match optional "peak_db" config with `Null -> None | v -> Some v) in
  let dtmf = match optional "dtmf" config with `Null -> false | v -> bool v in
  S.Tone.detector ?target_hz ~dtmf ?peak_db (int (field "rate" config))

let hit_json hit = Option.map (fun hit -> dumps (`Assoc (snd (S.Tone.signal hit)))) hit

let test_analyze () =
  let cases = Lazy.force fixture in
  let detectors = Array.of_list (items (field "detectors" cases)) in
  let exact = Lazy.force libm_matches in
  let skipped = ref 0 in
  List.iter (fun row ->
    match items row with
    | [ index; name; want; stable ] ->
      let config = detectors.(int index) and name = text name in
      let detector = match detector_of config with Ok d -> d | Error _ -> Alcotest.failf "detector %s" (Yojson.Safe.to_string config) in
      if bool stable || exact then
        Alcotest.(check (option string)) (Printf.sprintf "%s / %s" name (Yojson.Safe.to_string config)) (text_opt want)
          (hit_json (S.Tone.analyze detector (frame name)))
      else incr skipped
    | _ -> Alcotest.fail "an analyze row")
    (items (field "analyze" cases));
  if !skipped > 0 then Printf.printf "skipped %d hits that move with this libm's last bits\n" !skipped

let detector_reason = function
  | S.Tone.Bad_sample_rate _ -> "bad_sample_rate"
  | Rate_below_a_frame _ -> "rate_below_a_frame"
  | Nothing_to_detect -> "nothing_to_detect"
  | Unheard_dtmf _ -> "unheard_dtmf"
  | Unheard_target _ -> "unheard_target"
  | Unreachable_peak _ -> "unreachable_peak"

let test_refused () =
  List.iter (fun v ->
    let config = field "detector" v in
    let got = match detector_of config with Ok _ -> "accepted" | Error e -> detector_reason e in
    Alcotest.(check string) (Yojson.Safe.to_string config) (text (field "reason" v)) got)
    (items (field "refused" (Lazy.force fixture)))

(* A frame holds two samples or more: a rate below that is refused. *)
let test_frame_bytes () =
  List.iter (fun v ->
    let rate = int (field "rate" v) in
    let got =
      match S.Tone.detector ~peak_db:0.0 rate with
      | Ok detector -> Some (S.Tone.frame_bytes detector)
      | Error (Rate_below_a_frame _) -> None
      | Error e -> Alcotest.failf "%d: %s" rate (detector_reason e) in
    Alcotest.(check (option int)) (string_of_int rate) (match field "bytes" v with `Null -> None | b -> Some (int b)) got)
    (items (field "frame_bytes" (Lazy.force fixture)))

(* run_audio_frequency_watcher on a stream: frames of frame_bytes, a clock
   read once per frame, the rest between hits. Python began as if a tone had
   been told at 0. *)
let test_runs () =
  let _, told_at_0 = S.Tone.tell S.Tone.none_told ~now:0 in
  List.iter (fun v ->
    let name = text (field "name" v) in
    let detector = Result.get_ok (detector_of (field "detector" v)) in
    let size = S.Tone.frame_bytes detector in
    let stream = String.concat "" (List.map build (items (field "frames" v))) in
    let rec go offset clock told signals =
      if offset + size > String.length stream then (List.rev signals, List.length clock)
      else
        match clock with
        | [] -> Alcotest.failf "%s: the clock ran out" name
        | now :: clock -> (
          match S.Tone.analyze detector (String.sub stream offset size) with
          | None -> go (offset + size) clock told signals
          | Some hit ->
            let tells, told = S.Tone.tell told ~now:(Float.to_int (Float.round (now *. 1e9))) in
            go (offset + size) clock told (if tells then (now, Option.get (hit_json (Some hit))) :: signals else signals)) in
    let signals, left = go 0 (List.map number (items (field "times" v))) told_at_0 [] in
    let want = List.map (fun s -> (number (field "observed_at" s), text (field "fields" s))) (items (field "signals" v)) in
    Alcotest.(check (list (pair (float 0.0) string))) name want signals;
    Alcotest.(check int) (name ^ " clock") (int (field "clock_left" v)) left)
    (items (field "runs" (Lazy.force fixture)))

let tests =
  [ ( "tone",
      [ Alcotest.test_case "keys" `Quick test_keys; Alcotest.test_case "synthesize" `Quick test_synth;
        Alcotest.test_case "dsp" `Quick test_dsp; Alcotest.test_case "sums" `Quick test_sums;
        Alcotest.test_case "analyze" `Quick test_analyze;
        Alcotest.test_case "refused" `Quick test_refused; Alcotest.test_case "frame bytes" `Quick test_frame_bytes;
        Alcotest.test_case "runs" `Quick test_runs ] ) ]

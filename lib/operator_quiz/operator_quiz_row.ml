module Source = Addon_records.Source

type lane = Sessions | Questions | Topics | Items | Measures | Scorecard | Review

let lane_id = function
  | Sessions -> "quiz/sessions"
  | Questions -> "quiz/questions"
  | Topics -> "quiz/topics"
  | Items -> "quiz/items"
  | Measures -> "quiz/measures"
  | Scorecard -> "quiz/scorecard"
  | Review -> "quiz/review"

type kind = Value | Event
type evidence = Retained of string | Artifact of string

type t = {
  id : string;
  lane : lane;
  kind : kind;
  title : string;
  observed_at : float;
  subject_id : string;
  fields : (string * Yojson.Safe.t) list;
  evidence : evidence list;
}

(* A JSON string as Python's json.dumps writes it by default, with
   ensure_ascii: every character outside space..tilde is escaped, past
   U+FFFF as a surrogate pair. A byte that is not UTF-8 cannot be in a
   Python string; it is written as the U+DCxx escape Python's
   surrogateescape would have read it as. *)
let ascii_string buffer text =
  let escape code = Printf.bprintf buffer "\\u%04x" code in
  Buffer.add_char buffer '"';
  let rec go index =
    if index < String.length text then begin
      let decoded = String.get_utf_8_uchar text index in
      let code = Uchar.to_int (Uchar.utf_decode_uchar decoded) in
      (if not (Uchar.utf_decode_is_valid decoded) then escape (0xdc00 lor Char.code text.[index])
       else if code = 0x22 then Buffer.add_string buffer "\\\""
       else if code = 0x5c then Buffer.add_string buffer "\\\\"
       else if code = 0x0a then Buffer.add_string buffer "\\n"
       else if code = 0x0d then Buffer.add_string buffer "\\r"
       else if code = 0x09 then Buffer.add_string buffer "\\t"
       else if code = 0x08 then Buffer.add_string buffer "\\b"
       else if code = 0x0c then Buffer.add_string buffer "\\f"
       else if code >= 0x20 && code <= 0x7e then Buffer.add_char buffer (Char.chr code)
       else if code < 0x10000 then escape code
       else begin
         let above = code - 0x10000 in
         escape (0xd800 lor (above lsr 10));
         escape (0xdc00 lor (above land 0x3ff))
       end);
      go (index + if Uchar.utf_decode_is_valid decoded then Uchar.utf_decode_length decoded else 1)
    end in
  go 0;
  Buffer.add_char buffer '"'

let stable_id lane subject =
  let buffer = Buffer.create 64 in
  Buffer.add_char buffer '[';
  ascii_string buffer (lane_id lane);
  Buffer.add_char buffer ',';
  ascii_string buffer subject;
  Buffer.add_char buffer ']';
  Digestif.SHA256.(to_hex (digest_string (Buffer.contents buffer)))

let make ?(kind = Value) ?(evidence = []) lane subject_id title observed_at fields =
  { id = stable_id lane subject_id; lane; kind; title; observed_at; subject_id; fields; evidence }

let evidence_to_json = function
  | Retained sha256 -> `Assoc [ "uri", `String ("lane-evidence:" ^ sha256); "sha256", `String sha256 ]
  | Artifact id -> `Assoc [ "artifact_id", `String id ]

let to_json row =
  `Assoc [ "id", `String row.id; "lane_id", `String (lane_id row.lane);
           "kind", `String (match row.kind with Value -> "value" | Event -> "event");
           "title", `String row.title; "observed_at", `Float row.observed_at; "subject_id", `String row.subject_id;
           "clock", `Null; "actor", `Null; "fields", `Assoc row.fields;
           "evidence", `List (List.map evidence_to_json row.evidence); "related_ids", `List [] ]

let retained (sources : Source.t list) =
  List.fold_left (fun kept (source : Source.t) ->
    if List.exists (String.equal source.sha256) kept then kept else kept @ [ source.sha256 ]) [] sources
  |> List.map (fun sha256 -> Retained sha256)

let fraction n d = `Assoc [ "n", `Int n; "d", `Int d ]

(* -- Local days. -------------------------------------------------------- *)

(* Python's round() of a float: to the nearest integer, a half to even. *)
let round_half_even x =
  let rounded = Float.round x in
  if Float.equal (Float.abs (x -. rounded)) 0.5 then 2. *. Float.round (x /. 2.) else rounded

(* The whole second datetime.fromtimestamp puts an instant in. It rounds the
   fraction to microseconds, half to even, and carries a full second, so an
   instant less than half a microsecond before a second is in that second. *)
let python_second at =
  let fraction, whole = Float.modf at in
  let micros = round_half_even (fraction *. 1e6) in
  if micros >= 1e6 then whole +. 1. else if micros < 0. then whole -. 1. else whole

(* Python's date runs from 0001-01-01 to 9999-12-31: these as days since
   1970-01-01. *)
let first_day = -719_162
let last_day = 2_932_896
let seconds_per_day = 86_400

let local_day at zone =
  let second = python_second at in
  let in_range day = day >= first_day && day <= last_day in
  let outside () =
    Error (`Log_error (Printf.sprintf "time %s is outside the dates a Python datetime holds" (Float.to_string at))) in
  (* Past the year 9999 either way: well inside what an int and Iana_zone hold. *)
  if not (Float.is_finite second) || Float.abs second > 1e12 then outside ()
  else
    let second = Float.to_int second in
    let utc_day = Int.div (second - Int.rem (Int.rem second seconds_per_day + seconds_per_day) seconds_per_day)
        seconds_per_day in
    let day = Iana_zone.local_day zone second in
    if in_range utc_day && in_range day then Ok day else outside ()

(* The Gregorian date of a day count (Howard Hinnant's civil_from_days), as
   Python's date.isoformat writes it. *)
let iso_date days =
  let z = days + 719_468 in
  let era = (if z >= 0 then z else z - 146_096) / 146_097 in
  let day_of_era = z - (era * 146_097) in
  let year_of_era = (day_of_era - (day_of_era / 1460) + (day_of_era / 36_524) - (day_of_era / 146_096)) / 365 in
  let day_of_year = day_of_era - ((365 * year_of_era) + (year_of_era / 4) - (year_of_era / 100)) in
  let shifted_month = ((5 * day_of_year) + 2) / 153 in
  let day = day_of_year - (((153 * shifted_month) + 2) / 5) + 1 in
  let month = if shifted_month < 10 then shifted_month + 3 else shifted_month - 9 in
  let year = year_of_era + (era * 400) + if month <= 2 then 1 else 0 in
  Printf.sprintf "%04d-%02d-%02d" year month day

let days_before day count =
  let start = day - count in
  if start >= first_day then Ok start
  else Error (`Log_error (Printf.sprintf "%d days before %s is before 0001-01-01" count (iso_date day)))

open Radio_clock_laws

type unavailable = Starting | Late | Exited | Other_names | Not_runnable
type answer = Recorded of action | Refused of string | Unanswered of unavailable
type observation = {
  request : Radio_clock_wire.request;
  observed : action;
  evidence : Radio_clock_laws.observation;
  answer : answer;
}

type event = Pair of observation | Between | Fault of string
type t = { at : float; channel : string; event : event }

module D = Radio_clock_wire.Input

let ( let* ) = Result.bind

let unavailable_name = function
  | Starting -> "starting"
  | Late -> "late"
  | Exited -> "exited"
  | Other_names -> "other_names"
  | Not_runnable -> "not_runnable"

let unavailability = [ Starting; Late; Exited; Other_names; Not_runnable ]

let text label = function
  | `String s -> Ok s
  | _ -> Error (label ^ " is not a string")

let optional label key decode fields =
  match List.assoc_opt key fields with
  | None -> Ok None
  | Some value -> Result.map Option.some (decode (label ^ "." ^ key) value)

let nullable decoder label = function
  | `Null -> Ok None
  | value -> Result.map Option.some (decoder label value)

let nonblank label json =
  let* s = text label json in
  let rec present i =
    if i = String.length s then false
    else
      let d = String.get_utf_8_uchar s i in
      let u = Uchar.utf_decode_uchar d in
      (* Python str.strip also treats the four ASCII separators as spaces. *)
      let code = Uchar.to_int u in
      if Uucp.White.is_white_space u || (code >= 0x1c && code <= 0x1f)
      then present (i + Uchar.utf_decode_length d)
      else true
  in
  if present 0 then Ok s else Error (label ^ " is blank")

(* The channel slug written by models.slug. *)
let channel label json =
  let* s = text label json in
  let rec valid i after_dash =
    if i = String.length s then not after_dash
    else
      match s.[i] with
      | 'a' .. 'z' | '0' .. '9' -> valid (i + 1) false
      | '-' when not after_dash -> valid (i + 1) true
      | _ -> false
  in
  if String.length s <= 64 && valid 0 true then Ok s else Error "invalid channel"

let time _ = function
  | (`Float _ | `Int _) as value ->
      let at = Yojson.Safe.Util.to_number value in
      (match Ptime.of_float_s at with
       | Some t when let year, _, _ = Ptime.to_date t in year > 0 -> Ok at
       | Some _ | None -> Error "time outside UTC calendar")
  | _ -> Error "invalid time"

let answer label = function
  | `Assoc [ ("refused", `String why) ] -> Ok (Refused why)
  | `Assoc [ ("unanswered", `String name) ] ->
      (match List.find_opt (fun reason -> unavailable_name reason = name) unavailability with
       | Some reason -> Ok (Unanswered reason)
       | None -> Error "unknown reason for missing answer")
  | value -> Result.map (fun a -> Recorded a) (D.action label value)

let transport label fields air action =
  let* cut_id = optional label "cut" nonblank fields in
  let playing = air <> PL_nothing in
  if (not playing && (action = A_continue || action = A_stop))
     || (Option.is_some cut_id <> (playing && action <> A_continue))
  then Error "cut disagrees with the clock choice"
  else Ok cut_id

let starts = function
  | A_stop | A_silence | A_continue -> false
  | A_ambience | A_opening | A_timed | A_queue | A_panel | A_report | A_song | A_news | A_read -> true

let content = function
  | PL_nothing -> None
  | PL_ambience -> Some A_ambience
  | PL_opening -> Some A_opening
  | PL_queue -> Some A_queue
  | PL_panel -> Some A_panel
  | PL_song -> Some A_song
  | PL_timed -> Some A_timed
  | PL_news -> Some A_news
  | PL_reading -> Some A_read
  | PL_report -> Some A_report

let started action cut_id label json =
  let* details = D.fields label [ "air"; "station"; "id"; "title"; "kind" ] json in
  let* air = D.read label "air" D.playing details in
  let* station = D.read label "station" (nullable text) details in
  let* id = D.read label "id" nonblank details in
  let* kind = D.read label "kind" text details in
  let* _ = optional label "title" (nullable text) details in
  (* A queued segment can carry a song or news. Its material does not
     change the action that selected it from the queue. *)
  let queued a = a = A_queue || a = A_panel in
  let agrees =
    match content air with
    | None -> false
    | Some source -> source = action || (queued action && not (queued source))
  in
  if not agrees || Some id = cut_id then Error "start disagrees with clock choice"
  else Radio_clock_material.classify ~kind action air station

let deadline label value =
  let* name = text label value in
  match name with
  | "timed_minute" -> Ok true
  | "answer_window" | "slot_end" | "day_end" -> Ok false
  | _ -> Error "unknown deadline"

let pair_keys = D.request_keys @ [ "model"; "python"; "bound"; "cut"; "started"; "asked_ahead"; "turn_held" ]

let pair label fields =
  let core, rest = List.partition (fun (key, _) -> List.mem key D.request_keys) fields in
  let* request = D.request label (`Assoc core) in
  let* answer = D.read label "model" answer rest in
  let* observed = D.read label "python" D.action rest in
  let* timed_deadline = D.read label "bound" deadline rest in
  let w = request.world in
  let* cut_id = transport label rest w.w_air observed in
  let* material = optional label "started" (started observed cut_id) rest in
  let* ahead = optional label "asked_ahead" D.flag rest in
  let asked_ahead = Option.value ~default:false ahead in
  let* held = optional label "turn_held" D.flag rest in
  let turn_held = Option.value ~default:false held in
  if starts observed <> Option.is_some material then Error "missing or unexpected start"
  else if asked_ahead && (w.w_head = HD_ready || w.w_panel = PA_answer_ready || w.w_slot = SL_hostless)
  then Error "question in advance disagrees with the stored input"
  else if turn_held && w.w_listener then Error "held turn disagrees with the stored input"
  else
    let evidence =
      { started = Option.value ~default:M_other material; timed_deadline;
        cut = Option.is_some cut_id; asked_ahead; turn_held }
    in
    Ok (Pair { request; observed; evidence; answer })

let between label value =
  let* fields = D.fields label [ "was"; "now"; "air" ] value in
  let* was = D.read label "was" (nullable nonblank) fields in
  let* now = D.read label "now" (nullable nonblank) fields in
  let* air = optional label "air" (nullable D.playing) fields in
  if was = now then Error "segment did not change"
  else
    match air with
    | None -> Ok Between
    | Some value when value <> Some PL_nothing && Option.is_some value = Option.is_some now -> Ok Between
    | Some _ -> Error "air disagrees with segment change"

let event fields =
  match fields with
  | [ ("between_ticks", value) ] -> between "between_ticks" value
  | [ ("state_error", `String name) ]
  | [ ("state_error", `String name); ("step", `String _) ]
  | [ ("step", `String _); ("state_error", `String name) ] -> Ok (Fault name)
  | _ when List.for_all (fun (key, _) -> List.mem key pair_keys) fields -> pair "pair" fields
  | _ -> Error "missing or conflicting event type"

(* Jsonm checks quoted names, string escapes, UTF-8 and JSON delimiters
   that Yojson alone accepts extensions for. Yojson checks number syntax
   and keeps integer tokens distinct and exact, unlike Jsonm's floats. *)
let check_syntax line =
  let decoder = Jsonm.decoder ~encoding:`UTF_8 (`String line) in
  let rec check () =
    match Jsonm.decode decoder with
    | `Lexeme (`Float value) when not (Float.is_finite value) -> false
    | `Lexeme _ -> check ()
    | `End -> true
    | `Error _ | `Await -> false
  in
  check ()

let keys = "at" :: "channel" :: "between_ticks" :: "state_error" :: "step" :: pair_keys

let parse line =
  try
    let json = Yojson.Safe.from_string line in
    (* The station writes compact JSON. A byte-for-byte round trip through
       the standard encoder certifies its spelling. Check other spellings
       (including escaped Unicode and whitespace) with Jsonm. *)
    if (String.is_valid_utf_8 line && Yojson.Safe.to_string ~std:true json = line)
       || check_syntax line
    then Ok json
    else Error "invalid JSON or UTF-8"
  with Yojson.Json_error _ -> Error "invalid JSON"

let decode line =
  let* json = parse line in
  let* row = D.fields "log" keys json in
  let* at = D.read "log" "at" time row in
  let* channel = D.read "log" "channel" channel row in
  let* event = event (row |> List.remove_assoc "at" |> List.remove_assoc "channel") in
  Ok { at; channel; event }

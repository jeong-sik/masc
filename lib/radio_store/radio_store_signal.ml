module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Json = Addon_records.Json
module Laws = Radio_signals_laws

open Result.Syntax

type payload = (string * Yojson.Safe.t) list

type kept = {
  id : string;
  binding : string;
  back : string option;
  payload : payload;
  created_at : float;
  next_attempt_at : float;
  delivered_at : float option;
  receipt : string option;
  stopped : string option;
  signal : Laws.signal;
}

(* -- Words of the records. -- *)

let kinds =
  Laws.[ Script_review; Script_changes; Script_queued; Break_due; Break_reminder; Shift_prepare; Shift_start;
         Shift_closing; Shift_invite; Standby_offer; Panel_ask; Panel_reply; Newsroom_brief; Listener_request ]

let kind_to_string = function
  | Laws.Script_review -> "radio_script_review"
  | Laws.Script_changes -> "radio_script_changes"
  | Laws.Script_queued -> "radio_script_queued"
  | Laws.Break_due -> "radio_break_due"
  | Laws.Break_reminder -> "radio_break_reminder"
  | Laws.Shift_prepare -> "radio_shift_prepare"
  | Laws.Shift_start -> "radio_shift_start"
  | Laws.Shift_closing -> "radio_shift_closing"
  | Laws.Shift_invite -> "radio_shift_invite"
  | Laws.Standby_offer -> "radio_standby_offer"
  | Laws.Panel_ask -> "radio_panel_ask"
  | Laws.Panel_reply -> "radio_panel_reply"
  | Laws.Newsroom_brief -> "radio_newsroom_brief"
  | Laws.Listener_request -> "radio_listener_request"

let kind_of_string text = List.find_opt (fun kind -> String.equal (kind_to_string kind) text) kinds

(* What the laws do not tell apart is another reason to them. *)
let calendar_review = "calendar_review"
let reasons =
  Laws.[ "idle", Idle; "station_fill", Station_fill; "prepare_script", Prepare_script; "pre_break", Pre_break;
         "pre_break_reminder", Pre_break_reminder; "panel_timeout", Panel_timeout;
         "panel_unavailable", Panel_unavailable; "music_research", Music_research; "day_plan", Day_plan;
         "reserve_needed", Reserve_needed; calendar_review, Calendar_review ]

let superseded = "superseded"
let primary_returned = "primary_returned"
let out_of_attempts = "max_attempts"
let preparation_unconfirmed = "preparation_unconfirmed"

let preparation_expired = "preparation_expired"

let stop_of_string ~unsent text =
  if String.equal text superseded then Laws.Superseded
  else if String.equal text primary_returned then Laws.Primary_returned
  else if String.equal text out_of_attempts then Laws.Out_of_attempts
  else if String.equal text preparation_unconfirmed ||
          (String.equal text preparation_expired && not unsent) then Laws.In_flight
  else Laws.Closed

let cue = "cue"
let requests = "requests"
let request_received = "request_received"
let programme = "programme"
let programme_ended = "programme_ended"

let presenter_line ~outputs what host =
  let+ own = match host with
    | None -> Ok None
    | Some name -> Result.map Option.some (Radio_station.Text.port "mic" name) in
  let wired line = List.is_empty outputs || List.mem line outputs in
  Laws.presenter_line wired what own requests cue

(* -- A payload. -- *)

let text_in payload name =
  match List.assoc_opt name payload with
  | Some (`String text) -> Some text
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) | None -> None

let says payload name =
  match List.assoc_opt name payload with
  | Some (`Bool said) -> said
  | Some (`Assoc _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) | None -> false

let call ~binding kind payload =
  let known = Option.bind (text_in payload "reason") (fun reason -> List.assoc_opt reason reasons) in
  { Laws.cl_kind = kind;
    cl_reason = Option.value known ~default:Laws.Another_reason;
    cl_in_voice = Option.is_some (text_in payload "voice_segment_id");
    cl_story = says payload "prepare_story";
    cl_early =
      (kind = Laws.Panel_ask && says payload "prepare") || (kind = Laws.Panel_reply && says payload "prepared");
    cl_shared = String.equal binding cue }

let song_tools ~requests ~story =
  let inbox = if requests then [ `String "radio_requests" ] else [] in
  let search = if story then [] else [ `String "radio_search" ] in
  "tools", `List ([ `String "radio_status" ] @ inbox @ search @ [ `String "radio_speak" ])

let without_story (kept : kept) =
  let requests = says kept.payload "check_requests" in
  let keep (field, _) = not (String.equal field "prepare_story" || String.equal field "tools") in
  let payload = List.filter keep kept.payload @ [ song_tools ~requests ~story:false ] in
  let sg_call = call ~binding:kept.binding kept.signal.sg_call.cl_kind payload in
  { kept with payload; signal = { kept.signal with sg_call } }

let written payload =
  Result.map_error Json.describe
    (Json.dumps ~sort_keys:false ~separators:Json.Spaced ~allow_nan:false (`Assoc payload))

let payload_at row column =
  let* text = Db.text_at row column in
  let* read = Json.of_string text in
  match read with
  | `Assoc payload -> Ok payload
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error "the payload of a signal is no JSON object"

let digest = Json.digest_of_values

let id ~binding kind ~key =
  digest [ `String "radio-sig-v2"; `String binding; `String (kind_to_string kind); `String key ]

let question_key ask = "ask:" ^ ask
let answer_key ask ~accepted = "reply:" ^ ask ^ (if accepted then ":accept" else ":decline")

let event ~installation ~output id =
  let* digest = digest [ `String "lane-webhook-named-v1"; `String installation; `String output; `String id ] in
  Ok ("webhook:" ^ digest)

(* -- Rows. -- *)

let columns =
  "id, binding, kind, payload_json, created_at, attempts, next_attempt_at, delivered_at, receipt_id, terminal_error, \
   return_binding, live_retry_base, reserved"

let after_the_columns = 13

let kind_at row column =
  let* text = Db.text_at row column in
  Option.to_result (kind_of_string text) ~none:(Printf.sprintf "%S is no kind of a signal" text)

let read row =
  let* id = Db.text_at row 0 in
  let* binding = Db.text_at row 1 in
  let* kind = kind_at row 2 in
  let* payload = payload_at row 3 in
  let* created_at = Db.real_at row 4 in
  let* sg_attempts = Db.number_at row 5 in
  let* next_attempt_at = Db.real_at row 6 in
  let* delivered_at = Column.real_or_null_at row 7 in
  let* receipt = Db.text_or_null_at row 8 in
  let* stopped = Db.text_or_null_at row 9 in
  let* back = Db.text_or_null_at row 10 in
  let* sg_live_from = Db.number_or_null_at row 11 in
  let* sg_unsent = Column.flag_at row 12 in
  let sg_state = match delivered_at, stopped with
    | Some _, _ -> Laws.Delivered
    | None, Some reason -> Laws.Stopped (stop_of_string ~unsent:sg_unsent reason)
    | None, None -> Laws.Waiting in
  Ok { id; binding; back; payload; created_at; next_attempt_at; delivered_at; receipt; stopped;
       signal = { sg_call = call ~binding kind payload; sg_state; sg_attempts; sg_live_from; sg_unsent } }

let waiting = "delivered_at IS NULL AND terminal_error IS NULL"

let found db where values =
  Database.rows db (Printf.sprintf "SELECT %s FROM signals WHERE %s" columns where) values read

let last_delivery db ~binding ~coalesce ~require_receipt =
  let condition, values =
    if require_receipt then " AND receipt_id IS NOT NULL AND receipt_id<>'' AND receipt_id<>?", [ Db.text superseded ]
    else "", [] in
  let+ rows = found db
      ("coalesce_key=? AND binding=? AND delivered_at IS NOT NULL" ^ condition ^
       " ORDER BY delivered_at DESC, rowid DESC LIMIT 1")
      (Db.text coalesce :: Db.text binding :: values) in
  List.nth_opt rows 0

let last_receipt db ~coalesce ~binding = last_delivery db ~binding ~coalesce ~require_receipt:true

let rows_with db extra where values =
  Database.rows db (Printf.sprintf "SELECT %s, %s FROM signals WHERE %s" columns extra where) values (fun row ->
      let* kept = read row in
      let* holds = Column.flag_at row after_the_columns in
      Ok (kept, holds))

let find db id = Result.map (fun signals -> List.nth_opt signals 0) (found db "id = ?" [ Db.text id ])

let line kept = Option.value kept.back ~default:kept.binding

(* [stopped] and [delivered_at] are the state; the law's own is read from them. *)
let save db kept =
  Result.map ignore
    (Database.change db
       "UPDATE signals SET attempts = ?, next_attempt_at = ?, delivered_at = ?, receipt_id = ?, terminal_error = ?, \
        live_retry_base = ?, reserved = ? WHERE id = ?"
       [ Db.number kept.signal.sg_attempts; Db.real kept.next_attempt_at;
         Column.real_or_null kept.delivered_at; Db.text_or_null kept.receipt;
         Db.text_or_null kept.stopped; Db.number_or_null kept.signal.sg_live_from; Column.flag kept.signal.sg_unsent;
         Db.text kept.id ])

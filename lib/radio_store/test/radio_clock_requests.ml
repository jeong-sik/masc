(* The archive supplies the stage and the station records. The booth
   supplies its output ports and the offers in memory at this instant. *)

module Clock = Radio_store.Clock
module Fields = Radio_store.Fields
module Instant = Radio_store.Instant

open Result.Syntax

let fields allowed =
  Fields.as_object (fun fields ->
    let+ () = Fields.only allowed fields in
    fields)

(* A null value explicitly declines an offer. An omitted key is an error. *)
let nullable read name = function
  | `Null -> Ok None
  | value -> Result.map Option.some (read name value)

let identifier name value =
  let* id = Fields.as_text name value in
  if Addon_records.Json.is_blank id then Fields.refused name "an identifier" else Ok id

let slot_id name value =
  let* slot = Fields.as_whole name value in
  if slot < 0 then Fields.refused name "a nonnegative slot" else Ok slot

let checked_seconds check name value =
  let* value = Fields.as_real name value in
  let+ (_ : int) = check name value in
  value

let recording name = function
  | `List [ programme; request ] ->
    let* programme = identifier "recording_request programme" programme in
    let+ request = identifier "recording_request id" request in
    programme, request
  | _ -> Fields.refused name "a programme and request id"

let front name value : (string Clock.front, string) result =
  let* row = fields [ "id"; "private_question"; "voice_ready" ] name value in
  let* id = Fields.need identifier "id" row in
  let* private_question = Fields.need Fields.as_choice "private_question" row in
  let+ voice_ready = Fields.need Fields.as_choice "voice_ready" row in
  { Clock.id; private_question; voice_ready; item = id }

let timed_offer name value : (Clock.Laws.occurrence * string, string) result =
  let* row = fields [ "id"; "slot"; "paid" ] name value in
  let* id = Fields.need identifier "id" row in
  let* oc_slot = Fields.need slot_id "slot" row in
  let+ oc_paid = Fields.need Fields.as_choice "paid" row in
  { Clock.Laws.oc_slot; oc_paid }, id

let clip name value : (string Clock.clip, string) result =
  let* row = fields [ "id"; "seconds" ] name value in
  let* item = Fields.need identifier "id" row in
  let+ seconds = Fields.need (checked_seconds Instant.duration) "seconds" row in
  { Clock.item; seconds }

let ports name value =
  let* outputs = Fields.as_list identifier name value in
  match Addon_records.Json.repeated outputs with
  | Some _ -> Fields.refused name "distinct output ports"
  | None -> Ok outputs

let read (input : Yojson.Safe.t) =
  let* row = fields
      [ "turn_running"; "recording_request"; "first"; "announced"; "chime"; "answer_by";
        "next_minute"; "served"; "timed"; "opening"; "song"; "news"; "report"; "part";
        "ambience"; "outputs" ] "clock input" input in
  let need_nullable read name = Fields.need (nullable read) name row in
  let* turn_running = Fields.need Fields.as_choice "turn_running" row in
  let* recording_request = need_nullable recording "recording_request" in
  let* first = need_nullable front "first" in
  let* announced = need_nullable identifier "announced" in
  let* chime = need_nullable identifier "chime" in
  let* answer_by = need_nullable (checked_seconds Instant.exact) "answer_by" in
  let* next_minute = need_nullable (checked_seconds Instant.exact) "next_minute" in
  let* served = need_nullable slot_id "served" in
  let* timed = need_nullable timed_offer "timed" in
  let* opening = need_nullable clip "opening" in
  let* song = need_nullable clip "song" in
  let* news = need_nullable clip "news" in
  let* report = need_nullable clip "report" in
  let* part = need_nullable clip "part" in
  let* ambience = need_nullable identifier "ambience" in
  let+ outputs = Fields.need ports "outputs" row in
  fun (_ : Clock.context) ~stage_audio ->
    Ok { Clock.stage_audio; outputs; turn_running; recording_request; first; announced; chime;
         answer_by; next_minute; served; timed; opening; song; news; report; part; ambience }

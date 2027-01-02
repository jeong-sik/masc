(* The archive supplies the stage and the station records. A decide request
   supplies the offers and the answers that only a running station knows. *)

module Clock = Radio_store.Clock
module Fields = Radio_store.Fields
module Instant = Radio_store.Instant
module Questions = Map.Make (String)
module Revisions = Map.Make (struct
  type t = string * int
  let compare = Stdlib.compare
end)

open Result.Syntax

type t = {
  available : stage_audio:bool -> string Clock.available;
  live_questions : bool Questions.t;
  current_scripts : bool Revisions.t;
}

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
  let* row = fields [ "id"; "private_question"; "continues"; "voice_ready" ] name value in
  let* id = Fields.need identifier "id" row in
  let* private_question = Fields.need Fields.as_choice "private_question" row in
  let* continues = Fields.need Fields.as_choice "continues" row in
  let+ voice_ready = Fields.need Fields.as_choice "voice_ready" row in
  { Clock.id; private_question; continues; voice_ready; item = id }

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

let question name = function
  | `List [ id; `Bool live ] ->
    let+ id = identifier "question id" id in
    id, live
  | _ -> Fields.refused name "a list of [id, boolean] pairs"

let script name = function
  | `List [ id; `Int revision; `Bool current ] when revision > 0 ->
    let+ id = identifier "script id" id in
    (id, revision), current
  | _ -> Fields.refused name "a list of [id, positive revision, boolean] triples"

(* Reject a repeated key even if both answers agree. Different revisions of
   a script have separate answers. *)
let answers read of_list cardinal name value =
  let* entries = Fields.as_list read name value in
  let index = of_list entries in
  if cardinal index <> List.length entries then Error (name ^ " repeats a key") else Ok index

let read (input : Yojson.Safe.t) : (t, string) result =
  let* row = fields
      [ "turn_running"; "recording_request"; "first"; "announced"; "chime"; "answer_by";
        "next_minute"; "served"; "timed"; "opening"; "song"; "news"; "report"; "part";
        "ambience"; "live_questions"; "current_scripts" ] "clock input" input in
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
  let* live_questions = Fields.need (answers question Questions.of_list Questions.cardinal) "live_questions" row in
  let+ current_scripts = Fields.need (answers script Revisions.of_list Revisions.cardinal) "current_scripts" row in
  let available ~stage_audio : string Clock.available =
    { stage_audio; turn_running; recording_request; first; announced; chime; answer_by; next_minute;
      served; timed; opening; song; news; report; part; ambience } in
  { available; live_questions; current_scripts }

let observe (t : t) (_ : Clock.context) ~stage_audio : (string Clock.available, string) result =
  Ok (t.available ~stage_audio)

let live_question (t : t) (_ : Clock.context) (ask : Radio_store.Ask.kept) : (bool, string) result =
  let id = ask.ask.ak_id in
  match Questions.find_opt id t.live_questions with
  | Some live -> Ok live
  | None -> Error (Printf.sprintf "Missing live_questions entry for %S" id)

let current_script (t : t) (_ : Clock.context) (script : Radio_store.Script.kept) : (bool, string) result =
  let id, revision = script.script.sc_id, script.script.sc_revision in
  match Revisions.find_opt (id, revision) t.current_scripts with
  | Some current -> Ok current
  | None -> Error (Printf.sprintf "Missing current_scripts entry for %S revision %d" id revision)

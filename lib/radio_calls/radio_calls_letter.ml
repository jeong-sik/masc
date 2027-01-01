module Json = Addon_records.Json
module Kinds = Radio_signals_laws
module Laws = Radio_calls_laws
module Signal = Radio_store.Signal

open Result.Syntax

type t = { output : string; body : string; event : string }

let call = function
  | Kinds.Script_review | Kinds.Script_changes | Kinds.Script_queued -> Laws.C_script
  | Kinds.Break_due -> Laws.C_music
  | Kinds.Break_reminder -> Laws.C_reminder
  | Kinds.Newsroom_brief -> Laws.C_desk
  | Kinds.Panel_ask | Kinds.Panel_reply -> Laws.C_guest
  | Kinds.Shift_prepare | Kinds.Shift_start | Kinds.Shift_closing | Kinds.Shift_invite | Kinds.Standby_offer
  | Kinds.Listener_request -> Laws.C_other

let reasons =
  Laws.[ "prepare_script", R_ready; "pre_break", R_ready; "pre_break_reminder", R_now; "idle", R_now;
         Signal.calendar_review, R_now; "news_review", R_now; "news_unavailable", R_now; "music_research", R_desk;
         "day_plan", R_desk; "reserve_needed", R_desk; "reserve_offer", R_desk; Signal.programme_ended, R_desk;
         "station_fill", R_fill ]

let name = function
  | Laws.W_script -> "script_id"
  | Laws.W_revision -> "revision"
  | Laws.W_channel -> "channel"
  | Laws.W_start -> "slot_start"
  | Laws.W_stop -> "slot_end"
  | Laws.W_reason -> "reason"
  | Laws.W_unfilled -> "standby_unfilled"
  | Laws.W_panel -> "prepare_panel"
  | Laws.W_requests -> "check_requests"
  | Laws.W_story -> "prepare_story"

let reason text =
  match List.assoc_opt text reasons with
  | Some reason -> Laws.V_reason reason
  | None -> Laws.V_private

let id text = if Result.is_ok (Radio_station.Text.slug text) then Laws.V_id else Laws.V_private

let value payload word =
  match List.assoc_opt (name word) payload with
  | Some (`String text) -> if word = Laws.W_reason then reason text else id text
  | Some (`Int _) -> Laws.V_number
  | Some (`Bool true) -> Laws.V_yes
  | Some (`Assoc _ | `Bool false | `Float _ | `Intlit _ | `List _ | `Null) | None -> Laws.V_private

let reserved ~installation ~output ~delivery_id kind fields =
  let what = call kind in
  (* Before a station kept programme ownership its non-script calls only
     named their kind. Even a row with no recorded attempt can have reached
     the receiver just before a restart. *)
  let fields =
    if what <> Laws.C_script && List.assoc_opt "kind_only" fields = Some (`Int 1) then []
    else fields in
  let words = Laws.said what (value fields) in
  let* () =
    if what = Laws.C_script && words <> Laws.words Laws.C_script Laws.V_private
    then Error "incomplete radio script reference"
    else Ok () in
  let told word = Option.map (fun value -> name word, value) (List.assoc_opt (name word) fields) in
  let payload = ("kind", `String (Signal.kind_to_string kind)) :: List.filter_map told words in
  let* body =
    Result.map_error Json.describe
      (Json.dumps ~sort_keys:false ~separators:Json.Compact ~allow_nan:false
         (`Assoc [ "delivery_id", `String delivery_id; "payload", `Assoc payload ])) in
  let* event = Signal.event ~installation ~output delivery_id in
  Ok { output; body; event }

let write ~installation (kept : Signal.kept) =
  reserved ~installation ~output:(Signal.line kept) ~delivery_id:kept.id kept.signal.sg_call.cl_kind kept.payload

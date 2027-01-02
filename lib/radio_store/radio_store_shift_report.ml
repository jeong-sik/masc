module Aircheck = Radio_store_aircheck
module Command = Radio_store_command
module Cut = Radio_store_shift_cut
module Database = Radio_store_database
module Fields = Radio_store_fields
module Log = Radio_store_shift_log
module Shifts = Radio_store_shifts
module Songs = Radio_store_show_songs
module Text = Radio_station.Text
module Turns = Radio_store_shift_turns

open Result.Syntax

type action = Report of { offset : int; limit : int } | Reflect of Aircheck.correction
type request = { id : string; channel : string option; action : action }

let reads_only req = match req.action with Report _ -> true | Reflect _ -> false

let number fields name default =
  if List.mem_assoc name fields then Fields.need Fields.as_whole name fields else Ok default

let details fields read =
  let* id = Result.bind (Fields.need Fields.as_text "shift_id" fields) Text.sha256 in
  let* channel =
    if List.mem_assoc "channel" fields then
      let* raw = Fields.need Fields.as_text "channel" fields in
      let+ value = Text.slug raw in
      Some value
    else Ok None in
  let+ action = read fields in
  { id; channel; action }

let request fields =
  let invalid code result = Result.map_error (fun reason -> Command.Refused { code; reason }) result in
  let read allowed action =
    let* () = invalid "invalid_fields" (Fields.only ("action" :: "channel" :: "shift_id" :: allowed) fields) in
    invalid "invalid_input" (details fields action) in
  let* name = invalid "invalid_input" (Fields.need Fields.as_text "action" fields) in
  match name with
  | "report" ->
    read [ "offset"; "limit" ] (fun fields ->
      let* offset = number fields "offset" 0 in
      let* limit = number fields "limit" 5 in
      if offset < 0 then Error "offset must be nonnegative"
      else if limit < 1 || limit > 10 then Error "limit must be between 1 and 10"
      else Ok (Report { offset; limit }))
  | "reflect" ->
    read [ "self_review"; "reflection_revision" ] (fun fields ->
      let+ note = Aircheck.correction fields in
      Reflect note)
  | _ -> Command.refused "invalid_input" "choose report or reflect"

let slot (kept : Shifts.kept) =
  let s = kept.shift in
  `Assoc [ "id", `String s.sh_id; "channel", `String s.sh_channel; "slot_start", `Int s.sh_start;
           "slot_end", `Int s.sh_end; "show_title", `String s.sh_title; "host", `String s.sh_host;
           "status", `String (Shifts.status_to_string s.sh_status) ]

let view db kept ~offset ~limit =
  let* cut = Cut.read db kept in
  let* log = Log.read db cut in
  let s = kept.shift in
  let* chosen = Songs.for_hours db ~channel:s.sh_channel ~start:s.sh_start ~past:s.sh_end in
  let* played = Log.songs db ~channel:s.sh_channel ~start:s.sh_start ~past:s.sh_end in
  let+ dialogue = Turns.page db cut log ~offset ~limit in
  [ "slot", slot kept; "untrusted_content", `Bool true; "song_list", `List chosen; "songs", `List played ]
  @ Log.fields log ~observed:cut.observed @ dialogue

let run db ~station ~by ~now ~fits ~mark_effect { id; channel; action } =
  match action with
  | Report { offset; limit } ->
    Command.read db (fun reading ->
      let* roster = station reading in
      let* kept, private_fields =
        Aircheck.report reading roster ~current:true ~actor:by ~channel ~id ~at:(now ()) in
      let* shared = Command.failed (view reading kept ~offset ~limit) in
      let page = `Assoc (shared @ private_fields) in
      if fits page then Ok page
      else Command.refused "response_too_large" "Ask for fewer exchanges in the shift report")
  | Reflect note ->
    Command.in_one_piece db ~now (fun writer ~now ->
      let* roster = station (Database.reading writer) in
      Aircheck.reflect writer roster ~current:true ~actor:by ~channel ~id ~at:now ~fits ~mark_effect note)

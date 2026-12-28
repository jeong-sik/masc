module Aired = Radio_store_aired
module Airtime = Radio_store_airtime
module Command = Radio_store_command
module Config = Radio_station.Config
module Copy = Radio_store_copy
module Database = Radio_store_database
module Db = Addon_database
module Fields = Radio_store_fields
module Laws = Radio_aircheck_laws
module Presenters = Radio_store_presenters
module Shifts = Radio_store_shifts
module Text = Radio_station.Text

open Result.Syntax

let recent db ctx ~current ~host ~reader =
  let* active = Aired.live db ctx ~current ~host in
  match active with
  | None -> Ok None
  | Some span ->
    let author = Option.equal String.equal reader (Some host) in
    let+ turns = Aired.read db span ~author in
    match turns with
    | [] -> None
    | _ :: _ -> Some (`Assoc (Aired.page turns))

let citation db ctx ~current ~host ~segment =
  let* active = Aired.live db ctx ~current ~host in
  match active with
  | None -> Ok None
  | Some span ->
    let+ turns = Aired.lines db span (Some segment) in
    match turns with
    | [] -> None
    | line :: _ -> Some (`Assoc (Aired.citation line))

let preceding (host : Aired.line option) (relief : Aired.line option) =
  let line name (turn : Aired.line) flags =
    [ name, `Assoc ([ "text", `String turn.text; "ended_at", `Float turn.ended ] @ flags) ] in
  let primary = Option.fold ~none:[] ~some:(fun turn -> line "last_host_line" turn []) host in
  match relief with
  | None -> primary
  | Some turn ->
    let latest = Option.map (fun (p : Aired.line) -> p.seq) host in
    let spoke = Laws.came_back turn.seq latest in
    primary @ line "previous_relief" turn [ "primary_spoke_since", `Bool spoke ]

let for_relief db (ctx : Radio_store_clock.context) ~current ~actor ~history ~busy ~closing ~room id =
  let* known = Radio_store_standby.find db id in
  match known with
  | None -> Ok None
  | Some offer ->
    let invited = Option.equal String.equal actor (Some offer.relief) in
    let* authority = Radio_store_assignments.cover ctx offer ~busy ~closing ~room in
    let available = match authority with Deliver -> true | Wait | Retire -> false in
    match Laws.cover_page current available (Option.is_none actor) invited history with
    | No_offer -> Ok None
    | Offer_only -> Ok (Some (offer, []))
    | With_lines ->
      let+ host, relief = Aired.for_cover db ctx offer in
      Some (offer, preceding host relief)

let enabled (station : Config.t) id =
  List.exists (fun (ch : Config.channel) -> String.equal ch.id id && ch.air.ch_enabled) station.channels

let active db station ~current ~host ~at =
  let* active = Presenters.shift_of db station host ~at in
  match active with
  | None -> Ok None
  | Some kept ->
    let channel = kept.shift.sh_channel in
    let allowed = Presenters.may station host and open_now = enabled station channel in
    let* previous = Airtime.previous db kept in
    let offer = Laws.offer_report current open_now allowed (Option.is_some previous) in
    let route = match previous with
      | Some id when offer ->
        [ "previous_shift_id", `String id;
          "previous_report", `Assoc [ "tool", `String "radio_shifts"; "action", `String "report";
                                     "shift_id", `String id; "channel", `String channel ] ]
      | None | Some _ -> [] in
    Ok (Some (kept, route))

(* Reports are shared with the newsroom and operator. A private part
   needs the authenticated presenter of this particular assignment. *)
let access db (station : Config.t) ~current ~actor ~channel ~id ~at =
  let* _ = Command.failed (Radio_store_instant.exact "shift review" at) in
  let* found = Command.failed (Shifts.find db id) in
  let missing () = Command.refused "not_found" "Shift not found on this channel" in
  match found with
  | None -> missing ()
  | Some kept ->
    let s = kept.shift in
    let same = Option.fold ~none:true ~some:(String.equal s.sh_channel) channel in
    let member = Option.fold ~none:false ~some:(fun name -> List.mem name station.newsroom) actor in
    let owner = Option.equal String.equal actor (Some s.sh_host) && Presenters.may station s.sh_host in
    let completed = Radio_shifts_laws.same_status s.sh_status Completed in
    let ended = float_of_int s.sh_end <= at in
    match Laws.read_report same (Option.is_none actor) current (enabled station s.sh_channel)
            member owner ended completed with
    | Elsewhere -> missing ()
    | Forbidden -> Command.refused "forbidden" "Ask the newsroom or completed shift host for the report"
    | Still_live -> Command.refused "shift_not_over" "Use radio_status until this programme ends"
    | Not_completed -> Command.refused "shift_not_completed" "Only a completed assignment has a programme report"
    | Shared -> Ok (kept, false)
    | Personal -> Ok (kept, true)

type private_view = {
  turns : Aired.review list;
  revision : int;
  note : Copy.reflection option;
}

let contains turns id = List.exists (fun (review : Aired.review) -> String.equal review.line.id id) turns

let stored db (kept : Shifts.kept) =
  let* rows = Database.rows db
      "SELECT revision, voice_segment_id, observation, change FROM shift_reflections WHERE shift_id=? AND host=?"
      [ Db.text kept.shift.sh_id; Db.text kept.shift.sh_host ]
      (fun row ->
        let* revision = Db.number_at row 0 in
        let* heard = Db.text_at row 1 in
        let* observation = Db.text_at row 2 in
        let+ change = Db.text_at row 3 in
        revision, { Copy.heard; observation; change }) in
  match rows with
  | [] -> Ok (0, None)
  | [ revision, note ] when revision > 0 -> Ok (revision, Some note)
  | _ :: _ -> Error "invalid shift reflection revision"

let personal db kept =
  let* mark = Airtime.observation db kept in
  let* range = match mark with None -> Ok None | Some known -> Airtime.archive kept known in
  match range with
  | None -> Ok None
  | Some span ->
    let* turns = Aired.read db span ~author:true in
    match turns with
    | [] -> Ok None
    | _ :: _ ->
      let+ revision, note = stored db kept in
      let visible = match note with
        | Some note when contains turns note.heard -> Some note
        | Some _ | None -> None in
      Some { turns; revision; note = visible }

let render { turns; revision; note } =
  let reflection = match note with
    | None -> []
    | Some note -> [ "reflection", Copy.reflection_json note ] in
  ("reflection_revision", `Int revision) :: reflection @ Aired.page turns

let report db station ~current ~actor ~channel ~id ~at =
  let* kept, owner = access db station ~current ~actor ~channel ~id ~at in
  let+ view = if owner then Command.failed (personal db kept) else Ok None in
  let fields = match view with
    | None -> []
    | Some view ->
      let call = if view.revision <> 0 then []
        else
          [ "suggested_call", `Assoc [ "tool", `String "radio_shifts"; "action", `String "reflect";
                                      "shift_id", `String id; "reflection_revision", `Int view.revision ];
            "required", `List [ `String "self_review" ] ] in
      [ "my_aircheck", `Assoc (call @ render view) ] in
  kept, fields

let note fields =
  let* () = Fields.only [ "voice_segment_id"; "observation"; "change" ] fields in
  let* raw = Copy.reflection_of fields in
  let* heard = Text.sha256 raw.heard in
  let line = Text.plain ~most:2000 in
  let* observation = line raw.observation in
  let+ change = line raw.change in
  { Copy.heard; observation; change }

type correction = { expected : int; text : Copy.reflection }

let correction fields =
  let* expected = Fields.need Fields.as_whole "reflection_revision" fields in
  if expected < 0 then Error "reflection_revision must be nonnegative"
  else
    let+ text = Fields.need (Fields.as_object note) "self_review" fields in
    { expected; text }

let same (a : Copy.reflection) (b : Copy.reflection) =
  String.equal a.heard b.heard && String.equal a.observation b.observation && String.equal a.change b.change

let save writer (kept : Shifts.kept) revision (note : Copy.reflection) =
  let* changed = Database.change writer
      "INSERT INTO shift_reflections(shift_id,host,revision,voice_segment_id,observation,change) \
       VALUES(?,?,?,?,?,?) ON CONFLICT(shift_id) DO UPDATE SET \
         revision=excluded.revision, voice_segment_id=excluded.voice_segment_id, \
         observation=excluded.observation, change=excluded.change \
       WHERE host=excluded.host AND revision=?"
      [ Db.text kept.shift.sh_id; Db.text kept.shift.sh_host; Db.number (revision + 1);
        Db.text note.heard; Db.text note.observation; Db.text note.change; Db.number revision ] in
  if changed = 1 then Ok () else Error "the shift reflection changed during review"

let reflect writer station ~current ~actor ~channel ~id ~at ~fits ~mark_effect { expected; text } =
  let db = Database.reading writer in
  let* kept, owner = access db station ~current ~actor ~channel ~id ~at in
  let missing () = Command.refused "stale_self_review" "Choose your own completed line from this shift's my_aircheck" in
  let response view =
    let value = `Assoc (render view) in
    if fits value then Ok value
    else Command.refused "response_too_large" "The private review would not fit in one reply" in
  if not owner then Command.refused "forbidden" "Only the completed shift host can reflect"
  else
    let* view = Command.failed (personal db kept) in
    match view with
    | None -> missing ()
    | Some view ->
      let visible = contains view.turns text.heard in
      let identical = Option.fold ~none:false ~some:(same text) view.note in
      match Laws.edit_note visible identical expected view.revision with
      | No_line -> missing ()
      | Unchanged -> response view
      | Conflict -> Command.refused "stale_reflection" "Read my_aircheck again before correcting your reflection"
      | Save ->
        if view.revision = max_int then Error (Command.Failed "the shift reflection has no next revision")
        else
          let* value = response { view with revision = view.revision + 1; note = Some text } in
          mark_effect ();
          let+ () = Command.failed (save writer kept view.revision text) in
          value

module Clock = Radio_store.Clock
module Copy = Radio_store.Copy
module Laws = Radio_voices_laws
module Master = Radio_voices_master
module Panel = Radio_panel_laws
module Piece = Radio_store.Piece
module Reading = Radio_voices_reading
module Release = Radio_store.Script_release
module Retakes = Radio_store.Retakes
module Script = Radio_store.Script

open Result.Syntax

type view = {
  context : Clock.context;
  previous : Piece.kept option;
}

type take = {
  attempt : Retakes.attempt;
  role : Laws.role;
  timing : Laws.timing;
  voice : Reading.take;
}

type result_of_reading = Spoken of take | Changed | Unavailable

let adjacent view thread =
  match view.previous with
  | None -> false
  | Some line ->
    let p = line.piece and ctx = view.context in
    let in_turn = match p.pc_status with
      | Queued -> true
      | Playing ->
        (match ctx.playing, line.started_at, line.ends_at with
         | Some current, Some first, Some last ->
           String.equal current.piece.pc_id p.pc_id && first <= ctx.at && ctx.at < last
         | None, _, _ | Some _, None, _ | Some _, Some _, None -> false)
      | Finished | Skipped | Failed | Cancelled -> false in
    in_turn && p.pc_panel && Panel.voice p &&
    Panel.belongs ctx.place.channel.id ctx.programme p && Panel.both_named thread p.pc_thread

let direction view (kept : Script.kept) =
  let ctx = view.context and copy = kept.version.copy in
  if not (ctx.place.channel.air.ch_enabled && String.equal kept.channel ctx.place.channel.id &&
          Option.is_some ctx.programme) then Error "The approved line needs its own active channel"
  else match copy with
    | Presents _ ->
      let thread = Copy.thread copy in
      Ok (Laws.presenter (Option.is_some thread) (Option.is_some (Copy.guest copy)) (adjacent view thread))
    | Answers _ -> Ok (Laws.Dialogue, Laws.Pickup)
    | Reads { story; _ } ->
      match story.kind with
      | Bulletin -> Ok (Laws.Solo, Laws.Normal)
      | Spot -> Ok (Laws.Announcer, Laws.Normal)
      | Pitch | Schedule_note -> Error "This newsroom item has no spoken edition"

let prepare studio ~live (kept : Script.kept) view =
  let* role, timing = direction view kept in
  let copy = kept.version.copy in
  let* original = Option.to_result ~none:"The guest withdrew the approved words" (Copy.words copy) in
  let* words = Radio_store.Script_form.spoken copy original in
  if not (String.equal original words) then Error "The exact spoken words need approval"
  else
    let speaker = kept.script.sc_author in
    let* about = Radio_store.Signal.digest
        [ `String "reviewed-script"; `String kept.channel; `String kept.script.sc_id;
          `Int kept.version.revision; `String (Master.filter timing) ] in
    let+ plan = Reading.prepare studio view.context.station ~role ~live ~speaker ~words ~about ~timing in
    role, timing, plan

let capture studio attempt ~live ~current =
  let observe read = Retakes.inspect attempt (fun db kept ->
      let* present = current db kept in
      match present with None -> Ok None | Some view -> read kept view) in
  let* initial = observe (fun kept view -> Result.map Option.some (prepare studio ~live kept view)) in
  match initial with
  | None -> Ok Changed
  | Some (role, timing, plan) ->
    let wanted () =
      observe (fun kept view ->
        let+ selected = direction view kept in
        if selected = (role, timing) then Some view.context.station else None) in
    let+ recording, _ = Reading.capture plan ~current:wanted in
    match recording with
    | Abandoned -> Changed
    | No_voice -> Unavailable
    | Captured voice -> Spoken { attempt; role; timing; voice }

let commit take ~now ~current publish =
  let* result = Release.with_approval take.attempt ~now (fun approval ->
    let* choice = current approval in
    match choice with
    | None -> Ok None
    | Some (view, state) ->
      let* selected = direction view approval.kept in
      if selected <> (take.role, take.timing) || not (Float.equal view.context.at approval.at)
      then Ok None
      else
        let* valid = Reading.valid take.voice view.context.station in
        if not valid then Ok None
        else
          let line = Reading.line_of take.voice in
          let file, seconds = Reading.sound take.voice in
          let audio = { Release.speaker = line.speaker; words = line.words; file = (file :> string); seconds } in
          Result.map Option.some (publish approval state audio)) in
  Ok (Option.join result)

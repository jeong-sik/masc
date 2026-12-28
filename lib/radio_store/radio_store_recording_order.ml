module Clock = Radio_store_clock
module Instant = Radio_store_instant
module Laws = Radio_retakes_laws
module Panel = Radio_panel_laws
module Piece = Radio_store_piece
module Presenters = Radio_store_presenters
module Requests = Radio_store_requests
module Window = Radio_store_recording_window

open Result.Syntax

let validate ~channel (line : Piece.kept) =
  if String.equal channel line.piece.pc_channel && Panel.queued line.piece then Ok ()
  else Error "The running order must contain only this channel's queued pieces"

let booked db (ctx : Clock.context) (line : Piece.kept) ~start ~finish =
  let station = ctx.station in
  if not (Laws.reserve_guest line.piece.pc_panel (station.panel_buffer_seconds > 0)
            (station.panel_followup_seconds > 0)) then Ok false
  else
    let* host = Option.to_result ~none:"The queued reply has no speaker" line.piece.pc_speaker in
    let channel = ctx.place.channel.id in
    let start = start / Instant.scale in
    let until = 1 + ((finish - 1) / Instant.scale) in
    let+ conflict = Presenters.in_the_way db station ~host ~channel ~start ~until in
    Option.is_some conflict

(* The prefix has already been played in both projections. The suffix
   has the same order with or without the guest answer. Only a track
   crossing the boundary needs a read of the listener's request. *)
let cuts_request db ~channel ~until ~start ~finish order =
  let rec scan without with_reply = function
    | _ when not (Laws.by_deadline without until) -> Ok false
    | [] -> Ok false
    | (line : Piece.kept) :: rest ->
      let* () = validate ~channel line in
      let* span = Window.span line.duration in
      let* earlier = Instant.advance without span in
      let* later = Instant.advance with_reply span in
      let* cuts = match line.piece.pc_sort with
        | Track when Laws.displaces earlier later until ->
          Requests.carried db ~channel ~piece:line.piece.pc_id ~songs_only:false
        | Track | Voice | Spot -> Ok false in
      if cuts then Ok true else scan earlier later rest in
  match until with
  | None -> Ok false
  | Some _ -> scan start finish order

let locate (ctx : Clock.context) ~first ~id ~missing order check =
  let channel = ctx.place.channel.id in
  let rec visit start = function
    | [] -> missing
    | (line : Piece.kept) :: tail ->
      let* () = validate ~channel line in
      let* span = Window.span line.duration in
      let* finish = Instant.advance start span in
      if not (String.equal line.piece.pc_id id) then visit finish tail
      else if not (Panel.both_named ctx.programme line.piece.pc_programme) then
        Error "The recording belongs to a different programme"
      else check line ~start ~finish tail in
  visit first order

let times (ctx : Clock.context) handoff =
  let* first = Instant.exact "next handoff" handoff in
  let* now = Instant.exact "running order clock" ctx.at in
  let* until = Window.limit (Clock.programme_end ctx) in
  if first < now then Error "The handoff is in the past"
  else Ok (first, now, until)

let song ctx ~handoff ~id ~requested order =
  let* first, _, until = times ctx handoff in
  locate ctx ~first ~id ~missing:(Ok false) order (fun line ~start ~finish _ ->
    if line.piece.pc_sort <> Track then Error "Expected a queued song"
    else Ok (Laws.song_fits requested start finish until))

(* A guest can move between an introduction and its song. Look for
   the linked segment in the suffix of the very same order, starting
   exactly when the voice ends. Never substitute another upload. *)
let paired ctx ~after ~tick ~until ~selection need tail =
  match need, selection with
  | Window.Introduction { song; requested }, Some (selected : Piece.kept) ->
    let id = selected.piece.pc_id in
    locate ctx ~first:after ~id ~missing:(Ok false) tail (fun row ~start ~finish _ ->
      if row.piece.pc_sort <> Track || not (Float.equal row.duration selected.duration) ||
         not (Panel.named row.track (Radio_station.Track.to_string song.recording.track)) then Ok false
      else Window.song_fits song ~requested ~start ~finish ~until ~tick)
  | Introduction _, None | (Conversation | Finish _), Some _ -> Ok false
  | (Conversation | Finish _), None -> Ok true

let place db (ctx : Clock.context) ~handoff ~tick ~voice ?selection need order =
  let* first, now, until = times ctx handoff in
  let missing = Error "The new voice is missing from the running order" in
  locate ctx ~first ~id:voice ~missing order (fun line ~start ~finish tail ->
    if line.piece.pc_sort = Track then Error "The recorded voice cannot be a song"
    else
      let need = if line.piece.pc_panel then Window.Conversation else need in
      let* room = Window.at_position ~now ~start ~until ~tick ~seconds:(Some line.duration) need in
      let* room = match room with
        | Fits ->
          let+ fits = paired ctx ~after:finish ~tick ~until ~selection need tail in
          (* The voice fits. A missing or delayed song can postpone it,
             never make the measured voice itself too long. *)
          Laws.with_selection fits
        | Too_long | Wait_for_room -> Ok room in
      (* Read only the facts that [place] can still consult. A broken
         later request cannot turn an impossible slot into a retry. *)
      let* busy = if Laws.check_booking room then booked db ctx line ~start ~finish else Ok false in
      let+ lost =
        if Laws.check_requests room busy line.piece.pc_panel then
          cuts_request db ~channel:ctx.place.channel.id ~until ~start ~finish tail
        else Ok false in
      Laws.place busy lost room)

module Ask = Radio_store_ask
module Clock = Radio_store_clock
module Database = Radio_store_database
module Kinds = Radio_signals_laws
module Laws = Radio_recipients_laws
module Panel = Radio_panel_laws
module People = Radio_store_presenters
module Piece = Radio_store_piece
module Recipients = Radio_store_recipients
module Relief = Radio_store_relief
module Requests = Radio_store_requests
module Shifts = Radio_store_shifts
module Signal = Radio_store_signal
module Standby = Radio_store_standby
module Talk = Radio_store_talk

open Result.Syntax

type decision = Recipients.decision

let names (notice : Signal.kept) field expected =
  Panel.named (Signal.text_in notice.payload field) expected

let intended (ctx : Clock.context) (notice : Signal.kept) kind =
  notice.signal.sg_call.cl_kind = kind && ctx.place.channel.air.ch_enabled &&
  names notice "channel" ctx.place.channel.id

let via (notice : Signal.kept) line =
  String.equal notice.binding line && Option.is_none notice.back

let listener db (ctx : Clock.context) (notice : Signal.kept) ~outputs =
  if via notice Signal.request_received then
    (* It arrived, whatever the presenter has done with it since. *)
    let wired = List.mem Signal.request_received outputs in
    Ok (Laws.route (intended ctx notice Listener_request && wired) true)
  else
    let* line = Signal.presenter_line ~outputs From_listener ctx.place.presenter in
    let+ pending = Requests.has_pending db ~channel:ctx.place.channel.id in
    Laws.route (intended ctx notice Listener_request && via notice line && pending) true

let booking db (ctx : Clock.context) (notice : Signal.kept) ~outputs =
  match Signal.text_in notice.payload "shift_id" with
  | None -> Ok Laws.Retire
  | Some id ->
    let* known = Shifts.find db id in
    match known with
    | None -> Ok Laws.Retire
    | Some kept ->
      let shift = kept.shift in
      let* line = Signal.presenter_line ~outputs From_wire (Some shift.sh_host) in
      let original = intended ctx notice Shift_invite && via notice line &&
        String.equal shift.sh_channel ctx.place.channel.id && names notice "host" shift.sh_host &&
        List.assoc_opt "slot_start" notice.payload = Some (`Int shift.sh_start) &&
        List.assoc_opt "slot_end" notice.payload = Some (`Int shift.sh_end) in
      let at = float_of_int shift.sh_start in
      let+ future = People.now db ctx.station ctx.place.channel ~at in
      let assigned = Option.fold ~none:false
          ~some:(fun (row : Shifts.kept) -> row.shift = shift) future.shift in
      Laws.booking (shift.sh_status = Invited) (ctx.at < at) assigned
        (People.may ctx.station shift.sh_host) original

let cover (ctx : Clock.context) (offer : Standby.kept) ~busy ~closing ~room =
  let station = ctx.station and place = ctx.place and who = offer.relief in
  let same = place.channel.air.ch_enabled && String.equal offer.channel place.channel.id &&
    Panel.both_named offer.programme ctx.programme && Panel.named place.presenter offer.primary &&
    (List.is_empty place.channel.air.ch_shows || offer.slot_start = place.on_air.starts) in
  let eligible = Radio_shifts_laws.may_relieve (People.is_host station who)
      (List.mem who station.standby_hosts) (List.mem who (People.guests station)) in
  let* occupied = busy who in
  let* ending = closing () in
  let+ fits = room () in
  Laws.cover (Standby.open_at offer ~at:ctx.at) same eligible occupied ending fits

let substitute db (ctx : Clock.context) (notice : Signal.kept) ~outputs ~busy ~closing ~room =
  match Signal.text_in notice.payload "offer_id" with
  | None -> Ok Laws.Retire
  | Some id ->
    let* known = Standby.find db id in
    match known with
    | None -> Ok Laws.Retire
    | Some offer ->
      let* line = Relief.line ctx.station ~outputs offer.relief in
      let addressed = intended ctx notice Standby_offer && via notice line &&
        names notice "primary_host" offer.primary && names notice "relief_host" offer.relief in
      let+ available = cover ctx offer ~busy ~closing ~room in
      Laws.together available (Laws.route addressed true)

let cancel_offer writer (notice : Signal.kept) ~at =
  let id = Signal.text_in notice.payload "offer_id" in
  let channel = Signal.text_in notice.payload "channel" in
  if notice.signal.sg_call.cl_kind <> Kinds.Standby_offer then Ok ()
  else match id, channel with
  | Some id, Some channel ->
    let* known = Standby.find (Database.reading writer) id in
    (match known with
     | Some offer when String.equal offer.channel channel && names notice "relief_host" offer.relief &&
                       names notice "primary_host" offer.primary ->
       (* At the deadline a timeout takes precedence over withdrawal.
          The reply history decides who can be invited next. *)
       let* (_ : int) = Standby.expire writer ~channel ~now:at () in
       let+ (_ : bool) = Standby.settle writer id (Called_off "assignment_changed") ~at in ()
     | Some _ | None -> Ok ())
  | None, _ | Some _, None -> Ok ()

let assignment (ctx : Clock.context) (notice : Signal.kept) (asked : Ask.kept) =
  let ask = asked.ask and place = ctx.place in
  String.equal ask.ak_channel place.channel.id &&
  (match place.presenter with
   | Some host -> String.equal ask.ak_host host
   | None -> List.is_empty place.channel.air.ch_shows && Option.is_none notice.back) &&
  (List.is_empty place.channel.air.ch_shows || asked.created_at >= float_of_int place.on_air.starts) &&
  (Option.is_none notice.back || Recipients.active_assignment place notice)

let guest (notice : Signal.kept) (asked : Ask.kept) ~outputs ~early ~on_duty ~fits =
  let* current = on_duty asked in
  match asked.question with
  | Some source when current && Panel.undecided asked.ask.ak_state ->
    let started = Option.is_some source.started_at in
    let* route = Recipients.guest notice ~outputs ~guest:asked.ask.ak_guest ~started ~early in
    if started || route <> Deliver then Ok route
    else
      let+ enough = fits source in
      Laws.route enough true
  | Some _ | None -> Ok Laws.Retire

let recorded db (ctx : Clock.context) (asked : Ask.kept) =
  match ctx.programme, ctx.place.presenter with
  | Some programme, Some host ->
    let+ decisions = Talk.decided_early db ~channel:ctx.place.channel.id ~host ~programme
        ~ask:asked.ask.ak_id ~now:ctx.at () in
    List.exists (fun (_, decision) -> decision = Panel.Passes) decisions
  | None, _ | Some _, None -> Ok false

let reply db (ctx : Clock.context) (notice : Signal.kept) (asked : Ask.kept) ~outputs ~matches =
  let ask = asked.ask and exchange = Ask.exchange asked in
  let early = notice.signal.sg_call.cl_early and declined = ask.ak_state = Declined in
  let* binding = Signal.presenter_line ~outputs From_wire (Some ask.ak_host) in
  let* link = Recipients.return_to notice ~outputs ~host:ask.ak_host in
  let line = Laws.together (Laws.route (String.equal notice.binding binding) true) link in
  let* decision = if early && declined then recorded db ctx asked else Ok false in
  let* current = match Panel.question exchange, asked.question with
    | Some question, Some kept when Panel.queued question || (Panel.began question && Panel.on_air question) ->
      matches kept
    | None, _ | Some _, _ -> Ok false in
  let answer = match Panel.reply exchange with
    | Some piece ->
      Panel.answered ask.ak_state && Panel.named ask.ak_reply piece.pc_id &&
      (Panel.began piece || (Panel.queued piece && not (Panel.too_old (Piece.oldest ~now:ctx.at) piece)))
    | None -> false in
  Ok (Laws.together (Laws.reply early declined decision current answer) line)

let panel db (ctx : Clock.context) (notice : Signal.kept) ~outputs ~early ~on_duty ~fits ~matches =
  let* known = match Signal.text_in notice.payload "ask_id" with
    | None -> Ok None
    | Some id -> Ask.find db id in
  match known with
  | Some asked when assignment ctx notice asked && intended ctx notice Panel_ask ->
    guest notice asked ~outputs ~early ~on_duty ~fits
  | Some asked when assignment ctx notice asked && intended ctx notice Panel_reply ->
    reply db ctx notice asked ~outputs ~matches
  | None | Some _ -> Ok Laws.Retire

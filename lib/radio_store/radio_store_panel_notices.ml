module Ask = Radio_store_ask
module Config = Radio_station.Config
module Database = Radio_store_database
module Instant = Radio_store_instant
module Laws = Radio_recipients_laws
module Mode = Radio_store_mode
module Panel = Radio_panel_laws
module Signal = Radio_store_signal
module Signals = Radio_store_signals
module Text = Radio_station.Text

open Result.Syntax

type lines = {
  outputs : string list;
  returns : string -> string option;
}

let fields (a : Panel.ask) =
  [ "channel", `String a.ak_channel; "ask_id", `String a.ak_id;
    "thread_id", `String a.ak_thread; "guest", `String a.ak_guest ]

(* The binding is part of the id. Check the other binding as well:
   only open_invitation may move a private reservation to the cue. *)
let post writer lines ~own ~binding kind ~key payload ~at =
  let other = if String.equal own binding then Signal.cue else own in
  let* alternate = Signal.id ~binding:other kind ~key in
  let* prior = Signal.find (Database.reading writer) alternate in
  match prior with
  | Some _ -> Ok false
  | None ->
    let+ posted = Signals.post writer ~binding kind payload ~key ~returns:lines.returns ~at () in
    posted.wakes

let issue writer lines (a : Panel.ask) ~own ~at route =
  let key = Signal.question_key a.ak_id in
  let send binding extra =
    let tools = `List [ `String "radio_inbox"; `String "radio_panel_reply" ] in
    let payload = fields a @ [ "host", `String a.ak_host; "tools", tools ] @ extra in
    post writer lines ~own ~binding Radio_signals_laws.Panel_ask ~key payload ~at in
  match route with
  | Laws.No_call -> Ok false
  | Preview -> send own [ "prepare", `Bool true ]
  | (Direct | Shared) as live ->
    let* opened = Signals.open_invitation writer ~guest:a.ak_guest ~key
        ~outputs:lines.outputs ~returns:lines.returns ~at in
    match opened with
    | Stays -> Ok false
    | Wakes -> Ok true
    | Not_early -> send (if live = Direct then own else Signal.cue) []

let invite writer lines ~channel ~question ~prepare ~on_duty ~fits ~at =
  let db = Database.reading writer in
  let* _ = Instant.exact "guest invitation" at in
  let* live = Mode.on_air db in
  let* found = if live then Ask.by_question db question else Ok None in
  match found with
  | None -> Ok false
  | Some kept ->
    let a = kept.ask and exchange = Ask.exchange kept in
    match Panel.question exchange, kept.question with
    | Some q, Some source when String.equal a.ak_channel channel && String.equal q.pc_id question &&
                              Panel.undecided a.ak_state ->
      let* own = Text.port "panel" a.ak_guest in
      let direct = List.mem own lines.outputs in
      let* current = on_duty kept in
      let aired = Panel.on_air q && Panel.began q in
      let* early =
        if current && prepare && direct && Panel.preview_for (Some a.ak_guest) exchange
        then fits source else Ok false in
      let route = Laws.invite current aired early direct (List.mem Signal.cue lines.outputs) in
      issue writer lines a ~own ~at route
    | None, _ | Some _, _ -> Ok false

let reply station (kept : Ask.kept) =
  let a = kept.ask and exchange = Ask.exchange kept in
  let* question = Option.to_result (Panel.question exchange) ~none:"A decision needs its question" in
  let early = if Panel.began question then [] else [ "prepared", `Bool true ] in
  let common choice = fields a @ [ "decision", `String choice ] @ early in
  match a.ak_state with
  | Answered ->
    (match Panel.reply exchange with
     | Some piece when Panel.named a.ak_reply piece.pc_id && Panel.queued piece ->
       let callout = match a.ak_callout with
         | None -> []
         | Some who ->
           [ "called_by", `String a.ak_guest; "callout_guest", `String who;
             "callout_credit", `String (Config.credit station who) ] in
       Ok (true, common "accept" @ [ "reply_segment_id", `String piece.pc_id;
            "tools", `List [ `String "radio_status"; `String "radio_speak" ] ] @ callout)
     | None | Some _ -> Error "The guest's answer is not in the queue")
  | Declined ->
    let+ reason = Option.to_result kept.reason ~none:"A declined invitation needs its reason" in
    false, common "decline" @ [ "reason", `String reason ]
  | Open | Expired | Withdrawn -> Error "Only the guest's decision can be sent to the presenter"

let answered writer station lines ~ask ~at =
  let db = Database.reading writer in
  let* _ = Instant.exact "guest decision" at in
  let* live = Mode.on_air db in
  let* () = if live then Ok () else Error "Only a live exchange can send the guest's decision" in
  let* saved = Ask.find db ask in
  let* kept = Option.to_result saved ~none:"The guest's invitation is missing" in
  let* accepted, payload = reply station kept in
  let host = kept.ask.ak_host in
  let* own = Text.port "mic" host in
  let* binding = Signal.presenter_line ~outputs:lines.outputs From_wire (Some host) in
  let key = Signal.answer_key ask ~accepted in
  post writer lines ~own ~binding Radio_signals_laws.Panel_reply ~key payload ~at

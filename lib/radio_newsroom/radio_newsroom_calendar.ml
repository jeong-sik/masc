module Alert = Radio_newsroom_alert
module Clock = Radio_store.Clock
module Command = Radio_store.Command
module Config = Radio_station.Config
module Database = Radio_store.Database
module Date = Radio_store.Date
module Kinds = Radio_signals_laws
module Laws = Radio_recipients_laws
module Mode = Radio_store.Mode
module Preview = Radio_sounds.Preview
module Reel = Radio_sounds.Reel
module Shows = Radio_store.Shows
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals

open Result.Syntax

type settings = {
  station : Radio_station.Config.t;
  current : bool;
  outputs : string list;
}

type publication = {
  preview : Preview.t;
  mode : Mode.t;
  recipient : (string * string) option;
}

type t = {
  library : Reel.t;
  latest : publication option Atomic.t;
  running : bool Atomic.t;
}

let create library = { library; latest = Atomic.make None; running = Atomic.make false }

let reason = Alert.calendar
let kind = Kinds.Newsroom_brief
let key channel = reason ^ ":" ^ channel

(* A new delivery compares against the last actual delivery on the
   same private line. A superseded attempt is not a new baseline. *)
let delivery db ~live ~recipient ~channel ~edition =
  let* prior = match recipient with
    | None -> Ok None
    | Some (_, binding) -> Signal.last_receipt db ~coalesce:(key channel) ~binding in
  let unchanged = Option.map (fun (s : Signal.kept) -> Signal.text_in s.payload "edition" = Some edition) prior in
  let base = key channel ^ ":" ^ edition in
  match Laws.announce live (Option.is_some recipient) unchanged, prior, recipient with
  | No_letter, _, _ -> Ok None
  | First_edition, None, Some desk -> Ok (Some (desk, base))
  | After_receipt, Some signal, Some desk -> Ok (Some (desk, base ^ ":" ^ signal.id))
  | (First_edition | After_receipt), _, _ -> Error "inconsistent previous calendar delivery"

let request writer ~at ({ preview; mode; recipient } : publication) =
  let post (channel, edition) =
    let* next = delivery (Database.reading writer) ~live:(mode = Mode.Live) ~recipient ~channel ~edition in
    match next with
    | None -> Ok false
    | Some ((editor, binding), id) ->
      let payload =
        [ "source", `String Alert.editorial; "channel", `String channel; "recipient", `String editor;
          "reason", `String reason; "edition", `String edition; "items", `Null;
          "tools", `List [ `String "radio_status"; `String "radio_newsroom" ] ] in
      let+ posted = Signals.post writer ~binding kind payload ~key:id ~coalesce:(key channel)
          ~again:true ~returns:(fun _ -> None) ~at () in
      posted.wakes in
  let+ sent = Masc_result_list.map post (Preview.editions preview) in
  List.exists Fun.id sent

let observe db ~settings ~now =
  let* input = settings () in
  let at = now () in
  let* station = Radio_store.Channels.on_air db input.station in
  let* mode = Mode.read db in
  let+ recipient = Shows.editor_line station ~outputs:input.outputs station.calendar_editor in
  input.current, station, mode, recipient, at

let active preview station at =
  if Preview.checked_at preview > at then Ok false
  else Preview.current preview station ~at

let cached t station at =
  match Atomic.get t.latest with
  | None -> Ok None
  | Some published ->
    let+ current = active published.preview station at in
    if current then Some published else None

(* A receipt can arrive after replacement. A line can also come back
   after reservation retired its notice. Both can change the next
   delivery without changing any of the material in the forecast. *)
let missing db ~mode ~recipient preview =
  let needed (channel, edition) =
    let* expected = delivery db ~live:(mode = Mode.Live) ~recipient ~channel ~edition in
    match expected with
    | None -> Ok false
    | Some ((_, binding), key) ->
      let* id = Signal.id ~binding kind ~key in
      Signals.needed db id in
  let+ changes = Masc_result_list.map needed (Preview.editions preview) in
  List.exists Fun.id changes

type task = Withdraw | Leave | Reuse of Preview.t | Prepare of Config.t * float

let plan t db ~settings ~now =
  let* readable, station, mode, recipient, at = observe db ~settings ~now in
  if not readable || Reel.in_use t.library <> Some true then Ok Withdraw
  else
    let* known = cached t station at in
    match known with
    | Some old when at -. Preview.checked_at old.preview < Radio_newsroom_desk.interval ->
      let+ needs_call = missing db ~mode ~recipient old.preview in
      if needs_call || old.mode <> mode || old.recipient <> recipient then Reuse old.preview else Leave
    | None | Some _ -> Ok (Prepare (station, at))

let commit db ~settings ~now preview =
  Database.transaction db (fun writer ->
    let db = Database.reading writer in
    let* readable, station, mode, recipient, at = observe db ~settings ~now in
    let* same = active preview station at in
    if not (readable && same) then Ok None
    else
      let publication = { preview; mode; recipient } in
      let+ wakes = request writer publication ~at in
      Some (publication, wakes))

let publish t db ~settings ~now preview =
  let+ publication = commit db ~settings ~now preview in
  match publication with
  | Some (published, wakes) -> Atomic.set t.latest (Some published); wakes
  | None -> false

let refresh t db ~settings ~now =
  if not (Atomic.compare_and_set t.running false true) then Ok false
  else
    Fun.protect ~finally:(fun () -> Atomic.set t.running false) (fun () ->
      let* action = Database.snapshot db (plan t ~settings ~now) in
      match action with
      | Leave -> Ok false
      | Withdraw -> Atomic.set t.latest None; Ok false
      | Reuse preview -> publish t db ~settings ~now preview
      | Prepare (station, at) ->
        (* No writer, playout lock or signal reservation is held while
           the off-air reader examines the masters and booking windows. *)
        let* preview = Fs_compat.Systhread_host.run ~label:"radio-calendar"
            (fun () -> Preview.build t.library station ~at) in
        match preview with
        | None -> Atomic.set t.latest None; Ok false
        | Some preview -> publish t db ~settings ~now preview)

let check t db (ctx : Clock.context) (notice : Signal.kept) ~outputs ~current =
  let channel = ctx.place.channel and station = ctx.station in
  let says key value = Signal.text_in notice.payload key = Some value in
  if notice.signal.sg_call.cl_kind <> kind || Option.is_some notice.back ||
     not (says "source" Alert.editorial && says "reason" reason && says "channel" channel.id) ||
     not channel.air.ch_enabled
  then Ok Laws.Retire
  else
    let* live = Mode.on_air db in
    let supply = Reel.in_use t.library in
    let fresh = live && current && Option.is_some supply in
    let* recipient = Shows.editor_line station ~outputs station.calendar_editor in
    let intended = match recipient with
      | Some (editor, binding) -> String.equal binding notice.binding && says "recipient" editor
      | None -> false in
    let enabled = supply = Some true in
    let* view = if fresh && intended && enabled then cached t station ctx.at else Ok None in
    let+ known = match view with
      | None -> Ok None
      | Some { preview; _ } ->
        match List.assoc_opt channel.id (Preview.editions preview) with
        | None -> Ok (Some false)
        | Some edition ->
          let* expected = delivery db ~live ~recipient ~channel:channel.id ~edition in
          match expected with
          | None -> Ok (Some false)
          | Some ((_, binding), key) ->
            let+ id = Signal.id ~binding kind ~key in
            Some (String.equal notice.id id && says "edition" edition) in
    Laws.calendar fresh intended enabled known

let status t (ctx : Clock.context) ~current ~reader =
  if not current then Ok []
  else
    match Atomic.get t.latest with
    | Some { preview; _ } when Preview.checked_at preview <= ctx.at ->
      Preview.status preview ctx.station ~at:ctx.at ~reader ~channel:ctx.place.channel.id
    | None | Some _ -> Ok []

type overview = { ready : bool; calendar : Yojson.Safe.t }

let overview t (ctx : Clock.context) ~current ~reader ~outputs =
  let station = ctx.station and channel = ctx.place.channel.id in
  let view = Reel.view t.library station in
  let* supply = Reel.supply view ~channel ~at:ctx.at in
  let* ready, error, inventory = match supply with
    | Unpublished -> Ok (false, false, [])
    | Interrupted_supply -> Ok (false, true, [])
    | Available { ready; eligible; expires_at } ->
      let+ today = Date.at station.zone (Radio_store.Instant.second ctx.at) in
      let month = Date.month_to_string (Date.year today) (Date.month today) in
      let expires = Option.fold ~none:`Null ~some:(fun at -> `Float at) expires_at in
      ready, false, [ "month", `String month;
                      "eligible", eligible; "expires_at", expires ] in
  let* notes =
    if not (current && Preview.admitted station reader) then Ok []
    else
      let* recipient = Shows.editor_line station ~outputs station.calendar_editor in
      let+ pages = status t ctx ~current ~reader in
      let editor = Option.fold ~none:`Null ~some:(fun name -> `String name) station.calendar_editor in
      ("editor", editor) :: ("editor_wired", `Bool (Option.is_some recipient)) :: pages in
  if not (Reel.current view) then Error "the station library changed during the report"
  else
    let calendar = `Assoc ([ "ready", `Bool ready; "update_error", `Bool error ] @ inventory @ notes) in
    Ok { ready; calendar }

let page t (ctx : Clock.context) ~current ~reader ~month ~offset ~limit ~edition =
  match Atomic.get t.latest with
  | Some { preview; _ } when current && Preview.checked_at preview <= ctx.at ->
    Preview.page preview ctx.station ~at:ctx.at ~reader ~channel:ctx.place.channel.id ~month ~offset ~limit ~edition
  | None | Some _ ->
    Command.refused "calendar_unavailable" "No current schedule forecast. Check radio_status later."

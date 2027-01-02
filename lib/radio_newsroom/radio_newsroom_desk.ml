module Alert = Radio_newsroom_alert
module Articles = Radio_reports.Articles
module Config = Radio_station.Config
module Database = Radio_store.Database
module Date = Radio_store.Date
module Feeds = Radio_reports.Feeds
module Instant = Radio_store.Instant
module Laws = Radio_newsroom_laws
module Mode = Radio_store.Mode
module Presenters = Radio_store.Presenters
module Settings = Radio_reports.Settings
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals
module Story = Radio_store.Story
module Wire = Radio_store.Wire

open Result.Syntax

type station = {
  records : Database.t;
  config : unit -> Config.t;
  current : unit -> bool;
  outputs : unit -> string list;
  cancel : Story.cancels;
  withdraw : Story.cancels;
  wake : unit -> unit;
  now : unit -> float;
  warn : string -> unit;
}

type check = { at : float; answered : string list; silent : string list; fresh : int; disputed : int }

(* The feeds of each channel, by their ids. *)
type taken = (string * string list) list

(* When one of these changes, the publishers are asked at once. *)
type situation = {
  taken : taken;
  mode : Mode.t;
  editor : string option;
  presenters : (string * string option * int option) list;
}

let same_situation (previous : situation) (current : situation) =
  previous.taken = current.taken && previous.mode = current.mode
  && Option.equal String.equal previous.editor current.editor
  && previous.presenters = current.presenters

type settings = Unread | Refused of string | Read

type t = {
  station : station;
  file : string;
  mutable settings : settings;
  mutable takes : taken option;  (** As the records have it. *)
  mutable checks : (string * check) list;
  mutable asked : situation option;
  mutable due : float;
  mutable pause : float;
  warned : (string, string) Hashtbl.t;
}

let shortest_pause = 1.
let longest_pause = 15.
let interval = Float.of_int Feeds.refresh_seconds

let create station ~settings =
  { station; file = settings; settings = Unread; takes = None; checks = []; asked = None; due = 0.;
    pause = shortest_pause; warned = Hashtbl.create 1 }

let pause t = t.pause
let settings_error t = match t.settings with Refused why -> Some why | Unread | Read -> None
let checked t channel = List.assoc_opt channel t.checks

(* -- Which feeds the channels take. -- *)

let feeds_of taken channel = List.assoc_opt channel taken

let checked_for t ~channel ~feeds =
  let latest = Story.feeds_of t.takes channel and wanted = Story.feeds_of feeds channel in
  if Option.equal (List.equal String.equal) latest wanted then checked t channel else None

let identifiers chosen =
  List.map (fun (channel, feeds) -> channel, List.map (fun (feed : Feeds.t) -> feed.id) feeds) chosen

let sources_at path = Option.map identifiers (Result.to_option (Settings.feeds path))
let sources t = sources_at t.file

let today db ctx ~feeds =
  Radio_store.Today.read db ctx ~feeds
    ~weather:Radio_reports.Weather.source ~traffic:Radio_reports.Traffic.source

let follow t taken =
  let at = t.station.now () in
  let+ () = Database.transaction t.station.records (fun db -> Wire.follow db taken ~at ~cancel:t.station.cancel) in
  let before = Option.value t.takes ~default:[] in
  let same (channel, _) =
    Option.equal (List.equal String.equal) (feeds_of taken channel) (feeds_of before channel) in
  t.checks <- List.filter same t.checks;
  t.takes <- Some taken

(* A mistake in the settings takes no lead back. Until it is corrected nobody is asked. *)
let sync t =
  match Settings.feeds t.file with
  | Error why ->
    if settings_error t <> Some why then t.station.warn ("no publisher is asked: " ^ why);
    t.settings <- Refused why;
    Ok None
  | Ok chosen ->
    let of_channel (channel : Config.channel) =
      if channel.air.ch_enabled then Option.map (fun feeds -> channel.id, feeds) (List.assoc_opt channel.id chosen)
      else None in
    let feeds = List.filter_map of_channel (t.station.config ()).channels in
    let taken = identifiers feeds in
    let+ () = if t.takes = Some taken then Ok () else follow t taken in
    t.settings <- Read;
    Some feeds

(* -- Who is told. -- *)

let mic t presenter =
  Signal.presenter_line ~outputs:(t.station.outputs ()) From_wire (Some presenter)

(* The shared output would tell everybody, so an editor needs one of their own. *)
let desk t config = Radio_store.Shows.editor_line config ~outputs:(t.station.outputs ()) config.news_editor

let desk_of channel = "news_desk:" ^ channel

let texts values = `List (List.map (fun value -> `String value) values)
let tools = "tools", texts [ "radio_status"; "radio_newsroom" ]
(* News is not urgent enough for a return line. *)
let returns (_ : string) = None

let tell_presenter t db (now : Presenters.t) presenter ~edition items ~at =
  let* binding = mic t presenter in
  let channel = now.channel.id in
  Signals.post db ~binding Radio_signals_laws.Newsroom_brief
    [ "channel", `String channel; "host", `String presenter; "slot_start", `Int now.on_air.starts;
      "slot_end", `Int now.on_air.ends; "source", `String Alert.wire;
      "items", Option.fold items ~none:`Null ~some:texts; tools ]
    ~key:(String.concat ":" [ Alert.wire; channel; edition ]) ~returns ~at ()

let tell_editor db channel (editor, binding) reason ~edition items ?coalesce ~at () =
  Signals.post db ~binding Radio_signals_laws.Newsroom_brief
    [ "source", `String Alert.editorial; "channel", `String channel; "recipient", `String editor;
      "reason", `String reason; "edition", `String edition; "items", items; tools ]
    ~key:(String.concat ":" [ reason; channel; edition ]) ?coalesce ~again:true ~returns ~at ()

let local_date (config : Config.t) ~at = Result.map Date.to_string (Date.at config.zone (Instant.second at))

let call t db config (now : Presenters.t) presenter desk ~at (call : string Laws.call) =
  let channel = now.channel.id in
  match call, desk with
  | Present [], _ | (Review _ | Silent), None -> Ok None
  | Present (first :: _ as items), _ ->
    Result.map Option.some (tell_presenter t db now presenter ~edition:first (Some items) ~at)
  | Review items, Some desk ->
    let items = texts (List.sort String.compare items) in
    let* edition = Signal.digest [ items ] in
    Result.map Option.some (tell_editor db channel desk Alert.review ~edition items ~at ())
  | Silent, Some desk ->
    let* edition = local_date config ~at in
    Result.map Option.some
      (tell_editor db channel desk Alert.unavailable ~edition `Null ~coalesce:(Alert.unavailable ^ ":" ^ channel) ~at ())

(* Whether the editor is new here, or nobody was here last time. *)
let comes_to_the_desk db channel desk =
  let there = Option.fold desk ~none:"" ~some:snd in
  let* before = Database.meta (Database.reading db) (desk_of channel) in
  if String.equal (Option.value before ~default:"") there then Ok false
  else Result.map (fun () -> true) (Database.set_meta db (desk_of channel) there)

let undecided db channel ~at =
  Result.map (List.map (fun (story : Story.kept) -> story.id)) (Wire.leads db ~channel ~at None)

let wake t posted = if List.exists (fun (one : Signals.posted) -> one.wakes) posted then t.station.wake ()

(* -- What the publishers brought. -- *)

let copy (feed : Feeds.t) ({ address; headline; published_at; expires_at } : Articles.t) =
  address, { Wire.feed = feed.id; publisher = feed.credit; title = headline; published_at; expires_at }

(* Every address once, with all its copies. *)
let by_address copies =
  let seen = Hashtbl.create 64 in
  let first address = not (Hashtbl.mem seen address) && (Hashtbl.add seen address (); true) in
  let of_address address =
    address, List.filter_map (fun (other, copy) -> if String.equal other address then Some copy else None) copies in
  List.map of_address (List.filter first (List.map fst copies))

let receive t (config : Config.t) answers ~at (channel : Config.channel) feeds =
  let articles (feed : Feeds.t) = Option.bind (List.assoc_opt feed.id answers) Result.to_option in
  let answered, silent = List.partition (fun feed -> Option.is_some (articles feed)) feeds in
  let copies = List.concat_map (fun feed -> List.map (copy feed) (Option.value (articles feed) ~default:[])) feeds in
  let* told =
    Database.transaction t.station.records (fun db ->
      let reading = Database.reading db in
      let* now = Presenters.now reading config channel ~at in
      let take (url, copies) =
        Wire.take db ~channel:channel.id ~url copies ~at ~on_air:(Option.is_some now.presenter)
          ~complete:(silent = []) ~cancel:t.station.cancel ~withdraw:t.station.withdraw in
      let* outcomes = Masc_result_list.map take (by_address copies) in
      match now.presenter with
      | None -> Ok None
      | Some presenter ->
        let fresh = List.filter_map (fun (outcome : Wire.outcome) -> outcome.fresh) outcomes in
        let* waiting = undecided reading channel.id ~at in
        let* desk = desk t config in
        let* is_new = comes_to_the_desk db channel.id desk in
        let calls = Laws.tells (Option.map (fun _ -> is_new) desk) waiting fresh (silent <> []) in
        let+ posted = Masc_result_list.map (call t db config now presenter desk ~at) calls in
        let disputed = List.length (List.filter (fun (outcome : Wire.outcome) -> outcome.disputed) outcomes) in
        Some (List.filter_map Fun.id posted, List.length fresh, disputed)) in
  let ids = List.map (fun (feed : Feeds.t) -> feed.id) in
  Option.iter
    (fun (posted, fresh, disputed) ->
       let check = { at; answered = ids answered; silent = ids silent; fresh; disputed } in
       t.checks <- (channel.id, check) :: List.remove_assoc channel.id t.checks;
       wake t posted) told;
  Ok ()

(* -- One look. -- *)

let situation t (config : Config.t) ~at =
  let* mode = Mode.read t.station.records in
  let taken = match t.settings, t.takes with
    | Read, Some taken -> taken
    | Read, None | (Unread | Refused _), _ -> [] in
  let presenter (channel : Config.channel) =
    let+ now = Presenters.now t.station.records config channel ~at in
    channel.id, now.presenter, (if channel.air.ch_shows = [] then None else Some now.on_air.starts) in
  let with_feeds (channel : Config.channel) = List.mem_assoc channel.id taken in
  let+ presenters = Masc_result_list.map presenter (List.filter with_feeds config.channels) in
  { taken; mode; editor = config.news_editor; presenters }

let ask t ~fetch taken =
  let by_id (one : Feeds.t) (other : Feeds.t) = String.compare one.id other.id in
  let feeds = List.sort_uniq by_id (List.concat_map snd taken) in
  let* on_air = Mode.on_air t.station.records in
  if feeds = [] || not on_air then Ok ()
  else
    let one (feed : Feeds.t) =
      feed.id, Radio_newsroom_fetch.run (fun () -> fetch feed) in
    let answers = Eio.Fiber.List.map one feeds in
    List.iter (fun (feed, answer) -> Result.iter_error (fun why -> t.station.warn (feed ^ ": " ^ why)) answer) answers;
    (* Meanwhile the operator may have chosen other feeds. The next look asks for those. *)
    let* still_taken = sync t in
    let* on_air = Mode.on_air t.station.records in
    if Option.map identifiers still_taken <> Some (identifiers taken) || not on_air then Ok ()
    else
      let config = t.station.config () and at = t.station.now () in
      Masc_result_list.iter
        (fun (channel : Config.channel) ->
           Option.fold (feeds_of taken channel.id) ~none:(Ok ()) ~some:(receive t config answers ~at channel))
        config.channels

let look t ~fetch =
  let looked =
    let* taken = sync t in
    let at = t.station.now () in
    let* situation = situation t (t.station.config ()) ~at in
    let now = Instant.parts at in
    let changed = not (Option.equal same_situation t.asked (Some situation)) in
    let asks = Laws.asks changed (Instant.parts t.due) now in
    if asks then begin
      t.asked <- Some situation;
      t.due <- at +. interval
    end;
    t.pause <-
      Instant.instant
        (Laws.rest (Instant.parts shortest_pause) (Instant.parts longest_pause) (Instant.parts t.due) now);
    match asks, taken with
    | true, Some selection -> ask t ~fetch selection
    | false, _ | true, None -> Ok () in
  if Result.is_error looked then t.pause <- longest_pause;
  looked

(* -- An alert whose turn has come. -- *)

let still_open db (channel : Config.channel) items ~at =
  let+ undecided = undecided db channel.id ~at in
  match items with
  | None -> not (List.is_empty undecided)
  | Some ids -> List.exists (fun id -> List.mem id undecided) ids

let no_replacement _writer = Ok []

let for_presenter t db config channel (alert : Signal.kept) (letter : Alert.microphone) ~at =
  let readable = t.settings = Read in
  match channel with
  | None -> Ok (Laws.Microphone (readable, false, false, false, false), no_replacement)
  | Some (channel : Config.channel) ->
    let* undecided = still_open db channel letter.items ~at in
    let* now = Presenters.now db config channel ~at in
    (match now.presenter with
     | None -> Ok (Laws.Microphone (readable, true, undecided, false, false), no_replacement)
     | Some presenter ->
       let+ mic = mic t presenter in
       let theirs =
         String.equal letter.host presenter && String.equal mic alert.binding
         && (channel.air.ch_shows = []
             || (letter.starts = now.on_air.starts && letter.ends = now.on_air.ends)) in
       Laws.Microphone (readable, true, undecided, true, theirs),
       fun writer ->
         Result.map (fun posted -> [ posted ])
           (tell_presenter t writer now presenter ~edition:alert.id letter.items ~at))

(* When nobody is said to be at the desk, whoever comes next gets all that waits. *)
let leave_the_desk channel (alert : Signal.kept) db =
  let* there = Database.meta (Database.reading db) (desk_of channel) in
  if there = Some alert.binding then Result.map (fun () -> []) (Database.set_meta db (desk_of channel) "")
  else Ok []

let for_editor t db config channel (alert : Signal.kept) recipient notice ~at =
  match channel with
  | None -> Ok (Laws.Closed_channel, no_replacement)
  | Some (channel : Config.channel) ->
    let* desk = desk t config in
    let theirs = match desk with
      | Some (editor, own) -> String.equal recipient editor && String.equal own alert.binding
      | None -> false in
    let+ matter = match notice with
      | Alert.Review items ->
        let+ undecided = still_open db channel (Some items) ~at in
        Laws.News undecided
      | Alert.Silence edition ->
        let+ date = local_date config ~at in
        Laws.Silence
          (String.equal edition date, Option.map (fun check -> check.silent <> []) (checked t channel.id)) in
    let taken = Option.fold ~none:false ~some:(List.mem_assoc channel.id) t.takes in
    Laws.News_desk (theirs, t.settings = Read && t.station.current (), taken, matter),
    leave_the_desk channel.id alert

let assignment t db (config : Config.t) alert letter ~at =
  let channel id =
    List.find_opt (fun (ch : Config.channel) -> ch.air.ch_enabled && String.equal ch.id id) config.channels in
  match letter with
  | Error _ -> Ok (Laws.Damaged, no_replacement)
  | Ok (Alert.Other _) -> Ok (Laws.Elsewhere, no_replacement)
  | Ok (Alert.To_presenter (id, mic)) -> for_presenter t db config (channel id) alert mic ~at
  | Ok (Alert.To_editor (id, recipient, notice)) -> for_editor t db config (channel id) alert recipient notice ~at

type decision = Send | Handled | Check_with_owner

type assessment = {
  desk : t;
  id : string;
  result : (decision, string) result;
  posted : Signals.posted list;
}

(* Inspect the assignment once. Only the delivery path has a writer
   with which it can perform the proposed handover. *)
let inspect t reading ~config ~resolve ~playing alert ~at =
  let letter = Alert.read alert in
  let* facts, instead = assignment t reading config alert letter ~at in
  let+ standing = match Laws.standing_of playing facts with
    | Needs_owner ->
      (match letter with
       | Ok (Alert.Other role) -> resolve role alert
       | Ok (Alert.To_presenter _ | Alert.To_editor _) | Error _ ->
         Error "the newsroom could not identify the owner of a notice")
    | (Goes | Waits | Over | Passes_on) as standing -> Ok standing in
  standing, letter, instead

let assess_using t db ~config ~resolve (seen : Signal.kept) ~at =
  let reading = Database.reading db in
  if reading != t.station.records then Error "the newsroom and sender must share the station database"
  else
    let done_with result posted = { desk = t; id = seen.id; result; posted } in
    let* known = Signal.find reading seen.id in
    match known with
    | Some alert when Radio_signals_laws.waits alert.signal ->
      let* playing = Mode.on_air reading in
      let* standing, letter, instead = inspect t reading ~config ~resolve ~playing alert ~at in
      let stop () = Signals.failed db alert.id (Signals.Refused Signal.superseded) ~at in
      (match standing with
       | Needs_owner -> Ok (done_with (Ok Check_with_owner) [])
       | Goes -> Ok (done_with (Ok Send) [])
       | Waits ->
         (* Deferring a damaged letter is itself a successful change.
            Propagating the diagnostic now would undo that change. *)
         let until = Float.max alert.next_attempt_at (at +. longest_pause) in
         let+ () = Signals.put_off db alert.id ~until in
         let result = match letter with
           | Ok _ -> Ok Handled
           | Error why -> Error (alert.id ^ ": " ^ why) in
         done_with result []
       | Over ->
         let+ () = stop () in
         done_with (Ok Handled) []
       | Passes_on ->
         let* () = stop () in
         let+ posted = instead db in
         done_with (Ok Handled) posted)
    | Some _ | None -> Ok (done_with (Ok Handled) [])

let assess t db ~config seen ~at =
  assess_using t db ~config ~resolve:(fun _ _ -> Ok Laws.Needs_owner) seen ~at

let decision checked = Result.value checked.result ~default:Handled

let publish { desk = t; id; result; posted } =
  wake t posted;
  (* Report each new defect once, without consuming delivery attempts. *)
  match result with
  | Ok _ -> Hashtbl.remove t.warned id
  | Error why ->
    if Hashtbl.find_opt t.warned id <> Some why then (
      Hashtbl.replace t.warned id why;
      t.station.warn why)

let decide t seen ~at =
  let* checked = Database.transaction t.station.records (fun db ->
    assess t db ~config:(t.station.config ()) seen ~at) in
  publish checked;
  checked.result

type check_owner =
  Radio_store.Database.t -> Radio_store.Clock.context -> Radio_store.Signal.kept ->
  outputs:string list -> current:bool -> (Radio_store.Recipients.decision, string) result

type desks = { calendar : check_owner; music : check_owner }

(* The parser chose one owner. The reservation never attempts a second
   interpretation, even when the first owner has no current assignment. *)
let owner t db (config : Config.t) ~desks ~heartbeat ~at role (notice : Signal.kept) =
  let id = Signal.text_in notice.payload "channel" in
  let selected (ch : Config.channel) = ch.air.ch_enabled && Some ch.id = id in
  match List.find_opt selected config.channels with
  | None -> Ok Laws.Over
  | Some ch ->
    let outputs = t.station.outputs () and current = t.station.current () in
    let* ctx = Radio_store.Clock.inspect db config ch ~at in
    let+ decision = match role with
      | Alert.Submission -> Radio_store.News_alerts.check db ctx notice ~outputs
      | Planning -> Radio_store.Editors.check db ctx notice ~outputs ~current ~heartbeat
      | Calendar -> desks.calendar db ctx notice ~outputs ~current
      | Reserve -> desks.music db ctx notice ~outputs ~current
      | Programme ->
        (* It ended, whoever is on the air by now. *)
        let line = Signal.programme_ended in
        Ok (if String.equal notice.binding line && List.mem line outputs
            then Radio_store.Recipients.Deliver else Radio_store.Recipients.Retire)
      | Outside -> Error "this signal does not belong to the newsroom" in
    match decision with
    | Radio_store.Recipients.Deliver -> Laws.Goes
    | Wait -> Laws.Waits
    | Retire -> Laws.Over

(* A paused station can still be waiting for a correct receipt.
   Ask whether this assignment holds for live delivery. Do not
   publish, move the deadline or contact a replacement. *)
let awaits_receipt t reading ~config ~resolve ~at (notice : Signal.kept) =
  let+ standing, _, _ = inspect t reading ~config ~resolve ~playing:true notice ~at in
  match standing with
  | Goes | Waits -> true
  | Needs_owner | Over | Passes_on -> false

let unconfirmed t ~sender ~config ~desks ~heartbeat reading ~at ~other =
  if reading != t.station.records then Error "the newsroom and sender must share the station database"
  else
    let resolve = owner t reading config ~desks ~heartbeat ~at in
    let current (notice : Signal.kept) =
      match notice.signal.sg_call.cl_kind with
      | Newsroom_brief -> awaits_receipt t reading ~config ~resolve ~at notice
      | Script_review | Script_changes | Script_queued | Panel_ask | Panel_reply | Listener_request
      | Break_due | Break_reminder | Standby_offer | Shift_start | Shift_closing | Shift_invite | Shift_prepare ->
        other reading notice in
    Radio_calls.Dispatch.unconfirmed sender reading ~current

let reserve t ~config ~desks ~heartbeat writer (notice : Signal.kept) ~at =
  if notice.signal.sg_call.cl_kind <> Radio_signals_laws.Newsroom_brief then
    Error "only newsroom notices can be reserved by a news desk"
  else
    let resolve = owner t (Database.reading writer) config ~desks ~heartbeat ~at in
    let* checked = assess_using t writer ~config ~resolve notice ~at in
    let action = match decision checked with
      | Send -> Radio_calls_laws.Send
      | Handled | Check_with_owner -> Radio_calls_laws.Keep_waiting in
    Ok { Radio_calls.Line.action; publish = (fun () -> publish checked) }

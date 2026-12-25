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
module Text = Radio_station.Text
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

type settings = Unread | Refused | Read

type t = {
  station : station;
  file : string;
  mutable settings : settings;
  mutable takes : taken option;  (** As the records have it. *)
  mutable checks : (string * check) list;
  mutable asked : situation option;
  mutable due : float;
  mutable pause : float;
}

let shortest_pause = 1.
let longest_pause = 15.
let interval = 15. *. 60.

let create station ~settings =
  { station; file = settings; settings = Unread; takes = None; checks = []; asked = None; due = 0.;
    pause = shortest_pause }

let pause t = t.pause
let checked t channel = List.assoc_opt channel t.checks

(* -- Which feeds the channels take. -- *)

let feeds_of taken channel = List.assoc_opt channel taken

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
    if t.settings <> Refused then t.station.warn ("no publisher is asked: " ^ why);
    t.settings <- Refused;
    Ok []
  | Ok chosen ->
    let of_channel (channel : Config.channel) =
      if channel.air.ch_enabled then Option.map (fun feeds -> channel.id, feeds) (List.assoc_opt channel.id chosen)
      else None in
    let feeds = List.filter_map of_channel (t.station.config ()).channels in
    let taken = List.map (fun (channel, feeds) -> channel, List.map (fun (feed : Feeds.t) -> feed.id) feeds) feeds in
    let+ () = if t.takes = Some taken then Ok () else follow t taken in
    t.settings <- Read;
    feeds

(* -- Who is told. -- *)

let mic t presenter =
  let+ own = Text.port "mic" presenter in
  match t.station.outputs () with
  | [] -> own
  | wired -> if List.mem own wired then own else Signal.cue

(* The shared output would tell everybody, so an editor needs one of their own. *)
let desk t (config : Config.t) =
  match config.news_editor with
  | None -> Ok None
  | Some editor ->
    let+ own = Text.port "desk" editor in
    if List.mem own (t.station.outputs ()) then Some (editor, own) else None

(* An empty text when nobody is there. *)
let desk_of channel = "news_desk:" ^ channel

let texts values = `List (List.map (fun value -> `String value) values)
let tools = "tools", texts [ "radio_status"; "radio_newsroom" ]
let from_the_wire = "wire"
let editorial = "editorial"
let review = "news_review"
let unavailable = "news_unavailable"

(* News is not urgent enough for a return line. *)
let returns (_ : string) = None

let tell_presenter t db (now : Presenters.t) presenter ~edition items ~at =
  let* binding = mic t presenter in
  let channel = now.channel.id in
  Signals.post db ~binding Radio_signals_laws.Newsroom_brief
    [ "channel", `String channel; "host", `String presenter; "slot_start", `Int now.on_air.starts;
      "slot_end", `Int now.on_air.ends; "source", `String from_the_wire; "items", texts items; tools ]
    ~key:(String.concat ":" [ from_the_wire; channel; edition ]) ~returns ~at ()

let tell_editor t db channel (editor, binding) reason ~edition items ?coalesce ~at () =
  Signals.post db ~binding Radio_signals_laws.Newsroom_brief
    [ "source", `String editorial; "channel", `String channel; "recipient", `String editor;
      "reason", `String reason; "edition", `String edition; "items", items; tools ]
    ~key:(String.concat ":" [ reason; channel; edition ]) ?coalesce ~again:true ~returns ~at ()

let today (config : Config.t) ~at = Result.map Date.to_string (Date.at config.zone (Instant.second at))

let call t db config (now : Presenters.t) presenter desk ~at (call : string Laws.call) =
  let channel = now.channel.id in
  match call, desk with
  | Present [], _ | (Review _ | Silent), None -> Ok None
  | Present (first :: _ as items), _ ->
    Result.map Option.some (tell_presenter t db now presenter ~edition:first items ~at)
  | Review items, Some desk ->
    let items = texts (List.sort String.compare items) in
    let* edition = Signal.digest [ items ] in
    Result.map Option.some (tell_editor t db channel desk review ~edition items ~at ())
  | Silent, Some desk ->
    let* edition = today config ~at in
    Result.map Option.some
      (tell_editor t db channel desk unavailable ~edition `Null ~coalesce:(unavailable ^ ":" ^ channel) ~at ())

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
    | Read, None | (Unread | Refused), _ -> [] in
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
    let answers = Eio.Fiber.List.map (fun (feed : Feeds.t) -> feed.id, fetch feed) feeds in
    List.iter (fun (feed, answer) -> Result.iter_error (fun why -> t.station.warn (feed ^ ": " ^ why)) answer) answers;
    (* Meanwhile the operator may have chosen other feeds. The next look asks for those. *)
    let* still_taken = sync t in
    let* on_air = Mode.on_air t.station.records in
    if still_taken <> taken || not on_air then Ok ()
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
    let asks = Laws.asks (t.asked <> Some situation) (Instant.parts t.due) now in
    if asks then begin
      t.asked <- Some situation;
      t.due <- at +. interval
    end;
    t.pause <-
      Instant.instant
        (Laws.rest (Instant.parts shortest_pause) (Instant.parts longest_pause) (Instant.parts t.due) now);
    if asks then ask t ~fetch taken else Ok () in
  if Result.is_error looked then t.pause <- longest_pause;
  looked

(* -- An alert whose turn has come. -- *)

let items (alert : Signal.kept) =
  match List.assoc_opt "items" alert.payload with
  | Some (`List items) -> List.filter_map (function `String id -> Some id | _ -> None) items
  | Some _ | None -> []

let says_whole (alert : Signal.kept) name value = List.assoc_opt name alert.payload = Some (`Int value)

let text_of (alert : Signal.kept) = Signal.text_in alert.payload

let still_open db (channel : Config.channel) alert ~at =
  let+ undecided = undecided (Database.reading db) channel.id ~at in
  List.exists (fun id -> List.mem id undecided) (items alert)

(* Next to the answer comes what is done when somebody else is to hear of it. *)
let for_presenter t db config channel (alert : Signal.kept) ~at =
  let readable = t.settings = Read in
  match channel with
  | None -> Ok (Laws.for_presenter readable false false false false, fun () -> Ok [])
  | Some (channel : Config.channel) ->
    let* undecided = still_open db channel alert ~at in
    let* now = Presenters.now (Database.reading db) config channel ~at in
    (match now.presenter with
     | None -> Ok (Laws.for_presenter readable true undecided false false, fun () -> Ok [])
     | Some presenter ->
       let+ mic = mic t presenter in
       let theirs =
         text_of alert "host" = Some presenter && String.equal mic alert.binding
         && (channel.air.ch_shows = []
             || (says_whole alert "slot_start" now.on_air.starts && says_whole alert "slot_end" now.on_air.ends)) in
       Laws.for_presenter readable true undecided true theirs,
       fun () ->
         Result.map (fun posted -> [ posted ])
           (tell_presenter t db now presenter ~edition:alert.id (items alert) ~at))

(* When nobody is said to be at the desk, whoever comes next gets all that waits. *)
let leave_the_desk db channel (alert : Signal.kept) () =
  let* there = Database.meta (Database.reading db) (desk_of channel) in
  if there = Some alert.binding then Result.map (fun () -> []) (Database.set_meta db (desk_of channel) "")
  else Ok []

let for_editor t db config channel (alert : Signal.kept) ~reason ~at =
  match channel with
  | None -> Ok (Laws.Over, fun () -> Ok [])
  | Some (channel : Config.channel) ->
    let* desk = desk t config in
    let theirs = match desk with
      | Some (editor, own) -> text_of alert "recipient" = Some editor && String.equal own alert.binding
      | None -> false in
    let+ matter =
      if String.equal reason review then
        let+ undecided = still_open db channel alert ~at in
        Laws.News undecided
      else
        let+ today = today config ~at in
        Laws.Silence
          (text_of alert "edition" = Some today, Option.map (fun check -> check.silent <> []) (checked t channel.id)) in
    let taken = List.mem_assoc channel.id (Option.value t.takes ~default:[]) in
    Laws.for_editor theirs (t.settings = Read && t.station.current ()) taken matter,
    leave_the_desk db channel.id alert

let judge t db (alert : Signal.kept) ~at =
  let config = t.station.config () in
  let is_it id (channel : Config.channel) = channel.air.ch_enabled && String.equal channel.id id in
  let channel = Option.bind (text_of alert "channel") (fun id -> List.find_opt (is_it id) config.channels) in
  if alert.signal.sg_call.cl_kind <> Radio_signals_laws.Newsroom_brief then Ok (Laws.Goes, fun () -> Ok [])
  else
    match text_of alert "source", text_of alert "reason" with
    | Some source, _ when String.equal source from_the_wire -> for_presenter t db config channel alert ~at
    | Some source, Some reason
      when String.equal source editorial && (String.equal reason review || String.equal reason unavailable) ->
      for_editor t db config channel alert ~reason ~at
    | _, _ -> Ok (Laws.Goes, fun () -> Ok [])

let may_go t (seen : Signal.kept) ~at =
  let* goes, posted =
    Database.transaction t.station.records (fun db ->
      let* known = Signal.find (Database.reading db) seen.id in
      match known with
      | Some alert when Radio_signals_laws.waits alert.signal ->
        let* standing, instead = judge t db alert ~at in
        let stop () = Signals.failed db alert.id (Signals.Refused Signal.superseded) ~at in
        (match standing with
         | Laws.Goes -> Ok (true, [])
         | Waits -> Result.map (fun () -> false, []) (Signals.put_off db alert.id ~until:(at +. longest_pause))
         | Over -> Result.map (fun () -> false, []) (stop ())
         | Passes_on ->
           let* () = stop () in
           Result.map (fun posted -> false, posted) (instead ()))
      | Some _ | None -> Ok (false, [])) in
  wake t posted;
  Ok goes

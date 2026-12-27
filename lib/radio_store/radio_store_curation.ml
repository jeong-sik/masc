module Clock = Radio_store_clock
module Command = Radio_store_command
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Kinds = Radio_signals_laws
module Laws = Radio_reserve_laws
module Mode = Radio_store_mode
module Plan = Radio_store_reserve_plan
module Proposal = Radio_store_proposal
module Recipients = Radio_store_recipients
module Reserve = Radio_store_reserve
module Script = Radio_store_script
module Shifts = Radio_shifts_laws
module Shows = Radio_store_shows
module Signal = Radio_store_signal
module Signals = Radio_store_signals
module Track = Radio_station.Track
module Tracks = Radio_store_tracks

open Result.Syntax

type inputs = {
  outputs : string list;
  current : bool;
  library : bool;
  step : float;
  handoff : float option;
  stage : bool;
  listener : bool;
  promised : bool;
  busy : bool;
  pickup : bool;
  stocked : unit -> (bool, string) result;
  held : Radio_station.Track.t -> (bool, string) result;
  links : Radio_station.Track.t -> (string list, string) result;
}

type assignment = {
  key : Proposal.t;
  desk : string;
  mic : string;
  minimum : int;
  room : float;
  stocked : bool;
}

(* The clock supplies the handoff only for a current, cleared recording.
   The introduction still needs positive room after the entire song. *)
let assignment db (ctx : Clock.context) plan input =
  let station = ctx.station and place = ctx.place and outputs = input.outputs in
  let channel = place.channel in
  let* editor = Shows.editor_line station ~outputs (Plan.curator plan) in
  match editor, place.presenter, ctx.programme, input.handoff with
  | Some (curator, desk), Some host, Some programme, Some start ->
    let* live = Mode.on_air db in
    let* scripts = Script.wired ~outputs host in
    let* mic = Signal.presenter_line ~outputs From_wire (Some host) in
    let private_lines = scripts && not (String.equal mic Signal.cue) && List.mem mic outputs in
    let enabled =
      input.library && station.auto_dj_enabled && channel.air.ch_enabled && Plan.enabled plan channel.id in
    let hosted = Shifts.hosted (Radio_store_presenters.place place) in
    let staffed = hosted && Radio_store_presenters.on_duty place ~host in
    if not (Laws.consult live input.current enabled staffed private_lines (not (String.equal curator host)))
    then Ok None
    else
      let minimum = Plan.minimum plan in
      let* key = Proposal.assignment db ctx ~host ~programme ~curator ~minimum in
      let* _ = Instant.exact "reserve handoff" start in
      let room = float_of_int key.deadline -. start in
      let* space = Plan.room_for ~room ~step:input.step ~seconds:minimum in
      let playing = match ctx.playing with
        | Some { started_at = Some first; ends_at = Some last; _ } ->
          first <= ctx.at && ctx.at < last && Float.equal start last
        | None | Some _ -> false in
      if not (Laws.opening playing input.stage input.listener input.promised space) then Ok None
      else
        let+ stocked = input.stocked () in
        Some { key; desk; mic; minimum; room; stocked }
  | _ -> Ok None

let candidate db (ctx : Clock.context) input a track =
  let* known = Tracks.find db track in
  match known with
  | None -> Ok None
  | Some row ->
    let copy = Proposal.recording row in
    let* held = input.held track in
    let* allowed = Reserve.playable db ctx.station ~current:input.current [ track ] in
    let* room = Plan.time_left ~room:a.room ~step:input.step copy in
    match Laws.supply_of a.minimum copy.seconds held (room && not (List.is_empty allowed)) false with
    | Fresh -> Ok (Some copy)
    | Blocked | Resting -> Ok None

let valid_offer db ctx input a = function
  | None -> Ok false
  | Some (value : Proposal.recording) ->
    let+ present = candidate db ctx input a value.song.track in
    present = Some value.song

let page_for db ctx input a =
  if a.stocked then Ok Laws.No_page
  else
    let* saved = Proposal.find db a.key in
    let+ valid = valid_offer db ctx input a saved in
    Laws.page_for a.stocked (Option.is_some saved) valid input.busy input.pickup

let needed = "reserve_needed"
let offered = "reserve_offer"
let kind = Kinds.Newsroom_brief

let destination a = function
  | Laws.No_page -> None
  | Ask_curator -> Some (needed, a.desk, a.key.curator, "radio_newsroom")
  | Tell_presenter -> Some (offered, a.mic, a.key.host, "radio_speak")

let coalesce a reason = reason ^ ":" ^ a.key.channel

let delivery a reason replaces =
  let name = coalesce a reason ^ ":" ^ a.key.edition in
  match replaces with None -> name | Some id -> name ^ ":reissue:" ^ id

let post writer a page ~replaces ~at =
  match destination a page with
  | None -> Ok None
  | Some (reason, binding, who, tool) ->
    let payload =
      [ "source", `String "music"; "reason", `String reason; "edition", `String a.key.edition;
        "channel", `String a.key.channel; "recipient", `String who;
        "tools", `List [ `String "radio_status"; `String "radio_search"; `String tool ] ] in
    let payload = match replaces with None -> payload | Some id -> payload @ [ "replaces", `String id ] in
    let+ posted = Signals.post writer ~binding kind payload ~key:(delivery a reason replaces)
        ~coalesce:(coalesce a reason) ~again:true ~returns:(fun _ -> None) ~at () in
    Some posted

(* A newer row may be a former curator's reissued request. Resolve the
   current edition and the original line before looking at the last row. *)
let latest db a =
  let+ rows = Signal.found db
      "coalesce_key=? AND binding=? AND kind=? AND json_extract(payload_json,'$.edition')=? \
       AND json_extract(payload_json,'$.recipient')=? ORDER BY rowid DESC LIMIT 1"
      [ Db.text (coalesce a needed); Db.text a.desk; Db.text (Signal.kind_to_string kind);
        Db.text a.key.edition; Db.text a.key.curator ] in
  List.nth_opt rows 0

let retained db a =
  let+ previous = latest db a in
  match previous with
  | Some { id; delivered_at = Some at; receipt = Some receipt; stopped = None; _ }
      when receipt <> "" && not (String.equal receipt Signal.superseded) -> Some (id, at)
  | Some _ | None -> None

let wakes = Option.fold ~none:false ~some:(fun (s : Signals.posted) -> s.wakes)

let request writer (ctx : Clock.context) ~plan input =
  let db = Database.reading writer in
  let* open_ = assignment db ctx plan input in
  match open_ with
  | None -> Ok false
  | Some a ->
    let* page = page_for db ctx input a in
    let send replaces =
      let+ sent = post writer a page ~replaces ~at:ctx.at in
      wakes sent in
    match page with
    | No_page -> Ok false
    | Tell_presenter -> send None
    | Ask_curator ->
      let* prior = latest db a in
      match prior with
      | None -> send None
      | Some signal when signal.stopped = Some Signal.superseded ->
        send (Signal.text_in signal.payload "replaces")
      | Some _ -> Ok false

let check db ctx (notice : Signal.kept) ~plan input =
  let fields = notice.payload in
  let says key text = Signal.text_in fields key = Some text in
  if notice.signal.sg_call.cl_kind <> kind || Option.is_some notice.back || not (says "source" "music")
  then Ok Recipients.Retire
  else
    let* open_ = assignment db ctx plan input in
    match open_ with
    | None -> Ok Recipients.Retire
    | Some a ->
      let* page = page_for db ctx input a in
      match destination a page with
      | None -> Ok Recipients.Retire
      | Some (reason, binding, who, _) ->
        let replaces = Signal.text_in fields "replaces" in
        let* id = Signal.id ~binding kind ~key:(delivery a reason replaces) in
        let* current = match page with
          | Ask_curator ->
            let+ prior = latest db a in
            Option.fold ~none:false ~some:(fun (s : Signal.kept) -> String.equal id s.id) prior
          | Tell_presenter -> Ok (Option.is_none replaces)
          | No_page -> Ok false in
        let correct = current && String.equal id notice.id && String.equal binding notice.binding &&
          says "recipient" who && says "reason" reason && says "channel" a.key.channel && says "edition" a.key.edition in
        Ok (Radio_recipients_laws.route correct true)

type viewer = Operator | Member of string

let reader a = function
  | Operator -> Laws.Director
  | Member id when String.equal id a.key.curator -> Curator
  | Member id when String.equal id a.key.host -> Presenter
  | Member _ -> Other

let description (value : Proposal.recording) =
  `Assoc [ "recording", Radio_store_copy.recording_json value.song; "note", `String value.note ]

let view db ctx ~plan input ~viewer ~returning =
  let* active = assignment db ctx plan input in
  match active with
  | None -> Ok None
  | Some a when a.stocked -> Ok None
  | Some a ->
    let* saved = Proposal.find db a.key in
    let access = Laws.visibility (reader a viewer) input.busy input.pickup returning (Option.is_some saved) in
    match access with
    | Hidden -> Ok None
    | Assignment | With_receipt ->
      let* valid = valid_offer db ctx input a saved in
      if Option.is_some saved && not valid then Ok None
      else
        let+ retained = match access with
          | With_receipt -> retained db a
          | Assignment | Hidden -> Ok None in
        let extra = match retained with
          | None -> []
          | Some (id, at) ->
            [ "retained_request", `Assoc [ "delivery_id", `String id; "retained_at", `Float at ] ] in
        let fields =
          [ "edition", `String a.key.edition; "curator", `String a.key.curator; "host", `String a.key.host;
            "mic_ready", `Bool (not (input.busy || input.pickup)); "deadline", `Int a.key.deadline;
            "offer", Option.fold ~none:`Null ~some:description saved ] in
        Some (`Assoc (fields @ extra))

let for_editor db (ctx : Clock.context) ~plan input ~editor ~slot_start =
  if Plan.curator plan <> Some editor ||
     not (Option.fold ~none:true ~some:(Int.equal ctx.place.on_air.starts) slot_start) then Ok []
  else
    let* active = assignment db ctx plan input in
    match active with
    | None -> Ok []
    | Some a ->
      let* page = page_for db ctx input a in
      match page with
      | No_page | Tell_presenter -> Ok []
      | Ask_curator ->
        let+ receipt = retained db a in
        match receipt with
        | None -> []
        | Some _ ->
          let call = `Assoc [ "tool", `String "radio_status"; "channel", `String a.key.channel;
                              "music_reserve_only", `Bool true ] in
          [ "my_reserve_request", `Assoc [ "reason", `String needed; "host", `String a.key.host;
                                          "deadline", `Int a.key.deadline; "suggested_call", call ] ]

type change = { response : Yojson.Safe.t; wakes : bool }

let unavailable () =
  Command.refused "unavailable_recording" "Check the length, source, rotation and time left in this show"

let offer writer (ctx : Clock.context) ~plan input ~actor ~edition ~track ~body ~mark_effect =
  let db = Database.reading writer in
  if Plan.curator plan <> Some actor || not (List.mem actor ctx.station.newsroom)
  then Command.refused "unauthorized_host" "Only the assigned curator may offer a recording"
  else
    let* active = Command.failed (assignment db ctx plan input) in
    match active with
    | Some a when not a.stocked && String.equal edition a.key.edition ->
      let* note = Result.map_error (fun reason -> Command.Refused { code = "invalid_input"; reason })
          (Radio_station.Text.plain ~most:1200 body) in
      let* found = Command.failed (candidate db ctx input a track) in
      (match found with
       | None -> unavailable ()
       | Some song ->
         let value = { Proposal.song; note } in
         let* saved = Command.failed (Proposal.find db a.key) in
         let response = `Assoc [ "edition", `String edition; "host", `String a.key.host;
                                 "track_id", `String (Track.to_string track); "offered", `Bool true ] in
         match Laws.submit (Option.is_some saved) (saved = Some value) with
         | Conflicting_offer -> Command.refused "offer_exists" "This edition already has a different offer"
         | Already_saved -> Ok { response; wakes = false }
         | Save_offer ->
           let* links = Command.failed (input.links track) in
           mark_effect ();
           let* () = Command.failed (Proposal.save writer a.key value ~links ~at:ctx.at) in
           let page = Laws.page_for a.stocked true true input.busy input.pickup in
           let+ sent = Command.failed (post writer a page ~replaces:None ~at:ctx.at) in
           { response; wakes = wakes sent })
    | None | Some _ -> Command.refused "reserve_changed" "Read the current music_reserve in radio_status"

let redispatch writer (ctx : Clock.context) ~plan input ~delivery_id ~mark_effect =
  let db = Database.reading writer in
  let* active = Command.failed (assignment db ctx plan input) in
  let closed () = Command.refused "reserve_changed" "No open request for this channel" in
  match active with
  | None -> closed ()
  | Some a ->
    let* page = Command.failed (page_for db ctx input a) in
    match page with
    | No_page | Tell_presenter -> closed ()
    | Ask_curator ->
      let* receipt = Command.failed (retained db a) in
      match receipt with
      | Some (id, _) when String.equal id delivery_id ->
        mark_effect ();
        let* sent = Command.failed (post writer a page ~replaces:(Some id) ~at:ctx.at) in
        (match sent with
         | None -> Error (Command.Failed "the replacement request disappeared")
         | Some posted ->
           let response = `Assoc [ "channel", `String a.key.channel; "edition", `String a.key.edition;
                                   "curator", `String a.key.curator; "delivery_id", `String posted.id;
                                   "queued", `Bool true ] in
           Ok { response; wakes = posted.wakes })
      | None | Some _ ->
        Command.refused "reserve_changed" "Read the current retained request in radio_status"

let has_proposal db (ctx : Clock.context) ~host =
  match ctx.programme with
  | None -> Ok false
  | Some programme -> Proposal.present db ctx ~host ~programme

let origin db (ctx : Clock.context) ~current ~host ~track ~links ~prior =
  match ctx.programme with
  | None -> Ok prior
  | Some programme -> Proposal.origin db ctx ~current ~host ~programme ~track ~links ~prior

module Briefs = Radio_store_briefs
module Database = Radio_store_database
module Date = Radio_store_date
module Db = Addon_database
module Json = Addon_records.Json
module Laws = Radio_briefs_laws
module Signal = Radio_store_signal
module Signals = Radio_store_signals

let ( let* ) = Result.bind
let kind = Radio_signals_laws.Newsroom_brief

let payload ~reason ~recipient ~channel ~start ~past ~edition : Signal.payload =
  [ "source", `String "editorial"; "reason", `String reason; "recipient", `String recipient;
    "channel", `String channel; "slot_start", `Int start; "slot_end", `Int past; "edition", `String edition ]

let whole_in (payload : Signal.payload) name = match List.assoc_opt name payload with
  | Some (`Int number) -> Some number
  | Some (`Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _) | None -> None

let says payload ~recipient ~start ~past ~edition =
  Signal.text_in payload "recipient" = Some recipient && Signal.text_in payload "edition" = Some edition
  && whole_in payload "slot_start" = Some start && whole_in payload "slot_end" = Some past

(* The same call is sent once, and again when another took its place. *)
let call db ~binding payload ~key ~coalesce ~returns ~at =
  Result.map (ignore : Signals.posted -> unit)
    (Signals.post db ~binding kind payload ~key ~coalesce ~again:true ~returns ~at ())

(* -- Music editors. -- *)

type desk = { slot : Briefs.slot; editor : string; binding : string }

let commission { slot; editor; _ } versions =
  match Laws.commission slot.name versions with
  | None -> Ok None
  | Some number -> Result.map Option.some (Signal.digest [ `String slot.name; `String editor; `Int number ])

(* What the station remembers: the commission and the edition of each request, by
   the name of the channel, or by "channel:start" once another programme came in
   between. *)
let remembered_as = "music_assignments"

type request = { by : string; about : string; edition : string }

let request (by, said) = match said with
  | `List [ `String about; `String edition ] -> Ok { by; about; edition }
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (by ^ " of the music assignments is no request")

let requests db =
  let* written = Database.meta db remembered_as in
  let* read = Json.of_string (Option.value written ~default:"{}") in
  match read with
  | `Assoc requests -> Masc_result_list.map request requests
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error "the music assignments are no JSON object"

let remember db requests =
  let of_request { by; about; edition } = by, `List [ `String about; `String edition ] in
  let* written =
    Result.map_error Json.describe
      (Json.dumps ~ensure_ascii:true ~sort_keys:false ~separators:Json.Spaced ~allow_nan:false
         (`Assoc (List.map of_request requests))) in
  Database.set_meta db remembered_as written

(* No name of a channel has a colon. *)
let channel_of { by; _ } = match String.index_opt by ':' with
  | Some colon -> String.sub by 0 colon
  | None -> by

let to_be_asked db desk =
  let* versions = Briefs.versions db desk.slot in
  let* about = commission desk versions in
  Ok (Option.map (fun about -> { Laws.dk_start = desk.slot.start; dk_commission = about }) about)

let place db = function
  | None -> Ok None
  | Some desk -> to_be_asked db desk

let ask_channel db before (channel, desks) ~returns ~at =
  let file = Database.reading db in
  let editions =
    List.filter_map (fun request ->
      if String.equal (channel_of request) channel then Some (request.about, request.edition) else None) before in
  (* A later programme matters only when its editor was asked before. *)
  let desks = if List.is_empty editions then List.filteri (fun nth _ -> nth = 0) desks else desks in
  let* places = Masc_result_list.map (place file) desks in
  let* unused = Database.fresh_id db in
  let later (desk, edition) =
    { by = Printf.sprintf "%s:%d" channel desk.Laws.dk_start; about = desk.Laws.dk_commission; edition } in
  let kept = List.map later (Laws.asked_before editions places) in
  match Laws.asked_now unused editions places, desks with
  | Some (desk, edition), Some { slot; editor; binding } :: _ ->
    let payload =
      payload ~reason:"music_research" ~recipient:editor ~channel ~start:slot.start ~past:slot.past ~edition in
    let* () =
      call db ~binding payload ~key:("music_research:" ^ edition) ~coalesce:("music_research:" ^ channel) ~returns
        ~at in
    Ok ({ by = channel; about = desk.Laws.dk_commission; edition } :: kept)
  | Some _, (None :: _ | []) | None, _ -> Ok kept

let in_order = List.sort (fun a b -> String.compare a.by b.by)

let same_request a b =
  String.equal a.by b.by && String.equal a.about b.about && String.equal a.edition b.edition

let ask_editors db lineup ~returns ~at =
  let* before = requests (Database.reading db) in
  let* now = Masc_result_list.map (fun channel -> ask_channel db before channel ~returns ~at) lineup in
  let now = List.concat now in
  if List.equal same_request (in_order before) (in_order now) then Ok () else remember db now

let assignment db desk =
  let* requests = requests db in
  match List.find_opt (fun request -> String.equal request.by desk.slot.channel) requests with
  | None -> Ok None
  | Some { about; edition; _ } ->
    let* versions = Briefs.versions db desk.slot in
    let* now = commission desk versions in
    Ok (if now = Some about then Some ({ Briefs.editor = desk.editor; edition }, versions) else None)

let asked db desk = Result.map (Option.map fst) (assignment db desk)

let progress db desk ~active =
  let* current = if active then assignment db desk else Ok None in
  let evidence = match current with
    | None -> Laws.Nothing_yet
    | Some (_, versions) -> Laws.research_now desk.slot.name versions in
  Ok (Laws.progress active (Option.is_some current) evidence)

let still_asks db desk ~binding payload = match desk with
  | None -> Ok false
  | Some desk ->
    let* asked = asked db desk in
    let is_right { Briefs.editor; edition } =
      String.equal binding desk.binding
      && says payload ~recipient:editor ~start:desk.slot.start ~past:desk.slot.past ~edition in
    Ok (Option.fold asked ~none:false ~some:is_right)

(* -- The plan of a day. -- *)

type day = { channel : string; editor : string; first : int; past : int; id : string }

let day zone ~channel ~editor ~first ~past =
  let* date = Date.at zone first in
  let* id =
    Signal.digest
      [ `String "radio-day-plan"; `String channel; `String editor; `String (Date.to_string date) ] in
  Ok { channel; editor; first; past; id }

let begun_as = "production_day_start"

let begun db =
  let* written = Database.meta db begun_as in
  match written with
  | None -> Ok 0
  | Some written -> Option.to_result (int_of_string_opt written) ~none:(begun_as ^ " is no instant")

let begin_day db first =
  let* before = begun (Database.reading db) in
  if first > before then Database.set_meta db begun_as (string_of_int first) else Ok ()

let is_ahead db day ~heartbeat =
  let* begun = begun db in
  let* on_air =
    Database.rows db "SELECT 1 FROM shift_airtime WHERE channel = ? AND observed_at >= ? LIMIT 1"
      [ Db.text day.channel; Db.number day.first ] (fun row -> Db.number_at row 0) in
  let ran_since = Option.fold heartbeat ~none:false ~some:(fun at -> float_of_int day.first <= at) in
  Ok (Laws.still_ahead begun day.first ran_since (not (List.is_empty on_air)))

type entry =
  | Prepared
  | Withdrawn
  | Missing of string

let entry db day (slot : Briefs.slot) =
  let* versions = Briefs.versions db slot in
  match Laws.plan_of slot.name versions with
  | Laws.Prepared -> Ok Prepared
  | Laws.Withdrawn -> Ok Withdrawn
  | Laws.Missing ->
    let last = Laws.last_number versions in
    Result.map (fun edition -> Missing edition)
      (Signal.digest [ `String "radio-plan-entry"; `String day.id; `String slot.name; `Int last ])

(* A call that has arrived counts for the date, even when the zone has moved its hours. *)
let was_received db day =
  Result.map (fun found -> not (List.is_empty found))
    (Database.rows db
       "SELECT 1 FROM signals WHERE coalesce_key GLOB 'day_plan:*' AND delivered_at IS NOT NULL \
        AND json_extract(payload_json, '$.edition') = ? LIMIT 1" [ Db.text day.id ] (fun row -> Db.number_at row 0))

let missing db day slots =
  let* entries = Masc_result_list.map (entry db day) slots in
  Ok (List.fold_left (fun n -> function Missing _ -> n + 1 | Prepared | Withdrawn -> n) 0 entries)

let lacks_something db day slots =
  let* received = was_received db day in
  if received then Ok false
  else
    let* count = missing db day slots in
    Ok (Laws.remind true count)

let ask_for_plan db day ~binding slots ~returns ~at =
  let* lacks = lacks_something (Database.reading db) day slots in
  if not lacks then Ok ()
  else
    let* call_id = Signal.digest [ `String day.id; `Int day.first; `Int day.past ] in
    let payload =
      payload ~reason:"day_plan" ~recipient:day.editor ~channel:day.channel ~start:day.first ~past:day.past
        ~edition:day.id in
    call db ~binding payload ~key:("day_plan:" ^ call_id) ~coalesce:("day_plan:" ^ day.channel) ~returns ~at

let plan_still_asked db day slots payload =
  if says payload ~recipient:day.editor ~start:day.first ~past:day.past ~edition:day.id then
    lacks_something db day slots
  else Ok false

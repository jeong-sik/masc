module Json = Addon_records.Json
module Signal = Radio_store.Signal

open Result.Syntax

let wire = "wire"
let editorial = "editorial"
let review = "news_review"
let unavailable = "news_unavailable"
let calendar = Signal.calendar_review

type microphone = { host : string; starts : int; ends : int; items : string list option }
type notice = Review of string list | Silence of string
type owner = Outside | Planning | Calendar | Reserve | Submission | Programme
type t = Other of owner | To_presenter of string * microphone | To_editor of string * string * notice

let invalid field = Error ("invalid newsroom field: " ^ field)

let text payload field =
  match Signal.text_in payload field with
  | None | Some "" -> invalid field
  | Some value -> Ok value

let second (payload : Signal.payload) field =
  match List.assoc_opt field payload with
  | Some (`Int value) -> Ok value
  | Some (`Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _) | None -> invalid field

let items (payload : Signal.payload) =
  let item : Yojson.Safe.t -> (string, string) result = function
    | `String id when not (String.equal id "") -> Ok id
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> invalid "items" in
  match List.assoc_opt "items" payload with
  | Some (`List (_ :: _ as ids)) -> Masc_result_list.map item ids
  | Some (`List [] | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _) | None -> invalid "items"

let to_editor (alert : Signal.kept) =
  let payload = alert.payload in
  let* reason = text payload "reason" in
  match alert.signal.sg_call.cl_reason with
  | Day_plan | Music_research -> Ok (Other Planning)
  | Calendar_review -> Ok (Other Calendar)
  | Idle | Station_fill | Prepare_script | Pre_break | Pre_break_reminder | Panel_timeout
  | Panel_unavailable | Reserve_needed | Another_reason ->
    let* channel = text payload "channel" in
    let* recipient = text payload "recipient" in
    let* edition = text payload "edition" in
    let+ notice =
      if String.equal reason review then Result.map (fun ids -> Review ids) (items payload)
      else if String.equal reason unavailable then Ok (Silence edition)
      else invalid "reason" in
    To_editor (channel, recipient, notice)

let read (alert : Signal.kept) =
  if alert.signal.sg_call.cl_kind <> Radio_signals_laws.Newsroom_brief then Ok (Other Outside)
  else if Option.is_some alert.back then invalid "return_binding"
  else
    let payload = alert.payload in
    let* () = match Json.repeated (List.map fst payload) with
      | None -> Ok ()
      | Some field -> invalid field in
    match List.assoc_opt "source" payload with
    | None -> (* A newsroom item posted directly by its author. *)
      Result.map (fun _ -> Other Submission) (text payload "item_id")
    | Some (`String source) when String.equal source wire ->
      let* channel = text payload "channel" in
      let* host = text payload "host" in
      let* starts = second payload "slot_start" in
      let* ends = second payload "slot_end" in
      (* The first wire alerts covered all pending leads on a channel.
         A present list must still name at least one valid item. *)
      let+ items = match List.assoc_opt "items" payload with
        | None | Some `Null -> Ok None
        | Some _ -> Result.map Option.some (items payload) in
      To_presenter (channel, { host; starts; ends; items })
    | Some (`String source) when String.equal source editorial -> to_editor alert
    | Some (`String "music") -> Ok (Other Reserve)
    | Some (`String source) when String.equal source Signal.programme -> Ok (Other Programme)
    | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) -> invalid "source"

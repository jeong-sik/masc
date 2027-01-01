module Command = Radio_store_command
module Config = Radio_station.Config
module Copy = Radio_store_copy
module Fields = Radio_store_fields
module Form = Radio_store_script_form
module Text = Radio_station.Text
module Track = Radio_station.Track

open Result.Syntax

type tool = Speak | Play

type spoken = {
  original : string;
  consent : bool;
  delivery : Config.delivery option;
  request_choice_id : string option;
  cue : string option;
  note : string option;
  alternative : bool option;
  reflection : Copy.reflection option;
  guest : string option;
  prompt : string option;
  closing : bool;
  thread : string option;
  reply : string option;
  citation : Form.citation option;
  excerpt : string option;
}

type t = {
  channel : string option;
  revision : string option;
  track : Track.t option;
  listener : string option;
  speech : spoken option;
}

let text read key value = Result.bind (Fields.as_text key value) read

let parse tool fields =
  let common = [ "channel"; "consent"; "track_id"; "request_id"; "request_choice_id"; "queue_revision";
                 "allow_station_music"; "delivery"; "break_note" ] in
  let allowed = match tool with
    | Play -> [ "intro" ]
    | Speak -> [ "text"; "listen_for"; "ask_guest"; "question"; "thread_id"; "no_reply";
                 "panel_reply_id"; "panel_report"; "script_source"; "excerpt_id"; "self_review" ] in
  let* () = Fields.only (common @ allowed) fields in
  let read field key = Form.optional field fields key in
  let token = read Fields.as_token in
  let* channel = read (text Text.slug) "channel" in
  let* revision = token "queue_revision" in
  let* listener = token "request_id" in
  let* request_choice_id = token "request_choice_id" in
  let* track = read (text Track.of_string) "track_id" in
  let* consent = read Fields.as_choice "consent" in
  let* note = read (text Form.private_note) "break_note" in
  let* alternative = read Fields.as_choice "allow_station_music" in
  let* delivery = read (text Config.delivery_of_string) "delivery" in
  let* words = match tool with
    | Speak -> Result.map Option.some (Fields.need Fields.as_text "text" fields)
    | Play ->
      if Option.is_none track then Error "Choose a verified track for radio_play"
      else read Fields.as_text "intro" in
  let finish speech = { channel; revision; track; listener; speech } in
  match words with
  | None ->
    if Option.is_some delivery || Option.is_some note || alternative = Some true
       || Option.is_some request_choice_id then
      Error "Delivery, private notes, station alternatives and request choices require an introduction"
    else Ok (finish None)
  | Some original ->
    let consent = Option.value ~default:false consent in
    if not consent then Error "Give explicit consent for the spoken words"
    else
      let* () = Form.input_length original in
      let* cue = read (text Form.listening_cue) "listen_for" in
      let* guest = read (text Text.handle) "ask_guest" in
      let* prompt = read (text (Text.spoken ~most:240)) "question" in
      let* thread = token "thread_id" in
      let* reply = token "panel_reply_id" in
      let* closing = read Fields.as_choice "no_reply" in
      let* reflection = read (Fields.as_object Form.reflection) "self_review" in
      let* citation = Form.reference fields in
      let* excerpt = token "excerpt_id" in
      if Option.is_some request_choice_id && (Option.is_none track || Option.is_none listener) then
        Error "A request choice requires request_id and track_id"
      else if Option.is_none track && (Option.is_some cue || Option.is_some note) then
        Error "Listening cues and music notes require a track"
      else
        Ok (finish (Some { original; consent; delivery; request_choice_id; cue; note; alternative; reflection; guest; prompt;
                           closing = Option.value closing ~default:false; thread; reply; citation; excerpt }))

let read tool args =
  let key = match tool with Speak -> "radio_speak" | Play -> "radio_play" in
  match Fields.as_object (parse tool) key args with
  | Ok request -> Ok request
  | Error why -> Command.refused "invalid_input" why
